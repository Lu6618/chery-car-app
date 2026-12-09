import Foundation
import UIKit

/// 厂商框架（IngeekDK）的运行时探路层。
///
/// 现阶段只做两件事：
/// 1. 确认 framework 是否真的链进来（运行时能不能看到 IngeekDigitalKeyKit）；
/// 2. 把它的方法签名整段打出来，供后续按名字精确调用（不做盲调）。
@MainActor
enum IngeekKit {

    /// 运行时载入框架（资源拷贝方式，没有链接依赖）
    static func loadFrameworks() -> String {
        IGKLoadFrameworks()
    }

    /// framework 是否可见
    static var isLoaded: Bool {
        NSClassFromString("IngeekDigitalKeyKit") != nil
    }

    /// 初始化 SDK 并尝试取本地钥匙材料。返回一段可复制的日志。
    /// companyId / url 现在先给空串，SDK 会告诉我们缺哪个。
    static func provision(appId: String, userId: String, mobile: String,
                          usersig: String, companyId: String = "",
                          url: String = "", vin: String) async -> String {
        await withCheckedContinuation { cont in
            IGKProvision(appId, userId, mobile, usersig, companyId, url, vin) { text in
                cont.resume(returning: text ?? "")
            }
        }
    }

    /// 读 SDK 对象内部字段（找 appId / companyId / url 的默认值）
    static func dumpIVars(_ cls: String) -> String { IGKDumpIVars(cls) }

    /// 给 currentUser 补写大写键（AppId/AppToken/…）
    static func patchCaps(_ fields: [AnyHashable: Any]) -> String {
        IGKPatchCaps(fields as NSDictionary)
    }

    /// SecureKeyKit 配置初始化
    static func secureInit(_ config: [AnyHashable: Any]) async -> String {
        await withCheckedContinuation { cont in
            IGKSecureInit(config as NSDictionary) { text in cont.resume(returning: text ?? "") }
        }
    }

    /// SecureKeyKit 正门（6 参数）
    static func secureInitVirtualkey(appId: String, mobile: String, usersig: String,
                                     session: String, companyId: String, url: String) async -> String {
        await withCheckedContinuation { cont in
            IGKSecureInitVirtualkey(appId, mobile, usersig, session, companyId, url) { text in
                cont.resume(returning: text ?? "")
            }
        }
    }

    static func installTA() -> String { IGKStepInstallTA() }

    /// initSecondStep: 的参数变体（nil / deviceId / config）
    static func secondStepWith(_ mode: String, deviceId: String) -> String {
        IGKSecondStepWith(mode, deviceId)
    }
    static func secondStep() -> String { IGKStepSecondStep() }
    static func accessToken(appId: String, mobile: String, usersig: String,
                            companyId: String, url: String) -> String {
        IGKStepAccessToken(appId, mobile, usersig, companyId, url)
    }

    /// 按 IngeekConfiguration 的真实字段名初始化（KVC 填，再交给 initWithConfiguration:）
    static func initConfigObject(_ fields: [AnyHashable: Any]) -> String {
        IGKInitWithConfigObject(fields)
    }

    /// DigitalKeyKit 正门：initWithConfiguration:（单字典）
    static func initConfig(_ conf: [AnyHashable: Any]) -> String {
        IGKInitWithConfiguration(conf)
    }

    /// 第 0 级：只调轻方法（version / initialiezd / setAppId / updateAppToken）
    static func stepHealth(appId: String, usersig: String) -> String {
        IGKStepHealth(appId, usersig)
    }

    /// 第 1 级（配置字典入口）：IngeekSecureKeyKit.initSecureKeyWithConfiguration
    static func stepInitConfig(_ config: [AnyHashable: Any]) async -> String {
        await withCheckedContinuation { cont in
            IGKStepInitWithConfig(config) { text in
                cont.resume(returning: text ?? "")
            }
        }
    }

    /// 第 1 级：sharedInstance + getAccessToken（全对象参数，最安全）
    static func stepToken(appId: String, mobile: String, usersig: String,
                          companyId: String = "", url: String = "") -> String {
        IGKStepToken(appId, mobile, usersig, companyId, url)
    }

    /// 第 2 级：isLocalKeyAvailable / queryLocalKey
    static func stepQuery(vin: String) -> String {
        IGKStepQuery(vin)
    }

    /// 第 3 级：initVirtualkey（参数多，可能崩）
    static func stepInit(appId: String, userId: String, mobile: String, usersig: String,
                         companyId: String = "", url: String = "") async -> String {
        await withCheckedContinuation { cont in
            IGKStepInit(appId, userId, mobile, usersig, companyId, url) { text in
                cont.resume(returning: text ?? "")
            }
        }
    }

    /// 上次崩溃前的痕迹
    static func trace() -> String { IGKTraceRead() }

    /// 列出可见类
    static func listClasses() -> String {
        IGKListClasses()
    }

    /// dump 关键类的全部方法
    static func dumpAll() -> String {
        loadFrameworks() + "\n" + IGKDumpAll()
    }

    /// 把 dump 结果复制到剪贴板
    @discardableResult
    static func copyDump() -> Bool {
        let text = dumpAll()
        UIPasteboard.general.string = text
        return !text.isEmpty
    }
}
