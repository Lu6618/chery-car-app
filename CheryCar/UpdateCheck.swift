import Foundation

/// 检测更新（v157）：版本公告挂在授权服务上（GET /v1/version →
/// {latest, notes, url}，latest 为构建号字符串，与本机
/// CFBundleVersion 按整数比大小）。手动检查走个人中心「关于」
/// 组的检测更新行（结果走 sheet / toast）；静默检查在启动 /
/// 回前台时由 CheryCarApp 触发，距上次检查不足 6 小时跳过——
/// 查到新版只置 available 状态（检测更新行据此改显薄荷色
/// 「有新版本」+ 小圆点），不弹窗打扰；静默失败不留痕。
/// 用户可见处只展示 CFBundleShortVersionString（1.0），
/// 构建号仅作内部比对。
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    struct Info: Equatable, Identifiable {
        let latest: Int
        let notes: String
        let url: String
        var id: Int { latest }
    }

    enum ManualResult {
        case upToDate
        case available(Info)
        case failed
    }

    /// 最近一次确认存在的更新（手动 / 静默任一路径查到即置位，
    /// 确认已是最新时清掉）
    @Published var available: Info?
    @Published var checking = false

    private static let lastCheckKey = "update.lastCheckAt"

    static var currentBuild: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    /// 手动检查：拉公告、比构建号，三态回给调用方呈现
    func manualCheck() async -> ManualResult {
        checking = true
        defer { checking = false }
        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: Self.lastCheckKey)
        guard let info = await AccountServices.fetchVersionInfo() else { return .failed }
        if info.latest > Self.currentBuild {
            let i = Info(latest: info.latest, notes: info.notes, url: info.url)
            available = i
            return .available(i)
        }
        available = nil
        return .upToDate
    }

    /// 静默检查：节流 6 小时（手动检查也刷新这个时刻）；失败
    /// 静默——不置失败态、不弹窗
    func silentCheckIfStale() {
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        guard Date().timeIntervalSince1970 - last > 6 * 3600 else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: Self.lastCheckKey)
        Task {
            guard let info = await AccountServices.fetchVersionInfo() else { return }
            if info.latest > Self.currentBuild {
                available = Info(latest: info.latest, notes: info.notes, url: info.url)
            } else {
                available = nil
            }
        }
    }
}
