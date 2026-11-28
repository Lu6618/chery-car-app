import SwiftUI

/// 空调页 v5：内饰图页头（显式宽度容器）+ 空调状态。
/// 开启/关闭/温度/模式/风量的 A 线参数尚未解出 —— 本页只展示真实状态，不做假按钮。
struct ACView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                headerImage
                    .entrance(0)
                VStack(spacing: 0) {
                    StatusRow(label: "空调状态", value: airStateText,
                              valueColor: airRunning ? .mint : .titanium)
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "发动机", value: engineText)
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "数据时间", value: store.condStr("time"))
                }
                .padding(.horizontal, Space.pagePad)
                .entrance(1)

                airButton
                    .padding(.horizontal, Space.pagePad)
                    .padding(.top, 22)
                    .entrance(2)

                feedback
                    .padding(.top, 14)

                Text("温度、模式、风量调节与关闭空调的参数尚未解出，后续版本开放。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 44)
                    .padding(.top, 18)
            }
            .padding(.bottom, 34)
        }
        .refreshable {
            await store.refresh()
        }
    }

    // MARK: 页头图（显式宽度容器：宽度由父级决定，图片内部填充裁切，不反撑布局）

    private var headerImage: some View {
        Color.clear
            .frame(height: 208)
            .overlay {
                Image("InteriorAC")
                    .resizable()
                    .scaledToFill()
            }
            .overlay {
                LinearGradient(
                    colors: [Color.bg0.opacity(0.35), Color.clear, Color.bg0],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .clipped()
    }

    private var airRunning: Bool {
        // 官方 LdkAirState：0 = 开启 / 1 = 关闭（与直觉相反）
        store.condStr("airState") == "0"
    }

    private var airStateText: String {
        switch store.condStr("airState") {
        case "0": return "已开启"
        case "1": return "已关闭"
        default: return "—"
        }
    }

    private var engineText: String {
        switch store.condStr("engineState") {
        case "0": return "熄火"
        case "-": return "—"
        default: return "运行中"
        }
    }

    private var airButton: some View {
        Button {} label: {
            HStack(spacing: 8) {
                Image(systemName: "fan.fill")
                    .font(.system(size: 16, weight: .semibold))
                Text("开启空调 · 待开放")
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(Color.bg0)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Color.softWhite, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(true)
        .opacity(0.35)
    }

    @ViewBuilder
    private var feedback: some View {
        EmptyView()
    }
}
