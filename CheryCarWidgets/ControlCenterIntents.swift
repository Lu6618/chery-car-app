import AppIntents
import Foundation

/// 控制中心控件专用 Intent（v150 从 ControlClient.swift 拆出，仍为
/// 扩展独占）：与小组件按钮 Intent 的分工不变——控件走系统自有呈现，
/// 不带忙碌标记、也不带灵动岛包装，perform 继续在扩展进程执行
/// （本文件不进主 App target，这批 Intent 不遵循「换宿主」路径）。
/// 执行体仍是 ControlClient.swift 的 WidgetCarClient（双 target
/// 共享，扩展侧照常可见），命令语义与拆分前逐字一致。

/// 锁车开关的 SetValueIntent（控制中心 Toggle 用）：value = 目标锁止状态
@available(iOS 18.0, *)
struct SetLockStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "锁车开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "上锁")
    var value: Bool

    func perform() async throws -> some IntentResult {
        if value {
            try await WidgetCarClient.performLock()
        } else {
            try await WidgetCarClient.performUnlock()
        }
        return .result()
    }
}

/// 空调开关的 SetValueIntent（控制中心 Toggle 用）：value = 目标开启状态
@available(iOS 18.0, *)
struct SetAirStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "空调开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "开启")
    var value: Bool

    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performAir(on: value)
        return .result()
    }
}

struct FindCarWidgetIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "寻车"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performFindCar()
        return .result()
    }
}

/// 发动机开关的 SetValueIntent（v141，控制中心 Toggle 用）：
/// value = 目标运行状态（true 启动 / false 熄火），与锁车/空调开关同构
@available(iOS 18.0, *)
struct SetEngineStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "发动机开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "启动")
    var value: Bool

    func perform() async throws -> some IntentResult {
        if value {
            try await WidgetCarClient.performEngineStart()
        } else {
            try await WidgetCarClient.performEngineStop()
        }
        return .result()
    }
}

/// 车窗开关的 SetValueIntent（v141，控制中心 Toggle 用）：
/// value = 目标开启状态（true 全开 / false 关闭）
@available(iOS 18.0, *)
struct SetWindowStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "车窗开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "打开")
    var value: Bool

    func perform() async throws -> some IntentResult {
        if value {
            try await WidgetCarClient.performWindowOpen()
        } else {
            try await WidgetCarClient.performWindowClose()
        }
        return .result()
    }
}

/// 天窗开关的 SetValueIntent（v141，控制中心 Toggle 用）：
/// value = 目标开启状态（true 打开——自带翘起拦截 / false 关闭）
@available(iOS 18.0, *)
struct SetSunroofStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "天窗开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "打开")
    var value: Bool

    func perform() async throws -> some IntentResult {
        if value {
            try await WidgetCarClient.performSunroofOpen()
        } else {
            try await WidgetCarClient.performSunroofClose()
        }
        return .result()
    }
}

/// 主驾座椅加热开关的 SetValueIntent（v141，控制中心 Toggle 用）：
/// value = 目标开启状态
@available(iOS 18.0, *)
struct SetSeatHeatStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "主驾座椅加热开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "开启")
    var value: Bool

    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performDriverSeatHeat(on: value)
        return .result()
    }
}

/// 哨兵模式开关的 SetValueIntent（v184，控制中心 Toggle 用）：
/// value = 目标开启状态；双线执行在 WidgetCarClient.performSentinel
@available(iOS 18.0, *)
struct SetSentinelStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "哨兵模式开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "开启")
    var value: Bool

    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performSentinel(on: value)
        return .result()
    }
}

struct WindowVentilateIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "车窗通风"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performWindowVentilate()
        return .result()
    }
}

struct SunroofTiltIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "天窗翘起"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performSunroofTilt()
        return .result()
    }
}

struct TrunkUnlockIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "解锁后备箱"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performTrunkUnlock()
        return .result()
    }
}
