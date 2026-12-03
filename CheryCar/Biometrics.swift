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
}
