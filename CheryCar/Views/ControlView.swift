import SwiftUI

/// 控制页 v2：上锁/解锁为两个并排扁平大 tile；状态明细为扁平信息行列表。
/// 只有已验证的上锁/解锁是可操作按钮，其余均为只读状态展示（不是按钮）。
/// 首次操作弹 PIN 输入（内存保存 10 分钟）。
struct ControlView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack {
                    Text("车辆控制")
                        .font(.system(size: 29, weight: .bold))
                        .foregroundStyle(Color.softWhite)
                    Spacer()
                    if store.pinVerified {
                        Label("PIN 已验证", systemImage: "checkmark.shield.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.mint)
                    }
                }
                .entrance(0)

                controlPanel
                    .entrance(1)

                phaseFeedback
                    .entrance(2)

                statusPanel
                    .entrance(3)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, Space.tabBarHeight + 16)
        }
        .refreshable { await store.refresh() }
        .sheet(isPresented: $store.pinSheetPresented, onDismiss: { store.cancelPin() }) {
            PinSheet()
                .presentationDetents([.height(340)])
                .presentationDragIndicator(.visible)
                .presentationBackground(Color.bg1)
        }
    }

    // MARK: 控制面板（上锁 / 解锁并排大 tile）

    private var controlPanel: some View {
        HStack(spacing: 12) {
            doorButton(lock: true)
            doorButton(lock: false)
        }
    }

    private func doorButton(lock: Bool) -> some View {
        let running: Bool = {
            if case .running = store.doorPhase { return true }
            return false
        }()
        return Button {
            store.requestDoor(lock: lock)
        } label: {
            VStack(spacing: 9) {
                Image(systemName: lock ? "lock.fill" : "lock.open.fill")
                    .font(.system(size: 27, weight: .medium))
                    .foregroundStyle(Color.softWhite)
                Text(lock ? "上锁" : "解锁")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text(lock ? "锁定四门" : "开启四门")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 96)
            .background(Color.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(running)
        .opacity(running ? 0.55 : 1)
        .sensoryFeedback(.impact(weight: .medium), trigger: running)
    }

    // MARK: 执行反馈

    @ViewBuilder
    private var phaseFeedback: some View {
        switch store.doorPhase {
        case .idle:
            Text("PIN 只在手机内存中使用，验证后 10 分钟内免重复输入")
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
                .frame(maxWidth: .infinity, alignment: .center)
        case .running(let msg):
            HStack(spacing: 10) {
                ProgressView().tint(Color.titanium)
                Text(msg)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.titanium)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 4)
        case .success(let msg):
            Label(msg, systemImage: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.mint)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 4)
                .transition(.scale.combined(with: .opacity))
        case .failed(let msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.redSoft)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 4)
        }
    }

    // MARK: 只读状态明细（扁平信息行；字段与解读沿用 v1 映射）

    private var statusPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("车辆状态（只读）")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.dimText)
                .tracking(1.2)
                .padding(.horizontal, 4)
            FlatCard(padding: 0) {
                VStack(spacing: 0) {
                    StatusRow(label: "车门",
                              value: "左前\(store.doorText(store.condStr("frontLeftDoor"))) · 右前\(store.doorText(store.condStr("frontRightDoor"))) · 左后\(store.doorText(store.condStr("backLeftDoor"))) · 右后\(store.doorText(store.condStr("backRightDoor")))")
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "车窗",
                              value: "左前\(store.winText(store.condStr("frontLeftWindowState"))) · 右前\(store.winText(store.condStr("frontRightWindowState"))) · 左后\(store.winText(store.condStr("backLeftWindowState"))) · 右后\(store.winText(store.condStr("backRightWindowState")))")
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "后备箱", value: store.doorText(store.condStr("trunkDoor")))
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "引擎盖", value: store.doorText(store.condStr("hood")))
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "发动机",
                              value: store.condStr("engineState") == "0" ? "熄火" : "运行中",
                              valueColor: store.condStr("engineState") == "0" ? .titanium : .mint)
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "天窗", value: store.doorText(store.condStr("sunroofState")))
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "胎压 kPa",
                              value: "左前\(store.condStr("leftFrontTyrekPa")) · 右前\(store.condStr("rightFrontTyrekPa")) · 左后\(store.condStr("leftRearTyrekPa")) · 右后\(store.condStr("rightRearTyrekPa"))")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 4)
            }
        }
    }
}

/// PIN 输入（扁平深色 sheet）：4–8 位数字，与协议校验一致；输完即弃，不落盘。
struct PinSheet: View {
    @EnvironmentObject private var store: AppStore
    @State private var pin = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 30))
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
                    .background(Color.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
