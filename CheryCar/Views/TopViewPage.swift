import SwiftUI

/// 俯视二级页（仿参考图）：大图俯视（车头朝上）+ 四角胎压/胎温 + 全部控制项网格。
/// 能打通的控制直接执行（B 线，锁类失败自动回退 A 线 PIN）；参数未解出的
/// （启动 / 开车窗 / 开天窗 / 天窗翘起 / 座椅加热 / 座椅通风）以「待开放」置灰呈现，不假装能用。
struct TopViewPage: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var bline: BLineStore
    let go: (ShellPage) -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            CarShowcase(fixedTopView: true)
                .frame(height: 420)
                .padding(.horizontal, -Space.pagePad)
                .entrance(0)
            feedback
                .padding(.top, 8)
            controlGrid
                .padding(.top, 10)
                .entrance(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.pagePad)
        .padding(.top, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: 页眉（仿参考图左上角：只留车型号 / 车牌号 / 油量，极简）

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Button { go(.home) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.titanium)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(PressableButtonStyle())
            VStack(alignment: .leading, spacing: 3) {
                Text(modelName)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
                if let plate = store.session?.plate, !plate.isEmpty {
                    Text(plate)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                }
                HStack(spacing: 6) {
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.black.opacity(0.15))
                            .frame(width: 56, height: 4)
                        Capsule()
                            .fill(Color.softWhite)
                            .frame(width: 56 * fuelFraction, height: 4)
                    }
                    Text("\(store.condStr("oilSurplus"))%")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.softWhite)
                    Text("油量")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dimText)
                }
                .padding(.top, 2)
            }
            Spacer()
        }
        .padding(.bottom, 4)
    }

    /// 完整具体车型号（如「艾瑞泽8高能版2.0T」）
    private var modelName: String {
        let raw = store.session?.carName ?? ""
        return raw.isEmpty ? "艾瑞泽8高能版2.0T" : fullModelName(raw)
    }

    private var fuelFraction: CGFloat {
        guard let v = Double(store.condStr("oilSurplus")) else { return 0 }
        return CGFloat(min(max(v, 0), 100) / 100)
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
            tile(icon: "fan.fill", label: "空调") { bline.airOn(store) }
            tile(icon: "speaker.wave.3.fill", label: "寻车") { bline.findCar(store) }
            tile(icon: "car.rear.fill", label: "开后备箱") { bline.tailgate(store) }
            tile(icon: "wind", label: "车窗通风") { bline.windowVent(store) }
            tile(icon: "power", label: "启动", pending: true) {}
            tile(icon: "car.window.right", label: "开车窗", pending: true) {}
            tile(icon: "sun.max.fill", label: "开天窗", pending: true) {}
            tile(icon: "chevron.up.square.fill", label: "天窗翘起", pending: true) {}
            tile(icon: "flame.fill", label: "座椅加热", pending: true) {}
            tile(icon: "snowflake", label: "座椅通风", pending: true) {}
        }
    }

    private func tile(icon: String, label: String, indicator: Bool = false,
                      pending: Bool = false, action: @escaping () -> Void) -> some View {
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
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(pending)
    }
}
