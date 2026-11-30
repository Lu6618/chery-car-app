import AppIntents
import WidgetKit
import SwiftUI

/// 奇瑞车控桌面小组件（仿参考视频三档）：近黑极简、白字线性图标。
/// 数据只读主 App 写入 App Group 的展示快照（字段契约与主 App WidgetBridge 对应）；
/// 读不到快照（签名/容器不通）时优雅降级为「打开 App 同步数据」。
/// 导航类按钮仍是 Link 深链接打开主 App：cherycar://unlock|lock|status|location|refresh。
/// v97 起另有一排交互按钮（controlRow）：Button(intent:) 挂扩展内 Intent，
/// 在扩展进程凭镜像凭据直接发车控命令、不打开 App（见 ControlClient.swift）；
/// 同文件还注册了四个控制中心控件（锁车/启动/寻车/空调）。

// MARK: - 快照（与主 App WidgetBridge.write 的 JSON 字段一一对应）

struct Snapshot: Codable {
    var carName: String
    var plate: String
    var oilSurplus: String
    var mileageSurplus: String
    var odometer: String
    var airState: String
    /// 平均油耗（L/100km，真实字段 averageFuel）；可选是为兼容旧版 App 写的快照（无此键也能解码）
    var averageFuel: String?
    var doorLock: String
    var windowsClosed: Bool
    var online: Bool
    var updatedAt: Double

    /// 状态行（Lu v43：改显锁车状态，原为在线/离线）
    var statusText: String {
        if doorLock == "0" { return "已锁车" }
        if doorLock == "1" { return "未锁车" }
        return "—"
    }
    /// 油耗显示（组件上替代原空调状态，Lu v43）
    var fuelText: String {
        let v = averageFuel ?? ""
        return (v.isEmpty || v == "-") ? "—" : "\(v) L/100km"
    }
    var airText: String {
        // 官方 LdkAirState：0 = 开启 / 1 = 关闭（与直觉相反）
        if airState == "0" { return "已开启" }
        if airState == "1" { return "已关闭" }
        return "—"
    }
    var doorText: String {
        doorLock == "0" ? "已锁" : doorLock == "1" ? "未锁" : "—"
    }
    var windowText: String { windowsClosed ? "已关闭" : "未关闭" }
    var fuelRangeText: String { "油量 \(oilSurplus)% · 续航 \(mileageSurplus) km" }

    // MARK: v140 可配置数据网格（设置页「组件数据」选定项 → 网格格子；
    // ID 与主 App WidgetDataConfig.pool 一致，值全部取快照已有字段）

    /// 数据项短标签（网格格内 label，比设置页池名更短）
    func dataLabel(_ id: String) -> String {
        switch id {
        case "oil": return "油量"
        case "range": return "续航"
        case "fuel": return "平均油耗"
        case "odometer": return "总里程"
        case "door": return "车门"
        case "window": return "车窗"
        case "air": return "空调"
        default: return ""
        }
    }

    /// 数据项显示值 + 单位（单位 nil = 纯文本值，如状态类）
    func dataValue(_ id: String) -> (value: String, unit: String?) {
        switch id {
        case "oil": return (oilSurplus, "%")
        case "range": return (mileageSurplus, "km")
        case "fuel":
            let v = averageFuel ?? ""
            return ((v.isEmpty || v == "-") ? "—" : v, "L/100km")
        case "odometer": return (odometer, "km")
        case "door": return (doorText, nil)
        case "window": return (windowText, nil)
        case "air": return (airText, nil)
        default: return ("—", nil)
        }
    }
}

// MARK: - Timeline

struct Entry: TimelineEntry {
    let date: Date
    let snap: Snapshot?
    /// 主 App 渲好写进 App Group 的本车模型图（无则回退包内 HeroCar 占位图）
    let car: UIImage?
    /// v111 忙碌动作标识（扩展内 Intent 点下即写、Provider 读时校验
    /// 新鲜度）；非 nil 时对应格子渲染转圈执行中。标识与动作一一对应：
    /// lock/start/find/air（v111 原四件）+ stop/winVent/winOpen/winClose/
    /// roofOpen/roofTilt/roofClose/trunk/seatOn/seatOff（v137 新增）
    let busy: String?
    /// v137 可配置按钮：设置页选定的动作 ID 序（App Group 读，缺省四件）
    let buttons: [String]
    /// v140 可配置数据：设置页「组件数据」选定的数据 ID 序
    /// （App Group 读，缺省 = 油量/续航/平均油耗/总里程）
    let dataIDs: [String]
}

