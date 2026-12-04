import SwiftUI
import UIKit

@main
struct CheryCarApp: App {
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // PRO 导入防砖回退（v201）：上次启动若死在 PRO 主线程
        // 导入回合里（标记没清），先把展示车型覆盖清回自动
        // 识别并留一条首页提示——必须赶在任何车型解析之前，
        // 否则本次冷启又直奔 PRO 导入、冻在启动图上
        ProImportGuard.recoverAtLaunch()
        // 运行时状态评估（v156）：启动先读一次，控制链换签名时还会实时复读
        RuntimeState.evaluate()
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
                    // 每日签到（v149）：每次进前台检查一次——今天没
                    // 签过才异步执行（先查服务端状态，已签不重复
                    // 调），失败自动节流，绝不阻塞启动/首页显示
                    if phase == .active { store.autoCheckinIfNeeded() }
                    // 授权复检（v155）：每次回前台顺手核一次名单——
                    // 管理员在管理站加人/删人后，用户切回来即生效，
                    // 不必等下一次冷启动
                    if phase == .active { Task { await store.recheckAuthorization() } }
                    // 检测更新静默检查（v157）：启动/回前台触发，
                    // 内部节流 6 小时；查到新版只在个人中心「检测
                    // 更新」行上标出，不弹窗。v171（Lu 定）：不在
                    // 打开瞬间查——延迟 5 秒等启动安顿（车况首拉、
                    // 车模加载先行），避免抢资源造成启动卡顿
                    if phase == .active {
                        Task {
                            try? await Task.sleep(nanoseconds: 5_000_000_000)
                            UpdateChecker.shared.silentCheckIfStale()
                        }
                    }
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
    /// 入场广播已发出（v148）：定时路径在硬切前约 0.35s 提前
    /// 发出（v149 起挂在 beginExit 退出序列上），dismissSplash
    /// 只做兜底补发
    @State private var introStarted = false
    /// 扫光进度（v149）：退出序列 beginExit 里以 withAnimation
    /// 线性 0→1 驱动，SplashView 按它摆光带——驱动与硬切同一
    /// 时钟源、同段代码，不依赖任何视图生命周期锚点（前三版
    /// 死因见 SplashView 头注 v149 段）
    @State private var sheenT: Double = 0
    /// 退出序列已启动（v149）：防 scheduleDismiss 的顺延重试
    /// 重复进入 beginExit
    @State private var exitStarted = false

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
                } else if store.unauthorizedMessage != nil || !store.authPassed {
                    // v156 进门硬门：有会话但未过授权核对（被拒或
                    // 核对未下结论）时只停在未授权页，主界面不实例化
                    UnauthorizedGateView()
                } else {
                    MainShellView()
                }
            }
            if !splashGone {
                SplashView(sheenT: sheenT)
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
            // 启动计时（v146：1.4s → 0.9s，Lu 11:37 拍板再减短）：
            // 到点且内容就绪才进退出序列（v149：先播扫光 0.45s
            // 再硬切，总时长约 1.35s，见 beginExit）
            scheduleDismiss(after: 0.9)
        }
    }

    /// 硬切调度（v146）：到点先查内容就绪——未就绪就每 0.05s 顺延
    /// 到就绪那一帧（宁可微延，不要切出黑/空帧）；累计等待到 1.8s
    /// 绝对上限兜底，防就绪信号万一失效时启动图卡死不退。到点动
    /// 作 v149 起改走 beginExit 退出序列（先扫光后硬切）。点按跳
    /// 过不走这里、直接 dismissSplash（用户主动跳过，语义不变）。
    private func scheduleDismiss(after delay: TimeInterval, waited: TimeInterval = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard !splashGone else { return }
            if contentSettled || waited + delay >= 1.8 {
                beginExit()
            } else {
                scheduleDismiss(after: 0.05, waited: waited + delay)
            }
        }
    }

    /// 退出序列（v149 新增，结构性改法）：计时到点且内容就绪后，
    /// 不再直接硬切——先在启动图上把扫光播完（0.45s），扫完才
    /// 硬切到首页，总时长约 0.9 + 0.45 ≈ 1.35s。理由：扫光前三
    /// 版都挂在启动图「出现期」播放，死因始终绕不开生命周期时
    /// 序（视图出现 ≠ 真正在屏渲染的那段时间对不齐）；挂到退出
    /// 序列上时，启动图已确定在屏、App 已确定在渲染（下面就是
    /// 完整实像的首页），且扫光由本函数以 withAnimation 直接驱
    /// 动 sheenT——与硬切同一时钟源、同段代码，没有任何中间锚
    /// 点。入场广播的时机 v173 改定：不再在本序列里提前发
    /// （旧制 +0.10s 发出、硬切前车已在图下空跑 0.35s，Lu 实
    /// 测「车是闪进来的」）——统一由 dismissSplash 在硬切同帧
    /// 发出，启动页结束、首页露脸的那一帧入场才起步、全程
    /// 可见（Lu v173 定：「启动页加载完车再入场，不是在启动
    /// 页就开始」）。点按跳过不走本序列、直接 dismissSplash
    /// （跳过即不播扫光，Lu 已知可接受）；退出序列进行中点
    /// 按同样直切，+0.45s 的兜底 dismiss 由其内部 guard 挡
    /// 下，不会二次触发。
    private func beginExit() {
        guard !splashGone, !exitStarted else { return }
        exitStarted = true
        withAnimation(.linear(duration: 0.45)) { sheenT = 1 }
        // v173：入场广播不再提前发（旧制 +0.10s 发、硬切前车已在
        // 图下空跑 0.35s，Lu 实测「闪进来」）——由 dismissSplash
        // 在硬切同帧补发：启动页结束、首页露脸的那一帧入场才
        // 起步，全程可见
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            dismissSplash()
        }
    }

    /// 发出入场广播（v148 从 dismissSplash 拆出）：SplashState
    /// .done 置真 + 发 .cherySplashDone，只发一次。v173 起唯一
    /// 调用点 = dismissSplash（硬切同帧）：定时路径（beginExit
    /// 序列尾）与点按跳过都经它，入场一律在启动页卸载的那一
    /// 帧起步，无任何提前量。
    private func broadcastIntroStart() {
        guard !introStarted else { return }
        introStarted = true
        SplashState.done = true
        NotificationCenter.default.post(name: .cherySplashDone, object: nil)
    }

    /// 启动 → 首页交接（v146 硬切；时序沿 v145 重排，淡出按 Lu
    /// 11:36 拍板去掉）：v145 的单向淡出虽消除了双重曝光，但淡出
    /// 的约 0.2s 里启动图的标与字样仍以暗影扫过首页一次（字样压
    /// 在快捷入口行上，Lu 录屏逐帧可指）——Lu 定：直接切换、不要
    /// 淡出。此处触发即同帧卸载启动图层：无 opacity 动画、无过
    /// 渡，下方已完整渲染的首页当帧全显。广播仍先于卸载发出——
    /// 车模早已钉在入场起点（armIntro），playIntro 与硬切同拍起
    /// 步，车从右缘平滑滑入。计时与就绪门见 scheduleDismiss：
    /// 0.9s 到点且内容就绪先进 beginExit 退出序列（v149：扫光
    /// 0.45s 后由序列尾调用本函数硬切）；点按跳过直接走这里
    /// （内容未及提前挂载时先补挂载，时序一致）。
    private func dismissSplash() {
        guard !splashGone else { return }
        contentReady = true
        contentSettled = true
        // v173：广播的唯一发出点——硬切同帧、卸载启动图层之前
        // 发出，playIntro 随即起步（车钉在弧线起点、首页露脸
        // 第一帧起全程可见）
        broadcastIntroStart()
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
///
/// v148 扫光三修（Lu 12:09：v147 上扫光还是没有；主会话把
/// v147 录屏按 30fps 全量逐帧量完：启动图可见的 25 帧里 logo
/// 区平均亮度恒定 61.8–62.0、全帧任何区域都没有任何一帧亮度
/// 上升——不是太淡，是完全没渲出来）：
/// 【排查】资产本体复核无罪：遮罩 PNG 为 RGBA 1290×2796、
/// alpha 二值（0/255）、轮廓 bbox x 0.133–0.885 / y 0.365–
/// 0.452 与底图逐项吻合，仓库与本地字节一致；ZStack 层序无
/// 罪（渐变在底图之上）。两个死版本（v144 TimelineView +
/// .mask + .screen、v146 渐变 + .mask + .plusLighter）的唯
/// 一共同件是 .mask(Image) 图像遮罩——而唯一播出过的
/// v126/v129 用的遮罩 alpha 恒为 1、对遮罩在真实布局中的落
/// 点完全不敏感；全帧零增量与「遮罩在真实布局里把有效 alpha
/// 落到画面之外、整层被裁没」最吻合。第二嫌疑是时钟：
/// onAppear 在进程拉起阶段即触发，系统 LaunchScreen 静态图
/// 还盖着时动画时钟已在走，0.75s 扫过可能在 SwiftUI 启动图
/// 真正可见之前就跑完。
/// 【新做法】整条路径换掉：① 遮罩图改 .template 渲染、用渐
/// 变作 foregroundStyle 填充——轮廓就是与底图完全相同布局链
/// 渲出来的图像自身 alpha，不再经 .mask 的独立布局/合成路
/// 径；② 去掉 blendMode，普通 source-over 合成；③ 起扫锚点
/// 从 onAppear 改到 UIApplication.didBecomeActive（已激活
/// 则下一拍起扫）——动画时钟从启动图真正能被看见的那一刻
/// 起算。
/// 【验算为何这次覆盖根因】前两轮 PIL 验算只验像素数学
/// （遮罩形状 × 光带 × 合成公式），病却在合成路径与时钟这
/// 两层——PIL 里根本没有 .mask 布局、没有 blendMode 合成
/// 组、没有启动阶段时钟，验了也照不到。本轮：像素数学按
/// source-over 同参数复验（轮廓外增量恒 0、轮廓内峰值
/// +33~+76，帧存 splash-sheen-preview/v148-frame-*.png）；
/// 合成路径降为「与底图同一条布局链的普通 Image」——底图
/// 在真机每段录屏里都确实渲出来了，同链的模板图不存在单
/// 独落空的路径；时钟锚点换成进程级激活事件，不依赖视图
/// 出现的具体帧。
///
/// v149 扫光四修（Lu 12:38 再报没有；主会话对 v148 冷启动录
/// 屏全量逐帧分析，249 帧、含两次启动）：启动图静止窗内 logo
/// 区逐帧差分 maxDiff ≤2、亮度变化 >15 的像素数 = 0——第三版
/// 仍是零像素。至此三个驱动（TimelineView / @State+onAppear /
/// 模板染色+didBecomeActive）全部死在真机、离线验算全过；唯
/// 一播出过的是 v126 原始实现（光带裸奔、无有效遮罩）。结论：
/// 病不在驱动/锚点的选型，在「出现期播放」这个结构本身——
/// 出现期里视图在屏与否、动画时钟从哪帧起算，隔着系统
/// LaunchScreen 与进程拉起阶段，客户端代码无法自证。
/// 【新结构】扫光整体搬到退出序列（RootView.beginExit）：启
/// 动图静止展示（0.9s 计时 + 就绪门不变）→ 到点后先播扫光
/// 0.45s → 扫完才硬切。播扫光的那一刻，启动图已确定在屏
/// （它正盖着完整实像的首页、且马上要被同一段代码切掉），
/// App 已确定在渲染——时序前提第一次由结构保证而不是由锚
/// 点猜测。驱动 = beginExit 里 withAnimation 直接改 RootView
/// 的 @State sheenT，SplashView 只按值摆带：与硬切同一时钟
/// 源、同段代码，中间没有任何生命周期回调/通知观察者。
/// 【合成为何必然出帧】光带层与 v148 同构造（SplashLogoMask
/// 模板染色副本、与底图完全相同的布局链、普通 source-over、
/// 无 .mask、无 blendMode、无 TimelineView）——底图在每段录
/// 屏里都逐帧渲出，同链的模板副本不存在独立落空的路径；它
/// 此前唯一没被满足的前提是「动画值真的在可见期内变化」，
/// 本版由退出序列结构补上。参数按「先求看得见」放强：峰值
/// 不透明度 0.30→0.55、羽化半宽 0.17→0.26、带心行程
/// -0.12→1.11（两端整带出 logo，静止期零预亮）、扫程
/// 0.45s（退出序列内）；嫌强再调淡。
struct SplashView: View {
    /// 扫光进度（v149）：由 RootView.beginExit 以 withAnimation
    /// （.linear 0.45s）从 0 驱动到 1，本视图只按它摆光带（成
    /// 形在 body 内做 smoothstep）。退出序列启动前恒为 0——光
    /// 带停在画外，启动图静止展示
    var sheenT: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let p = sheenT * sheenT * (3 - 2 * sheenT)   // smoothstep
            // 带心 c 沿渐变轴 s 从 -0.12 滑到 1.11：logo 区间
            // s 0.147–0.837，带半宽 0.26——起止两端整带都在
            // logo 之外（静止期 c=-0.12、带右缘 0.14 < 0.147，
            // logo 零预亮；收尾带左缘 0.85 > 0.837，扫净才切）
            let c = -0.12 + 1.23 * p
            ZStack {
                Image("SplashArt")
                    .resizable()
                    .scaledToFill()
                    .frame(width: w, height: h)
                    .clipped()
                // v148：扫光改模板染色——遮罩图以 .template 渲染，
                // 用渐变作 foregroundStyle 填充其 alpha 轮廓。与底
                // 图完全相同的布局链（同尺寸、同帧、同缩放），轮廓
                // 对位就是底图自己的对位；不用 .mask（v144/v146
                // 两版都死在图像遮罩的合成路径上，见头注）、不用
                // blendMode，普通 source-over 合成（与离线验算的
                // 下限模型同值，轮廓内增量 +33~+76、肉眼可见）
                Image("SplashLogoMask")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFill()
                    .frame(width: w, height: h)
                    .clipped()
                    .foregroundStyle(
                        LinearGradient(stops: [
                            .init(color: .clear, location: c - 0.26),
                            .init(color: .white.opacity(0.30), location: c - 0.10),
                            .init(color: .white.opacity(0.55), location: c),
                            .init(color: .white.opacity(0.30), location: c + 0.10),
                            .init(color: .clear, location: c + 0.26),
                        ], startPoint: UnitPoint(x: 0, y: 0.32),
                           endPoint: UnitPoint(x: 1, y: 0.62))
                    )
            }
            .frame(width: w, height: h)
        }
        .ignoresSafeArea()
        // v149：本视图不再自带任何起扫逻辑（onAppear /
        // didBecomeActive 锚点与本地 @State 全部删除）——扫光的
        // 播放时机与驱动整体归 RootView.beginExit 退出序列，
        // sheenT 在启动图静止期恒为 0、光带停在画外
    }
}
