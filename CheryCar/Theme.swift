import SwiftUI
import ImageIO

/// 设计 Token —— v5 极简黑（对齐参考视频）：
/// 近黑底、大量留白、白色细线条图标、无卡片盒子、无玻璃拟态、无蓝紫渐变。
/// 色彩只用白 / 钛银 / 灰阶，状态语义色（在线绿、警告琥珀、失败红）克制使用。
extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }

    // 前景 token 随所选背景的明暗自动翻转：浅底深字、深底浅字。
    // token 每次求值读 UserDefaults 里的当前选择（与 @AppStorage 同步）；
    // 改色时 MainShellView 订阅同一存储、整树重绘，token 随之翻转。背景色本身原样呈现，不做任何改色。
    private static var darkBg: Bool { BgPalette.isDarkCurrent }

    static var bg0: Color { BgPalette.currentColor } // 当前所选背景色原样（页头图渐隐对齐页面用）
    static var bg1: Color { darkBg ? Color(hex: 0x1C1C1F) : Color(hex: 0xF2F2F4) }      // sheet / 输入区底
    static var tile: Color { darkBg ? Color(hex: 0x2A2A2E) : Color(hex: 0xE9E9EC) }     // 底衬元素（PIN 输入框等）
    static var softWhite: Color { darkBg ? Color(hex: 0xF2F2F4) : Color(hex: 0x17181A) } // 主文字 / 主按钮
    static var titanium: Color { darkBg ? Color(hex: 0xC9C9CE) : Color(hex: 0x3F4045) }  // 次级文字 / 图标
    static var dimText: Color { darkBg ? Color(hex: 0x9A9AA0) : Color(hex: 0x55565A) }   // 辅助文字
    static let mint = Color(hex: 0x1E9E5A)      // 在线 / 成功
    static var amberSoft: Color { darkBg ? Color(hex: 0xE0A83E) : Color(hex: 0xB07E2E) } // 警告
    static let redSoft = Color(hex: 0xC04436)   // 失败 / 危险
    static var hairline: Color { darkBg ? Color.white.opacity(0.14) : Color.black.opacity(0.12) } // 发丝线
}

/// 车型全称显示：接口 standardName 只给「艾瑞泽8 2.0T」，缺系列名；
/// Lu 的车是高能版，显示层补全为「艾瑞泽8高能版2.0T」（仅展示，不动接口数据）。
func fullModelName(_ raw: String) -> String {
    raw == "艾瑞泽8 2.0T" ? "艾瑞泽8高能版2.0T" : raw
}

enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 16
    static let l: CGFloat = 24
    static let xl: CGFloat = 32
    static let pagePad: CGFloat = 24
}

/// 全局背景：纯近黑，仅顶部一层极弱的白色环境光（克制）
/// 背景颜色（用户可在「我的 → 外观」自定义）：预置 16 档浅色 + 任意自定义色。
/// 页面背景与 3D 场景背景共用同一选择，改色即两处同步。
enum BgChoice: String, CaseIterable {
    case white, silver, beige, sky, mist, sage, pink, apricot
    case sand, stone, graphite, navy, forest, wine, plum, espresso
    case custom

    var label: String {
        switch self {
        case .white: return "纯白"
        case .silver: return "银灰"
        case .beige: return "米白"
        case .sky: return "晴空"
        case .mist: return "雾蓝"
        case .sage: return "青瓷"
        case .pink: return "樱粉"
        case .apricot: return "杏色"
        case .sand: return "沙色"
        case .stone: return "岩灰"
        case .graphite: return "石墨"
        case .navy: return "藏青"
        case .forest: return "墨绿"
        case .wine: return "酒红"
        case .plum: return "深紫"
        case .espresso: return "咖啡"
        case .custom: return "自定义"
        }
    }