struct Provider: TimelineProvider {
    // 与主 App WidgetBridge 保持一致：用签名描述文件里实际授予的 App Group，
    // 自定组名不在签名权限里，容器读不到（见 WidgetBridge 注释）
    static let groupID = "group.8c6ed0795f944b89.5"
    static let snapshotKey = "snapshot.v1"

    static func load() -> Snapshot? {
        guard let defaults = UserDefaults(suiteName: groupID),
              let data = defaults.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    /// 主 App 渲好写进 App Group 的本车模型图（Lu v42：用真模型，不用通用图）
    static func carImage() -> UIImage? {
        guard let dir = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: groupID) else { return nil }
        return UIImage(contentsOfFile: dir.appendingPathComponent("widget-car.png").path)
    }

    /// 当前忙碌动作（扩展内 Intent 写入 widgetBusy.v1）：时间戳距今
    /// 超过 60 秒视为陈旧忽略——Intent 异常死亡没清标记时不永久卡转圈。
    /// v137：阈值 30→60 秒——最坏执行时长（ASD 链 + confirm 轮询上限
    /// 20 秒 + 回读轮询约 4 秒）可超 30 秒，旧阈值会把执行中的标记
    /// 当陈旧丢弃、转圈中途消失
    static func busyAction() -> String? {
        guard let defaults = UserDefaults(suiteName: groupID),
              let obj = defaults.dictionary(forKey: WidgetCarClient.busyKey),
              let action = obj["action"] as? String,
              let ts = (obj["ts"] as? NSNumber)?.doubleValue,
              Date().timeIntervalSince1970 - ts <= 60 else { return nil }
        return action
    }

    /// v137 可配置按钮（设置页「小组件按钮」写 App Group，主 App 侧
    /// WidgetButtonsConfig 与此处同键同缺省）：缺省 = 现状四件；
    /// 键存在但为空数组 = 用户明确一个都不要，照空渲染不回退缺省
    static let buttonsKey = "widgetButtons.v1"
    static let defaultButtons = ["lock", "start", "find", "air"]
    static let knownButtons: Set<String> = ["lock", "air", "start", "engineStop", "find",
                                            "windowVentilate", "windowOpen", "windowClose",
                                            "sunroofOpen", "sunroofTilt", "sunroofClose",
                                            "trunk", "seatHeatOn", "seatHeatOff"]
    static func loadButtons() -> [String] {
        guard let defaults = UserDefaults(suiteName: groupID),
              let arr = defaults.array(forKey: buttonsKey) as? [String] else {
            return defaultButtons
        }
        return arr.filter { knownButtons.contains($0) }
    }

    /// v140 可配置数据（设置页「组件数据」写 App Group，主 App 侧
    /// WidgetDataConfig 与此处同键同缺省）：缺省 = 现状四项；
    /// 键存在但为空数组 = 用户明确一个都不显示，照空渲染不回退缺省
    static let dataKey = "widgetData.v1"
    static let defaultDataIDs = ["oil", "range", "fuel", "odometer"]
    static let knownDataIDs: Set<String> = ["oil", "range", "fuel", "odometer",
                                            "door", "window", "air"]
    static func loadDataIDs() -> [String] {
        guard let defaults = UserDefaults(suiteName: groupID),
              let arr = defaults.array(forKey: dataKey) as? [String] else {
            return defaultDataIDs
        }
        return arr.filter { knownDataIDs.contains($0) }
    }

