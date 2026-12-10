#if BLUETOOTH_KEYS_ENABLED
#if canImport(UIKit)
import Foundation
import CoreBluetooth

/// 一次连接内完成「取码 → 触发配对 → 盯车端是否公布新数」。
///
/// 三轮实测后的结论：
///   · 208 用连接前那条广播算码（713914）输进系统框，车端不认——很可能因为
///     连接那一刻车端是换了数的，而 208 只做了明文读，从没真正发起配对，
///     车端压根没进配对模式，自然也没公布那条新数；
///   · 13:13 我们亲眼见过：连上后约 3.5 秒车端换发 `39 c2 06 72`，持续 9 秒 116 次
///     —— 那条才像「配对模式的会话数」。
///
/// 所以这一版：连上后**写 FFF1**（写是要加密的，这一步才会把系统配对框顶出来），
/// 同时全程扫描，把连接后收到的每一条广播按时间记下来。车端要是真在配对时换数，
/// 我们就能抓到，并用新数重算、把码更新到屏幕顶部。写失败/配对成功也会即时反映
/// 在报告里，不再依赖「有没有反应」这种主观判断。
final class PairingAttempt: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {

    static let shared = PairingAttempt()

    @Published private(set) var running = false
    @Published private(set) var code: String?
    @Published private(set) var alternatives: [String] = []
    @Published private(set) var nonce = ""
    @Published private(set) var status = ""
    @Published private(set) var report: String?

    private let serviceUUID = CBUUID(string: "FFF0")
    private let txUUID = CBUUID(string: "FFF1")
    private let rxUUID = CBUUID(string: "FFF2")
    private let sideUUID = CBUUID(string: "FFE1")

    private struct Adv {
        var data: Data
        var count: Int
        var first: Double
        var last: Double
    }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var deviceName = ""
    private var expectedName = ""
    private var configuration: PairCode.Configuration?
    private var confirmedPairing = false
    private var pairingFailed = false

    var isKeepingPairing: Bool { running || keeping }
    private var start = Date()

    private var preData: Data?
    private var preNonces: Set<String> = []
    private var advAfter: [String: Adv] = [:]
    private var advAfterOrder: [String] = []
    private var postHits = 0

    private var connectedAt: Double?
    private var codeAt: Double?
    private var triggerAt: Double?
    private var rotated = false

    private var note = ""
    private var trigger = "（没走到）"
    private var dumps: [String] = []
    private var charList: [String] = []

    private var deadline: Timer?
    private var probeTimer: Timer?
    private var framesSeen = 0
    private var finished = false
    private var keeping = false

    private let triggerDelay: TimeInterval = 1.2
    private let totalSeconds: TimeInterval = 120

