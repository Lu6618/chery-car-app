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

/// 启动动画（v33）：用 Lu 提供的官方标志素材（黑稿转 alpha 的 PNG，模板渲染套金属渐变）。
/// 奇瑞标志渐入 + 流光扫过 → 虚化消散 → ARRIZO 8 官方字标浮现 + 流光扫字。
/// 全程约 2.7 秒后淡出进主界面（点按可跳过，RootView 处理）。
struct SplashView: View {
    @State private var logoIn = false
    @State private var logoSheenX: CGFloat = -230
    @State private var logoGone = false
    @State private var wordIn = false
    @State private var wordSheenX: CGFloat = -280

    private let emblem = SplashView.asset("CheryEmblem")
    private let wordmark = SplashView.asset("Arrizo8Wordmark")

    /// 包内官方标志素材（与 TextureMapAtlas 同样从 bundle 根目录按文件名加载）
    private static func asset(_ name: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    /// 金属渐变：随背景明暗自适应（深底呈银、浅底呈深灰），两个主题下都是金属字面
    private var metal: LinearGradient {
        LinearGradient(colors: [Color.softWhite, Color.titanium, Color.softWhite, Color.dimText],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        ZStack {
            AppBackground()

            // 阶段一：奇瑞标志（官方图：徽标 + CHERY 字标）
            if let emblem {
                brandImage(emblem, width: 248)
                    .foregroundStyle(metal)
                    .overlay { sheen(img: emblem, width: 248, x: logoSheenX) }
                    .opacity(logoIn ? (logoGone ? 0 : 1) : 0)
                    .scaleEffect(logoGone ? 0.86 : (logoIn ? 1 : 0.94))
                    .blur(radius: logoGone ? 10 : 0)
            }

            // 阶段二：ARRIZO 8 官方字标（自带倒影）
            if let wordmark {
                brandImage(wordmark, width: 302)
                    .foregroundStyle(metal)
                    .overlay { sheen(img: wordmark, width: 302, x: wordSheenX) }
                    .opacity(wordIn ? 1 : 0)
                    .scaleEffect(wordIn ? 1 : 1.04)
                    .offset(y: wordIn ? 0 : 8)
            }
        }
        .onAppear(perform: run)
    }

    private func brandImage(_ img: UIImage, width: CGFloat) -> some View {
        Image(uiImage: img)
            .renderingMode(.template)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: width)
    }

    /// 一道柔光横扫过标志本体（以标志自身 alpha 为 mask，光只落在笔画上）
    private func sheen(img: UIImage, width: CGFloat, x: CGFloat) -> some View {
        Rectangle()
            .fill(LinearGradient(colors: [.clear, .white.opacity(0.85), .clear],
                                 startPoint: .leading, endPoint: .trailing))
            .frame(width: 80)
            .blur(radius: 6)
            .offset(x: x)
            .mask(brandImage(img, width: width))
    }

    private func run() {
        withAnimation(.easeOut(duration: 0.7)) { logoIn = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
            withAnimation(.easeInOut(duration: 0.55)) { logoSheenX = 230 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
            withAnimation(.easeInOut(duration: 0.5)) { logoGone = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation(.easeOut(duration: 0.6)) { wordIn = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation(.easeInOut(duration: 0.55)) { wordSheenX = 280 }
        }
    }
}
