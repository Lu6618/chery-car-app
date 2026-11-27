import Foundation
import WidgetKit

/// 桌面小组件数据桥（展示层行为，不改数据模型 / API）：
/// 主 App 每次状态刷新后，把展示快照 JSON 写进 App Group 的 UserDefaults，
/// 小组件 TimelineProvider 读同一份快照。写失败（签名/容器不通）静默降级——
/// 小组件读不到快照时显示「打开 App 同步数据」。
/// 快照字段契约与 CheryCarWidgets 里的 Snapshot 结构一一对应。
enum WidgetBridge {
    static let groupID = "group.com.lu6618.cherycar"
    static let snapshotKey = "snapshot.v1"

    @MainActor
    static func write(app: AppStore, bline: BLineStore) {
        guard let defaults = UserDefaults(suiteName: groupID) else { return }
        func s(_ key: String) -> String { bline.str(key, fallback: app) }
        let windowKeys = ["frontLeftWindowState", "frontRightWindowState",
                          "backLeftWindowState", "backRightWindowState"]
        let windowsClosed = windowKeys.allSatisfy { app.condStr($0) == "2" }
        let snap: [String: Any] = [
            "carName": app.session?.carName ?? "",
            "plate": app.session?.plate ?? "",
            "oilSurplus": s("oilSurplus"),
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
