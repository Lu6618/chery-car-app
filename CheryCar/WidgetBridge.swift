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
        // 空快照不落盘（v82 修复）：condition 还没回来时 condStr 全返 "-"，
        // 启动瞬间 .task 抢先写的那份空快照会把小组件钉在全 "-" 上（Lu 实测
        // 组件架子/车图/车名都正常、数值全是 "-"）。没数据就直接不写——
        // 旧的好快照留着，组件继续显示上次的值。
        guard app.condition != nil else { return }
        guard let defaults = UserDefaults(suiteName: groupID) else { return }
        func s(_ key: String) -> String { app.condStr(key) }
        let windowKeys = ["frontLeftWindowState", "frontRightWindowState",
                          "backLeftWindowState", "backRightWindowState"]
        let windowsClosed = windowKeys.allSatisfy { app.condStr($0) == "2" }
        let snap: [String: Any] = [
            // v118：快照车名走统一展示名出口（自定义车名优先，与首页/
            // 详情页同口径）；@AppStorage 与 UserDefaults.standard 同步
            "carName": CarNameDisplay.resolve(
                custom: UserDefaults.standard.string(forKey: "app.customCarName") ?? "",
                real: app.session?.carName),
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
        // 内容没变不刷新（v82 修复）：condition 周期刷新每次都调本函数，
        // 若无条件 reloadAllTimelines，小组件的时间线刷新预算很快被烧光，
        // 之后卡在旧条目上不再更新。与已存快照比对（updatedAt 每写必变，
        // 比对时剔除它，其余字段逐项相同才算没变）——相同就既不落盘
        // 也不 reload，预算只花在数值真的变了的时候。
        if let oldData = defaults.data(forKey: snapshotKey),
           let old = (try? JSONSerialization.jsonObject(with: oldData)) as? [String: Any] {
            func contentOnly(_ d: [String: Any]) -> [String: Any] {
                var c = d
                c.removeValue(forKey: "updatedAt")
                return c
            }
            if NSDictionary(dictionary: contentOnly(old)).isEqual(to: contentOnly(snap)) { return }
        }
        defaults.set(data, forKey: snapshotKey)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// 小组件按钮配置（v137，设置页「小组件按钮」）：用户选哪些动作、
/// 什么顺序，存 App Group 供小组件 Provider 读（组件侧 Provider
/// .loadButtons 同键同缺省）；每次变更立刻 reloadAllTimelines 生效。
/// 动作池 = 扩展内已实现的真命令动作（与组件侧 knownButtons 一致），
/// 占位动作（尾门/方向盘加热/一键升温）不进池。缺省 = 现状四件。
enum WidgetButtonsConfig {
    static let key = "widgetButtons.v1"
    static let defaultIDs = ["lock", "start", "find", "air"]

    struct Item: Identifiable {
        let id: String
        let name: String
        let icon: String
    }

    /// 动作池（顺序 = 设置页「全部动作」的陈列序）
    static let pool: [Item] = [
        Item(id: "lock", name: "锁车开关", icon: "lock.fill"),
        Item(id: "air", name: "空调开关", icon: "snowflake"),
        Item(id: "start", name: "远程启动", icon: "power"),
        Item(id: "engineStop", name: "熄火", icon: "stop.circle"),
        Item(id: "find", name: "寻车", icon: "megaphone.fill"),
        Item(id: "windowVentilate", name: "车窗通风", icon: "wind"),
        Item(id: "windowOpen", name: "打开车窗", icon: "arrow.down.to.line"),
        Item(id: "windowClose", name: "关闭车窗", icon: "arrow.up.to.line"),
        Item(id: "sunroofOpen", name: "打开天窗", icon: "sun.max"),
        Item(id: "sunroofTilt", name: "天窗翘起", icon: "sun.haze"),
        Item(id: "sunroofClose", name: "关闭天窗", icon: "sun.min"),
        Item(id: "trunk", name: "解锁后备箱", icon: "car.rear.fill"),
        Item(id: "seatHeatOn", name: "打开主驾座椅加热", icon: "flame.fill"),
        Item(id: "seatHeatOff", name: "关闭主驾座椅加热", icon: "flame"),
    ]

    static func item(_ id: String) -> Item? { pool.first { $0.id == id } }

    /// 当前选定序：键不存在 → 缺省四件；存在（含空数组）→ 照存的读
    /// （空 = 用户明确一个都不要），顺手滤掉已下线的 ID
    static func load() -> [String] {
        guard let defaults = UserDefaults(suiteName: WidgetBridge.groupID),
              let arr = defaults.array(forKey: key) as? [String] else {
            return defaultIDs
        }
        let valid = Set(pool.map(\.id))
        return arr.filter { valid.contains($0) }
    }

    static func save(_ ids: [String]) {
        guard let defaults = UserDefaults(suiteName: WidgetBridge.groupID) else { return }
        defaults.set(ids, forKey: key)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// 小组件数据配置（v140，设置页「组件数据」）：用户选哪些车辆数据、
/// 什么顺序显示在组件的数据网格里，存 App Group 供小组件 Provider
/// 读（组件侧 Provider.loadDataIDs 同键同缺省）；每次变更立刻
/// reloadAllTimelines 生效。数据池 = 快照已有字段（油量 / 续航 /
/// 平均油耗 / 总里程 / 车门 / 车窗 / 空调），不造新数据；与「小组件
/// 按钮」同一套多选 + ≡ 拖柄整行排序交互。缺省 = 现状集合四项
/// （油量 / 续航 / 平均油耗 / 总里程——大号原数据区与中号分栏的并集，
/// 车门 / 车窗默认仍走大号状态徽标行，不重复显示）。
enum WidgetDataConfig {
    static let key = "widgetData.v1"
    static let defaultIDs = ["oil", "range", "fuel", "odometer"]

    struct Item: Identifiable {
        let id: String
        let name: String
        let icon: String
    }

    /// 数据池（顺序 = 设置页「全部数据」的陈列序）
    static let pool: [Item] = [
        Item(id: "oil", name: "油量", icon: "fuelpump"),
        Item(id: "range", name: "续航里程", icon: "road.lanes"),
        Item(id: "fuel", name: "平均油耗", icon: "gauge"),
        Item(id: "odometer", name: "总里程", icon: "speedometer"),
        Item(id: "door", name: "车门状态", icon: "door.left.hand.closed"),
        Item(id: "window", name: "车窗状态", icon: "macwindow"),
        Item(id: "air", name: "空调状态", icon: "snowflake"),
    ]

    static func item(_ id: String) -> Item? { pool.first { $0.id == id } }

    /// 当前选定序：键不存在 → 缺省四项；存在（含空数组）→ 照存的读
    /// （空 = 用户明确一个都不显示），顺手滤掉已下线的 ID
    static func load() -> [String] {
        guard let defaults = UserDefaults(suiteName: WidgetBridge.groupID),
              let arr = defaults.array(forKey: key) as? [String] else {
            return defaultIDs
        }
        let valid = Set(pool.map(\.id))
        return arr.filter { valid.contains($0) }
    }

    static func save(_ ids: [String]) {
        guard let defaults = UserDefaults(suiteName: WidgetBridge.groupID) else { return }
        defaults.set(ids, forKey: key)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
