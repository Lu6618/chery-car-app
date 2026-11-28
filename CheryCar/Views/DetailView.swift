import SwiftUI

/// 车辆详情页（入口 = 首页点头部车名）。
/// v43 美化：车型头（蓝牌样式车牌片）+ 关键指标瓷砖（油量带油量条 /
/// 续航 / 总里程 / 平均油耗）+ 车门·车窗四角小格 + 胎压四角格（气压 + 胎温）+
/// v44：车辆控制板块按 Lu 要求移除（控制在首页与俯视面板）。
/// 车身状态分组卡片 + 位置/时间页脚。
/// 字段全部来自 A 线 getVehicleConditionData；缺失字段不展示（不虚构）。
struct DetailView: View {
    @EnvironmentObject private var store: AppStore
    let go: (ShellPage) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                vehicleHead
                    .entrance(0)
                metricTiles
                    .entrance(1)
                doorWindowSection
                    .entrance(2)
                tyreCard
                    .entrance(3)
                stateCard
                    .entrance(4)
                tripsEntry
                    .entrance(5)
                locationEntry
                    .entrance(6)
                footerInfo
                    .entrance(7)
                if metrics.isEmpty && stateRows().isEmpty {
                    Text("暂无状态数据，下拉刷新试试")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.dimText)
                        .padding(.vertical, 26)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 8)
            .padding(.bottom, 34)
        }
        .refreshable {
            await store.refresh()
        }
    }

    // MARK: 车型头（蓝牌样式车牌片 + 在线状态）

    private var vehicleHead: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(store.session?.carName.isEmpty == false ? store.session!.carName : "艾瑞泽8")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            Text("2024 款奇瑞艾瑞泽 8 高能版 2.0T 自动御+ · 钻石银")
                .font(.system(size: 13))
                .foregroundStyle(Color.titanium)
            HStack(spacing: 12) {
                if let plate = store.session?.plate, !plate.isEmpty {
                    Text(plate)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .tracking(1.5)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5)
                            .fill(Color(red: 0.03, green: 0.25, blue: 0.62)))
                        .overlay(RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(.white.opacity(0.85), lineWidth: 1))
                }
                HStack(spacing: 6) {
                    BreathingDot(active: store.isOnline)
                    Text(store.isOnline ? "在线" : "离线")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                }
                Spacer()
            }
            .padding(.top, 4)
        }
        .padding(.bottom, 14)
    }

    // MARK: 关键指标瓷砖（油量 / 续航 / 总里程 / 平均油耗）

    private struct Metric: Identifiable {
        let id = UUID()
        let label: String
        let value: String
        let unit: String
    }

    private var metrics: [Metric] {
        var out: [Metric] = []
        let oil = store.condStr("oilSurplus")
        if oil != "-" { out.append(Metric(label: "油量", value: oil, unit: "%")) }
        let range = store.condStr("mileageSurplus")
        if range != "-" { out.append(Metric(label: "续航里程", value: range, unit: "km")) }
        let odo = store.condStr("odometer")
        if odo != "-" { out.append(Metric(label: "总里程", value: odo, unit: "km")) }
        let fuel = store.condStr("averageFuel")
        if fuel != "-" { out.append(Metric(label: "平均油耗", value: fuel, unit: "L/100km")) }
        return out
    }

    @ViewBuilder
    private var metricTiles: some View {
        let ms = metrics
        if !ms.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(ms) { m in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(m.label)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.dimText)
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(m.value)
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(Color.softWhite)
                            Text(m.unit)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.dimText)
                        }
                        if m.label == "油量", let pct = Double(m.value) {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.hairline).frame(height: 4)
                                    Capsule()
                                        .fill(pct < 20 ? Color.amberSoft : Color.mint)
                                        .frame(width: g.size.width * CGFloat(min(max(pct, 0), 100)) / 100, height: 4)
                                }
                            }
                            .frame(height: 4)
                            .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
                }
            }
            .padding(.bottom, 16)
        }
    }

    // MARK: 车门 / 车窗四角小格

    @ViewBuilder
    private var doorWindowSection: some View {
        let doors = ["frontLeftDoor", "frontRightDoor", "backLeftDoor", "backRightDoor"].map { store.condStr($0) }
        if doors.contains(where: { $0 != "-" }) {
            cornerGrid(title: "车门", values: doors.map { store.doorText($0) })
        }
        let wins = ["frontLeftWindowState", "frontRightWindowState", "backLeftWindowState", "backRightWindowState"].map { store.condStr($0) }
        if wins.contains(where: { $0 != "-" }) {
            cornerGrid(title: "车窗", values: wins.map { windowStateText($0) })
        }
    }

    private func cornerGrid(title: String, values: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.dimText)
                .tracking(1.2)
            HStack(spacing: 8) {
                ForEach(Array(zip(["左前", "右前", "左后", "右后"], values).enumerated()), id: \.offset) { _, pair in
                    VStack(spacing: 3) {
                        Text(pair.0)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.dimText)
                        Text(pair.1)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(pair.1 == "关闭" ? Color.softWhite : Color.amberSoft)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.tile))
                }
            }
        }
        .padding(.bottom, 16)
    }

    // MARK: 胎压四角格（气压 + 胎温，按车轮方位排布）

    @ViewBuilder
    private var tyreCard: some View {
        let p = ["leftFrontTyrekPa", "rightFrontTyrekPa", "leftRearTyrekPa", "rightRearTyrekPa"].map { store.condStr($0) }
        if p.contains(where: { $0 != "-" }) {
            let t = ["lFrontTyreTemp", "rFrontTyreTemp", "lRearTyreTemp", "rRearTyreTemp"].map { store.condStr($0) }
            VStack(alignment: .leading, spacing: 10) {
                Text("胎压")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.2)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        tyreCell("左前", p[0], t[0])
                        tyreCell("右前", p[1], t[1])
                    }
                    HStack(spacing: 8) {
                        tyreCell("左后", p[2], t[2])
                        tyreCell("右后", p[3], t[3])
                    }
                }
            }
            .padding(.bottom, 16)
        }
    }

    private func tyreCell(_ pos: String, _ kpa: String, _ temp: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(pos)
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(kpa == "-" ? "—" : kpa)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("kPa")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
                if temp != "-" {
                    Text("· \(temp)°")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dimText)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
    }

    // MARK: 车身状态分组卡片（锁 / 后备箱 / 引擎盖 / 天窗 / 发动机 / 空调）

    private struct Row: Identifiable {
        let id = UUID()
        let label: String
        let value: String
        var color: Color = .titanium
    }

    private func stateRows() -> [Row] {
        var out: [Row] = []
        func add(_ label: String, _ value: String, _ color: Color = .titanium) {
            if value != "-" { out.append(Row(label: label, value: value, color: color)) }
        }
        let lock = doorLockText(store)
        add("车门锁", lock, lock == "已锁" ? .titanium : .amberSoft)
        add("后备箱", store.doorText(store.condStr("trunkDoor")))
        add("引擎盖", store.doorText(store.condStr("hood")))
        add("天窗", sunroofText(store))
        let eng = store.condStr("engineState")
        if eng != "-" {
            add("发动机", eng == "0" ? "熄火" : "运行中", eng == "0" ? .titanium : .mint)
        }
        let air = airConditionText(store)
        if air != "-" {
            add("空调", air)
        }
        return out
    }

    @ViewBuilder
    private var stateCard: some View {
        let list = stateRows()
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("车身状态")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.2)
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, row in
                        StatusRow(label: row.label, value: row.value, valueColor: row.color)
                        if idx < list.count - 1 {
                            Divider().overlay(Color.hairline)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .background(RoundedRectangle(cornerRadius: 18).fill(Color.tile))
            }
            .padding(.bottom, 16)
        }
    }

    // MARK: 行程记录入口（v57）

    private var tripsEntry: some View {
        Button { go(.trips) } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.softWhite.opacity(0.10))
                        .frame(width: 36, height: 36)
                    Image(systemName: "map")
                        .font(.system(size: 15, weight: .light))
                        .foregroundStyle(Color.titanium)
                }
                Text("行程记录")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Text("按天查看行程")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(PressableButtonStyle())
        .padding(.top, 16)
    }

    // MARK: 车辆位置入口（v58 补回：v21 首页图标行移除后位置页一度无 UI 入口，只剩深链接）

    private var locationEntry: some View {
        Button { go(.location) } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.softWhite.opacity(0.10))
                        .frame(width: 36, height: 36)
                    Image(systemName: "location.fill")
                        .font(.system(size: 15, weight: .light))
                        .foregroundStyle(Color.titanium)
                }
                Text("车辆位置")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Text("当前定位")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(PressableButtonStyle())
        .padding(.top, 10)
    }

    // MARK: 页脚（位置 / 数据时间）

    @ViewBuilder
    private var footerInfo: some View {
        let coord = store.coordinate.map { String(format: "%.5f, %.5f", $0.latitude, $0.longitude) }
        let time = store.condStr("time")
        if coord != nil || time != "-" {
            VStack(spacing: 0) {
                if let coord {
                    StatusRow(label: "位置", value: coord)
                }
                if coord != nil && time != "-" {
                    Divider().overlay(Color.hairline)
                }
                if time != "-" {
                    StatusRow(label: "数据时间", value: time)
                }
            }
        }
    }
}
