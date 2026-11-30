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
    /// 内容层已就绪（v146）：挂载后留出首帧渲染沉降，就绪前不许硬切
    /// （见 scheduleDismiss）；硬切下限 = max(0.9s 计时, 就绪时刻)
    @State private var contentSettled = false
    /// 启动图已卸下（v146 起硬切：同帧从视图树移除，无淡出）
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
                    .zIndex(1)
                    .onTapGesture { dismissSplash() }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: store.session == nil)
        .onAppear {
            // 内容提前挂载（v145）：首帧先给启动图（v114），紧接着
            // 一拍把内容挂到启动图下面——启动图全不透明盖着，内容
            // 在下面从容完成 13MB USDZ 加载与首帧渲染（车在此期间
            // 已被 armIntro 钉在入场起点），等硬切那一刻，下面已
            // 是完整实像的首页
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                contentReady = true
            }
            // 内容就绪标记（v146）：挂载后再留 0.35s 渲染沉降（首帧
            // + SceneKit 首帧渲染在此内完成；v145 录屏实证内容在
            // 盖着期间早已完整渲染并在动），就绪前 scheduleDismiss
            // 不许切——硬切没有淡出兜底，切出一帧黑/空就是事故
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) {
                contentSettled = true
            }
            // 启动计时（v146：1.4s → 0.9s，Lu 11:37 拍板再减短；
            // 扫光已同步压缩到 0.75s 内扫完，见 SplashView 头注）：
            // 到点且内容就绪才走 dismissSplash 硬切
            scheduleDismiss(after: 0.9)
        }
    }

    /// 硬切调度（v146）：到点先查内容就绪——未就绪就每 0.05s 顺延
    /// 到就绪那一帧（宁可微延，不要切出黑/空帧）；累计等待到 1.8s
    /// 绝对上限兜底，防就绪信号万一失效时启动图卡死不退。点按跳
    /// 过不走这里、直接 dismissSplash（用户主动跳过，语义不变）。
    private func scheduleDismiss(after delay: TimeInterval, waited: TimeInterval = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard !splashGone else { return }
            if contentSettled || waited + delay >= 1.8 {
                dismissSplash()
            } else {
                scheduleDismiss(after: 0.05, waited: waited + delay)
            }
        }
    }

    /// 启动 → 首页交接（v146 硬切；时序沿 v145 重排，淡出按 Lu
    /// 11:36 拍板去掉）：v145 的单向淡出虽消除了双重曝光，但淡出
    /// 的约 0.2s 里启动图的标与字样仍以暗影扫过首页一次（字样压
    /// 在快捷入口行上，Lu 录屏逐帧可指）——Lu 定：直接切换、不要
    /// 淡出。此处触发即同帧卸载启动图层：无 opacity 动画、无过
    /// 渡，下方已完整渲染的首页当帧全显。广播仍先于卸载发出——
    /// 车模早已钉在入场起点（armIntro），playIntro 与硬切同拍起
    /// 步，车从右缘平滑滑入。计时与就绪门见 scheduleDismiss：
    /// 0.9s 到点且内容就绪才切；点按跳过同样走这里（内容未及提
    /// 前挂载时先补挂载，时序一致）。
    private func dismissSplash() {
        guard !splashGone else { return }
        contentReady = true
        contentSettled = true
        SplashState.done = true
        NotificationCenter.default.post(name: .cherySplashDone, object: nil)
        splashGone = true
    }
}

