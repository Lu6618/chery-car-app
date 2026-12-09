import Foundation
import CoreBluetooth
import Security

/// CoreBluetooth 链路：扫描 → 连接 → GATT → 能力查询 → 认证 → 会话 → 收状态帧。
///
/// 设计上刻意守住三条顺序（顺序错了就是"码对、车不动"或"连上 4 秒被踢"）：
/// 1. 配对码**连接前**算完（车端一连上就停广播）；
/// 2. 写码只在会话建立后、车端要码（0x40）时做，4 字节小端裸写 FFF1；
/// 3. 收帧只认 CMAC，`open()` 返回 nil 的帧不改变任何 UI 结论。
@MainActor
final class BleKeySession: NSObject, ObservableObject {

    enum Phase: String {
        case idle, scanning, connecting, discovering, handshaking, session, finished, failed
    }

    struct Material {
        let rootKey: Data
        let payload: Data      // df ‖ vckInfo(147B)，合计 ≤508B
        /// 由 encKey 明文派生的其他候选密钥（名称, 值）。
        /// 主 rootKey 是启发式得到的，未必对；认证挑战的 32B 密文正好是
        /// 天然的试金石——解出 24B 挑战的那一把就是真的。
        var candidates: [(name: String, key: Data)] = []
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var detail = ""
    @Published private(set) var pairCode: String?
    @Published private(set) var pairCodeSource = ""
    @Published private(set) var verifiedFrames = 0
    @Published private(set) var frameCount = 0
    @Published private(set) var lastPlain = ""

    /// 只有这个为 true 才能对用户说"已连接车辆"。
    var isVerified: Bool { phase == .session && verifiedFrames > 0 }

    private static let capability = Data([0x01, 0x11, 0x01, 0x00, 0x0f, 0xff, 0x00, 0x00,
                                          0x00, 0x0f, 0x01, 0x00, 0x01, 0x00, 0x01, 0x01,
                                          0x00, 0x00, 0x00])
    private static let authSlice = 122
    private static let maxCodeWrites = 3

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var txChar: CBCharacteristic?
    private var rxChar: CBCharacteristic?
    private var expectedName = ""
    private var sessionVIN = ""
    /// VIN 回显尾巴（111B）的分析结论，失败时是唯一的线索
    @Published private(set) var tailAnalysis = ""
    /// 最近一次 VIN 回显尾巴的原文（诊断用）
    @Published private(set) var lastTailHex = ""
    /// 0A/A1 VIN 回显里那段尾巴的原样，供挑战兜底解析
    private var vinEchoTail: Data?
    /// 认证应答里那 32B 密文的原文（诊断用）
    @Published private(set) var lastCipherHex = ""
    /// 本次连接里见过的非匹配帧摘要
    var observedSummary: [String] { observed }
    private var rootKey: Data?
    /// 由 encKey 明文派生的其他候选密钥（见 Material.candidates）
    private var materialCandidates: [(name: String, key: Data)] = []
    private var sessionKey: Data?
    private var counter: Data?

    private var running = false
    private var sessionEstablished = false
    private var codeWrites = 0
    private var lastWrittenCode: String?
    private var pendingPairCode: String?

    // 等待点（全部在主线程读写，不需要锁）
    private var scanWaiter: CheckedContinuation<Void, Never>?
    private var connectWaiter: CheckedContinuation<Bool, Never>?
    private var discoverWaiter: CheckedContinuation<Bool, Never>?
    private var writeWaiter: CheckedContinuation<Bool, Never>?
    private var readWaiter: CheckedContinuation<Data?, Never>?
    private var frameWaiter: (match: (BleKeyCore.Frame) -> Bool, cont: CheckedContinuation<BleKeyCore.Frame?, Never>)?
    private var pendingFrames: [BleKeyCore.Frame] = []
    private var isWriting = false

    // MARK: - 入口

