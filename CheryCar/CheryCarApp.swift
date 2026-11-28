import SwiftUI

@main
struct CheryCarApp: App {
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @State private var splash = true

    var body: some View {
        ZStack {
            AppBackground()
            if store.session == nil {
                LoginView()
                    .transition(.opacity)
            } else {
                MainShellView()
                    .transition(.opacity)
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                withAnimation(.easeInOut(duration: 0.45)) { splash = false }
            }
        }
    }
}

/// 启动动画：与 app 背景同色一屏——「奇瑞车控」小字 + 车型号大字淡入上浮 +
/// 发丝线横向展开 + 车牌，约 1.6 秒后淡出进主界面（点按可跳过）。
struct SplashView: View {
    @EnvironmentObject private var store: AppStore
    @State private var shown = false
    @State private var lineOn = false

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 12) {
                Text("奇瑞车控")
                    .font(.system(size: 13, weight: .medium))
                    .tracking(6)
                    .foregroundStyle(Color.dimText)
                Text(modelName)
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
                Capsule()
                    .fill(Color.titanium)
                    .frame(width: lineOn ? 96 : 0, height: 2)
                if let plate = store.session?.plate, !plate.isEmpty {
                    Text(plate)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dimText)
                }
            }
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 12)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.6)) { shown = true }
            withAnimation(.easeInOut(duration: 0.9).delay(0.15)) { lineOn = true }
        }
    }

    private var modelName: String {
        let raw = store.session?.carName ?? ""
        return raw.isEmpty ? "艾瑞泽8高能版2.0T" : fullModelName(raw)
    }
}
