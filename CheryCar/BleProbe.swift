import Foundation
import Combine
import CoreBluetooth

/// BLE 近车探针（v219 新增）：在蓝牙钥匙探针页第二区跑一条
/// 最小可验证链 B1–B4，全程不依赖英吉斯 native TA 算法：
/// B1 扫描 FFF0 服务 UUID（同时记录广播名含本车 VIN 的设备）
/// → B2 连接并全量发现服务/特征，与定版 UUID 表逐项对照 →
/// B3 订阅 FFF2 / FFE1 通知（写 CCCD），静置观察 10 秒 →
/// B4 按定版帧格式发明文 BleGetRTCRandomRequest
/// （msgId 0x0A，body = VIN 的 ASCII 字节）试探车端应答 →
/// B5（v225 新增）读 FFE1 / FFF2 值、诱导系统配对后以
/// serial=2 重试 B4，判别「未绑定不理」与「RTC 需认证
/// 上下文」两嫌疑（真车两跑 B4 均无 0x90 应答后的跟进）。
/// 止步于认证前：S1 认证包（msgId 0x02）由英吉斯 native TA
/// 铸造，算法待解（已知阻塞，非失败）。本类绝不发任何
/// 认证 / 会话 / 绑定帧（0x02 / 0x03 / 1355 / 1356 一律不碰）。
/// 仅前台使用：页面退出（stop）即停扫并断开连接。
final class BleProbe: NSObject, ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var logText: String?

    // MARK: - 定版 UUID（星粉 Ingeek SDK 静态定版，bt_anatomy_full.md C 节）
    // FFF0 主服务：FFF1 写特征（控制通道）/ FFF2 通知特征（回传通道）
    // FFE0 配对状态服务：FFE1 配对状态特征
    // FFA0 STB 配置服务：FFA1 / FFA2
    // CCCD = 2902
    private static let svcMain = CBUUID(string: "FFF0")
    private static let chrWrite = CBUUID(string: "FFF1")
    private static let chrNotify = CBUUID(string: "FFF2")
    private static let svcPair = CBUUID(string: "FFE0")
    private static let chrPair = CBUUID(string: "FFE1")
    private static let svcStb = CBUUID(string: "FFA0")
    private static let chrStb1 = CBUUID(string: "FFA1")
    private static let chrStb2 = CBUUID(string: "FFA2")
    private static let cccd = CBUUID(string: "2902")

    private struct ExpectedChar {
        let uuid: CBUUID
        let label: String
    }
    private struct ExpectedService {
        let uuid: CBUUID
        let label: String
        let chars: [ExpectedChar]
        let optional: Bool
    }
    private static let expected: [ExpectedService] = [
        ExpectedService(uuid: svcMain, label: "主服务（Ingeek 主通道）", chars: [
            ExpectedChar(uuid: chrWrite, label: "写特征 · 控制通道"),
            ExpectedChar(uuid: chrNotify, label: "通知特征 · 回传通道"),
        ], optional: false),
        ExpectedService(uuid: svcPair, label: "配对状态服务", chars: [
            ExpectedChar(uuid: chrPair, label: "配对状态特征"),
        ], optional: false),
        ExpectedService(uuid: svcStb, label: "STB 配置服务（从通道，第一版可缺）", chars: [
            ExpectedChar(uuid: chrStb1, label: "STB 特征 1"),
            ExpectedChar(uuid: chrStb2, label: "STB 特征 2"),
        ], optional: true),
    ]

    private enum Step {
        case idle, waitPower, scanFiltered, scanFallback, connecting
        case discovering, subscribing, observing, writing, waitResponse
        case b5Reads, b5PairWait, done
    }

    private var step: Step = .idle
    private var vin = ""
    private var central: CBCentralManager?
    private var target: CBPeripheral?
    private var charsByUUID: [CBUUID: CBCharacteristic] = [:]
    private var servicesFound: [CBService] = []
    private var pendingCharDiscovery = 0
    private var pendingDescriptorDiscovery = 0
    private var notifyConfirmed: Set<CBUUID> = []
    private var candidates: [(peripheral: CBPeripheral, name: String, rssi: Int)] = []
    private var frameSerial: UInt16 = 1
    /// 帧发送/解析日志前缀：B4 首发为 "B4"，B5 配对后重试为 "B5重试"。
    private var probeLabel = "B4"
    private var fragHead: Data?
    private var fragBody = Data()
    private var got90 = false
    private var closing = false

    private var lines: [String] = []
    private var timers: [DispatchWorkItem] = []

    private let tsFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    // MARK: - 对外入口

    func start(vin: String) {
        guard !running else { return }
        cancelTimers()
        lines = []
        self.vin = vin
        step = .waitPower
        closing = false
        got90 = false
        fragHead = nil
        fragBody = Data()
        charsByUUID = [:]
        servicesFound = []
        candidates = []
        notifyConfirmed = []
        frameSerial = 1
        probeLabel = "B4"
        running = true
        log("==== 近车探针（BLE）B1–B5 ====")
        log("VIN: \(vin)")
        log("范围：扫描 → 连接发现 → 订阅观察 → 只读试探（RTC 随机数请求）→ 配对判别（读 FFE1/FFF2 + 诱导系统配对后重试 RTC 请求）。不发认证/会话/绑定帧；止步于认证前（S1 认证包由英吉斯 native TA 铸造，算法待解，已知阻塞）。")
        log("正在初始化蓝牙…")
        publish()
        central = CBCentralManager(delegate: self, queue: .main)
        schedule(after: 6) { [weak self] in
            guard let self, self.step == .waitPower else { return }
            self.log("蓝牙状态 6 秒内未就绪（可能未授权/未开启），结束。")
            self.finish()
        }
    }

    /// 页面退出或手动停止：停扫 + 断开。
    func stop() {
        guard running else { return }
        closing = true
        cancelTimers()
        central?.stopScan()
        if let target {
            central?.cancelPeripheralConnection(target)
        }
        log("已停止（页面退出/手动停止），已断开连接。")
        step = .done
        running = false
        publish()
    }

    // MARK: - 日志

    private func log(_ s: String) {
        lines.append("[\(tsFormatter.string(from: Date()))] \(s)")
    }

    private func publish() {
        logText = lines.joined(separator: "\n")
    }

    private func hex(_ d: Data) -> String {
        d.map { String(format: "%02X", $0) }.joined()
    }

    private func schedule(after seconds: TimeInterval, _ block: @escaping () -> Void) {
        let item = DispatchWorkItem(block: block)
        timers.append(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }
}