    func placeholder(in context: Context) -> Entry {
        Entry(date: Date(), snap: nil, car: nil, busy: nil,
              buttons: Self.defaultButtons, dataIDs: Self.defaultDataIDs)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: Date(), snap: Self.load(), car: Self.carImage(),
                         busy: Self.busyAction(), buttons: Self.loadButtons(),
                         dataIDs: Self.loadDataIDs()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let entry = Entry(date: Date(), snap: Self.load(), car: Self.carImage(),
                          busy: Self.busyAction(), buttons: Self.loadButtons(),
                          dataIDs: Self.loadDataIDs())
        let next = Date().addingTimeInterval(1800) // 30 分钟兜底刷新
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - 视图

struct WidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    // 组件配色（白底，与主 App 渲的车图白底一致）：墨色主字 / 灰次字 / 绿（正常）/ 琥珀（注意）
    private let ink = Color(red: 0.09, green: 0.09, blue: 0.10)
    private let sub = Color(white: 0.36)
    private let mint = Color(red: 0.12, green: 0.62, blue: 0.35)
    private let amber = Color(red: 0.69, green: 0.49, blue: 0.18)

    var body: some View {
        Group {
            if let snap = entry.snap {
                switch family {
                case .systemLarge: largeView(snap)
                case .systemMedium: mediumView(snap)
                default: smallView(snap)
                }
            } else {
                emptyView
            }
        }
        .containerBackground(for: .widget) { Color.white }
    }

    private var carName: String {
        let n = entry.snap?.carName ?? ""
        return n.isEmpty ? "瑞云智行" : n
    }

    /// 车图：优先主 App 渲的本车模型图，回退包内占位图
    @ViewBuilder private var carPic: some View {
        if let ui = entry.car {
            Image(uiImage: ui).resizable().scaledToFit()
        } else {
            Image("HeroCar").resizable().scaledToFit()
        }
    }

    /// 锁车状态徽章（v47 美化）：已锁=绿、未锁=琥珀，胶囊底 + 锁图标
    private func lockPill(_ s: Snapshot) -> some View {
        let locked = s.doorLock == "0"
        let known = s.doorLock == "0" || s.doorLock == "1"
        let tint = !known ? sub : (locked ? mint : amber)
        return HStack(spacing: 3) {
            Image(systemName: locked ? "lock.fill" : "lock.open.fill")
                .font(.system(size: 8.5, weight: .semibold))
            Text(s.statusText)
                .font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(tint.opacity(0.13)))
    }

    /// 油量条（v47）：低于 20% 变琥珀色；调用方给高度与宽度
    private func fuelBar(_ s: Snapshot) -> some View {
        let pct = Double(s.oilSurplus) ?? 0
        return GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.08))
                Capsule()
                    .fill(pct < 20 ? amber : mint)
                    .frame(width: g.size.width * CGFloat(min(max(pct, 0), 100)) / 100)
            }
        }
    }

    private func updatedText(_ s: Snapshot) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return "更新于 \(f.string(from: Date(timeIntervalSince1970: s.updatedAt)))"
    }

    // MARK: v140 数据网格（Lu 定：规整等宽网格替掉主次悬殊的艺术排版；
    // label 在上、值在下，等宽分栏对齐成线；油量格内带量条。
    // 渲染集合 = 设置页「组件数据」选定序，各尺寸按格数截断：
    // 小号 2 列 × 2 行 = 前 4 项 / 中号 2 列 × 3 行 = 前 6 项 /
    // 大号 3 列 × 2 行 = 前 6 项）

    /// 数据格：label（上）→ 值 + 单位（下）→ 油量格再挂一条量条
    private func dataCell(_ id: String, _ s: Snapshot, valueSize: CGFloat) -> some View {
        let dv = s.dataValue(id)
        return VStack(alignment: .leading, spacing: 1) {
            Text(s.dataLabel(id))
                .font(.system(size: 9.5))
                .foregroundStyle(sub)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(dv.value)
                    .font(.system(size: valueSize, weight: .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let unit = dv.unit {
                    Text(unit)
                        .font(.system(size: 9))
                        .foregroundStyle(sub)
                        .lineLimit(1)
                }
            }
            if id == "oil" {
                fuelBar(s)
                    .frame(height: 4)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 等宽网格本体：列数与字号由各尺寸传入，行距统一
    private func dataGrid(_ s: Snapshot, ids: [String], columns: Int,
                          valueSize: CGFloat) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns),
                  alignment: .leading, spacing: 7) {
            ForEach(ids, id: \.self) { id in
                dataCell(id, s, valueSize: valueSize)
            }
        }
    }

    private var emptyView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("瑞云智行")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ink)
            Text("打开 App 同步数据")
                .font(.system(size: 12))
                .foregroundStyle(sub)
            Spacer()
            Image(systemName: "car.fill")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(sub)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(URL(string: "cherycar://status"))
    }

    // 小号（v140）：车名（字号调小）+ 锁车徽章一行 / 车图放大独占
    // 一行 / 数据网格（2 列 × 2 行 = 选定前 4 项，label 上值下；
    // 车门状态选入网格时顶部锁车徽章让位、不重复显示）/ 图标行
    // （可配置按钮）收底。v139 的油量纵排组并入统一网格
    private func smallView(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(carName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                Spacer()
                if !entry.dataIDs.prefix(4).contains("door") {
                    lockPill(s)
                }
            }
            carPic
                .frame(height: 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !entry.dataIDs.isEmpty {
                dataGrid(s, ids: Array(entry.dataIDs.prefix(4)), columns: 2, valueSize: 14.5)
            }
            Divider().background(Color.black.opacity(0.06))
            iconRow(s)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(URL(string: "cherycar://status"))
    }

    /// 小号图标行（v137）：设置页选定的动作（最多 4 个）渲染成图标按钮，
    /// 与中/大号同一套小组件 Intent（带忙碌标记）；忙碌时图标位换转圈
    private func iconRow(_ s: Snapshot) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(entry.buttons.prefix(4)), id: \.self) { id in
                iconCell(id, s)
            }
        }
    }

    /// 图标格本体：忙碌时图标位换转圈，其余与常态同几何
    private func iconButton<I: AppIntent>(icon: String, busy: Bool, intent: I) -> AnyView {
        AnyView(
            Button(intent: intent) {
                Group {
                    if busy {
                        ProgressView()
                            .controlSize(.small)
                            .tint(ink)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 15, weight: .light))
                    }
                }
                .foregroundStyle(ink)
                .opacity(busy ? 0.65 : 1)
                .frame(maxWidth: .infinity, minHeight: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        )
    }

    /// 小号图标格（按动作 ID 分发到对应的小组件 Intent）：锁/空调两格的
    /// 图标与目标随快照状态翻转（已锁→解锁图标、空调开→关），与中/大号
    /// 文字格同一口径（actionIcon / actionLabel 共用）
    private func iconCell(_ id: String, _ s: Snapshot) -> AnyView {
        let busy = entry.busy == busyID(id)
        let icon = actionIcon(id, s)
        switch id {
        case "lock":
            if s.doorLock == "0" {
                return iconButton(icon: icon, busy: busy, intent: UnlockCarWidgetIntent())
            }
            return iconButton(icon: icon, busy: busy, intent: LockCarWidgetIntent())
        case "air":
            return iconButton(icon: icon, busy: busy, intent: AirToggleWidgetIntent())
        case "start":
            return iconButton(icon: icon, busy: busy, intent: WidgetStartEngineIntent())
        case "engineStop":
            return iconButton(icon: icon, busy: busy, intent: WidgetEngineStopIntent())
        case "find":
            return iconButton(icon: icon, busy: busy, intent: WidgetFindCarIntent())
        case "windowVentilate":
            return iconButton(icon: icon, busy: busy, intent: WidgetWindowVentilateIntent())
        case "windowOpen":
            return iconButton(icon: icon, busy: busy, intent: WidgetWindowOpenIntent())
        case "windowClose":
            return iconButton(icon: icon, busy: busy, intent: WidgetWindowCloseIntent())
        case "sunroofOpen":
            return iconButton(icon: icon, busy: busy, intent: WidgetSunroofOpenIntent())
        case "sunroofTilt":
            return iconButton(icon: icon, busy: busy, intent: WidgetSunroofTiltIntent())
        case "sunroofClose":
            return iconButton(icon: icon, busy: busy, intent: WidgetSunroofCloseIntent())
        case "trunk":
            return iconButton(icon: icon, busy: busy, intent: WidgetTrunkUnlockIntent())
        case "seatHeatOn":
            return iconButton(icon: icon, busy: busy, intent: WidgetSeatHeatOnIntent())
        case "seatHeatOff":
            return iconButton(icon: icon, busy: busy, intent: WidgetSeatHeatOffIntent())
        default:
            return AnyView(EmptyView())
        }
    }

    // MARK: 动作元数据（设置页动作池的组件侧镜像：ID 序与主 App
    // WidgetButtonsConfig.pool 一致；标签为格内短文案，锁/空调随状态翻转）

    /// 动作 ID → 忙碌标记（与 ControlClient 各 Widget Intent 的 markBusy 一致）
    private func busyID(_ id: String) -> String {
        switch id {
        case "lock": return "lock"
        case "air": return "air"
        case "start": return "start"
        case "engineStop": return "stop"
        case "find": return "find"
        case "windowVentilate": return "winVent"
        case "windowOpen": return "winOpen"
        case "windowClose": return "winClose"
        case "sunroofOpen": return "roofOpen"
        case "sunroofTilt": return "roofTilt"
        case "sunroofClose": return "roofClose"
        case "trunk": return "trunk"
        case "seatHeatOn": return "seatOn"
        case "seatHeatOff": return "seatOff"
        default: return id
        }
    }

    /// 动作图标：锁格按快照翻转（已锁显示解锁图标、未锁显示上锁图标）
    private func actionIcon(_ id: String, _ s: Snapshot) -> String {
        switch id {
        case "lock": return s.doorLock == "0" ? "lock.open.fill" : "lock.fill"
        case "air": return "snowflake"
        case "start": return "power"
        case "engineStop": return "stop.circle"
        case "find": return "megaphone.fill"
        case "windowVentilate": return "wind"
        case "windowOpen": return "arrow.down.to.line"
        case "windowClose": return "arrow.up.to.line"
        case "sunroofOpen": return "sun.max"
        case "sunroofTilt": return "sun.haze"
        case "sunroofClose": return "sun.min"
        case "trunk": return "car.rear.fill"
        case "seatHeatOn": return "flame.fill"
        case "seatHeatOff": return "flame"
        default: return "circle"
        }
    }

    /// 动作格内短标签：锁/空调随状态翻转为目标动作，其余恒定
    private func actionLabel(_ id: String, _ s: Snapshot) -> String {
        switch id {
        case "lock": return s.doorLock == "0" ? "解锁" : "上锁"
        case "air": return s.airState == "0" ? "关空调" : "开空调"
        case "start": return "启动"
        case "engineStop": return "熄火"
        case "find": return "寻车"
        case "windowVentilate": return "通风"
        case "windowOpen": return "开窗"
        case "windowClose": return "关窗"
        case "sunroofOpen": return "开天窗"
        case "sunroofTilt": return "翘起"
        case "sunroofClose": return "关天窗"
        case "trunk": return "后备箱"
        case "seatHeatOn": return "加热开"
        case "seatHeatOff": return "加热关"
        default: return ""
        }
    }

    // 中号（v140）：左列车图（放大）+ 车名（调小）；右 = 数据网格
    // （2 列 × 3 行 = 选定前 6 项，与小/大号同一套网格语言）；
    // 下排可配置按钮行。v137 的油量主角行 + 三项分栏并入统一网格
    private func mediumView(_ s: Snapshot) -> some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    carPic
                        .frame(height: 64)
                    Text(carName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                }
                .frame(width: 132, alignment: .leading)
                if !entry.dataIDs.isEmpty {
                    dataGrid(s, ids: Array(entry.dataIDs.prefix(6)), columns: 2, valueSize: 15)
                }
                Spacer()
            }
            controlRow(s)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // 大号（v140）：层级 = 头部（车图放大 + 车名调小/车牌/锁车徽章）
    // → 数据网格（3 列 × 2 行 = 选定前 6 项，label 上值下；车门/
    // 车窗选入网格后，头部锁车徽章与状态徽标行对应项自动让位、
    // 不重复显示同一数据）→ 状态行（未入网格的车门/车窗徽标 +
    // 更新时间弱化）→ 可配置按钮区收底（最多 3 排 × 4 = 12）。
    // 区块间 Spacer(minLength:) 摊匀纵向留白（v139）；按钮 3 排
    // （>8 个）时紧凑档：车图 92→72、Spacer 下限 10→8、按钮格
    // 纵向内边距 8→6、排距 8→7，最坏构成总高仍入框不裁切
    private func largeView(_ s: Snapshot) -> some View {
        let compact = entry.buttons.count > 8
        let gridIDs = Array(entry.dataIDs.prefix(6))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                carPic
                    .frame(height: compact ? 72 : 92)
                VStack(alignment: .leading, spacing: 4) {
                    Text(carName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    Text(s.plate)
                        .font(.system(size: 11.5))
                        .foregroundStyle(sub)
                        .lineLimit(1)
                    if !gridIDs.contains("door") {
                        lockPill(s)
                    }
                }
                Spacer()
            }
            Spacer(minLength: compact ? 8 : 10)
            if !gridIDs.isEmpty {
                dataGrid(s, ids: gridIDs, columns: 3, valueSize: 16.5)
            }
            Spacer(minLength: compact ? 8 : 10)
            HStack(spacing: 8) {
                if !gridIDs.contains("door") {
                    statusBadge(text: "车门 \(s.doorText)",
                                tint: s.doorLock == "0" ? mint : (s.doorLock == "1" ? amber : sub))
                }
                if !gridIDs.contains("window") {
                    statusBadge(text: "车窗 \(s.windowText)",
                                tint: s.windowsClosed ? mint : amber)
                }
                Spacer()
                Text(updatedText(s))
                    .font(.system(size: 10))
                    .foregroundStyle(Color(white: 0.55))
            }
            Spacer(minLength: compact ? 8 : 10)
            buttonGrid(s, compact: compact)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .widgetURL(URL(string: "cherycar://status"))
    }

    /// 状态徽标（圆点 + 文案的胶囊，与锁车徽章同语言，替掉旧分隔线列表）
    private func statusBadge(text: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ink)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.black.opacity(0.05)))
    }

    /// v97 交互按钮行（v137 改可配置）：点按在扩展进程后台执行车控
    /// 命令、不打开 App（Button(intent:) 挂 ControlClient.swift 里的
    /// 扩展内 Intent，走凭据镜像自走 ASD 链 + cloudrive 签名；动作后
    /// 回写快照刷新状态）。渲染集合与顺序 = 设置页「小组件按钮」的
    /// 选定序（entry.buttons，缺省四件 lock/start/find/air）；中号
    /// 一排最多 4 格、大号最多 3 排 × 4 格（v139 由 8 升到 12）、
    /// 小号图标行最多 4 个，超出按序截断。锁车格按快照 doorLock 显示当前可执行动作
    /// （已锁→解锁、未锁→上锁），空调格按 airState 显示目标。
    private func controlRow(_ s: Snapshot) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(entry.buttons.prefix(4)), id: \.self) { id in
                actionCell(id, s)
            }
        }
    }

    /// 大号按钮区：最多 12 格、每排 4 格、最多 3 排（v139 由 8 升 12；
    /// 选定不足 4 个时只有一排）；compact 时排距与格高齐压保入框
    private func buttonGrid(_ s: Snapshot, compact: Bool) -> some View {
        let ids = Array(entry.buttons.prefix(12))
        let rows = stride(from: 0, to: ids.count, by: 4).map {
            Array(ids[$0..<min($0 + 4, ids.count)])
        }
        return VStack(spacing: compact ? 7 : 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { id in
                        actionCell(id, s, compact: compact)
                    }
                }
            }
        }
    }

    /// 文字格工厂（按动作 ID 分发到对应的小组件 Intent；图标/标签/
    /// 忙碌标识走 actionIcon / actionLabel / busyID 三张共用表）
    private func actionCell(_ id: String, _ s: Snapshot, compact: Bool = false) -> AnyView {
        let busy = entry.busy == busyID(id)
        let icon = actionIcon(id, s)
        let label = actionLabel(id, s)
        switch id {
        case "lock":
            if s.doorLock == "0" {
                return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: UnlockCarWidgetIntent()))
            }
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: LockCarWidgetIntent()))
        case "air":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: AirToggleWidgetIntent()))
        case "start":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetStartEngineIntent()))
        case "engineStop":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetEngineStopIntent()))
        case "find":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetFindCarIntent()))
        case "windowVentilate":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetWindowVentilateIntent()))
        case "windowOpen":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetWindowOpenIntent()))
        case "windowClose":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetWindowCloseIntent()))
        case "sunroofOpen":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetSunroofOpenIntent()))
        case "sunroofTilt":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetSunroofTiltIntent()))
        case "sunroofClose":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetSunroofCloseIntent()))
        case "trunk":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetTrunkUnlockIntent()))
        case "seatHeatOn":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetSeatHeatOnIntent()))
        case "seatHeatOff":
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: WidgetSeatHeatOffIntent()))
        default:
            return AnyView(EmptyView())
        }
    }

    /// 单格：busy 时图标位换不定式 ProgressView 转圈（小组件里能真正动起来
    /// 的呈现）、文案换「执行中」、整体降亮——点没点到一眼可见；几何与
    /// 常态完全一致（同内边距 / 圆角 / 底色深度只微调），不跳版。
    private func controlCell<I: AppIntent>(_ icon: String, _ label: String, busy: Bool, compact: Bool = false, intent: I) -> some View {
        Button(intent: intent) {
            VStack(spacing: 3) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(ink)
                        .frame(height: 19)
                    Text("执行中")
                        .font(.system(size: 10))
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .light))
                    Text(label)
                        .font(.system(size: 10))
                }
            }
            .foregroundStyle(ink)
            .opacity(busy ? 0.65 : 1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 6 : 8)
            .background(Color.black.opacity(busy ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

}

// MARK: - Widget 定义

struct CarWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CheryCarWidget", provider: Provider()) { entry in
            WidgetView(entry: entry)
        }
        .configurationDisplayName("瑞云智行")
        .description("车辆状态与快捷控制")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - 控制中心控件（v97 建 4 个，v137 补到 14 个）
