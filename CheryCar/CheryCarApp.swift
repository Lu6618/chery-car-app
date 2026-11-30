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
    /// 内容层已挂载（v145）：启动图还盖着时就提前挂到它下面
    @State private var contentReady = false
    /// 启动图淡出中（v145）：opacity 1→0 单向淡出
    @State private var splashFading = false
    /// 启动图已卸下（v145）：淡出走完后从视图树移除
    @State private var splashGone = false

    var body: some View {
        ZStack {
            // v113：最底层垫启动图底边色（#292732，v129 新图实测采样）
            // ——Lu 反馈打开 App 仍先黑一帧才出启动图；启动屏快照刷新
            // 前的间隙帧、首帧图解码慢半拍时，露出的都是这层与图同底
            // 的深蓝灰而非纯黑、也不露色差边
            Color(hex: 0x292732)
                .ignoresSafeArea()
            // v145 交接时序（见 dismissSplash 头注）：内容层提前在
            // 启动图下面以完全不透明挂载、自身不带任何过渡——挂载
            // 时机由 onAppear 的 +0.05s 拍控制，窗口首帧仍只渲染
            // SplashView（一张图 + 光带，极轻），v114 首帧防黑不变
            if contentReady {
                AppBackground()
                if store.session == nil {
                    LoginView()
                } else {
                    MainShellView()
                }
            }
            if !splashGone {
                SplashView()
                    .opacity(splashFading ? 0 : 1)
                    .zIndex(1)
                    .onTapGesture { dismissSplash() }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: store.session == nil)
        .onAppear {
            // 内容提前挂载（v145）：首帧先给启动图（v114），紧接着
            // 一拍把内容挂到启动图下面——启动图全不透明盖着，内容
            // 在下面从容完成 13MB USDZ 加载与首帧渲染（车在此期间
            // 已被 armIntro 钉在入场起点），等 1.4s 淡出开始时，
            // 下面已是完整实像的首页
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                contentReady = true
            }
            // 启动计时不变（v112 起 1.4s，扫光 1.3s 在此之前扫完）：
            // 到点走 dismissSplash 的单向淡出交接
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                dismissSplash()
            }
        }
    }

    /// 启动 → 首页交接（v145 时序重排；Lu 11:22 录屏逐帧实证旧版
    /// 两处病：① 交接是双向交叉淡化——splash=false 同一事务里内容
    /// 层才挂载并自带 .opacity 淡入、启动图同时淡出，两层半透明
    /// 叠加，R 标与「瑞云智行」字样成暗色鬼影压在首页中部约 0.3s；
    /// ② 内容在淡出开始那刻才挂载，模型加载迟到，入场滑行第一帧
    /// 没赶上，车在滑行中途才第一次出现、且首页中部先空着）。
    /// 新时序：① 内容已提前在启动图下面完全不透明地渲染完首帧
    /// （见 onAppear），自身零淡入；② 此处先置 done 并广播——首页
    /// 车模早已钉在入场起点（armIntro），playIntro 的滑行与淡出
    /// 在同一拍开始，车从右缘平滑滑入、不中途弹出；③ 只让启动图
    /// 这一层单向淡出 0.3s（easeOut），淡完卸下。交接全程只有一
    /// 层在变透明、下方恒为完整实像，逐帧无双重曝光。
    /// 点按跳过同样走这里：内容未及提前挂载时先补挂载，时序一致。
    private func dismissSplash() {
        guard !splashFading else { return }
        contentReady = true
        SplashState.done = true
        NotificationCenter.default.post(name: .cherySplashDone, object: nil)
        withAnimation(.easeOut(duration: 0.3)) { splashFading = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { splashGone = true }
    }
}

/// 启动页（v112，Lu 发图定的，覆盖 v111 描边版）：直接用 Lu 的
/// 壁纸图（v129 换新图：深蓝灰底 + 银色 R 形车影标 + 「瑞云智行」
/// 金属字，SplashArt imageset）全屏铺底、第一帧即显；
/// LaunchScreen.storyboard 同图同式（aspectFill 满屏），点开首帧
/// 就是它，与本页无缝衔接、不先黑不先石墨。一道斜光从 R 标上
/// 扫过（见下 v144 重做说明），RootView 在 1.4s 触发整页淡出
/// （v145 起淡出压到 0.3s 单向、内容提前在下面挂载，交接时序
/// 见 RootView.dismissSplash 头注）。点按跳过保留（RootView
/// 处理）；淡出后 playIntro 驶入不变。首帧防黑 = RootView
/// 延迟挂载 + 垫 #292732（新图底边实测采样色）兜底间隙帧。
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

    /// 扫过时长（s）；扫过 1.3 在 1.4 淡出触发前完成，淡出
    /// v145 起 0.3（RootView 单向淡出）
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
