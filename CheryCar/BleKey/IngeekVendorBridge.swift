import Foundation

/// 极简日志桩（SDK 代码已移除，只留排查日志尾巴）。
final class IngeekVendorBridge {
    static let shared = IngeekVendorBridge()
    static var frameworkLoaded: Bool { false }
    private static var trace: [String] = []
    private static let lock = NSLock()
    static func appendTrace(_ line: String) {
        lock.lock(); trace.append(line); if trace.count > 500 { trace.removeFirst(trace.count - 500) }; lock.unlock()
    }
    static func traceTail(_ n: Int) -> String {
        lock.lock(); defer { lock.unlock() }
        return trace.suffix(100).joined(separator: "\n")
    }
    func takeOverLink() {}
    func stopAutoConnect() {}
    func releaseLink() {}
}

enum IngeekVendorConstants { static var rssiThreshold: Int { -80 } }
