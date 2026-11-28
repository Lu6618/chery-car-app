import SwiftUI

/// 车辆详情页（入口 = 首页点头部车名）。
/// v43 美化：车型头（蓝牌样式车牌片）+ 关键指标瓷砖（油量带油量条 /
/// 续航 / 总里程 / 平均油耗）+ 胎压四角格（气压 + 胎温）+
/// v44：车辆控制板块按 Lu 要求移除（控制在首页与俯视面板）。
/// v89：车身状态改六模块网格（一行三个：车门 / 车窗 / 天窗 / 后备箱 /
/// 车锁 / 车灯，四门四窗的细项并进车门 / 车窗模块的副文案；引擎盖 /
/// 发动机 / 空调不在六项内，保留为网格下的补充行）；行程记录 / 车辆
/// 位置入口与位置坐标按 Lu 要求移除（首页已有入口），页脚只留数据时间。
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
                stateCard
                    .entrance(2)
                tyreCard
                    .entrance(3)
                footerInfo
                    .entrance(4)
                if metrics.isEmpty && stateModules().isEmpty && otherStateRows().isEmpty {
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

    // MARK: 车身状态（v89：六模块网格，一行三个；引擎盖/发动机/空调为补充行）

    private struct Row: Identifiable {
        let id = UUID()
        let label: String
        let value: String
        var color: Color = .titanium
    }

    /// 六模块之一：主值 + 可选副文案（细项归组）+ 是否需要醒目色
    private struct Module: Identifiable {
        let id: String
        let label: String
        let value: String
        var sub: String? = nil
        var alert: Bool = false
    }

    /// 六模块归组（Lu v89 定：车门 / 车窗 / 天窗 / 后备箱 / 车锁 / 车灯）：
    /// 车门 = 四门汇总（细项进副文案）、车窗 = 四窗汇总（细项进副文案）、
    /// 天窗 = sunroofText、后备箱 = trunkDoor、车锁 = doorLock、
    /// 车灯 = 无独立上报字段，沿全 App 既有口径由 doorLock 推导
    ///（未锁 = 点亮，与首页模型车灯联动同源）。任一模块无数据则不展示。
    private func stateModules() -> [Module] {
        var out: [Module] = []
        let posNames = ["左前", "右前", "左后", "右后"]
        // 车门：四门汇总
        let doors = ["frontLeftDoor", "frontRightDoor", "backLeftDoor", "backRightDoor"].map { store.condStr($0) }
        if doors.contains(where: { $0 != "-" }) {
            let openIdx = doors.indices.filter { doors[$0] == "1" }
            let sub = zip(posNames, doors).map { "\($0) \(store.doorText($1))" }.joined(separator: " · ")
            out.append(Module(id: "doors", label: "车门",
                              value: openIdx.isEmpty ? "全部关闭" : openIdx.map { posNames[$0] }.joined(separator: "、") + "开",
                              sub: sub, alert: !openIdx.isEmpty))
        }
        // 车窗：四窗汇总
        let wins = ["frontLeftWindowState", "frontRightWindowState", "backLeftWindowState", "backRightWindowState"].map { store.condStr($0) }
        if wins.contains(where: { $0 != "-" }) {
            let texts = wins.map { windowStateText($0) }
            let value: String
            var alert = false
            if texts.contains("打开") { value = "有车窗打开"; alert = true }
            else if texts.contains("打开中") || texts.contains("关闭中") { value = "正在动作" }
            else if texts.contains("通风") { value = "通风" }
            else { value = "全部关闭" }
            let sub = zip(posNames, texts).map { "\($0) \($1)" }.joined(separator: " · ")
            out.append(Module(id: "windows", label: "车窗", value: value, sub: sub, alert: alert))
        }
        // 天窗
        let roof = sunroofText(store)
        if roof != "-" {
            out.append(Module(id: "sunroof", label: "天窗", value: roof, alert: roof != "关闭"))
        }
        // 后备箱
        let trunk = store.doorText(store.condStr("trunkDoor"))
        if trunk != "-" {
            out.append(Module(id: "trunk", label: "后备箱", value: trunk, alert: trunk != "关闭"))
        }
        // 车锁
        let lock = doorLockText(store)
        if lock != "-" {
            out.append(Module(id: "lock", label: "车锁", value: lock, alert: lock != "已锁"))
        }
        // 车灯（doorLock 推导，同首页模型口径）
        switch store.condStr("doorLock") {
        case "1": out.append(Module(id: "lights", label: "车灯", value: "已点亮"))
        case "0": out.append(Module(id: "lights", label: "车灯", value: "已熄灭"))
        default: break
        }
        return out
    }

    /// 六项之外的既有状态（引擎盖 / 发动机 / 空调）：不丢数据，网格下保留补充行
    private func otherStateRows() -> [Row] {
        var out: [Row] = []
        func add(_ label: String, _ value: String, _ color: Color = .titanium) {
            if value != "-" { out.append(Row(label: label, value: value, color: color)) }
        }
        add("引擎盖", store.doorText(store.condStr("hood")))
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
        let modules = stateModules()
        let others = otherStateRows()
        if !modules.isEmpty || !others.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("车身状态")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.2)
                if !modules.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(modules) { m in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(m.label)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.dimText)
                                Text(m.value)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(m.alert ? Color.amberSoft : Color.softWhite)
                                    .lineLimit(2)
                                if let sub = m.sub {
                                    Text(sub)
                                        .font(.system(size: 9))
                                        .foregroundStyle(Color.dimText)
                                        .lineLimit(3)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
                        }
                    }
                }
                if !others.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(others.enumerated()), id: \.element.id) { idx, row in
                            StatusRow(label: row.label, value: row.value, valueColor: row.color)
                            if idx < others.count - 1 {
                                Divider().overlay(Color.hairline)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Color.tile))
                }
            }
            .padding(.bottom, 16)
        }
    }

    // MARK: 页脚（数据时间；位置坐标 v89 按 Lu 要求移除——车辆位置在首页入口看地图）

    @ViewBuilder
    private var footerInfo: some View {
        let time = store.condStr("time")
        if time != "-" {
            StatusRow(label: "数据时间", value: time)
        }
    }
}
