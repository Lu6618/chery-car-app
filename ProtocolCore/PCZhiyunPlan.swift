import Foundation

/// Zhiyun Plan 项（v190）：970 提交要的 instruction + paras
struct PCZhiyunPlanItem {
    let instruction: String
    let paras: [(String, Any)]
    let expectation: PCExpectation?
}

/// Zhiyun Plan（v190，hajirui ZhiyunCommandPlanKt 的移植；
/// 参数表经 1.0.4 字节码逐项复核——注意 FULL-DIG §3.4 的
/// 指令族标签与字节码不符：1101 是闪灯/寻车、1103 是发动
/// 机、1106 是尾门、1107 是车窗，本实现以字节码为准）：
/// - Lock/Unlock：1104，paras {0002: 0/1}
/// - Flash：1101，空 paras；FindCar(both) 同 1101 空 paras，
///   FindCar(flash/horn) 与独立的单独模式 → Unsupported
///   「智云通道的寻车不支持单独闪灯或鸣笛」
/// - EngineStart：1103，{0002: 1, 300D: 分钟}，分钟只准
///   {5,10,15}（默认 15）；EngineStop：1103，{0002: 0}
/// - WindowsClose/Vent/Open：1107，{3011: 0/1/3}
/// - TrunkOpen：1106，{0002: 1}；TrunkClose → Unsupported
///   「智云通道暂未开放电动尾门关闭」
/// - ClimateOn/Temp：climate() → 1105，{0002: 1, 3010: 1,
///   3001: 温度×10, 300D: 分钟}；温度须整数 16–30℃；空调
///   全系要求车辆 airType == 1，否则「该车空调类型尚未验证」
/// - ClimateOff：1105，{0002: 0, 3010: 1, 3001: 0}
/// - SunroofOpen/Tilt/Close：sunroof() → 1109，{3017: 3/2/0,
///   3025: 11, 3026: airType（有值时）}
/// - 其余（座椅/方向盘/哨兵/除霜/净化/Catalog）→
///   Unsupported「当前车型（智云通道）暂未接入这项车控」
enum PCZhiyunPlan {
    static let zhiyunMinutes: Set<Int> = [5, 10, 15]

    static func plan(_ action: HjAction, airType: Int?, sunroofType: Int?,
                     minutes: Int = 15) throws -> PCZhiyunPlanItem {
        let exp = PCExpectations.make(action)
        switch action {
        case .lock:
            return .init(instruction: "1104", paras: [("0002", 0)], expectation: exp)
        case .unlock:
            return .init(instruction: "1104", paras: [("0002", 1)], expectation: exp)
        case .flash:
            return .init(instruction: "1101", paras: [], expectation: nil)
        case .findCar(let mode):
            guard mode == .both else {
                throw PCError(message: "智云通道的寻车不支持单独闪灯或鸣笛")
            }
            return .init(instruction: "1101", paras: [], expectation: nil)
        case .engineStart:
            guard zhiyunMinutes.contains(minutes) else {
                throw PCError(message: "智云通道只支持 5、10、15 分钟")
            }
            return .init(instruction: "1103",
                         paras: [("0002", 1), ("300D", minutes)], expectation: exp)
        case .engineStop:
            return .init(instruction: "1103", paras: [("0002", 0)], expectation: exp)
        case .windowsClose:
            return .init(instruction: "1107", paras: [("3011", 0)], expectation: exp)
        case .windowsVent:
            return .init(instruction: "1107", paras: [("3011", 1)], expectation: exp)
        case .windowsOpen:
            return .init(instruction: "1107", paras: [("3011", 3)], expectation: exp)
        case .trunkOpen:
            return .init(instruction: "1106", paras: [("0002", 1)], expectation: exp)
        case .trunkClose:
            throw PCError(message: "智云通道暂未开放电动尾门关闭")
        case .climateOn(let t), .climateTemp(let t):
            return try climate(temp: t, airType: airType, minutes: minutes, exp: exp)
        case .climateOff:
            guard airType == 1 else {
                throw PCError(message: "该车空调类型尚未验证")
            }
            return .init(instruction: "1105",
                         paras: [("0002", 0), ("3010", 1), ("3001", 0)], expectation: exp)
        case .sunroofOpen:
            return sunroof(value: 3, airType: airType, exp: exp)
        case .sunroofTilt:
            return sunroof(value: 2, airType: airType, exp: exp)
        case .sunroofClose:
            return sunroof(value: 0, airType: airType, exp: exp)
        default:
            throw PCError(message: "当前车型（智云通道）暂未接入这项车控")
        }
    }

