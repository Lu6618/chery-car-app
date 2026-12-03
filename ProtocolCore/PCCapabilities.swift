import Foundation

/// 按车能力集（v189，hajirui 能力矩阵 1:1 移植；蓝图 §1.6 /
/// FULL-DIG §7）：能力键 ↔ 权限条目 id 的矩阵与他的 LionPermissions /
/// VckPermissions <clinit> 逐字一致（27 键，双 id = ANY 语义）。
///
/// 与 v185–v187 我方实现的差异（按蓝图全换口径）：
/// - **删除 v187 的 paired() 发动机启停互补**——他的矩阵里
///   engineStart(20301) / engineStop(20303) 各判各的，无合并。
/// - 角色表走他的 authTypes() 派生（见下）。
/// - 显隐 = Guard ∩ 能力表 ∩ Plan 三层（蓝图 §1.6）：本文件只
///   负责能力表一层；fail-closed 不变（无表 = 不支持）。
enum PCCapabilities {
    // MARK: - 能力键（与 hajirui 矩阵键名逐字一致）

    static let unlock = "unlock"
    static let lock = "lock"
    static let windowClose = "windowClose"
    static let windowOpen = "windowOpen"
    static let windowVent = "windowVent"
    static let trunkOpen = "trunkOpen"
    static let trunkClose = "trunkClose"
    static let findCar = "findCar"
    static let climateOn = "climateOn"
    static let climateOff = "climateOff"
    static let frontDefrost = "frontDefrost"
    static let airPurify = "airPurify"
    static let steeringHeatOn = "steeringHeatOn"
    static let steeringHeatOff = "steeringHeatOff"
    static let sentinelOn = "sentinelOn"
    static let sentinelOff = "sentinelOff"
    static let engineStart = "engineStart"
    static let engineStop = "engineStop"
    static let sunroofOpen = "sunroofOpen"
    static let sunroofClose = "sunroofClose"
    static let sunroofTilt = "sunroofTilt"
    static let seatHeatDriver = "seatHeatDriver"
    static let seatHeatPassenger = "seatHeatPassenger"
    static let seatVentDriver = "seatVentDriver"
    static let seatVentPassenger = "seatVentPassenger"
    static let seatHeatRearLeft = "seatHeatRearLeft"
    static let seatHeatRearRight = "seatHeatRearRight"

    /// 能力键 → 权限条目 id 列表（27 键全表，ANY 语义）
    static let matrix: [String: [String]] = [
        unlock: ["20501"],
        lock: ["20503"],
        windowClose: ["20803"],
        windowOpen: ["20801"],
        windowVent: ["20802"],
        trunkOpen: ["20701", "20502"],
        trunkClose: ["20702"],
        findCar: ["20401"],
        climateOn: ["20601"],
        climateOff: ["20602"],
        frontDefrost: ["20605"],
        airPurify: ["20608"],
        steeringHeatOn: ["20081"],
        steeringHeatOff: ["20082"],
        sentinelOn: ["21401"],
        sentinelOff: ["21402"],
        engineStart: ["20301"],
        engineStop: ["20303"],
        sunroofOpen: ["20901"],
        sunroofClose: ["20903"],
        sunroofTilt: ["20902"],
        seatHeatDriver: ["21301", "20609"],
        seatHeatPassenger: ["21302", "20610"],
        seatVentDriver: ["21303", "20611"],
        seatVentPassenger: ["21304"],
        seatHeatRearLeft: ["21305"],
        seatHeatRearRight: ["21306"],
    ]

    /// 权限表可信下限（他的 MIN_PLAUSIBLE_ENTRIES）：条目数低于
    /// 此值视为没拿到真表（fail-closed）。确切值未从字节码孤立
    /// 出来；真实表在 117–131 条量级，此处取保守值 10，只挡
    /// 垃圾响应，不断真表
    static let minPlausibleEntries = 10

    /// 权限条目 id 全集 → 已授权能力键集（无 paired 合并）
    static func derive(grantedIds: Set<String>) -> Set<String> {
        var out = Set<String>()
        for (key, ids) in matrix where ids.contains(where: { grantedIds.contains($0) }) {
            out.insert(key)
        }
        return out
    }

    /// 判定：能力集（nil = 无表）下任一键被授权才算支持（fail-closed）
    static func supported(_ caps: Set<String>?, anyOf keys: [String]) -> Bool {
        guard let caps else { return false }
        return keys.contains { caps.contains($0) }
    }

    /// 他的 authTypes()（VehicleBrief.authTypes 字节码口径）：
    /// autMethod 按 "," 拆分、取整数；再按其生产行为收口——
    /// 只保留正数，拆不出正数时兜底 [1]。注：Lu 车与 A9L 的
    /// autMethod 抓包恒为 "0"，官方 App 请求恒为 [1]；字节码里
    /// 存在常量 1 的兜底分支，本实现与两边证据自洽（v185 的
    /// 失败是请求体多字段缺失，不能归因于角色值本身）
    static func authTypes(autMethod: String) -> [Int] {
        let parsed = autMethod
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .compactMap { Int($0) }
            .filter { $0 > 0 }
        return parsed.isEmpty ? [1] : parsed
    }

    // MARK: - 权限表响应解析（他的 unwrap + asEntry 口径）

    /// 从响应 JSON 里递归收集权限条目 id：逐层剥信封（对象 /
    /// 数组 / 被字符串化的 JSON 都往下钻）；凡带 id 字段的对象
    /// 即一条权限条目，id 读为字符串（数字型同样收）
    static func collectPermissionIds(from json: Any) -> Set<String> {
        var out = Set<String>()
        collect(json, into: &out)
        return out
    }

    private static func collect(_ v: Any, into out: inout Set<String>) {
        switch v {
        case let dict as [String: Any]:
            if let raw = dict[PCK.id] {
                let s = PCJson.stringify(raw)
                if !s.isEmpty { out.insert(s) }
            }
            for value in dict.values { collect(value, into: &out) }
        case let arr as [Any]:
            for el in arr { collect(el, into: &out) }
        case let s as String:
            if let parsed = PCJson.parseObject(s) {
                collect(parsed, into: &out)
            }
        default:
            break
        }
    }

    /// 诊断摘要用的响应形态描述（只记结构、不记内容）
    static func shapeSummary(_ v: Any?) -> String {
        switch v {
        case nil, is NSNull: return "缺失"
        case is String: return "字符串化JSON"
        case is [Any]: return "数组"
        case is [String: Any]: return "字典"
        default: return "其他"
        }
    }
}

/// 权限表拉取结果：ids nil = 没拉到表（原由写进 summary）；
/// summary 是脱敏诊断摘要（通道 / 结果码 / 响应形态 / 条目数）
struct PCPermissionFetchResult {
    let ids: Set<String>?
    let summary: String
}
