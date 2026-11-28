import SwiftUI
import CoreLocation

/// 首页（对齐参考视频）：纵向布局、大量留白、无卡片盒子。
/// 顶栏（车名→详情 / 刷新 / 菜单→我的）→ 油量+续航 → 车辆展示区（3D）
/// → 执行反馈 → 主控制区（左启动 / 中大圆解锁 / 右闪灯鸣笛）。
/// 所有数据来自真实状态接口；控制走 A 线（doorState + PIN 流程）。
struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    let go: (ShellPage) -> Void

    @State private var topMode = false

    var body: some View {
        // 首页固定一屏、不滚动：3D 板块铺满全屏做 App 背景（Lu v36 定版），
        // 顶栏 / 状态 / 按钮全部浮在板块上；拖动旋转模型时不带页面滑动（刷新走顶栏按钮）。
        ZStack {
            CarShowcase(onTopModeChange: { topMode = $0 })
                .ignoresSafeArea()
                .entrance(1)
            VStack(spacing: 0) {
                // 俯视页不显示顶栏（车辆名称 + 右上角刷新/菜单按钮都隐藏，Lu v37 定）
                if !topMode {
                    header
                        .entrance(0)
                        .transition(.opacity)
                }
                // 油量/续航只在 3/4 首页显示；俯视模式隐藏
                if !topMode {
                    statusStrip
                        .padding(.top, 22)
                        .entrance(0)
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
                if let err = store.refreshError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.redSoft)
                        .padding(.bottom, 12)
                }
                if topMode {
                    // 俯视模式：底部换成车控面板（淡入 + 上浮，与相机飞行动画同步）
                    ControlPanelView()
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    VStack(spacing: 0) {
                        feedback
                        heroControls
                            .padding(.top, 76)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 10)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .animation(.easeInOut(duration: 0.45), value: topMode)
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

    // MARK: 主控制区（左：闪灯鸣笛 / 中：大圆启动 / 右：解锁-上锁）
    // 启动与闪灯鸣笛已按 Lu 要求「点亮」（正常亮度、可按压）；A 线参数等 Lu 抓包后接通，不做假动作。

    private var heroControls: some View {
        HStack(alignment: .center, spacing: 0) {
            sideButton(icon: "speaker.wave.3.fill", label: "闪灯鸣笛") {}
            Spacer()
            bigStartButton
            Spacer()
            lockSideButton
        }
        .padding(.horizontal, 6)
    }

    /// 大圆主按钮：启动车辆（已点亮；功能等抓包接通）
    private var bigStartButton: some View {
        Button {} label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.hairline, lineWidth: 1)
                    .frame(width: 118, height: 118)
                VStack(spacing: 7) {
                    Image(systemName: "power")
                        .font(.system(size: 38, weight: .light))
                    Text("启动车辆")
                        .font(.system(size: 15, weight: .medium))
                }
                .foregroundStyle(Color.softWhite)
            }
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 右侧解锁/上锁按钮：按当前锁状态切换——已锁显示「解锁」、未锁显示「上锁」，走 A 线 PIN 流程
    private var lockSideButton: some View {
        let locked = doorLockText(store) == "已锁"
        return Button {
            store.requestDoor(lock: !locked)
        } label: {
            sideButtonContent(icon: locked ? "lock.open.fill" : "lock.fill",
                              label: locked ? "解锁" : "上锁")
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func sideButton(icon: String, label: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            sideButtonContent(icon: icon, label: label)
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func sideButtonContent(icon: String, label: String) -> some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .strokeBorder(Color.hairline, lineWidth: 1)
                    .frame(width: 64, height: 64)
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(Color.softWhite)
            }
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.titanium)
        }
        .frame(width: 76)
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
