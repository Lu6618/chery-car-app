import SwiftUI
import Intents
import IntentsUI

/// 语音快捷指令（v120，照官方 App「Siri 快捷指令」页）：设置页每条
/// 动作一行，右侧「添加到 Siri」按钮 → 系统添加 sheet
/// （INUIAddVoiceShortcutViewController）；已添加的行显示「已添加 ·
/// 当前短语」，点行开编辑 sheet（INUIEditVoiceShortcutViewController，
/// 可改短语/删除）；状态经 INVoiceShortcutCenter 实时查。
///
/// 路线与取舍（SDK 真实能力）：本 App 的 13 个动作本体是 App
/// Intents，而 App Intents **没有**桥接 INShortcut 的公开 API，
/// 系统也不提供「把某条 App Shortcut 加进 Siri」的 sheet——官方
/// 页那套逐条添加用的是 SiriKit 的 INShortcut。INShortcut 除
/// INIntent 外还能包 NSUserActivity，故取最小代价的 SiriKit
/// 包装：13 个动作各注册一个 NSUserActivity（类型
/// com.lu6618.cherycar.voice.*，Info.plist 的 NSUserActivityTypes
/// 已声明），捐赠给系统（isEligibleForPrediction），用户在系统
/// sheet 里录短语；Siri 触发时系统以该 activity 拉起 App，
/// RootView 的 onContinueUserActivity 路由到 AppStore 既有
/// request* 入口执行（PIN 门、控制确认等流程全保留）。与既有
/// App Shortcuts（CarIntents，10 条短语装好即喊）并存、互不影响；
/// 本文件不改 CarIntents 本体。
enum VoiceShortcutCatalog {

    struct Item: Identifiable {
        /// 与设置页清单 / CarIntents 动作一一对应的稳定 id
        let id: String
        let name: String
        let icon: String
        /// 建议指令词（添加 sheet 里预填，用户可改）
        let defaultPhrase: String
        var activityType: String { "com.lu6618.cherycar.voice.\(id)" }
    }

    static let items: [Item] = [
        Item(id: "lock", name: "锁车", icon: "lock.fill", defaultPhrase: "用奇瑞车控锁车"),
        Item(id: "unlock", name: "解锁", icon: "lock.open.fill", defaultPhrase: "用奇瑞车控解锁"),
        Item(id: "start", name: "远程启动", icon: "power", defaultPhrase: "用奇瑞车控启动车辆"),
        Item(id: "stop", name: "熄火", icon: "power", defaultPhrase: "用奇瑞车控熄火"),
        Item(id: "find", name: "寻车", icon: "megaphone.fill", defaultPhrase: "用奇瑞车控寻车"),
        Item(id: "vent", name: "车窗通风", icon: "wind", defaultPhrase: "用奇瑞车控车窗通风"),
        Item(id: "closeWindows", name: "关闭车窗", icon: "rectangle.inset.filled", defaultPhrase: "用奇瑞车控关闭车窗"),
        Item(id: "openWindows", name: "打开车窗", icon: "rectangle.inset.filled", defaultPhrase: "用奇瑞车控打开车窗"),
        Item(id: "acOn", name: "开空调", icon: "snowflake", defaultPhrase: "用奇瑞车控开空调"),
        Item(id: "acOff", name: "关空调", icon: "snowflake", defaultPhrase: "用奇瑞车控关空调"),
        Item(id: "sunroofOpen", name: "打开天窗", icon: "sun.max.fill", defaultPhrase: "用奇瑞车控打开天窗"),
        Item(id: "sunroofTilt", name: "天窗翘起", icon: "sun.max.fill", defaultPhrase: "用奇瑞车控天窗翘起"),
        Item(id: "sunroofClose", name: "关闭天窗", icon: "sun.max.fill", defaultPhrase: "用奇瑞车控关闭天窗"),
    ]

    static func item(forActivityType type: String) -> Item? {
        items.first { $0.activityType == type }
    }

    /// 构造某条动作的 NSUserActivity（捐赠与 INShortcut 包装共用）
    static func makeActivity(_ item: Item) -> NSUserActivity {
        let activity = NSUserActivity(activityType: item.activityType)
        activity.title = item.name
        activity.suggestedInvocationPhrase = item.defaultPhrase
        activity.isEligibleForPrediction = true
        activity.persistentIdentifier = item.activityType
        return activity
    }

    /// 把 13 个 activity 逐个 becomeCurrent 捐赠给系统（设置页
    /// 快捷指令卡出现时调用）：捐赠过的 activity 才能被 Siri
    /// 建议/被语音快捷指令稳定引用
    static func donateAll() {
        for item in items { makeActivity(item).becomeCurrent() }
    }

