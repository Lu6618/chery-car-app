import SwiftUI
import CoreBluetooth

/// 蓝牙钥匙探针（v56）：扫描车辆 BLE 模块并枚举 GATT 结构，为「蓝牙钥匙」可行性取证。
/// 探针部分只做发现与读取：扫描广播（名称 / RSSI / 广播服务 / 厂商数据）→ 连接 → 列全服务与
/// 特征（UUID + 属性 + 可读值 + 通知回包）。页面底部「复制报告」把全部结果放进剪贴板，
/// Lu 粘贴给 Muse 判读协议复杂度。
/// v98 加「复放实验」：连上车后，把 2026-11-28 官方 App 建钥匙抓包的 6 条原文帧
/// （FF 初始帧 / 证书两片 / 数据块 0D·0E·0F）逐步原样写给 FFF1，逐帧记录车在 FFF2 的
/// 应答并与原日志对照，最后观察 15 秒看车是否开始推状态帧——一次定位会话建立卡在哪一步
/// （设计见 ble-cert-analysis.md 第 4 节）。复放只在用户点「开始复放」后执行；
/// 写入若触发系统配对框，由用户自己在系统框里输入，本页不代输。
final class BleProbe: NSObject, ObservableObject {
    struct Found: Identifiable {
        let id: UUID
        var name: String
        var rssi: Int
        var serviceUUIDs: [String]
        var manufacturerHex: String?
        var peripheral: CBPeripheral
    }

    @Published var stateText = "蓝牙未启动"
    @Published var scanning = false
    @Published var devices: [Found] = []
    @Published var connectedName: String?
    @Published var gattLines: [String] = []
    @Published var logLines: [String] = []

    // MARK: 复放实验状态（v98）

    @Published var replayLines: [String] = []
    @Published var replayRunning = false
    /// 已发现 FFF1（写）+ FFF2（通知）——复放可开始
    @Published private(set) var hasKeyChars = false

    private var fff1Char: CBCharacteristic?
    private var fff2Char: CBCharacteristic?
    private var ffe1Char: CBCharacteristic?
    private var lastFFE1: String?
    /// 等待中的 FFF1 写确认 / FFF2 应答（均在主队列上存取：CB 代理回调走主队列，
    /// 复放协程走 MainActor，两边实际同线程串行）
    private var writeWaiter: CheckedContinuation<Error?, Never>?
    private var notifyWaiter: CheckedContinuation<Data?, Never>?
    /// 步间到达的 FFF2 帧先排队，下一步等待时按回显计数器认领/旁路记录
    private var fff2Queue: [Data] = []
    /// 观察期计数（全部帧已发完后 15 秒）
    private var observing = false
    private var obsTotalFrames = 0
    private var obsStatusFrames = 0

    private var central: CBCentralManager?
    private var connected: CBPeripheral?
    private var wantScan = false

    private func log(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        logLines.append("[\(f.string(from: Date()))] \(s)")
        if logLines.count > 200 { logLines.removeFirst(logLines.count - 200) }
    }

    func startScan() {
        wantScan = true
        if central == nil {
            central = CBCentralManager(delegate: self, queue: nil)
        } else if central?.state == .poweredOn {
            beginScan()
        }
    }

    private func beginScan() {
        guard let central, central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        scanning = true
        log("开始扫描")
    }

    func stopScan() {
        wantScan = false
        central?.stopScan()
        scanning = false
        log("停止扫描")
    }

    func disconnect() {
        if let connected { central?.cancelPeripheralConnection(connected) }
    }

    func connect(_ found: Found) {
        guard let central else { return }
        disconnect()
        gattLines = []
        fff1Char = nil
        fff2Char = nil
        ffe1Char = nil
        hasKeyChars = false
        lastFFE1 = nil
        fff2Queue = []
        connected = found.peripheral
        found.peripheral.delegate = self
        central.connect(found.peripheral, options: nil)
        log("连接 \(found.name)…")
    }

    func report() -> String {
        var out: [String] = []
        out.append("== 蓝牙探针报告 ==")
        out.append("状态：\(stateText)（扫描中：\(scanning ? "是" : "否")）")
        out.append("-- 发现的设备（\(devices.count)）--")
        for d in devices.sorted(by: { $0.rssi > $1.rssi }) {
            out.append("• \(d.name) | RSSI \(d.rssi) | 广播服务 \(d.serviceUUIDs.joined(separator: ","))\(d.manufacturerHex.map { " | 厂商数据 \($0)" } ?? "")")
        }
        if let name = connectedName {
            out.append("-- 已连接：\(name) 的 GATT --")
            out.append(contentsOf: gattLines)
        }
        if !replayLines.isEmpty {
            out.append("-- 复放实验 --")
            out.append(contentsOf: replayLines)
        }
        out.append("-- 日志 --")
        out.append(contentsOf: logLines)
        return out.joined(separator: "\n")
    }

