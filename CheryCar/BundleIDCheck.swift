import Foundation

/// 签名 Bundle ID 一致性检查（v175）。
///
/// 背景（2026-12-01 Lu 实测破案）：自签安装时若签名工具没有把
/// App 的 Bundle ID 改成与描述文件（mobileprovision）的 App ID
/// 一致，系统对控制中心控件按描述文件 App ID 严格校验身份——
/// 控件全部无图标、点不动；而小组件走宽容路径、一切正常，极
/// 易误诊。本检查在主界面出现时比对一次：不一致就弹一次提示
/// 说明原因与改法，不阻断任何流程；解析失败 / 无描述文件 /
/// 一致一律静默。
enum BundleIDCheck {
    /// 本进程内提示是否已消费（每启动只弹一次）
    private static var alertConsumed = false

    /// 描述文件期望的 Bundle ID：embedded.mobileprovision 里
    /// Entitlements["application-identifier"] 去掉第一个 "."
    /// 之前的 Team 前缀。文件是 CMS 包裹的 plist，取其中
    /// <?xml … </plist> 子串解析。取不到返回 nil。
    static var expectedBundleID: String? {
        guard let path = Bundle.main.path(forResource: "embedded",
                                          ofType: "mobileprovision"),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>", options: .backwards),
              start.lowerBound < end.lowerBound else { return nil }
        let xml = String(text[start.lowerBound..<end.upperBound])
        guard let xmlData = xml.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(
                  from: xmlData, options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let appID = entitlements["application-identifier"] as? String,
              let dot = appID.firstIndex(of: ".") else { return nil }
        let expected = String(appID[appID.index(after: dot)...])
        return expected.isEmpty ? nil : expected
    }

    /// 不一致时返回期望 ID（供提示文案原文展示）；一致或无法
    /// 解析时期望 ID 时返回 nil
    static var mismatchedExpectedID: String? {
        guard let expected = expectedBundleID,
              let actual = Bundle.main.bundleIdentifier,
              expected != actual else { return nil }
        return expected
    }

    /// 每启动只取一次：首次调用且确实不一致时返回期望 ID 并
    /// 消费掉本进程的提示机会；其余情况返回 nil
    static func consumeMismatchForAlert() -> String? {
        guard !alertConsumed else { return nil }
        guard let expected = mismatchedExpectedID else { return nil }
        alertConsumed = true
        return expected
    }
}
