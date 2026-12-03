import Foundation

/// 通道路由（v189，hajirui 平台映射 1:1）：车辆列表项 platform
/// 决定通道——0→Lion（ASC/NTSP）、1→Vck（cloudrive）、2→Stsp、
/// 3→Zhiyun、4→Qq，其余 Unsupported。第一步只实现 Lion + Vck
/// 两个通道的 Client；Stsp/Zhiyun/Qq 的枚举与 Guard 结构先立，
/// 执行层按「暂不支持该平台车型」拒绝（第二步接入）。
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

    /// 第一步是否已接入执行层
    var isImplemented: Bool { self == .lion || self == .vck }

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
        // 平台不支持 / 通道未接入（第一步：Stsp/Zhiyun/Qq 未接入）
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
        // Catalog 动作第一步一律未收录（第三步实验功能区接入）
        if case .catalog(let id) = action {
            return "未收录的长尾车控指令：\(id)"
        }
        return nil
    }
}
