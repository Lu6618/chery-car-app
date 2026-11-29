import SwiftUI
import MapKit
import UIKit
import CoreLocation

/// 位置页 v127（Lu 04:14 定版）：地图（车辆标注 + 按钮触发的我的位置蓝点/实时跟随）
/// + 底部六模块（2 列 × 3 行：停放地址 / 直连距离 / 经纬度 / 车辆状态 / 导航到车 / 鸣笛闪灯）。
/// 我的位置默认不显示：点地图右下角定位按钮才亮蓝点并跟随（Lu 04:15 修正）。
/// v131（Lu 04:50）：权限申请提前到进页面——未决定时进页面就弹系统申请。
/// v132（Lu 04:51，最终口径）：直连距离不归按钮管——授权后定位在页面期间常跑
/// 专供算距离，距离模块一直实时显示（没权限/被拒才显「—」）；定位按钮只管地图
/// 展示：不点 → 只有车（无蓝点/无路线/不跟随），点了 → 蓝点 + 路线 + 跟随出现。
/// v133（Lu 04:52）：我的位置带方向——展示激活期间开启 heading 更新，我的位置标记
/// 改自绘（浅蓝扇形方向锥 + 蓝点），锥体按真北朝向实时旋转（已扣地图相机朝向，
/// 地图本身保持北向上不旋转）；朝向无效/无数据时隐藏锥体，不乱指。距离不依赖朝向。
/// v128（Lu 04:24）：路线规划完成时地图自动框住整条路线（包围盒 + 四周 60pt 留白，
/// 近放大远缩小）；重新框图克制——包围盒明显变化或我的位置接近视野边缘才重框；
/// 路线清除/关定位后恢复 v127 取景（车居中 + followToken 跟随逻辑不变）。
/// v130（Lu 04:47）：「距离您」改名「直连距离」——主值恒为直线距离（路线算出后也不再
/// 切换成路线距离）；副文案只留路线预计时间并标注方式（步行约/驾车约 X 分钟），
/// 无路线/兜底时副文案为空。
/// 距离同帧口径：车辆坐标是接口原值（GCJ 口径、原值直绘 MapKit），我的位置取
/// MKMapView.userLocation.coordinate —— MapKit 显示帧坐标（国内已做 GCJ 偏移），
/// 与车辆标注同帧计算；绝不拿 CLLocationManager 的 WGS-84 原始 GPS 混算。
struct LocationView: View {
    @EnvironmentObject private var store: AppStore
    @StateObject private var follow = UserFollowController()
    @StateObject private var router = RoutePlanner()
    @State private var addressText: String?
    @State private var followToken = 0
    @State private var navOptions: [NavOption] = []
    @State private var showNavSheet = false

