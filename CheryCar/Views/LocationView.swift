import SwiftUI
import MapKit
import UIKit

/// 位置页 v5：深色极简地图（状态接口 lat/lon）+ 扁平信息行（地址/距离/状态/时间）。
/// 页眉由 MainShellView 提供；无定位数据时优雅空态。
struct LocationView: View {
    @EnvironmentObject private var store: AppStore
    @State private var camera: MapCameraPosition = .automatic
    @State private var addressText: String?
    @StateObject private var locator = OneShotLocation()

    var body: some View {
        VStack(spacing: 0) {
            LastOnlineBar()
                .padding(.vertical, 6)
            if let coord = store.coordinate {
                mapWithInfo(coord)
            } else {
                emptyState
            }
        }
        .onAppear { centerOnCar() }
        .onChange(of: store.condition?["time"] as? String) { _, _ in
            centerOnCar()
            Task { await updatePlaceInfo() }
        }
        .task { await updatePlaceInfo() }
    }

    private func mapWithInfo(_ coord: CLLocationCoordinate2D) -> some View {
        VStack(spacing: 0) {
            Map(position: $camera) {
                Marker(store.session?.carName ?? "我的车辆", systemImage: "car.fill", coordinate: coord)
                    .tint(Color.softWhite)
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .frame(maxHeight: .infinity)

            VStack(spacing: 0) {
                if let addressText {
                    StatusRow(label: "地址", value: addressText)
                    Divider().overlay(Color.hairline)
                }
                if let km = locator.distanceKm {
                    StatusRow(label: "距您", value: String(format: "%.1f 公里", km))
                    Divider().overlay(Color.hairline)
                }
                StatusRow(label: "经纬度",
                          value: String(format: "%.5f, %.5f", coord.latitude, coord.longitude))
                Divider().overlay(Color.hairline)
                StatusRow(label: "车辆状态", value: store.isOnline ? "在线" : "离线",
                          valueColor: store.isOnline ? .mint : .dimText)
                Divider().overlay(Color.hairline)
                StatusRow(label: "数据时间", value: store.condStr("time"))
                navButtons(coord)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.vertical, 6)
        }
    }

    // MARK: 导航到车（调起高德/百度地图 App；没装则走网页版路线）

    private func navButtons(_ coord: CLLocationCoordinate2D) -> some View {
        HStack(spacing: 10) {
            navButton(title: "高德地图导航") { openAmap(coord) }
            navButton(title: "百度地图导航") { openBaidu(coord) }
        }
    }

    private func navButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.softWhite)
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.titanium)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color.tile))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var destName: String {
        (addressText ?? store.session?.carName ?? "我的车辆")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
    }

    /// 高德：坐标就是 GCJ-02，dev=0 原样传
    private func openAmap(_ coord: CLLocationCoordinate2D) {
        let app = "iosamap://path?sourceApplication=CheryCar&dlat=\(coord.latitude)&dlon=\(coord.longitude)&dname=\(destName)&dev=0&t=0"
        let web = "https://uri.amap.com/navigation?to=\(coord.longitude),\(coord.latitude),\(destName)&mode=car&coordinate=gaode&callnative=1"
        openFirst(app: app, web: web)
    }

    /// 百度：目的地要 BD-09 坐标，先把 GCJ-02 换算过去
    private func openBaidu(_ coord: CLLocationCoordinate2D) {
        let bd = gcj02ToBd09(lat: coord.latitude, lon: coord.longitude)
        let app = "baidumap://map/direction?destination=\(bd.lat),\(bd.lon)&coord_type=bd09ll&mode=driving&src=CheryCar"
        let web = "https://api.map.baidu.com/direction?destination=\(bd.lat),\(bd.lon)&mode=driving&output=html&coord_type=bd09ll"
        openFirst(app: app, web: web)
    }

    private func openFirst(app: String, web: String) {
        let ui = UIApplication.shared
        if let u = URL(string: app), ui.canOpenURL(u) {
            ui.open(u)
        } else if let u = URL(string: web) {
            ui.open(u)
        }
    }

    private func gcj02ToBd09(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        let xPi = Double.pi * 3000.0 / 180.0
        let x = lon, y = lat
        let z = sqrt(x * x + y * y) + 0.00002 * sin(y * xPi)
        let theta = atan2(y, x) + 0.000003 * cos(x * xPi)
        return (lat: z * sin(theta) + 0.006, lon: z * cos(theta) + 0.0065)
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

    private func centerOnCar() {
        guard let coord = store.coordinate else { return }
        camera = .region(MKCoordinateRegion(
            center: coord,
            span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)
        ))
    }

    private func updatePlaceInfo() async {
        guard let coord = store.coordinate else { return }
        locator.requestDistance(to: coord)
        // 地址优先高德逆地理（国内地点数据全），拿不到再回退系统解析
        if let a = await AmapAPI.regeocode(lat: coord.latitude, lon: coord.longitude) {
            addressText = a
            return
        }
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
