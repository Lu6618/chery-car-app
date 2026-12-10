#if BLUETOOTH_KEYS_ENABLED
#if canImport(UIKit)
import Foundation
import CoreBluetooth

/// 连接触发观察：一边连车，一边继续盯同一台车的广播。
///
/// 为什么需要它：只被动扫描看到的是「常态广播」，而配对窗口有可能是另一套包——
/// 车端被连上或进入配对流程时才把码放出来。只看常态广播会得出「没有码」的错误结论。
///
/// 做法：扫到第一台 CHR 设备就发起 connect，连接后继续收它的广播（iOS 允许边连边扫），
/// 再 discover 一次服务把链路推到可能触发加密的边界，全程记录每条广播的时间，
/// 最后把「连接前 / 连接后」两组按时间切开对比，只对连接后才出现的数据算候选码。
final class PairingWatcher: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {

    static let shared = PairingWatcher()

    private struct Group {
        var data: Data
        var firstAt: TimeInterval
        var lastAt: TimeInterval
        var count: Int
    }

    private var pairingConfiguration: PairCode.Configuration?
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var deviceName = ""
    private var samples: [Group] = []
    private var start = Date()
    private var connectAt: TimeInterval?
    private var connectedAt: TimeInterval?
    private var discoveredAt: TimeInterval?
    private var failNote = ""
    private var finished = false
    private var completion: ((String) -> Void)?
    private var onCode: (([PairCode.Candidate], String) -> Void)?
    private var timer: Timer?

    private let connectDelay: TimeInterval = 2.5

    func watch(seconds: TimeInterval = 16,
               configuration: PairCode.Configuration? = nil,
               onCode: (([PairCode.Candidate], String) -> Void)? = nil,
               completion: @escaping (String) -> Void) {
        guard !finished else { return }
        pairingConfiguration = configuration
        self.completion = completion
        self.onCode = onCode
        samples = []
        peripheral = nil
        deviceName = ""
        connectAt = nil
        connectedAt = nil
        discoveredAt = nil
        failNote = ""
        start = Date()
        central?.stopScan()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.finish()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .unauthorized || central.state == .poweredOff {
            failNote = "蓝牙没打开或没有权限。"
            finish()
            return
        }
        guard central.state == .poweredOn, !finished else { return }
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
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name
            ?? ""
        guard name.uppercased().hasPrefix("CHR") else { return }
        if let pairingConfiguration, name.uppercased() != pairingConfiguration.target.advertisedName { return }
        if let selected = self.peripheral, selected.identifier != peripheral.identifier { return }
        guard RSSI.intValue != 127 else { return }

        let data = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data) ?? Data()
        record(data: data)

        guard self.peripheral == nil else { return }
        let elapsed = Date().timeIntervalSince(start)
        guard elapsed >= connectDelay else { return }
        // 第一次扫到就发起连接；连上之后车端通常就不再广播，所以同一台车的样本到此为止
        self.peripheral = peripheral
        peripheral.delegate = self
        deviceName = name
        connectAt = elapsed
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectedAt = Date().timeIntervalSince(start)
        // 连上之后立刻枚举服务：把链路推到「可能要加密」的边界，但不读写任何特征，
        // 避免直接弹系统配对框把界面顶掉。
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        failNote = "连接失败：\(error.map { "\($0)" } ?? "无错误但被拒绝")"
        discoveredAt = Date().timeIntervalSince(start)
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        if error != nil, failNote.isEmpty {
            failNote = "连接中断：\(String(describing: error))"
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        discoveredAt = Date().timeIntervalSince(start)
        if let error {
            failNote = "枚举服务失败：\(error.localizedDescription)"
        }
    }