    // MARK: - 复放实验（v98）

    private func rlog(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        replayLines.append("[\(f.string(from: Date()))] \(s)")
        if replayLines.count > 300 { replayLines.removeFirst(replayLines.count - 300) }
    }

    static func dataFromHex(_ hex: String) -> Data {
        var out = Data()
        out.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            out.append(UInt8(hex[idx..<next], radix: 16) ?? 0)
            idx = next
        }
        return out
    }

    static func hexOf(_ d: Data) -> String {
        d.map { String(format: "%02x", $0) }.joined()
    }

    /// 2026-11-28 官方 App 建钥匙抓包的手机 → 车原文帧（ble-analysis.md 附录 A，
    /// 含帧头与计数器，逐字发送；证书分两片是原协议自身分片，不再另切）。
    /// echo = 原日志中车应答里回显的手机侧计数器，用于认领应答帧。
    private static let replaySteps: [(name: String, frames: [String], echo: UInt16)] = [
        ("FF 初始帧",
         ["ffa10013000b011101000fff0000000f010001000101000000"],
         0x000b),
        ("证书",
         ["02f200da000c3045022100f30d57bd5016c8075b723a18317de83a5e5ce281b9f3d9721127d55bf47ea29f02205b903c6f622b38d39ec93ad024a3addf3e380904b74ac5dab19dbe39f3e758cdffffffffffffc26142f325e1406fabd74d1592255441f57dbaa5e63a4bcdbeee771fe63c76a432303236313132365432313137",
          "02010060000c31365a3230393931323331543233353935395a4c56564443323442385244363936373935ea04fabc9bba07ce78bb8e0938ab1c9f5a3159eae66b2dfceaac7025c18855b7313732303131343438313801ce69f9340965449bb764e40d1f62d57a"],
         0x000c),
        ("数据块 0D",
         ["03a10050000ddd57f3e934f256fe85a30fe64c1854cbc5a063a495c8df50171a9e880dc291d301338805e78d68a604acfb7ac050dad3f633271f760c1386989cf0a3582a369dca803b249ee347796c325f87acb8b679"],
         0x000d),
        ("数据块 0E",
         ["06a10060000e81b5535511c5b9cfaa6aa8edc1f7df002f2172bcd980c13348b21426af4d95d116bd95bc627105ac4761c777e3d93a23e953ea31a6eaea53aef9de0879feface3bca944ad60596036cc2d84a07c3c45f508dde064b02871111902c529a504dcc"],
         0x000e),
        ("数据块 0F",
         ["04a10050000f02ca79791772d74fb73356a5f48e79a252d6298656da7285a59865784c8656137b85a6b4398f8677b5f8c18e1400161e6394344dc8ba5b1b46dfa62911b36437156f6013b241d2563a068d28ea693720"],
         0x000f),
    ]

    /// 原日志中车的应答原文（ble-analysis.md 附录 B），与 replaySteps 同序，供对照判定
    private static let expectedResponses: [String] = [
        "90a100280060000bfffa000001200000000000000000000000000000000000000000000000000000000000000000",
        "90a100260061000c02fa0100dd57f3e934f256fe85a30fe64c1854cb766a38fa77de1cfa992da850f204c8d4",
        "90a100560062000d03fb0200dd57f3e934f256fe85a30fe64c1854cbc5a063a495c8df50171a9e880dc291d37001d953b09005e4051a650785c131847341b4413b3e984c3321c10a827ec57928bf6cafeaabe168673c96a3905ef0ee",
        "90a100260063000e06fb02003bba2b9eb94c7bdd4342c5d3f9452357e271d7048cdc446748912ff13159e57d",
        "64a100260064000f04fb0200559f7c11757eff3b880c12ab2515a5b36af6dc99973d352703886ee86f2f7caf",
    ]

    func startReplay() {
        guard !replayRunning, connected != nil, fff1Char != nil, fff2Char != nil else { return }
        replayRunning = true
        replayLines = []
        fff2Queue = []
        Task { @MainActor in
            await self.runReplay()
            self.replayRunning = false
        }
    }

    /// 写一帧并等 ATT 写确认（Write Request）。超时给足 30 秒：若写入触发系统
    /// 配对框，用户在框里输入配对码的这段时间写会挂起——不代输、不催促。
    @MainActor
    private func writeAndWait(_ data: Data, to char: CBCharacteristic) async -> Error? {
        guard let p = connected else {
            return NSError(domain: "BleProbe", code: -1,
                           userInfo: [NSLocalizedDescriptionKey: "连接已断开"])
        }
        return await withCheckedContinuation { cont in
            writeWaiter = cont
            p.writeValue(data, for: char, type: .withResponse)
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                guard let self, let w = self.writeWaiter else { return }
                self.writeWaiter = nil
                w.resume(returning: NSError(domain: "BleProbe", code: -2,
                                            userInfo: [NSLocalizedDescriptionKey: "写超时 30 秒（可能卡在系统配对框）"]))
            }
        }
    }

    /// 取下一帧 FFF2 通知（步间排队优先），超时回 nil
    @MainActor
    private func nextFFF2Frame(timeout: TimeInterval) async -> Data? {
        if !fff2Queue.isEmpty { return fff2Queue.removeFirst() }
        return await withCheckedContinuation { cont in
            notifyWaiter = cont
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let w = self.notifyWaiter else { return }
                self.notifyWaiter = nil
                w.resume(returning: nil)
            }
        }
    }

    /// 等本步应答：按帧内回显计数器（偏移 6–7）认领；先到的其他帧记为旁路并继续等
    @MainActor
    private func awaitResponse(echo: UInt16, timeout: TimeInterval) async -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            guard let frame = await nextFFF2Frame(timeout: max(0.1, deadline.timeIntervalSinceNow))
            else { return nil }
            if frame.count >= 8,
               (UInt16(frame[6]) << 8 | UInt16(frame[7])) == echo {
                return frame
            }
            rlog("← 旁路帧（非本步应答）：\(Self.hexOf(frame))")
        }
        return nil
    }

    /// 应答与原日志对照：FF / 证书两步逐字节比（车侧计数器偏移 4–5 除外）；
    /// 0D / 0E / 0F 三步车侧带本次会话新值，只验形态（长度 + 标记 + 关联 ID）
    private func verdict(stepIndex: Int, resp: Data) -> String {
        let expected = Self.dataFromHex(Self.expectedResponses[stepIndex])
        if Self.equalIgnoringCarCounter(resp, expected) {
            return "与原日志一致（除车侧计数器外逐字节相同）"
        }
        switch stepIndex {
        case 2:
            if resp.count == 92, resp[8..<12] == Data([0x03, 0xfb, 0x02, 0x00]),
               resp[12..<32] == Self.dataFromHex("dd57f3e934f256fe85a30fe64c1854cb") {
                return "形态一致：03fb0200 + 关联 ID 对上，后 60 B 为车侧本次会话新值（与原日志不同属预期）"
            }
        case 3:
            if resp.count == 44, resp[8..<12] == Data([0x06, 0xfb, 0x02, 0x00]) {
                return "形态一致：06fb0200 确认帧，尾部 32 B 为车侧新值"
            }
        case 4:
            if resp.count == 44, resp.first == 0x64, resp[8..<12] == Data([0x04, 0xfb, 0x02, 0x00]) {
                return "形态一致：04fb0200 确认帧（类别 64），尾部 32 B 为车侧新值"
            }
        default:
            break
        }
        return "与原日志不同（见上方 hex）"
    }

    private static func equalIgnoringCarCounter(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        for i in a.indices where i != 4 && i != 5 {
            if a[i] != b[i] { return false }
        }
        return true
    }

    @MainActor
    private func runReplay() async {
        guard let p = connected, let fff1 = fff1Char, let fff2 = fff2Char else { return }
        rlog("== 复放实验开始（目标 \(connectedName ?? "")）==")
        p.setNotifyValue(true, for: fff2)
        if let ffe1 = ffe1Char { p.readValue(for: ffe1) }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        rlog("FFE1 当前值：\(lastFFE1 ?? "（未读到）")（10=未配对 / 20=配对中 / 81=绑定完成）")

        for (idx, step) in Self.replaySteps.enumerated() {
            if connected == nil {
                rlog("连接已断开，实验中止")
                return
            }
            for (fi, hex) in step.frames.enumerated() {
                let data = Self.dataFromHex(hex)
                let piece = step.frames.count > 1 ? " 第 \(fi + 1)/\(step.frames.count) 片" : ""
                rlog("→ 发送 \(step.name)\(piece)（\(data.count) B）")
                if let err = await writeAndWait(data, to: fff1) {
                    rlog("写失败：\(err.localizedDescription)——实验中止（如刚才是系统配对框，完成配对后重新开始复放）")
                    return
                }
                if fi < step.frames.count - 1 {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
            guard let resp = await awaitResponse(echo: step.echo, timeout: 6) else {
                rlog("← \(step.name)：6 秒内无应答（超时）——与原日志不同")
                continue
            }
            rlog("← \(step.name) 应答（\(resp.count) B）：\(Self.hexOf(resp))")
            rlog("判定：\(verdict(stepIndex: idx, resp: resp))")
            try? await Task.sleep(nanoseconds: 300_000_000)
        }

        rlog("全部帧已发完，观察 15 秒：看车是否开始推类别 10 的 128 B 状态帧、FFE1 有无变化…")
        observing = true
        obsTotalFrames = 0
        obsStatusFrames = 0
        try? await Task.sleep(nanoseconds: 15_000_000_000)
        observing = false
        rlog("观察结束：共收到 \(obsTotalFrames) 帧 FFF2，其中类别 10 / 总长 134 B（载荷 128 B）状态帧 \(obsStatusFrames) 帧")
        if let ffe1 = ffe1Char { p.readValue(for: ffe1) }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        rlog("FFE1 结束时值：\(lastFFE1 ?? "（未读到）")")
        rlog("== 复放实验结束 ==")
    }
}

extension BleProbe: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            stateText = "蓝牙已开启"
            if wantScan { beginScan() }
        case .poweredOff: stateText = "蓝牙已关闭（去系统设置打开）"
        case .unauthorized: stateText = "蓝牙权限被拒（系统设置 → 瑞云智行 → 蓝牙 打开）"
        case .unsupported: stateText = "本机不支持 BLE"
        default: stateText = "蓝牙状态 \(central.state.rawValue)"
        }
        log(stateText)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name ?? "（无名）"
        let uuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
            .map { $0.uuidString } ?? []
        var mfg: String?
        if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            mfg = data.map { String(format: "%02x", $0) }.joined()
        }
        if let idx = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
            devices[idx].rssi = RSSI.intValue
            if name != "（无名）" { devices[idx].name = name }
            if !uuids.isEmpty { devices[idx].serviceUUIDs = uuids }
            if mfg != nil { devices[idx].manufacturerHex = mfg }
        } else {
            devices.append(Found(id: peripheral.identifier, name: name, rssi: RSSI.intValue,
                                 serviceUUIDs: uuids, manufacturerHex: mfg, peripheral: peripheral))
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectedName = peripheral.name ?? "（无名）"
        log("已连接 \(connectedName!)，枚举服务…")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        log("连接失败：\(error?.localizedDescription ?? "未知")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        log("已断开 \(peripheral.name ?? "")")
        if connected?.identifier == peripheral.identifier {
            connected = nil
            connectedName = nil
            fff1Char = nil
            fff2Char = nil
            ffe1Char = nil
            hasKeyChars = false
            fff2Queue = []
            // 复放中途断开：唤醒等待者，让实验协程自己收尾
            if let w = notifyWaiter { notifyWaiter = nil; w.resume(returning: nil) }
            if let w = writeWaiter {
                writeWaiter = nil
                w.resume(returning: NSError(domain: "BleProbe", code: -3,
                                            userInfo: [NSLocalizedDescriptionKey: "连接已断开"]))
            }
        }
    }
}

