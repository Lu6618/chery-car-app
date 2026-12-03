import Foundation

/// 需要 PIN 但当前无可用票据、且 pinProvider 也给不出预存 PIN
/// （上层据此弹 PIN 输入 sheet；已预存时不会走到这里）
struct PCNeedsPinError: Error, LocalizedError {
    var errorDescription: String? { "需要输入车控密码" }
}

/// PIN 被服务端拒绝（带剩余次数，可能为 nil）：上层据此清
/// 预存 PIN 并回手动输入，绝不盲重试。LocalizedError 必须
/// 挂上——v191 时代它是裸 struct，任何走 localizedDescription
/// 的通用出口都会漏出「(CheryCar.PCWrongPinError error 1.)」
/// 的默认 NSError 文案（Lu 真机实报）
struct PCWrongPinError: Error, LocalizedError {
    let count: Int?
    let message: String

    /// 用户文案：有剩余次数时用定版句式（抓包实证 A00285
    /// 的 count 从 5 起递减），否则用服务端原文/定版兜底
    var userText: String {
        if let count { return "车控密码不正确，还可尝试 \(count) 次" }
        return message.isEmpty ? "车控密码不正确" : message
    }

    var errorDescription: String? { userText }
}

/// 票据缓存（v189）：按手机号存进程内（他的 Repository 在
/// 客户端实例里持有票据；我方 Store/appex 多实例共用一份
/// 进程缓存，语义等价）
final class PCTicketStore {
    static let shared = PCTicketStore()
    private var tickets: [String: PCTicket] = [:]
    private let lock = NSLock()

    func ticket(phone: String) -> PCTicket? {
        lock.lock()
        defer { lock.unlock() }
        guard let t = tickets[phone], t.isValid else { return nil }
        return t
    }

    func store(_ ticket: PCTicket, phone: String) {
        lock.lock()
        tickets[phone] = ticket
        lock.unlock()
    }

    func clear(phone: String) {
        lock.lock()
        tickets[phone] = nil
        lock.unlock()
    }
}

/// 确认期望（v189，hajirui Expectation 口径）：动作终局成功
/// 后回读 Snapshot 验状态，谓词 + 中文标签成对（标签用于
/// 未达预期时的文案，如「车已锁」）
struct PCExpectation {
    let label: String
    let check: (PCSnapshot) -> Bool
}

/// 控制引擎（v189）：统一执行管线——Guard 降级 → 会话主动
/// 续期 → PIN 票据 → 通道 Plan → 发送 → Polled 确认（终局
/// 判定 + Expectation 回读）。返回值是确认后的最新 Snapshot
/// （无回读的动作返回 nil，调用方自行刷新）
final class PCControlEngine {
    private(set) var creds: StoredCredentials
    private let pinProvider: () async -> String?

    /// Zhiyun PIN 进程缓存（v190）：validPin 暂存、executeZhiyun
    /// 在 pinProvider（预存 PIN）之外兜底取用；智云无服务端
    /// 票据，PIN 只以哈希形式随 970 提交出现，不落盘
    private static var zhiyunPins: [String: String] = [:]
    private static let zhiyunPinLock = NSLock()

    init(creds: StoredCredentials, pinProvider: @escaping () async -> String?) {
        self.creds = creds
        self.pinProvider = pinProvider
    }

    // MARK: - PIN

    /// 手动 PIN 校验（设置页/输入 sheet 用）：校验通过即存
    /// 票据；格式/服务端拒绝按 PCControlPassword 口径抛。
    /// Zhiyun 例外（v190）：智云没有 ASD 票据链，PIN 在每次
    /// 970 提交时以 SHA-256 哈希现验——这里只验格式（纯数字，
    /// 他的口径）并暂存进程内 + 合成一张进程票据让上层
    /// ticketValid 放行，真伪由首次提交的服务端响应判定
    func validPin(_ pin: String) async throws -> PCTicket {
        if creds.channel == .zhiyun {
            guard !pin.isEmpty, pin.allSatisfy({ $0.isNumber }) else {
                throw PCError(message: "车控密码需为数字")
            }
            Self.zhiyunPinLock.lock()
            Self.zhiyunPins[creds.phone] = pin
            Self.zhiyunPinLock.unlock()
            let ticket = PCTicket(
                token: "zhiyun-pin",
                expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + 10 * 60 * 1000)
            PCTicketStore.shared.store(ticket, phone: creds.phone)
            return ticket
        }
        let fresh = try await PCAuth.ensureFresh(creds)
        creds = fresh
        do {
            let ticket = try await PCControlPassword.valid(fresh, pin: pin)
            PCTicketStore.shared.store(ticket, phone: fresh.phone)
            return ticket
        } catch let e as PCError {
            // 服务端拒绝文案里带剩余次数时转成 WrongPin（清预存用）
            if e.message.contains("车控密码不正确") {
                let count = Self.remainingCount(in: e.message)
                throw PCWrongPinError(count: count, message: e.message)
            }
            throw e
        }
    }

