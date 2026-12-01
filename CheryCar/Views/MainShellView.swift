import SwiftUI
import UIKit
import UserNotifications

/// v5 主框架：取消底部 tab 条 —— 单页首页 + 子页导航（仿参考视频）。
/// 子页：车辆详情 / 空调 / 位置 / 安全性 / 我的（v118 起车辆控制并入
/// 首页控制层，原 .control 独立页取消）。
/// PIN sheet 在壳层全局呈现（首页与各子页触发 A 线回退时都能弹出）。
/// 深链接 cherycar://unlock|lock|status|location|refresh（桌面小组件按钮）在此路由。
enum ShellPage {
    case home, detail, ac, location, security, profile, settings, trips
}

struct MainShellView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    // 订阅背景色存储：用户改色时壳层重绘，整棵页面树的自适应前景 token 随之翻转
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.graphite.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    @State private var page: ShellPage = .home
    /// v175 签名 ID 不一致提示（每启动一次；空 = 不弹）
    @State private var bundleIDExpected: String?

    var body: some View {
        ZStack {
            // 首页常驻（v50）：旧结构每次切页都销毁重建首页，11MB 模型在主线程同步
            // 重载，返回时必然卡一下。现在首页一直在底层、子页盖在上面，返回即显；
            // 被盖住时 isActive=false 暂停 3D 渲染，不白烧 GPU。旋转位置、俯视状态、
            // 开场动画也不再因切页重置。
            HomeView(go: navigate, isActive: page == .home)
            if page != .home {
                ZStack {
                    AppBackground()
                    switch page {
                    case .detail:
                        subpage("车辆详情") { DetailView(go: navigate) }
                    case .ac:
                        subpage("空调") { ACView() }
                    case .location:
                        subpage("车辆位置") { LocationView() }
                    case .security:
                        subpage("安全性") { SecurityView() }
                    case .profile:
                        subpage("我的") { ProfileView() }
                    case .settings:
                        subpage("设置") { SettingsView(go: navigate) }
                    case .trips:
                        subpage("行程记录") { TripsView() }
                    case .home:
                        EmptyView()
                    }
                }
                .transition(.opacity)
            }
            // v126 控制确认自绘卡：盖在全部页面之上（子页里触发的命令
            // 也要先确认）；PIN sheet 是系统 sheet、层级更高，确认后
            // 弹 PIN 不受影响
            if let pending = store.pendingConfirm {
                confirmCard(pending)
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: page)
        .animation(.easeInOut(duration: 0.18), value: store.pendingConfirm == nil)
        .simultaneousGesture(backSwipe)
        .sheet(isPresented: $store.pinSheetPresented, onDismiss: { store.cancelPin() }) {
            PinSheet()
                .presentationDetents([.height(340)])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color.bg1)
        }
        // v118 控制确认（设置开关 app.controlConfirm）：AppStore 的
        // request* 入口拦截后把待执行命令暂存到 pendingConfirm，确认才
        // 原样续跑（PIN 门在确认之后），取消什么都不发。呈现 v126 起
        // 改自绘卡片（见 body 内 confirmCard）：系统 .alert 在 iOS 27
        // 上标题左对齐、小字折成两行且排版不可控（Lu 截图指认）；
        // 状态仍走 store.pendingConfirm / confirmGate，逻辑零改动。
        // v175 签名 ID 不一致提示：Bundle ID 与签名证书（描述
        // 文件 App ID）不一致时，控制中心控件会被系统按证书
        // 身份校验挡下（无图标、点不动，小组件不受影响）——
        // 进主界面时弹一次说明原因与改法，不阻断任何流程；
        // 一致 / 无描述文件 / 解析失败一律静默（BundleIDCheck）
        .alert("签名 ID 不一致", isPresented: Binding(
            get: { bundleIDExpected != nil },
            set: { if !$0 { bundleIDExpected = nil } }
        )) {
            Button("知道了", role: .cancel) { bundleIDExpected = nil }
        } message: {
            Text("当前安装包的 Bundle ID 与签名证书不一致，控制中心控件将不可用（小组件不受影响）。重新签名时请把 Bundle ID 改成 \(bundleIDExpected ?? "") 后再安装。")
        }
        .task {
            if let expected = BundleIDCheck.consumeMismatchForAlert() {
                bundleIDExpected = expected
            }
        }
        .onOpenURL { handleDeepLink($0) }
        .onReceive(store.$condition) { _ in
            WidgetBridge.write(app: store)
        }
        .task {
            WidgetBridge.write(app: store)
        }
        // v110：进主界面请求一次通知授权——小组件 / 控制中心按钮在扩展里
        // 执行后靠本地通知反馈结果（扩展发通知的前提是 App 已授权）。
        // 系统只弹一次；已决定（允许 / 拒绝）后不再打扰。
        .task {
            await NotificationPermission.requestIfNeeded()
        }
        // v98 前台常驻轮询（Lu 报「车辆数据不是实时刷新」）：此前 condition 只在
        // 登录 / 进页 / 命令后拉一次，前台停留再久也是旧快照——这也是演示动态
        // 跟随跟不上的底层原因。挂在壳层：首页 / 车控 / 详情 / 演示一律生效；
        // .task(id:) 绑 scenePhase——进前台（active）立即补拉一次、之后每 3 秒
        // 一次（间隔 Lu 2026-11-29 定），退后台 id 翻转自动取消停轮询（后台归 BGAppRefresh，不动）。
        // 轮询走 refresh(silent: true)：失败静默、不弹错、不打断命令流程；
        // 结果照常经 store.condition → 上方 onReceive 回写小组件快照
        // （WidgetBridge 自 v82 起按内容比较防空写，轮询不会反复触发空回写）。
        .task(id: scenePhase == .active) {
            guard scenePhase == .active, store.session != nil else { return }
            await store.refresh(silent: true)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { break }
                await store.refresh(silent: true)
            }
        }
    }

    /// 控制确认自绘卡（v126）：与原系统 alert 同结构（标题 + 小字 +
    /// 取消/确认双按钮），只修排版——标题居中；小字 12pt 单行（文案
    /// 20 字约 240pt，卡宽 300 放得下，lineLimit(1) +
    /// minimumScaleFactor(0.8) 兜底更窄设备），文案一字未改。点卡外
    /// 不取消（与系统 alert 一致）；确认 → approveConfirm 原样续跑，
    /// 取消 → cancelConfirm 什么都不发。
    private func confirmCard(_ pending: AppStore.PendingConfirm) -> some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Text("确认\(pending.name)")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    Text("指令将下发到车辆，请确认车辆处于安全状态")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                }
                .padding(.top, 20)
                .padding(.horizontal, 20)
                Divider().overlay(Color.hairline)
                    .padding(.top, 16)
                HStack(spacing: 0) {
                    Button { store.cancelConfirm() } label: {
                        Text("取消")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.softWhite)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    Divider().overlay(Color.hairline)
                        .frame(height: 26)
                    Button { store.approveConfirm() } label: {
                        Text("确认")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.mint)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .frame(width: 300)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.bg1))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
        }
    }

    private func navigate(_ p: ShellPage) {
        withAnimation(.easeInOut(duration: 0.2)) { page = p }
    }

    /// 苹果原生式右滑返回（Lu v45 要求）：在任意子页从屏幕左缘起手、向右滑过一段就回首页。
    /// simultaneousGesture 不拦子页滚动与点按；起手必须贴左缘（<28pt）、横向位移够大、
    /// 纵向漂移小，避免和子页里的横向操作（色盘滑动等）冲突。首页本身不触发。
    private var backSwipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .onEnded { v in
                guard page != .home else { return }
                if v.startLocation.x < 28, v.translation.width > 70,
                   abs(v.translation.height) < 60 {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    navigate(.home)
                }
            }
    }

    private func subpage<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            SubPageHeader(title: title) { navigate(.home) }
            content()
        }
        .transition(.opacity)
    }

    // MARK: - 深链接（小组件按钮）

    private func handleDeepLink(_ url: URL) {
        let target = url.host ?? url.lastPathComponent
        switch target {
        case "unlock":
            navigate(.home)
            store.requestDoor(lock: false)
        case "lock":
            navigate(.home)
            store.requestDoor(lock: true)
        case "status":
            navigate(.detail)
        case "location":
            navigate(.location)
        case "refresh":
            navigate(.home)
            Task {
                await store.refresh()
            }
        default:
            break
        }
    }
}

/// v110 通知授权：仅在状态为 .notDetermined（从未问过）时请求，
/// 已允许 / 已拒绝都直接返回——系统弹窗一生一次，不反复打扰。
enum NotificationPermission {
    static func requestIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }
}
