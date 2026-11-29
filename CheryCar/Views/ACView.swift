import SwiftUI

/// 空调页：内饰图页头 + 空调/座椅真控制。
/// v94 接通（2026-11-29 08:39 抓包实证，统一端点 vehicleCommand/airState）：
/// 空调开关、温度调节（0.5 步进、16–30°）、主驾/副驾座椅加热、主驾座椅通风。
/// 副驾通风（pSeatVentilateState）本次未抓到命令，按与主驾通风同字段名同格式
/// 同构接入（待实测，非抓包实证）。主驾通风已由 Lu 在车上实测有效：
/// 加热开着时开通风，加热自动关、通风打开（同座加热/通风互斥）。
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

                tempControl
                    .padding(.horizontal, Space.pagePad)
                    .padding(.top, 14)
                    .entrance(3)

                seatGrid
                    .padding(.horizontal, Space.pagePad)
                    .padding(.top, 14)
                    .entrance(4)

                feedback
                    .padding(.top, 14)

                Text("座椅通风与同座加热互斥：开通风会关掉同座的加热。")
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

    // MARK: 空调开关（开 = 带当前目标温度发一单；关 = 温度位传 "0"）

    private var airButton: some View {
        Button {
            store.requestAirPower()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "fan.fill")
                    .font(.system(size: 16, weight: .semibold))
                Text(airRunning ? "关闭空调" : "开启空调")
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(Color.bg0)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Color.softWhite, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 温度调节（空调开时可调：步进 0.5，范围 16.0–30.0，改完即发一单）

    private var tempControl: some View {
        HStack(spacing: 0) {
            tempStepButton(systemName: "minus", delta: -0.5)
            VStack(spacing: 2) {
                Text(String(format: "%.1f°", store.airTemperatureValue))
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text(airRunning ? "目标温度" : "空调未开启")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
            }
            .frame(maxWidth: .infinity)
            tempStepButton(systemName: "plus", delta: 0.5)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color.softWhite.opacity(0.10), Color.softWhite.opacity(0.03)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.hairline, lineWidth: 1)
        )
        .opacity(airRunning ? 1 : 0.45)
    }

    private func tempStepButton(systemName: String, delta: Double) -> some View {
        Button {
            let next = min(30.0, max(16.0, store.airTemperatureValue + delta))
            if next != store.airTemperatureValue {
                store.requestAirTemperature(next)
            }
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.softWhite)
                .frame(width: 44, height: 44)
                .background(Color.softWhite.opacity(0.10), in: Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!airRunning)
    }

    // MARK: 座椅（加热：主/副驾抓包实证；通风：主驾命令实证、副驾同构推断）

    private var seatGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 9), GridItem(.flexible(), spacing: 9)], spacing: 9) {
            seatChip(icon: "flame.fill", label: "主驾加热", on: store.driverSeatHeatingOn) {
                store.requestSeat(key: "dSeatHeatingState", on: !store.driverSeatHeatingOn, name: "主驾座椅加热")
            }
            seatChip(icon: "flame.fill", label: "副驾加热", on: store.passengerSeatHeatingOn) {
                store.requestSeat(key: "pSeatHeatingState", on: !store.passengerSeatHeatingOn, name: "副驾座椅加热")
            }
            seatChip(icon: "snowflake", label: "主驾通风", on: store.driverSeatVentilatingOn) {
                store.requestSeat(key: "dSeatVentilateState", on: !store.driverSeatVentilatingOn, name: "主驾座椅通风")
            }
            // 副驾通风：pSeatVentilateState 未抓到命令，同构推断接入（待实测）
            seatChip(icon: "snowflake", label: "副驾通风", on: store.passengerSeatVentilatingOn) {
                store.requestSeat(key: "pSeatVentilateState", on: !store.passengerSeatVentilatingOn, name: "副驾座椅通风")
            }
        }
    }

    /// 座椅开关格（样式与车控页瓷砖同族：softWhite 渐变填充，开态加深）
    private func seatChip(icon: String, label: String, on: Bool,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(Color.softWhite)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.titanium)
                    Text(on ? "已开启" : "已关闭")
                        .font(.system(size: 11))
                        .foregroundStyle(on ? Color.mint : Color.dimText)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .padding(.horizontal, 13)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(
                        colors: on
                            ? [Color.softWhite.opacity(0.24), Color.softWhite.opacity(0.09)]
                            : [Color.softWhite.opacity(0.10), Color.softWhite.opacity(0.03)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 执行反馈（A 线 doorPhase，与车控页同呈现）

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
}
