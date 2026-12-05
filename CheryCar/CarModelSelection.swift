import Foundation
import UIKit

/// 展示车型（v199 起三车型，v220 增至四车型）：艾瑞泽8
///（Sketchfab 社区模型）、瑞虎8（Sketchfab 社区模型）、
/// 艾瑞泽8 PRO（奇瑞官方车模，全量原版 + 官方动画参数驱动）
/// 与瑞虎8 PRO（懂车帝官方车模 + 官方动画参数驱动），均为
/// 在线下载 + 本地缓存，不进安装包。展示哪辆由 displayKind
/// 决定：登录会话的车型名自动识别 + 设置页手动覆盖
///（app.displayModelOverride）——展示与控制分离，车控目标
/// 永远是账号实际绑定的车辆，与本文件的展示选择无关。
/// 艾瑞泽8 PRO 的全部配置款共用同一车身造型，一律映射到
/// 同一个 .arrizo8pro 模型，不按配置款拆分。
enum CarModelKind: String, CaseIterable {
    case arrizo8
    case tiggo8
    case arrizo8pro
    case tiggo8pro
    /// v233：瑞虎9X 官网渲染（WKWebView + 离线 three.js 整包，
    /// v230–v232 以设置页看车屏形式接入，本版升为首页展示
    /// 车型选项）——无 USDZ 文件、不走 ModelStore 下载管线，
    /// 首页展示位按本 kind 分流到 WebCarShowcase
    case tiggo9xWeb

    var displayName: String {
        switch self {
        case .arrizo8: return "艾瑞泽8"
        case .tiggo8: return "瑞虎8"
        case .arrizo8pro: return "艾瑞泽8 PRO"
        case .tiggo8pro: return "瑞虎8 PRO"
        case .tiggo9xWeb: return "瑞虎9X · 官网渲染"
        }
    }

    /// WebView 渲染车型（v233）：模型在安装包内（Web/ 文件夹），
    /// 不经缓存下载；ModelStore 与姿态/组件管线据此跳过
    var isWebViewer: Bool { self == .tiggo9xWeb }

    /// 重型官方模型（pxr 直转、数十万面）：导入必须走主线程
    /// 防砖回合、渲染规格降载、官方枢轴 + 参数表驱动——与
    /// 艾瑞泽8 PRO 同制（v220 起瑞虎8 PRO 同入此列）。轻型
    /// 社区模型（艾瑞泽8）维持后台导入 + 合成 rig。
    /// v223 起瑞虎8 同入此列：展示槽换装第五代瑞虎8·虎款
    /// 奇瑞官方模型（Fontre 引擎装配版 GLB，Draco 解码后 pxr
    /// 直转），原 Ddiaz 社区模型退役
    var usesProPipeline: Bool {
        self == .arrizo8pro || self == .tiggo8pro || self == .tiggo8
    }

    /// 缓存文件名（Application Support/models/ 下，与旧包内名一致）
    var cacheFileName: String { "\(rawValue).usdz" }

    /// CDN 期望字节数（下载落盘与缓存命中的双重校验值，与图床仓
    /// 里实际文件逐字节对齐：arrizo8 10,991,055；tiggo8
    /// 28,580,822（v224 覆写，见下）；arrizo8pro 14,405,131——v199 换装官方 GLB 全量
    /// 直转版（未减面），v201 覆写 subdivisionScheme 修复版
    /// （全部 mesh 补写 =none，治导入楔死），v202 再覆写 v2：
    /// 全部 UV 做 V 翻转（glTF 与 USD 的 V 原点约定相反、直转
    /// 时漏翻，全车贴图曾上下颠倒采样——车漆鬼影/车牌倒置/
    /// 明暗错位同根）+ 删除把包围盒撑到 8.18m 的地面阴影面
    /// prim（车体真实包围盒 2.110×1.498×4.779m，归一化显示随
    /// 之放大）；v203 再覆写 v3：仅车牌贴图抹掉「懂车帝」
    /// 三字（其余条目与 v2 逐字节一致）；面数 430,498、17 个
    /// 动画组与本地变换、剩余贴图与源 GLB 逐项校验一致）
    /// tiggo8pro 13,171,139——v220 换装懂车帝官方 GLB（car_id
    /// 91255 瑞虎8 PRO 2024 冠军版 290T mid 档，meshopt 解码后
    /// pxr 直转）：391,218 面、16 贴图（原 17 减地面阴影贴图）、
    /// 车体包围盒 2.056×1.746×4.744m、删 CarShadow prim、
    /// subdivisionScheme 全 =none、UV V 翻转、车牌图集里的黄
    /// 色「懂车帝」牌已在贴图内涂改为标准蓝牌底
    /// tiggo8 28,580,822——v224 覆写：内饰贴图换官网默认黑色
    /// 套（seat/door/zhongkong 三图棕→黑，官网 ModelSwitching
    /// neishi_black 口径；装配版 GLB 误烤了棕色套）；v223 换装奇瑞官方第五代瑞虎8·虎款
    /// 模型（Fontre 引擎 model.ftrm 原始包→装配版 GLB，Draco
    /// 解码后 pxr 直转）：463,250 面、27 材质、11 贴图（内嵌
    /// 14 张中剔除展厅地板/背景/尺寸标注的 3 张）、车体包围
    /// 盒 2.164×1.681×4.709m（源文件为米制，无缩放；源帧
    /// 前=-X/左=+Z，转换时以 /root/Car 的 +90° Y 旋转对齐 App
    /// 帧 前=+Z/左=+X，节点局部变换全矩阵直写、逐节点世界
    /// 包围盒与源 GLB 逐项比对一致）；展厅道具（地板 plane/
    /// 背景 Rectangle/12 件尺寸标注）已剔除。注意：29.7MB 超
    /// 过 jsDelivr 20MB 单文件上限，gh-proxy 线路取不到此
    /// 文件，下载走 ModelStore 多源兜底的 GitHub 原始直链
    var expectedBytes: Int {
        switch self {
        case .arrizo8: return 10_991_055
        case .tiggo8: return 29_702_929
        case .arrizo8pro: return 14_405_131
        case .tiggo8pro: return 13_171_139
        case .tiggo9xWeb: return 0   // 内置网页模型，无下载文件
        }
    }

