import Foundation

/// 座椅槽位（v189，hajirui HjAction.Seat 的 slot 口径）：
/// Lion 命令字段前缀 m=主驾 / p=副驾 / bl=后左 / br=后右
enum PCSeatSlot: Equatable {
    case driver, passenger, rearLeft, rearRight
}

enum PCSeatMode: Equatable {
    case heat, vent
}

/// 寻车模式（v189，hajirui FindCarMode 口径）：both=闪灯+鸣笛 /
/// flash=仅闪灯 / horn=仅鸣笛。Lion findCar 的 controlType 整数
/// 与此对应；Vck 通道不支持单独闪灯/鸣笛（Guard 文案见 PCChannel）。
enum PCFindCarMode: Equatable {
    case both, flash, horn
}

/// 统一动作模型（v189，hajirui domain/HjAction 的 1:1 移植）：
/// 1.0.4 类表确证 24 个子类 + FULL-DIG §3.1 记 25 具名 + Catalog
/// = 26。本枚举按类表落位：Lock/Unlock、WindowsClose/Open/Vent、
/// TrunkOpen/Close、FindCar(mode)/Flash、EngineStart/Stop、
/// ClimateOn(temp)/ClimateOff/ClimateTemp(temp)、DefrostFront、
/// AirPurify、Seat(slot,mode,level)、SteeringHeat/SteeringOff、
/// SentinelOn/Off、SunroofOpen/Close/Tilt、Catalog(controlId)。
/// 一键升温（heating_control）与充电预约（battery_appointment_
/// control）都是 Catalog 项：v191 第三步起经实验功能区以
/// Catalog(controlId, params) 形态下发（Lion 专属）。
enum HjAction: Equatable {
    case lock
    case unlock
    case windowsClose
    case windowsOpen
    case windowsVent
    case trunkOpen
    case trunkClose
    case findCar(PCFindCarMode)
    case flash
    case engineStart
    case engineStop
    case climateOn(temp: Double)
    case climateOff
    case climateTemp(Double)
    case defrostFront(on: Bool)
    case airPurify(on: Bool)
    case seat(slot: PCSeatSlot, mode: PCSeatMode, level: Int)
    case steeringHeat
    case steeringOff
    case sentinelOn
    case sentinelOff
    case sunroofOpen
    case sunroofClose
    case sunroofTilt
    /// 长尾目录动作（v191 第三步）：controlId + 用户参数
    /// （hajirui HjAction.Catalog(controlId, params) 口径）
    case catalog(String, [String: PCCatalogValue])

    /// 动作的中文名（确认弹窗 / 结果通知 / 岛标题共用）
    var label: String {
        switch self {
        case .lock: return "上锁"
        case .unlock: return "解锁"
        case .windowsClose: return "关闭车窗"
        case .windowsOpen: return "打开车窗"
        case .windowsVent: return "车窗通风"
        case .trunkOpen: return "打开尾门"
        case .trunkClose: return "关闭尾门"
        case .findCar: return "寻车"
        case .flash: return "闪灯"
        case .engineStart: return "远程启动"
        case .engineStop: return "远程熄火"
        case .climateOn: return "打开空调"
        case .climateOff: return "关闭空调"
        case .climateTemp: return "空调调温"
        case .defrostFront(let on): return on ? "开启前除霜" : "关闭前除霜"
        case .airPurify(let on): return on ? "开启空气净化" : "关闭空气净化"
        case .seat(let slot, let mode, let level):
            let seatName: String
            switch slot {
            case .driver: seatName = "主驾座椅"
            case .passenger: seatName = "副驾座椅"
            case .rearLeft: seatName = "左后座椅"
            case .rearRight: seatName = "右后座椅"
            }
            if level <= 0 { return "关闭\(seatName)\(mode == .heat ? "加热" : "通风")" }
            return "\(seatName)\(mode == .heat ? "加热" : "通风") \(level) 档"
        case .steeringHeat: return "开启方向盘加热"
        case .steeringOff: return "关闭方向盘加热"
        case .sentinelOn: return "开启哨兵模式"
        case .sentinelOff: return "关闭哨兵模式"
        case .sunroofOpen: return "打开天窗"
        case .sunroofClose: return "关闭天窗"
        case .sunroofTilt: return "天窗翘起"
        case .catalog(let id, _): return "实验功能 · \(PCCatalog.label(for: id))"
        }
    }

    /// 映射到能力键（显隐三层口径的第二层）；无矩阵键的动作
    /// 返回 nil（如 flash / catalog），显隐按各自规则处理
    var capabilityKey: String? {
        switch self {
        case .lock: return PCCapabilities.lock
        case .unlock: return PCCapabilities.unlock
        case .windowsClose: return PCCapabilities.windowClose
        case .windowsOpen: return PCCapabilities.windowOpen
        case .windowsVent: return PCCapabilities.windowVent
        case .trunkOpen: return PCCapabilities.trunkOpen
        case .trunkClose: return PCCapabilities.trunkClose
        case .findCar: return PCCapabilities.findCar
        case .flash: return nil
        case .engineStart: return PCCapabilities.engineStart
        case .engineStop: return PCCapabilities.engineStop
        case .climateOn, .climateTemp: return PCCapabilities.climateOn
        case .climateOff: return PCCapabilities.climateOff
        case .defrostFront: return PCCapabilities.frontDefrost
        case .airPurify: return PCCapabilities.airPurify
        case .seat(let slot, let mode, _):
            switch (slot, mode) {
            case (.driver, .heat): return PCCapabilities.seatHeatDriver
            case (.passenger, .heat): return PCCapabilities.seatHeatPassenger
            case (.driver, .vent): return PCCapabilities.seatVentDriver
            case (.passenger, .vent): return PCCapabilities.seatVentPassenger
            case (.rearLeft, .heat): return PCCapabilities.seatHeatRearLeft
            case (.rearRight, .heat): return PCCapabilities.seatHeatRearRight
            case (.rearLeft, .vent), (.rearRight, .vent): return nil
            }
        case .steeringHeat: return PCCapabilities.steeringHeatOn
        case .steeringOff: return PCCapabilities.steeringHeatOff
        case .sentinelOn: return PCCapabilities.sentinelOn
        case .sentinelOff: return PCCapabilities.sentinelOff
        case .sunroofOpen: return PCCapabilities.sunroofOpen
        case .sunroofClose: return PCCapabilities.sunroofClose
        case .sunroofTilt: return PCCapabilities.sunroofTilt
        case .catalog: return nil
        }
    }
}
