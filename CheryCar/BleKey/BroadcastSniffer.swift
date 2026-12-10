#if BLUETOOTH_KEYS_ENABLED
#if canImport(UIKit)
import Foundation
import CoreBluetooth

/// 扫描到的车机广播名（CHR + 12 位十六进制后缀），只取名字和信号，
/// 不推导原始 ID、不连接。点选它只能填广播名，不能反推原始 BLE ID。
struct NamedBroadcast: Identifiable, Equatable {
    let name: String
    let rssi: Int
    var id: String { name }
}

/// 车端广播采样。只被动接收，不连接、不配对、不读写任何特征。
///
/// 存在的理由：官方 SDK 里有一整条 `startReceivePairCodeAdvertisement` →
/// `getAdManufacturerData` → `calculatePairCode:` 的链路，配对码是从
/// `CBAdvertisementDataManufacturerDataKey` 里取出来的。要判断本车固件
/// 是不是也在广播里放码，唯一可靠的办法就是把广播原样抓下来。
///
/// 判断依据不是「有没有数据」，而是「哪几个字节在跳」：同一台车连续广播时
/// 大部分字节是固定的，只有少数位置随每次广播刷新——那几位才是动态字段。
/// 所以这里对同一设备的多个广播做去重和逐字节对比，把变化位置直接标出来。
final class BroadcastSniffer: NSObject, CBCentralManagerDelegate {

    static let shared = BroadcastSniffer()

    private enum Mode { case report, probe, names }
    private var mode: Mode = .report
    private var probeBest: (rssi: Int, data: Data, name: String)?
    /// names 模式每轮扫到的广播名 → 最强信号，只收 CHR + 12 位十六进制。
    private var namesBest: [String: Int] = [:]
    private var namesCompletion: (([NamedBroadcast], String?) -> Void)?
    /// 这一轮扫到的所有不同报文（最多 4 种），给「对表」页原样列出来。
    ///
    /// 必须全留：车端在空闲时会发一种只有厂商标识、后面全 0 的短包
    /// （`59 07 00 00 00 …`），带新鲜数的那种反而可能后到。只按长度挑，
    /// 挑中的就是那种空包，算出来的四个候选全是垃圾——build 220 的对表
    /// 就是这么废掉的（新鲜数打出 `59 07 00 00`）。
    private var probeSeen: [Data] = []
    private var probeCompletion: (([PairCode.Candidate], String, Data, [Data]) -> Void)?

    private struct Variant {
        let manufacturer: Data
        let serviceData: String
        var hits: Int
        var firstSeen: Date
    }

    private var pairingConfiguration: PairCode.Configuration?
    private var central: CBCentralManager?
    private var timer: Timer?
    private var startedAt = Date()
    private var finished = false
    private var completion: ((String) -> Void)?

    private var order: [UUID] = []
    private var names: [UUID: String] = [:]
    private var bestRSSI: [UUID: Int] = [:]
    private var lastRSSI: [UUID: Int] = [:]
    private var connectable: [UUID: Bool] = [:]
    private var txPower: [UUID: Int] = [:]
    private var variants: [UUID: [Variant]] = [:]
    private var hits: [UUID: Int] = [:]

    private let maxVariants = 24
    private let maxLines = 220