// MARK: - CBCentralManagerDelegate

extension BleProbe: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            log("蓝牙已就绪（poweredOn）。")
            beginScanFiltered()
        case .poweredOff:
            log("蓝牙未开启（poweredOff），结束。请打开蓝牙后重试。")
            finish()
        case .unauthorized:
            log("蓝牙未授权（unauthorized）：请到系统设置给本 App 蓝牙权限后重试。结束。")
            finish()
        case .unsupported:
            log("本机不支持 BLE（unsupported），结束。")
            finish()
        case .resetting:
            log("蓝牙正在重置（resetting），等待就绪…")
        case .unknown:
            log("蓝牙状态未知（unknown），等待就绪…")
        @unknown default:
            log("蓝牙状态变化：\(central.state.rawValue)")
        }
        publish()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard step == .scanFiltered || step == .scanFallback else { return }
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = advName ?? peripheral.name ?? "(无名)"
        let advServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let advertisesFFF0 = advServices.contains(Self.svcMain)
        let nameHasVIN = !vin.isEmpty && name.contains(vin)
        if step == .scanFiltered {
            // 带 FFF0 过滤的扫描：回调到的都是广播了 FFF0 的设备
            log("B1 扫到 FFF0 设备：name=\(name) RSSI=\(RSSI.intValue) 广播名含 VIN: \(nameHasVIN ? "是 ✓" : "否")")
            dumpAdvertisement(advertisementData)
            if !candidates.contains(where: { $0.peripheral.identifier == peripheral.identifier }) {
                candidates.append((peripheral, name, RSSI.intValue))
            }
            if nameHasVIN {
                log("B1 命中：广播名含本车 VIN，停扫并连接。")
                connect(peripheral)
            }
        } else {
            // 兜底无过滤扫描：只记录广播名含 VIN 或广播 FFF0 的设备
            guard nameHasVIN || advertisesFFF0 else { return }
            log("B1（兜底扫描）候选：name=\(name) RSSI=\(RSSI.intValue) 广播名含 VIN: \(nameHasVIN ? "是 ✓" : "否") 广播 FFF0: \(advertisesFFF0 ? "是" : "否")")
            dumpAdvertisement(advertisementData)
            if !candidates.contains(where: { $0.peripheral.identifier == peripheral.identifier }) {
                candidates.append((peripheral, name, RSSI.intValue))
            }
            if nameHasVIN {
                log("B1 命中：广播名含本车 VIN，停扫并连接。")
                connect(peripheral)
            }
        }
        publish()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard step == .connecting else { return }
        log("B2 已连接：\(peripheral.name ?? "(无名)")（identifier \(peripheral.identifier.uuidString)）")
        step = .discovering
        log("B2 开始全量发现服务…")
        schedule(after: 20) { [weak self] in
            guard let self, self.step == .discovering else { return }
            self.log("B2 发现超时（20 秒未完成），结束。")
            self.finish()
        }
        peripheral.discoverServices(nil)
        publish()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        log("B2 连接失败：\(error?.localizedDescription ?? "未知错误")")
        finish()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if closing || step == .done || step == .idle { return }
        if step == .b5Reads || step == .b5PairWait {
            log("B5 期间连接断开（可能与配对流程有关）。")
        }
        log("连接已断开\(error.map { "（\($0.localizedDescription)）" } ?? "")，结束。")
        finish()
    }
}