    func begin(expectedName: String = "", vin: String = "") {
        guard !running else { return }
        guard KeyAccessGate.unlocked(vin: vin) else {
            status = "请先完成本机与当前车辆的钥匙授权。"
            report = status
            return
        }
        hardDisconnect()
        do {
            let resolved = try SelfPairingConfigurationStore.resolve(vin: vin, expectedName: expectedName)
            configuration = resolved
            self.expectedName = resolved.target.advertisedName
        } catch {
            configuration = nil
            status = error.localizedDescription
            report = "配对尚未开始：" + error.localizedDescription
            return
        }

        running = true
        finished = false
        keeping = false
        code = nil
        alternatives = []
        nonce = ""
        report = nil
        note = ""
        trigger = "（没走到）"
        dumps = []
        charList = []
        preData = nil
        preNonces = []
        advAfter = [:]
        advAfterOrder = []
        postHits = 0
        framesSeen = 0
        probeTimer?.invalidate()
        probeTimer = nil
        peripheral = nil
        deviceName = ""
        confirmedPairing = false
        pairingFailed = false
        connectedAt = nil
        codeAt = nil
        triggerAt = nil
        rotated = false
        start = Date()
        status = "正在扫描，先算出连接前的码…"
        central = CBCentralManager(delegate: self,
                                   queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
        deadline?.invalidate()
        deadline = Timer.scheduledTimer(withTimeInterval: totalSeconds, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.note.isEmpty { self.note = "到时间结束" }
            self.finish(keepLink: true)
        }
    }

    /// 收工但不断开：配对框挂在链路上，一断就没了。
    func cancel() {
        note = note.isEmpty ? "手动结束" : note
        finish(keepLink: false)
    }

    func disconnectNow() { hardDisconnect() }

    // MARK: - 扫描

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .unauthorized || central.state == .poweredOff {
            note = "蓝牙没打开或没有权限。"
            finish(keepLink: false)
            return
        }
        guard central.state == .poweredOn, !finished else { return }
        central.scanForPeripherals(withServices: nil,
                                  options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        guard central === self.central, !finished, !confirmedPairing, !pairingFailed else { return }
        let name = SelfKeyFlowPolicy.advertisedName(
            local: advertisementData[CBAdvertisementDataLocalNameKey] as? String, cached: peripheral.name)
        guard SelfKeyFlowPolicy.acceptsAdvertisement(name: name, expectedName: expectedName,
            identifier: peripheral.identifier, selectedIdentifier: self.peripheral?.identifier) else { return }
        guard RSSI.intValue != 127 else { return }

        let data = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data) ?? Data()
        guard data.count >= 4 else { return }
        let now = Date().timeIntervalSince(start)
        let marker = PairCode.nonce(in: data)

        guard let connected = connectedAt else {
            preNonces.insert(marker)
            if code == nil || marker != nonce {
                preData = data
                guard publish(data, at: now) else { return }
            }
            guard now >= 1.0, self.peripheral == nil else { return }
            self.peripheral = peripheral
            // Earlier samples may belong to another CHR device; the round is now pinned.
            preNonces = [marker]
            preData = data
            publish(data, at: now)
            deviceName = name
            peripheral.delegate = self
            central.connect(peripheral, options: nil)
            status = "码已就绪，正在连接…"
            return
        }

        guard now >= connected else { return }
        postHits += 1
        let key = Self.hex(data)
        if var hit = advAfter[key] {
            hit.count += 1
            hit.last = now
            advAfter[key] = hit
        } else {
            advAfter[key] = Adv(data: data, count: 1, first: now, last: now)
            advAfterOrder.append(key)
        }

        // 连接后如果出现连接前没有的新数，那就是本次配对会话的挑战，立刻换成它。
        guard !preNonces.contains(marker) else { return }
        rotated = true
        guard publish(data, at: now) else { return }
        status = "车端公布了新数，顶部已更新"
    }

    @discardableResult
    private func publish(_ data: Data, at time: Double) -> Bool {
        do {
            guard let configuration else { throw SelfPairingConfigurationStore.ConfigurationError.missingIdentifier }
            let primary = try PairCode.calculate(in: data, configuration: configuration)
            code = primary.text
            alternatives = []
            nonce = PairCode.nonce(in: data)
            codeAt = time
            return true
        } catch {
            code = nil
            alternatives = []
            nonce = ""
            codeAt = nil
            status = error.localizedDescription
            return false
        }
    }

    // MARK: - 连接

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripheral.identifier == self.peripheral?.identifier, !finished else { return }
        connectedAt = Date().timeIntervalSince(start)
        status = "已连上，\(Int(triggerDelay)) 秒后触发配对…"
        DispatchQueue.main.asyncAfter(deadline: .now() + triggerDelay) { [weak self] in
            guard let self, !self.finished, self.peripheral?.state == .connected else { return }
            self.peripheral?.discoverServices([self.serviceUUID])
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard central === self.central, peripheral.identifier == self.peripheral?.identifier else { return }
        note = "连接失败：\(Self.describe(error))"
        finish(keepLink: false)
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard central === self.central, peripheral.identifier == self.peripheral?.identifier else { return }
        if let error {
            let reason = "连接被断开：\(Self.describe(error))"
            trigger = trigger.hasPrefix("（") ? reason : trigger + "；随后" + reason
        }
        finish(keepLink: false)
    }

    // MARK: - 特征

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier, !finished else { return }
        if let error {
            trigger = "枚举服务失败：\(Self.describe(error))"
            finish(keepLink: true)
            return
        }
        let services = peripheral.services ?? []
        let target = services.first(where: { $0.uuid == serviceUUID }) ?? services.first
        guard let target else {
            trigger = "车端没有暴露任何服务"
            finish(keepLink: true)
            return
        }
        peripheral.discoverCharacteristics(nil, for: target)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier, !finished else { return }
        if let error {
            trigger = "枚举特征失败：\(Self.describe(error))"
            finish(keepLink: true)
            return
        }
        let chars = service.characteristics ?? []
        charList = chars.map { "  \(Self.short($0.uuid))  \(Self.props($0))" }
        triggerAt = Date().timeIntervalSince(start)