    func start(expectedName: String, vin: String, pairCode: String?, material: Material, rssiFloor: Int = -90) {
        guard !running else { return }
        self.expectedName = expectedName.uppercased()
        self.sessionVIN = vin.uppercased()
        self.pairCode = pairCode
        self.pendingPairCode = pairCode
        rootKey = material.rootKey
        materialCandidates = material.candidates
        materialPayload = material.payload
        sessionKey = nil
        counter = nil
        verifiedFrames = 0
        frameCount = 0
        codeWrites = 0
        lastWrittenCode = nil
        running = true
        phase = .scanning
        detail = "正在查找 \(expectedName)"

        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        } else {
            startScan()
        }
        // 整轮超时
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            guard let self, self.running, !self.sessionEstablished else { return }
            self.fail("整轮超时，没有建立会话")
        }
    }

    func stop() {
        guard running else { return }
        running = false
        sessionEstablished = false
        central?.stopScan()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        txChar = nil
        rxChar = nil
        sessionKey = nil
        counter = nil
        isWriting = false
        resumeAllWaiters(.failure)
        phase = .finished
        detail = "已断开"
    }

    // MARK: - 扫描 / 连接

    private func startScan() {
        guard let central, central.state == .poweredOn else { return }
        phase = .scanning
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, self.running, self.phase == .scanning else { return }
            self.fail("附近没找到这台车，站到车边 2–3 米再试")
        }
    }

    private func handleDiscover(_ peripheral: CBPeripheral, name: String,
                                manufacturer: Data?, rssi: Int, rssiFloor: Int) {
        guard running, phase == .scanning else { return }
        guard name.uppercased() == expectedName else { return }
        guard rssi >= rssiFloor else { return }

        // 连接前把码定下来：车端一连上就停广播
        if pendingPairCode == nil, let m = manufacturer, m.count >= 4,
           let raw = pendingRawId, let type = pendingPairType {
            if let result = try? BleKeyCore.pairCode(rawId: raw, advertisement: m, pairCodeType: type) {
                pairCode = result.text
                pendingPairCode = result.text
                pairCodeSource = "连接前扫到的广播（新鲜数 \(BleKeyCore.hex(m.prefix(4)))）"
            } else {
                pairCode = nil
                pairCodeSource = "这条广播算不出确定码"
            }
        }

        central?.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        phase = .connecting
        detail = "正在连接 \(name)（\(rssi) dBm）"
        central?.connect(peripheral, options: nil)

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard let self, self.running, self.phase == .connecting else { return }
            self.fail("连接超时")
        }
    }

    /// 由 Service 在 start 前设置，用来在扫到广播时算码。
    var pendingRawId: String?
    var pendingPairType: Int?

    // MARK: - 握手

    private func handshake() async {
        guard let p = peripheral, let tx = txChar, let rootKey else { return }
        do {
            phase = .handshaking

            // 该车型在近车探针中明确表现为 0A/A1 + VIN：写入后 FFF2
            // 回显同一帧，随后才保持链路。先做这个车型已实测的同步步骤，
            // 再进入通用能力查询；没有回显时不把它误报成认证成功。
            let vinPayload = Data(sessionVIN.utf8)
            if vinPayload.count == 17 {
                detail = "正在同步车辆 VIN"
                let sync = BleKeyCore.encodeFrame(type: 0x0A, cmd: 0xA1, messageId: 1,
                                                   payload: vinPayload)
                guard try await write(sync, to: p, char: tx, timeout: 4) else {
                    throw BleKeyCore.Failure.crypto("VIN 同步写不出去")
                }
                // 实测：车端不主动 notify，值落在 FFF2 寄存器里，必须主动读；
                // 回显帧的载荷是 VIN + 一长段尾巴，所以只比对前缀与序号。
                let echoed = await pollFrame(timeout: 4, matching: {
                    $0.type == 0x0A && $0.cmd == 0xA1
                        && $0.messageId == 1
                        && $0.payload.count >= vinPayload.count
                        && Data($0.payload.prefix(vinPayload.count)) == vinPayload
                })
                guard let echo = echoed else {
                    throw BleKeyCore.Failure.crypto("车辆未回显 0A/A1 VIN 同步帧")
                }
                // 回显载荷 = VIN + 一长段尾巴（实测 111B）。这段极可能是挑战或认证材料，
                // 先用 rootKey 按车端惯用的 AES-CBC/零 IV 试解，解不开也把头部记下来。
                let tail = Data(echo.payload.dropFirst(vinPayload.count))
                if !tail.isEmpty {
                    lastTailHex = BleKeyCore.hex(tail)
                    vinEchoTail = tail
                    let blockLen = (tail.count / 16) * 16
                    if blockLen > 0,
                       let plain = try? BleKeyCore.aesCBC(Data(tail.prefix(blockLen)), key: rootKey,
                                                          iv: Data(repeating: 0, count: 16), encrypt: false),
                       let body = BleKeyCore.stripPad80(plain) {
                        tailAnalysis = "尾巴 \(tail.count)B · rootKey 可解 → \(body.count)B（前 8B \(BleKeyCore.hex(body.prefix(8)))）"
                    } else {
                        tailAnalysis = "尾巴 \(tail.count)B · rootKey 解不开（前 8B \(BleKeyCore.hex(tail.prefix(8)))）"
                    }
                }
                detail = "VIN 已同步，能力查询"
            }

            let hello = BleKeyCore.encodeFrame(type: 0xff, cmd: 0xa1, messageId: 0,
                                               payload: Self.capability)
            guard try await write(hello, to: p, char: tx, timeout: 4) else { throw BleKeyCore.Failure.crypto("能力查询写不出去") }
            let capabilityReply = await pollFrame(timeout: 6, matching: {
                $0.type == 0x0A || $0.type == 0x90 || $0.type == 0x64
            }) 
            guard capabilityReply != nil else {
                throw BleKeyCore.Failure.crypto("能力查询没有回应")
            }

            let payload = materialPayload ?? Data()

            // 认证分片有三种方言（车端不认时既不回帧也不断开），逐个试。
            func sendAuth(slice: Int, totalOnFirst: Bool) async throws {
                let pieces = max(1, (payload.count + slice - 1) / slice)
                for i in 0..<pieces {
                    let from = i * slice
                    let to = min(from + slice, payload.count)
                    let part = payload.subdata(in: from..<to)
                    let cmd = i == 0 ? UInt8(0xf2) : UInt8(truncatingIfNeeded: pieces - i)
                    let declared = (i == 0 && totalOnFirst) ? payload.count : part.count
                    let f = BleKeyCore.encodeFrame(type: 0x02, cmd: cmd, messageId: 1,
                                                   payload: part, declaredLength: declared)
                    guard try await write(f, to: p, char: tx, timeout: 4) else {
                        throw BleKeyCore.Failure.crypto("认证分片写不出去（第 \(i + 1) 片）")
                    }
                }
            }

            var keys: [(String, Data)] = [("rootKey", rootKey)]
            keys.append(contentsOf: materialCandidates)

            var solved: (challenge: Data, key: Data, name: String)?
            let plans: [(String, Int, Bool, Double)] = [
                ("122B·首片写总长", Self.authSlice, true, 12),
                ("122B·每片写本片", Self.authSlice, false, 10),
                ("90B·每片写本片", 90, false, 10),
            ]
            for (label, sliceSize, totalOnFirst, waitSec) in plans {
                guard linkAlive else { throw BleKeyCore.Failure.crypto("认证途中链路已断") }
                let pieces = max(1, (payload.count + sliceSize - 1) / sliceSize)
                detail = "认证 \(payload.count)B / \(pieces) 片（\(label)）"
                try await sendAuth(slice: sliceSize, totalOnFirst: totalOnFirst)
                let reply = await pollFrame(timeout: waitSec, matching: { f in
                    self.isAck(f, echo: 0x02, minPayload: 38) || (f.type == 0x64 && f.payload.count >= 38)
                })
                guard let r = reply else { continue }
                let enc = r.payload.subdata(in: 6..<r.payload.count)
                lastCipherHex = BleKeyCore.hex(enc)
                for (name, k) in keys {
                    guard k.count == 16 || k.count == 32 else { continue }
                    guard let plain = try? BleKeyCore.aesCBC(enc, key: k,
                                                              iv: Data(repeating: 0, count: 16),
                                                              encrypt: false),
                          let c = BleKeyCore.stripPad80(plain), c.count == 24 else { continue }
                    solved = (c, k, name)
                    break
                }
                break
            }

            // 兜底：这台车把材料塞在 0A/A1 回显的尾巴里，先试从那段尾巴里取挑战。
            if solved == nil, let tail = vinEchoTail, tail.count >= 32 {
                let stripped = tail.subdata(in: 15..<tail.count)   // 前 15B 是 INGEEK 式头
                var blocks = (stripped.count / 16) * 16
                while blocks >= 32 && solved == nil {
                    if let plain = try? BleKeyCore.aesCBC(Data(stripped.prefix(blocks)), key: rootKey,
                                                          iv: Data(repeating: 0, count: 16), encrypt: false),
                       let c = BleKeyCore.stripPad80(plain), c.count == 24 {
                        solved = (c, rootKey, "VIN 回显尾巴")
                    } else {
                        blocks -= 16
                    }
                }
            }

            guard let hit = solved else {
                let seen = observed.isEmpty ? "无任何新帧" : observed.joined(separator: " ｜ ")
                throw BleKeyCore.Failure.crypto("认证后没收到应答（三种分片都试过；尾巴分析：\(tailAnalysis)；最近见到：\(seen)）")
            }
            if hit.name != "rootKey" { detail = "挑战解出（密钥来源：\(hit.name)）" }
            try await openSession(challenge: hit.challenge, rootKey: hit.key, p: p, tx: tx)
        } catch {
            fail((error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
    }

    private func openSession(challenge: Data, rootKey: Data, p: CBPeripheral, tx: CBCharacteristic) async throws {
        var nonce = Data(count: 8)
        var local = Data(count: 32)
        _ = nonce.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
        _ = local.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }

        let req = try BleKeyCore.aesCBC(BleKeyCore.pad80(challenge + nonce + local),
                                        key: rootKey, iv: Data(repeating: 0, count: 16), encrypt: true)
        let f = BleKeyCore.encodeFrame(type: 0x03, cmd: 0xa1, messageId: 2, payload: req)
        guard try await write(f, to: p, char: tx, timeout: 4) else {
            throw BleKeyCore.Failure.crypto("会话请求写不出去")
        }
        guard let r = await pollFrame(timeout: 8, matching: { f in
            self.isAck(f, echo: 0x03, minPayload: 86) || (f.type == 0x64 && f.payload.count >= 86)
        }) else {
            let seen = observed.isEmpty ? "无任何新帧" : observed.joined(separator: " ｜ ")
            throw BleKeyCore.Failure.crypto("会话请求没有回应（最近见到：\(seen)）")
        }
        let plain = try BleKeyCore.aesCBC(r.payload.subdata(in: 6..<r.payload.count),
                                          key: rootKey, iv: Data(repeating: 0, count: 16), encrypt: false)
        guard let body = BleKeyCore.stripPad80(plain), body.count == 64 else {
            throw BleKeyCore.Failure.crypto("会话应答解不出 64 字节")
        }
        guard body.prefix(24) == challenge.prefix(24) else {
            throw BleKeyCore.Failure.crypto("会话应答与本地记录不一致")
        }
        let serverRandom = body.subdata(in: 32..<64)
        sessionKey = BleKeyCore.sessionKey(serverRandom: serverRandom, localRandom: local)
        counter = nonce + challenge.prefix(8)
        sessionEstablished = true
        phase = .session
        detail = "会话已建立，等车辆状态帧"
    }

    private var materialPayload: Data?

    func setMaterialPayload(_ data: Data) { materialPayload = data }

    // MARK: - 收帧

    private func handleValue(_ data: Data) {
        guard let f = BleKeyCore.parseFrame(data) else {
            // 裸状态字节（例如 0x40 要码）
            if data.count == 1, data[data.startIndex] == 0x40 { requestPairCode(reason: "车端要码") }
            return
        }
        if let waiter = frameWaiter, waiter.match(f) {
            frameWaiter = nil
            waiter.cont.resume(returning: f)
            return
        }
        if let b = f.statusByte, f.payload.count <= 4 {
            if b == 0x40 { requestPairCode(reason: "车端要码") }
            return
        }
        guard sessionEstablished, let key = sessionKey, let seed = counter else {
            pendingFrames.append(f)
            if pendingFrames.count > 8 { pendingFrames.removeFirst() }
            return
        }
        guard f.payload.count >= 32, f.payload.count % 16 == 0 else { return }
        guard let opened = BleKeyCore.open(key: key, seedCounter: seed, payload: f.payload) else { return }
        frameCount += 1
        verifiedFrames += 1
        lastPlain = BleKeyCore.describeStatus(opened.plain) ?? BleKeyCore.hex(opened.plain.prefix(16))
        phase = .session
        detail = "已验证 \(verifiedFrames) 帧"
    }

    // MARK: - 写码

    private func requestPairCode(reason: String) {
        guard sessionEstablished, let p = peripheral, let tx = txChar else { return }
        guard let code = pendingPairCode ?? pairCode else { return }
        guard codeWrites < Self.maxCodeWrites, code != lastWrittenCode else { return }
        guard let le = BleKeyCore.littleEndian(code) else { return }
        codeWrites += 1
        lastWrittenCode = code
        detail = "写配对码 \(code)（\(reason)）"
        p.writeValue(le, for: tx, type: .withResponse)
    }

    // MARK: - 等待工具

    /// 主动读一次 FFF2。实测这台车不主动 notify，值只落在寄存器里。
    private func readValue(_ ch: CBCharacteristic, timeout: Double = 2) async -> Data? {
        guard let p = peripheral else { return nil }
        return await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            readWaiter = cont
            p.readValue(for: ch)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, let w = self.readWaiter else { return }
                self.readWaiter = nil
                w.resume(returning: nil)
            }
        }
    }

    /// 轮询取帧：先看缓冲，再主动读 FFF2，读不到就等 250ms 再试。
    /// 通知通路仍然有效（收到就进 handleValue），这里只是补上「不 notify」的车型。
    /// 应答帧判定：payload = [序号2][回显type][状态] + 数据。
    /// 这台车把认证挑战塞在 0x90 帧里（回显 type=0x02、状态 0xfa），
    /// 而不是上游文档里的 0x64 —— 所以按「回显 type + 状态」认，而不是按帧类型认。
    private func isAck(_ f: BleKeyCore.Frame, echo: UInt8, minPayload: Int = 4) -> Bool {
        guard f.payload.count >= minPayload, f.payload.count >= 4 else { return false }
        let base = f.payload.startIndex
        let echoed = f.payload[base + 2]
        let status = f.payload[base + 3]
        return echoed == echo && (status == 0xfa || status == 0xfb)
    }

    /// 握手期间见到的非匹配帧（只留最近 3 条摘要），失败时一并报出来
    private var observed: [String] = []

    private func noteObserved(_ f: BleKeyCore.Frame) {
        let head = f.payload.prefix(12).map { String(format: "%02x", $0) }.joined()
        observed.append(String(format: "%02x/%02x len=%d id=%d %@", f.type, f.cmd,
                               f.payload.count, f.messageId, head))
        if observed.count > 3 { observed.removeFirst() }
    }

    private func pollFrame(timeout: Double,
                           interval: UInt64 = 250_000_000,
                           matching: @escaping (BleKeyCore.Frame) -> Bool) async -> BleKeyCore.Frame? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let i = pendingFrames.firstIndex(where: matching) {
                return pendingFrames.remove(at: i)
            }
            if let rx = rxChar, let data = await readValue(rx), let f = BleKeyCore.parseFrame(data) {
                if matching(f) { return f }
                noteObserved(f)
                // 读到的其他帧留在缓冲里，后面的步骤还能用
                pendingFrames.append(f)
                if pendingFrames.count > 8 { pendingFrames.removeFirst() }
            }
            try? await Task.sleep(nanoseconds: interval)
        }
        return nil
    }

    private func frame(timeout: Double, matching: @escaping (BleKeyCore.Frame) -> Bool) async -> BleKeyCore.Frame? {
        if let i = pendingFrames.firstIndex(where: matching) {
            return pendingFrames.remove(at: i)
        }
        return await withCheckedContinuation { cont in
            frameWaiter = (matching, cont)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, let w = self.frameWaiter else { return }
                self.frameWaiter = nil
                w.cont.resume(returning: nil)
            }
        }
    }

    private func write(_ data: Data, to p: CBPeripheral, char: CBCharacteristic, timeout: Double) async throws -> Bool {
        guard !isWriting else { throw BleKeyCore.Failure.crypto("上一条写入还没回执") }
        isWriting = true
        let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            writeWaiter = cont
            p.writeValue(data, for: char, type: .withResponse)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, let w = self.writeWaiter else { return }
                self.writeWaiter = nil
                self.isWriting = false
                w.resume(returning: false)
            }
        }
        if !ok { isWriting = false }
        return ok
    }

    private enum WaiterKind { case success, failure }

    private func resumeAllWaiters(_ kind: WaiterKind) {
        scanWaiter?.resume(); scanWaiter = nil
        connectWaiter?.resume(returning: kind == .success); connectWaiter = nil
        discoverWaiter?.resume(returning: kind == .success); discoverWaiter = nil
        writeWaiter?.resume(returning: false); writeWaiter = nil
        readWaiter?.resume(returning: nil); readWaiter = nil
        if let w = frameWaiter { frameWaiter = nil; w.cont.resume(returning: nil) }
    }

    private func fail(_ message: String) {
        running = false
        phase = .failed
        detail = message
        resumeAllWaiters(.failure)
    }
}

