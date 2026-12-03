import Foundation
import LocalAuthentication

/// 面容验证（v171）：设置里「验证方式」选面容 ID 时，预存 PIN 的
/// 静默验证之前先过一道系统面容——通过才用预存 PIN 向服务器换
/// 车控令牌；失败/取消由调用方回退到手动输 PIN。面容只是本机
/// 门禁：服务器认的仍是 PIN 本身，PIN 始终只存本机钥匙串。
/// 小组件/控制中心/快捷指令在扩展进程里执行、弹不了面容，
/// 不走本门（仍用既有静默验证），与主 App 内操作互不影响。
enum Biometrics {
    /// 本机已录入且可用的生物识别（面容/指纹）
    static var available: Bool {
        var err: NSError?
        return LAContext().canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, error: &err)
    }

    /// 弹系统面容验证；通过返回 true，其余（失败/取消/不可用）false
    static func verify(reason: String) async -> Bool {
        let ctx = LAContext()
        ctx.localizedCancelTitle = "改用控制密码"
        var err: NSError?
        guard ctx.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, error: &err) else {
            return false
        }
        return (try? await ctx.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: reason)) ?? false
    }

    /// 设置页点选「面容 ID」时的即时验证结果（v187，Lu 定：
    /// 点选那一刻先调起一次面容，通过才真正切换模式）：
    /// passed = 评估通过；refused 附一句人话原因，设置页就地
    /// 显示、模式不切换
    enum SelectionCheck {
        case passed
        case refused(String)
    }

    /// 即时验证一次面容（设置页切换模式专用）：先 canEvaluate
    /// 把「策略根本不可用」与「评估没通过」分开，失败原因按
    /// LAError 分类成人话。NSFaceIDUsageDescription 已在
    /// AppInfo.plist（应用 target 的 INFOPLIST_FILE）里，
    /// evaluatePolicy 不会因缺文案崩；全部错误都经 throws
    /// 捕获，无强制解包
    static func checkForSelection(reason: String) async -> SelectionCheck {
        let ctx = LAContext()
        ctx.localizedCancelTitle = "取消"
        var err: NSError?
        guard ctx.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, error: &err) else {
            return .refused(reasonText(for: err))
        }
        do {
            let ok = try await ctx.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: reason)
            return ok ? .passed : .refused("面容验证未通过，未切换")
        } catch {
            return .refused(reasonText(for: error as NSError))
        }
    }

    /// LAError → 设置页就地提示的人话（未录入与权限不可用
    /// 必须分开说：前者去系统录入，后者多为本应用的面容
    /// 授权没给——重签安装的应用最常见，正是「选了面容却
    /// 永远不触发」时用户唯一能自查的方向）
    private static func reasonText(for err: NSError?) -> String {
        guard let err else { return "面容验证未通过，未切换" }
        guard err.domain == LAErrorDomain,
              let code = LAError.Code(rawValue: err.code) else {
            return "面容验证未通过，未切换"
        }
        switch code {
        case .biometryNotEnrolled:
            return "本机未录入面容 ID，请先在系统设置里录入后再选"
        case .biometryNotAvailable:
            return "面容 ID 不可用：请到系统设置 → 瑞云智行，确认已允许使用面容 ID"
        case .biometryLockout:
            return "面容尝试次数过多已被锁定，请先用锁屏密码解锁一次"
        case .passcodeNotSet:
            return "本机未设置锁屏密码，面容不可用"
        default:
            return "面容验证未通过，未切换"
        }
    }
}