    /// 预置色（十六进制 RGB）；custom 档不在此取值（走 BgPalette 的自定义 hex）
    var hex: UInt32 {
        switch self {
        case .white: return 0xFFFFFF
        case .silver: return 0xDCDCE0
        case .beige: return 0xF5F0E5
        case .sky: return 0xDDEBF7
        case .mist: return 0x8FAEC9
        case .sage: return 0x8FAE94
        case .pink: return 0xF6C9D8
        case .apricot: return 0xEFC493
        case .sand: return 0xC2A878
        case .stone: return 0x767680
        case .graphite: return 0x35353A
        case .navy: return 0x20354F
        case .forest: return 0x274435
        case .wine: return 0x5E2432
        case .plum: return 0x46335C
        case .espresso: return 0x4A382A
        case .custom: return 0xFFFFFF
        }
    }

    var uiColor: UIColor { UIColor(hex: hex) }
    var color: Color { Color(uiColor: uiColor) }

    static var presets: [BgChoice] { allCases.filter { $0 != .custom } }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    convenience init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(hex: v)
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X",
                      Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

/// 背景色解析：预置档与自定义档都原样取色，所见即所选，不做任何提亮/混合。
/// 深底的可读性靠前景 token 翻转解决（见 Color 的 darkBg 系列 token）。
enum BgPalette {
    static func uiColor(choice: String, customHex: String) -> UIColor {
        if choice == BgChoice.custom.rawValue {
            return UIColor(hexString: customHex) ?? .white
        }
        return (BgChoice(rawValue: choice) ?? .white).uiColor
    }

    static func color(choice: String, customHex: String) -> Color {
        Color(uiColor: uiColor(choice: choice, customHex: customHex))
    }

    static func luminance(choice: String, customHex: String) -> CGFloat {
        let c = uiColor(choice: choice, customHex: customHex)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard c.getRed(&r, green: &g, blue: &b, alpha: &a) else { return 1 }
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    static func isDark(choice: String, customHex: String) -> Bool {
        luminance(choice: choice, customHex: customHex) < 0.45
    }

    /// 当前所选背景是否为深色（读 UserDefaults，与 @AppStorage 同一份存储）。
    /// v84：自定义图片模式不看所选纯色，按图片平均亮度判定
    /// （CustomBackground.currentDark）——亮图给深字、暗图给浅字，不会出现
    /// 白字压白图。v85：预设图走同一入口（运行时采样资源图算一次并缓存）。
    static var isDarkCurrent: Bool {
        if UserDefaults.standard.string(forKey: "app.stageTheme") == StageTheme.image.rawValue {
            return CustomBackground.currentDark
        }
        return isDark(choice: UserDefaults.standard.string(forKey: "app.bgChoice") ?? BgChoice.white.rawValue,
                      customHex: UserDefaults.standard.string(forKey: "app.bgCustomHex") ?? "#8FB8DD")
    }

    /// 当前所选背景色（原样）
    static var currentColor: Color {
        color(choice: UserDefaults.standard.string(forKey: "app.bgChoice") ?? BgChoice.white.rawValue,
              customHex: UserDefaults.standard.string(forKey: "app.bgCustomHex") ?? "#8FB8DD")
    }
}

/// 背景模式（存 app.stageTheme）：v82 曾有 seamless/studio/ice/flat 四档
/// 展厅主题，v84 按 Lu 决定删掉三个生成式主题，只留两档——flat 纯色
/// （颜色在「App 背景色」里选）与 image 自定义图片（相册选图全屏铺满，
/// 3D 场景转透明以图当展台）。**旧存值（seamless/studio/ice）解码必然
/// 失败，所有读取点一律 `StageTheme(rawValue:) ?? .flat` 安全回落纯色**，
/// 不崩溃、不白屏；设置页打开时还会把失效存值回写成 flat。
enum StageTheme: String, CaseIterable {
    case flat, image

    var label: String {
        switch self {
        case .flat: return "纯色"
        case .image: return "自定义图片"
        }
    }

