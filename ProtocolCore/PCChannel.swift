import Foundation

/// 通道路由（v189，hajirui 平台映射 1:1）：车辆列表项 platform
/// 决定通道——0→Lion（ASC/NTSP）、1→Vck（cloudrive）、2→Stsp、
/// 3→Zhiyun、4→Qq，其余 Unsupported。v190 第二步：Zhiyun 已
/// 接入执行层；Stsp/Qq 代码已落码（PCStsp/PCQq）但凭据集只
/// 存在于他的中转下发、我方无来源（蓝图 §4.2），工厂门保持
/// 关闭——isImplemented 是唯一的开关位置，将来注入凭据后
/// 在此加 .stsp/.qq 并补引擎/Store 分支即开启
enum PCChannel: Int, Codable, Equatable {
    case lion = 0
    case vck = 1
    case stsp = 2
    case zhiyun = 3
    case qq = 4
    case unsupported = -1

    static func from(platform: Int?) -> PCChannel {
        guard let platform else { return .unsupported }
        return PCChannel(rawValue: platform) ?? .unsupported
    }

    /// 是否已接入执行层（v190：Lion/Vck/Zhiyun 已接入）。
    /// Stsp/Qq 的开关在此：凭据源有完整凭据才开——今天
    /// PCStspSecretSource / PCQqSecretSource 恒空（凭据只
    /// 存在于他的中转下发，蓝图 §4.2），故恒为 false、工厂
    /// 门关闭；将来注入凭据（setRelayed/setManual）即自动
    /// 开门，引擎侧分支已接好（PCControlEngine 的 .stsp/.qq
    /// 分支今天被本门挡在 Guard 层、不可达）
    var isImplemented: Bool {
        switch self {
        case .lion, .vck, .zhiyun:
            return true
        case .stsp:
            return PCStspSecretSource.current?.isComplete == true
        case .qq:
            return PCQqSecretSource.current != nil
        case .unsupported:
            return false
        }
    }

    var displayName: String {
        switch self {
        case .lion: return "Lion"
        case .vck: return "Vck"
        case .stsp: return "STSP"
        case .zhiyun: return "智云"
        case .qq: return "QQ"
        case .unsupported: return "未知"
        }
    }
}

/// Guard 降级（v189，hajirui Guard 口径）：动作下发前的前置拒绝，
/// 命中返回拒绝文案（原文），未命中返回 nil 放行。文案逐字取自
/// FULL-DIG §3.8。
enum PCGuard {
    /// 平台不支持 / 通道未接入的统一文案（FULL-DIG §3.8 原文）
    static let unsupportedText = "暂不支持该平台车型，车控尚未接入"

    static func refusal(channel: PCChannel, powerType: Int?, action: HjAction) -> String? {
        // 平台不支持 / 通道未接入（v190：Stsp/Qq 代码就绪但
        // 凭据缺失、工厂门未开，仍按未接入拒绝）
        if channel == .unsupported || !channel.isImplemented {
            return "暂不支持该平台车型，车控尚未接入"
        }
        // 纯电车型不支持发动机启停（powerType==1 为纯电）
        if powerType == 1 {
            switch action {
            case .engineStart, .engineStop:
                return "纯电车型不支持远程启停发动机"
            default:
                break
            }
        }
        // Vck 通道的能力缺口（他的 Plan 口径）
        if channel == .vck {
            switch action {
            case .findCar(let mode) where mode != .both:
                return "当前车型（老车控通道）的寻车不支持单独闪灯或鸣笛"
            case .flash:
                return "当前车型（老车控通道）的寻车不支持单独闪灯或鸣笛"
            case .trunkClose, .climateTemp, .catalog:
                return "当前车型（老车控通道）暂未接入这项车控"
            default:
                break
            }
        }
        // Zhiyun 通道的能力缺口（他的 Guard 口径，FULL-DIG
        // §3.8）：寻车只支持闪灯+鸣笛一体，单独闪灯/鸣笛在
        // Guard 层拒绝（独立的 .flash 动作是 1101 本体，不在此列）
        if channel == .zhiyun {
            switch action {
            case .findCar(let mode) where mode != .both:
                return "智云通道的寻车不支持单独闪灯或鸣笛"
            default:
                break
            }
        }
        // Catalog 动作（第三步）：catalogPlan 仅存在于 Lion
        // 通道；其余通道维持未收录（Vck 已在上方按老车控
        // 通道口径拒绝、走不到这里）
        if case .catalog(let id, _) = action, channel != .lion {
            return "未收录的长尾车控指令：\(id)"
        }
        return nil
    }
}
