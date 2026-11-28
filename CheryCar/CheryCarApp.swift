import SwiftUI

@main
struct CheryCarApp: App {
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 后台刷新（v83）：BGTaskScheduler 处理器必须在启动完成前注册
        BackgroundRefresh.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { _, phase in
                    // 每次进后台排下一次后台刷新（v83；任务被唤醒时也会
                    // 在处理开头先排下一次，链条双保险）
                    if phase == .background { BackgroundRefresh.schedule() }
                }
        }
    }
}

/// 开场驶入触发：启动动画结束（自动播完或点按跳过）后广播，首页车模据此从右侧驶入。
/// SplashState.done 供晚创建的首页（如先登录后进首页）直接查询，不必等广播。
enum SplashState {
    static var done = false
    /// 驶入动画本次启动是否已播过（Lu v51 规则：只有冷启动才从右侧开出来；
    /// 返回首页、退出重登等场景首页重建时都不再重播，车直接在原位自转）
    static var introPlayedThisLaunch = false
}

extension Notification.Name {
    static let cherySplashDone = Notification.Name("cherySplashDone")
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
            // v89：启动动画只留徽标段（字标段已删），自动结束点随之提前到 3.4s
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) {
                withAnimation(.easeInOut(duration: 0.7)) { splash = false }
            }
        }
        .onChange(of: splash) { _, newValue in
            if !newValue {
                SplashState.done = true
                NotificationCenter.default.post(name: .cherySplashDone, object: nil)
            }
        }
    }
}

/// 启动动画（v33 官方素材；v37 慢节奏高级版：Lu 评 2.7 秒版「太快、没有高级感」）。
/// v89（Lu 定）：只留徽标段——柔光先起 → 奇瑞标志缓缓浮现（1.3 秒）→ 流光
/// 扫过 → 停留后整页淡出（RootView 3.4s 触发 + 0.7s 淡出）；ARRIZO 8 字标
/// 段整段删除、素材一并出包。扫光按 Lu 要求加强可见度（更亮、更宽、更实），
/// 扫过速度保持 v37 口径不变。点按可跳过（RootView 处理）。
struct SplashView: View {
    @State private var glowIn = false
    @State private var logoIn = false
    @State private var logoSheenX: CGFloat = -260

    private let emblem = SplashView.asset("CheryEmblem")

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

            // 呼吸柔光：标志背后一团极淡的钛色光晕，缓缓亮起
            Circle()
                .fill(RadialGradient(colors: [Color.titanium.opacity(0.20), .clear],
                                     center: .center, startRadius: 10, endRadius: 190))
                .frame(width: 380, height: 380)
                .blur(radius: 24)
                .opacity(glowIn ? 1 : 0)
                .scaleEffect(glowIn ? 1.05 : 0.85)

            // 奇瑞标志（官方图：徽标 + CHERY 字标）——v89 起启动动画只有这一段
            if let emblem {
                brandImage(emblem, width: 248)
                    .foregroundStyle(metal)
                    .overlay { sheen(img: emblem, width: 248, x: logoSheenX) }
                    .opacity(logoIn ? 1 : 0)
                    .scaleEffect(logoIn ? 1 : 0.92)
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

    /// 一道光横扫过标志本体（以标志自身 alpha 为 mask，光只落在笔画上）。
    /// v89 加强可见度（Lu 实测旧版太弱看不到）：峰值不透明度 0.55 → 1.0、
    /// 光带宽 110 → 150、模糊 10 → 5（边缘更实、对比更强）；
    /// 扫过速度按 Lu 修正口径保持不变（1.6s 起扫、1.2s 扫完、行程 ±260）。
    private func sheen(img: UIImage, width: CGFloat, x: CGFloat) -> some View {
        Rectangle()
            .fill(LinearGradient(colors: [.clear, .white, .clear],
                                 startPoint: .leading, endPoint: .trailing))
            .frame(width: 150)
            .blur(radius: 5)
            .offset(x: x)
            .mask(brandImage(img, width: width))
    }

    private func run() {
        // 时间轴（v89 只留徽标段）：柔光 1.6s 亮起 → 标志 1.3s 浮现 →
        // 1.2s 流光扫过（速度不变）→ 停留至 3.4s 由 RootView 整页淡出
        withAnimation(.easeInOut(duration: 1.6)) { glowIn = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            withAnimation(.easeInOut(duration: 1.3)) { logoIn = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            withAnimation(.easeInOut(duration: 1.2)) { logoSheenX = 260 }
        }
    }
}
