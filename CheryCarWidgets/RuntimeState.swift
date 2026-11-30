import Foundation
import Darwin

/// 运行时状态（v156）：进程被附加调试时置位粘性标记；控制链在
/// 换签名之前读它，命中即按普通连接失败收口，不给任何额外提示。
/// 无附加时读到的恒为正常，对正常用户零副作用、零额外开销。
enum RuntimeState {
    private static var tripped = false

    /// 启动时评估一次（此后才附加的由 ok() 的实时读覆盖）
    static func evaluate() {
        if attached() { tripped = true }
    }

    static func ok() -> Bool {
        !tripped && !attached()
    }

    private static func attached() -> Bool {
        let pTraced: Int32 = 0x800
        var info = kinfo_proc()
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else {
            return false
        }
        return (info.kp_proc.p_flag & pTraced) != 0
    }
}
