import SwiftUI

/// 车辆控制页 v5：2 列线性图标网格（极简、无卡片盒子感）。
/// 可用（A 线，PIN 流程）：解锁 / 上锁 / 远程启动-熄火（2026-11-28 抓包接通）；
/// 车窗通风/关闭（2026-11-29 抓包接通，开关语义同车控页）；寻车（2026-11-29
/// 09:06 抓包接通，findCar 命令即发即走）；后备箱解锁（2026-11-29 10:13
/// 抓包接通，trunkLock 命令即发即走，v98 与车控页瓷砖同路）；空调跳页查看状态。
/// 本页没有「开车窗」入口（车窗全开只在车控页瓷砖，v96 接通）。
/// 其余功能已按 Lu 要求「点亮」（正常亮度、可按压），A 线参数等 Lu 抓包后接通
/// （座椅加热），不做假功能。
struct VehicleControlView: View {
    @EnvironmentObject private var store: AppStore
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
        }
    }

    // MARK: 控制网格

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                  spacing: 12) {
            tile(icon: "lock.open.fill", label: "解锁", sub: "A 线 · PIN 验证") {
                store.requestDoor(lock: false)
            }
            tile(icon: "lock.fill", label: "上锁", sub: "A 线 · PIN 验证") {
                store.requestDoor(lock: true)
            }
            tile(icon: "car.rear.fill", label: "后备箱", sub: trunkSub) {
                store.requestTrunk()
            }
            tile(icon: "wind", label: "车窗通风", sub: ventSub) {
                store.requestWindow(store.windowsVentilating ? .close : .ventilate)
            }
            tile(icon: "fan.fill", label: "空调", sub: airSub) { go(.ac) }
            tile(icon: "speaker.wave.3.fill", label: "寻车", sub: "远程控制") {
                store.requestFindCar()
            }
            tile(icon: "power", label: "远程启动", sub: "远程控制") {
                let es = store.condStr("engineState")
                store.requestEngine(start: es == "0" || es == "-")
            }
            tile(icon: "flame.fill", label: "座椅加热", sub: "远程控制") {}
        }
    }

    private func tile(icon: String, label: String, sub: String,
                      action: @escaping () -> Void) -> some View {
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
    }

    /// 后备箱副文案：已解锁时点名状态（trunkDoor 实测 1=已解锁/打开，v98 接通）
    private var trunkSub: String {
        store.trunkOpen ? "已解锁" : "远程控制"
    }

    /// 车窗通风副文案：与车控页同口径——任一窗通风中显示「通风中」，点按即关闭
    private var ventSub: String {
        store.windowsVentilating ? "通风中 · 点按关闭" : "远程控制"
    }

    private var airSub: String {
        // 官方 LdkAirState：0 = 开启 / 1 = 关闭（与直觉相反）
        switch store.condStr("airState") {
        case "0": return "已开启"
        case "1": return "已关闭"
        default: return "查看状态"
        }
    }

    // MARK: 反馈（A 线 doorPhase）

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
            if store.pinVerified {
                PhaseFeedbackLine(kind: .note, text: "PIN 已验证（有效期内免重复输入）")
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.doorPhase)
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