//
// 全部控件的动作都由 ControlClient.swift 的扩展内 Intent 在扩展进程
// 后台执行（凭据镜像 + ASD 链 + cloudrive 签名），点完不打开 App；
// 开关状态读桌面小组件同一份快照（Provider.load），动作完成后 Intent
// 会回读车况回写快照，系统随之重读、开关态刷新。

/// 锁车开关：状态读快照 doorLock（0=已锁 / 1=未锁）
struct LockValueProvider: ControlValueProvider {
    var previewValue: Bool { true }
    func currentValue() async throws -> Bool {
        Provider.load()?.doorLock == "0"
    }
}

struct LockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.lock",
                                   provider: LockValueProvider()) { locked in
            ControlWidgetToggle(isOn: locked, action: SetLockStateIntent()) {
                Label(locked ? "已锁车" : "未锁车", systemImage: locked ? "lock.fill" : "lock.open.fill")
            }
        }
        .displayName("锁车")
        .description("远程上锁 / 解锁，不打开 App")
    }
}

/// 空调开关：状态读快照 airState（官方枚举 0=开 / 1=关，与直觉相反）
struct AirValueProvider: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool {
        Provider.load()?.airState == "0"
    }
}

struct AirControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.air",
                                   provider: AirValueProvider()) { on in
            ControlWidgetToggle(isOn: on, action: SetAirStateIntent()) {
                Label(on ? "空调开" : "空调关", systemImage: "snowflake")
            }
        }
        .displayName("空调")
        .description("远程开 / 关空调，不打开 App")
    }
}

