import Foundation

/// 天窗状态（v189，hajirui SunroofState 口径）：由车况的
/// sunroofOperateState / sunroofState 两键合成——
/// operate：1→翘起、2→关闭、6/7→打开；state：1→关闭、
/// 9/11→打开、12→翘起；两键都在且结论冲突 → unknown；
/// 只在一边 → 用那一边；都没有 → unknown
enum PCSunroofState: Equatable {
    case closed, open, tilted, unknown

    static func fromCondition(operate rawOperate: String?, state rawState: String?) -> PCSunroofState {
        func fromOperate(_ s: String) -> PCSunroofState? {
            switch s {
            case "1": return .tilted
            case "2": return .closed
            case "6", "7": return .open
            default: return nil
            }
        }
        func fromState(_ s: String) -> PCSunroofState? {
            switch s {
            case "1": return .closed
            case "9", "11": return .open
            case "12": return .tilted
            default: return nil
            }
        }
        let o = rawOperate.flatMap(fromOperate)
        let s = rawState.flatMap(fromState)
        switch (o, s) {
        case let (a?, b?): return a == b ? a : .unknown
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return .unknown
        }
    }
}

/// 四轮胎压（bar；v189 口径：他的 tires() 归一化在 mapper 侧
/// 完成——双键族读数，>500 无效、>5.0 视为 kPa 除以 100、
/// 其余为 bar）。**无胎温**（他的 Snapshot 没有这个字段）
struct PCTirePressures: Equatable {
    var frontLeft: Double?
    var frontRight: Double?
    var rearLeft: Double?
    var rearRight: Double?

    subscript(_ corner: String) -> Double? {
        switch corner {
        case "frontLeft": return frontLeft
        case "frontRight": return frontRight
        case "rearLeft": return rearLeft
        case "rearRight": return rearRight
        default: return nil
        }
    }
}

/// 车辆状态快照（v189，hajirui domain/Snapshot 的 1:1 移植）：
/// 字段集与他的域模型逐项对齐——**没有充电状态、没有平均
/// 电耗、没有胎温**（UI 侧三项已按蓝图收口）。rawFields 是
/// 同一份车况的原始字段字典（字符串化），供展示层读逐门 /
/// 逐窗等细粒度状态（他的 ConditionCache 按 VIN 存原始
/// fields JSON 的同构做法）。
struct PCSnapshot: Equatable {
    var vehicleId: String = ""
    var updatedAt: Date?
    var rangeTotal: Double?
    var rangeFuel: Double?
    var rangeEv: Double?
    var batteryTemp: Double?
    var batteryPercent: Double?
    var fuelPercent: Double?
    var averageFuel: Double?
    var tirePressures = PCTirePressures()
    var odometerKm: Double?
    var latitude: Double?
    var longitude: Double?
    var locationLabel: String?
    var doorsLocked: Bool?
    var windowsClosed: Bool?
    var windowsVent: Bool?
    var sunroof: PCSunroofState = .unknown
    var trunkOpen: Bool?
    var climateOn: Bool?
    var climateTemp: Double?
    var cabinTemp: Double?
    var seatHeat: [PCSeatSlot: Int] = [:]
    var seatVent: [PCSeatSlot: Int] = [:]
    var engineOn: Bool?
    var steeringOn: Bool?
    var frontDefrost: Bool?
    var airPurifyOn: Bool?
    var sentinelOn: Bool?
    var channel: PCChannel = .unsupported
    /// 本次车况实际带回的规范字段名集合（他的 fields 语义）
    var fields: Set<String> = []
    /// 原始车况字段（字符串化），展示层细粒度读取用
    var rawFields: [String: String] = [:]

    /// 纬度/经度成对有效才算有定位（(0,0) 视为无）
    var hasLocation: Bool {
        latitude != nil && longitude != nil
    }
}

/// 车况缓存（v189，hajirui ConditionCache 口径）：按 VIN 存
/// 最近一次 Snapshot（含原始 fields）。进程内内存缓存；
/// appex 侧的持久化由 WidgetBridge 的快照 JSON 承担
final class PCConditionCache {
    static let shared = PCConditionCache()
    private var byVin: [String: PCSnapshot] = [:]
    private let lock = NSLock()

    func store(_ snapshot: PCSnapshot, vin: String) {
        lock.lock()
        byVin[vin] = snapshot
        lock.unlock()
    }

    func remove(vin: String) {
        lock.lock()
        byVin[vin] = nil
        lock.unlock()
    }

    func load(vin: String) -> PCSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return byVin[vin]
    }
}
