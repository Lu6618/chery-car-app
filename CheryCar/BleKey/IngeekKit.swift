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
