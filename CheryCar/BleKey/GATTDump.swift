#if BLUETOOTH_KEYS_ENABLED
import Foundation
import CoreBluetooth

/// 把车端真实的 GATT 结构导出来，同时把附近所有 `CHR*` 广播都列一遍。
///
/// 为什么要列全部：服务端登记的本车广播名是 `CHR + 12 位`，而车端 BLE 模块
/// 的后缀是随模块走的。如果它换了名（换模块、重置、固件更新都可能），
/// 主循环那个「名字完全相等」的匹配就永远打不中——表现就是「走到车边连不上」。
/// 所以这里必须同时回答两个问题：本车在不在广播里、它的 GATT 长什么样。
///
/// 只做「扫描 → 连接 → 列服务 → 列特征 → 断开」，不写特征、不触发配对、不发指令。
@objcMembers
final class GATTDump: NSObject {

    static let shared = GATTDump()

    private var central: CBCentralManager?
    private var target: CBPeripheral?
    private var lines: [String] = []
    private var seen: [String: (rssi: Int, services: [String], mf: String)] = [:]
    private var cached: [String: CBPeripheral] = [:]
    private var pendingServices = 0
    private var finished = false
    private var connecting = false
    private var completion: ((String) -> Void)?
    private var preferred = ""
    private var scanDeadline: Date = .distantFuture
    private var hardDeadline: Date = .distantFuture
    private var timer: Timer?

    /// - Parameters:
    ///   - preferred: 期望的本车全名。看到它就立刻连它；始终没看到就连信号最强的。
    ///   - seconds: 扫描窗口。
    func dump(preferred: String = "", seconds: TimeInterval = 10, completion: @escaping (String) -> Void) {
        self.completion = completion
        self.preferred = preferred.uppercased()
        lines = []
        seen = [:]
        cached = [:]
        finished = false
        connecting = false
        pendingServices = 0
        let now = Date()
        scanDeadline = now.addingTimeInterval(seconds)
        hardDeadline = now.addingTimeInterval(seconds + 20)

        lines.append("=== 车端 GATT 结构导出 ===")
        lines.append("时间 \(stamp())")
        lines.append("期望本车：\(self.preferred.isEmpty ? "(未提供)" : self.preferred)")
        lines.append("扫描窗口 \(Int(seconds)) 秒，之后连一台做枚举")
        lines.append("")

        NearbyKeeper.shared.pause()
        central = CBCentralManager(delegate: self, queue: nil)
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        guard !finished else { return }
        let now = Date()
        if now > hardDeadline {
            finish("超时。")
            return
        }
        if !connecting, now > scanDeadline {
            decideAndConnect()
        }
    }

    private func decideAndConnect() {
        guard !connecting else { return }
        connecting = true
        central?.stopScan()

        lines.append("### 附近的 CHR 设备（按信号排序）")
        if seen.isEmpty {
            lines.append("（一台都没有）")
        } else {
            for (name, info) in seen.sorted(by: { $0.value.rssi > $1.value.rssi }) {
                let mark = (name == preferred) ? "  ← 本车" : ""
                lines.append("\(name)  \(info.rssi) dBm\(mark)")
                if !info.services.isEmpty { lines.append("    广播服务: \(info.services.joined(separator: ", "))") }
                if !info.mf.isEmpty { lines.append("    厂商数据: \(info.mf)") }
            }
        }
        lines.append("")

        if !preferred.isEmpty, seen[preferred] == nil {
            lines.append("⚠️ 期望的本车广播名没有出现。")
            lines.append("   服务端登记的是 \(preferred)，车端当前广播的不是它；")
            lines.append("   而自动连接用的是「名字完全相等」，这种情况永远匹配不上。")
            lines.append("")
        }

        guard let (peripheral, name) = pickTarget() else {
            finish("没有可连接的目标。")
            return
        }
        lines.append("选取 \(name) 做 GATT 枚举…")
        lines.append("")
        target = peripheral
        peripheral.delegate = self
        central?.connect(peripheral, options: nil)
        hardDeadline = Date().addingTimeInterval(15)
    }

