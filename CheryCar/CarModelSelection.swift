import Foundation

/// 展示车型（v157 收敛为单一车型）：Lu 定版 App 只做艾瑞泽8 一辆
/// 车——v153 的手动强制选型与按账号车型自动识别、v153/v154 的
/// 瑞虎8 展示模型整条线全部移除。渲染层（首页 SceneCarView、组件
/// 车图、姿态预览）仍按 CarModelKind 取模型，值恒为 .arrizo8；
/// 车控目标永远是账号实际绑定的车辆，与本文件的展示选择无关。
enum CarModelKind: String, CaseIterable {
    case arrizo8

    var displayName: String { "艾瑞泽8" }

    /// 缓存文件名（Application Support/models/ 下，与旧包内名一致）
    var cacheFileName: String { "\(rawValue).usdz" }

    /// CDN 期望字节数（下载落盘与缓存命中的双重校验值，与图床仓
    /// 里实际文件逐字节对齐：arrizo8 10,991,055）
    var expectedBytes: Int { 10_991_055 }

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

    // MARK: 素材授权（CC BY 4.0 署名要素：作品名 / 原页 / 改动说明）

    /// Sketchfab 上的原始作品名
    var workName: String { "2023 Chery Arrizo 8 290T" }

    /// Sketchfab 原作品页（署名出处链接）
    var sourcePageURL: URL {
        URL(string: "https://sketchfab.com/3d-models/2023-chery-arrizo-8-290t-56d37b95ec1e4cae982d8d01e97a01b2")!
    }

    /// 署名小字（车型行下方展示）：作品 · 作者 · 来源 · 许可证
    var attributionLine: String {
        "模型：\(workName) · 作者 GARAGISTA · 来源 Sketchfab · CC BY 4.0"
    }

    /// 改动说明（CC BY 要求注明改动；内容按实际处理如实写）
    var modificationNote: String {
        "已做改动：车轮拆分为独立部件；车漆、内饰、轮毂与玻璃材质按 App 外观参数重新染色。车身造型未改。"
    }

    /// 本车型的模型文件（v154 起只认 ModelStore 的本地缓存：
    /// 缓存命中且大小校验通过才返回；未下载 / 下载中 / 损坏一律
    /// nil——展示入口据此走下载流程，不再回退包内文件）
    func modelURL() -> URL? {
        ModelStore.cachedFileURL(for: self)
    }

    /// 从已加载的模型 URL 反推车型（渲染管线内部按 URL 携带，
    /// 保证 rig 门控与实际所载模型一致；v157 起恒为艾瑞泽8）
    static func from(url: URL) -> CarModelKind { .arrizo8 }
}