    /// Siri 触发后的执行路由：与 CarIntents 各 Intent 的语义对齐，
    /// 但走 App 内 request* 入口（App 已被拉到前台，PIN 门 / 控制
    /// 确认 / 反馈行全套都在）。空调开/关：requestAirPower 是切换
    /// 口径，按当前状态只在需要变向时调用，达成显式开/关语义。
    /// AppStore 是 @MainActor 隔离的 ObservableObject，本方法同标
    @MainActor
    static func execute(_ item: Item, store: AppStore) {
        guard store.session != nil else { return }
        switch item.id {
        case "lock": store.requestDoor(lock: true)
        case "unlock": store.requestDoor(lock: false)
        case "start": store.requestEngine(start: true)
        case "stop": store.requestEngine(start: false)
        case "find": store.requestFindCar()
        case "vent": store.requestWindow(.ventilate)
        case "closeWindows": store.requestWindow(.close)
        case "openWindows": store.requestWindow(.open)
        case "acOn": if !store.airOn { store.requestAirPower() }
        case "acOff": if store.airOn { store.requestAirPower() }
        case "sunroofOpen": store.requestSunroof(op: "1", name: "天窗打开")
        case "sunroofTilt": store.requestSunroof(op: "2", name: "天窗翘起")
        case "sunroofClose": store.requestSunroof(op: "0", name: "天窗关闭")
        default: break
        }
    }
}

/// 已添加状态（INVoiceShortcutCenter）：activityType → INVoiceShortcut
final class VoiceShortcutStatus: ObservableObject {
    @Published private(set) var added: [String: INVoiceShortcut] = [:]

    func reload() {
        INVoiceShortcutCenter.shared.getAllVoiceShortcuts { list, _ in
            var map: [String: INVoiceShortcut] = [:]
            for voiceShortcut in list ?? [] {
                if let type = voiceShortcut.shortcut.userActivity?.activityType {
                    map[type] = voiceShortcut
                }
            }
            DispatchQueue.main.async { self.added = map }
        }
    }
}

/// 编辑 sheet 的目标包装（INVoiceShortcut 本身不是 Identifiable）
struct VoiceShortcutRef: Identifiable {
    let id = UUID()
    let voiceShortcut: INVoiceShortcut
}

/// 系统「添加到 Siri」sheet（INUIAddVoiceShortcutViewController）
struct AddVoiceShortcutSheet: UIViewControllerRepresentable {
    let item: VoiceShortcutCatalog.Item
    var onDone: () -> Void

    func makeUIViewController(context: Context) -> INUIAddVoiceShortcutViewController {
        let controller = INUIAddVoiceShortcutViewController(
            shortcut: INShortcut(userActivity: VoiceShortcutCatalog.makeActivity(item)))
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: INUIAddVoiceShortcutViewController,
                                context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, INUIAddVoiceShortcutViewControllerDelegate {
        let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }
        func addVoiceShortcutViewController(_ controller: INUIAddVoiceShortcutViewController,
                                            didFinishWith voiceShortcut: INVoiceShortcut?,
                                            error: Error?) { onDone() }
        func addVoiceShortcutViewControllerDidCancel(
            _ controller: INUIAddVoiceShortcutViewController) { onDone() }
    }
}

/// 系统「编辑语音快捷指令」sheet（INUIEditVoiceShortcutViewController）
struct EditVoiceShortcutSheet: UIViewControllerRepresentable {
    let voiceShortcut: INVoiceShortcut
    var onDone: () -> Void

    func makeUIViewController(context: Context) -> INUIEditVoiceShortcutViewController {
        let controller = INUIEditVoiceShortcutViewController(voiceShortcut: voiceShortcut)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: INUIEditVoiceShortcutViewController,
                                context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, INUIEditVoiceShortcutViewControllerDelegate {
        let onDone: () -> Void
        init(onDone: @escaping () -> Void) { self.onDone = onDone }
        func editVoiceShortcutViewController(_ controller: INUIEditVoiceShortcutViewController,
                                             didUpdate voiceShortcut: INVoiceShortcut?,
                                             error: Error?) { onDone() }
        func editVoiceShortcutViewController(_ controller: INUIEditVoiceShortcutViewController,
                                             didDeleteVoiceShortcutWithIdentifier deletedVoiceShortcutIdentifier: UUID) { onDone() }
        func editVoiceShortcutViewControllerDidCancel(
            _ controller: INUIEditVoiceShortcutViewController) { onDone() }
    }
}
