import AppIntents
import Foundation

/// 快捷指令（v97，Lu 拍板「两个都做」之一）：已接通的 16 条车控命令各做一个
/// AppIntent（v122 补后备箱锁、主驾座椅加热开/关 3 条，均走已实证协议）；
/// v123 再补官方同名的 6 个诚实占位（尾门开/关、方向盘加热开/关、
/// 一键升温开/关——协议未抓包，perform 只回「参数待抓包，暂不可用」，
/// 不发任何命令），共 22 个。
/// v183：尾门开/关、方向盘加热开/关的 A 线参数由 hajirui 1.0.4
/// 未混淆版反编译确证转正（见 CheryAPI.liftgateCommand /
/// steeringWheelCommand），A 线只剩一键升温开/关仍是占位。
/// v184：再补哨兵模式开/关（双线确证）与防盗提醒开/关（仅
/// A 线确证、ASC 执行时诚实报错），共 26 个。
/// 在 App 进程内独立于 UI 执行——读钥匙串会话 → PIN 静默验证
/// （PinVault 预存 PIN → 公钥接口 + 车控密码校验路径）→ CheryAPI 发命令 →
/// 结果查询接口 轮询确认（寻车不轮询，同官方 App 口径，v96 实证）。
/// 全程不打开 App（openAppWhenRun = false）。
/// 如实反馈：成功回固定 dialog；失败一律抛错由系统展示原因——无会话提示
/// 先登录、会话过期提示重新登录、没预存 PIN 提示先去 App 预存、车端拒绝
/// 时 失败原因字段 原样呈现，绝不假报成功。

// MARK: - 执行器

enum CarControlExecutor {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static func requireSession() throws -> Session {
        guard let sess = CheryAPI.loadSession() else {
            throw Failure(message: "尚未登录，请先打开瑞云智行 App 登录")
        }
        if isExpired(sess) {
            throw Failure(message: "登录已过期，请打开瑞云智行 App 重新登录")
        }
        return sess
    }