    var detail: String {
        switch self {
        case .flat: return "纯平背景，颜色在上方「App 背景色」里选"
        case .image: return "相册选图全屏铺满，3D 场景以图为展台"
        }
    }
}

/// 内置预设背景图（v85，Lu 选定 6 张）：jpg 直接放工程根目录随包发布，
/// 图源标识写作 "preset:<name>"（name = 文件名去扩展名），与相册自定义图
/// （标识 "custom"，沙盒文件）在 CustomBackground 里统一解析。
struct BgPreset: Identifiable {
    /// bundle 资源名（去扩展名）
    let name: String
    /// 设置页显示名
    let label: String
    var id: String { name }
    /// 图源标识（存 app.bgImageSource）
    var sourceID: String { "preset:\(name)" }
}

/// 自定义背景图（v84）：设置页经 PhotosPicker 选图后，压缩（长边
/// ≤1536、JPEG 0.85）存进沙盒 Documents/custom-bg.jpg；选图时顺带把
/// 图片缩到 16×16 采样平均亮度，结论存 app.bgImageDark 供前景 token
/// 翻转判定（BgPalette.isDarkCurrent 在 image 模式读它）。
/// 内存里按文件修改时间缓存解码结果，避免 AppBackground 每次求值读盘。
/// v85：图源扩展为二选一——app.bgImageSource = "custom"（沙盒图，默认）
/// 或 "preset:<Name>"（内置预设图）；currentImage()/currentDark 是唯一
/// 解析入口，AppBackground 与设置页都只走它，预设的亮度采样在运行时
/// 对资源图算一次并缓存，与 custom 路径行为一致。
enum CustomBackground {
    private static let darkKey = "app.bgImageDark"
    private static let sourceKey = "app.bgImageSource"

    /// Lu 选定的 6 张内置预设（顺序即设置页展示顺序）
    static let presets: [BgPreset] = [
        BgPreset(name: "BgPresetNight", label: "星球夜"),
        BgPreset(name: "BgPresetCity", label: "城市黄昏"),
        BgPreset(name: "BgPresetCoast", label: "海边日落"),
        BgPreset(name: "BgPresetSnow", label: "雪山星空"),
        BgPreset(name: "BgPresetDesert", label: "沙漠星空"),
        BgPreset(name: "BgPresetCityNight", label: "都市夜雨"),
    ]

    /// 当前图源标识："custom"（默认）或 "preset:<Name>"
    static var source: String {
        UserDefaults.standard.string(forKey: sourceKey) ?? "custom"
    }

    /// 当前选中的预设名（图源为 custom 时为 nil）
    static var selectedPresetName: String? {
        let s = source
        guard s.hasPrefix("preset:") else { return nil }
        return String(s.dropFirst("preset:".count))
    }

    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("custom-bg.jpg")
    }

    static var exists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    /// 当前背景图是否为深色（选图时采样存下；无采样记录按深色兜底——
    /// 深底浅字在亮图上顶多对比弱，白字压白图才是不可读）
    static var sampledDark: Bool {
        guard exists else { return true }
        return UserDefaults.standard.object(forKey: darkKey) as? Bool ?? true
    }

    /// 当前图源的明暗判定（统一入口）：预设走 presetDark（运行时采样
    /// 资源图、算一次缓存），custom 走 sampledDark（选图时已采样存盘）
    static var currentDark: Bool {
        if let name = selectedPresetName { return presetDark(name) }
        return sampledDark
    }

    private static var cachedImage: UIImage?
    private static var cachedModDate: Date?

    static func loadImage() -> UIImage? {
        let mod = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        guard let mod else {
            cachedImage = nil
            cachedModDate = nil
            return nil
        }
        if cachedModDate == mod, let img = cachedImage { return img }
        let img = UIImage(contentsOfFile: fileURL.path)
        cachedImage = img
        cachedModDate = mod
        return img
    }

    /// 当前背景图（统一解析入口）：图源为预设 → bundle 资源图；
    /// 为 custom → 沙盒 custom-bg.jpg。AppBackground 只走这里
    static func currentImage() -> UIImage? {
        if let name = selectedPresetName { return presetImage(name) }
        return loadImage()
    }

    private static var cachedPresetName: String?
    private static var cachedPresetImage: UIImage?

    /// 内置预设图（bundle 根目录的松散 jpg，按名缓存一份解码结果）
    static func presetImage(_ name: String) -> UIImage? {
        if cachedPresetName == name, let img = cachedPresetImage { return img }
        guard let url = Bundle.main.url(forResource: name, withExtension: "jpg")
        else { return nil }
        let img = UIImage(contentsOfFile: url.path)
        cachedPresetName = name
        cachedPresetImage = img
        return img
    }