    var body: some View {
        VStack(spacing: 0) {
            LastOnlineBar()
                .padding(.vertical, 6)
            if let coord = store.coordinate {
                mapWithModules(coord)
            } else {
                emptyState
            }
        }
        .onChange(of: follow.isActive) { _, active in
            if active {
                followToken += 1
                // v133：展示激活才开 heading（方向锥的数据源）；距离不依赖它
                follow.startHeading()
            }
        }
        .onDisappear { follow.stopHeading() }
        .onChange(of: store.condition?["time"] as? String) { _, _ in
            Task { await updateAddress() }
            // 车辆位置若变化，路线跟着重算（consider 内有目的地变化判定）
            if let me = follow.userCoordinate, let car = store.coordinate {
                router.consider(origin: me, destination: car, active: follow.isActive)
            }
        }
        .task {
            // v131：进页面先把定位权限申请弹掉（未决定时），显示仍等点定位按钮
            follow.requestPermissionIfNeeded()
            await updateAddress()
        }
        .confirmationDialog("导航到车", isPresented: $showNavSheet, titleVisibility: .visible) {
            ForEach(navOptions) { opt in
                Button(opt.name) { openNav(opt) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(navOptions.isEmpty ? "未检测到已安装的导航应用" : "选择导航应用")
        }
    }

    // MARK: 地图 + 六模块

    private func mapWithModules(_ coord: CLLocationCoordinate2D) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                LiveCarMap(
                    car: coord,
                    carTitle: store.session?.carName ?? "我的车辆",
                    feedUser: follow.isAuthorized,
                    displayUser: follow.isActive,
                    headingDegrees: follow.headingDegrees,
                    followToken: followToken,
                    routePolyline: follow.isActive ? router.polyline : nil,
                    routeVersion: router.version,
                    routeIsFallback: router.isFallback,
                    onUserLocation: { c in
                        follow.updateUserCoordinate(c)
                        // 节流重算在 RoutePlanner 内（移动 >50m 或目的地变化才重规划）
                        if let car = store.coordinate {
                            router.consider(origin: c, destination: car, active: follow.isActive)
                        }
                    }
                )
                .frame(maxHeight: .infinity)

                locateButton
                    .padding(.trailing, 14)
                    .padding(.bottom, 14)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                infoModule(label: "停放地址", value: addressText ?? coordText(coord), lineLimit: 2)
                infoModule(label: "直连距离", value: distanceText, sub: distanceSubText)
                infoModule(label: "经纬度", value: coordText(coord), fontSize: 13, lineLimit: 2)
                infoModule(label: "车辆状态", value: vehicleStatusText)
                actionModule(icon: "arrow.triangle.turn.up.right.diamond.fill",
                             title: "导航到车", sub: "选择导航应用") {
                    navOptions = NavOption.installed(for: coord, destName: destName)
                    showNavSheet = true
                }
                actionModule(icon: "speaker.wave.2.fill",
                             title: "鸣笛闪灯", sub: "闪灯鸣笛寻车") {
                    store.requestFindCar()
                }
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 10)

            findCarFeedback
                .padding(.horizontal, Space.pagePad)
                .padding(.top, 6)
                .padding(.bottom, 6)
        }
    }

    /// 定位按钮（Lu 04:15）：默认态点它才开始定位；已激活时再点 = 重新跟随我的位置。
    private var locateButton: some View {
        Button {
            if follow.isActive {
                followToken += 1
            } else {
                follow.activate()
            }
        } label: {
            Image(systemName: follow.isActive ? "location.fill" : "location")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(follow.isActive ? Color.mint : Color.softWhite)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.tile.opacity(0.92)))
                .overlay(Circle().strokeBorder(Color.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 鸣笛闪灯的执行反馈：与首页同一条 PhaseFeedbackLine（doorPhase 同源）。
    @ViewBuilder
    private var findCarFeedback: some View {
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

    // MARK: 模块（样式与详情页模块同语言：tile 底 + 圆角 14 + 标签/主值两层）

    private func infoModule(label: String, value: String, sub: String? = nil, fontSize: CGFloat = 14, lineLimit: Int = 1) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
            Text(value)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(Color.softWhite)
                .lineLimit(lineLimit)
            if let sub {
                Text(sub)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 84, maxHeight: 84, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
    }

    private func actionModule(icon: String, title: String, sub: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.titanium)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
                Text(sub)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 84, maxHeight: 84, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 文案口径

    private func coordText(_ coord: CLLocationCoordinate2D) -> String {
        String(format: "%.6f, %.6f", coord.latitude, coord.longitude)
    }

    /// 距离格式（Lu 定死）：< 1 公里用米、≥ 1 公里用公里（1 位小数）。
    /// 口径（v130 主值 + v132 门控，Lu 04:47/04:51）：主值恒为直线距离（同帧：显示帧
    /// userLocation 对车辆原值坐标），随我移动实时更新，路线算出后也不切换成路线距离；
    /// 进页面授权后定位常跑专供算距离，数值一直显示、不依赖定位按钮；
    /// 没权限 / 被拒 / 尚无坐标 → 「—」。
    private var distanceText: String {
        guard let me = follow.userCoordinate, let car = store.coordinate else { return "—" }
        let d = CLLocation(latitude: me.latitude, longitude: me.longitude)
            .distance(from: CLLocation(latitude: car.latitude, longitude: car.longitude))
        return formatDistance(d)
    }

    /// 副文案（v130）：只留当前路线的预计时间并标注方式（步行约/驾车约）；
    /// 路线归定位按钮门控——无路线、路线未算出或失败兜底时为空。
    private var distanceSubText: String? {
        guard follow.userCoordinate != nil else { return nil }
        guard !router.isFallback, let walking = router.isWalkingRoute,
              let eta = router.etaSeconds, eta > 0 else { return nil }
        let mode = walking ? "步行" : "驾车"
        let mins = Int((eta / 60).rounded())
        if mins < 60 { return "\(mode)约 \(max(mins, 1)) 分钟" }
        let h = mins / 60, m = mins % 60
        return m == 0 ? "\(mode)约 \(h) 小时" : "\(mode)约 \(h) 小时 \(m) 分钟"
    }

    private func formatDistance(_ meters: Double) -> String {
        if meters < 1000 { return "\(Int(meters.rounded())) 米" }
        return String(format: "%.1f 公里", meters / 1000.0)
    }

    /// 与首页状态卡「车辆状态」同口径（HomeView.cellStatusText）。
    private var vehicleStatusText: String {
        guard store.condition != nil else { return "连接中" }
        let engine = store.condStr("engineState")
        if engine != "0" && engine != "-" { return "发动机运行中" }
        return store.condStr("doorLock") == "0" ? "已驻车" : "已解锁"
    }

    private var destName: String {
        (addressText ?? store.session?.carName ?? "我的车辆")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
    }

    private func openNav(_ opt: NavOption) {
        let ui = UIApplication.shared
        if let u = URL(string: opt.url) {
            ui.open(u) { ok in
                if !ok, let fb = opt.fallback, let fu = URL(string: fb) {
                    ui.open(fu)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "location.slash")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Color.dimText)
            Text("暂无定位数据")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            Text("车辆上报位置后，这里会显示地图定位")
                .font(.system(size: 13))
                .foregroundStyle(Color.dimText)
            Button("刷新状态") { Task { await store.refresh() } }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.softWhite)
                .padding(.top, 4)
                .buttonStyle(PressableButtonStyle())
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    /// 停放地址：高德反查优先（AmapAPI）→ CLGeocoder 兜底（PlaceName 已封装此链）；
    /// 都失败 addressText 保持 nil，模块回退显示经纬度（不假造地址）。
    private func updateAddress() async {
        guard let coord = store.coordinate else { return }
        if let a = await PlaceName.resolve(lat: coord.latitude, lon: coord.longitude) {
            addressText = a
        }
    }
}

// MARK: - 导航选项（只列已安装的：URL scheme 探测，依赖 LSApplicationQueriesSchemes）

private struct NavOption: Identifiable {
    let id: String
    let name: String
    let url: String
    var fallback: String? = nil

    /// 坐标系：车辆坐标本身就是 GCJ 口径（与 MapKit 国内显示帧一致）。
    /// 苹果地图国内底图同为 GCJ，原值直传；高德 dev=0 = GCJ 原值；百度用
    /// coord_type=gcj02 声明原值口径（不再手工换算 BD-09）；腾讯原生 GCJ。
    static func installed(for coord: CLLocationCoordinate2D, destName: String) -> [NavOption] {
        let ui = UIApplication.shared
        let lat = coord.latitude, lon = coord.longitude
        var out: [NavOption] = []
        if let probe = URL(string: "maps://"), ui.canOpenURL(probe) {
            out.append(NavOption(
                id: "apple", name: "苹果地图",
                url: "maps://?daddr=\(lat),\(lon)&dirflg=d",
                fallback: "https://maps.apple.com/?daddr=\(lat),\(lon)&dirflg=d"))
        }
        if let probe = URL(string: "iosamap://"), ui.canOpenURL(probe) {
            out.append(NavOption(
                id: "amap", name: "高德地图",
                url: "iosamap://path?sourceApplication=RuiYunZhiXing&dlat=\(lat)&dlon=\(lon)&dname=\(destName)&dev=0&t=0"))
        }
        if let probe = URL(string: "baidumap://"), ui.canOpenURL(probe) {
            out.append(NavOption(
                id: "baidu", name: "百度地图",
                url: "baidumap://map/direction?destination=\(lat),\(lon)&coord_type=gcj02&mode=driving&src=RuiYunZhiXing"))
        }
        if let probe = URL(string: "qqmap://"), ui.canOpenURL(probe) {
            let appName = "瑞云智行".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            out.append(NavOption(
                id: "qqmap", name: "腾讯地图",
                url: "qqmap://map/routeplan?type=drive&tocoord=\(lat),\(lon)&to=\(destName)&referer=\(appName)"))
        }
        return out
    }
}

// MARK: - 我的位置（进页面申请权限；距离 feed 常开、地图展示归按钮门控）

/// 只负责授权与激活状态；蓝点与坐标由 MKMapView 提供（显示帧），本类不取原始 GPS。
/// v132 拆分：isAuthorized 管距离 feed（授权后坐标常供算距离），isActive 管地图展示
/// （蓝点/路线/跟随，归定位按钮），两者互不绑死。
final class UserFollowController: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var isActive = false
    @Published var userCoordinate: CLLocationCoordinate2D?
    @Published var authorization: CLAuthorizationStatus
    /// v133：设备朝向（真北，度）；无效/无数据 = nil（方向锥隐藏，不乱指）
    @Published var headingDegrees: Double?

    /// 是否已授权——距离 feed 的开关：授权后页面期间定位常跑供算距离，与按钮无关。
    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    private let manager = CLLocationManager()
    private var wantsActivation = false

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
    }

    /// 进页面时调用（v131，Lu 04:50）：权限未决定就先弹系统申请，但**不**激活显示——
    /// 蓝点/跟随/路线/距离仍等点定位按钮（activate）才开；授权回调因 wantsActivation
    /// 为 false 不会顺带激活。已决定（授权/被拒）则什么都不做，不重复弹。
    func requestPermissionIfNeeded() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    /// 点定位按钮：未决定 → 申请权限（授权回调里激活）；已授权 → 立即激活；
    /// 被拒/受限 → 保持未激活（距离显「—」，不反复弹窗）。
    func activate() {
        switch manager.authorizationStatus {
        case .notDetermined:
            wantsActivation = true
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            isActive = true
        default:
            break
        }
    }

    /// v133：展示激活后开启 heading 更新（方向锥数据源）；离开页面/停用时关闭。
    func startHeading() {
        guard CLLocationManager.headingAvailable() else { return }
        manager.startUpdatingHeading()
    }

    func stopHeading() {
        manager.stopUpdatingHeading()
        headingDegrees = nil
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // 只认真北有效值：精度无效或真北不可用 → nil，锥体隐藏而不是乱指
        guard newHeading.headingAccuracy >= 0, newHeading.trueHeading >= 0 else {
            headingDegrees = nil
            return
        }
        headingDegrees = newHeading.trueHeading
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        if wantsActivation {
            if authorization == .authorizedWhenInUse || authorization == .authorizedAlways {
                isActive = true
            }
            wantsActivation = false
        }
    }

    func updateUserCoordinate(_ coord: CLLocationCoordinate2D) {
        userCoordinate = coord
    }
}

// MARK: - 路线规划（MKDirections：我 → 车）

/// 激活定位后自动规划：直线距离 < 1.5km 走步行、≥ 1.5km 走驾车（阈值口径）。
/// 节流：我的位置移动 > 50m 或车辆位置变化才重算，不逐 tick 请求。
/// 失败兜底：两点虚线直线 + 直线距离（isFallback），页面不报错不空白。
final class RoutePlanner: ObservableObject {
    @Published var polyline: MKPolyline?
    @Published var isFallback = false
    /// 路线距离（成功 = 路线实际距离；兜底 = 直线距离；未算出 = nil）
    @Published var distanceMeters: Double?
    @Published var etaSeconds: TimeInterval?
    /// 当前成功路线的方式（true = 步行、false = 驾车；无成功路线 = nil），供副文案标注
    @Published var isWalkingRoute: Bool?
    @Published var version = 0

    private var lastOrigin: CLLocationCoordinate2D?
    private var lastDestination: CLLocationCoordinate2D?
    private var current: MKDirections?

    private static func dist(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    func consider(origin: CLLocationCoordinate2D, destination: CLLocationCoordinate2D, active: Bool) {
        guard active else { return }
        if let lo = lastOrigin, let ld = lastDestination,
           Self.dist(origin, lo) < 50, Self.dist(destination, ld) < 10 {
            return // 移动不足 50m 且目的地没变：不重算
        }
        plan(origin: origin, destination: destination)
    }

    private func plan(origin: CLLocationCoordinate2D, destination: CLLocationCoordinate2D) {
        lastOrigin = origin
        lastDestination = destination
        current?.cancel()
        let straight = Self.dist(origin, destination)
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        let walking = straight < 1500
        req.transportType = walking ? .walking : .automobile
        let dir = MKDirections(request: req)
        current = dir
        dir.calculate { [weak self] resp, _ in
            guard let self else { return }
            // 已被更新的规划取代时丢弃旧结果（防取消竞态覆盖）
            guard let lo = self.lastOrigin, let ld = self.lastDestination,
                  Self.dist(origin, lo) < 1, Self.dist(destination, ld) < 1 else { return }
            if let route = resp?.routes.first {
                self.polyline = route.polyline
                self.isFallback = false
                self.distanceMeters = route.distance
                self.etaSeconds = route.expectedTravelTime
                self.isWalkingRoute = walking
            } else {
                self.polyline = MKPolyline(coordinates: [origin, destination], count: 2)
                self.isFallback = true
                self.distanceMeters = straight
                self.etaSeconds = nil
                self.isWalkingRoute = nil
            }
            self.version += 1
        }
    }
}

// MARK: - 地图（MKMapView 包装：车辆标注 + 系统蓝点 + 跟随）

/// 用 MKMapView 而非 SwiftUI Map：需要 userLocation 的显示帧坐标算距离，
/// 以及 setUserTrackingMode 的精确跟随控制。
private struct LiveCarMap: UIViewRepresentable {
    let car: CLLocationCoordinate2D
    let carTitle: String
    /// v132：坐标 feed 开关（已授权即开，showsUserLocation 常开供算直连距离）
    let feedUser: Bool
    /// v132：地图展示开关（定位按钮：蓝点显隐 + 路线 + 跟随）
    let displayUser: Bool
    /// v133：设备朝向（真北，度；nil = 锥体隐藏）
    let headingDegrees: Double?
    let followToken: Int
    let routePolyline: MKPolyline?
    let routeVersion: Int
    let routeIsFallback: Bool
    var onUserLocation: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onUserLocation: onUserLocation)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mv = MKMapView()
        mv.delegate = context.coordinator
        mv.mapType = .mutedStandard
        mv.pointOfInterestFilter = .excludingAll
        mv.showsUserLocation = false
        let ann = MKPointAnnotation()
        ann.coordinate = car
        ann.title = carTitle
        mv.addAnnotation(ann)
        context.coordinator.annotation = ann
        mv.setRegion(MKCoordinateRegion(
            center: car,
            span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)
        ), animated: false)
        return mv
    }

    func updateUIView(_ mv: MKMapView, context: Context) {
        context.coordinator.onUserLocation = onUserLocation
        let coord = context.coordinator
        if let ann = coord.annotation {
            let moved = ann.coordinate.latitude != car.latitude || ann.coordinate.longitude != car.longitude
            if moved {
                ann.coordinate = car
                // 未跟随我的位置时，车辆位置变化才重新居中到车（跟随中不抢镜头；
                // v128：路线显示中镜头归路线框图管，同样不抢）
                if mv.userTrackingMode == .none, coord.routeOverlay == nil {
                    mv.setRegion(MKCoordinateRegion(
                        center: car,
                        span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)
                    ), animated: true)
                }
            }
            if ann.title != carTitle { ann.title = carTitle }
        }
        if mv.showsUserLocation != feedUser {
            mv.showsUserLocation = feedUser
        }
        // v132：蓝点显隐只归按钮（displayUser）管——feed 开着时坐标照常回传算距离，
        // 蓝点视图强制隐藏/显示（didUpdate 里也会持续执行，防止视图晚创建时漏网）
        coord.userDotHidden = !displayUser
        coord.lastHeading = headingDegrees
        if let uv = mv.view(for: mv.userLocation) {
            uv.isHidden = !displayUser
            // v133：方向锥跟随最新朝向（扣掉地图相机朝向，地图本身不旋转）
            (uv as? UserLocationView)?.setHeading(headingDegrees, cameraHeading: mv.camera.heading)
        }
        // followToken 每 +1 才重新进入跟随（用户手动拖图后不被反复拉回）
        if followToken != coord.lastFollowToken {
            coord.lastFollowToken = followToken
            // v128：重新跟随 → 清框图记忆，下一次路线结果按首次规划重新框图
            coord.framedBoundingRect = nil
            if displayUser {
                mv.setUserTrackingMode(.follow, animated: true)
            }
        }
        // 路线 overlay：version 变化才替换（实线路线 / 虚线兜底）
        if routeVersion != coord.lastRouteVersion {
            coord.lastRouteVersion = routeVersion
            if let old = coord.routeOverlay {
                mv.removeOverlay(old)
                coord.routeOverlay = nil
            }
            if let line = routePolyline {
                coord.routeOverlay = line
                coord.routeIsFallback = routeIsFallback
                mv.addOverlay(line)
                // v128：新路线结果到达才框图（规划中不动镜头，不提前乱跳）
                coord.frameRouteIfNeeded(mv, line: line, showsUser: displayUser)
            } else {
                // v128：路线清除 → 清框图记忆，取景恢复 v127 口径
                coord.framedBoundingRect = nil
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var annotation: MKPointAnnotation?
        var lastFollowToken = 0
        var lastRouteVersion = 0
        var routeOverlay: MKPolyline?
        var routeIsFallback = false
        /// v128：上一次框图所用的路线包围盒（已做最小尺寸扩张），供重框判据比对；nil = 尚未框过图
        var framedBoundingRect: MKMapRect?
        /// v132：蓝点是否隐藏（按钮未点时坐标 feed 照常跑算距离，但蓝点不显示）
        var userDotHidden = true
        /// v133：最新朝向（真北，度），供标记视图创建/更新时套用
        var lastHeading: Double?
        var onUserLocation: (CLLocationCoordinate2D) -> Void

        init(onUserLocation: @escaping (CLLocationCoordinate2D) -> Void) {
            self.onUserLocation = onUserLocation
        }

        func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
            let c = userLocation.coordinate
            guard CLLocationCoordinate2DIsValid(c), !(c.latitude == 0 && c.longitude == 0) else { return }
            if let uv = mapView.view(for: userLocation) {
                uv.isHidden = userDotHidden
                (uv as? UserLocationView)?.setHeading(lastHeading, cameraHeading: mapView.camera.heading)
            }
            onUserLocation(c)
        }

        // MARK: v128 路线自动框图

        /// 新路线结果到达时调用（规划中不动镜头，新路线算出才动）。
        /// 重新框图判据（克制，三者满足其一才动镜头）：
        /// ① 首次规划出路线（framedBoundingRect == nil）→ 必框；
        /// ② 包围盒明显变化：新包围盒宽或高相对上次框图超出 [0.7, 1.4] 倍区间；
        /// ③ 我的位置接近当前视野边缘：蓝点落进可见区域外圈 15% 边带或已出界。
        /// 都不满足则保持当前镜头——重算节流（移动 >50m）照旧，但不每 50m 跳一次缩放。
        func frameRouteIfNeeded(_ mv: MKMapView, line: MKPolyline, showsUser: Bool) {
            let rect = Self.framingRect(of: line)
            var shouldFrame = false
            if let last = framedBoundingRect {
                let w = rect.size.width / max(last.size.width, 1)
                let h = rect.size.height / max(last.size.height, 1)
                if w < 0.7 || w > 1.4 || h < 0.7 || h > 1.4 {
                    shouldFrame = true
                } else if showsUser, Self.userNearEdge(mv) {
                    shouldFrame = true
                }
            } else {
                shouldFrame = true
            }
            guard shouldFrame else { return }
            framedBoundingRect = rect
            // 框图与跟随互斥：先退出跟随，镜头由框图接管（路线清除/关定位后恢复 v127 跟随口径）
            if mv.userTrackingMode != .none {
                mv.setUserTrackingMode(.none, animated: false)
            }
            mv.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 60, left: 60, bottom: 60, right: 60), animated: true)
        }

        /// 路线包围盒（虚线兜底即我与车两点）；起终点过近时扩到最小尺寸，避免退化缩放。
        private static func framingRect(of line: MKPolyline) -> MKMapRect {
            var rect = line.boundingMapRect
            let minSize: Double = 2500 // MapPoint，约数百米量级
            if rect.size.width < minSize {
                rect = rect.insetBy(dx: -(minSize - rect.size.width) / 2, dy: 0)
            }
            if rect.size.height < minSize {
                rect = rect.insetBy(dx: 0, dy: -(minSize - rect.size.height) / 2)
            }
            return rect
        }

        /// 我的位置是否已接近当前可见区域边缘（进入外圈 15% 边带或已出界）。
        private static func userNearEdge(_ mv: MKMapView) -> Bool {
            let c = mv.userLocation.coordinate
            guard CLLocationCoordinate2DIsValid(c), !(c.latitude == 0 && c.longitude == 0) else { return false }
            let visible = mv.visibleMapRect
            let inner = visible.insetBy(dx: visible.size.width * 0.15, dy: visible.size.height * 0.15)
            return !inner.contains(MKMapPoint(c))
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation {
                // v133：自绘我的位置标记（方向锥 + 蓝点）；初始显隐/朝向与当前状态对齐
                let id = "userLocation"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? UserLocationView)
                    ?? UserLocationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                view.isHidden = userDotHidden
                view.setHeading(lastHeading, cameraHeading: mapView.camera.heading)
                return view
            }
            let id = "carMarker"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
            view.annotation = annotation
            view.canShowCallout = true
            view.displayPriority = .required
            view.glyphImage = UIImage(systemName: "car.fill")
            view.glyphTintColor = .white
            view.markerTintColor = UIColor(red: 0.15, green: 0.15, blue: 0.17, alpha: 1)
            return view
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: line)
            if routeIsFallback {
                renderer.strokeColor = .systemGray
                renderer.lineWidth = 3
                renderer.lineDashPattern = [2, 6]
            } else {
                renderer.strokeColor = .systemBlue
                renderer.lineWidth = 5
            }
            return renderer
        }
    }
}