    /// SDK 令牌字段 过期判断：sdkExpire 格式服务端未定死，毫秒时间戳与
    /// "yyyy-MM-dd HH:mm:ss" 两种都试；都解析不出就不拦（会话在就先用，
    /// 真失效时服务端拒绝信息会如实抛出）。
    private static func isExpired(_ sess: Session) -> Bool {
        let raw = sess.sdkExpire.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { return false }
        if let ms = Double(raw), ms > 1_000_000_000_000 {
            return Date().timeIntervalSince1970 * 1000 > ms
        }
        if let sec = Double(raw), sec > 1_000_000_000, sec < 100_000_000_000 {
            return Date().timeIntervalSince1970 > sec
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let d = f.date(from: raw) { return Date() > d }
        return false
    }

    /// PIN 静默验证：没预存 → 提示先去 App 预存；车控密码校验路径 被服务端
    /// 拒绝（密码多半已在官方 App 改过）→ 清除预存并如实报错，不盲重试
    /// （与 AppStore.submitPin(silent:) 同口径）；其他失败（网络等）原样抛出、
    /// 不清预存。
    /// 返回 jtwToken（v161：ASC 锁车请求要带 x-rc-pwd；A 线命令
    /// 不用它、照旧丢弃，故标 discardableResult 不改既有调用）
    @discardableResult
    private static func authorize(_ sess: Session) async throws -> String {
        guard let pin = PinVault.load() else {
            throw Failure(message: "未预存车控密码，请先打开瑞云智行 App，在设置里预存车控密码")
        }
        let key = try await CheryAPI.getPublicKey(sess)
        do {
            return try await CheryAPI.pinValid(sess, pin: pin, publicKeyB64: key).jtwToken
        } catch let e as APIError where e.message.contains(K.asdValidPath) {
            PinVault.delete()
            throw Failure(message: "车控密码验证失败（密码可能已修改），已清除预存，请打开瑞云智行 App 重新输入")
        }
    }

    /// 轮询确认（与 AppStore.executeEngine 同口径）：result=0 成功；
    /// result=1 且带 失败原因字段 是终局失败、原样抛出；轮询到底未确认如实报错
    private static func confirm(_ sess: Session, seq: String) async throws {
        for _ in 0..<10 {
            await CheryAPI.sleep(ms: 2000)
            let detail = try await CheryAPI.findResultDetail(sess, seq: seq)
            if detail.result == 0 { return }
            if detail.result == 1, let msg = detail.codeMsg {
                throw Failure(message: msg)
            }
        }
        throw Failure(message: "执行结果未确认")
    }

    /// 按车能力预检（v185，fail-closed）：有确证映射的动作在
    /// 发命令（乃至 PIN 验证）之前先查会话能力集——无权限表
    /// （从未拉到 / 拉取失败）与表中明确没有该能力都拦下、
    /// 诚实报错，绝不发命令。文案分两态：无表说「未获取到」，
    /// 有表无此键说「不支持」，不拿猜测冒充结论
    private static func requireCapability(_ sess: Session, _ keys: [String]) throws {
        guard let caps = sess.capabilities else {
            throw Failure(message: "未获取到本车功能权限，暂不能执行")
        }
        guard keys.contains(where: { caps.contains($0) }) else {
            throw Failure(message: "本车不支持此功能")
        }
    }

    /// 统一入口：会话检查 → 能力预检（v185，capability 非空
    /// 时）→ 静默验证 → 执行命令体。
    /// v165：ASC 线经 asc 闭包分发到 LionAPI（NTSP 全控制），
    /// asc 闭包拿到 PIN 静默验证的 jtwToken；未提供 asc 闭包
    /// 的命令在 ASC 线仍走诚实占位
    private static func run(asc: ((Session, String) async throws -> Void)? = nil,
                            capability: [String]? = nil,
                            _ body: (Session) async throws -> Void) async throws {
        let sess = try requireSession()
        if let capability { try requireCapability(sess, capability) }
        if sess.channel == .asc {
            guard let asc else { throw Failure(message: "参数待抓包，暂不可用") }
            let token = try await authorize(sess)
            do { try await asc(sess, token) }
            catch let e as APIError { throw Failure(message: e.message) }
            return
        }
        try await authorize(sess)
        try await body(sess)
    }

    /// 一键升温的 ASC 专用入口（v165）：A 线仍无参数——
    /// 返回 false 让 Intent 照旧回占位 dialog；ASC 线有参数
    /// → 真执行后返回 true。（v183 前尾门 / 方向盘加热也走
    /// 这里，A 线参数确证后已转正到下方双线入口）
    private static func ascOnly(_ body: (Session, String) async throws -> Void) async throws -> Bool {
        let sess = try requireSession()
        guard sess.channel == .asc else { return false }
        let token = try await authorize(sess)
        do { try await body(sess, token) }
        catch let e as APIError { throw Failure(message: e.message) }
        return true
    }

    /// 电动尾门开/关（v183 A 线转正）：A 线走真实 vehicleCommand
    /// + 结果轮询确认（参数见 CheryAPI.liftgateCommand 注释，
    /// 方向待 Lu 实车核对）；ASC 线仍走 NTSP tailgateControl
    static func tailgate(open: Bool) async throws {
        try await run(asc: { sess, token in
            try await LionAPI.tailgate(sess, open: open, jtwToken: token)
        }, capability: [open ? Capabilities.trunkOpen : Capabilities.trunkClose]) { sess in
            let seq = try await CheryAPI.liftgateCommand(sess, open: open)
            try await confirm(sess, seq: seq)
        }
    }

    /// 方向盘加热开/关（v183 A 线转正）：A 线无已知状态字段，
    /// 确认走结果轮询（result=0 成功、终局失败原样抛，同其他
    /// 命令口径）；ASC 线仍走 NTSP steeringWheelControl
    static func steeringWheel(on: Bool) async throws {
        try await run(asc: { sess, token in
            try await LionAPI.steeringWheel(sess, on: on, jtwToken: token)
        }, capability: [on ? Capabilities.steeringHeatOn : Capabilities.steeringHeatOff]) { sess in
            let seq = try await CheryAPI.steeringWheelCommand(sess, on: on)
            try await confirm(sess, seq: seq)
        }
    }

    /// 哨兵模式开/关（v184）：双线都有确证参数——A 线
    /// sentinelSwitch（整数开关字段）+ 结果轮询确认；ASC 线
    /// sentinel/mode + rt/data 回读 sentinelMode 确认
    /// （LionAPI.sentinel）。参数来源见 CheryAPI.sentinelCommand
    static func sentinel(on: Bool) async throws {
        try await run(asc: { sess, token in
            _ = try await LionAPI.sentinel(sess, on: on, jtwToken: token)
        }, capability: [on ? Capabilities.sentinelOn : Capabilities.sentinelOff]) { sess in
            let seq = try await CheryAPI.sentinelCommand(sess, on: on)
            try await confirm(sess, seq: seq)
        }
    }

    /// 防盗提醒开/关（v184）：只有 A 线有确证参数（SET 走
    /// vehicleCommand + 结果轮询）；ASC 侧 theftAlarm/setSwitch
    /// 参数未确证（FULL-DIG §2.2 载荷栏为空），照诚实口径
    /// 报错、不发任何命令。
    /// v185：本功能在 27 键能力矩阵里无对应键（无映射）——
    /// 执行侧不做能力预检（无从查起），显隐只在瓷砖层按
    /// 「有表才显示」收口（见 TopViewPage.tileVisible）
    static func theftRemind(on: Bool) async throws {
        try await run(asc: { _, _ in
            throw APIError(message: "当前车型通道暂不支持防盗提醒")
        }) { sess in
            let seq = try await CheryAPI.theftRemindSet(sess, on: on)
            try await confirm(sess, seq: seq)
        }
    }

    /// 一键升温（ASC）：airControl 的 rapidHeat 联动字段；
    /// 基础块带开空调 + 当前目标温度（读不到兜底 20.0）。
    /// v185：一键升温在 27 键能力矩阵里无对应键（无映射），
    /// 不做能力预检——它本身就是「A 线无参数、ASC 才有」的
    /// 诚实占位型功能，口径维持原样
    static func rapidHeat(on: Bool) async throws -> Bool {
        try await ascOnly { sess, token in
            let temp = await currentAirTemp(sess)
            try await LionAPI.air(sess, on: true, temperature: temp,
                                  extra: [(K.rapidHeat, on ? "1" : "0")], jtwToken: token)
        }
    }

    /// ASC 锁车（v161）：PIN 静默验证拿 jtwToken → lioncloud
    /// lockControl + 状态轮询确认（LionAPI.lockAndConfirm）；
    /// 服务端消息经 Failure 原样呈现，与 A 线口径一致
    private static func ascLock(_ sess: Session, lock: Bool) async throws {
        let token = try await authorize(sess)
        do {
            _ = try await LionAPI.lockAndConfirm(sess, lock: lock, jtwToken: token)
        } catch let e as APIError {
            throw Failure(message: e.message)
        }
    }

    static func lockDoor() async throws {
        let sess = try requireSession()
        try requireCapability(sess, [Capabilities.lock])
        if sess.channel == .asc {
            try await ascLock(sess, lock: true)
            return
        }
        try await run { sess in
            let seq = try await CheryAPI.doorCommand(sess, lock: true)
            try await confirm(sess, seq: seq)
        }
    }

    static func unlockDoor() async throws {
        let sess = try requireSession()
        try requireCapability(sess, [Capabilities.unlock])
        if sess.channel == .asc {
            try await ascLock(sess, lock: false)
            return
        }
        try await run { sess in
            let seq = try await CheryAPI.doorCommand(sess, lock: false)
            try await confirm(sess, seq: seq)
        }
    }

    static func startEngine() async throws {
        try await run(asc: { sess, token in
            _ = try await LionAPI.engine(sess, start: true, jtwToken: token)
        }, capability: [Capabilities.engineStart]) { sess in
            let seq = try await CheryAPI.engineCommand(sess, start: true)
            try await confirm(sess, seq: seq)
        }
    }

    static func stopEngine() async throws {
        try await run(asc: { sess, token in
            _ = try await LionAPI.engine(sess, start: false, jtwToken: token)
        }, capability: [Capabilities.engineStop]) { sess in
            let seq = try await CheryAPI.engineCommand(sess, start: false)
            try await confirm(sess, seq: seq)
        }
    }

    /// 寻车不轮询（官方 App 即发即走，v96 抓包实证）：命令被接受即完成；
    /// 非 200 时 findCarCommand 已把服务端 结果消息字段 原样放进 APIError
    static func findCar() async throws {
        try await run(asc: { sess, token in
            try await LionAPI.findCar(sess, jtwToken: token)
        }, capability: [Capabilities.findCar]) { sess in
            _ = try await CheryAPI.findCarCommand(sess)
        }
    }

    /// state 是 A 线命令值（"1" 通风 / "0" 关闭 / "3" 全开）；
    /// ASC 线映射到 NTSP controlType（"2" 通风 / "0" 关闭 /
    /// "1" 全开）+ 目标状态值（与 A 线状态枚举同值域）
    static func window(state: String) async throws {
        let ct: String, target: String
        switch state {
        case "1": ct = "2"; target = "1"
        case "3": ct = "1"; target = "3"
        default: ct = "0"; target = "2"
        }
        // v185：三个方向各有确证键（通风 / 全开 / 关闭分开查）
        let capKey = state == "1" ? Capabilities.windowVent
            : (state == "3" ? Capabilities.windowOpen : Capabilities.windowClose)
        try await run(asc: { sess, token in
            _ = try await LionAPI.window(sess, controlType: ct, statusTarget: target, jtwToken: token)
        }, capability: [capKey]) { sess in
            let seq = try await CheryAPI.windowCommand(sess, state: state)
            try await confirm(sess, seq: seq)
        }
    }

    /// 开空调的目标温度：读一次车况取 驾驶位温度读数（与 App 内口径一致），
    /// 读不到兜底 20.0（Lu 抓包里的常用温度带）
    private static func currentAirTemp(_ sess: Session) async -> String {
        // v165：按通道取车况（ASC 走 LionAPI，字段同名）
        let cond = sess.channel == .asc
            ? (try? await LionAPI.getCondition(sess))
            : (try? await CheryAPI.getCondition(sess))
        if let cond {
            if let s = cond[K.lAreaTemp] as? String, !s.isEmpty { return s }
            if let n = cond[K.lAreaTemp] as? NSNumber { return n.stringValue }
        }
        return "20.0"
    }

    static func airOn() async throws {
        try await run(asc: { sess, token in
            let temp = await currentAirTemp(sess)
            try await LionAPI.air(sess, on: true, temperature: temp, jtwToken: token)
        }, capability: [Capabilities.climateOn]) { sess in
            let temp = await currentAirTemp(sess)
            let seq = try await CheryAPI.airCommand(sess, on: true, temperature: temp)
            try await confirm(sess, seq: seq)
        }
    }

    static func airOff() async throws {
        try await run(asc: { sess, token in
            try await LionAPI.air(sess, on: false, temperature: "0", jtwToken: token)
        }, capability: [Capabilities.climateOff]) { sess in
            let seq = try await CheryAPI.airCommand(sess, on: false, temperature: "0")
            try await confirm(sess, seq: seq)
        }
    }

    static func sunroof(op: String) async throws {
        // v185：开 / 翘 / 关各有确证键，按 op 分开查
        let capKey = op == "1" ? Capabilities.sunroofOpen
            : (op == "2" ? Capabilities.sunroofTilt : Capabilities.sunroofClose)
        try await run(asc: { sess, token in
            _ = try await LionAPI.sunroof(sess, op: op, jtwToken: token)
        }, capability: [capKey]) { sess in
            let seq = try await CheryAPI.sunroofCommand(sess, op: op)
            try await confirm(sess, seq: seq)
        }
    }

    /// 后备箱解锁不轮询（官方 App 即发即走、靠刷车况确认，2026-11-29
    /// 抓包实证）：命令被接受（200 + 序号）即完成；非 200 时
    /// trunkCommand 已把服务端 结果消息字段 原样放进 APIError。
    /// 命令只有「解锁」一向（与九宫格「开后备箱」同一命令）
    static func openTrunk() async throws {
        // v185：trunkOpen 是双 id 键（20701 尾门 / 20502 后备箱
        // 解锁任一即授权）——本 Intent 走的正是 20502 那条老
        // 解锁命令，映射确证
        try await run(asc: { sess, token in
            try await LionAPI.tailgate(sess, open: true, jtwToken: token)
        }, capability: [Capabilities.trunkOpen]) { sess in
            _ = try await CheryAPI.trunkCommand(sess)
        }
    }

    /// 主驾座椅加热开/关：与 App 内 seatOrder 同口径——基础块照
    /// 当时空调语境带全（空调开 → 开命令 + 当前目标温度；空调关 →
    /// 关命令 + 温度 "0"），只切座椅、不顺带开关空调；座椅字段
    /// 主驾加热字段 开 "2" / 关 "0"，走轮询确认（同空调单）
    static func driverSeatHeat(on: Bool) async throws {
        try await run(asc: { sess, token in
            // NTSP 座椅走 seatControl 独立接口，不带空调语境
            try await LionAPI.seat(sess, fields: [(K.mSeatHeating, on ? "2" : "0")],
                                   jtwToken: token)
        }, capability: [Capabilities.seatHeatDriver]) { sess in
            var acOn = false
            if let cond = try? await CheryAPI.getCondition(sess) {
                // 状态枚举：空调字段 0=开 / 1=关（与命令枚举相反）
                let state = (cond[K.airState] as? String)
                    ?? (cond[K.airState] as? NSNumber)?.stringValue
                acOn = (state == "0")
            }
            let temp = acOn ? await currentAirTemp(sess) : "0"
            let seq = try await CheryAPI.airCommand(
                sess, on: acOn, temperature: temp,
                seat: (K.dSeatHeatingState, on ? "2" : "0"))
            try await confirm(sess, seq: seq)
        }
    }
}

// MARK: - Intents（16 个真指令，与已接通命令一一对应；占位 6 个在下方）

struct LockCarIntent: AppIntent {
    static var title: LocalizedStringResource = "锁车"
    static var description = IntentDescription("远程上锁")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.lockDoor()
        return .result(dialog: "上锁成功")
    }
}

