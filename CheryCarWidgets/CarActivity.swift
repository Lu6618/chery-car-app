import ActivityKit
import Foundation

/// 灵动岛 / 锁屏实时活动（v150 新增）：小组件按钮点完到执行完成
/// 之间，组件格自身的 busy 呈现要等 Intent 的 perform 返回才落
/// 地（Lu 在 v137、v149 两版真机复现「执行期间没变化、完成才
/// 变」）——Live Activity 是系统保证实时刷新的表面，专补这段
/// 空窗：点下即起活动显示「〈动作〉执行中」，完成时先 update
/// 推终态（成功态 / 失败显原因摘要），停留约 4.5 秒后再 end
/// 收尾（v152 两步走，见 finish）。
///
/// 为什么起活动必须走 App 进程（实据）：苹果 Activity 文档明载
/// 「Live Activity 只能在 app 处于前台时启动，除非通过
/// LiveActivityIntent 启动」；《Adding interactivity to widgets
/// and Live Activities》明载 intent 遵循 LiveActivityIntent 时
/// 系统在 App 进程执行其 perform、且须把 intent 加入 app
/// target。本文件与 ControlClient.swift
/// 同为 app + 扩展双 target 成员：小组件 Intent 的 perform 在
/// App 进程（后台拉起、无界面）里先起活动、再跑原命令链；
/// 扩展直发 Activity.request 没有上述豁免，不走那条路。
///
/// 活动只是反馈面：起活动失败（用户在系统设置里关了实时活动
/// 等）一律降级为 nil，命令照常执行、结果仍走既有结果通知，
/// 绝不因反馈面阻塞或改变命令本身。

struct CarControlActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var phase: Phase
        /// 展示文案：执行中 = 「执行中…」；成功 = run() 的成功
        /// 文案原文；失败 = 原因摘要（summarize 截断，完整原文
        /// 在结果通知里）
        var message: String
    }

    enum Phase: String, Codable, Hashable {
        case executing, succeeded, failed
    }

    /// 动作名（与组件按钮文案一致：上锁/解锁/启动/熄火/开空调/
    /// 关空调/开窗/关窗/通风/开天窗/关天窗/翘起/后备箱/加热开/
    /// 加热关/寻车）
    var actionTitle: String
    /// 动作图标 SF Symbol（与组件按钮图标同名）
    var actionIcon: String
    /// v151 车辆语境行（岛展开面 / 锁屏面的第三级字阶）：
    /// 「车名 · 车牌」，begin() 时从 App Group 快照拼装；快照
    /// 缺失时为空串，呈现层整行隐藏。v150 存量活动没有这个
    /// 字段，下方自定义解码用 decodeIfPresent 兜底，不让旧
    /// 活动在升级后解码失败变白板。
    var vehicleContext: String = ""

    private enum CodingKeys: String, CodingKey {
        case actionTitle, actionIcon, vehicleContext
    }

    init(actionTitle: String, actionIcon: String, vehicleContext: String = "") {
        self.actionTitle = actionTitle
        self.actionIcon = actionIcon
        self.vehicleContext = vehicleContext
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        actionTitle = try c.decode(String.self, forKey: .actionTitle)
        actionIcon = try c.decode(String.self, forKey: .actionIcon)
        vehicleContext = try c.decodeIfPresent(String.self, forKey: .vehicleContext) ?? ""
    }
}

enum CarActivityManager {

