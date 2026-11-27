import SwiftUI

/// 车辆控制页 v5：2 列线性图标网格（极简黑、无卡片盒子感）。
/// 可用（B 线，免 PIN）：解锁 / 上锁 / 后备箱 / 车窗通风 / 空调（跳页）/ 寻车；
/// 上锁/解锁在 B 线鉴权失败时自动回退 A 线（doorState + PIN，见 BLineStore）。
/// 未解出参数：远程启动 / 座椅加热 —— 禁用 tile 标「待开放」，不做假功能。
struct VehicleControlView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var bline: BLineStore
    let go: (ShellPage) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                grid
                    .entrance(0)
                feedback
                    .padding(.top, 16)
                detailLink
                    .padding(.top, 18)
                    .entrance(1)
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 10)
            .padding(.bottom, 34)
        }
        .refreshable {
            await store.refresh()
            await bline.refreshRt(store)
        }
    }

    // MARK: 控制网格

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                  spacing: 12) {
            tile(icon: "lock.open.fill", label: "解锁", sub: "B 线 · 免 PIN") {
                bline.lock(store, lock: false)
            }
            tile(icon: "lock.fill", label: "上锁", sub: "B 线 · 免 PIN") {
                bline.lock(store, lock: true)
            }
            tile(icon: "car.rear.fill", label: "后备箱",
                 sub: trunkSub) {
                bline.tailgate(store)
            }
            tile(icon: "wind", label: "车窗通风", sub: "开窗通风") {
                bline.windowVent(store)
            }
            tile(icon: "fan.fill", label: "空调", sub: airSub) { go(.ac) }
            tile(icon: "speaker.wave.3.fill", label: "寻车", sub: "鸣笛寻车") {
                bline.findCar(store)
            }
            tile(icon: "power", label: "远程启动", sub: "待开放", disabled: true) {}
            tile(icon: "flame.fill", label: "座椅加热", sub: "待开放", disabled: true) {}
        }
    }

    private func tile(icon: String, label: String, sub: String,
                      disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 25, weight: .light))
                    .foregroundStyle(Color.softWhite)
                    .frame(height: 30)
                Text(label)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.softWhite)
                Text(sub)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 108)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
    }

    private var trunkSub: String {
        let v = bline.str("trunkDoor", fallback: store)
        return v == "0" ? "已关闭 · 点按打开" : v == "-" ? "开 / 关" : "已打开 · 点按关闭"
    }

    private var airSub: String {
        let v = bline.str("airState", fallback: store)
        if v == "-" { return "开启空调" }
        return v == "0" ? "已关闭" : "运行中"
    }

    // MARK: 反馈（B 线 + A 线回退两条线）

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
            if store.pinVerified {
                PhaseFeedbackLine(kind: .note, text: "A 线 PIN 已验证（有效期内免重复输入）")
            }
        }
        .animation(.easeInOut(duration: 0.25), value: bline.phase)
    }

    private var detailLink: some View {
        Button { go(.detail) } label: {
            HStack(spacing: 14) {
                Image(systemName: "car.fill")
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(Color.titanium)
                    .frame(width: 24, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text("车辆状态")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.softWhite)
                    Text("车门 / 车窗 / 胎压等完整状态")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// PIN 输入（极简深色 sheet）：4–8 位数字，与 A 线协议校验一致；输完即弃，不落盘。
/// 由 MainShellView 在壳层呈现（首页/子页触发 A 线回退时均可弹出）。
struct PinSheet: View {
    @EnvironmentObject private var store: AppStore
    @State private var pin = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Color.titanium)
                Text("输入车控 PIN")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("与官方 App 相同的车控密码 · 只在本机内存中使用")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
            }
            .padding(.top, 10)

            SecureField("4–8 位数字", text: $pin)
                .keyboardType(.numberPad)
                .textContentType(.password)
                .font(.system(size: 22, weight: .semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.softWhite)
                .padding(.vertical, 14)
                .background(Color.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .focused($focused)
                .onAppear { focused = true }

            if let err = store.pinError {
                Text(err)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.redSoft)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 12) {
                Button("取消") { store.cancelPin() }
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.titanium)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.hairline, lineWidth: 1)
                    )
                    .buttonStyle(PressableButtonStyle())
                Button {
                    Task { await store.submitPin(pin); pin = "" }
                } label: {
                    HStack(spacing: 7) {
                        if store.pinVerifying { ProgressView().tint(Color.bg0) }
                        Text(store.pinVerifying ? "验证中…" : "验证并执行")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(Color.bg0)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.softWhite, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(store.pinVerifying || pin.isEmpty)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
    }
}
