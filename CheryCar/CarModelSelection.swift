import Foundation

/// 展示车型（v199 起三车型）：艾瑞泽8（Sketchfab 社区模型）、
/// 瑞虎8（Sketchfab 社区模型）与艾瑞泽8 PRO（奇瑞官方车模，
/// 全量原版 + 官方动画参数驱动），均为在线下载 + 本地缓存，
/// 不进安装包。展示哪辆由 displayKind 决定：登录会话的车型名
/// 自动识别 + 设置页手动覆盖（app.displayModelOverride）——
/// 展示与控制分离，车控目标永远是账号实际绑定的车辆，与本
/// 文件的展示选择无关。
/// 艾瑞泽8 PRO 的全部配置款共用同一车身造型，一律映射到
/// 同一个 .arrizo8pro 模型，不按配置款拆分。
enum CarModelKind: String, CaseIterable {
    case arrizo8
    case tiggo8
    case arrizo8pro

    var displayName: String {
        switch self {
        case .arrizo8: return "艾瑞泽8"
        case .tiggo8: return "瑞虎8"
        case .arrizo8pro: return "艾瑞泽8 PRO"
        }
    }

    /// 缓存文件名（Application Support/models/ 下，与旧包内名一致）
    var cacheFileName: String { "\(rawValue).usdz" }

    /// CDN 期望字节数（下载落盘与缓存命中的双重校验值，与图床仓
    /// 里实际文件逐字节对齐：arrizo8 10,991,055；tiggo8
    /// 8,331,755；arrizo8pro 14,418,379——v199 换装官方 GLB 全量
    /// 直转版（未减面），v201 覆写 subdivisionScheme 修复版
    /// （全部 mesh 补写 =none，治导入楔死），v202 再覆写 v2：
    /// 全部 UV 做 V 翻转（glTF 与 USD 的 V 原点约定相反、直转
    /// 时漏翻，全车贴图曾上下颠倒采样——车漆鬼影/车牌倒置/
    /// 明暗错位同根）+ 删除把包围盒撑到 8.18m 的地面阴影面
    /// prim（车体真实包围盒 2.110×1.498×4.779m，归一化显示随
    /// 之放大）；面数 430,498、17 个动画组与本地变换、剩余
    /// 17 张贴图与源 GLB 逐项校验一致）
    var expectedBytes: Int {
        switch self {
        case .arrizo8: return 10_991_055
        case .tiggo8: return 8_331_755
        case .arrizo8pro: return 14_418_379
        }
    }

    /// CDN 下载地址（Lu6618/tubiao 图床仓经 gh-proxy 反代的固定地址）
    var remoteURL: URL {
        URL(string: "\(K.cdnFilePrefix)\(cacheFileName)")!
    }

    /// 全部下载源（v171 多源兜底，按序尝试）：gh-proxy 优先，
    /// 其次 GitHub 原始直链、jsDelivr——同一文件（字节数校验兜底，
    /// 哪个源给的字节不对都不落盘）
    var remoteURLs: [URL] {
        [remoteURL,
         URL(string: "https://raw.githubusercontent.com/Lu6618/tubiao/main/file/\(cacheFileName)")!,
         URL(string: "https://cdn.jsdelivr.net/gh/Lu6618/tubiao@main/file/\(cacheFileName)")!]
    }

    // MARK: 素材授权（署名要素：作品名 / 原页 / 改动说明）

    /// 原始作品名（艾瑞泽8 / 瑞虎8 = Sketchfab 作品名；
    /// 8 PRO = 奇瑞官方车模）
    var workName: String {
        switch self {
        case .arrizo8: return "2023 Chery Arrizo 8 290T"
        case .tiggo8: return "Chery Tiggo 8 2025"
        case .arrizo8pro: return "艾瑞泽8 PRO 官方 3D 车模"
        }
    }

    /// 出处链接（两款社区模型 = Sketchfab 原作品页；8 PRO 官方
    /// 模型无公开原页，指发布页占位）
    var sourcePageURL: URL {
        switch self {
        case .arrizo8:
            return URL(string: "https://sketchfab.com/3d-models/2023-chery-arrizo-8-290t-56d37b95ec1e4cae982d8d01e97a01b2")!
        case .tiggo8:
            return URL(string: "https://sketchfab.com/3d-models/chery-tiggo-8-2025-0e2e99ef1fe04bf1b57cff764c6b24b9")!
        case .arrizo8pro:
            return URL(string: "https://app.698668.xyz/")!
        }
    }

    /// 署名小字（车型行下方展示）
    var attributionLine: String {
        switch self {
        case .arrizo8:
            return "模型：\(workName) · 作者 GARAGISTA · 来源 Sketchfab · CC BY 4.0"
        case .tiggo8:
            return "模型：\(workName) · 作者 GARAGISTA · 来源 Sketchfab · CC BY 4.0"
        case .arrizo8pro:
            return "模型：艾瑞泽8 PRO 官方车模 · 经格式转换后提供下载"
        }
    }