// MARK: - CBPeripheralDelegate

extension BleProbe: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            log("B2 发现服务出错：\(error.localizedDescription)")
            finish()
            return
        }
        servicesFound = peripheral.services ?? []
        log("B2 发现服务 \(servicesFound.count) 个：\(servicesFound.map { $0.uuid.uuidString }.joined(separator: ", "))")
        if servicesFound.isEmpty {
            log("B2 无任何服务，结束。")
            finish()
            return
        }
        pendingCharDiscovery = servicesFound.count
        for svc in servicesFound {
            peripheral.discoverCharacteristics(nil, for: svc)
        }
        publish()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            log("B2 服务 \(service.uuid.uuidString) 发现特征出错：\(error.localizedDescription)")
        }
        let chars = service.characteristics ?? []
        for ch in chars {
            charsByUUID[ch.uuid] = ch
            let hasCCCD = (ch.descriptors ?? []).contains { $0.uuid == Self.cccd }
            log("B2 特征 \(service.uuid.uuidString)/\(ch.uuid.uuidString) properties=[\(propsString(ch.properties))] CCCD: \(hasCCCD ? "有（发现前）" : "待查")")
        }
        pendingDescriptorDiscovery += chars.count
        for ch in chars {
            peripheral.discoverDescriptors(for: ch)
        }
        pendingCharDiscovery -= 1
        checkDiscoveryDone()
        publish()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverDescriptorsFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            log("B2 特征 \(characteristic.uuid.uuidString) 发现描述符出错：\(error.localizedDescription)")
        } else {
            let descs = (characteristic.descriptors ?? []).map { $0.uuid.uuidString }
            let hasCCCD = (characteristic.descriptors ?? []).contains { $0.uuid == Self.cccd }
            log("B2 特征 \(characteristic.uuid.uuidString) 描述符: [\(descs.joined(separator: ", "))] CCCD 2902: \(hasCCCD ? "有 ✓" : "无")")
        }
        pendingDescriptorDiscovery -= 1
        checkDiscoveryDone()
        publish()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            log("B3 特征 \(characteristic.uuid.uuidString) 订阅失败：\(error.localizedDescription)")
        } else {
            log("B3 特征 \(characteristic.uuid.uuidString) 订阅状态：isNotifying=\(characteristic.isNotifying)")
            if characteristic.isNotifying {
                notifyConfirmed.insert(characteristic.uuid)
            }
        }
        checkSubscribeDone()
        publish()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            if step == .b5Reads || step == .b5PairWait {
                log("B5 读/更新 \(characteristic.uuid.uuidString) 出错：\(error.localizedDescription)")
            } else {
                log("RX \(characteristic.uuid.uuidString) 读取出错：\(error.localizedDescription)")
            }
            publish()
            return
        }
        guard let data = characteristic.value else { return }
        if step == .b5Reads || step == .b5PairWait {
            // B5 段：读值与 FFE1 通知变化都带 B5 锚点回显（原始 hex + 长度，语义不解读）
            if characteristic.uuid == Self.chrPair {
                log("B5 FFE1 值（\(data.count)B）: \(hex(data))")
            } else if characteristic.uuid == Self.chrNotify {
                log("B5 FFF2 值（\(data.count)B）: \(hex(data))")
            } else {
                log("RX ← \(characteristic.uuid.uuidString) (\(data.count)B): \(hex(data))")
            }
        } else {
            log("RX ← \(characteristic.uuid.uuidString) (\(data.count)B): \(hex(data))")
        }
        if step == .waitResponse && characteristic.uuid == Self.chrNotify {
            feedResponseChunk(data)
        }
        publish()
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.uuid == Self.chrWrite {
            if let error {
                log("\(probeLabel) FFF1 写入回调：失败（\(error.localizedDescription)）")
            } else {
                log("\(probeLabel) FFF1 写入回调：成功（withResponse 已确认）")
            }
        }
        publish()
    }
}