    private static func remainingCount(in message: String) -> Int? {
        // 文案形如「车控密码不正确，还可尝试 N 次」
        guard let range = message.range(of: "还可尝试 ") else { return nil }
        let tail = message[range.upperBound...]
        let digits = tail.prefix(while: { $0.isNumber })
        return Int(digits)
    }

    /// 确保有有效票据：缓存命中直用；否则向 pinProvider 取
    /// 预存 PIN 校验；都没有 → PCNeedsPinError
    private func ensureTicket() async throws {
        if PCTicketStore.shared.ticket(phone: creds.phone) != nil { return }
        guard let pin = await pinProvider(), !pin.isEmpty else {
            throw PCNeedsPinError()
        }
        do {
            let ticket = try await PCControlPassword.valid(creds, pin: pin)
            PCTicketStore.shared.store(ticket, phone: creds.phone)
        } catch let e as PCError where e.message.contains("车控密码不正确") {
            throw PCWrongPinError(count: Self.remainingCount(in: e.message), message: e.message)
        }
    }

    private var jtwToken: String? {
        PCTicketStore.shared.ticket(phone: creds.phone)?.token
    }

    // MARK: - 执行入口

    func execute(_ action: HjAction) async throws -> PCSnapshot? {
        // 1. Guard 降级
        if let refusal = PCGuard.refusal(channel: creds.channel,
                                         powerType: creds.powerType, action: action) {
            throw PCError(message: refusal)
        }
        // 2. 会话主动续期（他的 renewThenDerive 在检查时触发；
        //    Zhiyun 凭据无消费端令牌、到期字段恒 0，此步恒直通）
        creds = try await PCAuth.ensureFresh(creds)
        // 3. 通道分发：Zhiyun 不走 ASD 票据（PIN 在 970 提交
        //    里以 SHA-256 哈希现验）；Stsp/Qq 同理自带会话
        //    握手（sdkAuth / QQ 网关），不走 ASD 票据——两者的
        //    分支今天被 Guard 的 isImplemented 门挡下不可达
        //    （凭据源为空），注入凭据后自动启用，其余通道先
        //    备票据
        if creds.channel == .zhiyun {
            return try await executeZhiyun(action)
        }
        if creds.channel == .stsp {
            let config = PCStspSecretSource.current ?? PCStspCredentials()
            let session = PCStspSession(
                userId: creds.stspUserId.isEmpty ? creds.userId : creds.stspUserId,
                deviceId: PCStspSessionSupport.phoneSn(for: creds.phone),
                config: config)
            let channel = PCStspChannel(client: PCStspClient(session: session),
                                        vin: creds.vin)
            return try await channel.execute(action)
        }
        if creds.channel == .qq {
            let session = PCQqSession(
                mobile: creds.phone,
                deviceId: creds.qqDeviceId.isEmpty ? "hajirui-android" : creds.qqDeviceId,
                accessToken: creds.accessToken)
            let client = PCQqClient(session: session,
                                    config: PCQqSecretSource.current ?? PCQqConfig())
            let channel = PCQqChannel(client: client, vin: creds.vin)
            try await channel.execute(action)
            return nil
        }
        try await ensureTicket()
        // 4. 通道 Plan + 发送 + 确认
        switch creds.channel {
        case .lion:
            return try await executeLion(action)
        case .vck:
            return try await executeVck(action)
        default:
            throw PCError(message: "暂不支持该平台车型，车控尚未接入")
        }
    }

    // MARK: - Zhiyun

    /// Zhiyun 执行：PIN 来源 = 预存 PIN（pinProvider）优先、
    /// validPin 暂存的进程缓存兜底；都没有 → PCNeedsPinError
    /// （上层弹 PIN sheet，输完经 validPin 暂存后重走）
    private func executeZhiyun(_ action: HjAction) async throws -> PCSnapshot? {
        var pin = await pinProvider()
        if pin == nil || pin?.isEmpty == true {
            Self.zhiyunPinLock.lock()
            pin = Self.zhiyunPins[creds.phone]
            Self.zhiyunPinLock.unlock()
        }
        guard let pin, !pin.isEmpty else { throw PCNeedsPinError() }
        let channel = PCZhiyunChannel(creds: creds, pin: pin)
        return try await channel.execute(action)
    }