    private static var cachedThumbnails: [String: UIImage] = [:]

    /// 预设缩略图（设置页网格用）：ImageIO 直接解出 ≤360px 小图并缓存，
    /// 不整图解码（原图约 1290×2796，全解码一张就占十几 MB）
    static func presetThumbnail(_ name: String) -> UIImage? {
        if let img = cachedThumbnails[name] { return img }
        guard let url = Bundle.main.url(forResource: name, withExtension: "jpg"),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 360,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        else { return nil }
        let img = UIImage(cgImage: cg)
        cachedThumbnails[name] = img
        return img
    }

    private static var cachedPresetDark: [String: Bool] = [:]

    /// 预设图明暗：对缩略图跑与 custom 选图时同一套 16×16 采样，
    /// 算一次缓存；取不到图按深色兜底（与 sampledDark 同口径）
    static func presetDark(_ name: String) -> Bool {
        if let dark = cachedPresetDark[name] { return dark }
        let dark = presetThumbnail(name).map { sampleIsDark($0) } ?? true
        cachedPresetDark[name] = dark
        return dark
    }

    @discardableResult
    static func save(_ image: UIImage) -> Bool {
        let small = downscaled(image)
        guard let data = small.jpegData(compressionQuality: 0.85) else { return false }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            return false
        }
        UserDefaults.standard.set(sampleIsDark(small), forKey: darkKey)
        // 相册选图即把图源切回 custom（此前选过预设也以这次为准）
        UserDefaults.standard.set("custom", forKey: sourceKey)
        cachedImage = nil
        cachedModDate = nil
        return true
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        UserDefaults.standard.removeObject(forKey: darkKey)
        UserDefaults.standard.removeObject(forKey: sourceKey)
        cachedImage = nil
        cachedModDate = nil
    }

    /// 长边压到 1536 以内（全屏背景足够，再大只是白占内存与解码时间）
    private static func downscaled(_ image: UIImage, maxLongEdge: CGFloat = 1536) -> UIImage {
        let long = max(image.size.width, image.size.height)
        guard long > maxLongEdge else { return image }
        let scale = maxLongEdge / long
        let newSize = CGSize(width: image.size.width * scale,
                             height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    /// 亮度采样：整图缩进 16×16 像素格取平均亮度（与 BgPalette.isDark
    /// 同一 0.45 阈值、同一亮度公式）。平均值对方向不敏感，直接用
    /// cgImage 绘制即可，不必处理 imageOrientation。
    private static func sampleIsDark(_ image: UIImage) -> Bool {
        let side = 16
        guard let cg = image.cgImage else { return true }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side,
                                  bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return true }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var sum = 0.0
        var count = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            sum += 0.2126 * Double(pixels[i]) / 255
                 + 0.7152 * Double(pixels[i + 1]) / 255
                 + 0.0722 * Double(pixels[i + 2]) / 255
            count += 1
        }
        guard count > 0 else { return true }
        return (sum / Double(count)) < 0.45
    }
}

/// 车身颜色（官方艾瑞泽8高能版车漆，共 6 色：钻石银 / 珍珠白 / 石墨黑 / 晶钻灰 / 翡翠绿 / 玛瑙红）。
/// 模型的车漆为 multiply 染色，取值 ≈ 目标漆色。用户在「我的 → 外观」选择，存 app.paintChoice，默认钻石银。
enum PaintChoice: String, CaseIterable {
    case silver, pearlWhite, graphiteBlack, crystalGrey, emerald, agateRed

    var label: String {
        switch self {
        case .silver: return "钻石银"
        case .pearlWhite: return "珍珠白"
        case .graphiteBlack: return "石墨黑"
        case .crystalGrey: return "晶钻灰"
        case .emerald: return "翡翠绿"
        case .agateRed: return "玛瑙红"
        }
    }

    var hex: UInt32 {
        switch self {
        case .silver: return 0xB3BAC4
        case .pearlWhite: return 0xEDEDEB
        case .graphiteBlack: return 0x0F0F12
        case .crystalGrey: return 0x6B7078
        case .emerald: return 0x214C3D
        case .agateRed: return 0x730712
        }
    }

