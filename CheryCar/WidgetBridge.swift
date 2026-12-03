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
        // 空快照不落盘（v82 修复）：车况还没回来时 condStr 全返 "-"，
        // 启动瞬间 .task 抢先写的那份空快照会把小组件钉在全 "-" 上（Lu 实测
        // 组件架子/车图/车名都正常、数值全是 "-"）。没数据就直接不写——
        // 旧的好快照留着，组件继续显示上次的值。
        guard let snapshot = app.snapshot else { return }
        write(snapshot: snapshot, creds: app.creds)
    }

    /// 裸快照入口（v189）：后台刷新没有 AppStore 实例，直接凭
    /// 会话 + Snapshot 写盘，拼装口径与前台完全一致
    @MainActor
    static func write(snapshot: PCSnapshot, creds: StoredCredentials?) {
        // v160：组容器拿不到（自签证书的描述文件里没这个组）时不再
        // 整体放弃——快照照样构建，落盘至少走钥匙串兜底（见下方双写）
        let defaults = UserDefaults(suiteName: groupID)
        func s(_ key: String) -> String {
            let v = snapshot.rawFields[key] ?? "-"
            return v.isEmpty ? "-" : v
        }
        // v189：取值改走 Snapshot 语义字段（他的 Mapper 已把两通道
        // 归一），语义缺失时回退原始字段串——快照 JSON 的字段集与
        // v188 保持一致，扩展侧 Snapshot 结构不用改
        func num(_ v: Double?, fallback key: String) -> String {
            guard let v else { return s(key) }
            return v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
        }
        func boolStr(_ v: Bool?, on: String, off: String, fallback key: String) -> String {
            guard let v else { return s(key) }
            return v ? on : off
        }
        let windowKeys = [K.frontLeftWindowState, K.frontRightWindowState,
                          K.backLeftWindowState, K.backRightWindowState]
        // 全关判定：Snapshot 聚合优先，缺失回退跨车型四态（v171 口径）
        let windowsClosed = snapshot.windowsClosed
            ?? windowKeys.allSatisfy { AppStore.windowPose(s($0)) == .closed }
        let sunroofOperate: String
        switch snapshot.sunroof {
        case .closed: sunroofOperate = "2"
        case .tilted: sunroofOperate = "1"
        case .open: sunroofOperate = "7"
        case .unknown: sunroofOperate = s(K.sunroofOperateState)
        }
        let snap: [String: Any] = [
            // v118：快照车名走统一展示名出口（自定义车名优先，与首页/
            // 详情页同口径）；@AppStorage 与 UserDefaults.standard 同步
            "carName": CarNameDisplay.resolve(
                custom: UserDefaults.standard.string(forKey: "app.customCarName") ?? "",
                real: creds?.carName),
            "plate": creds?.plate ?? "",
            K.oilSurplus: num(snapshot.fuelPercent, fallback: K.oilSurplus),
            K.averageFuel: num(snapshot.averageFuel, fallback: K.averageFuel),
            K.mileageSurplus: num(snapshot.rangeTotal, fallback: K.mileageSurplus),
            K.odometer: num(snapshot.odometerKm, fallback: K.odometer),
            K.airState: boolStr(snapshot.climateOn, on: "0", off: "1", fallback: K.airState),
            K.doorLock: boolStr(snapshot.doorsLocked, on: "0", off: "1", fallback: K.doorLock),
            // v141：成对动作合并成开关后，组件格与控制中心 Toggle 要按
            // 当前状态显示对应面，快照补齐这三个状态字段（与扩展侧
            // refreshSnapshot 同字段集，两边写的快照结构一致）
            K.engineState: boolStr(snapshot.engineOn, on: "1", off: "0", fallback: K.engineState),
            K.sunroofOperateState: sunroofOperate,
            // v171：天窗跨车型判定要 operate + state 两字段合判，
            // 快照补 state（旧快照无此键、扩展侧按可选字段兼容）
            K.sunroofState: s(K.sunroofState),
            K.dSeatHeatingState: snapshot.seatHeat[.driver].map { String($0) } ?? s(K.dSeatHeatingState),
            // v184：哨兵模式开关面判定字段（与扩展侧 storeSnapshot 同字段集）
            K.sentinelMode: boolStr(snapshot.sentinelOn, on: "1", off: "0", fallback: K.sentinelMode),
            "windowsClosed": windowsClosed,
            K.online: snapshot.rawFields[K.online].map { $0 == "1" } ?? true,
            "updatedAt": Date().timeIntervalSince1970,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: snap) else { return }
        // 内容没变不刷新（v82 修复）：condition 周期刷新每次都调本函数，
        // 若无条件 reloadAllTimelines，小组件的时间线刷新预算很快被烧光，
        // 之后卡在旧条目上不再更新。与已存快照比对（updatedAt 每写必变，
        // 比对时剔除它，其余字段逐项相同才算没变）——相同就既不落盘
        // 也不 reload，预算只花在数值真的变了的时候。
        if let oldData = defaults?.data(forKey: snapshotKey),
           let old = (try? JSONSerialization.jsonObject(with: oldData)) as? [String: Any] {
            func contentOnly(_ d: [String: Any]) -> [String: Any] {
                var c = d
                c.removeValue(forKey: "updatedAt")
                return c
            }
            if NSDictionary(dictionary: contentOnly(old)).isEqual(to: contentOnly(snap)) {
                // v160：组里没变不等于兜底里有——升级首跑 / 此前组
                // 一直不通时钥匙串可能还没种子，内容一致才跳过补写
                let json = String(decoding: data, as: UTF8.self)
                if SharedKeychain.load(account: SharedKeychain.snapshotAccount) != json {
                    SharedKeychain.save(json, account: SharedKeychain.snapshotAccount)
                }
                return
            }
        }
        defaults?.set(data, forKey: snapshotKey)
        // v160 双写：同一份快照 JSON 同步进钥匙串兜底——组在自签
        // 证书下不通时，扩展靠这份读到数据（读侧组优先，见扩展
        // Provider.load）。组通道的键名与行为不变
        SharedKeychain.save(String(decoding: data, as: UTF8.self),
                            account: SharedKeychain.snapshotAccount)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// 小组件按钮配置（v137，设置页「小组件按钮」）：用户选哪些动作、
/// 什么顺序，存 App Group 供小组件 Provider 读（组件侧 Provider
/// .loadButtons 同键同缺省）；每次变更立刻 reloadAllTimelines 生效。
/// 动作池 = 扩展内已实现的真命令动作（与组件侧 knownButtons 一致），
/// 占位动作（尾门/方向盘加热/一键升温）不进池。缺省 = 现状四件。
/// v141（Lu 定）：成对动作合并成开关——远程启动+熄火 → 发动机开关、
/// 打开/关闭车窗 → 车窗开关（通风不并入）、打开/关闭天窗 → 天窗开关
/// （翘起不并入）、座椅加热开/关 → 主驾座椅加热开关；池子 14 → 10。
/// 开关方向在执行时以最新车况为准（扩展侧现拉车况判，见
/// ControlClient 的 perform*Toggles）。已存的旧 ID 在 load 时迁移
/// （映射到新开关、取首次出现位置、去重），用户配置不丢。
enum WidgetButtonsConfig {
    static let key = "widgetButtons.v1"
    static let defaultIDs = ["lock", "engine", "find", "air"]

    struct Item: Identifiable {
        let id: String
        let name: String
        let icon: String
    }

    /// 动作池（顺序 = 设置页「全部动作」的陈列序）
    static let pool: [Item] = [
        Item(id: "lock", name: "锁车开关", icon: "lock.fill"),
        Item(id: "air", name: "空调开关", icon: "snowflake"),
        Item(id: "engine", name: "发动机开关", icon: "power"),
        Item(id: "find", name: "寻车", icon: "megaphone.fill"),
        Item(id: "windows", name: "车窗开关", icon: "arrow.up.arrow.down"),
        Item(id: "windowVentilate", name: "车窗通风", icon: "wind"),
        Item(id: "sunroof", name: "天窗开关", icon: "sun.max"),
        Item(id: "sunroofTilt", name: "天窗翘起", icon: "sun.haze"),
        Item(id: "trunk", name: "解锁后备箱", icon: "car.rear.fill"),
        Item(id: "seatHeat", name: "主驾座椅加热开关", icon: "flame.fill"),
        Item(id: "sentinel", name: "哨兵模式开关", icon: "eye.fill"),
    ]

    static func item(_ id: String) -> Item? { pool.first { $0.id == id } }

    /// 按钮 ↔ 能力键映射（v185，矩阵确证对应，见
    /// Capabilities）：开关型按钮传开/关两键、任一命中即算
    /// 支持（与瓷砖同口径）；扩展侧 Provider 有同一份映射
    /// （渲染剔除用，两边口径一致）
    static let capabilityKeys: [String: [String]] = [
        "lock": [PCCapabilities.lock, PCCapabilities.unlock],
        "air": [PCCapabilities.climateOn, PCCapabilities.climateOff],
        "engine": [PCCapabilities.engineStart, PCCapabilities.engineStop],
        "find": [PCCapabilities.findCar],
        "windows": [PCCapabilities.windowOpen, PCCapabilities.windowClose],
        "windowVentilate": [PCCapabilities.windowVent],
        "sunroof": [PCCapabilities.sunroofOpen, PCCapabilities.sunroofClose],
        "sunroofTilt": [PCCapabilities.sunroofTilt],
        "trunk": [PCCapabilities.trunkOpen],
        "seatHeat": [PCCapabilities.seatHeatDriver],
        "sentinel": [PCCapabilities.sentinelOn, PCCapabilities.sentinelOff],
    ]

    /// 该按钮在本车是否受支持（caps = 会话能力集，nil = 无
    /// 权限表 → fail-closed 一律不支持）。池内按钮都有映射；
    /// 万一冒出无映射 id，按无背书处理（不支持）
    static func isSupported(_ id: String, caps: Set<String>?) -> Bool {
        guard let keys = capabilityKeys[id] else { return false }
        return PCCapabilities.supported(caps, anyOf: keys)
    }

    /// v141 旧 ID → 新开关 ID（v140 及更早的已存选择迁移用；
    /// 组件侧 Provider.loadButtons 有同一份映射，两边口径一致）
    static let legacyMap: [String: String] = [
        "start": "engine", "engineStop": "engine",
        "windowOpen": "windows", "windowClose": "windows",
        "sunroofOpen": "sunroof", "sunroofClose": "sunroof",
        "seatHeatOn": "seatHeat", "seatHeatOff": "seatHeat",
    ]

    /// 迁移 + 校验 + 去重：旧 ID 先映射成新开关（首次出现的位置
    /// 就是它在新序里的位置），已下线 ID 滤掉，重复只留首次
    static func migrated(_ ids: [String]) -> [String] {
        let valid = Set(pool.map(\.id))
        var seen = Set<String>()
        var out: [String] = []
        for raw in ids {
            let id = legacyMap[raw] ?? raw
            guard valid.contains(id) else { continue }
            if seen.insert(id).inserted { out.append(id) }
        }
        return out
    }

    /// 当前选定序：键不存在 → 缺省四件；存在（含空数组）→ 照存的读
    /// （空 = 用户明确一个都不要），顺手做 v141 迁移与去重。
    /// v160：读序 = 组优先、钥匙串兜底（自签证书下组不通）
    static func load() -> [String] {
        if let defaults = UserDefaults(suiteName: WidgetBridge.groupID),
           let arr = defaults.array(forKey: key) as? [String] {
            return migrated(arr)
        }
        if let json = SharedKeychain.load(account: SharedKeychain.buttonsAccount),
           let data = json.data(using: .utf8),
           let arr = (try? JSONSerialization.jsonObject(with: data)) as? [String] {
            return migrated(arr)
        }
        return defaultIDs
    }

    static func save(_ ids: [String]) {
        if let defaults = UserDefaults(suiteName: WidgetBridge.groupID) {
            defaults.set(ids, forKey: key)
        }
        // v160 双写：数组 JSON 进钥匙串兜底
        if let data = try? JSONSerialization.data(withJSONObject: ids) {
            SharedKeychain.save(String(decoding: data, as: UTF8.self),
                                account: SharedKeychain.buttonsAccount)
        }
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
    static let defaultIDs = ["oil", "range", "fuel", K.odometer]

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
        Item(id: K.odometer, name: "总里程", icon: "speedometer"),
        Item(id: "door", name: "车门状态", icon: "door.left.hand.closed"),
        Item(id: "window", name: "车窗状态", icon: "macwindow"),
        Item(id: "air", name: "空调状态", icon: "snowflake"),
    ]

    static func item(_ id: String) -> Item? { pool.first { $0.id == id } }

    /// 当前选定序：键不存在 → 缺省四项；存在（含空数组）→ 照存的读
    /// （空 = 用户明确一个都不显示），顺手滤掉已下线的 ID。
    /// v160：读序 = 组优先、钥匙串兜底（与按钮配置同口径）
    static func load() -> [String] {
        if let defaults = UserDefaults(suiteName: WidgetBridge.groupID),
           let arr = defaults.array(forKey: key) as? [String] {
            let valid = Set(pool.map(\.id))
            return arr.filter { valid.contains($0) }
        }
        if let json = SharedKeychain.load(account: SharedKeychain.dataAccount),
           let data = json.data(using: .utf8),
           let arr = (try? JSONSerialization.jsonObject(with: data)) as? [String] {
            let valid = Set(pool.map(\.id))
            return arr.filter { valid.contains($0) }
        }
        return defaultIDs
    }

    static func save(_ ids: [String]) {
        if let defaults = UserDefaults(suiteName: WidgetBridge.groupID) {
            defaults.set(ids, forKey: key)
        }
        // v160 双写：数组 JSON 进钥匙串兜底
        if let data = try? JSONSerialization.data(withJSONObject: ids) {
            SharedKeychain.save(String(decoding: data, as: UTF8.self),
                                account: SharedKeychain.dataAccount)
        }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
