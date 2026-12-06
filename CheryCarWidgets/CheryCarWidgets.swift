import AppIntents
import WidgetKit
import SwiftUI

/// 奇瑞车控桌面小组件（仿参考视频三档）：近黑极简、白字线性图标。
/// 数据只读主 App 写入 App Group 的展示快照（字段契约与主 App WidgetBridge 对应）；
/// 读不到快照（签名/容器不通）时优雅降级为「打开 App 同步数据」。
/// 导航类按钮仍是 Link 深链接打开主 App：cherycar://unlock|lock|status|location|refresh。
/// v97 起另有一排交互按钮（controlRow）：Button(intent:) 挂扩展内 Intent，
/// 在扩展进程凭镜像凭据直接发车控命令、不打开 App（见 ControlClient.swift）；
/// 同文件还注册控制中心控件（v141 收敛为 10 个：锁车/空调/发动机/车窗/
/// 天窗/座椅加热 6 个开关 Toggle + 寻车/车窗通风/天窗翘起/解锁后备箱
/// 4 个 Button）。

// MARK: - 快照（与主 App WidgetBridge.write 的 JSON 字段一一对应）

/// 油箱容积镜像常量（v149）：主 App Theme.swift 的 FuelTank 为
/// 准（55L，Lu 的艾瑞泽 8 高能版 2.0T 御+ 参数），改值须两处同步。
/// 组件侧凭快照里的油量百分比同常量换算升数，一位小数。
private enum FuelTank {
    static let capacityLiters: Double = 55
    static func litersText(percent: Double) -> String {
        String(format: "%.1fL", percent * capacityLiters / 100)
    }
}

struct Snapshot: Codable {
    var carName: String
    var plate: String
    var oilSurplus: String
    var mileageSurplus: String
    var odometer: String
    var airState: String
    /// 平均油耗（L/100km，真实字段 平均油耗字段）；可选是为兼容旧版 App 写的快照（无此键也能解码）
    var averageFuel: String?
    var doorLock: String
    /// v141 开关面判定字段（发动机/天窗/主驾座椅加热的当前状态）；
    /// 可选是为兼容旧版 App 写的快照（无此三键也能解码，缺失按未开处理）
    var engineState: String?
    var sunroofOperateState: String?
    /// v171：天窗跨车型判定合判字段（旧快照无此键也能解码）
    var sunroofState: String?
    var dSeatHeatingState: String?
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
        // 官方 官方空调状态枚举：0 = 开启 / 1 = 关闭（与直觉相反）
        if airState == "0" { return "已开启" }
        if airState == "1" { return "已关闭" }
        return "—"
    }
    var doorText: String {
        doorLock == "0" ? "已锁" : doorLock == "1" ? "未锁" : "—"
    }
    var windowText: String { windowsClosed ? "已关闭" : "未关闭" }
    /// v141 开关面判定：天窗 "7" 已打开 / "1" 翘起都算开面；
    /// 主驾座椅加热状态 > 0 = 开着。字段缺失（旧快照）一律按关面
    /// v198：发动机改与主 App 同口径的正向判定——只有状态
    /// 字段 == "1" 才算运行中（主 App v196 已改，此前组件侧
    /// 仍按「有值且非 0」的负向规则，值域外哨兵会被误读成
    /// 运行中，Lu 实测组件发动机按钮与主页不一致）
    var engineOn: Bool {
        (engineState ?? "") == "1"
    }
    /// v171：天窗开面判定改跨车型三态合判（与主 App sunroofPose
    /// 同口径的本地镜像：0=关 1=翘 2=开 3=未知；翘/开都算开面）
    var sunroofPose: Int {
        switch sunroofOperateState ?? "" {
        case "2": return 0
        case "1", "8": return 1
        case "3", "6", "7": return 2
        default: break
        }
        switch sunroofState ?? "" {
        case "0", "1", "255", "0xFF": return 0
        case "12": return 1
        case "-", "": return 3
        default: return 2
        }
    }
    var sunroofOpenOrTilted: Bool {
        sunroofPose == 2 || sunroofPose == 1
    }
    var seatHeatOn: Bool { (Int(dSeatHeatingState ?? "") ?? 0) > 0 }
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
        case "oil":
            // v149：单位串带升数 → 渲染成「38 % · 20.9L」
            var unit = "%"
            if let pct = Double(oilSurplus) { unit += " · " + FuelTank.litersText(percent: pct) }
            return (oilSurplus, unit)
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
    /// App 选定的自定义照片，或主 App 渲染的本车模型图。
    let car: UIImage?
    /// v111 忙碌动作标识集（扩展内 Intent 点下即写、Provider 读时校验
    /// 新鲜度）；集合内的动作对应格子渲染转圈执行中，其余格子不变。
    /// v149 改集合：标记按动作分键存放，多动作互不覆盖。标识与动作
    /// 一一对应：lock/find/air/winVent/roofTilt/trunk（单向动作）+
    /// engine/windows/sunroof/seatHeat（v141 合并后的四个开关）
    let busy: Set<String>
    /// v137 可配置按钮：设置页选定的动作 ID 序（App Group 读，缺省四件）
    let buttons: [String]
    /// v140 可配置数据：设置页「组件数据」选定的数据 ID 序
    /// （App Group 读，缺省 = 油量/续航/平均油耗/总里程）
    let dataIDs: [String]
    /// v160：组容器与钥匙串两条通道都拿不到车图时为真——
    /// 中 / 大号布局据此走无图降级（收起图位），而不是摆一张
    /// 通用占位车图。兜底通道下主 App 另存了压缩车图副本进
    /// 钥匙串（见 Provider.carImage），故自签装机一般不为真
    let imageless: Bool
}

