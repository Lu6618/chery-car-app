import Foundation
import UserNotifications

/// 授权到期自动提醒（v177，Lu 定：只做自动、不做手动公告）。
/// 真远程推送在自签分发下不存在（无统一团队推送密钥），故用
/// 本地定时通知实现：每次 /v1/check 成功后，Store 把服务端
/// 下发的到期时间交给本模块重排三条本地通知——到期前 3 天、
/// 前 1 天、到期当天，均当地时间 10:00 触发，App 不打开也会
/// 弹（系统级本地通知）。固定 identifier，重排前先全量移除，
/// 管理员续期后用户下一次校验即按新日期自动重排。
/// 长期授权（到期为空、或距今 365 天以上）不排；设置里的
/// 「通知」总开关关闭时不排（与执行结果通知共用同一开关，
/// 读法与 SettingsView / ControlClient 同口径：App Group
/// 优先、钥匙串兜底、未设默认开）。
enum AuthExpiryReminder {
    private static let identifiers = ["authExpiry.3d", "authExpiry.1d", "authExpiry.0d"]
    private static let notifyGroupID = "group.8c6ed0795f944b89.5"
    private static let notifyEnabledKey = "notify.enabled.v1"

    /// 「通知」总开关（与 SettingsView 的读法一致）
    private static var notifyEnabled: Bool {
        if let v = UserDefaults(suiteName: notifyGroupID)?
            .object(forKey: notifyEnabledKey) as? Bool {
            return v
        }
        if let s = SharedKeychain.load(account: SharedKeychain.notifyAccount) {
            return s == "1"
        }
        return true
    }

    /// 按最新到期时间重排（check 成功并通过门禁后调用）。
    /// 先无条件清掉旧排期，再按规则决定是否新排——续期、
    /// 改长期、关开关三种变化都收敛到同一条路径。
    static func reschedule(expiresAt: Date?) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        guard notifyEnabled, let expiresAt else { return }
        // 长期授权不提醒：到期距今 365 天以上视同长期
        guard expiresAt.timeIntervalSinceNow <= 365 * 86_400 else { return }

        // 通知权限未定时按需申请（不额外弹独立引导；拒绝则
        // 排期静默失效，不打扰）
        center.getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
            }
        }

        let cal = Calendar.current
        let day = cal.dateComponents([.year, .month, .day], from: expiresAt)
        let dateText = {
            var f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "M月d日"
            return f.string(from: expiresAt)
        }()
        // (identifier, 提前天数, 正文)；触发时刻 = 到期日往前
        // 推 N 天的当地 10:00，已过去的时间点跳过不排
        let specs: [(String, Int, String)] = [
            (identifiers[0], 3, "您的授权将于 \(dateText) 到期，请联系管理员续期"),
            (identifiers[1], 1, "您的授权将于 \(dateText) 到期，请联系管理员续期"),
            (identifiers[2], 0, "您的授权今日到期，请联系管理员续期"),
        ]
        for (identifier, daysBefore, body) in specs {
            var comps = day
            comps.hour = 10
            comps.minute = 0
            guard let dayAt10 = cal.date(from: comps),
                  let fire = cal.date(byAdding: .day, value: -daysBefore, to: dayAt10),
                  fire > Date() else { continue }
            let content = UNMutableNotificationContent()
            content.title = "瑞云智行授权提醒"
            content.body = body
            content.sound = .default
            let fireComps = cal.dateComponents([.year, .month, .day, .hour, .minute],
                                               from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: fireComps,
                                                          repeats: false)
            center.add(UNNotificationRequest(identifier: identifier,
                                             content: content, trigger: trigger))
        }
    }
}