    /// CDN 上的文件名（与缓存文件名分离）：tiggo8pro 的图床仓
    /// 里还躺着旧的无贴图 3D66 版 tiggo8pro.usdz（不引用、不
    /// 覆盖），官方版另名 tiggo8pro-v2.usdz；tiggo8 同理，旧
    /// Ddiaz 社区版 tiggo8.usdz 留档不覆盖，官方版另名
    /// tiggo8-v2.usdz；其余车型两名一致
    var remoteFileName: String {
        switch self {
        case .tiggo8pro: return "tiggo8pro-v2.usdz"
        case .tiggo8: return "tiggo8-v2.usdz"
        default: return cacheFileName
        }
    }

    /// CDN 下载地址（Lu6618/tubiao 图床仓经 gh-proxy 反代的固定地址）
    var remoteURL: URL {
        URL(string: "\(K.cdnFilePrefix)\(remoteFileName)")!
    }

    /// 全部下载源（v171 多源兜底，按序尝试）：gh-proxy 优先，
    /// 其次 GitHub 原始直链、jsDelivr——同一文件（字节数校验兜底，
    /// 哪个源给的字节不对都不落盘）
    var remoteURLs: [URL] {
        [remoteURL,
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
        case "tiggo8pro.usdz": return .tiggo8pro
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
    /// ② 含「瑞虎8PRO」→ .tiggo8pro（v220 新增，必须排在
    /// 通配「瑞虎」之前）；③ 含「瑞虎」→ .tiggo8（一律不命中
    /// 艾瑞泽 PRO：车系锚定，只认「艾瑞泽8PRO」连写，不拿
    /// "8 PRO" 子串乱配）；④ 其余 .arrizo8。
    static func displayKind(carName: String, modelLine: String) -> CarModelKind {
        if let override = UserDefaults.standard.string(forKey: "app.displayModelOverride"),
           let kind = CarModelKind(rawValue: override) {
            return kind
        }
        return autoKind(carName: carName, modelLine: modelLine)
    }

    /// 自动识别部分（不看手动覆盖）：v233 抽出——WebView 展示
    /// 位加载失败回退 SceneKit 时按此解析（回退到账号车辆本
    /// 来的展示车型，而不是某个写死的模型）
    static func autoKind(carName: String, modelLine: String) -> CarModelKind {
        let squashed = (carName + " " + modelLine)
            .filter { !$0.isWhitespace }
            .uppercased()
        if squashed.contains("艾瑞泽8PRO") { return .arrizo8pro }
        if squashed.contains("瑞虎8PRO") { return .tiggo8pro }
        if squashed.contains("瑞虎") { return .tiggo8 }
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
/// 与车型无关：v220 起瑞虎8 PRO 走同一回合、同一标记兜底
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
/// v221：选项可携带全套官方 PBR 漆面参数（金属度 / 粗糙度 /
/// 清漆 / 清漆粗糙度）——瑞虎8 PRO 色表已换装 Lu 给的 6 套
/// 官方参数（懂车帝 meta 同源），精修外观分支在漆面材质副本
/// 上连同 albedo 一并写入（见 CarShowcase
/// .rebuildProAppearance）；不带参数的选项（其余三车型，仍为
/// 沿用至今的定版调色盘种子值）维持只改 diffuse 的旧口径，
/// Lu 后续逐车型给参数时只改本表，逻辑不动。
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

    /// 分车型色表（唯一数据源；增删颜色只动这里）
    static func options(for kind: CarModelKind) -> [CarPaintOption] {
        switch kind {
        case .arrizo8, .arrizo8pro:
            return standard
        case .tiggo8:
            // v228：第五代瑞虎8·虎款车漆改用官网页面自身的
            // 命名与顺序（app.js exColors 对应 CarColors 五键：
            // green / white / black / gray / sliver），默认 =
            // 第一位深空灰。参数照 CarColors 全套（albedo /
            // 金属度 / 粗糙度 / 清漆；配置未给
            // clearcoatRoughness 字段，按 three.js
            // MeshPhysicalMaterial 默认 0 落值）。珍珠白在
            // 配置里走贴图、无 albedo 色值，App 染色口径落
            // 纯白 #FFFFFF。id 沿用 v223 旧 id（同色系一一
            // 对应：green→深空灰、white→珍珠白、black→石墨黑、
            // gray→磨砂灰、sliver→月光银），已保存的
            // app.paintChoice.tiggo8 按 id 平滑迁移
            return [
                CarPaintOption(id: "tigerGreen", name: "深空灰",
                               hex: 0x1D1F25,
                               metallic: 0.22, roughness: 0.54,
                               clearcoat: 0.1, clearcoatRoughness: 0.0),
                CarPaintOption(id: "tigerPearlWhite", name: "珍珠白",
                               hex: 0xFFFFFF,
                               metallic: 0.10, roughness: 0.25,
                               clearcoat: 1, clearcoatRoughness: 0.0),
                CarPaintOption(id: "tigerBlack", name: "石墨黑",
                               hex: 0x050505,
                               metallic: 0.10, roughness: 0.25,
                               clearcoat: 1, clearcoatRoughness: 0.0),
                CarPaintOption(id: "tigerGray", name: "磨砂灰",
                               hex: 0x272A2F,
                               metallic: 0.20, roughness: 0.70,
                               clearcoat: 0.05, clearcoatRoughness: 0.0),
                CarPaintOption(id: "tigerSilver", name: "月光银",
                               hex: 0x8EADE6,
                               metallic: 0.22, roughness: 0.54,
                               clearcoat: 0.5, clearcoatRoughness: 0.0),
            ]
        case .tiggo8pro:
            // v221：Lu 给的 6 套官方车漆参数（albedo / 金属度 /
            // 粗糙度 / 清漆 / 清漆粗糙度），顺序与数值照原表；
            // 配色表里的深凝棕 #C96901 是内饰色，不入车漆表
            return [
                CarPaintOption(id: "atomicTechGray", name: "原子科技灰",
                               hex: 0x838995,
                               metallic: 0.80, roughness: 0.41,
                               clearcoat: 1, clearcoatRoughness: 0.06),
                CarPaintOption(id: "mechaWarriorBlack", name: "机甲武士黑",
                               hex: 0x000000,
                               metallic: 0.587, roughness: 0.359,
                               clearcoat: 1, clearcoatRoughness: 0.06),
                CarPaintOption(id: "sphericalLightningGray", name: "球形闪电灰",
                               hex: 0x767D7F,
                               metallic: 0.62, roughness: 0.36,
                               clearcoat: 1, clearcoatRoughness: 0.06),
                CarPaintOption(id: "starshipGreen", name: "星际舰艇绿",
                               hex: 0x30575A,
                               metallic: 1.00, roughness: 0.359,
                               clearcoat: 1, clearcoatRoughness: 0.06),
                CarPaintOption(id: "phantomFieldBlue", name: "幻境磁场蓝",
                               hex: 0x2E6170,
                               metallic: 0.70, roughness: 0.359,
                               clearcoat: 1, clearcoatRoughness: 0.06),
                CarPaintOption(id: "auroraWhite", name: "苍穹极光白",
                               hex: 0xFFFDFA,
                               metallic: 0.70, roughness: 1.00,
                               clearcoat: 1, clearcoatRoughness: 0.00),
            ]
        case .tiggo9xWeb:
            // v234：瑞虎9X 官网四色（官网现行名与顺序，Web/
            // meta.json paints 同序）；WebView 侧按本表下标
            // setPaint(index)，页面内部自带全套漆面参数（含
            // envMapIntensity），App 侧只给名与色值（色圈展示
            // 用）。id 与颜色绑定不变（v233 已存的按 id 记忆
            // 继续有效），只改顺序与显示名
            return [
                CarPaintOption(id: "web9xWhite", name: "奇瑞白", hex: 0xFFFFFF),
                CarPaintOption(id: "web9xBlack", name: "松墨黑", hex: 0x050505),
                CarPaintOption(id: "web9xGray", name: "磨砂灰", hex: 0x30383B),
                CarPaintOption(id: "web9xSilver", name: "流光银", hex: 0x5C5C5C),
            ]
        }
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
