import SwiftUI
import UIKit

@main
struct CheryCarApp: App {
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 后台刷新（v83）：BGTaskScheduler 处理器必须在启动完成前注册
        BackgroundRefresh.register()
        // 启动秒出（v114）：窗口底色垫成启动图底边色（v129 新图实测
        // 采样 #292732）——启动屏快照交棒到窗口首帧之间的任何间隙
        // 都不是纯黑、也不露色差边
        UIWindow.appearance().backgroundColor =
            UIColor(red: 0x29 / 255.0, green: 0x27 / 255.0, blue: 0x32 / 255.0, alpha: 1)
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
            // v113：最底层垫启动图底边色（#292732，v129 新图实测采样）
            // ——Lu 反馈打开 App 仍先黑一帧才出启动图；启动屏快照刷新
            // 前的间隙帧、首帧图解码慢半拍时，露出的都是这层与图同底
            // 的深蓝灰而非纯黑、也不露色差边
            Color(hex: 0x292732)
                .ignoresSafeArea()
            // v114 首帧瘦身（Lu 22:01：别的 App 点开直接弹启动页、没有
            // 黑）：改动前 MainShellView 从第一帧就挂在 ZStack 里，
            // HomeView 的 SceneKit 场景同步加载 13MB USDZ，窗口首帧
            // 被模型加载拖住——启动快照交棒给一个还没渲染好的黑
            // 窗口。改为开场期间只渲染 SplashView（一张图 + 光带，
            // 极轻）；splash 落下（1.4s 定时或点按跳过）才挂载内容
            // 层，模型加载藏在 0.4s 淡出动画的掩护下完成，交接
            // 无缝。开场驶入走 SplashState.done 查询 / 通知的晚创建
            // 路径（Coordinator.armIntro），延迟挂载不受影响
            if !splash {
                AppBackground()
                if store.session == nil {
                    LoginView()
                        .transition(.opacity)
                } else {
                    MainShellView()
                        .transition(.opacity)
                }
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
            // v112：启动动画 = Lu 的壁纸图全屏 + 光带扫过标志带（总时长
            // 1.8s）——扫过约 1.1s + 定格 0.3s，此处 1.4s 触发整页淡出、
            // 淡出 0.4s 收尾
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

/// 启动动画（v112，Lu 发图定的，覆盖 v111 描边版）：直接用 Lu 的
/// 壁纸图（v129 换新图：深蓝灰底 + 银色 R 形车影标 + 「瑞云智行」
/// 金属字，SplashArt imageset）全屏铺底、第一帧即显；
/// LaunchScreen.storyboard 同图同式（aspectFill 满屏），点开首帧
/// 就是它，与本页无缝衔接、不先黑不先石墨。动画只有一件事：一道
/// 斜向光带从 R 标上划过——v126 起光效层被遮罩限制在 logo 剪影
/// 内（剪影由启动图自身按金属亮像素提取、与底图严格对位；v129
/// 随新图重提取，剪影 = R 标本体一个连通域），光只在金属标表面
/// 滑过，背景一点光都没有；screen 混合让光主要在亮金属面上读出来。
/// 约 1.1s 划完 → 定格 0.3s → RootView 在
/// 1.4s 触发 0.4s 整页淡出，总时长 1.8s。点按跳过保留（RootView
/// 处理）；淡出后 playIntro 驶入不变。v111 的椭圆描边整套已删除。
/// 驱动走 TimelineView 墙钟（v84 教训），进度按 elapsed 直接算。
/// v129 新图 1290×2796、233KB（源图本身已紧凑，未再压缩）；
/// RootView 底层另垫 #292732（新图底边实测采样色）兜底间隙帧
/// （见 RootView）。
struct SplashView: View {
    @State private var start = Date()

    /// 光带扫过时长（s）；总时长 1.8 = 扫过 1.1 + 定格 0.3 + 淡出 0.4（RootView）
    private static let sweepDuration: TimeInterval = 1.1

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                Image("SplashArt")
                    .resizable()
                    .scaledToFill()
                    .frame(width: w, height: h)
                    .clipped()
                TimelineView(.animation) { context in
                    let t = max(0, context.date.timeIntervalSince(start))
                    let raw = min(t / Self.sweepDuration, 1)
                    let p = raw * raw * (3 - 2 * raw)   // easeInOut，与全 App 过渡同族
                    // v126：光带收窄 + 亮芯快衰减——一道利落的斜光（旧版
                    // 0.45 宽幅软渐变糊在石头上像一团雾，Lu 评）；真正的
                    // 收束靠下面的 logo 剪影遮罩，带本身只负责亮度形状
                    // v129：按新图 R 标位置（y 0.365–0.453、标心 ≈0.41）
                    // 重对位——带框高 0.30→0.24、中心 y 0.44→0.41
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0.30),
                        .init(color: .white.opacity(0.55), location: 0.44),
                        .init(color: .white.opacity(0.95), location: 0.50),
                        .init(color: .white.opacity(0.55), location: 0.56),
                        .init(color: .clear, location: 0.70),
                    ], startPoint: .leading, endPoint: .trailing)
                        .frame(width: w * 0.34, height: h * 0.24)
                        .rotationEffect(.degrees(-18))
                        .blendMode(.screen)
                        .position(x: w / 2 - w * 0.78 + w * 1.56 * p, y: h * 0.41)
                }
                .mask(
                    // v126：遮罩 = logo 剪影本身（SplashLogoMask，由启动图
                    // 按金属亮像素提取 + 形态学闭合 + 小孔填充 + 去噪；
                    // v129 随新图重提取 = R 标本体一个连通域（y 0.365–
                    // 0.453，背景亮斑与「瑞云智行」字均未入选）；与底图
                    // 同图同尺寸、同 scaledToFill 对位，零错位）——光只
                    // 落在金属标表面，背景一点光都没有（旧版垂直带遮罩
                    // 整带发亮像雾）
                    Image("SplashLogoMask")
                        .resizable()
                        .scaledToFill()
                        .frame(width: w, height: h)
                        .clipped()
                )
            }
            .frame(width: w, height: h)
        }
        .ignoresSafeArea()
        .onAppear { start = Date() }
    }
}
