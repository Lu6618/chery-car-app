import SwiftUI

/// 主框架：四页内容 + 悬浮式 Liquid Glass 底部导航栏
struct MainTabView: View {
    @State private var tab: Tab = .home

    enum Tab: CaseIterable {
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

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch tab {
                case .home: HomeView()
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

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { tab = t }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon)
                            .font(.system(size: 20, weight: .semibold))
                        Text(t.title)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(tab == t ? Color.glacier : Color.dimText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background {
                        if tab == t {
                            Capsule()
                                .fill(Color.glacier.opacity(0.14))
                                .matchedGeometryEffect(id: "tabHighlight", in: namespace)
                        }
                    }
                }
                .buttonStyle(PressableButtonStyle(scale: 0.94))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.22), .white.opacity(0.04), .white.opacity(0.10)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
        )
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
    }

    @Namespace private var namespace
}
