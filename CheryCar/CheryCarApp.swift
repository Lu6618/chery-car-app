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

/// 启动页（v112，Lu 发图定的，覆盖 v111 描边版）：直接用 Lu 的
/// 壁纸图（v129 换新图：深蓝灰底 + 银色 R 形车影标 + 「瑞云智行」
/// 金属字，SplashArt imageset）全屏铺底、第一帧即显；
/// LaunchScreen.storyboard 同图同式（aspectFill 满屏），点开首帧
/// 就是它，与本页无缝衔接、不先黑不先石墨。一道斜光从 R 标上
/// 扫过（见下 v144 重做说明），RootView 在 1.4s 触发 0.4s 整页
/// 淡出，总时长 1.8s。点按跳过保留（RootView 处理）；淡出后
/// playIntro 驶入不变。首帧防黑 = RootView 延迟挂载 + 垫
/// #292732（新图底边实测采样色）兜底间隙帧。
/// v129 新图 1290×2796、233KB（源图本身已紧凑，未再压缩）。
///
/// v144 扫光重做（Lu 11:07 录屏实证旧版是粗白光柱溢出标身、
/// 11:10 拍板「一定要认真」重做）：
/// 【旧版根因】v126/v129 的 SplashLogoMask 是 mode L 灰度图——
/// 没有 alpha 通道。SwiftUI 的 mask 只按 alpha 裁剪，灰度图整幅
/// alpha 恒为 1，遮罩从来没生效过，光带整条裸露（录屏里光柱
/// 溢出 logo 上下、打在背景上即此）。次因：旧光带层（TimelineView
/// + position 子视图）没被强制成整屏帧，遮罩图按子帧布局，对位
/// 先天不靠谱。两条都不是「参数没调好」，是做法错了。
/// 【新做法】① 遮罩重提取为 RGBA：与 F3 原图同尺寸 1290×2796、
/// 透明底、只有 R 标轮廓 alpha=255（提取口径同 v129：亮度
/// >0.27 + 闭合 + 连通域过滤，实测单一连通域、bbox 与 v129
/// 记录逐项吻合）；② 光带改全屏对角渐变（轴 (0,0.32)→(1,0.62)，
/// 带心随进度滑移、stops 羽化），光带层先 .frame 钉成整屏帧
/// 再挂 mask，遮罩图与底图走完全相同的布局链（resizable +
/// scaledToFill + 同帧 + clipped）——对位由构造保证；③ 参数
/// 收敛：峰值不透明度 0.95→0.30、带宽收窄、扫过 1.1→1.3s、
/// 单次（总时长仍 1.8s）。
/// 【离线验收】已用与本实现逐项同值的参数在 PIL 做合成验算：
/// 三个进度点逐像素断言「轮廓外新增亮度恒为 0」全过，效果帧
/// 存 ~/workspace/chery-car/splash-sheen-preview/v144-frame-*.png。
struct SplashView: View {
    @State private var start = Date()

    /// 扫过时长（s）；总时长 1.8 = 扫过 1.3（在 1.4 淡出触发前
    /// 完成）+ 淡出 0.4（RootView）
    private static let sweepDuration: TimeInterval = 1.3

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
                    // 全屏对角渐变光带：带心 c 沿渐变轴 s 从 -0.30
                    // 滑到 1.30（整程单次扫过、首尾都在画外）；stops
                    // 相对带心的偏移/峰值与离线验算逐项同值
                    let c = -0.30 + 1.60 * p
                    LinearGradient(stops: [
                        .init(color: .clear, location: c - 0.17),
                        .init(color: .white.opacity(0.16), location: c - 0.06),
                        .init(color: .white.opacity(0.30), location: c),
                        .init(color: .white.opacity(0.16), location: c + 0.06),
                        .init(color: .clear, location: c + 0.17),
                    ], startPoint: UnitPoint(x: 0, y: 0.32),
                       endPoint: UnitPoint(x: 1, y: 0.62))
                        .blendMode(.screen)
                }
                .frame(width: w, height: h)
                .mask(
                    // 遮罩 = R 标轮廓（RGBA、透明底、与底图同尺寸
                    // 1290×2796），与底图完全相同的布局链——同图
                    // 同帧同缩放，对位由构造保证（v144，见头注根因）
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