struct UnlockCarIntent: AppIntent {
    static var title: LocalizedStringResource = "解锁"
    static var description = IntentDescription("远程解锁")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.unlockDoor()
        return .result(dialog: "解锁成功")
    }
}

struct StartEngineIntent: AppIntent {
    static var title: LocalizedStringResource = "远程启动"
    static var description = IntentDescription("远程启动车辆（15 分钟）")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.startEngine()
        return .result(dialog: "启动成功")
    }
}

struct StopEngineIntent: AppIntent {
    static var title: LocalizedStringResource = "熄火"
    static var description = IntentDescription("远程熄火")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.stopEngine()
        return .result(dialog: "熄火成功")
    }
}

struct FindCarIntent: AppIntent {
    static var title: LocalizedStringResource = "寻车"
    static var description = IntentDescription("闪灯鸣笛寻车")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.findCar()
        return .result(dialog: "寻车成功")
    }
}

struct VentilateWindowsIntent: AppIntent {
    static var title: LocalizedStringResource = "车窗通风"
    static var description = IntentDescription("四窗开到通风位")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.window(state: "1")
        return .result(dialog: "车窗通风成功")
    }
}

struct CloseWindowsIntent: AppIntent {
    static var title: LocalizedStringResource = "关闭车窗"
    static var description = IntentDescription("关闭全部车窗")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.window(state: "0")
        return .result(dialog: "车窗关闭成功")
    }
}

