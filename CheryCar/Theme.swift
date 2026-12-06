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
    // 模块表面（v203 全局微透，Lu 定）：全 App 的模块卡片 / 控制
    // 按钮 / 设置行 / 行程卡都以本令牌作底，统一带 0.84 不透明
    // 度——浮在 3D 场景上的模块透出一点场景、平面页上与底色轻
    // 微融合出磨砂感；只动这一个令牌，各视图不另写数值，保证
    // 程度一致、文字对比不受影响（底色本身仍是原来的 tile 色）
    static var tile: Color { darkBg ? Color(hex: 0x2A2A2E, alpha: 0.84) : Color(hex: 0xE9E9EC, alpha: 0.84) } // 底衬元素（PIN 输入框等）
    static var softWhite: Color { darkBg ? Color(hex: 0xF2F2F4) : Color(hex: 0x17181A) } // 主文字 / 主按钮
    static var titanium: Color { darkBg ? Color(hex: 0xC9C9CE) : Color(hex: 0x3F4045) }  // 次级文字 / 图标
    static var dimText: Color { darkBg ? Color(hex: 0x9A9AA0) : Color(hex: 0x55565A) }   // 辅助文字
    static let mint = Color(hex: 0x1E9E5A)      // 在线 / 成功
    static var amberSoft: Color { darkBg ? Color(hex: 0xE0A83E) : Color(hex: 0xB07E2E) } // 警告
    static let redSoft = Color(hex: 0xC04436)   // 失败 / 危险
    static var hairline: Color { darkBg ? Color.white.opacity(0.14) : Color.black.opacity(0.12) } // 发丝线
}

/// 车型全称显示：接口 车型名字段 只给「艾瑞泽8 2.0T」，缺系列名；
/// Lu 的车是高能版，显示层补全为「艾瑞泽8高能版2.0T」（仅展示，不动接口数据）。
func fullModelName(_ raw: String) -> String {
    raw == "艾瑞泽8 2.0T" ? "艾瑞泽8高能版2.0T" : raw
}

/// 展示车名统一出口（v118）：设置里的「自定义车名」（app.customCarName）
/// 非空 → 全 App 显示自定义名；留空 → 车辆真实车名（接口 carName，
/// 经 fullModelName 补全）；真实名也缺 → 兜底全称。首页车名模块 /
/// 详情页页头 / 小组件快照三处都走这里，别各写各的。与「驾驶员名」
///（app.driverName）是两回事，别混。
enum CarNameDisplay {
    static func resolve(custom: String, real: String?) -> String {
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let real, !real.isEmpty { return fullModelName(real) }
        return "艾瑞泽8高能版2.0T"
    }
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
            return UIColor(hexString: customHex) ?? BgChoice.graphite.uiColor
        }
        return (BgChoice(rawValue: choice) ?? .graphite).uiColor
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
    /// v87：图片主题已整套移除，恒按当前纯色亮度判定（v83 及以前口径）。
    static var isDarkCurrent: Bool {
        isDark(choice: UserDefaults.standard.string(forKey: "app.bgChoice") ?? BgChoice.graphite.rawValue,
               customHex: UserDefaults.standard.string(forKey: "app.bgCustomHex") ?? "#8FB8DD")
    }

    /// 当前所选背景色（原样）
    static var currentColor: Color {
        color(choice: UserDefaults.standard.string(forKey: "app.bgChoice") ?? BgChoice.graphite.rawValue,
              customHex: UserDefaults.standard.string(forKey: "app.bgCustomHex") ?? "#8FB8DD")
    }
}

/// 车身颜色（官方艾瑞泽8高能版车漆，共 6 色：钻石银 / 珍珠白 / 石墨黑 / 晶钻灰 / 翡翠绿 / 玛瑙红）。
/// 模型的车漆为 multiply 染色，取值 ≈ 目标漆色。v220 起选择按展示车型分开管理
///（CarPaintPalette，本枚举退为各种型色表的种子 + 旧全局键 app.paintChoice 的
/// 迁移来源）；current 读的仍是旧全局键，仅供 CarPaintPalette 迁移命中用。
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
        case .pearlWhite: return 0xFAFAF8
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
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.graphite.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"

    var body: some View {
        // v87：图片主题整套移除，恒纯平色——任何渐变都会与 3D 场景的
        // 平色背景在展示区边缘露馅，一体化优先
        BgPalette.color(choice: bgChoice, customHex: bgCustomHex)
            .ignoresSafeArea()
    }
}