    private static func climate(temp: Double, airType: Int?, minutes: Int,
                                exp: PCExpectation?) throws -> PCZhiyunPlanItem {
        guard airType == 1 else {
            throw PCError(message: "该车空调类型尚未验证")
        }
        guard zhiyunMinutes.contains(minutes) else {
            throw PCError(message: "智云通道只支持 5、10、15 分钟")
        }
        let rounded = temp.rounded()
        guard temp == rounded, rounded >= 16, rounded <= 30 else {
            throw PCError(message: "智云空调温度需在 16℃–30℃ 之间")
        }
        return .init(instruction: "1105",
                     paras: [("0002", 1), ("3010", 1),
                             ("3001", Int(rounded) * 10), ("300D", minutes)],
                     expectation: exp)
    }

    private static func sunroof(value: Int, airType: Int?,
                                exp: PCExpectation?) -> PCZhiyunPlanItem {
        var paras: [(String, Any)] = [("3017", value), ("3025", 11)]
        if let airType { paras.append(("3026", airType)) }
        return .init(instruction: "1109", paras: paras, expectation: exp)
    }
}

/// Zhiyun 未完成指令票据（v190，hajirui 的 saveTicket /
/// onTicket 断点续查）：提交前落盘，进程被杀后下次执行先
/// resume。状态 sending = 发送时中断（无回执可查）；
/// sent = 已受理、带 seq（可能为空）待查结果
struct PCZhiyunTicket: Codable {
    var vin: String
    var instruction: String
    var actionLabel: String
    var seq: String
    var sent: Bool
    var savedAt: Double
}

enum PCZhiyunTicketStore {
    private static let key = "zhiyun.pendingTicket"

