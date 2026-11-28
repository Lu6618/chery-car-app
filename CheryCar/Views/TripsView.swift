import SwiftUI

/// 一段行程（官方 vehicleTripRecord/oneDay 的 dataList 元素，字段经抓包实证）。
/// points 只带经纬度、无时间戳：本版先做列表（时间/里程/油耗/速度），轨迹地图后加。
/// 注意官方还有个 distance 字段语义不明（数值与轨迹点量级接近），展示里程只用 mileage。
struct TripRecord: Identifiable {
    let id: String
    let startTime: String   // "yyyy-MM-dd HH:mm:ss"
    let endTime: String
    let mileageKm: Double
    let fuelL: Double
    let avgSpeed: String    // km/h
    let maxSpeed: String    // km/h
    let pointCount: Int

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
                dateBar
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
                        tripCard(trip)
                    }
                }
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 14)
            .padding(.bottom, 34)
        }
        .task(id: day) { await store.loadTrips(day: day) }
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
        return HStack(spacing: 0) {
            summaryGroup(value: String(format: "%.1f", totalKm), unit: "km", label: "总里程")
            Spacer()
            summaryGroup(value: String(format: "%.2f", totalFuel), unit: "L", label: "总油耗")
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
        var stats: [String] = []
        if !t.avgSpeed.isEmpty { stats.append("平均 \(t.avgSpeed) km/h") }
        if !t.maxSpeed.isEmpty { stats.append("最高 \(t.maxSpeed) km/h") }
        if t.fuelL > 0 { stats.append("油耗 \(String(format: "%.2f", t.fuelL)) L") }
        if t.pointCount > 0 { stats.append("轨迹点 \(t.pointCount)") }
        return VStack(alignment: .leading, spacing: 8) {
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
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(String(format: "%.1f", t.mileageKm))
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
