import Foundation

/// 展示车型（v175 起双车型）：艾瑞泽8（Sketchfab 社区模型）与
/// 艾瑞泽8 PRO（奇瑞官方车模）两款，均为在线下载 + 本地缓存，
/// 不进安装包。展示哪辆由 displayKind 决定：登录会话的车型名
/// 自动识别 + 设置页手动覆盖（展示与控制分离——车控目标永远
/// 是账号实际绑定的车辆，与本文件的展示选择无关）。
/// 艾瑞泽8 PRO 的全部配置（1.6T/2.0T、豪华型/尊贵型等）共用
/// 同一车身造型，一律映射到同一个 .arrizo8pro 模型，不按
/// 配置款拆分。
enum CarModelKind: String, CaseIterable {
    case arrizo8
    case arrizo8pro

    var displayName: String {
        switch self {
        case .arrizo8: return "艾瑞泽8"
        case .arrizo8pro: return "艾瑞泽8 PRO"
        }
    }

    /// 缓存文件名（Application Support/models/ 下，与旧包内名一致）
    var cacheFileName: String { "\(rawValue).usdz" }

    /// CDN 期望字节数（下载落盘与缓存命中的双重校验值，与图床仓
    /// 里实际文件逐字节对齐：arrizo8 10,991,055；arrizo8pro
    /// 15,989,166，2026-12-01 v176 朝向+车牌修复版上传后经 GitHub API 校验一致）
    var expectedBytes: Int {
        switch self {
        case .arrizo8: return 10_991_055
        case .arrizo8pro: return 15_989_166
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

    /// 原始作品名（艾瑞泽8 = Sketchfab 作品名；8 PRO = 官方车模）
    var workName: String {
        switch self {
        case .arrizo8: return "2023 Chery Arrizo 8 290T"
        case .arrizo8pro: return "艾瑞泽8 PRO 官方 3D 车模"
        }
    }

    /// 出处链接（艾瑞泽8 = Sketchfab 原作品页；8 PRO 官方模型
    /// 无公开原页，暂指发布页占位）
    var sourcePageURL: URL {
        switch self {
        case .arrizo8:
            return URL(string: "https://sketchfab.com/3d-models/2023-chery-arrizo-8-290t-56d37b95ec1e4cae982d8d01e97a01b2")!
        case .arrizo8pro:
            return URL(string: "https://app.698668.xyz/")!
        }
    }

    /// 署名小字（车型行下方展示）
    var attributionLine: String {
        switch self {
        case .arrizo8:
            return "模型：\(workName) · 作者 GARAGISTA · 来源 Sketchfab · CC BY 4.0"
        case .arrizo8pro:
            return "模型：艾瑞泽8 PRO 官方车模 · 经格式转换与修复后提供下载"
        }
    }

    /// 改动说明（按实际处理如实写）
    var modificationNote: String {
        switch self {
        case .arrizo8:
            return "已做改动：车轮拆分为独立部件；车漆、内饰、轮毂与玻璃材质按 App 外观参数重新染色。车身造型未改。"
        case .arrizo8pro:
            return "已做改动：GLB→USDZ 格式转换；修复源文件个别坏索引与飞散顶点；删除地面阴影面片；几何轻度减面。车身造型未改。"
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
        url.lastPathComponent == "arrizo8pro.usdz" ? .arrizo8pro : .arrizo8
    }

    /// 当前应展示的车型（调用方传登录会话的 carName / modelLine）。
    /// 手动覆盖优先：UserDefaults "app.displayModelOverride"
    /// 存 "arrizo8" / "arrizo8pro"，空 / 无 = 自动。
    /// 自动规则（车系锚定，Lu 2026-12-01 定）：把待扫名字串
    /// （carName + modelLine）拼接、去掉全部空格、大写后比对——
    /// 只有含「艾瑞泽8PRO」（艾瑞泽 + 8 + PRO 连写）才命中
    /// .arrizo8pro；含「瑞虎」的一律不命中本规则（瑞虎8 PRO 的
    /// 车型名同样含「8 PRO」，只匹配 "8 PRO" 子串会误判；瑞虎
    /// 用户本版保持默认 .arrizo8，等它自己的模型到位再加它
    /// 自己的锚定规则）。艾瑞泽8 PRO 各配置款共用同一车身，
    /// 命中即同映射 .arrizo8pro，不按配置拆分。
    static func displayKind(carName: String, modelLine: String) -> CarModelKind {
        if let override = UserDefaults.standard.string(forKey: "app.displayModelOverride"),
           let kind = CarModelKind(rawValue: override) {
            return kind
        }
        let squashed = (carName + " " + modelLine)
            .filter { !$0.isWhitespace }
            .uppercased()
        if squashed.contains("瑞虎") { return .arrizo8 }
        if squashed.contains("艾瑞泽8PRO") { return .arrizo8pro }
        return .arrizo8
    }
}