    static func save(_ ticket: PCZhiyunTicket) {
        if let data = try? JSONEncoder().encode(ticket) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func load() -> PCZhiyunTicket? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(PCZhiyunTicket.self, from: data)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// Zhiyun 确认四态（v190，hajirui ZhiyunControlChannel$Polled
/// {Ok, Pending, Rejected, Ambiguous}）：T15 回执只有指令级
/// 结果、车况回读与指令对不上时无法确证，单列 Ambiguous
enum PCZhiyunPolled {
    case ok
    case pending
    case rejected(String)
    case ambiguous
}

/// Zhiyun 控制执行器（v190，hajirui ZhiyunControlChannel 的
/// 移植）：Plan → 存票据 → 970 提交 → awaitResult 轮询 911
/// （首延 2s、间隔 1s、上限 18 次，与其余通道 <clinit>
/// 2/1/18 同值）读指令级 result（"0"→Ok、"1"→Rejected、
/// 其余→Pending；响应 VIN/seq 对不上丢弃）→ settle 回读
/// 911 车况验 Expectation（3 次 × 1.5s）。回读字段缺失
/// （智云映射不含车窗/天窗/尾门）时以指令级 Ok 为准——
/// Ambiguous 态正是为这种弱回读设的
final class PCZhiyunChannel {
    let client: PCZhiyunClient
    let creds: StoredCredentials
    let pin: String

    init(creds: StoredCredentials, pin: String) {
        self.creds = creds
        self.pin = pin
        self.client = PCZhiyunClient(session: PCZhiyunSession(creds: creds))
    }

    private var vin: String { creds.vin }
    private var vehicle: StoredVehicle? { creds.currentVehicle }

    // MARK: - 执行

    func execute(_ action: HjAction) async throws -> PCSnapshot? {
        // 先续查上次未完成指令（他的 resume 语义）：续查出
        // 明确失败时先把上次结果交给用户，再决定是否继续
        if let note = await resumePending() {
            throw PCError(message: note)
        }
        let plan = try PCZhiyunPlan.plan(
            action,
            airType: vehicle?.airTypeInt,
            sunroofType: vehicle?.sunroofTypeInt)
        var ticket = PCZhiyunTicket(vin: vin, instruction: plan.instruction,
                                     actionLabel: action.label, seq: "",
                                     sent: false,
                                     savedAt: Date().timeIntervalSince1970)
        PCZhiyunTicketStore.save(ticket)
        let reply = await client.submit(vin: vin, instruction: plan.instruction,
                                        paras: plan.paras, pin: pin)
        switch reply.kind {
        case .network:
            PCZhiyunTicketStore.clear()
            throw PCError(message: "网络不通，指令没有发出")
        case .auth, .invalid:
            PCZhiyunTicketStore.clear()
            throw PCError(message: reply.displayMessage)
        case .protocolFailure:
            PCZhiyunTicketStore.clear()
            throw PCError(message: reply.message.isEmpty
                ? "指令可能已下发，请到车边确认。" : reply.message)
        case .ok:
            break
        }
        ticket.sent = true
        ticket.seq = PCJson.stringify(reply.dataObject?["seq"])
        PCZhiyunTicketStore.save(ticket)
        let polled = await awaitResult(instruction: plan.instruction, seq: ticket.seq)
        return try await settle(action: action, polled: polled,
                                expectation: plan.expectation)
    }

    // MARK: - 断点续查

    /// 续查未完成指令：无票据返回 nil；发送时中断（无回执
    /// 可查）→ 提示到车边确认并清票；已受理 → 继续轮询 +
    /// settle，成功返回 nil、失败返回要呈现给用户的文案
    func resumePending() async -> String? {
        guard let ticket = PCZhiyunTicketStore.load(), ticket.vin == vin else {
            return nil
        }
        guard ticket.sent else {
            PCZhiyunTicketStore.clear()
            return "上次指令在发送时中断，无法查询回执，请到车边确认。"
        }
        let polled = await awaitResult(instruction: ticket.instruction, seq: ticket.seq)
        // 续查不持有原动作的 Expectation（票据只存指令码），
        // 以指令级结果为准：Ok 即清票据放行；Rejected /
        // Ambiguous 把结论交给用户
        switch polled {
        case .ok:
            PCZhiyunTicketStore.clear()
            return nil
        case .rejected(let reason):
            PCZhiyunTicketStore.clear()
            return reason
        case .ambiguous, .pending:
            return "恢复查询上次指令失败，请到车边确认。"
        }
    }

    // MARK: - 轮询与落定

    /// 轮询 911 读指令级结果：data 里带 vin/seq/result/msg；
    /// seq 已知且对不上 → 丢弃本轮；result "0"→Ok、
    /// "1"→Rejected（「车端未执行（result=1）」）、其余
    /// （含天窗 1109 的异步码）→Pending；预算耗尽→Ambiguous
    private func awaitResult(instruction: String, seq: String) async -> PCZhiyunPolled {
        for attempt in 0..<18 {
            try? await Task.sleep(nanoseconds: attempt == 0 ? 2_000_000_000 : 1_000_000_000)
            let reply = await client.vehicleState(vin: vin)
            guard reply.ok, let data = reply.dataObject else { continue }
            let replySeq = PCJson.stringify(data["seq"])
            if !seq.isEmpty, !replySeq.isEmpty, replySeq != seq { continue }
            let result = PCJson.stringify(data["result"])
            switch result {
            case "0":
                return .ok
            case "1":
                let msg = PCJson.stringify(data["msg"])
                return .rejected(msg.isEmpty ? "车端未执行（result=1）" : msg)
            default:
                continue
            }
        }
        return .ambiguous
    }

    /// 落定：Ok → 回读验期望（期望字段不在智云映射内时以
    /// Ok 为准）；Rejected → 回读一次，若车况已是目标状态
    /// 按成功论（「回执被拒绝，但车况已是目标状态」）；
    /// Ambiguous → 回读确认则成（rescue），否则如实告知
    /// 无法判定
    private func settle(action: HjAction, polled: PCZhiyunPolled,
                        expectation: PCExpectation?) async throws -> PCSnapshot? {
        switch polled {
        case .ok:
            PCZhiyunTicketStore.clear()
            guard let expectation else { return await readSnapshot() }
            if let snap = await observe(expectation) { return snap }
            if !expectationVerifiable(expectation, action: action) {
                return await readSnapshot()
            }
            throw PCError(message: "服务端说已执行，但车况没更新。请到车边确认。")
        case .rejected(let reason):
            PCZhiyunTicketStore.clear()
            if let expectation, let snap = await readSnapshotOnce(),
               expectation.check(snap) {
                return snap
            }
            throw PCError(message: reason)
        case .ambiguous, .pending:
            if let expectation, await observe(expectation) != nil {
                PCZhiyunTicketStore.clear()
                return await readSnapshot()
            }
            // 票据保留：下次执行/启动续查（他的 resume 语义）
            throw PCError(message: "车辆没回报结果，指令可能已经执行。请到车边确认。")
        }
    }

    /// 期望字段是否在智云映射的字段集内（车窗/天窗/尾门/
    /// 座椅等不在映射内 → 回读无从验证，不据此判失败）
    private func expectationVerifiable(_ expectation: PCExpectation,
                                       action: HjAction) -> Bool {
        switch action {
        case .lock, .unlock, .engineStart, .engineStop, .climateOn, .climateOff, .climateTemp:
            return true
        default:
            return false
        }
    }

    private func readSnapshot() async -> PCSnapshot? {
        let reply = await client.vehicleState(vin: vin)
        guard reply.ok, let data = reply.dataObject else { return nil }
        let snap = PCZhiyunMapper.snapshot(from: data, vehicleId: creds.vehicleId)
        PCConditionCache.shared.store(snap, vin: vin)
        return snap
    }

    private func readSnapshotOnce() async -> PCSnapshot? {
        await readSnapshot()
    }

    /// 回读追赶：最多 3 次 × 1.5s，命中期望即返回快照
    private func observe(_ expectation: PCExpectation) async -> PCSnapshot? {
        for i in 0..<3 {
            if i > 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            if let snap = await readSnapshot(), expectation.check(snap) {
                return snap
            }
        }
        return nil
    }
}

private extension StoredVehicle {
    var airTypeInt: Int? { Int(airType) }
    var sunroofTypeInt: Int? { Int(sunroofType) }
}
