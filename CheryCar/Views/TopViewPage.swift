import SwiftUI

/// 车控面板（首页俯视模式下在展示区下方原地切换出来）：执行反馈 + 全部控制项网格。
/// 能打通的控制直接执行（B 线，锁类失败自动回退 A 线 PIN）；参数未解出的
/// （启动 / 开车窗 / 开天窗 / 天窗翘起 / 座椅加热 / 座椅通风）以「待开放」置灰呈现，不假装能用。
struct ControlPanelView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var bline: BLineStore

    var body: some View {
        VStack(spacing: 0) {
            feedback
            controlGrid
                .padding(.top, 10)
        }
    }

    // MARK: 执行反馈（与首页同款两条线呈现）

    @ViewBuilder
    private var feedback: some View {
        VStack(spacing: 6) {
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
        .animation(.easeInOut(duration: 0.25), value: bline.phase)
    }

    // MARK: 全部控制项（3 列网格）

    private var controlGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 3), spacing: 2) {
            tile(icon: "lock.open.fill", label: "解锁",
                 indicator: bline.doorLockText(store) == "未锁") { bline.lock(store, lock: false) }
            tile(icon: "lock.fill", label: "上锁",
                 indicator: bline.doorLockText(store) == "已锁") { bline.lock(store, lock: true) }
            tile(icon: "fan.fill", label: "空调",
                 pending: bline.ascUnavailable, pendingNote: "此车不支持") { bline.airOn(store) }
            tile(icon: "speaker.wave.3.fill", label: "寻车",
                 pending: bline.ascUnavailable, pendingNote: "此车不支持") { bline.findCar(store) }
            tile(icon: "car.rear.fill", label: "开后备箱",
                 pending: bline.ascUnavailable, pendingNote: "此车不支持") { bline.tailgate(store) }
            tile(icon: "wind", label: "车窗通风",
                 pending: bline.ascUnavailable, pendingNote: "此车不支持") { bline.windowVent(store) }
            tile(icon: "power", label: "启动", pending: true) {}
            tile(icon: "car.window.right", label: "开车窗", pending: true) {}
            tile(icon: "sun.max.fill", label: "开天窗", pending: true) {}
            tile(icon: "chevron.up.square.fill", label: "天窗翘起", pending: true) {}
            tile(icon: "flame.fill", label: "座椅加热", pending: true) {}
            tile(icon: "snowflake", label: "座椅通风", pending: true) {}
        }
    }

    private func tile(icon: String, label: String, indicator: Bool = false,
                      pending: Bool = false, pendingNote: String = "待开放",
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
                    Text(pendingNote)
                        .font(.system(size: 9))
                        .foregroundStyle(Color.dimText.opacity(0.6))
                } else {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(indicator ? Color.softWhite : Color.clear)
                        .frame(width: 18, height: 2)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(pending)
    }
}