/// 车门锁状态文本（A 线 condition 的 车锁状态字段：0 = 已锁 / 1 = 未锁）
@MainActor
func doorLockText(_ store: AppStore) -> String {
    switch store.condStr(K.doorLock) {
    case "0": return "已锁"
    case "1": return "未锁"
    default: return "-"
    }
}

/// 空调状态文本（官方 SDK 枚举 官方空调状态枚举：0 = on / 1 = off / 0xFF = invalid——与直觉相反，
/// 以官方枚举为准；此前按 0=关显示，整体反了，Lu 锁车时仍显示已开启即此故）
@MainActor
func airConditionText(_ store: AppStore) -> String {
    switch store.condStr(K.airState) {
    case "0": return "已开启"
    case "1": return "已关闭"
    default: return "-"
    }
}

/// 车窗状态文本（官方 官方车窗状态枚举：1 = 通风 / 2 = 关闭 / 3 = 打开 / 5 = 关闭中 / 6 = 打开中）
func windowStateText(_ v: String) -> String {
    // v171：改走 AppStore.windowPose 跨车型统一判定（开度码
    // 10…15、通风 9 等异值此前一律落「-」、详情页整窗消失）
    switch AppStore.windowPose(v) {
    case .closed: return "关闭"
    case .ventilating: return "通风"
    case .opened: return "打开"
    case .moving: return v == "5" ? "关闭中" : "打开中"
    case .unknown: return "-"
    }
}

/// 天窗状态文本（v171：改走 AppStore.sunroofPose 统一判定，与首页
/// 按钮切换同源——此前本文案与按钮各用一套枚举，跨车型互相矛盾）
@MainActor
func sunroofText(_ store: AppStore) -> String {
    switch store.sunroofPose {
    case .closed: return "关闭"
    case .tilted: return "翘起"
    case .opened: return "打开"
    case .unknown: return "-"
    }
}

/// 入场动画：轻微上移 + 淡入，按 index 交错
struct Entrance: ViewModifier {
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 6)
            .onAppear {
                // v48 提速：入场动画从 0.5s/每级 0.06 延迟收紧到 0.32s/0.035——
                // 旧参数下按钮在位移动画中跟手偏移，点不准也显得反应慢
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22).delay(Double(min(index, 4)) * 0.025)) {
                    shown = true
                }
            }
    }
}

extension View {
    func entrance(_ index: Int) -> some View {
        modifier(Entrance(index: index))
    }

    /// Content surfaces use one blur layer, not a stack of native glass effects.
    func frostedPanel<S: InsettableShape>(in shape: S) -> some View {
        modifier(FrostedPanel(shape: shape))
    }

    func frostedPanel(radius: CGFloat) -> some View {
        frostedPanel(in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private struct FrostedPanel<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            content.glassEffect(.regular.tint(Color.tile.opacity(0.55)), in: shape)
        } else {
            content.background {
                if reduceTransparency {
                    shape.fill(Color.bg1)
                } else {
                    shape.fill(.thinMaterial)
                        .overlay { shape.fill(Color.tile.opacity(0.76)) }
                }
            }
            .overlay {
                shape.strokeBorder(Color.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// 按压反馈：轻微缩放 + 亮度变化（对齐规格「点击按钮轻微缩放、亮度变化」）
struct PressableButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var scale: CGFloat = 0.96
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .brightness(configuration.isPressed ? 0.18 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isPressed)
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
/// 玻璃圆盘（v167 降版适配）：iOS 26 用原生液态玻璃，
/// 以下系统回退 ultraThinMaterial 圆盘（视觉接近、命中区不变）
private struct GlassDisc: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.frostedPanel(in: Circle())
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content.background(.ultraThinMaterial, in: Circle())
        }
    }
}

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
                .modifier(GlassDisc())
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
        let raw = store.condStr(K.time)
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

/// 油箱容积与升数换算（v149，Lu 定）：Lu 的车（2024 款艾瑞泽 8
/// 高能版 2.0T 御+）油箱 55L（多参数源一致）。升数 = 油量% × 55，
/// 一位小数直接显示（如「38% · 20.9L」，Lu 12:59 定不带「约」）。
/// 这是 App 侧的唯一常量来源；组件扩展 CheryCarWidgets.swift 内
/// 有一份镜像常量，改值须两处同步。
enum FuelTank {
    static let capacityLiters: Double = 55
    static func litersText(percent: Double) -> String {
        String(format: "%.1fL", percent * capacityLiters / 100)
    }
}