struct StartEngineControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.start") {
            ControlWidgetButton(action: StartEngineWidgetIntent()) {
                Label("远程启动", systemImage: "power")
            }
        }
        .displayName("远程启动")
        .description("远程启动车辆，不打开 App")
    }
}

struct FindCarControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.find") {
            ControlWidgetButton(action: FindCarWidgetIntent()) {
                Label("寻车", systemImage: "megaphone.fill")
            }
        }
        .displayName("寻车")
        .description("闪灯鸣笛寻车，不打开 App")
    }
}

// MARK: - v137 新增 10 个控制中心 Button 控件（有真命令的动作补齐；
// Intent 全部在 ControlClient.swift、isDiscoverable = false 不进
// 快捷指令目录；占位 6 个（尾门/方向盘加热/一键升温）不做控件）

struct EngineStopControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.engineStop") {
            ControlWidgetButton(action: EngineStopIntent()) {
                Label("熄火", systemImage: "stop.circle")
            }
        }
        .displayName("熄火")
        .description("远程熄火，不打开 App")
    }
}

struct WindowVentilateControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.windowVentilate") {
            ControlWidgetButton(action: WindowVentilateIntent()) {
                Label("车窗通风", systemImage: "wind")
            }
        }
        .displayName("车窗通风")
        .description("车窗通风，不打开 App")
    }
}

