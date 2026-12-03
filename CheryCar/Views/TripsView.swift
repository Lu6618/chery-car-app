import SwiftUI
import MapKit

/// 轨迹点（官方 points 元素：只有经纬度字符串，无时间戳）
struct TripPoint {
    let lat: Double
    let lon: Double
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

/// 一段行程（官方 行程接口 的 行程列表字段 元素，字段经抓包实证）。
/// v58 起带完整轨迹点，点卡片进详情看轨迹线。
/// 注意官方还有个 distance 字段语义不明（数值与轨迹点量级接近），展示里程只用 mileage。
struct TripRecord: Identifiable {
    let id: String
    let startTime: String   // "yyyy-MM-dd HH:mm:ss"
    let endTime: String
    let mileageKm: Double
    let fuelL: Double
    /// 单次用电量 kWh（v170 候选键猜测，混动行程才有；0 = 无数据）
    let elecKwh: Double
    let avgSpeed: String    // km/h
    let maxSpeed: String    // km/h
    let points: [TripPoint]

    var pointCount: Int { points.count }

    /// 百公里油耗 L/100km（用油量 ÷ 里程 × 100，Lu v62 要的口径）；无油量/里程时为 nil
    var avgConsumption: Double? {
        guard mileageKm > 0, fuelL > 0 else { return nil }
        return fuelL / mileageKm * 100
    }

    /// 百公里电耗 kWh/100km（口径同油耗）；无电量/里程时为 nil
    var avgElecConsumption: Double? {
        guard mileageKm > 0, elecKwh > 0 else { return nil }
        return elecKwh / mileageKm * 100
    }

    var startHHmm: String { startTime.count >= 16 ? String(startTime.dropFirst(11).prefix(5)) : startTime }
    var endHHmm: String { endTime.count >= 16 ? String(endTime.dropFirst(11).prefix(5)) : endTime }

    var durationText: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let s = f.date(from: startTime), let e = f.date(from: endTime) else { return "" }
        let m = max(0, Int(e.timeIntervalSince(s)) / 60)
        return m >= 60 ? "\(m / 60) 小时 \(m % 60) 分" : "\(m) 分钟"
    }
}

/// 行程记录页（v57，入口 = 详情页）：按天翻看官方行程。
struct TripsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var selected: TripRecord?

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
        let totalKm = store.trips.reduce(0) { $0 + $1.mileageKm }
        let totalFuel = store.trips.reduce(0) { $0 + $1.fuelL }
        let totalElec = store.trips.reduce(0) { $0 + $1.elecKwh }
        return HStack(spacing: 0) {
            summaryGroup(value: String(format: "%.1f", totalKm), unit: "km", label: "总里程")
            Spacer()
            summaryGroup(value: String(format: "%.2f", totalFuel), unit: "L", label: "总用油量")
            if totalElec > 0 {
                Spacer()
                summaryGroup(value: String(format: "%.2f", totalElec), unit: "kWh", label: "总用电量")
            }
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

    private func tripCard(_ t: TripRecord) -> some View {
        // v196 列表卡改版（Lu 定）：参数行取消「轨迹点」与「看轨迹 ›」
        // 文字（整卡仍可点进详情）；四个参数改 2×2 模块（第一行
        // 平均速度 / 最高速度，第二行 用油量 / 油耗，缺失或被油量
        // 守卫判不可信时显示「-」）；卡片右侧加轨迹缩略图（见
        // TripTrackThumb）。卡片头部（时间段、时长胶囊、大里程
        // 数字）保持不变
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(t.startHHmm) → \(t.endHHmm)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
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
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(String(format: "%.1f", t.mileageKm))
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color.softWhite)
                        Text("km")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.titanium)
                    }
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            cardMetric(label: "平均速度", value: t.avgSpeed.isEmpty ? "-" : "\(t.avgSpeed) km/h")
                            cardMetric(label: "最高速度", value: t.maxSpeed.isEmpty ? "-" : "\(t.maxSpeed) km/h")
                        }
                        HStack(spacing: 8) {
                            cardMetric(label: "用油量", value: t.fuelL > 0 ? String(format: "%.2f L", t.fuelL) : "-")
                            cardMetric(label: "油耗", value: t.avgConsumption.map { String(format: "%.1f L/100km", $0) } ?? "-")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                TripTrackThumb(points: t.points)
                    .frame(width: 100, height: 132)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
    }

    /// 列表卡 2×2 模块单格（v196）：卡面内嵌模块，底用主色低透
    /// 明度与卡面（Color.tile）拉开层次，标签在上数值在下，与
    /// 详情六宫格同语言、尺寸略小
    private func cardMetric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(Color.dimText)
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.softWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.softWhite.opacity(0.06)))
    }
}

