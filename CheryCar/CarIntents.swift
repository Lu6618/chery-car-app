import AppIntents
import Foundation

/// 快捷指令（24 个 AppIntent，清单与 v188 一致）：在 App 进程
/// 内独立于 UI 执行——读钥匙串会话 → 能力预检 → PIN 静默验证
/// → 发命令 → 确认，全程不打开 App（openAppWhenRun = false）。
/// v189 协议全换：执行器改走 ProtocolCore 的 PCControlEngine
/// （他的 HjAction + Plan + 确认状态机），本文件只剩「会话 /
/// 能力 / PIN 三道前置 + 错误文案」的适配，协议行为全在 Core。
/// 如实反馈：成功回固定 dialog；失败一律抛错由系统展示原因——
/// 无会话提示先登录、会话过期提示重新登录、没预存 PIN 提示先
/// 去 App 预存、车端拒绝原样呈现，绝不假报成功。
/// 一键升温开/关：在他的模型里是 catalog 的 heating_control，
/// 属第三步实验功能区——本步照旧回占位 dialog（rapidHeat 恒
/// 返回 false），不发任何命令。

// MARK: - 执行器

enum CarControlExecutor {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static func requireCreds() throws -> StoredCredentials {
        guard let creds = PCSessionStore.load() else {
            throw Failure(message: "尚未登录，请先打开瑞云智行 App 登录")
        }
        return creds
    }

    /// 按车能力预检（v185，fail-closed）：有确证映射的动作在
    /// 发命令（乃至 PIN 验证）之前先查会话能力集——无权限表
    /// 与表中明确没有该能力都拦下、诚实报错，绝不发命令。
    /// 文案分两态：无表说「未获取到」，有表无此键说「不支持」
    private static func requireCapability(_ creds: StoredCredentials, _ keys: [String]) throws {
        guard let caps = creds.capabilitySet else {
            throw Failure(message: "未获取到本车功能权限，暂不能执行")
        }
        guard keys.contains(where: { caps.contains($0) }) else {
            throw Failure(message: "本车不支持此功能")
        }
    }

    /// 统一入口：会话 → 能力预检 → 引擎执行（引擎内部完成
    /// 会话主动续期 / PIN 票据 / Guard / 通道 Plan / 确认）。
    /// 错误翻译：没票据又没预存 PIN → 提示去 App 预存；预存
    /// PIN 被拒 → 清预存并如实报错（不盲重试）；未授权 / 会话
    /// 过期 / 其余失败 → 原文或定版文案
    private static func run(_ action: HjAction, capability keys: [String]) async throws {
        let creds = try requireCreds()
        try requireCapability(creds, keys)
        let engine = PCControlEngine(creds: creds, pinProvider: { PinVault.load() })
        do {
            _ = try await engine.execute(action)
        } catch is PCNeedsPinError {
            throw Failure(message: "未预存车控密码，请先打开瑞云智行 App，在设置里预存车控密码")
        } catch is PCWrongPinError {
            PinVault.delete()
            throw Failure(message: "车控密码验证失败（密码可能已修改），已清除预存，请打开瑞云智行 App 重新输入")
        } catch let e as PCUnauthorizedError {
            throw Failure(message: e.message)
        } catch is PCSessionExpired {
            throw Failure(message: "登录已过期，请打开瑞云智行 App 重新登录")
        } catch let e as PCError {
            throw Failure(message: e.message)
        }
        // 引擎续期换了令牌时把最新凭据落盘 + 同步镜像
        if engine.creds != creds {
            PCSessionStore.save(engine.creds)
            SharedCreds.syncSession(engine.creds)
        }
    }

    /// 开空调的目标温度：按通道现拉一次车况取 Snapshot 的
    /// climateTemp（与 App 内口径一致），读不到兜底 20.0
    private static func currentClimateTemp(_ creds: StoredCredentials) async -> Double {
        let snap: PCSnapshot?
        switch creds.channel {
        case .lion:
            let body = try? await PCLionClient(session: PCLionSession(creds: creds)).realtimeData()
            snap = body.map { PCMapper.snapshot(from: $0, channel: .lion, vehicleId: creds.vehicleId) }
        case .vck:
            let body = try? await PCVckClient(creds: creds).getCondition()
            snap = body.map { PCMapper.snapshot(from: $0, channel: .vck, vehicleId: creds.vehicleId) }
        default:
            snap = nil
        }
        return snap?.climateTemp ?? 20.0
    }

