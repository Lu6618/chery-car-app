import SwiftUI
import CoreBluetooth

/// 蓝牙钥匙探针（v56）：扫描车辆 BLE 模块并枚举 GATT 结构，为「蓝牙钥匙」可行性取证。
/// 只做发现与读取：扫描广播（名称 / RSSI / 广播服务 / 厂商数据）→ 连接 → 列全服务与
/// 特征（UUID + 属性 + 可读值 + 通知回包）。页面底部「复制报告」把全部结果放进剪贴板，
/// Lu 粘贴给 Muse 判读协议复杂度。不写任何特征、不做配对。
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
        out.append("-- 日志 --")
        out.append(contentsOf: logLines)
        return out.joined(separator: "\n")
    }
}

extension BleProbe: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            stateText = "蓝牙已开启"
            if wantScan { beginScan() }
        case .poweredOff: stateText = "蓝牙已关闭（去系统设置打开）"
        case .unauthorized: stateText = "蓝牙权限被拒（系统设置 → 奇瑞车控 → 蓝牙 打开）"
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
            if p.contains(.read) { peripheral.readValue(for: c) }
            if p.contains(.notify) || p.contains(.indicate) { peripheral.setNotifyValue(true, for: c) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        let hex = characteristic.value?.map { String(format: "%02x", $0) }.joined() ?? "（空）"
        gattLines.append("  ← \(characteristic.uuid.uuidString) = \(hex)")
    }
}

struct BleProbeView: View {
    @StateObject private var probe = BleProbe()
    @State private var copied = false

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