    var uiColor: UIColor { UIColor(hex: hex) }
    var color: Color { Color(uiColor: uiColor) }

    static var current: PaintChoice {
        PaintChoice(rawValue: UserDefaults.standard.string(forKey: "app.paintChoice") ?? "") ?? .silver
    }
}

/// 内饰颜色（v70 车模设置）：作用于座椅/内饰贴图材质的 multiply 染色。
/// multiply 只能压暗/染色：原色 = 白（不变）；浅色对深色座椅效果有限，深色效果明显。
enum InteriorTint: String, CaseIterable {
    case original, cream, wine, brown, obsidian

    var label: String {
        switch self {
        case .original: return "原色"
        case .cream: return "米白"
        case .wine: return "酒红"
        case .brown: return "深棕"
        case .obsidian: return "曜黑"
        }
    }

    var hex: UInt32 {
        switch self {
        case .original: return 0xFFFFFF
        case .cream: return 0xE7DCC4
        case .wine: return 0x7E2434
        case .brown: return 0x6B4429
        case .obsidian: return 0x35353C
        }
    }

    var uiColor: UIColor { UIColor(hex: hex) }
    var color: Color { Color(uiColor: uiColor) }
}

/// 氛围灯颜色（v70 车模设置）：作用于内饰硬饰板材质（Interior_Map_1）的 emission。
/// off = 不发光；uiColor 是设置页色圈的显示色（关显示深灰圈），发光色走 emissionColor。
enum AmbientColor: String, CaseIterable {
    case off, iceBlue, violet, red, orange, cyan, pink

    var label: String {
        switch self {
        case .off: return "关"
        case .iceBlue: return "冰蓝"
        case .violet: return "紫罗兰"
        case .red: return "红"
        case .orange: return "橙"
        case .cyan: return "青"
        case .pink: return "粉"
        }
    }

    var hex: UInt32 {
        switch self {
        case .off: return 0x2A2C30
        case .iceBlue: return 0x7FD4FF
        case .violet: return 0x9B7BFF
        case .red: return 0xFF3B30
        case .orange: return 0xFF9500
        case .cyan: return 0x2EE6D6
        case .pink: return 0xFF7BAC
        }
    }

    var uiColor: UIColor { UIColor(hex: hex) }
    var color: Color { Color(uiColor: uiColor) }

    /// 实际发光色；关 = nil（emission.intensity 归零）
    var emissionColor: UIColor? { self == .off ? nil : UIColor(hex: hex) }
}

/// 轮毂颜色（v70 车模设置）：作用于轮毂金属件（hub_metal / hub_black_metal）的 diffuse。
enum RimColor: String, CaseIterable {
    case silver, gunmetal, obsidian

    var label: String {
        switch self {
        case .silver: return "亮银"
        case .gunmetal: return "枪灰"
        case .obsidian: return "曜黑"
        }
    }

    var hex: UInt32 {
        switch self {
        case .silver: return 0xCCD1DB
        case .gunmetal: return 0x4C5158
        case .obsidian: return 0x17181A
        }
    }

    var uiColor: UIColor { UIColor(hex: hex) }
    var color: Color { Color(uiColor: uiColor) }
}

/// 卡钳颜色（v70 车模设置）：作用于刹车卡钳材质（breaks，带贴图）的 multiply 染色，原色 = 白（不变）。
enum CaliperColor: String, CaseIterable {
    case original, red, yellow, blue

    var label: String {
        switch self {
        case .original: return "原色"
        case .red: return "红"
        case .yellow: return "黄"
        case .blue: return "蓝"
        }
    }

    var hex: UInt32 {
        switch self {
        case .original: return 0xFFFFFF
        case .red: return 0xE62E24
        case .yellow: return 0xFFC400
        case .blue: return 0x1E6BFF
        }
    }

    var uiColor: UIColor { UIColor(hex: hex) }
    var color: Color { Color(uiColor: uiColor) }
}