    static func lockDoor() async throws {
        try await run(.lock, capability: [PCCapabilities.lock])
    }

    static func unlockDoor() async throws {
        try await run(.unlock, capability: [PCCapabilities.unlock])
    }

    static func startEngine() async throws {
        try await run(.engineStart, capability: [PCCapabilities.engineStart])
    }

    static func stopEngine() async throws {
        try await run(.engineStop, capability: [PCCapabilities.engineStop])
    }

    static func findCar() async throws {
        try await run(.findCar(.both), capability: [PCCapabilities.findCar])
    }

    /// state 是 UI 命令值（"1" 通风 / "0" 关闭 / "3" 全开），
    /// 映射到他的 windowsVent / windowsClose / windowsOpen；
    /// 三个方向各有确证能力键，分开查（v185 口径）
    static func window(state: String) async throws {
        switch state {
        case "1":
            try await run(.windowsVent, capability: [PCCapabilities.windowVent])
        case "3":
            try await run(.windowsOpen, capability: [PCCapabilities.windowOpen])
        default:
            try await run(.windowsClose, capability: [PCCapabilities.windowClose])
        }
    }

    static func airOn() async throws {
        let creds = try requireCreds()
        try requireCapability(creds, [PCCapabilities.climateOn])
        let temp = await currentClimateTemp(creds)
        try await run(.climateOn(temp: temp), capability: [PCCapabilities.climateOn])
    }

    static func airOff() async throws {
        try await run(.climateOff, capability: [PCCapabilities.climateOff])
    }

    /// op 是 UI 命令值（"1" 打开 / "2" 翘起 / "0" 关闭），开 /
    /// 翘 / 关各有确证能力键，按 op 分开查（v185 口径）
    static func sunroof(op: String) async throws {
        switch op {
        case "1":
            try await run(.sunroofOpen, capability: [PCCapabilities.sunroofOpen])
        case "2":
            try await run(.sunroofTilt, capability: [PCCapabilities.sunroofTilt])
        default:
            try await run(.sunroofClose, capability: [PCCapabilities.sunroofClose])
        }
    }

    /// 后备箱解锁（与九宫格「开后备箱」同一动作 = 他的 trunkOpen）
    static func openTrunk() async throws {
        try await run(.trunkOpen, capability: [PCCapabilities.trunkOpen])
    }

    /// 电动尾门开/关（他的 trunkOpen / trunkClose）
    static func tailgate(open: Bool) async throws {
        try await run(open ? .trunkOpen : .trunkClose,
                      capability: [open ? PCCapabilities.trunkOpen : PCCapabilities.trunkClose])
    }

    /// 方向盘加热开/关（他的 steeringHeat 动作）
    static func steeringWheel(on: Bool) async throws {
        try await run(on ? .steeringHeat : .steeringOff,
                      capability: [on ? PCCapabilities.steeringHeatOn : PCCapabilities.steeringHeatOff])
    }

    /// 哨兵模式开/关（他的 sentinelOn / sentinelOff）
    static func sentinel(on: Bool) async throws {
        try await run(on ? .sentinelOn : .sentinelOff,
                      capability: [on ? PCCapabilities.sentinelOn : PCCapabilities.sentinelOff])
    }

    /// 主驾座椅加热开/关（他的 seat 动作：driver × heat，
    /// 开 = 2 档，与 App 内口径一致）
    static func driverSeatHeat(on: Bool) async throws {
        try await run(.seat(slot: .driver, mode: .heat, level: on ? 2 : 0),
                      capability: [PCCapabilities.seatHeatDriver])
    }

    /// 一键升温：他的 catalog 功能（heating_control），属第三
    /// 步实验功能区——本步恒回 false，Intent 照旧回占位 dialog
    static func rapidHeat(on: Bool) async throws -> Bool {
        _ = on
        return false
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