/// 启动页（v112，Lu 发图定的，覆盖 v111 描边版）：直接用 Lu 的
/// 壁纸图（v129 换新图：深蓝灰底 + 银色 R 形车影标 + 「瑞云智行」
/// 金属字，SplashArt imageset）全屏铺底、第一帧即显；
/// LaunchScreen.storyboard 同图同式（aspectFill 满屏），点开首帧
/// 就是它，与本页无缝衔接、不先黑不先石墨。一道斜光从 R 标上
/// 扫过（见下 v144 重做说明与 v146 修复说明），RootView 在
/// 0.9s（v146 起，含内容就绪门）触发硬切整页卸下（交接时序见
/// RootView.dismissSplash 头注）。点按跳过保留（RootView
/// 处理）；硬切后 playIntro 驶入不变。首帧防黑 = RootView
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
///
/// v146 扫光修复（Lu 11:37 指出、主会话逐帧实测确认：v144 的
/// 新扫光在真机上根本没播放）：
/// 【实测】v145 真机录屏 30fps 逐帧量：启动图完整可见的约
/// 1.17s（35 帧）里，logo 区平均亮度恒定 75.51–75.56、帧间最
/// 大像素差 ≤7（纯编码噪声）——光带按旧参数应在 0.44–0.82s
/// 穿过 logo，实际一帧都没渲出来。对照组：首页流光环同为
/// TimelineView（未遮罩、未混合），同机录屏里持续转动（帧差
/// 8–18/帧）——TimelineView 机制本身没坏。
/// 【根因】坏在 v144 这层的独有组合：TimelineView 被 .mask
/// 包裹（遮罩走离屏渲染，其周期重绘没有穿过离屏缓冲更新出
/// 来，首帧——带心还在画外——被定格）+ 内容 .blendMode
/// (.screen) 在遮罩隔离合成组内与离线验算的加色模型本就不
/// 等价。离线 PIL 只验了遮罩数学与加色合成，没验 SwiftUI 侧
/// 这条渲染路径到底出不出帧——漏检在此。
/// 【新做法】整层换掉：① 驱动改 @State 线性进度 + withAnimation
/// （与 App 内其他正常动画同机制），body 内 smoothstep 成形；
/// ② 去掉 TimelineView 与 .screen，混合改 .plusLighter 加色
/// ——与离线验算逐项同值的合成模型；③ 遮罩保留（RGBA 轮廓，
/// v144 已验），只裁这层普通视图；④ 时序压缩：扫过 0.75s
/// （RootView 硬切在 0.9s，扫完后留 0.15s 干净标再切，不被
/// 切半截），带心行程收窄为 -0.02→1.02（渐变轴 s 单位），
/// 使光带全程基本都在穿越 logo、不再长距离空跑。计时起点 =
/// 本视图 onAppear（SwiftUI 启动图真正可见那一刻；系统
/// LaunchScreen 静态图先行阶段与图同像素，不计入扫过窗）。
/// 【时序验算】按新参数（0.75s、smoothstep、c=-0.02+1.04p、
/// stops 同前）在 PIL 重算 t=0.2/0.4/0.6/0.8s 四点：带心 s =
/// 0.162/0.552/0.912/1.02，轨迹穿过 logo 区间（s 0.147–0.837，
/// 由轴 (0,0.32)→(1,0.62) 与 logo bbox 换算）；四点轮廓外增
/// 量恒 0、轮廓内增量见验算报告（t=0.8 为扫完收尾态），效果
/// 帧存 ~/workspace/chery-car/splash-sheen-preview/v146-frame-*.png。
struct SplashView: View {
    /// 扫光进度（线性 0→1，onAppear 以 withAnimation(.linear)
    /// 驱动；成形在 body 内做 smoothstep，与验算逐项同值）
    @State private var sweepT: Double = 0

    /// 扫过时长（s，v146）：0.75 内完整扫完，RootView 0.9s 硬切
    /// 在其后，扫光不被切半截
    private static let sweepDuration: TimeInterval = 0.75

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let p = sweepT * sweepT * (3 - 2 * sweepT)   // smoothstep
            // 带心 c 沿渐变轴 s 从 -0.02 滑到 1.02：logo 区间
            // s 0.147–0.837，起步贴左缘、收尾刚出右缘，全程穿越
            let c = -0.02 + 1.04 * p
            ZStack {
                Image("SplashArt")
                    .resizable()
                    .scaledToFill()
                    .frame(width: w, height: h)
                    .clipped()
                LinearGradient(stops: [
                    .init(color: .clear, location: c - 0.17),
                    .init(color: .white.opacity(0.16), location: c - 0.06),
                    .init(color: .white.opacity(0.30), location: c),
                    .init(color: .white.opacity(0.16), location: c + 0.06),
                    .init(color: .clear, location: c + 0.17),
                ], startPoint: UnitPoint(x: 0, y: 0.32),
                   endPoint: UnitPoint(x: 1, y: 0.62))
                    // 加色合成（与离线验算同模型）；不用 .screen——
                    // 它在遮罩隔离组内不等价（v146 根因之一）
                    .blendMode(.plusLighter)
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
        .onAppear {
            // 计时从本视图真正可见起算（系统静态图阶段不计入）
            withAnimation(.linear(duration: Self.sweepDuration)) {
                sweepT = 1
            }
        }
    }
}