// MARK: - 流程推进

extension BleProbe {
    private func beginScanFiltered() {
        step = .scanFiltered
        log("--- B1 扫描（FFF0 服务 UUID 过滤，同时记录广播名含 VIN 的设备） ---")
        central?.scanForPeripherals(withServices: [Self.svcMain],
                                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        schedule(after: 6) { [weak self] in
            guard let self, self.step == .scanFiltered, !self.candidates.isEmpty else { return }
            let best = self.candidates.max(by: { $0.rssi < $1.rssi })!
            self.log("B1 6 秒内未见广播名含 VIN 的 FFF0 设备，按 RSSI 最强选定：\(best.name)（RSSI \(best.rssi)），连接。")
            self.connect(best.peripheral)
        }
        schedule(after: 12) { [weak self] in
            guard let self, self.step == .scanFiltered else { return }
            if self.candidates.isEmpty {
                self.log("B1 12 秒未扫到广播 FFF0 的设备，改无过滤扫描 8 秒找广播名含 VIN 的设备（车可能深睡/未广播服务 UUID）…")
                self.step = .scanFallback
                self.central?.stopScan()
                self.central?.scanForPeripherals(withServices: nil,
                                                 options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
                self.schedule(after: 8) { [weak self] in
                    guard let self, self.step == .scanFallback else { return }
                    if let best = self.candidates.max(by: { $0.rssi < $1.rssi }) {
                        self.log("B1 兜底扫描结束，按 RSSI 最强选定候选：\(best.name)（RSSI \(best.rssi)），连接。")
                        self.connect(best.peripheral)
                    } else {
                        self.log("B1 未扫到目标设备（FFF0 广播与 VIN 广播名均无）。可能：车辆深睡未广播——可先开车门/上电唤醒整车电后重试。结束。")
                        self.finish()
                    }
                }
            }
        }
    }

    private func connect(_ peripheral: CBPeripheral) {
        cancelTimers()
        central?.stopScan()
        target = peripheral
        peripheral.delegate = self
        step = .connecting
        log("B2 正在连接：\(peripheral.name ?? "(无名)")…")
        schedule(after: 10) { [weak self] in
            guard let self, self.step == .connecting else { return }
            self.log("B2 连接超时（10 秒），结束。")
            self.finish()
        }
        central?.connect(peripheral, options: nil)
        publish()
    }

    private func checkDiscoveryDone() {
        guard step == .discovering, pendingCharDiscovery <= 0, pendingDescriptorDiscovery <= 0 else { return }
        cancelTimers()
        log("--- B2 对照定版 UUID 表 ---")
        var foundServices = Set(servicesFound.map { $0.uuid })
        for exp in Self.expected {
            let svcHit = foundServices.contains(exp.uuid)
            log("\(exp.uuid.uuidString) \(exp.label): \(svcHit ? "✓ 命中" : (exp.optional ? "✗ 未发现（可选，跳过）" : "✗ 未发现"))")
            for ec in exp.chars {
                if let ch = charsByUUID[ec.uuid] {
                    let hasCCCD = (ch.descriptors ?? []).contains { $0.uuid == Self.cccd }
                    log("  \(ec.uuid.uuidString) \(ec.label): ✓ properties=[\(propsString(ch.properties))] CCCD 2902: \(hasCCCD ? "有 ✓" : "无")")
                } else {
                    log("  \(ec.uuid.uuidString) \(ec.label): ✗ 未发现")
                }
            }
        }
        let known = Set(Self.expected.flatMap { [$0.uuid] + $0.chars.map { $0.uuid } })
        let extras = servicesFound.filter { !known.contains($0.uuid) }
        if !extras.isEmpty {
            log("额外发现的服务：\(extras.map { $0.uuid.uuidString }.joined(separator: ", "))")
        }
        foundServices = []
        beginSubscribe()
    }

    private func beginSubscribe() {
        step = .subscribing
        log("--- B3 订阅观察（FFF2 / FFE1，静置 10 秒） ---")
        guard let peripheral = target else { finish(); return }
        var subscribed: [String] = []
        for uuid in [Self.chrNotify, Self.chrPair] {
            if let ch = charsByUUID[uuid], ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: ch)
                subscribed.append(uuid.uuidString)
                log("B3 订阅 \(uuid.uuidString)（写 CCCD 开 notify）…")
            } else if charsByUUID[uuid] != nil {
                log("B3 \(uuid.uuidString) 不支持 notify/indicate，跳过订阅。")
            } else {
                log("B3 \(uuid.uuidString) 不存在，跳过订阅。")
            }
        }
        if subscribed.isEmpty {
            log("B3 无可订阅特征，直接进入 B4。")
            beginReadProbe()
            return
        }
        schedule(after: 3) { [weak self] in
            guard let self, self.step == .subscribing else { return }
            self.step = .observing
            self.log("B3 观察中（10 秒），等待车端主动下发…")
            self.publish()
            self.schedule(after: 10) { [weak self] in
                guard let self, self.step == .observing else { return }
                self.log("B3 观察结束。")
                self.beginReadProbe()
            }
        }
    }

