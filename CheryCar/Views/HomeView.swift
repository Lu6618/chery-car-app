import SwiftUI
import CoreLocation

/// 首页（对齐参考视频）：纵向布局、大量留白、无卡片盒子。
/// 顶栏（车名→详情 / 刷新 / 菜单→我的）→ 油量+续航 → 车辆展示区（3D）
/// → 分页核心图标行 → 执行反馈 → 主控制区（左启动 / 中大圆解锁 / 右闪灯鸣笛）。
/// 所有数据来自真实状态接口；控制走 A 线（doorState + PIN 流程）。
struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    let go: (ShellPage) -> Void

    @State private var iconPage = 0
    @State private var topMode = false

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
                    heroControls
                        .padding(.top, 26)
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

    // MARK: 分页图标行（第一页：解锁/上锁/空调/寻车；第二页：后备箱/车窗通风/车况/位置）

    private var iconPages: some View {
        VStack(spacing: 2) {
            TabView(selection: $iconPage) {
                HStack(alignment: .top, spacing: 0) {
                    iconAction(icon: "lock.open.fill", label: "解锁",
                               indicator: doorLockText(store) == "未锁") {
                        store.requestDoor(lock: false)
                    }
                    iconAction(icon: "lock.fill", label: "上锁",
                               indicator: doorLockText(store) == "已锁") {
                        store.requestDoor(lock: true)
                    }
                    iconAction(icon: "fan.fill", label: "空调") { go(.ac) }
                    iconAction(icon: "square.grid.2x2.fill", label: "车控") { go(.control) }
                }
                .tag(0)
                HStack(alignment: .top, spacing: 0) {
                    iconAction(icon: "car.rear.fill", label: "后备箱", disabled: true) {}
                    iconAction(icon: "wind", label: "车窗通风", disabled: true) {}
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
                            disabled: Bool = false,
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
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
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

    // MARK: 主控制区（左：启动车辆 / 中：大圆解锁-上锁 / 右：闪灯鸣笛）
    // 启动与闪灯鸣笛的 A 线参数尚未解出 —— 按钮先占位标「待开放」，解出后接真功能，不做假动作。

    private var heroControls: some View {
        HStack(alignment: .center, spacing: 0) {
            sideButton(icon: "power", label: "启动车辆", pending: true)
            Spacer()
            bigLockButton
            Spacer()
            sideButton(icon: "speaker.wave.3.fill", label: "闪灯鸣笛", pending: true)
        }
        .padding(.horizontal, 6)
    }

    /// 大圆主按钮：按当前锁状态切换——已锁显示「解锁」、未锁显示「上锁」，走 A 线 PIN 流程
    private var bigLockButton: some View {
        let locked = doorLockText(store) == "已锁"
        return Button {
            store.requestDoor(lock: !locked)
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Color.hairline, lineWidth: 1)
                    .frame(width: 118, height: 118)
                VStack(spacing: 8) {
                    Image(systemName: locked ? "lock.open.fill" : "lock.fill")
                        .font(.system(size: 38, weight: .light))
                    Text(locked ? "解锁" : "上锁")
                        .font(.system(size: 15, weight: .medium))
                }
                .foregroundStyle(Color.softWhite)
            }
            .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func sideButton(icon: String, label: String, pending: Bool) -> some View {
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
            if pending {
                Text("待开放")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.dimText)
            }
        }
        .frame(width: 76)
        .opacity(pending ? 0.4 : 1)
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
