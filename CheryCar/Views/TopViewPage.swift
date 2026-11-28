import SwiftUI

/// 车控面板（首页俯视模式下在展示区下方原地切换出来）：执行反馈 + 全部控制项网格。
/// 可用（A 线，PIN 流程）：解锁 / 上锁 / 启动-熄火（2026-11-28 抓包接通）。其余功能已按 Lu 要求
/// 「点亮」（正常亮度、可按压），A 线参数等 Lu 抓包后接通（后备箱 / 空调 / 寻车 / 车窗通风 /
/// 开车窗 / 开天窗 / 天窗翘起 / 座椅加热 / 座椅通风），不做假功能。
struct ControlPanelView: View {
    @EnvironmentObject private var store: AppStore
    // 订阅背景色（v53）：主题色变化时本面板直接重绘，前景 token 跟着翻转（同 HomeView 的修复）
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.white.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"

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
            tile(icon: "fan.fill", label: "空调") {}
            tile(icon: "speaker.wave.3.fill", label: "寻车") {}
            tile(icon: "car.rear.fill", label: "开后备箱") {}
            tile(icon: "wind", label: "车窗通风") {}
            tile(icon: "power", label: "启动") {
                let es = store.condStr("engineState")
                store.requestEngine(start: es == "0" || es == "-")
            }
            tile(icon: "car.window.right", label: "开车窗") {}
            tile(icon: "sun.max.fill", label: "开天窗") {}
            tile(icon: "chevron.up.square.fill", label: "天窗翘起") {}
            tile(icon: "flame.fill", label: "座椅加热") {}
            tile(icon: "snowflake", label: "座椅通风") {}
        }
    }

    /// 瓷砖样式（v86 与首页统一，Lu 定）：旧版只有一条 hairline 描边、无
    /// 填充，与首页按钮（渐变填充圆/坞）不是一个语言。改按首页口径：
    /// softWhite 同色系深浅渐变填充（topLeading → bottomTrailing，与首页
    /// 大圆钮 0.20→0.05 / 侧圆钮 0.14→0.04 同族）、圆角 18、hairline
    /// 极淡描边、柔和投影；图标 .light + 标签 12pt .medium 与首页侧钮
    /// 逐项看齐。双态（indicator = 当前状态命中，如已解锁/已锁）只靠
    /// 填充加深区分（0.24→0.09 vs 常规 0.10→0.03），不引入新颜色；
    /// 原状态小横条保留。只改样式：网格布局、动作与状态逻辑一律不动。
    private func tile(icon: String, label: String, indicator: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(Color.softWhite)
                    .frame(height: 28)
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.titanium)
                RoundedRectangle(cornerRadius: 1)
                    .fill(indicator ? Color.softWhite : Color.clear)
                    .frame(width: 18, height: 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(
                        colors: indicator
                            ? [Color.softWhite.opacity(0.24), Color.softWhite.opacity(0.09)]
                            : [Color.softWhite.opacity(0.10), Color.softWhite.opacity(0.03)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
    }
}