    private func checkSubscribeDone() {
        // 订阅确认回调只作记录；观察期由 beginSubscribe 的定时器推进
    }

    private func beginReadProbe() {
        log("--- B4 只读试探（BleGetRTCRandomRequest，明文） ---")
        guard charsByUUID[Self.chrWrite] != nil,
              charsByUUID[Self.chrNotify] != nil else {
            log("B4 缺 FFF1 写特征或 FFF2 通知特征，无法试探，结束。")
            finish()
            return
        }
        probeLabel = "B4"
        frameSerial = 1
        sendRTCFrame()
        schedule(after: 8) { [weak self] in
            guard let self, self.step == .waitResponse else { return }
            if self.got90 {
                self.log("B4 小结：已收到 0x90 应答 ✓（车端 Ingeek 协议栈在 FFF0 上应答了我们的帧）。")
            } else {
                self.log("B4 小结：8 秒内未收到 0x90 应答。判读：GATT 版本 V0/V1 对 RTC 请求 msgId 同为 0x0A 无差异；可能车端深睡（需 FFA0 唤醒或开车门唤醒整车电）或该请求需先经配对/认证上下文。原始帧已全量回显，可离线对账。")
            }
            self.beginB5()
        }
        publish()
    }

    /// 发送一帧明文 BleGetRTCRandomRequest（msgId 0x0A，body = VIN ASCII）。
    /// B4 首发（serial=1）与 B5 配对后重试（serial=2）共用；日志前缀由 probeLabel 区分。
    private func sendRTCFrame() {
        guard let peripheral = target,
              let fff1 = charsByUUID[Self.chrWrite] else { return }
        step = .writing
        let vinBytes = [UInt8](vin.utf8)
        var frame = Data()
        frame.append(0x0A) // msgId: BleGetRTCRandomRequest
        frame.append(0xA1) // msgUnicode: 单包
        frame.append(UInt8((vinBytes.count >> 8) & 0xFF))
        frame.append(UInt8(vinBytes.count & 0xFF))
        frame.append(UInt8((frameSerial >> 8) & 0xFF))
        frame.append(UInt8(frameSerial & 0xFF))
        frame.append(contentsOf: vinBytes)
        let writeType: CBCharacteristicWriteType = fff1.properties.contains(.write) ? .withResponse : .withoutResponse
        let maxWith = peripheral.maximumWriteValueLength(for: .withResponse)
        let maxWithout = peripheral.maximumWriteValueLength(for: .withoutResponse)
        log("\(probeLabel) 帧（\(frame.count)B）: msgId=0x0A unicode=0xA1 bodyLen=\(vinBytes.count) serial=\(frameSerial) body=VIN ASCII")
        log("\(probeLabel) FFF1 写类型：选 \(writeType == .withResponse ? "withResponse（properties 含 write）" : "withoutResponse（properties 仅 writeNoResp）")；maximumWriteValueLength withResponse=\(maxWith) withoutResponse=\(maxWithout)")
        log("TX → FFF1 (\(frame.count)B): \(hex(frame))")
        step = .waitResponse
        peripheral.writeValue(frame, for: fff1, type: writeType)
        publish()
    }

