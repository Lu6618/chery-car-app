import SwiftUI
import UIKit

@main
struct CheryCarApp: App {
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 后台刷新（v83）：BGTaskScheduler 处理器必须在启动完成前注册
        BackgroundRefresh.register()
        // 启动秒出（v114）：窗口底色垫成启动图的深石色 #17181A——启动
        // 屏快照交棒到窗口首帧之间的任何间隙都不是纯黑
        UIWindow.appearance().backgroundColor =
            UIColor(red: 0x17 / 255.0, green: 0x18 / 255.0, blue: 0x1A / 255.0, alpha: 1)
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
            // v113：最底层垫启动图的深石色（#17181A）——Lu 反馈打开 App
            // 仍先黑一帧才出启动图；启动屏快照刷新前的间隙帧、首帧图
            // 解码慢半拍时，露出的都是这层与图同底的深石色而非纯黑
            Color(hex: 0x17181A)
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
        // 语音快捷指令（v120）：Siri 以 NSUserActivity 拉起 App 时
        // 按 activityType 路由到对应车控动作（VoiceShortcuts.swift；
        // 执行走 AppStore 既有 request* 入口，PIN 门/控制确认照常）
        .onContinueUserActivity("com.lu6618.cherycar.voice.lock") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.unlock") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.start") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.stop") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.find") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.vent") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.closeWindows") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.openWindows") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.acOn") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.acOff") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.sunroofOpen") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.sunroofTilt") { voiceRoute($0) }
        .onContinueUserActivity("com.lu6618.cherycar.voice.sunroofClose") { voiceRoute($0) }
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

    /// 语音快捷指令的 activity 路由（v120）：类型 → 动作目录项 →
    /// 执行（未登录时 execute 内部静默不发）
    private func voiceRoute(_ activity: NSUserActivity) {
        guard let item = VoiceShortcutCatalog.item(forActivityType: activity.activityType)
        else { return }
        VoiceShortcutCatalog.execute(item, store: store)
    }
}

/// 启动动画（v112，Lu 发图定的，覆盖 v111 描边版）：直接用 Lu 的
/// 壁纸图（深色大理石纹 + 银色金属 CHERY 徽标，SplashArt imageset）
/// 全屏铺底、第一帧即显；LaunchScreen.storyboard 同图同式
/// （aspectFill 满屏），点开首帧就是它，与本页无缝衔接、不先黑不
/// 先石墨。动画只有一件事：一道斜向光带从徽标 + CHERY 字母上划过
/// ——光效层被遮罩限制在标志带（图中标志约在垂直 42%–48%，遮罩带
/// 羽化放宽到 38%–54%），石头纹理不跟着闪；screen 混合让光主要在
/// 亮金属字面上读出来。约 1.1s 划完 → 定格 0.3s → RootView 在
/// 1.4s 触发 0.4s 整页淡出，总时长 1.8s。点按跳过保留（RootView
/// 处理）；淡出后 playIntro 驶入不变。v111 的椭圆描边整套已删除。
/// 驱动走 TimelineView 墙钟（v84 教训），进度按 elapsed 直接算。
/// v113：原图 1,092,967B 压到 537,649B（同尺寸 1290×2785、JPEG
/// q85，视觉不变），启动屏与首帧解码都更快；RootView 底层另垫
/// #17181A 深石色兜底间隙帧（见 RootView）。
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
                    LinearGradient(colors: [.clear, .white.opacity(0.65), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: w * 0.45, height: h * 0.26)
                        .rotationEffect(.degrees(-18))
                        .blendMode(.screen)
                        .position(x: w / 2 - w * 0.78 + w * 1.56 * p, y: h * 0.45)
                }
                .mask(
                    // 标志带遮罩：垂直 42%–48% 全通、上下羽化到 38%/54%
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0.38),
                        .init(color: .black, location: 0.425),
                        .init(color: .black, location: 0.485),
                        .init(color: .clear, location: 0.54),
                    ], startPoint: .top, endPoint: .bottom)
                )
            }
            .frame(width: w, height: h)
        }
        .ignoresSafeArea()
        .onAppear { start = Date() }
    }
}
