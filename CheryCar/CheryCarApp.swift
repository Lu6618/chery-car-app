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
            // v111：启动动画改官方式描画（总时长 1.8s）——描边约 1.1s +
            // 定格 0.3s，此处 1.4s 触发整页淡出、淡出 0.4s 收尾
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                withAnimation(.easeInOut(duration: 0.4)) { splash = false }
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

/// 启动动画（v111 改官方式，Lu 看官方 App 录屏定的规格）：石墨底中央，
/// 奇瑞椭圆环像被一笔画出来，随后整个 CHERY 徽标浮现成形；总时长
/// 1.8s（描边约 1.1s + 定格 0.3s + 整页淡出 0.4s，淡出由 RootView 在
/// 1.4s 触发）。点按跳过保留（RootView 处理）；淡出后既有驶入动画
/// （playIntro）不变。
/// 两条老纪律：① 标志本体只用官方素材 CheryEmblem 图（模板渲染 +
/// 金属渐变），不许手绘路径凑——描边椭圆只是与徽标椭圆环同位同比例
/// 的一道描画轨迹（位置/尺寸由素材 alpha 实测：环在图内占比宽
/// 57.8% / 高 47.1%、中心在 (50.1%, 28.2%)），读感是「环被画出来」
/// 而非拿椭圆冒充标志；② 启动屏首帧与开场首帧一致——LaunchScreen
/// 已改纯石墨底无徽标（v111），描画从空屏干净开始，不再有 storyboard
/// 完整徽标与描画打架的闪帧（v90 的同图同位交接随之退役）。
/// 驱动走 TimelineView 墙钟（v84 教训：withAnimation 事务会被首页
/// 刷新/面板动画打断卡死），角度/进度全按 elapsed 直接算。
struct SplashView: View {
    @State private var start = Date()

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

    /// 徽标渲染宽（与历史口径一致 248pt；图 965×399 → 高 102.5pt）
    private static let emblemWidth: CGFloat = 248
    private static let emblemHeight: CGFloat = 102.5
    /// 描边时长（s）；总时长 1.8 = 描边 1.1 + 定格 0.3 + 淡出 0.4（RootView）
    private static let drawDuration: TimeInterval = 1.1

    var body: some View {
        ZStack {
            AppBackground()
            TimelineView(.animation) { context in
                let t = max(0, context.date.timeIntervalSince(start))
                // 描边进度（easeInOut 缓动，与全 App 过渡同族）
                let raw = min(t / Self.drawDuration, 1)
                let draw = raw * raw * (3 - 2 * raw)
                // 徽标浮现：描边过 15% 后开始淡入、随描边收尾满格，
                // 尺度 1.03 → 1.0 微微落定
                let fadeRaw = min(max((raw - 0.15) / 0.85, 0), 1)
                let fade = fadeRaw * fadeRaw * (3 - 2 * fadeRaw)
                ZStack {
                    // 椭圆描边：与徽标环同位同比例（素材 alpha 实测换算到
                    // 248×102.5 帧内：环宽 143.4 / 高 48.3、中心 y −22.3）。
                    // SwiftUI 椭圆 path 自 3 点钟起顺时针增分（0.75 = 环顶），
                    // 从环顶起笔顺时针描画 = [0.75, 0.75+draw]，过 1.0 后
                    // 由第二段 [0, draw−0.25] 接上（不能用 rotationEffect
                    // 转起笔点——那会把椭圆宽高轴一起转置）
                    Ellipse()
                        .trim(from: 0.75, to: min(1, 0.75 + draw))
                        .stroke(metal, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .frame(width: 143.4, height: 48.3)
                        .offset(y: -22.3)
                    if draw > 0.25 {
                        Ellipse()
                            .trim(from: 0, to: draw - 0.25)
                            .stroke(metal, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .frame(width: 143.4, height: 48.3)
                            .offset(y: -22.3)
                    }
                    if let emblem {
                        brandImage(emblem, width: Self.emblemWidth)
                            .foregroundStyle(metal)
                            .opacity(fade)
                            .scaleEffect(1.03 - 0.03 * fade)
                    }
                }
                .frame(width: Self.emblemWidth, height: Self.emblemHeight)
            }
        }
        .onAppear { start = Date() }
    }

    private func brandImage(_ img: UIImage, width: CGFloat) -> some View {
        Image(uiImage: img)
            .renderingMode(.template)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: width)
    }
}