    // MARK: - B5 配对判别（v225 新增）

    /// B5：读 FFE1 / FFF2 值 → 诱导系统配对（再读一次 FFE1）→ 等 15 秒
    /// → 以 serial=2 重试 B4。判别「未绑定不理」与「RTC 需认证上下文」。
    /// 本段只有读与配对诱导，不发任何认证 / 会话 / 绑定帧。
    private func beginB5() {
        step = .b5Reads
        log("--- B5 配对判别（读 FFE1/FFF2 → 诱导系统配对 → 重试 B4） ---")
        guard let peripheral = target else {
            log("B5 无连接目标，结束。")
            finish()
            return
        }
        if let ffe1 = charsByUUID[Self.chrPair] {
            log("B5 读 FFE1（配对状态）值…")
            peripheral.readValue(for: ffe1)
        } else {
            log("B5 FFE1 不存在，跳过读取。")
        }
        schedule(after: 2.5) { [weak self] in
            guard let self, self.step == .b5Reads, let peripheral = self.target else { return }
            if let fff2 = self.charsByUUID[Self.chrNotify] {
                self.log("B5 读 FFF2 值…")
                peripheral.readValue(for: fff2)
            } else {
                self.log("B5 FFF2 不存在，跳过读取。")
            }
            self.publish()
        }
        schedule(after: 5) { [weak self] in
            guard let self, self.step == .b5Reads else { return }
            self.beginB5Pairing()
        }
        publish()
    }