struct WindowOpenControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.windowOpen") {
            ControlWidgetButton(action: WindowOpenIntent()) {
                Label("打开车窗", systemImage: "arrow.down.to.line")
            }
        }
        .displayName("打开车窗")
        .description("四窗全开，不打开 App")
    }
}

struct WindowCloseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.windowClose") {
            ControlWidgetButton(action: WindowCloseIntent()) {
                Label("关闭车窗", systemImage: "arrow.up.to.line")
            }
        }
        .displayName("关闭车窗")
        .description("关闭车窗，不打开 App")
    }
}

struct SunroofOpenControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.sunroofOpen") {
            ControlWidgetButton(action: SunroofOpenIntent()) {
                Label("打开天窗", systemImage: "sun.max")
            }
        }
        .displayName("打开天窗")
        .description("打开天窗，不打开 App")
    }
}

struct SunroofTiltControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.sunroofTilt") {
            ControlWidgetButton(action: SunroofTiltIntent()) {
                Label("天窗翘起", systemImage: "sun.haze")
            }
        }
        .displayName("天窗翘起")
        .description("天窗翘起，不打开 App")
    }
}

struct SunroofCloseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.sunroofClose") {
            ControlWidgetButton(action: SunroofCloseIntent()) {
                Label("关闭天窗", systemImage: "sun.min")
            }
        }
        .displayName("关闭天窗")
        .description("关闭天窗，不打开 App")
    }
}

