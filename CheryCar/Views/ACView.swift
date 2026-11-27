import SwiftUI

/// 空调页 v5：深色内饰图页头（显式宽度容器）+ 空调状态 + 「开启空调」（B 线 airControl）。
/// 关闭空调的字段组合尚未解出 —— 只放真实可用的「开启」，不做假的关；
/// 温度/模式/风量参数同样未解出，页面明示待解锁。
struct ACView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var bline: BLineStore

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
            await bline.refreshRt(store)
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
        let v = bline.str("airState", fallback: store)
        return v != "-" && v != "0"
    }

    private var airStateText: String {
        let v = bline.str("airState", fallback: store)
        if v == "-" { return "—" }
        return v == "0" ? "已关闭" : "运行中"
    }

    private var engineText: String {
        switch store.condStr("engineState") {
        case "0": return "熄火"
        case "-": return "—"
        default: return "运行中"
        }
    }

    private var airButton: some View {
        Button {
            bline.airOn(store)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "fan.fill")
                    .font(.system(size: 16, weight: .semibold))
                Text("开启空调")
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(Color.bg0)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Color.softWhite, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
    }

    @ViewBuilder
    private var feedback: some View {
        switch bline.phase {
        case .idle:
            EmptyView()
        case .running(let m):
            PhaseFeedbackLine(kind: .running, text: m)
        case .success(let m):
            PhaseFeedbackLine(kind: .success, text: m)
        case .failed(let m):
            PhaseFeedbackLine(kind: .failed, text: m)
        }
    }
}