    private func pickTarget() -> (CBPeripheral, String)? {
        if !preferred.isEmpty, let p = cached[preferred] { return (p, preferred) }
        guard let best = cached.max(by: { (seen[$0.key]?.rssi ?? -999) < (seen[$1.key]?.rssi ?? -999) }) else {
            return nil
        }
        return (best.value, best.key)
    }

    private func finish(_ tail: String? = nil) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        if let tail { lines.append(tail) }
        if let p = target, p.state == .connected { central?.cancelPeripheralConnection(p) }
        central?.stopScan()
        central = nil
        target = nil
        cached = [:]
        NearbyKeeper.shared.resume()
        let text = lines.joined(separator: "\n")
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? Data(text.utf8).write(to: docs.appendingPathComponent("gatt-dump.txt"), options: .atomic)
        }
        completion?(text)
        completion = nil
    }

    private func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }
}

extension GATTDump: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            lines.append("开始扫描…")
            central.scanForPeripherals(withServices: nil,
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case .unauthorized:
            finish("蓝牙权限被拒绝。去「设置 → 隐私 → 蓝牙」打开。")
        case .poweredOff:
            finish("蓝牙未开启。")
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let name = (peripheral.name
                    ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
                    ?? "").uppercased()
        guard name.hasPrefix("CHR") else { return }

        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            .map(\.uuidString)
        let mf = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)?.hex ?? ""

        cached[name] = peripheral
        if let old = seen[name], old.rssi >= RSSI.intValue { return }
        seen[name] = (RSSI.intValue, services, mf)

        // 本车一出现就别等了，直接进枚举阶段。
        if !connecting, !preferred.isEmpty, name == preferred {
            scanDeadline = Date()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        lines.append("已连接，发现服务…（不写特征、不配对）")
        lines.append("")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        let name = (peripheral.name ?? "").uppercased()
        lines.append("连接 \(name) 失败：\(error?.localizedDescription ?? "未知")")
        // 换一台再试一次，避免恰好连的是邻居的车。
        if let next = cached.first(where: { $0.value.identifier != peripheral.identifier }) {
            target = next.value
            next.value.delegate = self
            lines.append("改连 \(next.key) 重试…")
            central.connect(next.value, options: nil)
        } else {
            finish("没有其他候选。")
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        if !finished {
            finish("被车端断开：\(error?.localizedDescription ?? "无错误信息")")
        }
    }
}

extension GATTDump: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            finish("发现服务失败：\(error.localizedDescription)")
            return
        }
        lines.append("### \(peripheral.name ?? "?") 的 GATT")
        let services = peripheral.services ?? []
        guard !services.isEmpty else {
            finish("车端没有暴露任何服务。")
            return
        }
        pendingServices = services.count
        lines.append("服务 \(services.count) 个")
        for s in services {
            lines.append("service \(s.uuid.uuidString)\(s.isPrimary ? " [primary]" : "")")
            peripheral.discoverCharacteristics(nil, for: s)
        }
        lines.append("")
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        if let error {
            lines.append("  发现特征失败（\(service.uuid.uuidString)）：\(error.localizedDescription)")
        } else if let chars = service.characteristics, !chars.isEmpty {
            for c in chars {
                var props: [String] = []
                let p = c.properties
                if p.contains(.read) { props.append("read") }
                if p.contains(.write) { props.append("write") }
                if p.contains(.writeWithoutResponse) { props.append("writeNR") }
                if p.contains(.notify) { props.append("notify") }
                if p.contains(.indicate) { props.append("indicate") }
                if p.contains(.broadcast) { props.append("broadcast") }
                if p.contains(.authenticatedSignedWrites) { props.append("signedWrite") }
                lines.append("  char \(c.uuid.uuidString)  [\(props.joined(separator: ","))]")
            }
        } else {
            lines.append("  （无特征）")
        }

        pendingServices -= 1
        if pendingServices <= 0 {
            lines.append("")
            finish("枚举完成。")
        }
    }
}

private extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

#endif
