import SwiftUI

/// 底部导航栏目（顶层定义，供各页发起切换，如首页快捷操作）
enum AppTab: CaseIterable {
    case home, control, location, profile

    var title: String {
        switch self {
        case .home: return "爱车"
        case .control: return "控制"
        case .location: return "位置"
        case .profile: return "我的"
        }
    }

    var icon: String {
        switch self {
        case .home: return "car.fill"
        case .control: return "lock.rotation"
        case .location: return "location.fill"
        case .profile: return "person.fill"
        }
    }
}

/// 主框架：四页内容 + 悬浮式深色半透明底部导航栏（v2：弱化玻璃，单色 + 冰川蓝小圆点选中态）
struct MainTabView: View {
    @State private var tab: AppTab = .home

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch tab {
                case .home: HomeView(selectTab: switchTo)
                case .control: ControlView()
                case .location: LocationView()
                case .profile: ProfileView()
                }
            }
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.25), value: tab)

            tabBar
                .padding(.horizontal, 22)
                .padding(.bottom, 10)
        }
    }

    private func switchTo(_ t: AppTab) {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { tab = t }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases, id: \.self) { t in
                Button {
                    switchTo(t)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon)
                            .font(.system(size: 20, weight: .semibold))
                        Text(t.title)
                            .font(.system(size: 10, weight: .medium))
                        Circle()
                            .fill(tab == t ? Color.glacier : Color.clear)
                            .frame(width: 4, height: 4)
                    }
                    .foregroundStyle(tab == t ? Color.softWhite : Color.dimText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(PressableButtonStyle(scale: 0.94))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.bg1.opacity(0.55))
            }
        }
        .overlay(
            Capsule().strokeBorder(Color.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
    }
}