    // MARK: - Lion

    private func lionClient() -> PCLionClient {
        PCLionClient(session: PCLionSession(creds: creds, jtwToken: jtwToken))
    }

    private func executeLion(_ action: HjAction) async throws -> PCSnapshot? {
        let client = lionClient()
        let vehicle = creds.currentVehicle
        await client.wakeupIfNeeded(iccid: vehicle?.iccid ?? "", sn: vehicle?.sn ?? "")
        // 空调关/净化要读当前快照拼体（他的 air() 按传入值拼装）
        var snapshot = PCConditionCache.shared.load(vin: creds.vin)
        if snapshot == nil || action.needsSnapshot {
            if let body = try? await client.realtimeData() {
                snapshot = PCMapper.snapshot(from: body, channel: .lion, vehicleId: creds.vehicleId)
                PCConditionCache.shared.store(snapshot!, vin: creds.vin)
            }
        }
        let plan = try PCLionPlan.plan(action, snapshot: snapshot)
        let seq = try await client.control(path: plan.path, fields: plan.fields)
        return try await confirmLion(client: client, seq: seq, expectation: plan.expectation)
    }

    /// Lion 确认：轮询 control/result（首延 2s、间隔 1s、
    /// 上限 18 次——<clinit> 2/1/18 的读法）→ terminalOf 终局
    /// 判定 → Ok/LegacyOk 后回读 Snapshot 验 Expectation
    private func confirmLion(client: PCLionClient, seq: String,
                             expectation: PCExpectation?) async throws -> PCSnapshot? {
        var lastSnapshot: PCSnapshot?
        var terminalOk = false
        for attempt in 0..<18 {
            try? await Task.sleep(nanoseconds: (attempt == 0 ? 2_000_000_000 : 1_000_000_000))
            guard let reply = try? await client.controlResult(seq: seq) else { continue }
            let terminal = PCLionTerminal.terminalOf(reply)
            switch terminal.kind {
            case .rejected:
                throw PCError(message: terminal.reason ?? reply.describe())
            case .timeout:
                throw PCError(message: "车辆执行超时，请稍后查看车辆状态")
            case .failed:
                throw PCError(message: terminal.reason ?? "车辆执行失败")
            case .ok, .legacyOk:
                terminalOk = true
            case .unknown, .ambiguous:
                continue
            }
            if terminalOk {
                // 回读验期望：命中即成；未命中继续轮询剩余次数
                if let body = try? await client.realtimeData() {
                    let snap = PCMapper.snapshot(from: body, channel: .lion, vehicleId: creds.vehicleId)
                    PCConditionCache.shared.store(snap, vin: creds.vin)
                    lastSnapshot = snap
                    if expectation == nil || expectation!.check(snap) {
                        return snap
                    }
                } else if expectation == nil {
                    return nil
                }
            }
        }
        if terminalOk, let expectation {
            throw PCError(message: "指令已执行，但未确认\(expectation.label)，请稍后查看车辆状态")
        }
        if terminalOk { return lastSnapshot }
        throw PCError(message: "执行结果未确认，请稍后查看车辆状态")
    }

    // MARK: - Vck

    private func executeVck(_ action: HjAction) async throws -> PCSnapshot? {
        let client = PCVckClient(creds: creds)
        await client.wakeup()
        var snapshot = PCConditionCache.shared.load(vin: creds.vin)
        if snapshot == nil || action.needsSnapshot {
            if let body = try? await client.getCondition() {
                snapshot = PCMapper.snapshot(from: body, channel: .vck, vehicleId: creds.vehicleId)
                PCConditionCache.shared.store(snapshot!, vin: creds.vin)
            }
        }
        let plan = try PCVckPlan.plan(action, snapshot: snapshot,
                                      userId: creds.dtspUserId, vin: creds.vin)
        switch plan.confirm {
        case .accepted:
            // 寻车：受理即成功（官方 App 同口径，不轮询结果）；
            // 非 200 时把服务端消息原文抛出（628「远控正在
            // 执行」等要原样呈现，抓包口径）
            let reply = try await client.envelope(path: plan.path, pairs: plan.pairs)
            guard reply.isOk else {
                throw PCError(message: reply.resultMessage.isEmpty
                    ? "寻车失败 resultCode=\(reply.resultCode)" : reply.resultMessage)
            }
            return nil
        case .pollResult:
            let seq = try await client.sendCommand(path: plan.path, pairs: plan.pairs)
            return try await confirmVck(client: client, seq: seq, expectation: plan.expectation)
        }
    }

