import SwiftUI
import CoreLocation

/// 首页 v5（对齐参考视频）：近黑底、纵向布局、大量留白、无卡片盒子。
/// 顶栏（车名→详情 / 刷新 / 菜单→我的）→ 油量+续航 → 车辆展示区（3D 或占位图）
/// → 分页核心图标行 → 执行反馈 → 信息行列表（温度/地点/安全性/驾驶员/车辆信息）。
/// 所有数据来自真实状态接口；控制走 B 线（BLineStore），鉴权失败自动回退 A 线。
struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var bline: BLineStore
    let go: (ShellPage) -> Void

    @State private var iconPage = 0
    @State private var topMode = false
    @State private var addressText: String?
    @StateObject private var locator = OneShotLocation()

    var body: some View {
        // 首页固定一屏、不滚动：拖动 3D 模型不会再带着页面上下滑动（刷新走顶栏按钮）
        VStack(spacing: 0) {
            header
                .entrance(0)
            statusStrip
                .padding(.top, 22)
                .entrance(0)
            CarShowcase(onTopModeChange: { topMode = $0 })
                .frame(height: 308)
                .padding(.top, 10)
                .padding(.horizontal, -Space.pagePad)
                .entrance(1)
            if topMode {
                // 俯视模式：下方原地换成车控面板（不跳页，同一个 3D 视图切视角）
                ControlPanelView()
                    .padding(.top, 10)
                    .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    iconPages
                        .padding(.top, 6)
                    feedback
                        .padding(.top, 10)
                    infoList
                        .padding(.top, 12)
                }
                .transition(.opacity)
            }
            if let err = store.refreshError {
                Text(err)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.redSoft)
                    .padding(.top, 12)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.pagePad)
        .padding(.top, 10)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeInOut(duration: 0.3), value: topMode)
        .task(id: coordKey) {
            await updatePlaceInfo()
        }
    }

    // MARK: 顶栏

    private var header: some View {
        HStack(alignment: .center) {
            Button { go(.detail) } label: {
                HStack(spacing: 6) {
                    Text(modelName)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.dimText)
                }
            }
            .buttonStyle(PressableButtonStyle())
            Spacer()
            Button {
                Task {
                    await store.refresh()
                    await bline.refreshRt(store)
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.titanium)
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(PressableButtonStyle())
            Button { go(.profile) } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.titanium)
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(PressableButtonStyle())
        }
    }

    /// 完整具体车型号（如「艾瑞泽8高能版2.0T」）
    private var modelName: String {
        let raw = store.session?.carName ?? ""
        return raw.isEmpty ? "艾瑞泽8高能版2.0T" : fullModelName(raw)
    }

    // MARK: 油量 + 续航（左：小横条 + 油量%；右：续航）

    private var statusStrip: some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.softWhite)
                .frame(width: 3, height: 34)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    RollingNumber(text: store.condStr("oilSurplus"))
                        .font(.system(size: 27, weight: .light))
                        .foregroundStyle(Color.softWhite)
                    Text("%")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dimText)
                    Text("油量")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dimText)
                        .padding(.leading, 2)
                }
                if store.condition == nil || store.isOnline {
                    HStack(spacing: 6) {
                        BreathingDot(active: store.isOnline)
                        Text(statusText)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.dimText)
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    RollingNumber(text: store.condStr("mileageSurplus"))
                        .font(.system(size: 27, weight: .light))
                        .foregroundStyle(Color.softWhite)
                    Text("km")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dimText)
                }
                Text("续航里程")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
            }
        }
    }

    private var statusText: String {
        guard store.condition != nil else { return "正在连接车辆…" }
        // 离线与数据时间不再显示（Lu 要求移除）；离线时整行隐藏
        switch store.condStr("engineState") {
        case "0": return "已驻车"
        case "-": return "车辆在线"
        default: return "发动机运行中"
        }
    }

    // MARK: 分页图标行（第一页：解锁/上锁/空调/寻车；第二页：后备箱/车窗通风/车况/位置）

    private var iconPages: some View {
        VStack(spacing: 2) {
            TabView(selection: $iconPage) {
                HStack(alignment: .top, spacing: 0) {
                    iconAction(icon: "lock.open.fill", label: "解锁",
                               indicator: bline.doorLockText(store) == "未锁") {
                        bline.lock(store, lock: false)
                    }
                    iconAction(icon: "lock.fill", label: "上锁",
                               indicator: bline.doorLockText(store) == "已锁") {
                        bline.lock(store, lock: true)
                    }
                    iconAction(icon: "fan.fill", label: "空调") { go(.ac) }
                    iconAction(icon: "speaker.wave.3.fill", label: "寻车") {
                        bline.findCar(store)
                    }
                }
                .tag(0)
                HStack(alignment: .top, spacing: 0) {
                    iconAction(icon: "car.rear.fill", label: "后备箱") {
                        bline.tailgate(store)
                    }
                    iconAction(icon: "wind", label: "车窗通风") {
                        bline.windowVent(store)
                    }
                    iconAction(icon: "car.fill", label: "车况") { go(.detail) }
                    iconAction(icon: "location.fill", label: "位置") { go(.location) }
                }
                .tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 84)

            HStack(spacing: 5) {
                ForEach(0..<2, id: \.self) { i in
                    Capsule()
                        .fill(iconPage == i ? Color.softWhite : Color.black.opacity(0.18))
                        .frame(width: iconPage == i ? 14 : 5, height: 3)
                        .animation(.easeInOut(duration: 0.25), value: iconPage)
                }
            }
        }
    }

    private func iconAction(icon: String, label: String, indicator: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 23, weight: .light))
                    .foregroundStyle(Color.softWhite)
                    .frame(height: 28)
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.titanium)
                RoundedRectangle(cornerRadius: 1)
                    .fill(indicator ? Color.softWhite : Color.clear)
                    .frame(width: 18, height: 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 执行反馈（B 线 phase + A 线 doorPhase 两条线各自呈现）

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

    // MARK: 信息行列表

    private var infoList: some View {
        VStack(spacing: 0) {
            infoRow(icon: "thermometer.medium", title: "温度", subtitle: airStateText) { go(.ac) }
            Divider().overlay(Color.hairline)
            infoRow(icon: "location.fill", title: "地点", subtitle: placeText) { go(.location) }
            Divider().overlay(Color.hairline)
            infoRow(icon: "shield.fill", title: "安全性", subtitle: "车控密码保护 · 远程网络控制") { go(.security) }
            Divider().overlay(Color.hairline)
            infoRow(icon: "person.fill", title: "驾驶员", subtitle: "主人") { go(.profile) }
            Divider().overlay(Color.hairline)
            infoRow(icon: "car.fill", title: "车辆信息", subtitle: vehicleInfoText) { go(.detail) }
        }
    }

    private func infoRow(icon: String, title: String, subtitle: String,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .light))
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
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var airStateText: String {
        let v = bline.str("airState", fallback: store)
        if v == "-" { return "—" }
        return v == "0" ? "空调已关闭" : "空调运行中"
    }

    private var placeText: String {
        if let km = locator.distanceKm {
            return "距您 \(String(format: "%.1f", km)) 公里"
        }
        if let addressText { return addressText }
        return store.coordinate == nil ? "暂无定位" : "查看位置"
    }

    private var vehicleInfoText: String {
        let plate = store.session?.plate ?? ""
        let odo = store.condStr("odometer")
        if odo != "-" { return plate.isEmpty ? "总里程 \(odo) km" : "\(plate) · 总里程 \(odo) km" }
        return plate.isEmpty ? "车辆详情" : plate
    }

    // MARK: 地点信息（逆地理编码 + 与车辆距离；均失败静默）

    private var coordKey: String {
        guard let c = store.coordinate else { return "none" }
        return String(format: "%.5f,%.5f", c.latitude, c.longitude)
    }

    private func updatePlaceInfo() async {
        guard let coord = store.coordinate else { return }
        locator.requestDistance(to: coord)
        let location = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location)
        if let placemark = placemarks?.first {
            let parts = [placemark.locality, placemark.subLocality, placemark.thoroughfare]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            if !parts.isEmpty {
                addressText = parts.joined()
            }
        }
    }
}

/// 一次性定位：只为算「我与车的距离」，拒权/失败静默（回退显示地址）。
final class OneShotLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var distanceKm: Double?
    private let manager = CLLocationManager()
    private var target: CLLocationCoordinate2D?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func requestDistance(to coord: CLLocationCoordinate2D) {
        target = coord
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        default:
            break
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedWhenInUse
            || manager.authorizationStatus == .authorizedAlways {
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let me = locations.last, let target else { return }
        let car = CLLocation(latitude: target.latitude, longitude: target.longitude)
        distanceKm = me.distance(from: car) / 1000.0
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 静默：地点行回退显示地址
    }
}