struct AppBackground: View {
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.white.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    @AppStorage("app.stageTheme") private var stageTheme = StageTheme.flat.rawValue
    /// 设置页每次存/清背景图后 +1，逼本视图重估值（图片文件本身不在
    /// AppStorage 里，靠这个版本号感知变化；CustomBackground 内部另有
    /// 按修改时间的解码缓存，不会每次都读盘）
    @AppStorage("app.bgImageVersion") private var bgImageVersion = 0

    var body: some View {
        // v84：自定义图片模式且图片在位 → 照片全屏铺满当背景（3D 场景那侧
        // 同步转透明，图直接当展台，见 CarShowcase 的 applyBackground）；
        // 其余情形回落纯平色——任何渐变都会与 3D 场景的平色背景在展示区
        // 边缘露馅，一体化优先
        if StageTheme(rawValue: stageTheme) == .image,
           let img = CustomBackground.currentImage() {
            // v86 结构性修复（Lu 实测：图片模式接缝 + 标题顶进状态栏，
            // 纯色模式正常）：旧写法 Image.resizable().scaledToFill() 不带
            // frame——scaledToFill 的布局尺寸是把原图等比放大到「填满」
            // 提议 rect 的尺寸，预设原图 1008×2240（UIImage scale 1，
            // 点数 = 像素数）提议约 430×932 时布局尺寸约 430×955，比
            // 屏幕还高。RootView 的 ZStack 按最大子视图定尺寸，整棵首页
            // 被撑进过高 frame 里布局：标题被顶进状态栏与时间重叠、图片
            // 的居中裁切基准也偏离屏幕（比例乱/接缝）。改 GeometryReader
            // 按 proxy 尺寸（= 屏幕）给图片定死 frame + clipped：
            // GeometryReader 只接受提议尺寸、从不反向撑大父级，图片恰好
            // 画一次、frame 严格等于屏幕，与纯色分支的 Color 行为一致，
            // 两模式下标题/状态卡/坞的位置逐像素相同
            GeometryReader { proxy in
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            }
            .ignoresSafeArea()
        } else {
            BgPalette.color(choice: bgChoice, customHex: bgCustomHex)
                .ignoresSafeArea()
        }
    }
}

/// 车门锁状态文本（A 线 condition 的 doorLock：0 = 已锁 / 1 = 未锁）
@MainActor
func doorLockText(_ store: AppStore) -> String {
    switch store.condStr("doorLock") {
    case "0": return "已锁"
    case "1": return "未锁"
    default: return "-"
    }
}

/// 空调状态文本（官方 SDK 枚举 LdkAirState：0 = on / 1 = off / 0xFF = invalid——与直觉相反，
/// 以官方枚举为准；此前按 0=关显示，整体反了，Lu 锁车时仍显示已开启即此故）
@MainActor
func airConditionText(_ store: AppStore) -> String {
    switch store.condStr("airState") {
    case "0": return "已开启"
    case "1": return "已关闭"
    default: return "-"
    }
}

/// 车窗状态文本（官方 LdkWindowState：1 = 通风 / 2 = 关闭 / 3 = 打开 / 5 = 关闭中 / 6 = 打开中）
func windowStateText(_ v: String) -> String {
    switch v {
    case "2": return "关闭"
    case "1": return "通风"
    case "3": return "打开"
    case "5": return "关闭中"
    case "6": return "打开中"
    default: return "-"
    }
}

/// 天窗状态文本：优先 sunroofOperateState（官方 LdkSunroofOperateState：1/8 = 翘起 / 2 = 关闭 / 6 = 打开），
/// 缺失时回落 sunroofState（同平台字典：0/1/0xFF = 关闭、12 = 翘起、其余开度码 = 打开）
@MainActor
func sunroofText(_ store: AppStore) -> String {
    switch store.condStr("sunroofOperateState") {
    case "1", "8": return "翘起"
    case "2": return "关闭"
    case "6": return "打开"
    default: break
    }
    switch store.condStr("sunroofState") {
    case "0", "1", "255", "0xFF": return "关闭"
    case "12": return "翘起"
    case "-": return "-"
    default: return "打开"
    }
}

