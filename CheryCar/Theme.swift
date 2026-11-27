import SwiftUI

/// 设计 Token —— B+D 融合：未来科技豪华 + iOS 26 Liquid Glass
/// 深空黑底 / 冰川蓝强调 / 钛银与柔和白文字；禁止高饱和霓虹与蓝紫渐变。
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

    static let bg0 = Color(hex: 0x080A0E)       // 深空黑
    static let bg1 = Color(hex: 0x11151C)       // 石墨黑
    static let bg2 = Color(hex: 0x171E28)       // 深灰蓝
    static let glacier = Color(hex: 0x73CFFF)   // 冰川蓝（强调）
    static let titanium = Color(hex: 0xC8D0DA)  // 钛金银
    static let softWhite = Color(hex: 0xF5F7FA) // 柔和白
    static let mint = Color(hex: 0x6FE3B4)      // 在线：高级薄荷绿
    static let amberSoft = Color(hex: 0xE8B86D) // 警告：柔和琥珀
    static let redSoft = Color(hex: 0xD96A5F)   // 危险：克制红
    static let dimText = Color(hex: 0x8A94A3)   // 辅助文字
    static let tile = Color(hex: 0x141920)      // v2 扁平 tile 底色（不用玻璃模糊做卡片）
    static let hairline = Color.white.opacity(0.06) // 发丝线
}

enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 16
    static let l: CGFloat = 24
    static let xl: CGFloat = 32
    static let cardRadius: CGFloat = 24
    static let smallRadius: CGFloat = 16
    static let tabBarHeight: CGFloat = 86
}

/// 全局背景：深空黑 + 顶部极克制的冰川蓝环境光
struct AppBackground: View {
    var body: some View {
        ZStack {
            Color.bg0
            RadialGradient(
                colors: [Color.glacier.opacity(0.10), Color.glacier.opacity(0.0)],
                center: .init(x: 0.5, y: 0.02),
                startRadius: 20, endRadius: 420
            )
            LinearGradient(
                colors: [Color.clear, Color.bg1.opacity(0.55)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}

/// Liquid Glass 卡片：玻璃材质 + 细腻边缘高光
struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = Space.cardRadius
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.20), .white.opacity(0.03), .white.opacity(0.10)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
    }
}

/// v2 扁平卡片：纯色 tile 底 + 大圆角，无模糊、无描边渐变（官方气质的克制做法）
struct FlatCard<Content: View>: View {
    var cornerRadius: CGFloat = 20
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.tile, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// 入场动画：轻微上移 + 淡入，按 index 交错
struct Entrance: ViewModifier {
    let index: Int
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 16)
            .onAppear {
                withAnimation(.easeOut(duration: 0.55).delay(Double(index) * 0.07)) {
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

/// 按压缩放反馈
struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.965
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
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
                .frame(width: 16, height: 16)
                .scaleEffect(pulse ? 1.5 : 0.7)
            Circle()
                .fill(active ? Color.mint : Color.dimText)
                .frame(width: 8, height: 8)
        }
        .onAppear {
            guard active else { return }
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}

/// 状态小标题
struct CardLabel: View {
    let text: String
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.glacier)
            }
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.dimText)
                .tracking(1.2)
        }
    }
}

/// 只读状态行（控制页 / 我的页共用）
struct StatusRow: View {
    let label: String
    let value: String
    var valueColor: Color = .titanium

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 15))
                .foregroundStyle(Color.softWhite)
            Spacer()
            Text(value)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(valueColor)
        }
        .padding(.vertical, 13)
    }
}
