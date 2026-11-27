import SwiftUI

/// 首页 v2（照官方气质参考重排）：纯黑底、扁平 tile、单色为主、冰川蓝只做小点缀。
/// 顶栏 → 状态行 → 油量行 → 车图（完整展示）→ 快捷操作 → 信息行列表。
/// 所有数据来自 getVehicleConditionData，不虚构字段。
struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    var selectTab: (AppTab) -> Void = { _ in }
    @State private var heroBreathing = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                    .entrance(0)
                statusLine
                    .padding(.top, 10)
                    .entrance(0)
                if store.condition != nil {
                    fuelRow
                        .padding(.top, 16)
                        .entrance(1)
                }
                hero
                    .padding(.top, 8)
                    .entrance(1)
                quickActions
                    .padding(.top, 12)
                    .entrance(2)
                phaseFeedback
                    .padding(.top, 12)
                if store.condition != nil {
                    infoList
                        .padding(.top, 10)
                        .entrance(3)
                } else if store.isRefreshing {
                    ProgressView()
                        .tint(Color.titanium)
                        .padding(.top, 30)
                } else {
                    emptyState
                        .padding(.top, 10)
                        .entrance(3)
                }
                if let err = store.refreshError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.redSoft)
                        .padding(.top, 12)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, Space.tabBarHeight + 16)
        }
        .refreshable { await store.refresh() }
    }

    // MARK: 顶栏

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(store.session?.carName.isEmpty == false ? store.session!.carName : "我的车辆")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(store.session?.plate ?? "")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.5)
            }
            Spacer()
            Button {
                Task { await store.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.titanium)
                    .padding(8)
            }
            .buttonStyle(PressableButtonStyle())
        }
    }

    // MARK: 状态行

    private var statusLine: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(store.condition == nil ? Color.dimText : (store.isOnline ? Color.mint : Color.amberSoft))
                .frame(width: 7, height: 7)
            Text(statusLineText)
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
            Spacer()
        }
    }

    private var statusLineText: String {
        guard store.condition != nil else { return "正在连接车辆…" }
        let base = store.isOnline ? "在线" : "离线"
        let t = store.condStr("time")
        return t == "-" ? base : "\(base) · 数据时间 \(t)"
    }

    // MARK: 油量行（细进度条 + 文字）

    private var fuelRow: some View {
        HStack(spacing: 12) {
            fuelBar
            Text("油量 \(store.condStr("oilSurplus"))% · 续航 \(store.condStr("mileageSurplus")) km")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.titanium)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var fuelBar: some View {
        let pct = Double(store.condStr("oilSurplus")) ?? 0
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(Color.glacier)
                    .frame(width: max(4, geo.size.width * min(max(pct, 0), 100) / 100))
            }
        }
        .frame(height: 4)
        .animation(.easeInOut(duration: 0.6), value: pct)
    }

    // MARK: 车图（完整展示，不裁切）

    private var hero: some View {
        ZStack {
            Ellipse()
                .fill(Color.glacier.opacity(0.06))
                .frame(width: 300, height: 84)
                .blur(radius: 42)
                .offset(y: 52)
            Image("HeroCar")
                .resizable()
                .scaledToFit()
                .frame(height: 200)
                .scaleEffect(heroBreathing ? 1.015 : 1.0)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 5.5).repeatForever(autoreverses: true)) {
                heroBreathing = true
            }
        }
    }

    // MARK: 快捷操作（4 个等宽扁平 tile）

    private var doorRunning: Bool {
        if case .running = store.doorPhase { return true }
        return false
    }

    private var quickActions: some View {
        HStack(spacing: 12) {
            quickTile(icon: "lock.open.fill", label: "解锁", disabled: doorRunning) {
                store.requestDoor(lock: false)
            }
            quickTile(icon: "lock.fill", label: "上锁", disabled: doorRunning) {
                store.requestDoor(lock: true)
            }
            quickTile(icon: "waveform.path.ecg", label: "车况") {
                selectTab(.control)
            }
            quickTile(icon: "location.fill", label: "位置") {
                selectTab(.location)
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: doorRunning)
    }

    private func quickTile(icon: String, label: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color.softWhite)
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.titanium)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 76)
            .background(Color.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }

    // MARK: 执行反馈（与控制页同一套 doorPhase 语义）

    @ViewBuilder
    private var phaseFeedback: some View {
        switch store.doorPhase {
        case .idle:
            EmptyView()
        case .running(let msg):
            HStack(spacing: 8) {
                ProgressView().tint(Color.titanium)
                Text(msg)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.titanium)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        case .success(let msg):
            Label(msg, systemImage: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.mint)
                .frame(maxWidth: .infinity, alignment: .center)
                .transition(.scale.combined(with: .opacity))
        case .failed(let msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.redSoft)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    // MARK: 信息行列表（扁平，发丝线分隔）

    private var infoList: some View {
        VStack(spacing: 0) {
            infoRow(icon: "fan.fill", title: "空调", subtitle: airStateText)
            Divider().overlay(Color.hairline)
            infoRow(icon: "location.fill", title: "地点", subtitle: locationSubtitle) {
                selectTab(.location)
            }
            Divider().overlay(Color.hairline)
            infoRow(icon: "lock.shield.fill", title: "安全性", subtitle: "车控密码保护 · 操作需验证")
            Divider().overlay(Color.hairline)
            infoRow(icon: "car.fill", title: "车辆", subtitle: vehicleSubtitle) {
                selectTab(.profile)
            }
        }
    }

    @ViewBuilder
    private func infoRow(icon: String, title: String, subtitle: String, action: (() -> Void)? = nil) -> some View {
        if let action {
            Button(action: action) {
                infoRowContent(icon: icon, title: title, subtitle: subtitle, chevron: true)
            }
            .buttonStyle(PressableButtonStyle())
        } else {
            infoRowContent(icon: icon, title: title, subtitle: subtitle, chevron: false)
        }
    }

    private func infoRowContent(icon: String, title: String, subtitle: String, chevron: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.titanium)
                .frame(width: 24, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                    .lineLimit(1)
            }
            Spacer()
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    private var airStateText: String {
        let v = store.condStr("airState")
        if v == "-" { return "—" }
        return v == "0" ? "已关闭" : "运行中"
    }

    private var locationSubtitle: String {
        guard let c = store.coordinate else { return "查看地图" }
        return String(format: "%.4f, %.4f", c.latitude, c.longitude)
    }

    private var vehicleSubtitle: String {
        let odo = store.condStr("odometer")
        let plate = store.session?.plate ?? ""
        if odo != "-" { return "总里程 \(odo) km · \(plate)" }
        return plate.isEmpty ? "—" : plate
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "car.fill")
                .font(.system(size: 30))
                .foregroundStyle(Color.dimText)
            Text("暂无状态数据，下拉刷新试试")
                .font(.system(size: 14))
                .foregroundStyle(Color.dimText)
        }
        .padding(.top, 26)
    }
}