struct OpenWindowsIntent: AppIntent {
    static var title: LocalizedStringResource = "打开车窗"
    static var description = IntentDescription("四窗全开")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.window(state: "3")
        return .result(dialog: "车窗全开成功")
    }
}

struct AirConditionerOnIntent: AppIntent {
    static var title: LocalizedStringResource = "开空调"
    static var description = IntentDescription("远程开启空调（15 分钟）")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.airOn()
        return .result(dialog: "空调开启成功")
    }
}

struct AirConditionerOffIntent: AppIntent {
    static var title: LocalizedStringResource = "关空调"
    static var description = IntentDescription("远程关闭空调")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.airOff()
        return .result(dialog: "空调关闭成功")
    }
}

struct OpenSunroofIntent: AppIntent {
    static var title: LocalizedStringResource = "打开天窗"
    static var description = IntentDescription("天窗全开")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.sunroof(op: "1")
        return .result(dialog: "天窗打开成功")
    }
}

struct TiltSunroofIntent: AppIntent {
    static var title: LocalizedStringResource = "天窗翘起"
    static var description = IntentDescription("天窗翘起通风")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.sunroof(op: "2")
        return .result(dialog: "天窗翘起成功")
    }
}

struct CloseSunroofIntent: AppIntent {
    static var title: LocalizedStringResource = "关闭天窗"
    static var description = IntentDescription("关闭天窗")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.sunroof(op: "0")
        return .result(dialog: "天窗关闭成功")
    }
}