    private func beginB5Pairing() {
        step = .b5PairWait
        log("B5 诱导系统配对：再次读 FFE1（访问可能要求加密的特征会触发 iOS 系统配对对话框）。")
        log("B5 提示：若系统弹出配对对话框，请点「配对」；若对话框要求输入配对码——不要猜码、不要输入，记下提示原话回报。")
        guard let peripheral = target else {
            log("B5 无连接目标，结束。")
            finish()
            return
        }
        if let ffe1 = charsByUUID[Self.chrPair] {
            peripheral.readValue(for: ffe1)
            log("B5 已发起配对诱导读 FFE1，等待 15 秒（期间连接/订阅状态变化全量回显）…")
        } else {
            log("B5 FFE1 不存在，无法诱导配对，直接进入重试。")
        }
        publish()
        schedule(after: 15) { [weak self] in
            guard let self, self.step == .b5PairWait else { return }
            self.log("B5 配对等待结束，进入重试 B4。")
            self.beginB4Retry()
        }
    }

    private func beginB4Retry() {
        log("--- B5 重试 B4（配对尝试后，serial=2） ---")
        guard charsByUUID[Self.chrWrite] != nil,
              charsByUUID[Self.chrNotify] != nil else {
            log("B5 重试缺 FFF1 写特征或 FFF2 通知特征，结束。")
            log("止步声明：本版止步于认证前——S1 认证包（msgId 0x02）由英吉斯 native TA 铸造，算法待解，属已知阻塞，非失败。")
            finish()
            return
        }
        probeLabel = "B5重试"
        frameSerial = 2
        got90 = false
        fragHead = nil
        fragBody = Data()
        sendRTCFrame()
        schedule(after: 8) { [weak self] in
            guard let self, self.step == .waitResponse else { return }
            if self.got90 {
                self.log("B5 小结：配对尝试后重试收到 0x90 应答 ✓ —— 配对是 B4（明文 RTC 请求）的前置条件，车端对未绑定 central 不理。")
            } else {
                self.log("B5 小结：配对尝试后重试仍未收到 0x90 应答。「未绑定不理」与「RTC 请求需认证上下文」两嫌疑仍未分开；明文试探到此为止，下一步是会话复刻（encKey 解包），而非继续明文试探。")
            }
            self.log("止步声明：本版止步于认证前——S1 认证包（msgId 0x02）由英吉斯 native TA 铸造，算法待解，属已知阻塞，非失败。")
            self.finish()
        }
        publish()
    }

    /// 应答组包/解析：处理单包与分片（0xF0 首片 / 0x01 末片）。
    /// B4 首发与 B5 重试共用，日志前缀由 probeLabel 区分。
    private func feedResponseChunk(_ data: Data) {
        guard data.count >= 2 else { return }
        let unicode = data[1]
        if unicode == 0xA1 {
            tryParseFrame(data, source: "单包")
        } else if unicode == 0xF0 {
            fragHead = data.subdata(in: 0..<min(6, data.count))
            fragBody = data.count > 6 ? data.subdata(in: 6..<data.count) : Data()
            log("\(probeLabel) 分片：收到首片（unicode=0xF0），已缓存 body \(fragBody.count)B，等待末片…")
        } else if unicode == 0x01 {
            guard fragHead != nil else {
                log("\(probeLabel) 分片：收到末片但无首片缓存，按单帧尝试解析。")
                tryParseFrame(data, source: "末片(无首片)")
                return
            }
            if data.count > 6 {
                fragBody.append(data.subdata(in: 6..<data.count))
            }
            var full = fragHead!
            // 回填 bodyLen 为组包后总长
            if full.count >= 4 {
                full[2] = UInt8((fragBody.count >> 8) & 0xFF)
                full[3] = UInt8(fragBody.count & 0xFF)
            }
            full.append(fragBody)
            fragHead = nil
            fragBody = Data()
            log("\(probeLabel) 分片组包完成：整帧 \(full.count)B: \(hex(full))")
            tryParseFrame(full, source: "组包")
        } else {
            log("\(probeLabel) 收到 unicode=0x\(String(format: "%02X", unicode)) 的帧，按单帧尝试解析。")
            tryParseFrame(data, source: "其他unicode")
        }
        publish()
    }