struct Provider: TimelineProvider {
    // 与主 App WidgetBridge 保持一致：用签名描述文件里实际授予的 App Group，
    // 自定组名不在签名权限里，容器读不到（见 WidgetBridge 注释）
    static let groupID = "group.8c6ed0795f944b89.5"
    static let snapshotKey = "snapshot.v1"

    static func load() -> Snapshot? {
        if let defaults = UserDefaults(suiteName: groupID),
           let data = defaults.data(forKey: snapshotKey),
           let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
            return snap
        }
        // v160 兜底：组读不到（自签证书的描述文件里没这个组）→
        // 钥匙串副本（主 App WidgetBridge / 扩展 storeSnapshot 双写）
        if let json = SharedKeychain.load(account: SharedKeychain.snapshotAccount),
           let data = json.data(using: .utf8) {
            return try? JSONDecoder().decode(Snapshot.self, from: data)
        }
        return nil
    }

    /// 组容器与钥匙串两条通道是否都拿不到车图：布局据此判
    /// 无图降级（见 Entry.imageless）。任一来源有图即为假
    static func carImageMissing() -> Bool {
        if let dir = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: groupID),
           FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("widget-car.png").path) {
            return false
        }
        return SharedKeychain.loadData(account: SharedKeychain.carImageAccount) == nil
    }

    /// 自定义照片优先；未设置则使用现有车模图。每种图均先读组容器，
    /// 再读各自的钥匙串副本，避免自动渲染覆盖用户照片。
    static func carImage() -> UIImage? {
        let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
        if let dir, let photo = UIImage(contentsOfFile:
            dir.appendingPathComponent("widget-car-custom.jpg").path) {
            return photo
        }
        if let data = SharedKeychain.loadData(account: "widget.customCarPhoto.v1"),
           let photo = UIImage(data: data) {
            return photo
        }
        if let dir,
           let img = UIImage(contentsOfFile:
                dir.appendingPathComponent("widget-car.png").path) {
            return img
        }
        if let data = SharedKeychain.loadData(account: SharedKeychain.carImageAccount) {
            return UIImage(data: data)
        }
        return nil
    }

    /// 当前忙碌动作集（扩展内 Intent 写入 widgetBusy.v2 的
    /// [动作: 时间戳] 字典）：单条时间戳距今超过 60 秒视为陈旧剔除
    /// ——Intent 异常死亡没清标记时不永久卡转圈。v137：阈值 30→60
    /// 秒——最坏执行时长（ASD 链 + confirm 轮询上限 20 秒 + 回读
    /// 轮询约 4 秒）可超 30 秒，旧阈值会把执行中的标记当陈旧丢弃、
    /// 转圈中途消失
    static func busyActions() -> Set<String> {
        var map: [String: Double]?
        if let defaults = UserDefaults(suiteName: groupID) {
            map = defaults.dictionary(forKey: WidgetCarClient.busyKey)
                as? [String: Double]
        }
        // v160 兜底：组读不到 → 钥匙串副本（markBusy/clearBusy 双写）
        if map == nil,
           let json = SharedKeychain.load(account: SharedKeychain.busyAccount),
           let data = json.data(using: .utf8) {
            map = (try? JSONSerialization.jsonObject(with: data)) as? [String: Double]
        }
        guard let map else { return [] }
        let now = Date().timeIntervalSince1970
        return Set(map.filter { now - $0.value <= 60 }.keys)
    }

    /// 最近一次小组件动作完成时刻（clearBusy 写）：30 秒内视为
    /// 「刚翻面」窗口，getTimeline 跳过自拉（见彼处根因注释）
    static func lastActionAt() -> Double {
        let g = UserDefaults(suiteName: groupID)?
            .double(forKey: WidgetCarClient.lastActionKey) ?? 0
        if g > 0 { return g }
        // v160 兜底：组里没有 → 钥匙串副本（clearBusy 双写）
        if let s = SharedKeychain.load(account: SharedKeychain.lastActionAccount),
           let v = Double(s) {
            return v
        }
        return 0
    }

    /// v137 可配置按钮（设置页「小组件按钮」写 App Group，主 App 侧
    /// WidgetButtonsConfig 与此处同键同缺省）：缺省 = 现状四件；
    /// 键存在但为空数组 = 用户明确一个都不要，照空渲染不回退缺省。
    /// v141：池子合并成 10 个开关/动作；已存的旧 ID 在此独立迁移
    /// （映射 + 取首次位置 + 去重，与主 App 侧 migrated 同口径）——
    /// 存储数组在主 App 下次保存前仍可能是旧 ID，组件侧不能只过滤
    static let buttonsKey = "widgetButtons.v1"
    static let defaultButtons = ["lock", "engine", "air", "find"]
    static let knownButtons: Set<String> = ["lock", "air", "engine", "find",
                                            "windows", "windowVentilate",
                                            "sunroof", "sunroofTilt",
                                            "trunk", "seatHeat"]
    static let legacyButtonMap: [String: String] = [
        "start": "engine", "engineStop": "engine",
        "windowOpen": "windows", "windowClose": "windows",
        "sunroofOpen": "sunroof", "sunroofClose": "sunroof",
        "seatHeatOn": "seatHeat", "seatHeatOff": "seatHeat",
    ]
    static func loadButtons() -> [String] {
        var stored: [String]?
        if let defaults = UserDefaults(suiteName: groupID) {
            stored = defaults.array(forKey: buttonsKey) as? [String]
        }
        // v160 兜底：组读不到 → 钥匙串副本（主 App 保存时双写）
        if stored == nil,
           let json = SharedKeychain.load(account: SharedKeychain.buttonsAccount),
           let data = json.data(using: .utf8) {
            stored = (try? JSONSerialization.jsonObject(with: data)) as? [String]
        }
        guard let arr = stored else { return defaultButtons }
        var seen = Set<String>()
        var out: [String] = []
        for raw in arr {
            let id = legacyButtonMap[raw] ?? raw
            guard knownButtons.contains(id) else { continue }
            if seen.insert(id).inserted { out.append(id) }
        }
        return out
    }

    /// v140 可配置数据（设置页「组件数据」写 App Group，主 App 侧
    /// WidgetDataConfig 与此处同键同缺省）：缺省 = 现状四项；
    /// 键存在但为空数组 = 用户明确一个都不显示，照空渲染不回退缺省
    static let dataKey = "widgetData.v1"
    static let defaultDataIDs = ["oil", "range", "fuel", "odometer"]
    static let knownDataIDs: Set<String> = ["oil", "range", "fuel", "odometer",
                                            "door", "window", "air"]
    static func loadDataIDs() -> [String] {
        var stored: [String]?
        if let defaults = UserDefaults(suiteName: groupID) {
            stored = defaults.array(forKey: dataKey) as? [String]
        }
        // v160 兜底：组读不到 → 钥匙串副本（主 App 保存时双写）
        if stored == nil,
           let json = SharedKeychain.load(account: SharedKeychain.dataAccount),
           let data = json.data(using: .utf8) {
            stored = (try? JSONSerialization.jsonObject(with: data)) as? [String]
        }
        guard let arr = stored else { return defaultDataIDs }
        return arr.filter { knownDataIDs.contains($0) }
    }

    func placeholder(in context: Context) -> Entry {
        Entry(date: Date(), snap: nil, car: nil, busy: [],
              buttons: Self.defaultButtons, dataIDs: Self.defaultDataIDs,
              imageless: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: Date(), snap: Self.load(), car: Self.carImage(),
                         busy: Self.busyActions(), buttons: Self.loadButtons(),
                         dataIDs: Self.loadDataIDs(),
                         imageless: Self.carImageMissing()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        // v148 组件自拉（Lu 定）：构建 entry 前先用 SharedCreds 镜像会话
        // 在扩展内只读拉一次最新车况、按 WidgetBridge 同口径合并写回
        // 快照，再用新快照建 entry；不再只被动等主 App 写快照。
        // 失败一律静默回退现有快照（无凭据 / 网络失败 / 会话过期都不让
        // 组件空白或报错）；信号量等约 9 秒封顶，超时即用旧快照出
        // entry。刷新节奏维持 .after 30 分钟（系统组件刷新预算内）；
        // getSnapshot 不拉取、维持读现有快照。自拉只更新数字快照，
        // 车图仍由主 App 渲染（图的新鲜度维持现状）。
        // v149 跳过规则（小组件 busy 呈现不稳的根因修复）：v148 的
        // 自拉给每次 timeline 构建都加了最长 9 秒的网络等待，而按钮
        // 的转圈 / 翻面恰恰全靠 Intent 写标记后触发的两次重载出图
        // ——markBusy 的重载被自拉堵在建 entry 之前：动作慢则转圈
        // 迟到数秒，动作快则标记已被 clearBusy 清掉、两次重载又被
        // 系统合并，忙碌帧直接被吞（Lu 实测「时有时无」）。现由
        // 动作引发的重载一律跳过自拉、拿现成快照立刻建 entry：
        // ① 有动作正在执行（busy 非空）；② 动作刚完成 30 秒内
        // （clearBusy 记的完成时刻，翻面重载）；③ 快照本就新鲜
        // （<20 秒，动作链自己刚回读写回）。常规 30 分钟节奏与其
        // 它重载不受影响，自拉照常。
        let busyNow = Self.busyActions()
        let snapFresh = Self.load().map {
            Date().timeIntervalSince1970 - $0.updatedAt < 20
        } ?? false
        let justActed = Date().timeIntervalSince1970 - Self.lastActionAt() < 30
        if busyNow.isEmpty && !justActed && !snapFresh,
           let creds = WidgetCarClient.loadCreds() {
            let sem = DispatchSemaphore(value: 0)
            Task {
                await WidgetCarClient.refreshSnapshotForTimeline(creds)
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 9)
        }
        let entry = Entry(date: Date(), snap: Self.load(), car: Self.carImage(),
                          busy: Self.busyActions(), buttons: Self.loadButtons(),
                          dataIDs: Self.loadDataIDs(),
                          imageless: Self.carImageMissing())
        let next = Date().addingTimeInterval(1800) // 30 分钟兜底刷新
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - 视图

struct WidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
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
        .containerBackground(for: .widget) {
            LinearGradient(
                colors: family == .systemLarge && largeDark
                    ? [Color(red: 0.11, green: 0.17, blue: 0.22), largeBg]
                    : [Color(red: 0.90, green: 0.95, blue: 1.0), Color.white],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }

    // MARK: 大号配色（v205 参考图：浅 = 近白底 + 白格 + 深字 +
    // 蓝数值；深 = 深灰底 + 深格 + 白字 + 青蓝数值，跟随系统外观）

    private var largeDark: Bool { colorScheme == .dark }
    private var largeBg: Color {
        largeDark ? Color(red: 0.075, green: 0.08, blue: 0.09)
                  : Color(red: 0.945, green: 0.955, blue: 0.965)
    }
    private var largeTile: Color {
        largeDark ? Color(red: 0.135, green: 0.14, blue: 0.155) : Color.white
    }
    private var largeInk: Color { largeDark ? Color(white: 0.96) : ink }
    private var largeSub: Color { largeDark ? Color(white: 0.55) : sub }
    private var largeAccent: Color {
        largeDark ? Color(red: 0.25, green: 0.78, blue: 0.87)
                  : Color(red: 0.13, green: 0.45, blue: 0.95)
    }

    private var carName: String {
        let n = entry.snap?.carName ?? ""
        return n.isEmpty ? "瑞云智行" : n
    }

    /// 大号车名两行展示（v143，Lu 定）：不截断、不缩字——完整车型名
    /// 在车型名与版本后缀之间断行（「艾瑞泽8」/「高能版2.0T」，
    /// 断点 = 「高能版」起始处）；无该后缀或短名（自定义车名等）
    /// 保持单行
    private var carNameLines: [String] {
        let n = carName
        if let r = n.range(of: "高能版"), r.lowerBound != n.startIndex {
            return [String(n[..<r.lowerBound]), String(n[r.lowerBound...])]
        }
        return [n]
    }

    /// 统一图片比例和留白：照片完整显示，横图和竖图均不拉伸、不裁切。
    @ViewBuilder private var carPic: some View {
        if let ui = entry.car {
            Image(uiImage: ui).resizable().scaledToFit()
        } else {
            Image("HeroCar").resizable().scaledToFit()
        }
    }

    private func carStage(height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return carPic
            .padding(6)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Color.white, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(largeAccent.opacity(0.18), lineWidth: 1))
            .accessibilityHidden(true)
    }

    /// v160：是否摆车图位——有真图（组原图或钥匙串副本）就摆；
    /// 组通道缺图维持原口径回退占位图；两条通道都拿不到图
    /// （imageless）就不摆位：摆一张通用占位车图只会误导，
    /// 中 / 大号图位直接收起（见 mediumView / largeView）
    private var showsCarPic: Bool { entry.car != nil || !entry.imageless }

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

    /// 油量条（v47）：低于 20% 变琥珀色；调用方给高度与宽度。
    /// dark（v205 大号深色外观）：轨道改白色低透，深底上可辨
    private func fuelBar(_ s: Snapshot, dark: Bool = false) -> some View {
        let pct = Double(s.oilSurplus) ?? 0
        return GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(dark ? Color.white.opacity(0.14)
                                    : Color.black.opacity(0.08))
                Capsule()
                    .fill(pct < 20 ? amber : mint)
                    .frame(width: g.size.width * CGFloat(min(max(pct, 0), 100)) / 100)
            }
        }
    }

    // MARK: 数据网格（v140 定等宽网格：label 在上、值在下，等宽分栏
    // 对齐成线，油量格内带量条；v141 改均衡排布——Lu 截图实证旧
    // LazyVGrid 固定列数下 4 项排 3 列会出「第二行只剩 1 项、右边
    // 2/3 整行空白」的孤行。现按项数均分行：4 项 2+2、5 项 3+2、
    // 6 项 3+3，短行补透明占位保持列宽、格子等宽撑满整行。
    // 渲染集合 = 设置页「组件数据」选定序，各尺寸截断：
    // 小号前 4 项（每行至多 2）/ 中号前 6 项（每行至多 2，v142
    // 随中号版式回退 v140 的右侧 2 列网格）/ 大号前 6 项（每行至多 3））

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
                    .monospacedDigit()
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

    /// 均衡网格本体：按项数把行数定为 ceil(项数 / 每行上限)，再把
    /// 项数均分到各行（前若干行多一项），每行格子等宽撑满；短行
    /// 末尾补透明占位格，列宽与满行一致、不留孤行空白
    private func dataGrid(_ s: Snapshot, ids: [String], maxPerRow: Int,
                          valueSize: CGFloat, rowSpacing: CGFloat = 7) -> some View {
        let n = ids.count
        let rows = max(1, (n + maxPerRow - 1) / maxPerRow)
        let base = n / rows
        let extra = n % rows
        let rowCounts = (0..<rows).map { base + ($0 < extra ? 1 : 0) }
        let widest = rowCounts.max() ?? 0
        var chunks: [[String]] = []
        var idx = 0
        for c in rowCounts {
            chunks.append(Array(ids[idx..<idx + c]))
            idx += c
        }
        return VStack(spacing: rowSpacing) {
            ForEach(Array(chunks.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 10) {
                    ForEach(row, id: \.self) { id in
                        dataCell(id, s, valueSize: valueSize)
                    }
                    if row.count < widest {
                        ForEach(0..<(widest - row.count), id: \.self) { _ in
                            Color.clear
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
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

    // 小号（v143 改版，Lu 10:55/10:56 定版式）：不再显示车模、不
    // 显示车名——头部只留已锁车徽标（带顶部内边距、不贴顶）→
    // 数据网格 2×2 撑满中部（选定前 4 项、每行至多 2 项、行距
    // 拉开；车门状态选入网格时徽标照旧让位）→ 底部两个带文字
    // 的宽格按钮（已选前 2 个，与中/大号同款灰底圆角格、横排
    // 图标 + 文字、高 40、点按区给足）。纵向由两段 Spacer 把
    // 余量摊给数据区与按钮区、整版填满。对齐口径（Lu 强迫症
    // 标准）：三段同为整宽子视图，左缘共线（徽标左缘 = 网格
    // 首列左缘 = 首个按钮左缘）、右缘共线、左右边距对称，
    // 网格列等宽对齐成线、行距均匀
    private func smallView(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                if !entry.dataIDs.prefix(4).contains("door") {
                    lockPill(s)
                }
                Spacer()
            }
            .padding(.top, 5)
            Spacer(minLength: 6)
            if !entry.dataIDs.isEmpty {
                dataGrid(s, ids: Array(entry.dataIDs.prefix(4)), maxPerRow: 2,
                         valueSize: 15, rowSpacing: 11)
            }
            Spacer(minLength: 6)
            smallButtonRow(s)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(URL(string: "cherycar://status"))
    }

    /// 小号按钮行（v143）：已选动作的前 2 个渲染成带文字的宽格
    /// （走 actionCell 的 wide 分支，与中/大号文字格同一套 Intent
    /// 分发与忙碌呈现，只是格形改横排、高 40）
    private func smallButtonRow(_ s: Snapshot) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(entry.buttons.prefix(2)), id: \.self) { id in
                actionCell(id, s, wide: true)
            }
        }
    }

    // MARK: 动作元数据（设置页动作池的组件侧镜像：ID 序与主 App
    // WidgetButtonsConfig.pool 一致；标签为格内短文案，锁/空调随状态翻转）

    /// 动作 ID → 忙碌标记（与 ControlClient 各 Widget Intent 的 markBusy 一致）
    private func busyID(_ id: String) -> String {
        switch id {
        case "lock": return "lock"
        case "air": return "air"
        case "engine": return "engine"
        case "find": return "find"
        case "windows": return "windows"
        case "windowVentilate": return "winVent"
        case "sunroof": return "sunroof"
        case "sunroofTilt": return "roofTilt"
        case "trunk": return "trunk"
        case "seatHeat": return "seatHeat"
        default: return id
        }
    }

    /// 动作图标：开关类按快照状态翻面（与锁格同一口径——显示点下去
    /// 将执行的那个动作）：锁已锁→解锁图标；车窗全关→开窗图标；
    /// 天窗开/翘→关图标；座椅加热开着→关面（空心火苗）
    private func actionIcon(_ id: String, _ s: Snapshot) -> String {
        switch id {
        case "lock": return s.doorLock == "0" ? "lock.open.fill" : "lock.fill"
        case "air": return "snowflake"
        case "engine": return "power"
        case "find": return "megaphone.fill"
        case "windows": return s.windowsClosed ? "arrow.down.to.line" : "arrow.up.to.line"
        case "windowVentilate": return "wind"
        case "sunroof": return s.sunroofOpenOrTilted ? "sun.min" : "sun.max"
        case "sunroofTilt": return "sun.haze"
        case "trunk": return "car.rear.fill"
        case "seatHeat": return s.seatHeatOn ? "flame" : "flame.fill"
        default: return "circle"
        }
    }

    /// 动作格内短标签：开关类随状态翻转为目标动作（发动机运行中→
    /// 「熄火」），单向动作恒定
    private func actionLabel(_ id: String, _ s: Snapshot) -> String {
        switch id {
        case "lock": return s.doorLock == "0" ? "解锁" : "上锁"
        case "air": return s.airState == "0" ? "关空调" : "开空调"
        case "engine": return s.engineOn ? "熄火" : "启动"
        case "find": return "寻车"
        case "windows": return s.windowsClosed ? "开窗" : "关窗"
        case "windowVentilate": return "通风"
        case "sunroof": return s.sunroofOpenOrTilted ? "关天窗" : "开天窗"
        case "sunroofTilt": return "翘起"
        case "trunk": return "后备箱"
        case "seatHeat": return s.seatHeatOn ? "加热关" : "加热开"
        default: return ""
        }
    }

    // 中号（v142 回退 v140 构图，Lu 定 v141 的同语言重排太丑）：
    // 左列车图（高 64）+ 车名在车下（12 号）；右 = 数据网格（2 列、
    // 选定前 6 项，均衡排布在 2 列内均分行）；下排可配置按钮行。
    // 只是版式回退——渲染侧改进（fittedCamera 适配取景装满、
    // 低趴 + 实时状态）与按钮开关合并都不随版式回去
    private func mediumView(_ s: Snapshot) -> some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    // v160 无图降级（兜底通道）：图位收起，左列
                    // 只剩车名，数据网格顶到整行高度，不留空洞
                    if showsCarPic {
                        carStage(height: 76)
                    }
                    Text(carName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                }
                .frame(width: 132, alignment: .leading)
                if !entry.dataIDs.isEmpty {
                    dataGrid(s, ids: Array(entry.dataIDs.prefix(6)), maxPerRow: 2, valueSize: 15)
                }
                Spacer()
            }
            controlRow(s)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // 大号（v205 按 Lu 参考图 1:1 复刻，整替 v141–v143 版式）：
    // 左列 = 车图（上，白色圆角展台面板——车图 PNG 是主 App
    // 以白底渲的、两外观共用，深色外观下即一块白色展台）+
    // 车名（下，两行断行沿用 v143）；右侧 = 2×2 数据格（选定
    // 前 4 项，缺省 = 油量 / 续航 / 平均油耗 / 总里程：油量格
    // 带绿色量条、续航值大号强调色）；底部一排 4 个圆角按钮
    // （选定前 4 个，缺省 = 解锁 / 启动 / 开空调 / 寻车）。
    // 数据与按钮仍走现有配置体系（用户自选顺序优先，缺省用
    // 参考图组合）；按钮仍走 actionCell 的 Intent 分发（后
    // 台执行、不跳 App）。旧版的头部锁车徽章 / 状态徽标行 /
    // 更新时间行随版式整替（状态信息在数据格与按钮态里已
    // 有呈现）。配色跟随系统外观，见 large* 色板
    private func largeView(_ s: Snapshot) -> some View {
        let ids = Array(entry.dataIDs.prefix(4))
        return VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    if showsCarPic {
                        carStage(height: 108)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(carNameLines, id: \.self) { line in
                            Text(line)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(largeInk)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(width: 140, alignment: .leading)
                if !ids.isEmpty {
                    largeDataGrid(s, ids: ids)
                } else {
                    Spacer()
                }
            }
            Spacer(minLength: 4)
            if !entry.buttons.isEmpty {
                HStack(spacing: 10) {
                    ForEach(Array(entry.buttons.prefix(4)), id: \.self) { id in
                        actionCell(id, s, large: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .widgetURL(URL(string: "cherycar://status"))
    }

    /// 大号数据网格（v205）：固定 2 列 × 至多 2 行（调用方已
    /// 截前 4 项），格 = 浅白 / 深灰圆角块
    private func largeDataGrid(_ s: Snapshot, ids: [String]) -> some View {
        let rows = stride(from: 0, to: ids.count, by: 2)
            .map { Array(ids[$0..<min($0 + 2, ids.count)]) }
        return VStack(spacing: 10) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 10) {
                    ForEach(row, id: \.self) { id in
                        largeDataCell(id, s)
                    }
                    if row.count == 1 {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 大号数据格（v205）：标签（次色小字）在上、值在下；
    /// 续航值大号强调色（浅蓝 / 深青蓝），其余值主色；油量
    /// 格值下带量条（与 dataValue 的「% · 升」复合值同行呈
    /// 现，参考图口径）
    private func largeDataCell(_ id: String, _ s: Snapshot) -> some View {
        let dv = s.dataValue(id)
        return VStack(alignment: .leading, spacing: 3) {
            Text(s.dataLabel(id))
                .font(.system(size: 11))
                .foregroundStyle(largeSub)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(dv.value)
                    .font(.system(size: id == "range" ? 25 : 19, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(id == "range" ? largeAccent : largeInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit = dv.unit {
                    Text(unit)
                        .font(.system(size: 10.5))
                        .foregroundStyle(largeSub)
                        .lineLimit(1)
                }
            }
            if id == "oil" {
                fuelBar(s, dark: largeDark)
                    .frame(height: 5)
                    .padding(.top, 3)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(largeTile))
    }
    /// v97 交互按钮行（v137 改可配置）：点按在扩展进程后台执行车控
    /// 命令、不打开 App（Button(intent:) 挂 ControlClient.swift 里的
    /// 扩展内 Intent，走凭据镜像自走 ASD 链 + cloudrive 签名；动作后
    /// 回写快照刷新状态）。渲染集合与顺序 = 设置页「小组件按钮」的
    /// 选定序（entry.buttons，缺省四件 lock/engine/air/find）；中号
    /// 一排最多 4 格、小号宽格最多 2 个（v143），超出按序截断；大号
    /// v205 起走自己的参考图按钮排（largeView + largeCell，同为前
    /// 4 个）。锁车格按快照 车锁状态字段 显示当前可执行动作
    /// （已锁→解锁、未锁→上锁），空调格按 空调字段 显示目标。
    private func controlRow(_ s: Snapshot, compact: Bool = false) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(entry.buttons.prefix(4)), id: \.self) { id in
                actionCell(id, s, compact: compact)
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
    /// 忙碌标识走 actionIcon / actionLabel / busyID 三张共用表）。
    /// wide = 小号 v143 的横排宽格（高 40），中/大号仍走竖排格
    private func actionCell(_ id: String, _ s: Snapshot, compact: Bool = false,
                            wide: Bool = false, large: Bool = false) -> AnyView {
        let busy = entry.busy.contains(busyID(id))
        let icon = actionIcon(id, s)
        let label = actionLabel(id, s)
        func cell<I: AppIntent>(_ intent: I) -> AnyView {
            if large {
                return AnyView(largeCell(icon, label, busy: busy, intent: intent))
            }
            if wide {
                return AnyView(wideCell(icon, label, busy: busy, intent: intent))
            }
            return AnyView(controlCell(icon, label, busy: busy, compact: compact, intent: intent))
        }
        switch id {
        case "lock":
            if s.doorLock == "0" {
                return cell(UnlockCarWidgetIntent())
            }
            return cell(LockCarWidgetIntent())
        case "air":
            return cell(AirToggleWidgetIntent())
        case "engine":
            return cell(WidgetEngineToggleIntent())
        case "find":
            return cell(WidgetFindCarIntent())
        case "windows":
            return cell(WidgetWindowToggleIntent())
        case "windowVentilate":
            return cell(WidgetWindowVentilateIntent())
        case "sunroof":
            return cell(WidgetSunroofToggleIntent())
        case "sunroofTilt":
            return cell(WidgetSunroofTiltIntent())
        case "trunk":
            return cell(WidgetTrunkUnlockIntent())
        case "seatHeat":
            return cell(WidgetSeatHeatToggleIntent())
        default:
            return AnyView(EmptyView())
        }
    }

    /// 小号宽格（v143）：与中/大号文字格同底同语言（灰底圆角 12），
    /// 改横排图标 + 文字、高 40、整格可点；忙碌呈现与 controlCell
    /// 同口径（转圈 + 「执行中」+ 降亮、几何不变）
    private func wideCell<I: AppIntent>(_ icon: String, _ label: String, busy: Bool, intent: I) -> some View {
        Button(intent: intent) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(ink)
                    Text("执行中")
                        .font(.system(size: 12, weight: .medium))
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .light))
                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(ink)
            .opacity(busy ? 0.65 : 1)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(Color.black.opacity(busy ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 大号按钮格（v205 参考图）：图标在上、文字在下，格底
    /// 跟随大号外观（浅白格 / 深深格）；图标色 = 浅蓝 / 深
    /// 白，文字恒主色。忙碌呈现与 controlCell 同口径（转圈
    /// + 「执行中」+ 降亮、几何不变）
    private func largeCell<I: AppIntent>(_ icon: String, _ label: String, busy: Bool, intent: I) -> some View {
        Button(intent: intent) {
            VStack(spacing: 5) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(largeInk)
                        .frame(height: 22)
                    Text("执行中")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(largeInk)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 21, weight: .light))
                        .foregroundStyle(largeDark ? largeInk : largeAccent)
                        .frame(height: 22)
                    Text(label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(largeInk)
                        .lineLimit(1)
                }
            }
            .opacity(busy ? 0.65 : 1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(largeTile, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

// MARK: - 控制中心控件（v97 建 4 个，v137 补到 14 个，v141 随
// 成对动作合并成开关收敛为 10 个：6 开关 Toggle + 4 单向 Button）
//
// 全部控件的动作都由 ControlClient.swift 的扩展内 Intent 在扩展进程
// 后台执行（凭据镜像 + ASD 链 + cloudrive 签名），点完不打开 App；
// 开关状态读桌面小组件同一份快照（Provider.load），动作完成后 Intent
// 会回读车况回写快照，系统随之重读、开关态刷新。

/// 锁车开关：状态读快照 车锁状态字段（0=已锁 / 1=未锁）
@available(iOS 18.0, *)
struct LockValueProvider: ControlValueProvider {
    var previewValue: Bool { true }
    func currentValue() async throws -> Bool {
        Provider.load()?.doorLock == "0"
    }
}

@available(iOS 18.0, *)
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

/// 空调开关：状态读快照 空调字段（官方枚举 0=开 / 1=关，与直觉相反）
@available(iOS 18.0, *)
struct AirValueProvider: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool {
        Provider.load()?.airState == "0"
    }
}

@available(iOS 18.0, *)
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

/// 发动机开关（v141 由「远程启动」Button 与「熄火」Button 合并）：
/// 状态读快照 发动机字段（== "1" = 运行中，正向判定，口径同首页）
@available(iOS 18.0, *)
struct EngineValueProvider: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool {
        Provider.load()?.engineOn ?? false
    }
}

@available(iOS 18.0, *)
struct EngineControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.engine",
                                   provider: EngineValueProvider()) { on in
            ControlWidgetToggle(isOn: on, action: SetEngineStateIntent()) {
                Label(on ? "发动机运行中" : "发动机已熄火", systemImage: "power")
            }
        }
        .displayName("发动机")
        .description("远程启动 / 熄火，不打开 App")
    }
}

@available(iOS 18.0, *)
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

// MARK: - 其余控制中心控件（v137 补齐真命令动作，v141 开关合并：
// 车窗/天窗/座椅加热改 Toggle；车窗通风/天窗翘起/解锁后备箱保持
// 单向 Button。Intent 全部在 ControlClient.swift、isDiscoverable
// = false 不进快捷指令目录；占位 6 个不做控件）

@available(iOS 18.0, *)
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

@available(iOS 18.0, *)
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

@available(iOS 18.0, *)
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

/// 车窗开关（v141 由「打开车窗」/「关闭车窗」两 Button 合并）：
/// 状态读快照 windowsClosed（全关 = 关面）；通风不并入、独立控件
@available(iOS 18.0, *)
struct WindowsValueProvider: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool {
        guard let s = Provider.load() else { return false }
        return !s.windowsClosed
    }
}

@available(iOS 18.0, *)
struct WindowsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.windows",
                                   provider: WindowsValueProvider()) { open in
            ControlWidgetToggle(isOn: open, action: SetWindowStateIntent()) {
                Label(open ? "车窗已打开" : "车窗已关闭",
                      systemImage: open ? "arrow.down.to.line" : "arrow.up.to.line")
            }
        }
        .displayName("车窗")
        .description("四窗全开 / 关闭，不打开 App")
    }
}

/// 天窗开关（v141 由「打开天窗」/「关闭天窗」两 Button 合并）：
/// 状态只认全开为开面——翘起读作关面，此时拨开走打开路径、
/// 被扩展侧翘起拦截挡下并回「请先关闭天窗」（与主 App 同
/// 口径）；翘起本身另有独立控件。v171：全开判定改跨车型三态
/// （Snapshot.sunroofPose == 2，含 operate 3/6 与 state 兜底）
@available(iOS 18.0, *)
struct SunroofValueProvider: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool {
        Provider.load()?.sunroofPose == 2
    }
}

@available(iOS 18.0, *)
struct SunroofControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.sunroof",
                                   provider: SunroofValueProvider()) { open in
            ControlWidgetToggle(isOn: open, action: SetSunroofStateIntent()) {
                Label(open ? "天窗已打开" : "天窗已关闭",
                      systemImage: open ? "sun.max.fill" : "sun.max")
            }
        }
        .displayName("天窗")
        .description("打开 / 关闭天窗，不打开 App")
    }
}

/// 主驾座椅加热开关（v141 由开/关两 Button 合并）：状态读快照
/// 主驾加热字段（> 0 = 开着）
@available(iOS 18.0, *)
struct SeatHeatValueProvider: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool {
        Provider.load()?.seatHeatOn ?? false
    }
}

@available(iOS 18.0, *)
struct SeatHeatControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.lu6618.cherycar.controls.seatHeat",
                                   provider: SeatHeatValueProvider()) { on in
            ControlWidgetToggle(isOn: on, action: SetSeatHeatStateIntent()) {
                Label(on ? "座椅加热开" : "座椅加热关",
                      systemImage: on ? "flame.fill" : "flame")
            }
        }
        .displayName("主驾座椅加热")
        .description("主驾座椅加热开 / 关，不打开 App")
    }
}

@main
struct CheryCarWidgets: WidgetBundle {
    var body: some Widget {
        CarWidget()
        CarControlLiveActivity()
        if #available(iOS 18.0, *) {
        LockControl()
        AirControl()
        EngineControl()
        FindCarControl()
        WindowsControl()
        WindowVentilateControl()
        SunroofControl()
        SunroofTiltControl()
        TrunkControl()
        SeatHeatControl()
        }
    }
}