struct TrunkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.trunk") {
            ControlWidgetButton(action: TrunkUnlockIntent()) {
                Label("解锁后备箱", systemImage: "car.rear.fill")
            }
        }
        .displayName("解锁后备箱")
        .description("解锁后备箱，不打开 App")
    }
}

struct SeatHeatOnControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.seatHeatOn") {
            ControlWidgetButton(action: SeatHeatOnIntent()) {
                Label("打开主驾座椅加热", systemImage: "flame.fill")
            }
        }
        .displayName("打开主驾座椅加热")
        .description("打开主驾座椅加热，不打开 App")
    }
}

struct SeatHeatOffControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.seatHeatOff") {
            ControlWidgetButton(action: SeatHeatOffIntent()) {
                Label("关闭主驾座椅加热", systemImage: "flame")
            }
        }
        .displayName("关闭主驾座椅加热")
        .description("关闭主驾座椅加热，不打开 App")
    }
}

@main
struct CheryCarWidgets: WidgetBundle {
    var body: some Widget {
        CarWidget()
        LockControl()
        StartEngineControl()
        FindCarControl()
        AirControl()
        EngineStopControl()
        WindowVentilateControl()
        WindowOpenControl()
        WindowCloseControl()
        SunroofOpenControl()
        SunroofTiltControl()
        SunroofCloseControl()
        TrunkControl()
        SeatHeatOnControl()
        SeatHeatOffControl()
    }
}