        // 写 FFF1 才是真正的触发：写需要加密链路，车端会因此发起 SMP。
        // 帧内容用真通道的第一步——能力查询（ff/a1 + 19 字节），比随便写 00 更安全：
        // 车端认这个帧，会回 90/a1，那条回帧就是「配对确实通了」的客观证据。
        if let tx = chars.first(where: { $0.uuid == txUUID }),
           tx.properties.contains(.write) {
            status = "正在写 FFF1 触发配对，框弹出来就输顶部的码"
            peripheral.writeValue(Self.capabilityFrame, for: tx, type: .withResponse)
            return
        }
        if let readable = chars.first(where: { $0.properties.contains(.read) }) {
            status = "正在读 \(Self.short(readable.uuid)) 触发配对"
            peripheral.readValue(for: readable)
            return
        }
        trigger = "没有可写特征，无法触发配对"
        finish(keepLink: true)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didWriteValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier, !finished else { return }
        let name = Self.short(characteristic.uuid)
        if let error {
            trigger = "写 \(name) 失败：\(Self.describe(error))"
            finish(keepLink: true)
            return
        }
        trigger = "写 \(name) 成功"
        status = "写进去了，正在听车端回帧…"
        // 写成功只说明 ATT 过了；真正的证据是车端回一帧 90/a1。
        if let service = characteristic.service {
            for c in service.characteristics ?? [] where c.uuid == rxUUID || c.uuid == sideUUID {
                if c.properties.contains(.notify) || c.properties.contains(.indicate) {
                    peripheral.setNotifyValue(true, for: c)
                }
            }
        }
        probeTimer?.invalidate()
        probeTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.framesSeen == 0 {
                self.trigger += "；8 秒内没收到回帧（可能只是写被接受，链路还没通）"
            }
            self.finish(keepLink: true)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        let name = Self.short(characteristic.uuid)
        if let error {
            dumps.append("订 \(name) 失败：\(Self.describe(error))")
        } else {
            dumps.append("订 \(name) 成功")
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        let name = Self.short(characteristic.uuid)
        if let error {
            dumps.append("\(name)  读失败：\(Self.describe(error))")
            return
        }
        guard let value = characteristic.value, !value.isEmpty else { return }
        framesSeen += 1
        if characteristic.uuid == rxUUID || characteristic.uuid == sideUUID {
            switch SelfKeyFlowPolicy.pairingStatus(value) {
            case .paired:
                confirmedPairing = true
                central?.stopScan()
                code = nil
                alternatives = []
                trigger = "车端报告配对完成；尚未验证钥匙会话与解锁权限"
                status = "配对完成，仍需验证钥匙会话"
            case .failed:
                pairingFailed = true
                central?.stopScan()
                code = nil
                alternatives = []
                trigger = "车端报告配对未通过"
                status = "配对未通过，请查看本次报告"
            case .requestsCode:
                trigger = "车端正在索取配对码；尚未确认配对成功"
            default:
                if !confirmedPairing, !pairingFailed {
                    trigger = "收到车端数据（\(value.count) 字节）；尚未确认配对成功"
                }
            }
        } else if !confirmedPairing, !pairingFailed {
            trigger = "读到特征数据（\(value.count) 字节）；不代表配对成功"
        }
        dumps.append(contentsOf: Self.hexBlock(name, value, limit: 32))
    }

    // MARK: - 收尾

    private func finish(keepLink: Bool) {
        guard !finished else { return }
        finished = true
        running = false
        deadline?.invalidate()
        deadline = nil
        probeTimer?.invalidate()
        probeTimer = nil
        central?.stopScan()
        if keepLink {
            keeping = true
            if !confirmedPairing, !pairingFailed {
                status = code == nil ? "没算出码，连接保留着" : "码在上面，输完再离开"
            }
        } else {
            keeping = false
            hardDisconnect()
            status = code == nil ? "没拿到码" : "已结束"
        }
        report = makeReport()
    }