    /// 起一次执行活动：先结束遗留活动（上一动作若进程中途被杀
    /// 没收尾，岛上会留「执行中」残影，新动作起时顺手清掉），
    /// 同一时刻只保留一个。活动未获授权 / 请求失败返回 nil。
    /// staleDate 给 120 秒：执行进程万一中途死亡，活动到点转
    /// 陈旧态，不会无限期挂着「执行中」。
    static func begin(actionTitle: String, actionIcon: String) async -> Activity<CarControlActivityAttributes>? {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return nil }
        for old in Activity<CarControlActivityAttributes>.activities {
            await old.end(old.content, dismissalPolicy: .immediate)
        }
        let attributes = CarControlActivityAttributes(
            actionTitle: actionTitle, actionIcon: actionIcon,
            vehicleContext: currentVehicleContext())
        let content = ActivityContent(
            state: CarControlActivityAttributes.ContentState(phase: .executing, message: "执行中…"),
            staleDate: Date().addingTimeInterval(120))
        return try? Activity.request(attributes: attributes, content: content, pushType: nil)
    }

    /// 收尾（v152 改两步走）：先 activity.update 把岛明确推到
    /// 终态面（成功绿盘 / 失败琥珀盘 + 结果文案，三面齐翻），
    /// 停留约 4.5 秒后再 activity.end 收尾。v150/v151 的一步式
    /// end(终态内容, .after 4s) 在 Lu 真机上终态没被注意到——
    /// 终态内容随 end 一起下发时系统可能直接按结束处理、终态
    /// 面一闪而过甚至不展示；update 是独立的内容推送，送达
    /// 不依赖结束时机。代价：App 进程要为这 4.5 秒保活（组件
    /// Intent 在 App 进程后台执行，短时保活可接受）。
    static func finish(_ activity: Activity<CarControlActivityAttributes>?,
                       success: Bool, message: String) async {
        guard let activity else { return }
        let content = ActivityContent(
            state: CarControlActivityAttributes.ContentState(
                phase: success ? .succeeded : .failed, message: message),
            staleDate: nil)
        await activity.update(content)
        try? await Task.sleep(nanoseconds: 4_500_000_000)
        await activity.end(content, dismissalPolicy: .immediate)
    }

    /// v151 车辆语境：从 App Group 快照（与 WidgetBridge.write
    /// 同一份 snapshot.v1）读车名 / 车牌拼「车名 · 车牌」；任一
    /// 缺失就只用另一个，都缺失返回空串（呈现层整行隐藏）。
    private static func currentVehicleContext() -> String {
        var obj: [String: Any]?
        if let defaults = UserDefaults(suiteName: WidgetCarClient.groupID),
           let data = defaults.data(forKey: WidgetCarClient.snapshotKey) {
            obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        // v160 兜底：组读不到 → 钥匙串快照副本（与 Provider.load 同口径）
        if obj == nil,
           let json = SharedKeychain.load(account: SharedKeychain.snapshotAccount),
           let data = json.data(using: .utf8) {
            obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        guard let obj else { return "" }
        let name = (obj["carName"] as? String) ?? ""
        let plate = (obj["plate"] as? String) ?? ""
        return [name, plate].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 失败原因摘要（岛面/锁屏空间有限）：取首行、超长截断；
    /// 完整原文仍在结果通知里，口径不变，这里只是摘要。
    static func summarize(_ raw: String) -> String {
        let first = raw.split(separator: "\n", omittingEmptySubsequences: true)
            .first.map(String.init) ?? raw
        return first.count > 26 ? String(first.prefix(26)) + "…" : first
    }
}

/// 小组件 Intent 的灵动岛包装：起活动（执行中）→ 跑原命令体 →
/// 按 WidgetCarClient.lastOutcome（run() 登记的成败原文）把
/// 活动推到终态。命令体抛错时活动先落失败态、错误原样继续抛
/// （Intent 的失败行为与 v149 一致，不因包装吞错）。
enum CarActivityRunner {
    static func run(title: String, icon: String,
                    _ body: () async throws -> Void) async throws {
        WidgetCarClient.resetOutcome()
        let activity = await CarActivityManager.begin(actionTitle: title, actionIcon: icon)
        do {
            try await body()
            let message = WidgetCarClient.lastOutcome?.message ?? "\(title)完成"
            await CarActivityManager.finish(activity, success: true, message: message)
        } catch {
            let raw = WidgetCarClient.lastOutcome?.message ?? error.localizedDescription
            await CarActivityManager.finish(activity, success: false,
                                            message: CarActivityManager.summarize(raw))
            throw error
        }
    }
}