// MARK: - 我的位置标记（v133：方向锥 + 蓝点，自绘）

/// 浅蓝扇形方向锥（绕中心旋转）+ 光晕 + 蓝点一体。锥体只在有有效真北朝向时出现，
/// 无效/无数据时淡出隐藏，不乱指；旋转已扣地图相机朝向，地图保持北向上。
private final class UserLocationView: MKAnnotationView {
    private let coneView = UIImageView(image: UserLocationView.makeConeImage())
    private let haloView = UIView()
    private let dotView = UIView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 76, height: 76)
        canShowCallout = false
        displayPriority = .required
        backgroundColor = .clear

        haloView.frame = CGRect(x: 18, y: 18, width: 40, height: 40)
        haloView.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.15)
        haloView.layer.cornerRadius = 20
        addSubview(haloView)

        coneView.frame = bounds
        coneView.alpha = 0
        addSubview(coneView)

        dotView.frame = CGRect(x: 28, y: 28, width: 20, height: 20)
        dotView.backgroundColor = .systemBlue
        dotView.layer.cornerRadius = 10
        dotView.layer.borderWidth = 3
        dotView.layer.borderColor = UIColor.white.cgColor
        dotView.layer.shadowColor = UIColor.black.cgColor
        dotView.layer.shadowOpacity = 0.3
        dotView.layer.shadowRadius = 3
        dotView.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(dotView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 朝向（真北，度）→ 锥体旋转；先扣地图相机朝向，剩余即屏幕上的指向。
    /// 朝向为 nil（无效/无数据）时淡出锥体。
    func setHeading(_ heading: Double?, cameraHeading: Double) {
        guard let heading else {
            if coneView.alpha != 0 {
                UIView.animate(withDuration: 0.25) { self.coneView.alpha = 0 }
            }
            return
        }
        if coneView.alpha != 1 {
            UIView.animate(withDuration: 0.25) { self.coneView.alpha = 1 }
        }
        let rad = CGFloat((heading - cameraHeading) * .pi / 180)
        coneView.transform = CGAffineTransform(rotationAngle: rad)
    }

    /// 方向锥图：以中心为原点、指向上（北）的 60° 扇形，浅蓝径向渐变（中心浓、边缘透明）。
    private static func makeConeImage() -> UIImage {
        let size: CGFloat = 76
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let center = CGPoint(x: size / 2, y: size / 2)
            let radius: CGFloat = 36
            let path = UIBezierPath()
            path.move(to: center)
            path.addArc(withCenter: center, radius: radius,
                        startAngle: -.pi / 2 - .pi / 6, endAngle: -.pi / 2 + .pi / 6,
                        clockwise: true)
            path.close()
            cg.addPath(path.cgPath)
            cg.clip()
            let colors = [UIColor.systemBlue.withAlphaComponent(0.40).cgColor,
                          UIColor.systemBlue.withAlphaComponent(0.0).cgColor] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: colors, locations: [0, 1]) {
                cg.drawRadialGradient(grad, startCenter: center, startRadius: 4,
                                      endCenter: center, endRadius: radius, options: [])
            }
        }
    }
}
