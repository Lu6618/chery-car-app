import SwiftUI
import MapKit

/// 位置页 v5：深色极简地图（状态接口 lat/lon）+ 扁平信息行（地址/距离/状态/时间）。
/// 页眉由 MainShellView 提供；无定位数据时优雅空态。
struct LocationView: View {
    @EnvironmentObject private var store: AppStore
    @State private var camera: MapCameraPosition = .automatic
    @State private var addressText: String?
    @StateObject private var locator = OneShotLocation()

    var body: some View {
        VStack(spacing: 0) {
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
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.vertical, 6)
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