    private func hardDisconnect() {
        if let peripheral, let central, peripheral.state != .disconnected {
            central.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        central = nil
        keeping = false
        code = nil
        alternatives = []
        nonce = ""
    }

    private func makeReport() -> String {
        var lines: [String] = []
        lines.append("=== 一次连接内配对 ===")
        lines.append("设备 \(deviceName.isEmpty ? "(未扫到)" : deviceName)")
        if let connectedAt { lines.append(String(format: "连上 %.1f 秒", connectedAt)) }
        if let codeAt { lines.append(String(format: "出码 %.1f 秒", codeAt)) }
        if let triggerAt { lines.append(String(format: "开始触发 %.1f 秒", triggerAt)) }
        lines.append("")
        lines.append("连接前新鲜数：\(preNonces.sorted().joined(separator: " / "))")
        if let preData {
            lines.append("连接前候选：\(PairCode.summary(in: preData, configuration: configuration))")
        }
        lines.append("")
        lines.append("连接后共收到 \(postHits) 次广播，\(advAfterOrder.count) 种：")
        if advAfterOrder.isEmpty {
            lines.append("  （一条都没收到——车端连上后停止广播）")
        }
        for key in advAfterOrder {
            guard let hit = advAfter[key] else { continue }
            let tag = preNonces.contains(PairCode.nonce(in: hit.data)) ? "旧数" : "新数"
            lines.append(String(format: "  ×%-3d %.1f–%.1f 秒  [%@]  %@",
                                hit.count, hit.first, hit.last, tag, key))
            let codes = PairCode.candidates(in: hit.data, configuration: configuration)
            if !codes.isEmpty {
                lines.append("        候选 \(codes.map { $0.text }.joined(separator: " / "))")
            }
        }
        lines.append("")
        lines.append("本次用的新鲜数：\(nonce)\(rotated ? "（连接后换发的新数）" : "（连接前那条，没换）")")
        if let code {
            lines.append("主码：\(code)")
            if !alternatives.isEmpty { lines.append("备选：\(alternatives.joined(separator: " / "))") }
        } else {
            lines.append("没有算出码")
        }
        lines.append("")
        lines.append("触发结果：\(trigger)")
        if !note.isEmpty { lines.append("备注：\(note)") }
        if !charList.isEmpty {
            lines.append("")
            lines.append("特征：")
            lines.append(contentsOf: charList)
        }
        if !dumps.isEmpty {
            lines.append("")
            lines.append(contentsOf: dumps)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 文案

    private static func short(_ uuid: CBUUID) -> String { uuid.uuidString }

    /// 真通道的第一步：能力查询。照抄实测报文，车端认它，会回 90/a1。
    private static let capabilityFrame: Data = {
        let payload = Data(dkHex: "011101000fff0000000f010001000101000000")
            ?? Data([0x01, 0x11, 0x01, 0x00, 0x0f, 0xff])
        return DKFrame.encode(type: 0xff, cmd: 0xa1, messageId: 0x0000, payload: payload)
    }()

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    private static func props(_ c: CBCharacteristic) -> String {
        var out: [String] = []
        if c.properties.contains(.read) { out.append("read") }
        if c.properties.contains(.write) { out.append("write") }
        if c.properties.contains(.writeWithoutResponse) { out.append("writeNR") }
        if c.properties.contains(.notify) { out.append("notify") }
        if c.properties.contains(.indicate) { out.append("indicate") }
        return out.isEmpty ? "(无)" : out.joined(separator: ",")
    }

    private static func hexBlock(_ name: String, _ data: Data, limit: Int) -> [String] {
        let shown = data.prefix(limit)
        var out = ["\(name)  \(data.count) 字节\(data.count > limit ? "（只列前 \(limit)）" : "")"]
        let bytes = [UInt8](shown)
        var i = 0
        while i < bytes.count {
            let end = min(i + 16, bytes.count)
            let slice = bytes[i..<end]
            let hex = slice.map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = String(slice.map { ($0 >= 0x20 && $0 < 0x7f) ? Character(UnicodeScalar($0)) : "." })
            out.append(String(format: "  %03d  %-47@  %@", i, hex as NSString, ascii as NSString))
            i = end
        }
        return out
    }

    private static func describe(_ error: Error?) -> String {
        guard let error = error as NSError? else { return "无错误" }
        if error.domain == CBErrorDomain {
            switch error.code {
            case 6: return "连接超时（CBError 6）"
            case 7: return "车端主动断开（CBError 7）"
            case 14: return "车端删掉了配对信息（CBError 14）——两边绑定不一致"
            default: return "CBError \(error.code)"
            }
        }
        if error.domain == CBATTErrorDomain {
            switch error.code {
            case 0x05: return "权限不足（CBATT 5）"
            case 0x08: return "授权不足（CBATT 8）"
            case 0x0C: return "加密不足（CBATT 12）"
            case 0x0F: return "认证不足（CBATT 15）——车端要求带配对加密"
            default: return "CBATT \(error.code)"
            }
        }
        return error.localizedDescription
    }
}
#endif
#endif