struct OpenTrunkIntent: AppIntent {
    static var title: LocalizedStringResource = "打开后备箱锁"
    static var description = IntentDescription("解锁后备箱")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.openTrunk()
        return .result(dialog: "后备箱解锁成功")
    }
}

struct DriverSeatHeatOnIntent: AppIntent {
    static var title: LocalizedStringResource = "打开主驾座椅加热"
    static var description = IntentDescription("开启主驾驶座椅加热")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.driverSeatHeat(on: true)
        return .result(dialog: "主驾座椅加热开启成功")
    }
}

struct DriverSeatHeatOffIntent: AppIntent {
    static var title: LocalizedStringResource = "关闭主驾座椅加热"
    static var description = IntentDescription("关闭主驾驶座椅加热")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.driverSeatHeat(on: false)
        return .result(dialog: "主驾座椅加热关闭成功")
    }
}

// MARK: - 双线 Intents（6 个，v123 占位 → v165 ASC 接真协议 → v183 A 线尾门/方向盘转正）

/// 尾门开/关、方向盘加热开/关：v165 起 ASC 线有 NTSP 参数；
/// v183 起 A 线参数亦确证（hajirui 1.0.4 反编译），双线都经
/// 执行器真执行、成功回成功 dialog、失败抛错原样呈现。
/// 一键升温开/关：A 线参数仍未确证，A 线会话照旧只回未开放
/// dialog（诚实占位不变），ASC 线经执行器 ascOnly 真执行。