    private func tryParseFrame(_ frame: Data, source: String) {
        guard frame.count >= 6 else {
            log("\(probeLabel) 解析[\(source)]：帧长 \(frame.count)B < 6，非完整帧。")
            return
        }
        let msgId = frame[0]
        let bodyLen = (Int(frame[2]) << 8) | Int(frame[3])
        let serial = (Int(frame[4]) << 8) | Int(frame[5])
        log("\(probeLabel) 解析[\(source)]：msgId=0x\(String(format: "%02X", msgId)) bodyLen=\(bodyLen) msgSerialCode=\(serial) 帧实际 \(frame.count)B")
        guard msgId == 0x90 else {
            log("\(probeLabel) 解析[\(source)]：非 0x90 应答帧（msgId=0x\(String(format: "%02X", msgId))），仅记录。")
            return
        }
        got90 = true
        let body = frame.count > 6 ? frame.subdata(in: 6..<frame.count) : Data()
        if body.count >= 6 {
            let ansSerial = (Int(body[0]) << 8) | Int(body[1])
            let ansId = body[2]
            let stage = body[3]
            let res = body[4]
            let err = body[5]
            let rest = body.count > 6 ? body.subdata(in: 6..<body.count) : Data()
            log("\(probeLabel) BleBaseResponse 剥头：answerSerialCode=\(ansSerial)（我方 serial=\(frameSerial)，\(ansSerial == Int(frameSerial) ? "匹配 ✓" : "不匹配")） answerId=0x\(String(format: "%02X", ansId)) stage=\(stage) res=\(res) errCode=\(err) 后续数据(\(rest.count)B): \(hex(rest))")
        } else {
            log("\(probeLabel) 0x90 帧 body 仅 \(body.count)B，不足 BleBaseResponse 6B 头，仅记录原始帧。")
        }
    }

    private func dumpAdvertisement(_ adv: [String: Any]) {
        if let n = adv[CBAdvertisementDataLocalNameKey] as? String {
            log("  adv localName: \(n)")
        }
        if let u = adv[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            log("  adv serviceUUIDs: \(u.map { $0.uuidString }.joined(separator: ", "))")
        }
        if let m = adv[CBAdvertisementDataManufacturerDataKey] as? Data {
            log("  adv manufacturerData(\(m.count)B): \(hex(m))")
        }
        if let sd = adv[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            for (k, v) in sd {
                log("  adv serviceData[\(k.uuidString)]: \(hex(v))")
            }
        }
        if let t = adv[CBAdvertisementDataTxPowerLevelKey] {
            log("  adv txPower: \(t)")
        }
        if let c = adv[CBAdvertisementDataIsConnectable] as? NSNumber {
            log("  adv isConnectable: \(c.boolValue)")
        }
        if let o = adv[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID], !o.isEmpty {
            log("  adv overflowServiceUUIDs: \(o.map { $0.uuidString }.joined(separator: ", "))")
        }
    }

    private func propsString(_ p: CBCharacteristicProperties) -> String {
        var parts: [String] = []
        if p.contains(.broadcast) { parts.append("broadcast") }
        if p.contains(.read) { parts.append("read") }
        if p.contains(.writeWithoutResponse) { parts.append("writeNoResp") }
        if p.contains(.write) { parts.append("write") }
        if p.contains(.notify) { parts.append("notify") }
        if p.contains(.indicate) { parts.append("indicate") }
        if p.contains(.authenticatedSignedWrites) { parts.append("signedWrite") }
        if p.contains(.extendedProperties) { parts.append("extended") }
        if p.contains(.notifyEncryptionRequired) { parts.append("notifyEncReq") }
        if p.contains(.indicateEncryptionRequired) { parts.append("indicateEncReq") }
        return parts.isEmpty ? "(无)" : parts.joined(separator: ",")
    }

    private func cancelTimers() {
        timers.forEach { $0.cancel() }
        timers = []
    }

    private func finish() {
        cancelTimers()
        central?.stopScan()
        if let target {
            closing = true
            central?.cancelPeripheralConnection(target)
        }
        step = .done
        running = false
        log("==== 近车探针结束（连接已断开） ====")
        publish()
    }
}