    /// 改动说明（按实际处理如实写）
    var modificationNote: String {
        switch self {
        case .arrizo8:
            return "已做改动：车轮拆分为独立部件；车漆、内饰、轮毂与玻璃材质按 App 外观参数重新染色。车身造型未改。"
        case .tiggo8:
            return "已做改动：几何减面后转制为 USDZ，材质按 glTF 参数重建。车身造型未改。"
        case .arrizo8pro:
            return "已做改动：官方 GLB 直转 USDZ（几何全量保留、未减面）；修复源文件个别坏索引与坏顶点；车门、车窗、天窗、后备箱等动画改由官方动画参数在 App 内驱动。车身造型未改。"
        }
    }

    /// 本车型的模型文件（v154 起只认 ModelStore 的本地缓存：
    /// 缓存命中且大小校验通过才返回；未下载 / 下载中 / 损坏一律
    /// nil——展示入口据此走下载流程，不再回退包内文件）
    func modelURL() -> URL? {
        ModelStore.cachedFileURL(for: self)
    }

    /// 从已加载的模型 URL 反推车型（渲染管线内部按 URL 携带，
    /// 保证 rig 门控与实际所载模型一致）：按缓存文件名判断
    static func from(url: URL) -> CarModelKind {
        switch url.lastPathComponent {
        case "arrizo8pro.usdz": return .arrizo8pro
        case "tiggo8.usdz": return .tiggo8
        default: return .arrizo8
        }
    }

    /// 当前应展示的车型（调用方传登录会话的 carName / modelLine）。
    /// 手动覆盖优先：UserDefaults "app.displayModelOverride" 存
    /// kind 的 rawValue，空 / 无效 = 自动识别（Lu 用它在自己车上
    /// 预览 PRO 模型）。
    /// 自动规则（Lu 定版）：待扫名字串（carName + modelLine）拼
    /// 接、去掉全部空格、大写后比对——① 含「艾瑞泽8PRO」→
    /// .arrizo8pro（PRO 全部配置款共用一个车身一个模型）；
    /// ② 含「瑞虎」→ .tiggo8（一律不命中 PRO：车系锚定，只认
    /// 「艾瑞泽8PRO」连写，不拿 "8 PRO" 子串乱配）；③ 其余
    /// .arrizo8。
    static func displayKind(carName: String, modelLine: String) -> CarModelKind {
        if let override = UserDefaults.standard.string(forKey: "app.displayModelOverride"),
           let kind = CarModelKind(rawValue: override) {
            return kind
        }
        let squashed = (carName + " " + modelLine)
            .filter { !$0.isWhitespace }
            .uppercased()
        if squashed.contains("艾瑞泽8PRO") { return .arrizo8pro }
        if squashed.contains("瑞虎") { return .tiggo8 }
        return .arrizo8
    }
}

/// PRO 导入防砖（v201）：PRO 的导入回合在主线程同步跑（见
/// CarShowcase 的 PRO 延迟回合），回合开始前落盘标记、导入
/// 完成即清。若进程死在回合里（导入楔死后被系统/用户杀掉），
/// 标记留存，下次冷启在 CheryCarApp.init 里检出：把展示车型
/// 手动覆盖清回自动识别，并在首页留一条可见提示——保证
/// 「一切到 PRO 就卡死、重进还卡在启动页」的落盘即砖永不
/// 重现（v200 实测死法：覆盖值落盘后每次冷启都直奔 PRO
/// 导入、冻在启动图上，连改回去的机会都没有）
enum ProImportGuard {
    private static let flagKey = "cherycar.proImportInFlight"
    private static let noticeKey = "cherycar.proImportFallbackNotice"

    /// PRO 主线程导入回合开始前置标记
    static func markImportStarted() {
        UserDefaults.standard.set(true, forKey: flagKey)
    }

    /// 导入 + 准备段已过（危险段结束）即清标记
    static func markImportFinished() {
        UserDefaults.standard.set(false, forKey: flagKey)
    }

    /// 冷启回退检查（App init 调用，最早于任何车型解析）：
    /// 标记还在 = 上次启动死于 PRO 导入回合 → 清标记、清
    /// 展示车型手动覆盖（回自动识别）、记一条待展示提示
    @discardableResult
    static func recoverAtLaunch() -> Bool {
        guard UserDefaults.standard.bool(forKey: flagKey) else { return false }
        UserDefaults.standard.set(false, forKey: flagKey)
        UserDefaults.standard.removeObject(forKey: "app.displayModelOverride")
        UserDefaults.standard.set(true, forKey: noticeKey)
        return true
    }

    /// 首页消费待展示提示（读后即清，只出现一次）
    static func consumeNotice() -> Bool {
        guard UserDefaults.standard.bool(forKey: noticeKey) else { return false }
        UserDefaults.standard.set(false, forKey: noticeKey)
        return true
    }
}
