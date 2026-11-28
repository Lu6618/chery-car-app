import SwiftUI
import CoreLocation

/// 首页（对齐参考视频）：纵向布局、大量留白、无卡片盒子。
/// 顶栏（车名→详情 / 设置）→ 油量+续航 → 车辆展示区（3D）
/// → 执行反馈 → 主控制区（左启动 / 中大圆解锁 / 右闪灯鸣笛）。
/// 所有数据来自真实状态接口；控制走 A 线（doorState + PIN 流程）。
struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    let go: (ShellPage) -> Void
    /// 首页是否在最前（v50 壳层常驻）：被子页盖住时透传给展示区暂停 3D 渲染
    var isActive: Bool = true
    // 订阅背景色（v53）：v50 首页常驻后不再重建，改主题色时靠这里触发整棵首页重绘，
    // 让前景 token（softWhite / titanium / hairline）跟着新底色翻转；不订阅的子视图会
    // 停在旧主题色上——白底时车控面板白字白图标几乎看不见（Lu 实测）
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.white.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"

    @State private var topMode = false

    var body: some View {
        // 首页固定一屏、不滚动：3D 板块铺满全屏做 App 背景（Lu v36 定版），
        // 顶栏 / 状态 / 按钮全部浮在板块上；拖动旋转模型时不带页面滑动。
        ZStack {
            CarShowcase(onTopModeChange: { topMode = $0 }, isActive: isActive)
                .ignoresSafeArea()
                .entrance(1)
            VStack(spacing: 0) {
                // 俯视页不显示顶栏（车辆名称 + 右上角设置按钮都隐藏，Lu v37 定）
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
                        quickNavRow
                        heroControls
                            .padding(.top, 12)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 10)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .animation(.easeInOut(duration: 0.35), value: topMode)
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
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            Spacer()
            // 设置键：液态玻璃圆钮 + 44pt 命中区（v48，治点不准/点空穿透到 3D 视图）
            GlassIconButton(systemName: "gearshape") { go(.settings) }
        }
    }

    /// 完整具体车型号（如「艾瑞泽8高能版2.0T」）
    private var modelName: String {
        let raw = store.session?.carName ?? ""
        return raw.isEmpty ? "艾瑞泽8高能版2.0T" : fullModelName(raw)
    }

    // MARK: 油量 + 续航状态卡（Lu v44 美化：整块圆角卡——油量带量条 / 续航 / 驻车状态）

    // v60：整卡等宽平分、各自居中（Lu 定：此前油量组带长量条占近半宽，
    // 平均油耗被挤到右边贴边）。四格 = 油量 / 续航 / 平均油耗 / 车辆状态；
    // 第四格锁车时「已驻车」常显（Lu 定，不再随离线隐藏）。
    private var statusStrip: some View {
        HStack(spacing: 0) {
            fuelGroup
                .frame(maxWidth: .infinity)
            Divider().overlay(Color.hairline).frame(height: 30)
            rangeGroup
                .frame(maxWidth: .infinity)
            Divider().overlay(Color.hairline).frame(height: 30)
            ecoGroup
                .frame(maxWidth: .infinity)
            Divider().overlay(Color.hairline).frame(height: 30)
            statusGroup
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
    }

    private var fuelGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Image(systemName: "fuelpump.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.titanium)
                RollingNumber(text: store.condStr("oilSurplus"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("% 油量")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.hairline).frame(height: 3.5)
                    if let pct = Double(store.condStr("oilSurplus")) {
                        Capsule()
                            .fill(pct < 20 ? Color.amberSoft : Color.mint)
                            .frame(width: g.size.width * CGFloat(min(max(pct, 0), 100)) / 100, height: 3.5)
                    }
                }
            }
            .frame(width: 76, height: 3.5)
        }
    }

    private var rangeGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                RollingNumber(text: store.condStr("mileageSurplus"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("km")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            Text("续航里程")
                .font(.system(size: 10))
                .foregroundStyle(Color.dimText)
        }
    }

    private var ecoGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                RollingNumber(text: store.condStr("averageFuel"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("L/100km")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            Text("平均油耗")
                .font(.system(size: 10))
                .foregroundStyle(Color.dimText)
        }
    }

    // 第四格：车辆状态。锁车（doorLock=0）且发动机熄火 → 「已驻车」常显（Lu 定）
    private var statusGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(spacing: 5) {
                BreathingDot(active: store.isOnline)
                Text(cellStatusText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            Text("车辆状态")
                .font(.system(size: 10))
                .foregroundStyle(Color.dimText)
        }
    }

    private var cellStatusText: String {
        guard store.condition != nil else { return "连接中" }
        let engine = store.condStr("engineState")
        if engine != "0" && engine != "-" { return "发动机运行中" }
        return store.condStr("doorLock") == "0" ? "已驻车" : "已解锁"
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

    // MARK: 快捷入口行（Lu v58 追加：主控制坞上方两枚——车辆位置 / 行程记录）

    private var quickNavRow: some View {
        HStack(spacing: 10) {
            quickNavButton(icon: "location.fill", label: "车辆位置") { go(.location) }
            quickNavButton(icon: "map", label: "行程记录") { go(.trips) }
        }
    }

    private func quickNavButton(icon: String, label: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .light))
                    .foregroundStyle(Color.titanium)
                Text(label)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.softWhite)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color.tile))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 主控制区（左：闪灯鸣笛 / 中：大圆启动 / 右：解锁-上锁）
    // 启动已接通（A 线 engineState 命令，2026-11-28 抓包实证，走 PIN 流程）；闪灯鸣笛已按 Lu 要求
    // 「点亮」（正常亮度、可按压），参数仍待 Lu 抓包后接通，不做假动作。

    private var heroControls: some View {
        HStack(alignment: .center, spacing: 0) {
            sideButton(icon: "speaker.wave.3.fill", label: "闪灯鸣笛") {}
            Spacer()
            bigStartButton
            Spacer()
            lockSideButton
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        // 底座坞（Lu v44 美化）：三键收进一块浮岛面板，填充圆 + 渐变，不再是三个光圈飘着
        .background(RoundedRectangle(cornerRadius: 32).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 32).strokeBorder(Color.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 16, y: 8)
    }

    /// 大圆主按钮：启动车辆 / 熄火——按当前发动机状态切换（engineState 为 "0" 或无数据 = 点按启动，
    /// 否则点按熄火），走 A 线 PIN 流程；主文案保持「启动车辆」。
    private var bigStartButton: some View {
        Button {
            let es = store.condStr("engineState")
            store.requestEngine(start: es == "0" || es == "-")
        } label: {
            VStack(spacing: 7) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [Color.softWhite.opacity(0.20), Color.softWhite.opacity(0.05)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 84, height: 84)
                    Circle()
                        .strokeBorder(Color.hairline, lineWidth: 1)
                        .frame(width: 84, height: 84)
                    Image(systemName: "power")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(Color.softWhite)
                }
                Text("启动车辆")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.titanium)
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
        VStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Color.softWhite.opacity(0.14), Color.softWhite.opacity(0.04)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 58, height: 58)
                Circle()
                    .strokeBorder(Color.hairline, lineWidth: 1)
                    .frame(width: 58, height: 58)
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .light))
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
