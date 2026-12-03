import Foundation

/// 展示车型（v175 起双车型、v177 起三车型）：艾瑞泽8（Sketchfab
/// 社区模型）、艾瑞泽8 PRO（奇瑞官方车模）与瑞虎8 PRO（3D66
/// 购置写实模型），均为在线下载 + 本地缓存，不进安装包。展示
/// 哪辆由 displayKind 决定：登录会话的车型名自动识别 + 设置
/// 页手动覆盖（展示与控制分离——车控目标永远是账号实际绑定
/// 的车辆，与本文件的展示选择无关）。
/// 艾瑞泽8 PRO 的全部配置（1.6T/2.0T、豪华型/尊贵型等）共用
/// 同一车身造型，一律映射到同一个 .arrizo8pro 模型，不按
/// 配置款拆分；瑞虎8 PRO 各配置款（冠军版/豪华版等）同理，
/// 一律映射到同一个 .tiggo8pro 模型。
enum CarModelKind: String, CaseIterable {
    case arrizo8
    case arrizo8pro
    case tiggo8pro

    var displayName: String {
        switch self {
        case .arrizo8: return "艾瑞泽8"
        case .arrizo8pro: return "艾瑞泽8 PRO"
        case .tiggo8pro: return "瑞虎8 PRO"
        }
    }

    /// 缓存文件名（Application Support/models/ 下，与旧包内名一致）
    var cacheFileName: String { "\(rawValue).usdz" }

    /// CDN 期望字节数（下载落盘与缓存命中的双重校验值，与图床仓
    /// 里实际文件逐字节对齐：arrizo8 10,991,055；arrizo8pro
    /// 16,627,845，2026-12-03 v193 风挡灰斑修复版（A 柱内缘链与内饰
    /// 镀铬两簇坐入玻璃槽、雨刮/下缘黑带自外饰镀铬件拆出改绑黑塑料
    /// M_Ext_Plastic）上传后经 GitHub API 校验一致（前版 15,989,166
    /// 为 2026-12-01 v176 朝向+车牌修复版）；
    /// tiggo8pro 7,747,383，2026-12-02 v177 上传后经 GitHub API
    /// 校验 size + blob sha 与本地一致）
    var expectedBytes: Int {
        switch self {
        case .arrizo8: return 10_991_055
        case .arrizo8pro: return 16_627_845
        case .tiggo8pro: return 7_746_201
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

    /// 原始作品名（艾瑞泽8 = Sketchfab 作品名；8 PRO = 官方车模；
    /// 瑞虎8 PRO = 3D66 商品名）
    var workName: String {
        switch self {
        case .arrizo8: return "2023 Chery Arrizo 8 290T"
        case .arrizo8pro: return "艾瑞泽8 PRO 官方 3D 车模"
        case .tiggo8pro: return "瑞虎 8 PRO Tiggo 8 写实汽车 3D 模型"
        }
    }

    /// 出处链接（艾瑞泽8 = Sketchfab 原作品页；8 PRO 官方模型
    /// 无公开原页，暂指发布页占位；瑞虎8 PRO 为购置模型，同占位）
    var sourcePageURL: URL {
        switch self {
        case .arrizo8:
            return URL(string: "https://sketchfab.com/3d-models/2023-chery-arrizo-8-290t-56d37b95ec1e4cae982d8d01e97a01b2")!
        case .arrizo8pro, .tiggo8pro:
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
        case .tiggo8pro:
            return "模型：瑞虎8 PRO 写实车模 · 来源 3D66 购置模型 · 经分件重组与格式转换后提供下载"
        }
    }

    /// 改动说明（按实际处理如实写）
    var modificationNote: String {
        switch self {
        case .arrizo8:
            return "已做改动：车轮拆分为独立部件；车漆、内饰、轮毂与玻璃材质按 App 外观参数重新染色。车身造型未改。"
        case .arrizo8pro:
            return "已做改动：GLB→USDZ 格式转换；修复源文件个别坏索引与飞散顶点；删除地面阴影面片；几何轻度减面。车身造型未改。"
        case .tiggo8pro:
            return "已做改动：FBX→USDZ 格式转换；编号分件逐件识别并重组为车门/车轮/尾门/天窗语义分组；几何减面；坐标归一化（Y-up、车头朝前、按实车尺寸缩放）。车身造型未改。"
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
        case "tiggo8pro.usdz": return .tiggo8pro
        default: return .arrizo8
        }
    }

    /// 当前应展示的车型（调用方传登录会话的 carName / modelLine）。
    /// 手动覆盖优先：UserDefaults "app.displayModelOverride"
    /// 存 "arrizo8" / "arrizo8pro" / "tiggo8pro"，空 / 无 = 自动。
    /// 自动规则（车系锚定，Lu 2026-12-01 定）：把待扫名字串
    /// （carName + modelLine）拼接、去掉全部空格、大写后比对。
    /// v177 起瑞虎8 PRO 有自己的模型，规则顺序（先具体后兜底）：
    /// ① 含「瑞虎8PRO」→ .tiggo8pro（瑞虎8 PRO 各配置款共用
    /// 同一车身，命中即同映射，不按配置拆分）；② 含「瑞虎」
    /// （非 PRO 的瑞虎车型）→ 不命中任何 PRO 模型，保持默认
    /// .arrizo8；③ 含「艾瑞泽8PRO」（艾瑞泽 + 8 + PRO 连写）
    /// → .arrizo8pro；④ 其余 .arrizo8。锚定必须带车系名：
    /// 只匹配 "8 PRO" 子串会把瑞虎8 PRO 误判成艾瑞泽8 PRO。
    static func displayKind(carName: String, modelLine: String) -> CarModelKind {
        if let override = UserDefaults.standard.string(forKey: "app.displayModelOverride"),
           let kind = CarModelKind(rawValue: override) {
            return kind
        }
        let squashed = (carName + " " + modelLine)
            .filter { !$0.isWhitespace }
            .uppercased()
        if squashed.contains("瑞虎8PRO") { return .tiggo8pro }
        if squashed.contains("瑞虎") { return .arrizo8 }
        if squashed.contains("艾瑞泽8PRO") { return .arrizo8pro }
        return .arrizo8
    }
}