    func sniff(seconds: TimeInterval = 6, completion: @escaping (String) -> Void) {
        guard !finished else { return }
        mode = .report
        pairingConfiguration = nil
        probeBest = nil
        probeCompletion = nil
        namesBest = [:]
        namesCompletion = nil
        self.completion = completion
        order = []
        names = [:]
        bestRSSI = [:]
        lastRSSI = [:]
        connectable = [:]
        txPower = [:]
        variants = [:]
        hits = [:]
        startedAt = Date()
        // 上一次还没停就重新开始，先把旧的收掉
        central?.stopScan()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.stop(note: nil)
        }
    }

    /// 只为了取候选码的一次短扫。不做报告、不写文件，扫完直接把候选值和原始报文交出去。
    func probe(seconds: TimeInterval = 4, configuration: PairCode.Configuration? = nil, completion: @escaping ([PairCode.Candidate], String, Data, [Data]) -> Void) {
        guard !finished else { return }
        mode = .probe
        pairingConfiguration = configuration
        probeBest = nil
        probeSeen = []
        self.completion = nil
        probeCompletion = completion
        namesBest = [:]
        namesCompletion = nil
        startedAt = Date()
        central?.stopScan()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.stop(note: nil)
        }
    }

    /// 只扫广播名：约 10 秒，列出附近 CHR + 12 位十六进制的车机广播
    /// （带最强信号），供界面点选填入草稿。只取名字，不推导原始 ID、
    /// 不连接、不读写。扫不到返回空数组；蓝牙未开时 note 带原因。
    func scanNames(seconds: TimeInterval = 10, completion: @escaping ([NamedBroadcast], String?) -> Void) {
        guard !finished else { return }
        mode = .names
        pairingConfiguration = nil
        probeBest = nil
        probeCompletion = nil
        self.completion = nil
        namesBest = [:]
        namesCompletion = completion
        startedAt = Date()
        central?.stopScan()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.stop(note: nil)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            if central.state == .unauthorized || central.state == .poweredOff {
                stop(note: "蓝牙没打开或没有权限，先在系统设置里打开蓝牙再试。")
            }
            return
        }
        guard !finished else { return }
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        guard !finished else { return }
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let name = localName.isEmpty ? (peripheral.name ?? "") : localName
        let manufacturer = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data) ?? Data()
        let rssi = RSSI.intValue
        guard rssi != 127 else { return }

        if mode == .names {
            // 只收 CHR + 12 位十六进制的广播名；近场兜底不要，免得把
            // 别的设备当成车填进配置。
            let upper = name.uppercased()
            guard upper.hasPrefix("CHR"), upper.count == 15,
                  upper.dropFirst(3).allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return }
            if let best = namesBest[upper] {
                if rssi > best { namesBest[upper] = rssi }
            } else {
                namesBest[upper] = rssi
            }
            return
        }

        let upper = name.uppercased()
        let looksLikeCar = upper.hasPrefix("CHR")
        // 车端换过模块就可能改名。留一条近场兜底：信号够强、厂商数据够长也算候选。
        let nearField = rssi > -72 && manufacturer.count >= 8
        guard looksLikeCar || nearField else { return }

        if mode == .probe {
            if let pairingConfiguration, upper != pairingConfiguration.target.advertisedName { return }
            guard looksLikeCar, !manufacturer.isEmpty else { return }
            // 记下每一种不同报文，后面原样列出来
            if !probeSeen.contains(manufacturer), probeSeen.count < 4 {
                probeSeen.append(manufacturer)
            }
            // 优先留「非零字节最多」的那条：空包只有一个厂商标识是活的，
            // 带新鲜数的包至少有 5~7 个字节非零。
            if let old = probeBest {
                let mine = Self.weight(manufacturer)
                let theirs = Self.weight(old.data)
                if mine < theirs { return }
                if mine == theirs && manufacturer.count < old.data.count { return }
                if mine == theirs && manufacturer.count == old.data.count && rssi <= old.rssi { return }
            }
            probeBest = (rssi, manufacturer, name.isEmpty ? "(无名字)" : name)
            return
        }

        let id = peripheral.identifier
        if names[id] == nil {
            order.append(id)
            names[id] = name
            bestRSSI[id] = rssi
        }
        lastRSSI[id] = rssi
        if let best = bestRSSI[id], rssi > best { bestRSSI[id] = rssi }
        if let flag = advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber {
            connectable[id] = flag.boolValue
        }
        if let power = advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber {
            txPower[id] = power.intValue
        }
        hits[id, default: 0] += 1

        let serviceData = Self.serviceDataString(advertisementData)
        var list = variants[id] ?? []
        if let index = list.firstIndex(where: { $0.manufacturer == manufacturer && $0.serviceData == serviceData }) {
            list[index].hits += 1
        } else if list.count < maxVariants {
            list.append(Variant(manufacturer: manufacturer, serviceData: serviceData, hits: 1, firstSeen: Date()))
        } else {
            list[list.count - 1].hits += 1
        }
        variants[id] = list
    }

    private func stop(note: String?) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        central?.stopScan()
        central = nil

        if mode == .names {
            let list = namesBest.map { NamedBroadcast(name: $0.key, rssi: $0.value) }
                .sorted { $0.rssi > $1.rssi }
            namesCompletion?(list, note)
            namesCompletion = nil
            namesBest = [:]
            finished = false
            return
        }

        if mode == .probe {
            let best = probeBest
            let data = best?.data ?? Data()
            let list = PairCode.candidates(in: data, configuration: pairingConfiguration)
            let detail: String
            if let note {
                detail = note
            } else if let best {
                detail = "\(best.name)  \(best.data.hexString)"
            } else {
                detail = ""
            }
            probeCompletion?(list, detail, data, probeSeen)
            probeCompletion = nil
            probeBest = nil
            probeSeen = []
            finished = false
            return
        }

        let text = note ?? report()
        write(text)
        completion?(text)
        completion = nil
        // 允许下一次调用重新开始
        finished = false
    }

    private func report() -> String {
        var lines: [String] = []
        lines.append("=== 车端广播采样 ===")
        lines.append("时间 \(Self.stamp(startedAt))")
        let elapsed = Date().timeIntervalSince(startedAt)
        lines.append(String(format: "时长 %.1f 秒，候选设备 %d 台", elapsed, order.count))
        lines.append("")

        let sorted = order.sorted { a, b in
            let an = (names[a] ?? "").uppercased().hasPrefix("CHR")
            let bn = (names[b] ?? "").uppercased().hasPrefix("CHR")
            if an != bn { return an }
            return (bestRSSI[a] ?? -127) > (bestRSSI[b] ?? -127)
        }

        for (index, id) in sorted.enumerated() {
            let name = names[id] ?? ""
            let display = name.isEmpty ? "(无名字)" : name
            var head = "【\(index + 1)】\(display)   信号 \(lastRSSI[id] ?? 0) dBm（最强 \(bestRSSI[id] ?? 0)）"
            if let flag = connectable[id] { head += flag ? "  可连接" : "  不可连接" }
            if let power = txPower[id] { head += "  发射功率 \(power)" }
            lines.append(head)
            lines.append("   共收到 \(hits[id] ?? 0) 次广播，厂商数据出现 \(variants[id]?.count ?? 0) 种")

            guard let list = variants[id], !list.isEmpty else {
                lines.append("   厂商数据：无")
                lines.append("")
                continue
            }
            let letters = ["A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L"]
            for (i, variant) in list.enumerated() {
                let tag = i < letters.count ? letters[i] : "\(i + 1)"
                if variant.manufacturer.isEmpty {
                    lines.append("   \(tag) ×\(variant.hits)  （空）")
                } else {
                    let at = variant.firstSeen.timeIntervalSince(startedAt)
                    lines.append(String(format: "   %@ ×%-4d %.1f 秒  %@",
                                        tag, variant.hits, at, variant.manufacturer.hexString))
                    let codes = PairCode.candidates(in: variant.manufacturer, configuration: pairingConfiguration)
                    if !codes.isEmpty {
                        let list = codes.map { "\($0.text)" }.joined(separator: " / ")
                        lines.append("        候选码 \(list)")
                    }
                }
                if !variant.serviceData.isEmpty {
                    lines.append("        服务数据 \(variant.serviceData)")
                }
            }

            if list.count >= 2 {
                let diff = Self.diff(list[0].manufacturer, list[1].manufacturer)
                if diff.isEmpty {
                    lines.append("   变化位置：厂商数据里没找到变化（差异在服务数据或长度）")
                } else {
                    let positions = diff.map { "字节 \($0)" }.joined(separator: "、")
                    lines.append("   变化位置：\(positions)")
                    for line in decodeCandidates(list[0].manufacturer, list[1].manufacturer, at: diff) {
                        lines.append("   \(line)")
                    }
                }
            } else {
                lines.append("   变化位置：（只收到一种，样本不够，需要多等几秒或走近一点）")
            }
            lines.append("")
        }

        if order.isEmpty {
            lines.append("没收到任何候选广播。三个可能：离车太远、车端蓝牙休眠、车端广播名不是 CHR 开头。")
        }

        if lines.count > maxLines {
            lines = Array(lines.prefix(maxLines))
            lines.append("…（已截断）")
        }
        return lines.joined(separator: "\n")
    }

    private func write(_ text: String) {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = documents.appendingPathComponent("broadcast-sniff.txt")
        try? text.data(using: .utf8)?.write(to: url, options: .atomic)
    }

    // MARK: - 解析辅助

    /// 非零字节个数。用来把「只有厂商标识、后面全 0」的空包排到最后。
    static func weight(_ data: Data) -> Int {
        data.reduce(0) { $0 + ($1 == 0 ? 0 : 1) }
    }

    private static func serviceDataString(_ advertisementData: [String: Any]) -> String {
        guard let dict = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] else { return "" }
        return dict
            .map { "\($0.key.uuidString)=\($0.value.hexString)" }
            .sorted()
            .joined(separator: " ")
    }

    private static func diff(_ a: Data, _ b: Data) -> [Int] {
        let count = min(a.count, b.count)
        var result: [Int] = []
        let ab = [UInt8](a)
        let bb = [UInt8](b)
        for i in 0..<count where ab[i] != bb[i] {
            result.append(i)
            if result.count >= 12 { break }
        }
        return result
    }

    /// 变化的字节就是新鲜数所在的位置。命中之后用还原出来的官方算法直接出码，
    /// 不再做「每三字节一窗穷举」那种瞎猜——那条路算出来的值是错的。
    private func decodeCandidates(_ a: Data, _ b: Data, at positions: [Int]) -> [String] {
        guard positions.first != nil else { return [] }
        let list = PairCode.candidates(in: b, configuration: pairingConfiguration)
        guard !list.isEmpty else { return [] }
        let nonce = PairCode.nonce(in: b)
        var out = ["本轮新鲜数 \(nonce)"]
        out += list.map { "\($0.label) → \($0.text)" }
        return out
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined(separator: " ") }
}

#endif
#endif