extension BleProbe: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else {
            log("无服务：\(error?.localizedDescription ?? "")")
            return
        }
        for s in services {
            gattLines.append("服务 \(s.uuid.uuidString)")
            peripheral.discoverCharacteristics(nil, for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        for c in service.characteristics ?? [] {
            var props: [String] = []
            let p = c.properties
            if p.contains(.read) { props.append("读") }
            if p.contains(.write) { props.append("写") }
            if p.contains(.writeWithoutResponse) { props.append("写无应答") }
            if p.contains(.notify) { props.append("通知") }
            if p.contains(.indicate) { props.append("指示") }
            if p.contains(.authenticatedSignedWrites) { props.append("签名写") }
            gattLines.append("  特征 \(c.uuid.uuidString) [\(props.joined(separator: "/"))] 属服务 \(service.uuid.uuidString)")
            // 复放实验要用的三个特征单独留引用（v98）
            if c.uuid == CBUUID(string: "FFF1") { fff1Char = c }
            if c.uuid == CBUUID(string: "FFF2") { fff2Char = c }
            if c.uuid == CBUUID(string: "FFE1") { ffe1Char = c }
            if fff1Char != nil && fff2Char != nil { hasKeyChars = true }
            if p.contains(.read) { peripheral.readValue(for: c) }
            if p.contains(.notify) || p.contains(.indicate) { peripheral.setNotifyValue(true, for: c) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        let hex = characteristic.value?.map { String(format: "%02x", $0) }.joined() ?? "（空）"
        gattLines.append("  ← \(characteristic.uuid.uuidString) = \(hex)")
        // 复放实验路由（v98）：FFE1 值单独记；FFF2 帧喂给等待中的步 / 观察期计数 / 步间排队
        if characteristic.uuid == CBUUID(string: "FFE1") {
            if let v = characteristic.value { lastFFE1 = Self.hexOf(v) }
            if replayRunning { rlog("FFE1 = \(hex)") }
        }
        if characteristic.uuid == CBUUID(string: "FFF2"), let v = characteristic.value {
            if let w = notifyWaiter {
                notifyWaiter = nil
                w.resume(returning: v)
            } else if observing {
                obsTotalFrames += 1
                if v.count == 134, v.first == 0x10 { obsStatusFrames += 1 }
                rlog("← 观察期收到 FFF2（\(v.count) B）：\(hex)")
            } else if replayRunning {
                fff2Queue.append(v)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        if let w = writeWaiter {
            writeWaiter = nil
            w.resume(returning: error)
        }
    }
}

struct BleProbeView: View {
    @StateObject private var probe = BleProbe()
    @State private var copied = false
    @State private var dkResult: String = ""
    @State private var dkSending: Bool = false
    @State private var dkCopied: Bool = false
    @State private var dk13Result: String = ""
    @State private var dk13Sending: Bool = false
    @State private var dk13Copied: Bool = false
    @State private var dk13vResult: String = ""
    @State private var dk13vSending: Bool = false
    @State private var dk13vCopied: Bool = false
    @State private var dk64Result: String = ""
    @State private var dk64Sending: Bool = false
    @State private var dk64Copied: Bool = false
    @State private var dk62Result: String = ""
    @State private var dk62Sending: Bool = false
    @State private var dk62Copied: Bool = false
    @State private var dk01Result: String = ""
    @State private var dk01Sending: Bool = false
    @State private var dk01Copied: Bool = false
    @State private var dk01fResult: String = ""
    @State private var dk01fSending: Bool = false
    @State private var dk01fCopied: Bool = false
    @State private var dk13nResult: String = ""
    @State private var dk13nSending: Bool = false
    @State private var dk13nCopied: Bool = false
    @State private var dk62nResult: String = ""
    @State private var dk62nSending: Bool = false
    @State private var dk62nCopied: Bool = false
    @State private var dkLiveResult: String = ""
    @State private var dkLiveBusyLabel: String = ""
    @State private var dkLiveCopied: Bool = false

    private var sortedDevices: [BleProbe.Found] {
        probe.devices.sorted {
            let a = $0.name.hasPrefix("CHR"), b = $1.name.hasPrefix("CHR")
            if a != b { return a }
            return $0.rssi > $1.rssi
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("站在车边 1 米内，点开始扫描。名字以 CHR 开头的就是车的蓝牙模块（已自动置顶标绿）。点它连接，看它开放了哪些服务；最后点「复制报告」把结果粘贴发我。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                    .padding(.horizontal, 4)

                HStack(spacing: 10) {
                    Button(probe.scanning ? "停止扫描" : "开始扫描") {
                        probe.scanning ? probe.stopScan() : probe.startScan()
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                    .buttonStyle(PressableButtonStyle())
                    Text(probe.stateText)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                    Spacer()
                    if probe.connectedName != nil {
                        Button("断开") { probe.disconnect() }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.redSoft)
                            .buttonStyle(PressableButtonStyle())
                    }
                }

                if !probe.devices.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("发现的设备（\(probe.devices.count)）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.dimText)
                            .tracking(1.2)
                            .padding(.leading, 4)
                        ForEach(sortedDevices) { d in
                            deviceRow(d)
                        }
                    }
                }

                if let name = probe.connectedName {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("已连接：\(name)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.dimText)
                            .tracking(1.2)
                            .padding(.leading, 4)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(probe.gattLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Color.titanium)
                            }
                            if probe.gattLines.isEmpty {
                                Text("枚举中…")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.dimText)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                    }
                }

                if probe.connectedName != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("复放实验（蓝牙钥匙）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.dimText)
                            .tracking(1.2)
                            .padding(.leading, 4)
                        Text("把官方 App 建钥匙抓包的 6 条帧原样重发给车，逐步看车应答，定位会话卡在哪一步。只对自己的车操作；发帧可能弹出系统配对框，在框里照常输入配对码即可。")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.dimText)
                            .padding(.horizontal, 4)
                        Button {
                            probe.startReplay()
                        } label: {
                            HStack {
                                Spacer()
                                Text(probe.replayRunning ? "复放进行中…" : "开始复放")
                                    .font(.system(size: 15, weight: .semibold))
                                Spacer()
                            }
                            .foregroundStyle(Color.softWhite)
                            .padding(.vertical, 13)
                            .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(PressableButtonStyle())
                        .disabled(!probe.hasKeyChars || probe.replayRunning)
                        .opacity((!probe.hasKeyChars || probe.replayRunning) ? 0.45 : 1)
                        if !probe.hasKeyChars {
                            Text("还没发现 FFF1 / FFF2 特征，等上方枚举完成再开始。")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.dimText)
                                .padding(.horizontal, 4)
                        }
                        if !probe.replayLines.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(probe.replayLines.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(Color.titanium)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("DKtrans 实测")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .tracking(1.2)
                        .padding(.leading, 4)
                    Text("op 00 只读测试，请求已预置（签名日期 2026-11-29，当天有效）。点发送，把结果复制发我。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                    Button {
                        dkSending = true
                        dkCopied = false
                        Task {
                            let r = await DkTest.send()
                            dkResult = r
                            dkSending = false
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(dkSending ? "发送中…" : "发送测试")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.softWhite)
                        .padding(.vertical, 13)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(dkSending)
                    .opacity(dkSending ? 0.45 : 1)
                    if !dkResult.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dkResult)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.titanium)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                            Button {
                                UIPasteboard.general.string = dkResult
                                dkCopied = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(dkCopied ? "已复制" : "复制结果")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Color.softWhite)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("op 13 权限查询")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .tracking(1.2)
                        .padding(.leading, 4)
                    Text("只读查询车辆钥匙权限串（op 62 签发的前置数据）。请求已预置，签名日期 2026-11-29，当天有效。点发送，把结果复制发我。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                    Button {
                        dk13Sending = true
                        dk13Copied = false
                        Task {
                            let r = await DkTest13.send()
                            dk13Result = r
                            dk13Sending = false
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(dk13Sending ? "发送中…" : "发送查询")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.softWhite)
                        .padding(.vertical, 13)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(dk13Sending)
                    .opacity(dk13Sending ? 0.45 : 1)
                    if !dk13Result.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dk13Result)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.titanium)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                            Button {
                                UIPasteboard.general.string = dk13Result
                                dk13Copied = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(dk13Copied ? "已复制" : "复制结果")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Color.softWhite)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("op 13 权限查询（仅 VIN）")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .tracking(1.2)
                        .padding(.leading, 4)
                    Text("修正版：只带 VIN 一个字段。只读。请求已预置，签名日期 2026-11-29，当天有效。点发送，把结果复制发我。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                    Button {
                        dk13vSending = true
                        dk13vCopied = false
                        Task {
                            let r = await DkTest13v.send()
                            dk13vResult = r
                            dk13vSending = false
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(dk13vSending ? "发送中…" : "发送查询")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.softWhite)
                        .padding(.vertical, 13)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(dk13vSending)
                    .opacity(dk13vSending ? 0.45 : 1)
                    if !dk13vResult.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dk13vResult)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.titanium)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                            Button {
                                UIPasteboard.general.string = dk13vResult
                                dk13vCopied = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(dk13vCopied ? "已复制" : "复制结果")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Color.softWhite)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("op 64 设备证书申请")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .tracking(1.2)
                        .padding(.leading, 4)
                    Text("写操作：用我们自生成的密钥对向 CA 申请设备证书，成功会给车辆新增一张证书。请求已预置，签名日期 2026-11-29，当天有效。点发送，把结果复制发我。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                    Button {
                        dk64Sending = true
                        dk64Copied = false
                        Task {
                            let r = await DkTest64.send()
                            dk64Result = r
                            dk64Sending = false
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(dk64Sending ? "发送中…" : "发送申请")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.softWhite)
                        .padding(.vertical, 13)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(dk64Sending)
                    .opacity(dk64Sending ? 0.45 : 1)
                    if !dk64Result.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dk64Result)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.titanium)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                            Button {
                                UIPasteboard.general.string = dk64Result
                                dk64Copied = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(dk64Copied ? "已复制" : "复制结果")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Color.softWhite)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("op 62 证书签发")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .tracking(1.2)
                        .padding(.leading, 4)
                    Text("写操作：提交设备+车辆 CSR 向 CA 签发我们自己的钥匙证书，成功会给车辆新增一张证书。kpre 已由 op 13 服务端回执确认。请求已预置，签名日期 2026-11-29，当天有效。点发送，把结果复制发我。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                    Button {
                        dk62Sending = true
                        dk62Copied = false
                        Task {
                            let r = await DkTest62.send()
                            dk62Result = r
                            dk62Sending = false
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(dk62Sending ? "发送中…" : "发送签发")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.softWhite)
                        .padding(.vertical, 13)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(dk62Sending)
                    .opacity(dk62Sending ? 0.45 : 1)
                    if !dk62Result.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dk62Result)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.titanium)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                            Button {
                                UIPasteboard.general.string = dk62Result
                                dk62Copied = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(dk62Copied ? "已复制" : "复制结果")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Color.softWhite)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("op 01 启用钥匙记录")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .tracking(1.2)
                        .padding(.leading, 4)
                    Text("编排的第一步：向服务端启用钥匙记录、领取 keyId（写操作，只动服务端记录，不碰车端、不碰现有钥匙）。请求已预置，签名日期 2026-11-29，当天有效。点发送，把结果复制发我。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                    Button {
                        dk01Sending = true
                        dk01Copied = false
                        Task {
                            let r = await DkTest01.send()
                            dk01Result = r
                            dk01Sending = false
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(dk01Sending ? "发送中…" : "发送启用")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.softWhite)
                        .padding(.vertical, 13)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(dk01Sending)
                    .opacity(dk01Sending ? 0.45 : 1)
                    if !dk01Result.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dk01Result)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.titanium)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                            Button {
                                UIPasteboard.general.string = dk01Result
                                dk01Copied = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(dk01Copied ? "已复制" : "复制结果")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Color.softWhite)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("op 01 启用钥匙记录（新设备身份）")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .tracking(1.2)
                        .padding(.leading, 4)
                    Text("同一 op 01，但 deviceId 与 teeUUID（TA 密钥）全部换成新生成的，其余参数与上一段逐字相同——测服务端对「车辆已绑定」的判定是否按设备身份走。请求已预置，签名日期 2026-11-29，当天有效。点发送，把结果复制发我。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                    Button {
                        dk01fSending = true
                        dk01fCopied = false
                        Task {
                            let r = await DkTest01f.send()
                            dk01fResult = r
                            dk01fSending = false
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(dk01fSending ? "发送中…" : "发送启用（新设备）")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.softWhite)
                        .padding(.vertical, 13)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(dk01fSending)
                    .opacity(dk01fSending ? 0.45 : 1)
                    if !dk01fResult.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dk01fResult)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.titanium)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                            Button {
                                UIPasteboard.general.string = dk01fResult
                                dk01fCopied = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(dk01fCopied ? "已复制" : "复制结果")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Color.softWhite)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }


                VStack(alignment: .leading, spacing: 10) {
                    Text("op 13 权限查询（新记录）")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .tracking(1.2)
                        .padding(.leading, 4)
                    Text("用 v105 新建记录的 keyId 查它的权限串 kpre（WithKeyId 变体，只读），与 op 62 构造用的 FFFFFFFFFFFF 对账。请求已预置，签名日期 2026-11-29，当天有效。点发送，把结果复制发我。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                    Button {
                        dk13nSending = true
                        dk13nCopied = false
                        Task {
                            let r = await DkTest13n.send()
                            dk13nResult = r
                            dk13nSending = false
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(dk13nSending ? "发送中…" : "查询权限（新记录）")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.softWhite)
                        .padding(.vertical, 13)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(dk13nSending)
                    .opacity(dk13nSending ? 0.45 : 1)
                    if !dk13nResult.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dk13nResult)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.titanium)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                            Button {
                                UIPasteboard.general.string = dk13nResult
                                dk13nCopied = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(dk13nCopied ? "已复制" : "复制结果")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Color.softWhite)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("op 62 证书签发（新设备）")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .tracking(1.2)
                        .padding(.leading, 4)
                    Text("写操作：为新设备记录提交设备+车辆 CSR 向 CA 签发证书，CSR 用新记录现生成的 EC 密钥对所制，成功会给车辆新增一张证书。请求已预置，签名日期 2026-11-29，当天有效。点发送，把结果复制发我。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                    Button {
                        dk62nSending = true
                        dk62nCopied = false
                        Task {
                            let r = await DkTest62n.send()
                            dk62nResult = r
                            dk62nSending = false
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(dk62nSending ? "发送中…" : "发送签发（新设备）")
                                .font(.system(size: 15, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(Color.softWhite)
                        .padding(.vertical, 13)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(dk62nSending)
                    .opacity(dk62nSending ? 0.45 : 1)
                    if !dk62nResult.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dk62nResult)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.titanium)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                            Button {
                                UIPasteboard.general.string = dk62nResult
                                dk62nCopied = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(dk62nCopied ? "已复制" : "复制结果")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Color.softWhite)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("DKtrans 每日可测（运行时签名）")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .tracking(1.2)
                        .padding(.leading, 4)
                    Text("同一批请求的运行时签名版：日期、签名、Nonce 点按时按当天现算，不受预构造日期限制，每天可测。op 01 / op 62 是写操作，op 13 / op 14 / op 64 / op 31 只读。响应带 resData 时自动解密附在末尾。最后三颗是对照测试：异 VIN（只换参数里的 vinNo）、改制造商（只改 CompanyId 请求头）、op 31 重下载。点按钮，把结果复制发我。")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                    dkLiveButton(op: "01", label: "op 01（新设备）", params: DkLive.params01)
                    dkLiveButton(op: "13", label: "op 13 权限（VIN）", params: DkLive.params13)
                    dkLiveButton(op: "62", label: "op 62 签发（新设备）", params: DkLive.params62)
                    dkLiveButton(op: "64", label: "op 64 下载（新设备 CSR）", params: DkLive.params64)
                    dkLiveButton(op: "14", label: "op 14 权限（新记录）", params: DkLive.params14)
                    dkLiveButton(op: "62", label: "op 62 签发（异 VIN 对照）", params: DkLive.params62FakeVin)
                    dkLiveButton(op: "62", label: "op 62 签发（改制造商对照）", params: DkLive.params62,
                                 overrides: ["companyid": "2"])
                    dkLiveButton(op: "31", label: "op 31 重下载（新设备）", params: DkLive.params01)
                    dkLiveButton(op: "60", label: "op 60 证书链（根）", params: DkLive.params60Root)
                    dkLiveButton(op: "60", label: "op 60 证书链（OEM）", params: DkLive.params60OEM)
                    if !dkLiveResult.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dkLiveResult)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Color.titanium)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
                            Button {
                                UIPasteboard.general.string = dkLiveResult
                                dkLiveCopied = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(dkLiveCopied ? "已复制" : "复制结果")
                                        .font(.system(size: 15, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Color.softWhite)
                                .padding(.vertical, 13)
                                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }

                Button {
                    UIPasteboard.general.string = probe.report()
                    copied = true
                } label: {
                    HStack {
                        Spacer()
                        Text(copied ? "已复制，去粘贴发我" : "复制报告")
                            .font(.system(size: 15, weight: .semibold))
                        Spacer()
                    }
                    .foregroundStyle(Color.softWhite)
                    .padding(.vertical, 13)
                    .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                    .contentShape(Capsule())
                }
                .buttonStyle(PressableButtonStyle())
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 14)
            .padding(.bottom, 34)
        }
        .onDisappear {
            probe.stopScan()
            probe.disconnect()
        }
    }

    private func dkLiveButton(op: String, label: String, params: String,
                              overrides: [String: String] = [:]) -> some View {
        Button {
            dkLiveBusyLabel = label
            dkLiveCopied = false
            Task {
                let r = await DkLive.sendLive(operation: op, parametersHex: params,
                                              headerOverrides: overrides)
                dkLiveResult = r
                dkLiveBusyLabel = ""
            }
        } label: {
            HStack {
                Spacer()
                Text(dkLiveBusyLabel == label ? "发送中…" : label)
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(Color.softWhite)
            .padding(.vertical, 13)
            .background(Capsule().fill(Color.softWhite.opacity(0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!dkLiveBusyLabel.isEmpty)
        .opacity(dkLiveBusyLabel == label ? 0.45 : 1)
    }

    private func deviceRow(_ d: BleProbe.Found) -> some View {
        Button { probe.connect(d) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(d.name)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.softWhite)
                        if d.name.hasPrefix("CHR") {
                            Text("疑似车辆")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.mint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.mint.opacity(0.14)))
                        }
                    }
                    Text("RSSI \(d.rssi) dBm\(d.serviceUUIDs.isEmpty ? "" : " · 广播服务 \(d.serviceUUIDs.count) 个")")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dimText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PressableButtonStyle())
    }
}
