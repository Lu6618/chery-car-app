import Foundation

/// 按车能力集（v185，Lu 定 fail-closed：权限表没有时不显示功能按钮）。
///
/// 数据来源：车辆权限表——服务端按车下发的权限条目全集（A 线
/// /cheryAppData/baseData/vehicle/permissionList、ASC 线
/// /asd/v1/baseData/vehicle/permissions，两线条目同构）。能力键 ↔
/// 权限条目的对应矩阵源自 hajirui 1.0.4 未混淆版反编译确证
/// （LionPermissions / VckPermissions 的 <clinit> 逐字一致，
/// FULL-DIG §7）：一张能力表 27 个键，每键挂 1–2 个条目 id；
/// 双 id 的语义是「任一命中即授权」（其 capabilities() 字节码：
/// 遍历条目 id、contains 命中即收、break——ANY，不是 AND）。
///
/// 口径（Lu 2026-12-03 改令，覆盖原 fail-open 兜底）：
/// - 会话里 capabilities == nil（从未成功拉到表 / 拉取失败 /
///   返回为空）→ 一切有映射的功能按「不支持」处理：按钮不显示、
///   执行入口诚实报错不发命令。
/// - 表在、能力键不在 → 不支持；表在、键在 → 支持。
/// - 无映射的功能（防盗提醒 / 一键升温，矩阵里无对应键）：
///   以「表存在」为最低背书——有表才显示、无表同样藏（详见
///   Store.unmappedFeatureVisible 与交付报告）。
enum Capabilities {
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

    /// 能力键 → 权限条目 id 列表（27 键全表，ANY 语义）。
    /// 双 id 的四处：trunkOpen（20701 电动尾门 / 20502 后备箱
    /// 解锁——老车只有解锁条目、新车有尾门条目，任一即算能开）、
    /// seatHeatDriver / seatHeatPassenger / seatVentDriver
    /// （213xx 新条目 / 206xx 空调族旧条目）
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

    /// 权限条目 id 全集 → 已授权能力键集（会话里存的就是这个
    /// 派生集的排序数组，nil 与空集严格区分：nil = 没表）
    static func derive(grantedIds: Set<String>) -> Set<String> {
        var out = Set<String>()
        for (key, ids) in matrix where ids.contains(where: { grantedIds.contains($0) }) {
            out.insert(key)
        }
        return out
    }

    /// 判定：能力集（nil = 无表）下任一键被授权才算支持。
    /// fail-closed：无表一律 false
    static func supported(_ caps: Set<String>?, anyOf keys: [String]) -> Bool {
        guard let caps else { return false }
        return keys.contains { caps.contains($0) }
    }

    // MARK: - 权限表响应解析

    /// 从响应 JSON 里递归收集权限条目 id（hajirui 的 unwrap
    /// 同口径：逐层剥信封——对象 / 数组 / 被字符串化的 JSON
    /// 都往下钻；凡带 id 字段的对象即一条权限条目，id 读为
    /// 字符串、数字型同样收）。收集口径是超集：条目对象以外
    /// 极少有带 id 的字典，混入的 id 不与矩阵条目相交时对派生
    /// 结果无影响
    static func collectPermissionIds(from json: Any) -> Set<String> {
        var out = Set<String>()
        collect(json, into: &out)
        return out
    }

    private static func collect(_ v: Any, into out: inout Set<String>) {
        switch v {
        case let dict as [String: Any]:
            if let raw = dict[K.id] {
                let s = stringifyId(raw)
                if !s.isEmpty { out.insert(s) }
            }
            for value in dict.values { collect(value, into: &out) }
        case let arr as [Any]:
            for el in arr { collect(el, into: &out) }
        case let s as String:
            // 信封 data 常是字符串化 JSON，解开再钻一层
            if let data = s.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) {
                collect(parsed, into: &out)
            }
        default:
            break
        }
    }

    private static func stringifyId(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    /// 车辆列表项 autMethod → 权限请求里的整数列表
    /// （hajirui VehicleBrief.authTypes 同口径：逗号切分、
    /// 去空白、转不出的丢弃；"0" → [0]）
    static func authTypes(from autMethod: String) -> [Int] {
        autMethod.split(separator: ",").compactMap {
            Int($0.trimmingCharacters(in: .whitespaces))
        }
    }
}
