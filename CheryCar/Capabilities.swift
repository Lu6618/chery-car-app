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
/// - 无映射的功能（一键升温，矩阵里无对应键）：
///   以「表存在」为最低背书——有表才显示、无表同样藏（详见
///   Store.unmappedFeatureVisible 与交付报告）。
/// - 发动机启动 / 熄火合并为一项能力（v187，Lu 裁「有启动
///   肯定就有熄火」）：权限树常只下发 20301 不下发 20303，
///   derive 时两键互补（见 paired）。只合并这一对——哨兵 /
///   方向盘加热的开/关在其树里双双缺失，合并救不了、等
///   Lu 另行裁决，不动。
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
    /// （213xx 新条目 / 206xx 空调族旧条目）。
    /// engineStart / engineStop 两键在矩阵里仍各挂各的条目，
    /// 合并发生在 derive 出口（见 paired）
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
        return paired(out)
    }

    /// 发动机启动/熄火互补（v187）：任一键在集内即两键都补齐。
    /// derive 的出口与 loadSession 的存量会话归一共用这一处
    /// 规则——v185/186 已落盘的派生集（只有 engineStart 没有
    /// engineStop）经 loadSession 读回时同样被补齐，不必等
    /// 重拉权限表；镜像由 saveSession / 启动同步随之更新，
    /// 主 App 与 appex 全部表面同口径
    static func paired(_ caps: Set<String>) -> Set<String> {
        var out = caps
        if out.contains(engineStart) || out.contains(engineStop) {
            out.insert(engineStart)
            out.insert(engineStop)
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

    /// 权限请求里的角色表（appRoleTypeList / authType）：
    /// v185 按 hajirui 的派生口径拿车辆列表项 autMethod 拆整数
    /// （"0" → [0]）——**错的**。Lu 抓包里官方 App 的真实请求
    /// （A 线 capture/2026-11-28-001026 #164/#165/#190/#191
    /// 四条、ASC capture-a9l-owner 8605_9135）恒为 **[1]**，
    /// 与 autMethod 无关（autMethod 是车辆列表里另一个字段）。
    /// v186 改回恒 [1]，两线请求体逐字对齐官方抓包。
    static let roleTypeList: [Int] = [1]

    /// 诊断摘要用的响应形态描述（只记结构、不记内容）：
    /// 字符串化 JSON / 数组 / 字典 / 缺失 / 其他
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

/// 权限表拉取结果（v186）：ids nil = 没拉到表（原由写进
/// summary）；summary 是脱敏诊断摘要——只有通道 / 结果码 /
/// 响应形态 / 条目数，不含 token、VIN 等敏感原文。设置页
/// 「功能权限」行与车模诊断导出共用这份摘要，下次拉不到表
/// 时照着它定位，不再盲猜
struct PermissionFetchResult {
    let ids: Set<String>?
    let summary: String
}
