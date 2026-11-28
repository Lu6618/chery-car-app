import SwiftUI

/// 车控面板（首页俯视模式下在展示区下方原地切换出来）：执行反馈 + 全部控制项网格。
/// 可用（A 线，PIN 流程）：解锁 / 上锁。其余功能的 A 线参数尚未解出
/// （后备箱 / 空调 / 寻车 / 车窗通风 / 启动 / 开车窗 / 开天窗 / 天窗翘起 / 座椅加热 / 座椅通风）
/// 以「待开放」置灰呈现，不做假功能。
struct ControlPanelView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            feedback
            controlGrid
                .padding(.top, 10)
        }
    }

    // MARK: 执行反馈（A 线 doorPhase）

    @ViewBuilder
    private var feedback: some View {
        VStack(spacing: 6) {
            switch store.doorPhase {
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
        .animation(.easeInOut(duration: 0.25), value: store.doorPhase)
    }

    // MARK: 全部控制项（3 列网格）

    private var controlGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            tile(icon: "lock.open.fill", label: "解锁",
                 indicator: doorLockText(store) == "未锁") { store.requestDoor(lock: false) }
            tile(icon: "lock.fill", label: "上锁",
                 indicator: doorLockText(store) == "已锁") { store.requestDoor(lock: true) }
            tile(icon: "fan.fill", label: "空调", pending: true) {}
            tile(icon: "speaker.wave.3.fill", label: "寻车", pending: true) {}
            tile(icon: "car.rear.fill", label: "开后备箱", pending: true) {}
            tile(icon: "wind", label: "车窗通风", pending: true) {}
            tile(icon: "power", label: "启动", pending: true) {}
            tile(icon: "car.window.right", label: "开车窗", pending: true) {}
            tile(icon: "sun.max.fill", label: "开天窗", pending: true) {}
            tile(icon: "chevron.up.square.fill", label: "天窗翘起", pending: true) {}
            tile(icon: "flame.fill", label: "座椅加热", pending: true) {}
            tile(icon: "snowflake", label: "座椅通风", pending: true) {}
        }
    }

    private func tile(icon: String, label: String, indicator: Bool = false,
                      pending: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(pending ? Color.dimText.opacity(0.55) : Color.softWhite)
                    .frame(height: 28)
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(pending ? Color.dimText.opacity(0.7) : Color.titanium)
                if pending {
                    Text("待开放")
                        .font(.system(size: 9))
                        .foregroundStyle(Color.dimText.opacity(0.6))
                } else {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(indicator ? Color.softWhite : Color.clear)
                        .frame(width: 18, height: 2)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(pending)
    }
}
