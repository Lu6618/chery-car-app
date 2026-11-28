import SwiftUI

@main
struct CheryCarApp: App {
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @State private var splash = true

    var body: some View {
        ZStack {
            AppBackground()
            if store.session == nil {
                LoginView()
                    .transition(.opacity)
            } else {
                MainShellView()
                    .transition(.opacity)
            }
            if splash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(1)
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.35)) { splash = false }
                    }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: store.session == nil)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.7) {
                withAnimation(.easeInOut(duration: 0.45)) { splash = false }
            }
        }
    }
}

/// 启动动画（v31，Lu 要求：高级感 + 特效）：奇瑞标志以金属描边「画」出来 → 一道流光
/// 扫过标志 → 标志虚化消散 → 英文 ARRIZO 8 逐字浮现、字距收拢 → 流光再扫过字面。
/// 全程约 2.7 秒后淡出进主界面（点按可跳过，RootView 处理）。
struct SplashView: View {
    @State private var trim: CGFloat = 0
    @State private var logoIn = false
    @State private var logoSheenX: CGFloat = -180
    @State private var logoGone = false
    @State private var lettersIn = false
    @State private var spacing: CGFloat = 22
    @State private var textSheenX: CGFloat = -200

    private let letters = Array("ARRIZO 8")
    private let metallic = LinearGradient(
        colors: [Color(white: 0.85), Color(white: 0.48), Color(white: 0.92), Color(white: 0.55)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    var body: some View {
        ZStack {
            AppBackground()

            // 阶段一：奇瑞标志（金属描边绘出 + 流光）
            CheryEmblemShape()
                .trim(from: 0, to: trim)
                .stroke(metallic, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                .frame(width: 150, height: 102)
                .overlay {
                    Rectangle()
                        .fill(LinearGradient(colors: [.clear, .white.opacity(0.9), .clear],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: 70)
                        .blur(radius: 5)
                        .offset(x: logoSheenX)
                        .mask(
                            CheryEmblemShape()
                                .stroke(Color.white, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                                .frame(width: 150, height: 102)
                        )
                }
                .opacity(logoIn ? (logoGone ? 0 : 1) : 0)
                .scaleEffect(logoGone ? 0.82 : (logoIn ? 1 : 0.92))
                .blur(radius: logoGone ? 10 : 0)

            // 阶段二：ARRIZO 8（逐字浮现 + 字距收拢 + 流光扫字）
            VStack(spacing: 14) {
                word
                    .overlay {
                        Rectangle()
                            .fill(LinearGradient(colors: [.clear, .white.opacity(0.85), .clear],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: 90)
                            .blur(radius: 6)
                            .offset(x: textSheenX)
                            .mask(word)
                    }
                Capsule()
                    .fill(Color.titanium)
                    .frame(width: lettersIn ? 120 : 0, height: 2)
                    .opacity(lettersIn ? 1 : 0)
            }
            .opacity(logoGone ? 1 : 0)
        }
        .onAppear(perform: run)
    }

    private var word: some View {
        HStack(spacing: spacing) {
            ForEach(Array(letters.enumerated()), id: \.offset) { i, ch in
                Text(String(ch))
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .opacity(lettersIn ? 1 : 0)
                    .offset(y: lettersIn ? 0 : 10)
                    .animation(.easeOut(duration: 0.35).delay(Double(i) * 0.045), value: lettersIn)
            }
        }
    }

    private func run() {
        withAnimation(.easeInOut(duration: 0.85)) {
            trim = 1
            logoIn = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            withAnimation(.easeInOut(duration: 0.5)) { logoSheenX = 180 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35) {
            withAnimation(.easeInOut(duration: 0.5)) { logoGone = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            lettersIn = true
            withAnimation(.easeOut(duration: 0.7)) { spacing = 7 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.05) {
            withAnimation(.easeInOut(duration: 0.55)) { textSheenX = 200 }
        }
    }
}

/// 奇瑞标志轮廓：椭圆 + 内嵌「A」形（Λ + 横杠），单条路径以便 trim 描边动画依次画出。
struct CheryEmblemShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width, h = rect.height
        // 椭圆外圈
        p.addEllipse(in: CGRect(x: rect.minX + w * 0.03, y: rect.minY + h * 0.06,
                                width: w * 0.94, height: h * 0.88))
        // 内嵌 A：两腿从顶部中央向两侧下方展开
        p.move(to: CGPoint(x: rect.minX + w * 0.20, y: rect.minY + h * 0.76))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.50, y: rect.minY + h * 0.20))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.80, y: rect.minY + h * 0.76))
        // A 的横杠
        p.move(to: CGPoint(x: rect.minX + w * 0.345, y: rect.minY + h * 0.565))
        p.addLine(to: CGPoint(x: rect.minX + w * 0.655, y: rect.minY + h * 0.565))
        return p
    }
}
