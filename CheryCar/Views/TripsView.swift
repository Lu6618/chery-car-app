import SwiftUI
import MapKit

/// v189：行程模型换 ProtocolCore 的 PCTripRecord / PCTripPoint
/// （他的 Trip 域模型 1:1 移植：无 elecKwh；fuel 只在可信时
/// 有值——不可信记录不显示用油量/油耗，定版结论见
/// PCTripMapper.credibleFuel）。本文件只留展示层派生量
extension PCTripPoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

extension PCTripRecord {
    var pointCount: Int { points.count }
    var startHHmm: String { startAt.count >= 16 ? String(startAt.dropFirst(11).prefix(5)) : startAt }
    var endHHmm: String { endAt.count >= 16 ? String(endAt.dropFirst(11).prefix(5)) : endAt }
    /// 时长文案（他的 minutes 字段：Lion 读 runningTime、
    /// Vck 读 distance，都是分钟数）
    var durationText: String {
        let m = max(0, Int(minutes.rounded()))
        return m >= 60 ? "\(m / 60) 小时 \(m % 60) 分" : "\(m) 分钟"
    }
}

/// 速度展示：整数去掉小数尾（他的 speedScale 已在映射层处理）
private func fmtSpeed(_ v: Double) -> String {
    v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
}

/// 行程记录页（v57，入口 = 详情页）：按天翻看官方行程。
struct TripsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var selected: PCTripRecord?

    private var isToday: Bool { Calendar.current.isDateInToday(day) }

    private var dayText: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f.string(from: day)
    }

    private var showingStaleDay: Bool {
        guard let d = store.tripsDay else { return true }
        return !Calendar.current.isDate(d, inSameDayAs: day)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                LastOnlineBar()
                dateBar
                weekStrip
                if store.tripsLoading && showingStaleDay {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else if let err = store.tripsError, store.trips.isEmpty {
                    VStack(spacing: 10) {
                        Text(err)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.dimText)
                            .multilineTextAlignment(.center)
                        Button("重试") { Task { await store.loadTrips(day: day) } }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.softWhite)
                            .buttonStyle(PressableButtonStyle())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                } else if store.trips.isEmpty {
                    Text("这天没有行程记录")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.dimText)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 40)
                } else {
                    summaryCard
                    ForEach(store.trips) { trip in
                        Button { selected = trip } label: {
                            tripCard(trip)
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 14)
            .padding(.bottom, 34)
        }
        .task(id: day) { await store.loadTrips(day: day) }
        .task(id: weekDays.first) { await store.loadWeekMarks(around: day) }
        .sheet(item: $selected) { trip in
            TripDetailView(trip: trip)
        }
    }

    // MARK: 周表（周一~周日；有行程的天亮小点，点格子跳到那天）

    private var weekDays: [Date] {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        guard let interval = cal.dateInterval(of: .weekOfYear, for: day) else { return [] }
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: interval.start) }
    }

    private var weekStrip: some View {
        HStack(spacing: 4) {
            ForEach(weekDays, id: \.self) { d in
                weekCell(d)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.hairline, lineWidth: 1))
    }

    private func weekCell(_ d: Date) -> some View {
        let cal = Calendar.current
        let selected = cal.isDate(d, inSameDayAs: day)
        let future = d > cal.startOfDay(for: Date())
        let has = store.tripDayMarks[dayKey(d)] == true
        let symbols = ["一", "二", "三", "四", "五", "六", "日"]
        let idx = (cal.component(.weekday, from: d) + 5) % 7
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) { day = cal.startOfDay(for: d) }
        } label: {
            VStack(spacing: 3) {
                Text(symbols[idx])
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
                Text("\(cal.component(.day, from: d))")
                    .font(.system(size: 15, weight: selected ? .bold : .medium))
                    .foregroundStyle(future ? Color.dimText.opacity(0.4) : Color.softWhite)
                Circle()
                    .fill(has ? Color.mint : Color.clear)
                    .frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 12)
                .fill(selected ? Color.softWhite.opacity(0.12) : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(future)
    }

    private func dayKey(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    // MARK: 日期翻页

    private var dateBar: some View {
        HStack {
            Button { shift(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            Spacer()
            VStack(spacing: 2) {
                Text(dayText)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                if !isToday {
                    Button("回到今天") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            day = Calendar.current.startOfDay(for: Date())
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                    .buttonStyle(PressableButtonStyle())
                }
            }
            Spacer()
            Button { shift(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isToday ? Color.dimText.opacity(0.4) : Color.softWhite)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(isToday)
        }
    }

    private func shift(_ days: Int) {
        withAnimation(.easeInOut(duration: 0.2)) {
            day = Calendar.current.date(byAdding: .day, value: days, to: day) ?? day
        }
    }

    // MARK: 当日汇总

    private var summaryCard: some View {
        let totalKm = store.trips.reduce(0) { $0 + $1.km }
        // 总用油量只累计可信段（fuel 为 nil 的段不计入，与详情同口径）
        let totalFuel = store.trips.reduce(0) { $0 + ($1.fuel ?? 0) }
        return HStack(spacing: 0) {
            summaryGroup(value: String(format: "%.1f", totalKm), unit: "km", label: "总里程")
            Spacer()
            summaryGroup(value: String(format: "%.2f", totalFuel), unit: "L", label: "总用油量")
            Spacer()
            summaryGroup(value: "\(store.trips.count)", unit: "段", label: "行程")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
    }

    private func summaryGroup(value: String, unit: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text(unit)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.titanium)
            }
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
    }

    // MARK: 单段行程卡

    private func tripCard(_ t: PCTripRecord) -> some View {
        var stats: [String] = []
        if let avg = t.avgSpeed { stats.append("平均 \(fmtSpeed(avg)) km/h") }
        if let max = t.maxSpeed { stats.append("最高 \(fmtSpeed(max)) km/h") }
        if let f = t.fuel { stats.append("用油量 \(String(format: "%.2f", f)) L") }
        if let avg = t.fuelPer100km { stats.append("油耗 \(String(format: "%.1f", avg)) L/100km") }
        if t.pointCount > 0 { stats.append("轨迹点 \(t.pointCount)") }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(t.startHHmm) → \(t.endHHmm)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                if t.pointCount >= 2 {
                    Text("看轨迹 ›")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dimText)
                }
                Spacer()
                if !t.durationText.isEmpty {
                    Text(t.durationText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.titanium)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.softWhite.opacity(0.10)))
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(String(format: "%.1f", t.km))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("km")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.titanium)
            }
            if !stats.isEmpty {
                Text(stats.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
    }
}

// MARK: - 行程详情（轨迹线地图 + 起终点地名）

struct TripDetailView: View {
    let trip: PCTripRecord
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition = .automatic
    @State private var startName: String?
    @State private var endName: String?
    @State private var namesResolved = false

    private var coords: [CLLocationCoordinate2D] { trip.points.map { $0.coordinate } }

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 0) {
                HStack {
                    Text("行程详情")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                    Spacer()
                    Button("关闭") { dismiss() }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.softWhite)
                        .buttonStyle(PressableButtonStyle())
                }
                .padding(.horizontal, Space.pagePad)
                .padding(.vertical, 14)

                if coords.count >= 2 {
                    Map(position: $camera) {
                        MapPolyline(coordinates: coords)
                            .stroke(Color(hex: 0x2F7CF6), lineWidth: 4)
                        Marker("起点", systemImage: "circle.fill", coordinate: coords.first!)
                            .tint(Color.mint)
                        Marker("终点", systemImage: "flag.fill", coordinate: coords.last!)
                            .tint(Color.redSoft)
                    }
                    .mapStyle(.standard(elevation: .flat, emphasis: .muted))
                    .frame(maxHeight: .infinity)
                } else {
                    Text("这段行程没有轨迹点")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.dimText)
                        .frame(maxHeight: .infinity)
                }

                VStack(spacing: 0) {
                    StatusRow(label: "时间", value: "\(trip.startHHmm) → \(trip.endHHmm)（\(trip.durationText)）")
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "里程", value: String(format: "%.1f km", trip.km))
                    Divider().overlay(Color.hairline)
                    // 用油量/油耗只在 fuel 可信时显示；不可信
                    // 记录两行都 "-"（绝不拿存量量级的值冒充
                    // 本程油耗——Lu 2026-12-03 定版）
                    StatusRow(label: "用油量", value: trip.fuel.map { String(format: "%.2f L", $0) } ?? "-")
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "油耗", value: trip.fuelPer100km.map { String(format: "%.1f L/100km", $0) } ?? "-")
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "起点", value: placeText(startName))
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "终点", value: placeText(endName))
                }
                .padding(.horizontal, Space.pagePad)
                .padding(.vertical, 6)
            }
        }
        .task {
            fitCamera()
            await loadNames()
        }
    }

    /// 起终点只显示地名（Lu 定，不显示坐标）；解析中/解析不到分开提示
    private func placeText(_ name: String?) -> String {
        if let name { return name }
        return namesResolved ? "未知地点" : "解析中…"
    }

    private func fitCamera() {
        guard coords.count >= 2 else { return }
        let lats = coords.map { $0.latitude }
        let lons = coords.map { $0.longitude }
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2,
                                              longitude: (lons.min()! + lons.max()!) / 2)
        let span = MKCoordinateSpan(latitudeDelta: max((lats.max()! - lats.min()!) * 1.35, 0.008),
                                    longitudeDelta: max((lons.max()! - lons.min()!) * 1.35, 0.008))
        camera = .region(MKCoordinateRegion(center: center, span: span))
    }

    private func loadNames() async {
        if let first = trip.points.first ?? trip.startPlace {
            startName = await PlaceName.resolve(lat: first.lat, lon: first.lon)
        }
        if let last = trip.points.last ?? trip.endPlace {
            endName = await PlaceName.resolve(lat: last.lat, lon: last.lon)
        }
        namesResolved = true
    }
}
