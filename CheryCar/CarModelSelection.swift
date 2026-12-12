import Foundation
import UIKit

/// 展示车型只保留艾瑞泽8与艾瑞泽8 PRO：艾瑞泽8为社区模型，
/// 艾瑞泽8 PRO为奇瑞官方车模（全量原版 + 官方动画参数驱动），
/// 均为在线下载 + 本地缓存，不进安装包。展示哪辆由 displayKind
/// 决定：登录会话的车型名自动识别 + 设置页手动覆盖
///（app.displayModelOverride）——展示与控制分离，车控目标
/// 永远是账号实际绑定的车辆，与本文件的展示选择无关。
/// 艾瑞泽8 PRO 的全部配置款共用同一车身造型，一律映射到
/// 同一个 .arrizo8pro 模型，不按配置款拆分。
enum CarModelKind: String, CaseIterable {
    case arrizo8
    case arrizo8pro
    case tiggo8
    case tiggo8pro
    case tiggo9
    case fulwina9

    var displayName: String {
        switch self {
        case .arrizo8: return "艾瑞泽8"
        case .arrizo8pro: return "艾瑞泽8 PRO"
        case .tiggo8: return "瑞虎8"
        case .tiggo8pro: return "瑞虎8 PRO"
        case .tiggo9: return "瑞虎9"
        case .fulwina9: return "风云A9"
        }
    }

    /// 艾瑞泽8 PRO 是重型官方模型（pxr 直转、数十万面）：导入
    /// 必须走主线程防砖回合、渲染规格降载、官方枢轴 + 参数表
    /// 驱动。艾瑞泽8维持后台导入 + 合成 rig。
    var usesProPipeline: Bool {
        self == .arrizo8pro
    }

    /// 缓存文件名（Application Support/models/ 下，与旧包内名一致）
    var cacheFileName: String { "\(rawValue).usdz" }

    /// CDN 期望字节数（下载落盘与缓存命中的双重校验值，与图床仓
    /// 里实际文件逐字节对齐：arrizo8 10,991,055；
    /// arrizo8pro 14,405,131——v199 换装官方 GLB 全量直转版
    ///（未减面），v201 覆写 subdivisionScheme 修复版（全部 mesh
    /// 补写 =none，治导入楔死），v202 再覆写 v2：全部 UV 做
    /// V 翻转（glTF 与 USD 的 V 原点约定相反、直转时漏翻，全车
    /// 贴图曾上下颠倒采样——车漆鬼影/车牌倒置/明暗错位同根）
    /// + 删除把包围盒撑到 8.18m 的地面阴影面 prim（车体真实
    /// 包围盒 2.110×1.498×4.779m，归一化显示随之放大）；
    /// v203 再覆写 v3：仅车牌贴图抹掉「懂车帝」三字（其余条目
    /// 与 v2 逐字节一致）；面数 430,498、17 个动画组与本地
    /// 变换、剩余贴图与源 GLB 逐项校验一致）
    var expectedBytes: Int {
        switch self {
        case .arrizo8: return 10_991_055
        case .arrizo8pro: return 14_405_131
        case .tiggo8: return 28_090_588
        case .tiggo8pro: return 27_624_088
        case .tiggo9: return 15_364_851
        case .fulwina9: return 7_766_561
        }
    }

    /// CDN 上的文件名与缓存文件名一致
    var remoteFileName: String { cacheFileName }

    /// CDN 下载地址（Lu6618/tubiao 图床仓经 gh-proxy 反代的固定地址）
    var remoteURL: URL {
        URL(string: "\(K.cdnFilePrefix)\(remoteFileName)")!
    }

    /// 全部下载源（v171 多源兜底，按序尝试）：gh-proxy 优先，
    /// 其次 GitHub 原始直链、jsDelivr——同一文件（字节数校验兜底，
    /// 哪个源给的字节不对都不落盘）
    var remoteURLs: [URL] {
        [URL(string: "https://models.698668.xyz/\(remoteFileName)?v=\(expectedBytes)")!,
         remoteURL,
         URL(string: "https://raw.githubusercontent.com/Lu6618/tubiao/main/file/\(remoteFileName)")!,
         URL(string: "https://cdn.jsdelivr.net/gh/Lu6618/tubiao@main/file/\(remoteFileName)")!]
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
        case "tiggo8pro.usdz": return .tiggo8pro
        case "tiggo9.usdz": return .tiggo9
        case "fulwina9.usdz": return .fulwina9
        default: return .arrizo8
        }
    }

    /// 当前应展示的车型（调用方传登录会话的 carName / modelLine）。
    /// 手动覆盖优先：UserDefaults "app.displayModelOverride" 存
    /// kind 的 rawValue，空 = 自动识别（Lu 用它在自己车上预览
    /// PRO 模型）。已移除车型的旧覆盖值视为无效并清除，安全
    /// 回落自动识别。
    static func displayKind(carName: String, modelLine: String) -> CarModelKind {
        if let override = UserDefaults.standard.string(forKey: "app.displayModelOverride"),
           !override.isEmpty {
            if let kind = CarModelKind(rawValue: override) {
                return kind
            }
            UserDefaults.standard.removeObject(forKey: "app.displayModelOverride")
        }
        return autoKind(carName: carName, modelLine: modelLine)
    }

    /// 自动识别：车型名与车系名拼接、去掉全部空格并大写后，
    /// 含「艾瑞泽8PRO」→ .arrizo8pro（PRO 全部配置款共用一个
    /// 车身一个模型）；其余一律 .arrizo8。
    static func autoKind(carName: String, modelLine: String) -> CarModelKind {
        let squashed = (carName + " " + modelLine)
            .filter { !$0.isWhitespace }
            .uppercased()
        if squashed.contains("艾瑞泽8PRO") { return .arrizo8pro }
        if squashed.contains("瑞虎9") { return .tiggo9 }
        if squashed.contains("瑞虎8PRO") { return .tiggo8pro }
        if squashed.contains("瑞虎8") { return .tiggo8 }
        if squashed.contains("风云A9") { return .fulwina9 }
        return .arrizo8
    }
}

