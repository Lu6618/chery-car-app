import SwiftUI
import MapKit

/// 位置页 v2：MapKit 打点（状态接口 lat/lon）+ 扁平信息卡；无数据时优雅空态。
struct LocationView: View {
    @EnvironmentObject private var store: AppStore
    @State private var camera: MapCameraPosition = .automatic

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("车辆位置")
                    .font(.system(size: 29, weight: .bold))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Button {
                    Task { await store.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.titanium)
                        .padding(10)
                        .background(Color.tile, in: Circle())
                }
                .buttonStyle(PressableButtonStyle())
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 12)

            if let coord = store.coordinate {
                mapWithCard(coord)
            } else {
                emptyState
            }
        }
        .padding(.bottom, Space.tabBarHeight)
        .onAppear { centerOnCar() }
        .onChange(of: store.condition?["time"] as? String) { _, _ in centerOnCar() }
    }

    private func mapWithCard(_ coord: CLLocationCoordinate2D) -> some View {
        ZStack(alignment: .bottom) {
            Map(position: $camera) {
                Marker(store.session?.carName ?? "我的车辆", systemImage: "car.fill", coordinate: coord)
                    .tint(Color.softWhite)
            }
            .mapStyle(.standard(elevation: .realistic))
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 14)

            FlatCard(cornerRadius: 20, padding: 0) {
                VStack(spacing: 0) {
                    StatusRow(label: "经纬度",
                              value: String(format: "%.5f, %.5f", coord.latitude, coord.longitude))
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "车辆状态", value: store.isOnline ? "在线" : "离线",
                              valueColor: store.isOnline ? .mint : .dimText)
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "数据时间", value: store.condStr("time"))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 4)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 14)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "location.slash.fill")
                .font(.system(size: 38))
                .foregroundStyle(Color.dimText)
            Text("暂无定位数据")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            Text("车辆上报位置后，这里会显示地图定位")
                .font(.system(size: 13))
                .foregroundStyle(Color.dimText)
            Button("刷新状态") { Task { await store.refresh() } }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.glacier)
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
}