/// 入场动画：轻微上移 + 淡入，按 index 交错
struct Entrance: ViewModifier {
    let index: Int
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .onAppear {
                // v48 提速：入场动画从 0.5s/每级 0.06 延迟收紧到 0.32s/0.035——
                // 旧参数下按钮在位移动画中跟手偏移，点不准也显得反应慢
                withAnimation(.easeOut(duration: 0.32).delay(Double(index) * 0.035)) {
                    shown = true
                }
            }
    }
}

extension View {
    func entrance(_ index: Int) -> some View {
        modifier(Entrance(index: index))
    }
}

/// 按压反馈：轻微缩放 + 亮度变化（对齐规格「点击按钮轻微缩放、亮度变化」）
struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? 0.18 : 0)
            .animation(.spring(response: 0.28, dampingFraction: 0.75), value: configuration.isPressed)
            .sensoryFeedback(trigger: configuration.isPressed) { _, pressed in
                // 全 App 按钮/选项统一点击反馈：按下瞬间轻震一次（Lu v44）
                pressed ? .impact(flexibility: .solid, intensity: 0.5) : nil
            }
    }
}

/// 在线状态呼吸点
struct BreathingDot: View {
    let active: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .fill((active ? Color.mint : Color.dimText).opacity(pulse ? 0.0 : 0.35))
                .frame(width: 15, height: 15)
                .scaleEffect(pulse ? 1.5 : 0.7)
            Circle()
                .fill(active ? Color.mint : Color.dimText)
                .frame(width: 7, height: 7)
        }
        .onAppear {
            guard active else { return }
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}

/// 只读状态行（发丝线分隔的扁平列表用）
struct StatusRow: View {
    let label: String
    let value: String
    var valueColor: Color = .titanium

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(size: 15))
                .foregroundStyle(Color.softWhite)
            Spacer(minLength: 16)
            Text(value)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 13)
    }
}

/// 数字滚动动画文本（续航 / 油量 / 里程等数值变化时滚动，≤0.6s，克制）
struct RollingNumber: View {
    let text: String

    var body: some View {
        Text(text)
            .contentTransition(.numericText())
            .animation(.easeOut(duration: 0.6), value: text)
    }
}

/// 液态玻璃圆形图标按钮（Lu v48）：iOS 26 原生 glassEffect 玻璃圆盘 + 44pt 命中区。
/// 治图标键老点不准：旧齿轮只有 38pt、返回 chevron 贴在 40pt 框左缘，点空还会穿透到
/// 下面的 3D 视图（误触俯视切换）；玻璃盘本身是明确的视觉靶心，外圈 44pt 全可点。
struct GlassIconButton: View {
    let systemName: String
    var iconSize: CGFloat = 16
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(Color.softWhite)
                .frame(width: 40, height: 40)
                .glassEffect(.regular.interactive(), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// 车辆最后上线时间（状态快照 time 字段 = 车最后一次上报的时间）：
/// 一行小字、居中，放在子页顶部（Lu 定：车辆位置页与行程记录页都要）
struct LastOnlineBar: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.titanium)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    private var text: String {
        let raw = store.condStr("time")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let d = f.date(from: raw) {
            let g = DateFormatter()
            g.locale = Locale(identifier: "zh_CN")
            g.dateFormat = "M月d日 HH:mm"
            return "最后上线 " + g.string(from: d)
        }
        return (raw.isEmpty || raw == "-") ? "最后上线 暂无数据" : "最后上线 \(raw)"
    }
}

/// 子页页眉：左返回（液态玻璃圆钮，v48）+ 居中标题（仿视频子页感）
struct SubPageHeader: View {
    let title: String
    let onBack: () -> Void

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            HStack {
                GlassIconButton(systemName: "chevron.left", action: onBack)
                Spacer()
            }
        }
        .padding(.horizontal, Space.pagePad - 4)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }
}

/// 执行反馈行（A 线 doorPhase 与 B 线 phase 共用呈现）
struct PhaseFeedbackLine: View {
    enum Kind { case running, success, failed, note }
    let kind: Kind
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            switch kind {
            case .running:
                ProgressView().tint(Color.titanium)
            case .success:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.mint)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.redSoft)
            case .note:
                EmptyView()
            }
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(kind == .success ? Color.mint : kind == .failed ? Color.redSoft : Color.dimText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .transition(.opacity)
    }
}