    /// Vck 确认：remoteResult/find 三态轮询（上限 10 次）→
    /// Ok 后回读车况验 Expectation（3 次 × 1.5s 追赶车端
    /// 上报延迟，与现行口径一致）
    private func confirmVck(client: PCVckClient, seq: String,
                            expectation: PCExpectation?) async throws -> PCSnapshot? {
        var sawOk = false
        for attempt in 0..<10 {
            try? await Task.sleep(nanoseconds: attempt == 0 ? 1_000_000_000 : 1_500_000_000)
            let state = try await client.pollResult(seq: seq)
            switch state {
            case .ok:
                sawOk = true
            case .pending:
                continue
            case .rejected(let msg):
                throw PCError(message: msg)
            }
            if sawOk { break }
        }
        guard sawOk else {
            throw PCError(message: "执行结果未确认，请稍后查看车辆状态")
        }
        guard let expectation else { return nil }
        for i in 0..<3 {
            if i > 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            if let body = try? await client.getCondition() {
                let snap = PCMapper.snapshot(from: body, channel: .vck, vehicleId: creds.vehicleId)
                PCConditionCache.shared.store(snap, vin: creds.vin)
                if expectation.check(snap) { return snap }
                if i == 2 {
                    throw PCError(message: "指令已执行，但未确认\(expectation.label)，请稍后查看车辆状态")
                }
            }
        }
        return nil
    }
}

private extension HjAction {
    /// 需要先读快照才能拼体的动作（空调关的温度位、净化的
    /// 联动位、Vck 座椅的空调联动位）
    var needsSnapshot: Bool {
        switch self {
        case .climateOff, .airPurify, .seat: return true
        default: return false
        }
    }
}

/// Lion 终局判定（v189，hajirui ControlResult.terminalOf /
/// kindOf / reasonOf 的移植）：外层 code 非 "000000" →
/// Rejected；payload 里 result 码经 kindOf 映射——
/// "2"→Ok、"1"→Timeout、"0"→LegacyOk、"7"→Failed、
/// "5"→Unknown、其余→Ambiguous。失败原因优先级
/// reason > msg > codeMsg > code+errMsg（code 经 TboxError
/// 翻译、"65535" 为哨兵不作原因）
enum PCLionTerminal {
    enum Kind {
        case ok, legacyOk, timeout, failed, unknown, ambiguous, rejected
    }

    struct Terminal {
        let kind: Kind
        let reason: String?
    }

    static func kindOf(_ result: String) -> Kind {
        switch result {
        case "2": return .ok
        case "1": return .timeout
        case "0": return .legacyOk
        case "7": return .failed
        case "5": return .unknown
        default: return .ambiguous
        }
    }

    static func terminalOf(_ reply: PCLionReply) -> Terminal {
        guard reply.code == "000000" else {
            return Terminal(kind: .rejected, reason: reply.describe())
        }
        let payload = unwrap(reply.body)
        guard let payload else { return Terminal(kind: .ambiguous, reason: nil) }
        let result = PCJson.stringify(payload[K.result])
        if result.isEmpty { return Terminal(kind: .ambiguous, reason: nil) }
        let kind = kindOf(result)
        if kind == .failed || kind == .timeout {
            return Terminal(kind: kind, reason: reasonOf(payload))
        }
        return Terminal(kind: kind, reason: nil)
    }

    /// 逐层剥 data/content/result 找带 result 键的节点
    static func unwrap(_ body: Any?) -> [String: Any]? {
        var current: Any? = body
        if let s = current as? String { current = PCJson.parseObject(s) }
        for _ in 0..<4 {
            guard let dict = current as? [String: Any] else { return nil }
            if dict[K.result] != nil { return dict }
            if let next = dict[K.dataKey] ?? dict["content"] ?? dict[K.result] {
                current = next
                if let s = current as? String { current = PCJson.parseObject(s) }
                continue
            }
            return dict
        }
        return current as? [String: Any]
    }

    static func reasonOf(_ payload: [String: Any]) -> String? {
        for key in ["reason", K.msg, K.codeMsg] {
            let v = PCJson.stringify(payload[key])
            if !v.isEmpty { return v }
        }
        let code = PCJson.stringify(payload[PCK.code])
        if !code.isEmpty, !PCTboxError.isSentinel(code) {
            if let translated = PCTboxError.message(code) { return translated }
            let err = PCJson.stringify(payload["errMsg"])
            if !err.isEmpty { return err }
        }
        return nil
    }
}