/// PRO 导入防砖（v201）：重型官方模型（usesProPipeline）的导入
/// 回合在主线程同步跑（见 CarShowcase 的主线程延迟回合），回合
/// 开始前落盘标记、导入完成即清。若进程死在回合里（导入楔死后
/// 被系统/用户杀掉），标记留存，下次冷启在 CheryCarApp.init 里
/// 检出：把展示车型手动覆盖清回自动识别，并在首页留一条可见
/// 提示——保证「一切到重型模型就卡死、重进还卡在启动页」的落
/// 盘即砖永不重现（v200 实测死法：覆盖值落盘后每次冷启都直奔
/// PRO 导入、冻在启动图上，连改回去的机会都没有）。机制本身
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

/// 车身颜色·分车型表（v220，Lu 定：车漆按展示车型分开管理）。
/// 每款展示车型一张自己的色表：设置页「车身颜色」只渲染当前
/// 生效车型（displayKind，含手动覆盖）的表；选择按车型分别
/// 记忆（键 app.paintChoice.<kind>），切走再切回恢复该车型上
/// 次的选择；某车型从未选过时，先按旧全局键 app.paintChoice
/// （PaintChoice）以 hex 命中本表迁移一次，仍不命中则用表首
/// 项（= 该车型默认色）。染色通道只读本表给出的颜色（首页 /
/// 空调内饰 / 组件渲染 / 姿态预览同一口径）。
/// 选项可携带全套官方 PBR 漆面参数；当前两款车型均使用
/// 定版调色盘种子值，应用层只写 diffuse。
struct CarPaintOption: Identifiable {
    let id: String
    let name: String
    let hex: UInt32
    /// 官方 PBR 参数（nil = 不携带，应用层只写 diffuse）：
    /// 四项成套给值或成套留空，不拆开用
    let metallic: Double?
    let roughness: Double?
    let clearcoat: Double?
    let clearcoatRoughness: Double?

    init(id: String, name: String, hex: UInt32,
         metallic: Double? = nil, roughness: Double? = nil,
         clearcoat: Double? = nil, clearcoatRoughness: Double? = nil) {
        self.id = id
        self.name = name
        self.hex = hex
        self.metallic = metallic
        self.roughness = roughness
        self.clearcoat = clearcoat
        self.clearcoatRoughness = clearcoatRoughness
    }

    var uiColor: UIColor { UIColor(hex: hex) }

    /// 是否携带全套 PBR 参数（四项齐全才算）
    var hasPBRParams: Bool {
        metallic != nil && roughness != nil
            && clearcoat != nil && clearcoatRoughness != nil
    }
}

enum CarPaintPalette {
    /// 至今全 App 共用的定版 6 色（PaintChoice 同源，id 沿用其
    /// rawValue，保证旧全局选择按 hex 迁移时逐项命中）
    private static let standard: [CarPaintOption] = PaintChoice.allCases.map {
        CarPaintOption(id: $0.rawValue, name: $0.label, hex: $0.hex)
    }

    /// 分车型色表（唯一数据源；增删颜色只动这里）。当前两款
    /// 车型共用定版 6 色，选择仍按车型分别记忆。
    static func options(for kind: CarModelKind) -> [CarPaintOption] {
        standard
    }

    static func storageKey(for kind: CarModelKind) -> String {
        "app.paintChoice.\(kind.rawValue)"
    }

    /// 当前生效颜色：本车型记忆 → 旧全局选择迁移 → 表首（默认色）
    static func selectedOption(for kind: CarModelKind) -> CarPaintOption {
        let opts = options(for: kind)
        if let id = UserDefaults.standard.string(forKey: storageKey(for: kind)),
           let hit = opts.first(where: { $0.id == id }) {
            return hit
        }
        let legacyHex = PaintChoice.current.hex
        if let hit = opts.first(where: { $0.hex == legacyHex }) { return hit }
        return opts[0]
    }

    static func select(_ id: String, for kind: CarModelKind) {
        UserDefaults.standard.set(id, forKey: storageKey(for: kind))
    }

    static func uiColor(for kind: CarModelKind) -> UIColor {
        selectedOption(for: kind).uiColor
    }
}
