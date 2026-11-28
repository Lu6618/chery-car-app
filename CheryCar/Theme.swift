import SwiftUI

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

    // v13 白色主题：纯白背景，3D 场景同为纯白且去掉地面/投影，一体化。
    static let bg0 = Color(hex: 0xFFFFFF)       // 纯白主背景（与模型背景同色）
    static let bg1 = Color(hex: 0xF2F2F4)       // sheet / 输入区底
    static let tile = Color(hex: 0xE9E9EC)      // 极少数需要底衬的元素（PIN 输入框等）
    static let softWhite = Color(hex: 0x17181A) // 主文字 / 主按钮（深近黑）
    static let titanium = Color(hex: 0x3F4045)  // 次级文字 / 图标
    static let dimText = Color(hex: 0x55565A)   // 辅助文字
    static let mint = Color(hex: 0x1E9E5A)      // 在线 / 成功
    static let amberSoft = Color(hex: 0xB07E2E) // 警告
    static let redSoft = Color(hex: 0xC04436)   // 失败 / 危险
    static let hairline = Color.black.opacity(0.12) // 发丝线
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
/// 背景颜色（用户可在「我的 → 外观」自定义）：全部为浅色系，保证深色文字在任何一档都可读。
/// 页面背景与 3D 场景背景共用同一选择，改色即两处同步。
enum BgChoice: String, CaseIterable {
    case white, grey, beige, mist, sage

    var label: String {
        switch self {
        case .white: return "纯白"
        case .grey: return "浅灰"
        case .beige: return "米白"
        case .mist: return "雾蓝"
        case .sage: return "青瓷"
        }
    }

    var uiColor: UIColor {
        switch self {
        case .white: return .white
        case .grey: return UIColor(red: 0.702, green: 0.682, blue: 0.659, alpha: 1)
        case .beige: return UIColor(red: 0.961, green: 0.941, blue: 0.898, alpha: 1)
        case .mist: return UIColor(red: 0.898, green: 0.925, blue: 0.949, alpha: 1)
        case .sage: return UIColor(red: 0.902, green: 0.937, blue: 0.894, alpha: 1)
        }
    }

    var color: Color { Color(uiColor: uiColor) }
}

struct AppBackground: View {
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.white.rawValue

    var body: some View {
        // 纯平色：任何渐变都会与 3D 场景的平色背景在展示区边缘露馅，一体化优先
        (BgChoice(rawValue: bgChoice) ?? .white).color
            .ignoresSafeArea()
    }
}

/// 入场动画：轻微上移 + 淡入，按 index 交错
struct Entrance: ViewModifier {
    let index: Int
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .onAppear {
                withAnimation(.easeOut(duration: 0.5).delay(Double(index) * 0.06)) {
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

/// 子页页眉：左返回 chevron + 居中标题（仿视频子页感）
struct SubPageHeader: View {
    let title: String
    let onBack: () -> Void

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            HStack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                        .frame(width: 40, height: 40, alignment: .leading)
                }
                .buttonStyle(PressableButtonStyle())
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
