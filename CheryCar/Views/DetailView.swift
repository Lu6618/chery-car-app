import SwiftUI

/// 车辆详情页（入口 = 首页点头部车名）。
/// v43 美化：车型头（蓝牌样式车牌片）+ 关键指标瓷砖（油量带油量条 /
/// 续航 / 总里程 / 平均油耗）+ 胎压四角格（气压 + 胎温）+
/// v44：车辆控制板块按 Lu 要求移除（控制在首页与俯视面板）。
/// v89：车身状态改六模块网格（一行三个：车门 / 车窗 / 天窗 / 后备箱 /
/// 车锁 / 车灯，四门四窗的细项并进车门 / 车窗模块的副文案；引擎盖 /
/// 发动机 / 空调不在六项内，保留为网格下的补充行）；行程记录 / 车辆
/// 位置入口与位置坐标按 Lu 要求移除（首页已有入口），页脚只留数据时间。
/// v90：九格同宽同高定格（以带副文案的最高格为基准，内容少的留白、
/// 顶对齐不漂移）；引擎盖 / 发动机 / 空调并入同一网格凑第三行，
/// 不再用整宽补充行；车门 / 车窗主值改点名口径（「<方位>未关闭」）。
/// 页底新增「今日油价」：汽油价格网手机版省份页（拼音 slug 拼 URL），
/// 默认江苏、选省持久化，拉不到用同省缓存并标日期。
/// v91：九格压小（定高 112 → 84）——车门 / 车窗逐项副文案去掉，
/// 内容统一为「标签 + 主值」两层（主值点名口径不变）。
/// v151：主值口径改 Lu 点名式——开着的逐个点名「左前门开启」/
/// 「左前窗通风」（取代 v90 的「未关闭」口径）；网格加状态签名
/// .id 强制随状态重建（见 stateSignature 注）。
/// 字段全部来自 A 线 车况接口；缺失字段不展示（不虚构）。
struct DetailView: View {
    @EnvironmentObject private var store: AppStore
    let go: (ShellPage) -> Void
    /// 自定义车名（v118）：页头车名走统一展示名出口（与首页/小组件同口径）
    @AppStorage("app.customCarName") private var customCarName = ""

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
                oilCard
                    .entrance(5)
                if metrics.isEmpty && stateModules().isEmpty && extraModules().isEmpty {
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

    private var modelLineText: String {
        if let m = store.session?.modelLine, !m.isEmpty { return m }
        return store.session?.carName ?? ""
    }

    private var vehicleHead: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CarNameDisplay.resolve(custom: customCarName, real: store.session?.carName))
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            // v171：此前写死 Lu 本人车的车型文案，所有用户详情页都
            // 显示它；改用登录时按本车车辆数据拼装的 modelLine
            //（旧会话未补齐时回退车系名）
            Text(modelLineText)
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
        let en = store.energy
        let oil = store.condStr(K.oilSurplus)
        if oil != "-" {
            // v149：单位串带升数 → 渲染成「38 % · 20.9L」
            var unit = "%"
            if let pct = Double(oil) { unit += " · " + FuelTank.litersText(percent: pct) }
            out.append(Metric(label: "油量", value: oil, unit: unit))
        }
        // v169 混动：电量（单位串带纯电续航）紧随油量，充电状态成行
        if let bp = en.batteryPercent {
            var unit = "%"
            if let r = en.electricRangeKm { unit += " · 纯电 \(r) km" }
            let v = bp == bp.rounded() ? String(Int(bp)) : String(format: "%.1f", bp)
            out.append(Metric(label: "电量", value: v, unit: unit))
        }
        if let ct = en.chargeText {
            out.append(Metric(label: "充电状态", value: ct, unit: ""))
        }
        let range = store.condStr(K.mileageSurplus)
        if range != "-" { out.append(Metric(label: "续航里程", value: range, unit: "km")) }
        let odo = store.condStr(K.odometer)
        if odo != "-" { out.append(Metric(label: "总里程", value: odo, unit: "km")) }
        let fuel = store.condStr(K.averageFuel)
        if fuel != "-" { out.append(Metric(label: "平均油耗", value: fuel, unit: "L/100km")) }
        if let ae = en.avgElectricity {
            out.append(Metric(label: "平均电耗", value: String(format: "%.1f", ae), unit: "kWh/100km"))
        }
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
                        if m.label == "油量" || m.label == "电量", let pct = Double(m.value) {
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
        let p = [(K.leftFrontTyrekPa, K.lFrontTyre), (K.rightFrontTyrekPa, K.rFrontTyre), (K.leftRearTyrekPa, K.lRearTyre), (K.rightRearTyrekPa, K.rRearTyre)].map { store.tyreKPaText(kpaKey: $0.0, barKey: $0.1) }
        if p.contains(where: { $0 != "-" }) {
            let t = [K.lFrontTyreTemp, K.rFrontTyreTemp, K.lRearTyreTemp, K.rRearTyreTemp].map { store.condStr($0) }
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

    // MARK: 车身状态（v89：六模块网格一行三个；v90：九格等高 + 第三行并入）

    /// 模块格定高（v90 Lu 定：九格同宽同高；v91 Lu 嫌 112 太大再压）：
    /// 内容统一为「标签 + 主值」两层（v91 起去掉逐项副文案），按最长
    /// 主值核算——上下 padding 20 + 标签 1 行 13 + 行距 4 + 主值至多
    /// 2 行 34 ≈ 71 内容高，取 84 留约 13 余量防截断、不再大片留白；
    /// 内容少的格留白、顶对齐
    private static let stateModuleHeight: CGFloat = 84

    /// 六模块之一：标签 + 主值（v91 起统一两层）+ 是否需要醒目色
    private struct Module: Identifiable {
        let id: String
        let label: String
        let value: String
        var alert: Bool = false
    }

    /// 六模块归组（Lu v89 定：车门 / 车窗 / 天窗 / 后备箱 / 车锁 / 车灯）：
    /// 车门 = 四门汇总（主值点名未关闭的门）、车窗 = 四窗汇总（主值点名）、
    /// 天窗 = sunroofText、后备箱 = 后备箱状态字段、车锁 = 车锁状态字段、
    /// 车灯 = 无独立上报字段，沿全 App 既有口径由 车锁状态字段 推导
    ///（未锁 = 点亮，与首页模型车灯联动同源）。任一模块无数据则不展示。
    private func stateModules() -> [Module] {
        var out: [Module] = []
        let posNames = ["左前", "右前", "左后", "右后"]
        // 车门：四门汇总（v151 Lu 口径：全关 =「全部关闭」；开着的逐个
        // 点名「<方位>门开启」，多个并列如「左前门开启、右后门开启」；
        // 取代 v90 的「<方位>未关闭」口径）
        let doors = [K.frontLeftDoor, K.frontRightDoor, K.backLeftDoor, K.backRightDoor].map { store.condStr($0) }
        if doors.contains(where: { $0 != "-" }) {
            let openIdx = doors.indices.filter { doors[$0] == "1" }
            // v91：逐项副文案去掉——主值已点名开着的门，副文案冗余
            out.append(Module(id: "doors", label: "车门",
                              value: openIdx.isEmpty ? "全部关闭" : openIdx.map { posNames[$0] + "门开启" }.joined(separator: "、"),
                              alert: !openIdx.isEmpty))
        }
        // 车窗：四窗汇总（v151 同车门口径：非「关闭」态逐个点名
        // 「<方位>窗<状态>」，状态词沿 车窗命令字段Text（通风 / 打开 /
        // 打开中 / 关闭中）；无数据的窗不点名）
        let wins = [K.frontLeftWindowState, K.frontRightWindowState, K.backLeftWindowState, K.backRightWindowState].map { store.condStr($0) }
        if wins.contains(where: { $0 != "-" }) {
            let texts = wins.map { windowStateText($0) }
            let openIdx = texts.indices.filter { texts[$0] != "关闭" && texts[$0] != "-" }
            // v91：逐项副文案去掉，同车门口径
            out.append(Module(id: "windows", label: "车窗",
                              value: openIdx.isEmpty ? "全部关闭" : openIdx.map { posNames[$0] + "窗" + texts[$0] }.joined(separator: "、"),
                              alert: !openIdx.isEmpty))
        }
        // 天窗
        let roof = sunroofText(store)
        if roof != "-" {
            out.append(Module(id: "sunroof", label: "天窗", value: roof, alert: roof != "关闭"))
        }
        // 后备箱
        let trunk = store.doorText(store.condStr(K.trunkDoor))
        if trunk != "-" {
            out.append(Module(id: "trunk", label: "后备箱", value: trunk, alert: trunk != "关闭"))
        }
        // 车锁
        let lock = doorLockText(store)
        if lock != "-" {
            out.append(Module(id: "lock", label: "车锁", value: lock, alert: lock != "已锁"))
        }
        // 车灯（车锁状态字段 推导，同首页模型口径）
        switch store.condStr(K.doorLock) {
        case "1": out.append(Module(id: "lights", label: "车灯", value: "已点亮"))
        case "0": out.append(Module(id: "lights", label: "车灯", value: "已熄灭"))
        default: break
        }
        return out
    }

    /// 网格第三行（v90 并入，与六模块同格同式）：引擎盖 / 发动机 / 空调，
    /// 文案沿用既有口径（关闭 / 熄火 / 已关闭），非静止态走醒目色同六模块规矩
    private func extraModules() -> [Module] {
        var out: [Module] = []
        let hood = store.doorText(store.condStr(K.hood))
        if hood != "-" {
            out.append(Module(id: "hood", label: "引擎盖", value: hood, alert: hood != "关闭"))
        }
        let eng = store.condStr(K.engineState)
        if eng != "-" {
            out.append(Module(id: "engine", label: "发动机",
                              value: eng == "0" ? "熄火" : "运行中", alert: eng != "0"))
        }
        let air = airConditionText(store)
        if air != "-" {
            out.append(Module(id: "air", label: "空调", value: air, alert: air != "已关闭"))
        }
        return out
    }

    /// v151：九格所依据的原始状态签名——逐门 / 逐窗 / 天窗 / 后备箱 /
    /// 车锁 / 引擎盖 / 发动机 / 空调的 condStr 原值拼接。网格以它作
    /// .id：任一字段变化，整格身份翻新、单元格按新值全量重建，不
    /// 依赖 LazyVGrid 对稳定 id 单元格的内容 diff（Lu v151 报车门 /
    /// 车窗模块在页面常驻时不随状态更新——数据链逐段实证无误：抓包
    /// 里逐门字段独立于 车锁状态字段 且值会变、解析全量透传、Store 为
    /// @MainActor @Published 无条件赋值、推导与已验的模型跟随同源；
    /// 残存嫌疑只剩常驻页懒网格的单元格复用，故以构造强制实时）。
    private var stateSignature: String {
        [K.frontLeftDoor, K.frontRightDoor, K.backLeftDoor, K.backRightDoor,
         K.frontLeftWindowState, K.frontRightWindowState, K.backLeftWindowState, K.backRightWindowState,
         K.sunroofOperateState, K.sunroofState, K.trunkDoor, K.doorLock,
         K.hood, K.engineState, K.airState]
            .map { store.condStr($0) }
            .joined(separator: "|")
    }

    @ViewBuilder
    private var stateCard: some View {
        // v90：六模块 + 第三行三格（引擎盖 / 发动机 / 空调）同一个网格，
        // 每格定高 stateModuleHeight 等高、顶对齐，内容少的格留白不漂移
        let modules = stateModules() + extraModules()
        if !modules.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("车身状态")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.2)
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
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: Self.stateModuleHeight, maxHeight: Self.stateModuleHeight, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
                    }
                }
                // v151：状态签名作网格身份——字段一变整格重建（见 stateSignature）
                .id(stateSignature)
            }
            .padding(.bottom, 16)
        }
    }

    // MARK: 页脚（数据时间；位置坐标 v89 按 Lu 要求移除——车辆位置在首页入口看地图）

    @ViewBuilder
    private var footerInfo: some View {
        let time = store.condStr(K.time)
        if time != "-" {
            StatusRow(label: "数据时间", value: time)
        }
    }

    // MARK: 今日油价（v90，Lu 指定数据源：汽油价格网手机版省份页）

    /// 油价数据（价格 = 页面原文数字，不加工）：省份 / 四种价格 / 页面标注日期
    private struct OilPriceData: Codable, Equatable {
        var province: String
        var p92: String
        var p95: String
        var p98: String
        var p0: String
        var date: String
    }

    /// 数据源基址（以后换源只改这一处）：省份页 = 基址 + "/" + 拼音 slug + ".shtml"
    private static let oilBaseURL = "http://m.qiyoujiage.com"
    private static let oilCacheKey = "app.oilCache.v1"

    /// 省份 → 拼音 slug（Lu 口径：选省后自动以拼音字母填入 URL 查询）。
    /// slug 以汽油价格网实际路径为准（2026-11-28 从该站导航逐个核对、
    /// 抽查五省页面无误）：陕西 = shanxi-3、山西 = shanxi（同拼音靠后缀
    /// 区分）、内蒙古 = neimenggu、黑龙江 = heilongjiang
    private static let oilProvinces: [(name: String, slug: String)] = [
        ("北京", "beijing"), ("上海", "shanghai"), ("天津", "tianjin"), ("重庆", "chongqing"),
        ("河北", "hebei"), ("山西", "shanxi"), ("内蒙古", "neimenggu"), ("辽宁", "liaoning"),
        ("吉林", "jilin"), ("黑龙江", "heilongjiang"), ("江苏", "jiangsu"), ("浙江", "zhejiang"),
        ("安徽", "anhui"), ("福建", "fujian"), ("江西", "jiangxi"), ("山东", "shandong"),
        ("河南", "henan"), ("湖北", "hubei"), ("湖南", "hunan"), ("广东", "guangdong"),
        ("广西", "guangxi"), ("海南", "hainan"), ("四川", "sichuan"), ("贵州", "guizhou"),
        ("云南", "yunnan"), ("西藏", "xizang"), ("陕西", "shanxi-3"), ("甘肃", "gansu"),
        ("青海", "qinghai"), ("宁夏", "ningxia"), ("新疆", "xinjiang"),
    ]

    @AppStorage("app.oilProvince") private var oilProvince = "江苏"
    @State private var oilData: OilPriceData?
    @State private var oilStale = false
    @State private var oilLoaded = false
    @State private var showOilPicker = false

    @ViewBuilder
    private var oilCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("今日油价")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.2)
                Spacer()
                Button {
                    showOilPicker = true
                } label: {
                    HStack(spacing: 3) {
                        Text(oilProvince)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.titanium)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.dimText)
                    }
                }
                .buttonStyle(.plain)
            }
            if let oil = oilData {
                HStack(spacing: 8) {
                    oilCell("0# 柴油", oil.p0)
                    oilCell("92#", oil.p92)
                    oilCell("95#", oil.p95)
                    oilCell("98#", oil.p98)
                }
                Text("数据日期 \(oil.date) · 汽油价格网\(oilStale ? " · 离线缓存" : "")")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
            } else {
                Text(oilLoaded ? "油价暂时拉不到，联网后重进本页再试" : "油价加载中…")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                    .padding(.vertical, 6)
            }
        }
        .padding(.bottom, 16)
        .task(id: oilProvince) { await loadOil() }
        .sheet(isPresented: $showOilPicker) { oilPicker }
    }

    private func oilCell(_ label: String, _ price: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(price)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text("元/升")
                    .font(.system(size: 8))
                    .foregroundStyle(Color.dimText)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
    }

    private var oilPicker: some View {
        NavigationStack {
            List {
                ForEach(Self.oilProvinces, id: \.name) { p in
                    Button {
                        oilProvince = p.name
                        showOilPicker = false
                    } label: {
                        HStack {
                            Text(p.name)
                                .foregroundStyle(Color.softWhite)
                            Spacer()
                            if p.name == oilProvince {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.mint)
                            }
                        }
                    }
                }
            }
            .navigationTitle("选择省份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showOilPicker = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 先上同省缓存（标离线），再拉新页覆盖；拉不到就留缓存，不编造数字
    private func loadOil() async {
        if let raw = UserDefaults.standard.string(forKey: Self.oilCacheKey),
           let cached = try? JSONDecoder().decode(OilPriceData.self, from: Data(raw.utf8)),
           cached.province == oilProvince {
            oilData = cached
            oilStale = true
        }
        defer { oilLoaded = true }
        guard let slug = Self.oilProvinces.first(where: { $0.name == oilProvince })?.slug,
              let url = URL(string: "\(Self.oilBaseURL)/\(slug).shtml") else { return }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let html = String(data: data, encoding: .utf8),
              let fresh = Self.parseOil(html: html, province: oilProvince) else { return }
        oilData = fresh
        oilStale = false
        if let enc = try? JSONEncoder().encode(fresh) {
            UserDefaults.standard.set(String(data: enc, encoding: .utf8), forKey: Self.oilCacheKey)
        }
    }

    /// 解析省份页顶部的省级汇总块：<dt>{省}92号汽油</dt><dd>7.99(元)</dd> ×4
    /// + 标题区日期（daota01_title 后的第一个 yyyy-MM-dd）；任一价格缺失即判失败
    private static func parseOil(html: String, province: String) -> OilPriceData? {
        func price(_ label: String) -> String? {
            let pattern = "<dt>\(province)\(label)</dt>\\s*<dd>([0-9]+(?:\\.[0-9]+)?)"
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let r = Range(m.range(at: 1), in: html) else { return nil }
            return String(html[r])
        }
        guard let p92 = price("92号汽油"), let p95 = price("95号汽油"),
              let p98 = price("98号汽油"), let p0 = price("0号柴油") else { return nil }
        var date = ""
        if let t = html.range(of: "daota01_title"),
           let re = try? NSRegularExpression(pattern: "\\d{4}-\\d{1,2}-\\d{1,2}"),
           let m = re.firstMatch(in: html, range: NSRange(t.lowerBound..., in: html)),
           let r = Range(m.range, in: html) {
            date = String(html[r])
        }
        if date.isEmpty {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            date = f.string(from: Date())
        }
        return OilPriceData(province: province, p92: p92, p95: p95, p98: p98, p0: p0, date: date)
    }
}
