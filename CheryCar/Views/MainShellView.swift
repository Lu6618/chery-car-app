import SwiftUI

/// v5 主框架：取消底部 tab 条 —— 单页首页 + 子页导航（仿参考视频）。
/// 子页：车辆详情 / 车辆控制 / 空调 / 位置 / 安全性 / 我的。
/// PIN sheet 在壳层全局呈现（首页与各子页触发 A 线回退时都能弹出）。
/// 深链接 cherycar://unlock|lock|status|location|refresh（桌面小组件按钮）在此路由。
enum ShellPage {
    case home, detail, control, ac, location, security, profile, topView
}

struct MainShellView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var bline: BLineStore
    @State private var page: ShellPage = .home

    var body: some View {
        ZStack {
            switch page {
            case .home:
                HomeView(go: navigate)
                    .transition(.opacity)
            case .detail:
                subpage("车辆详情") { DetailView(go: navigate) }
            case .control:
                subpage("车辆控制") { VehicleControlView(go: navigate) }
            case .ac:
                subpage("空调") { ACView() }
            case .location:
                subpage("车辆位置") { LocationView() }
            case .security:
                subpage("安全性") { SecurityView() }
            case .profile:
                subpage("我的") { ProfileView() }
            case .topView:
                TopViewPage(go: navigate)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: page)
        .sheet(isPresented: $store.pinSheetPresented, onDismiss: { store.cancelPin() }) {
            PinSheet()
                .presentationDetents([.height(340)])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color.bg1)
        }
        .onOpenURL { handleDeepLink($0) }
        .onReceive(store.$condition) { _ in
            WidgetBridge.write(app: store, bline: bline)
        }
        .onReceive(bline.$rtCondition) { _ in
            WidgetBridge.write(app: store, bline: bline)
        }
        .task {
            await bline.refreshRt(store)
            WidgetBridge.write(app: store, bline: bline)
        }
    }

    private func navigate(_ p: ShellPage) {
        withAnimation(.easeInOut(duration: 0.25)) { page = p }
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
            bline.lock(store, lock: false)
        case "lock":
            navigate(.home)
            bline.lock(store, lock: true)
        case "status":
            navigate(.detail)
        case "location":
            navigate(.location)
        case "refresh":
            navigate(.home)
            Task {
                await store.refresh()
                await bline.refreshRt(store)
            }
        default:
            break
        }
    }
}