/// 行程轨迹缩略图（v196，Lu 定）：用该程已有的轨迹点坐标归一化
/// 画折线，不加载地图瓦片——离线可画、列表滚动轻量（点数多时先
/// 等距抽稀到 ≤200 点再画）。线条用主题蓝（与详情页轨迹同色
/// 0x2F7CF6），起 / 终点小圆点与详情地图标记同色（起点 mint、
/// 终点 redSoft），底为卡面同系的低透明主色块。经度按纬度余弦
/// 校正横纵比，形状不失真
struct TripTrackThumb: View {
    let points: [TripPoint]

    private var sampled: [TripPoint] {
        guard points.count > 200 else { return points }
        let step = Double(points.count - 1) / 199.0
        return (0..<200).map { points[Int((Double($0) * step).rounded())] }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color.softWhite.opacity(0.06))
            if points.count >= 2 {
                Canvas { ctx, size in
                    let pts = sampled
                    let lats = pts.map { $0.lat }
                    let lons = pts.map { $0.lon }
                    let kx = cos((lats.min()! + lats.max()!) / 2 * .pi / 180)
                    let xs = lons.map { $0 * kx }
                    let minX = xs.min()!, maxX = xs.max()!
                    let minY = lats.min()!, maxY = lats.max()!
                    let w = max(maxX - minX, 1e-9), h = max(maxY - minY, 1e-9)
                    let pad: CGFloat = 9
                    let s = min((size.width - pad * 2) / CGFloat(w),
                                (size.height - pad * 2) / CGFloat(h))
                    let ox = (size.width - CGFloat(w) * s) / 2
                    let oy = (size.height - CGFloat(h) * s) / 2
                    func pt(_ i: Int) -> CGPoint {
                        CGPoint(x: ox + CGFloat(xs[i] - minX) * s,
                                y: size.height - (oy + CGFloat(lats[i] - minY) * s))
                    }
                    var path = Path()
                    path.move(to: pt(0))
                    for i in 1..<pts.count { path.addLine(to: pt(i)) }
                    ctx.stroke(path, with: .color(Color(hex: 0x2F7CF6)), lineWidth: 1.5)
                    let r: CGFloat = 3
                    let first = pt(0), last = pt(pts.count - 1)
                    ctx.fill(Path(ellipseIn: CGRect(x: first.x - r, y: first.y - r,
                                                    width: r * 2, height: r * 2)),
                             with: .color(Color.mint))
                    ctx.fill(Path(ellipseIn: CGRect(x: last.x - r, y: last.y - r,
                                                    width: r * 2, height: r * 2)),
                             with: .color(Color.redSoft))
                }
                .padding(2)
            } else {
                Text("无轨迹")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
            }
        }
    }
}

// MARK: - 行程详情（轨迹线地图 + 起终点地名）

struct TripDetailView: View {
    let trip: TripRecord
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

                // v196 详情改版（Lu 定）：用电量 / 电耗两行取消；六个
                // 数据改六宫格模块（一行三个、两行，样式与详情页车身
                // 状态瓷砖同语言：深色卡面、标签在上数值在下）；时间
                // 范围收为地图下方一行小字；起点 / 终点保持行式在
                // 宫格下方。用油量 / 油耗受油量可信性守卫影响时
                // 显示「-」（守卫在 Store.loadTrips 映射处）
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(trip.startHHmm) → \(trip.endHHmm)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        metricTile(label: "里程", value: String(format: "%.1f km", trip.mileageKm))
                        metricTile(label: "用油量", value: trip.fuelL > 0 ? String(format: "%.2f L", trip.fuelL) : "-")
                        metricTile(label: "油耗", value: trip.avgConsumption.map { String(format: "%.1f L/100km", $0) } ?? "-")
                        metricTile(label: "平均速度", value: trip.avgSpeed.isEmpty ? "-" : "\(trip.avgSpeed) km/h")
                        metricTile(label: "最高速度", value: trip.maxSpeed.isEmpty ? "-" : "\(trip.maxSpeed) km/h")
                        metricTile(label: "时长", value: trip.durationText.isEmpty ? "-" : trip.durationText)
                    }
                    VStack(spacing: 0) {
                        StatusRow(label: "起点", value: placeText(startName))
                        Divider().overlay(Color.hairline)
                        StatusRow(label: "终点", value: placeText(endName))
                    }
                }
                .padding(.horizontal, Space.pagePad)
                .padding(.vertical, 10)
            }
        }
        .task {
            fitCamera()
            await loadNames()
        }
    }

    /// 六宫格单格（v196）：与详情页车身状态瓷砖同语言——深色卡面、
    /// 标签在上（11 号辅助色）、数值在下（14 号半粗主色）
    private func metricTile(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
            Text(value)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.softWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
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
        if let first = trip.points.first {
            startName = await PlaceName.resolve(lat: first.lat, lon: first.lon)
        }
        if let last = trip.points.last {
            endName = await PlaceName.resolve(lat: last.lat, lon: last.lon)
        }
        namesResolved = true
    }
}