// MARK: - 委托

extension BleKeySession: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor [weak self] in
            guard let self else { return }
            if state == .poweredOn, self.running, self.phase == .scanning {
                self.startScan()
            } else if state == .unauthorized || state == .poweredOff {
                self.fail("系统蓝牙没开或未授权")
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let mf = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let rssi = RSSI.intValue
        Task { @MainActor [weak self] in
            self?.handleDiscover(peripheral, name: name, manufacturer: mf, rssi: rssi, rssiFloor: -90)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.phase = .discovering
            self.detail = "枚举 GATT"
            peripheral.discoverServices(nil)
            Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard self.running, self.phase == .discovering else { return }
                self.fail("GATT 枚举超时")
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in self?.fail("连接失败：\(error?.localizedDescription ?? "未知")") }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.running else { return }
            self.fail("连接已断开")
        }
    }
}

extension BleKeySession: CBPeripheralDelegate {

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard error == nil else { return self.fail("服务枚举失败") }
            guard let services = peripheral.services, !services.isEmpty else { return self.fail("车机没有可用服务") }
            for s in services { peripheral.discoverCharacteristics(nil, for: s) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            for c in service.characteristics ?? [] {
                let u = c.uuid.uuidString.uppercased()
                if u.hasSuffix("FFF1") { self.txChar = c }
                if u.hasSuffix("FFF2") { self.rxChar = c; peripheral.setNotifyValue(true, for: c) }
                if u.hasSuffix("FFE1") { peripheral.setNotifyValue(true, for: c) }
            }
            // 两个都到齐就开始握手
            if self.txChar != nil, self.rxChar != nil, self.phase == .discovering {
                Task { await self.handshake() }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let w = self.readWaiter {
                self.readWaiter = nil
                w.resume(returning: data)
                return
            }
            self.handleValue(data)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let ok = error == nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isWriting = false
            if let w = self.writeWaiter {
                self.writeWaiter = nil
                w.resume(returning: ok)
            }
        }
    }
}