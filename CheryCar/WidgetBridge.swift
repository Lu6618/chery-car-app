import Foundation
import WidgetKit

/// 桌面小组件数据桥（展示层行为，不改数据模型 / API）：
/// 主 App 每次状态刷新后，把展示快照 JSON 写进 App Group 的 UserDefaults，
/// 小组件 TimelineProvider 读同一份快照。写失败（签名/容器不通）静默降级——
/// 小组件读不到快照时显示「打开 App 同步数据」。
/// 快照字段契约与 CheryCarWidgets 里的 Snapshot 结构一一对应。
enum WidgetBridge {
    // 必须用签名描述文件里实际有的 App Group：zsign 签名会把权限整体换成描述文件的，
    // 自定的 group.com.lu6618.cherycar 不在其中，容器被系统拒绝、快照永远写不进去
    // （Lu v40 实测小组件空白）。group.8c6ed0795f944b89.5 是当前描述文件的组之一，
    // 主 App 与小组件两个二进制都被授予了它。
    static let groupID = "group.8c6ed0795f944b89.5"
    static let snapshotKey = "snapshot.v1"

    @MainActor
    static func write(app: AppStore) {
        guard let defaults = UserDefaults(suiteName: groupID) else { return }
        func s(_ key: String) -> String { app.condStr(key) }
        let windowKeys = ["frontLeftWindowState", "frontRightWindowState",
                          "backLeftWindowState", "backRightWindowState"]
        let windowsClosed = windowKeys.allSatisfy { app.condStr($0) == "2" }
        let snap: [String: Any] = [
            "carName": app.session?.carName ?? "",
            "plate": app.session?.plate ?? "",
            "oilSurplus": s("oilSurplus"),
            "averageFuel": s("averageFuel"),
            "mileageSurplus": s("mileageSurplus"),
            "odometer": s("odometer"),
            "airState": s("airState"),
            "doorLock": s("doorLock"),
            "windowsClosed": windowsClosed,
            "online": app.isOnline,
            "updatedAt": Date().timeIntervalSince1970,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: snap) else { return }
        defaults.set(data, forKey: snapshotKey)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