struct OpenTailgateIntent: AppIntent {
    static var title: LocalizedStringResource = "打开尾门"
    static var description = IntentDescription("打开电动尾门")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.tailgate(open: true)
        return .result(dialog: "尾门已打开")
    }
}

struct CloseTailgateIntent: AppIntent {
    static var title: LocalizedStringResource = "关闭尾门"
    static var description = IntentDescription("关闭电动尾门")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.tailgate(open: false)
        return .result(dialog: "尾门已关闭")
    }
}

struct SteeringWheelHeatOnIntent: AppIntent {
    static var title: LocalizedStringResource = "打开方向盘加热"
    static var description = IntentDescription("开启方向盘加热")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.steeringWheel(on: true)
        return .result(dialog: "方向盘加热已开启")
    }
}

struct SteeringWheelHeatOffIntent: AppIntent {
    static var title: LocalizedStringResource = "关闭方向盘加热"
    static var description = IntentDescription("关闭方向盘加热")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.steeringWheel(on: false)
        return .result(dialog: "方向盘加热已关闭")
    }
}

/// 哨兵模式开/关（v184）：双线真执行（见执行器 sentinel）。
/// 与本文件现行 22 个 Intent 同式（无 isDiscoverable 声明 =
/// 可在快捷指令 App 里手动选用；不占 AppShortcuts 的 10 条
/// 短语位，同 v122/v123 新增口径）
struct SentinelOnIntent: AppIntent {
    static var title: LocalizedStringResource = "打开哨兵模式"
    static var description = IntentDescription("开启哨兵模式")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.sentinel(on: true)
        return .result(dialog: "哨兵模式已打开")
    }
}