    private func record(data: Data) {
        guard !data.isEmpty else { return }
        let at = Date().timeIntervalSince(start)
        if let index = samples.firstIndex(where: { $0.data == data }) {
            samples[index].lastAt = at
            samples[index].count += 1
            return
        }
        guard samples.count < 40 else { return }
        samples.append(Group(data: data, firstAt: at, lastAt: at, count: 1))

        // 连接之后才冒出来的报文，才是配对窗口期的字节。命中就立刻把码交出去，
        // 不等 16 秒结束——系统配对框一弹就盖住界面，晚了就来不及看。
        if let connectAt, at >= connectAt {
            let list = PairCode.candidates(in: data, configuration: pairingConfiguration)
            if !list.isEmpty { onCode?(list, PairCode.nonce(in: data)) }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        central?.stopScan()
        if let peripheral, peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(peripheral)
        }
        central = nil
        peripheral = nil

        var text = report()
        if !failNote.isEmpty {
            text += "\n\n备注：\(failNote)"
        }
        completion?(text)
        completion = nil
        finished = false
    }

    private func report() -> String {
        var lines: [String] = []
        lines.append("=== 连接触发观察 ===")
        lines.append("设备 \(deviceName.isEmpty ? "(未扫到)" : deviceName)")
        if let connectAt {
            lines.append(String(format: "发起连接 %.1f 秒", connectAt))
        } else {
            lines.append("没有发起连接（16 秒内没扫到 CHR 设备）")
        }
        if let connectedAt {
            lines.append(String(format: "连接成功 %.1f 秒", connectedAt))
        } else if !deviceName.isEmpty {
            lines.append("连接未成功")
        }
        if let discoveredAt {
            lines.append(String(format: "枚举服务 %.1f 秒", discoveredAt))
        }
        lines.append("")

        let cut = connectAt ?? .greatestFiniteMagnitude
        let before = samples.filter { $0.firstAt < cut }.sorted { $0.firstAt < $1.firstAt }
        let after = samples.filter { $0.firstAt >= cut }.sorted { $0.firstAt < $1.firstAt }

        // 结论放最上面：连接后新冒出来的那个报文才是配对窗口期的字节，
        // 用它算出来的码就是要填的那个数。
        let beforeSet0 = Set(before.map { $0.data })
        if let fresh = after.first(where: { !beforeSet0.contains($0.data) }) {
            let list = PairCode.candidates(in: fresh.data, configuration: pairingConfiguration)
            if let primary = list.first {
                lines.append("【本次会话配对码】\(primary.text)")
                lines.append("   新鲜数 \(PairCode.nonce(in: fresh.data))　\(primary.label)")
                let rest = list.dropFirst().map { "\($0.text)（\($0.label)）" }
                if !rest.isEmpty {
                    lines.append("   对不上再试：\(rest.joined(separator: " / "))")
                }
                lines.append("")
            }
        }

        lines.append("连接前收到 \(before.count) 种广播：")
        if before.isEmpty {
            lines.append("  （无）")
        }
        for group in before {
            lines.append(String(format: "  ×%-3d  %.1f–%.1f 秒  %@",
                                group.count, group.firstAt, group.lastAt, group.data.hexString))
        }
        lines.append("")

        lines.append("连接后收到 \(after.count) 种广播：")
        if after.isEmpty {
            lines.append("  （无 —— 这台车被连上之后就不再广播，配对窗口期取不到新鲜数）")
        }
        for group in after {
            lines.append(String(format: "  ×%-3d  %.1f–%.1f 秒  %@",
                                group.count, group.firstAt, group.lastAt, group.data.hexString))
            for candidate in PairCode.candidates(in: group.data, configuration: pairingConfiguration) {
                lines.append("        \(candidate.label) → \(candidate.text)（异或后 \(candidate.block)）")
            }
        }

        if !after.isEmpty {
            let beforeSet = Set(before.map { $0.data })
            let fresh = after.filter { !beforeSet.contains($0.data) }
            lines.append("")
            if fresh.isEmpty {
                lines.append("连接后没有出现新报文，广播内容和连接前完全一样。")
            } else {
                lines.append("连接后出现了 \(fresh.count) 种连接前没有的报文，码就是上面那个。")
            }
        }
        return lines.joined(separator: "\n")
    }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined(separator: " ") }
}

#endif
#endif