struct SentinelOffIntent: AppIntent {
    static var title: LocalizedStringResource = "关闭哨兵模式"
    static var description = IntentDescription("关闭哨兵模式")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.sentinel(on: false)
        return .result(dialog: "哨兵模式已关闭")
    }
}

/// 防盗提醒开/关（v184）：A 线真执行；ASC 会话执行时由执行器
/// 诚实报错（参数未确证），不发命令
struct TheftRemindOnIntent: AppIntent {
    static var title: LocalizedStringResource = "打开防盗提醒"
    static var description = IntentDescription("开启防盗提醒")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.theftRemind(on: true)
        return .result(dialog: "防盗提醒已打开")
    }
}

struct TheftRemindOffIntent: AppIntent {
    static var title: LocalizedStringResource = "关闭防盗提醒"
    static var description = IntentDescription("关闭防盗提醒")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await CarControlExecutor.theftRemind(on: false)
        return .result(dialog: "防盗提醒已关闭")
    }
}

struct OneKeyWarmOnIntent: AppIntent {
    static var title: LocalizedStringResource = "打开一键升温"
    static var description = IntentDescription("开启一键升温")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if try await CarControlExecutor.rapidHeat(on: true) {
            return .result(dialog: "一键升温已开启")
        }
        return .result(dialog: "打开一键升温参数待抓包，暂不可用")
    }
}

struct OneKeyWarmOffIntent: AppIntent {
    static var title: LocalizedStringResource = "关闭一键升温"
    static var description = IntentDescription("关闭一键升温")
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if try await CarControlExecutor.rapidHeat(on: false) {
            return .result(dialog: "一键升温已关闭")
        }
        return .result(dialog: "关闭一键升温参数待抓包，暂不可用")
    }
}

// MARK: - Siri 短语（App Shortcuts）

/// 系统对 App Shortcuts 的展示上限是 10 条，这里放最常用的 10 个；
/// 天窗 3 个、v122 新增 3 个（后备箱锁、主驾座椅加热开/关）与
/// v123 占位 6 个不占短语位，仍可在快捷指令 App 里手动选用。
/// 每条短语必须含应用名占位（\(.applicationName)），否则系统不收。
struct CheryCarShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LockCarIntent(),
                    phrases: ["用\(.applicationName)锁车"],
                    shortTitle: "锁车", systemImageName: "lock.fill")
        AppShortcut(intent: UnlockCarIntent(),
                    phrases: ["用\(.applicationName)解锁"],
                    shortTitle: "解锁", systemImageName: "lock.open.fill")
        AppShortcut(intent: StartEngineIntent(),
                    phrases: ["用\(.applicationName)启动车辆"],
                    shortTitle: "远程启动", systemImageName: "power")
        AppShortcut(intent: StopEngineIntent(),
                    phrases: ["用\(.applicationName)熄火"],
                    shortTitle: "熄火", systemImageName: "power")
        AppShortcut(intent: FindCarIntent(),
                    phrases: ["用\(.applicationName)寻车"],
                    shortTitle: "寻车", systemImageName: "megaphone.fill")
        AppShortcut(intent: VentilateWindowsIntent(),
                    phrases: ["用\(.applicationName)车窗通风"],
                    shortTitle: "车窗通风", systemImageName: "wind")
        AppShortcut(intent: CloseWindowsIntent(),
                    phrases: ["用\(.applicationName)关闭车窗"],
                    shortTitle: "关闭车窗", systemImageName: "rectangle.inset.filled")
        AppShortcut(intent: OpenWindowsIntent(),
                    phrases: ["用\(.applicationName)打开车窗"],
                    shortTitle: "打开车窗", systemImageName: "rectangle.inset.filled")
        AppShortcut(intent: AirConditionerOnIntent(),
                    phrases: ["用\(.applicationName)开空调"],
                    shortTitle: "开空调", systemImageName: "snowflake")
        AppShortcut(intent: AirConditionerOffIntent(),
                    phrases: ["用\(.applicationName)关空调"],
                    shortTitle: "关空调", systemImageName: "snowflake")
    }
}
