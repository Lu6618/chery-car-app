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
            if let pct = Double(oilSurplus), (0...100).contains(pct) {
                unit += " · " + FuelTank.litersText(percent: pct)
            }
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

    /// 自定义照片优先；未设置则使用现有车模图。每种图均先读组容器，
    /// 再读各自的钥匙串副本，避免自动渲染覆盖用户照片。
    static func carImage(in family: WidgetFamily) -> UIImage? {
        guard family != .systemSmall else { return nil }
        let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
        if let dir, let photo = UIImage(contentsOfFile:
            dir.appendingPathComponent("widget-car-custom.jpg").path) {
            return photo
        }
        if let data = SharedKeychain.loadData(account: "widget.customCarPhoto.v1"),
           let photo = UIImage(data: data) {
            return photo
        }
        if family == .systemMedium {
            if let dir, let image = UIImage(contentsOfFile:
                dir.appendingPathComponent("widget-car-side-v1.png").path) {
                return image
            }
            if let data = SharedKeychain.loadData(account: "widget.carImage.side.v1"),
               let image = UIImage(data: data) {
                return image
            }
        }
        if let dir,
           let img = UIImage(contentsOfFile:
                dir.appendingPathComponent("widget-car-transparent-v2.png").path) {
            return img
        }
        if let data = SharedKeychain.loadData(account: SharedKeychain.transparentCarImageAccount) {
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
              buttons: Self.defaultButtons, dataIDs: Self.defaultDataIDs)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: Date(), snap: Self.load(), car: Self.carImage(in: context.family),
                         busy: Self.busyActions(), buttons: Self.loadButtons(),
                         dataIDs: Self.loadDataIDs()))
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
        let entry = Entry(date: Date(), snap: Self.load(), car: Self.carImage(in: context.family),
                          busy: Self.busyActions(), buttons: Self.loadButtons(),
                          dataIDs: Self.loadDataIDs())
        let next = Date().addingTimeInterval(1800) // 30 分钟兜底刷新
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - 视图

struct WidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let entry: Entry

    private var ink: Color { largeDark ? Color(white: 0.96) : Color(red: 0.08, green: 0.12, blue: 0.17) }
    private var sub: Color { largeDark ? Color(white: 0.73) : Color(red: 0.29, green: 0.35, blue: 0.42) }
    private var mint: Color { largeDark ? Color(red: 0.42, green: 0.88, blue: 0.65)
                                       : Color(red: 0.08, green: 0.44, blue: 0.27) }
    private var amber: Color { largeDark ? Color(red: 1, green: 0.77, blue: 0.39)
                                        : Color(red: 0.53, green: 0.32, blue: 0.08) }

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
            if family == .systemMedium {
                mediumBackdrop
            } else if reduceTransparency {
                largeBg
            } else {
                LinearGradient(
                    colors: largeDark
                        ? [Color(red: 0.16, green: 0.24, blue: 0.31), largeBg]
                        : [Color(red: 0.86, green: 0.92, blue: 0.98), largeBg],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            }
        }
    }

    private var largeDark: Bool { family != .systemMedium && colorScheme == .dark }
    private var largeBg: Color {
        largeDark ? Color(red: 0.07, green: 0.10, blue: 0.14)
                  : Color(red: 0.97, green: 0.98, blue: 1)
    }
    private var largeInk: Color { ink }
    private var largeSub: Color { sub }
    private var largeAccent: Color {
        largeDark ? Color(red: 0.48, green: 0.81, blue: 0.99)
                  : Color(red: 0.10, green: 0.31, blue: 0.68)
    }

    private func frostedTile(_ radius: CGFloat = 12) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return shape.fill(largeDark ? Color.white.opacity(reduceTransparency ? 0.16 : 0.10)
                                    : Color.white.opacity(reduceTransparency ? 1 : 0.50))
            .overlay {
                shape.strokeBorder(largeDark ? Color.white.opacity(0.13) : Color.white.opacity(0.85),
                                   lineWidth: 1)
            }
    }

    private var carName: String {
        let n = entry.snap?.carName ?? ""
        return n.isEmpty ? "瑞云智行" : n
    }

    private func carStage(_ photo: UIImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return Image(uiImage: photo)
            .resizable()
            .scaledToFit()
            .padding(3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RadialGradient(
                    colors: [largeAccent.opacity(largeDark ? 0.18 : 0.09), .clear],
                    center: .center, startRadius: 4, endRadius: 116
                )
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(largeAccent.opacity(0.20), lineWidth: 0.75))
            .accessibilityHidden(true)
    }

    private func lockPill(_ s: Snapshot?) -> some View {
        let locked = s?.doorLock == "0"
        let unlocked = s?.doorLock == "1"
        let tint = locked ? mint : unlocked ? amber : sub
        return Label(locked ? "已锁车" : unlocked ? "未锁车" : "锁车状态未知",
                     systemImage: locked ? "lock.fill" : unlocked ? "lock.open.fill" : "lock.slash")
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }

    private func metricValue(_ value: String, unit: String?, size: CGFloat,
                             tint: Color, unitSize: CGFloat) -> some View {
        let number = Text(value)
            .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundColor(tint)
        let suffix = Text(unit.map { " " + $0 } ?? "")
            .font(.system(size: unitSize, weight: .medium))
            .foregroundColor(sub)
        return (number + suffix)
            .lineLimit(1)
            .minimumScaleFactor(0.62)
            .allowsTightening(true)
    }

    /// 油量条（v47）：低于 20% 变琥珀色；调用方给高度与宽度。
    /// dark（v205 大号深色外观）：轨道改白色低透，深底上可辨
    private func fuelBar(_ s: Snapshot, dark: Bool = false) -> some View {
        let rawPercent = Double(s.oilSurplus) ?? 0
        let pct = rawPercent.isFinite ? min(max(rawPercent, 0), 100) : 0
        return GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(dark ? Color.white.opacity(0.14)
                                    : Color.black.opacity(0.08))
                Capsule()
                    .fill(pct < 20 ? amber : mint)
                    .frame(width: g.size.width * CGFloat(pct) / 100)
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
            metricValue(dv.value, unit: dv.unit, size: valueSize,
                        tint: id == "range" ? largeAccent : ink, unitSize: 9)
            if id == "oil" {
                fuelBar(s, dark: largeDark)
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
            lockPill(nil)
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

    // 小号保留两列数据与两个车控键；锁车状态不受数据项配置影响。
    private func smallView(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            lockPill(s)
            Spacer(minLength: 6)
            if !entry.dataIDs.isEmpty {
                dataGrid(s, ids: Array(entry.dataIDs.prefix(4)), maxPerRow: 2,
                         valueSize: 15, rowSpacing: 7)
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

    private let cockpitTeal = Color(red: 0.10, green: 0.39, blue: 0.38)

    private var mediumBackdrop: some View {
        let shape = ContainerRelativeShape()
        return ZStack {
            if reduceTransparency {
                Color(red: 0.95, green: 0.97, blue: 0.98)
            } else {
                LinearGradient(colors: [
                    Color(red: 0.86, green: 0.89, blue: 0.95),
                    Color(red: 0.98, green: 0.99, blue: 1),
                    Color(red: 0.89, green: 0.93, blue: 0.96)
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [.white.opacity(0.65), .clear],
                               center: .bottomLeading, startRadius: 8, endRadius: 220)
            }
        }
        .overlay {
            shape.strokeBorder(.white.opacity(0.92), lineWidth: 1.2).padding(2)
        }
    }

    private func mediumView(_ s: Snapshot) -> some View {
        GeometryReader { geo in
            let compact = geo.size.height < 124
            let gap: CGFloat = compact ? 4 : 6
            let keysHeight: CGFloat = compact ? 31 : 35
            let contentHeight = max(1, geo.size.height - keysHeight - gap)
            VStack(spacing: gap) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(carName)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                            lockPill(s)
                        }
                        .foregroundStyle(ink)
                        .layoutPriority(1)
                        GeometryReader { stage in
                            ZStack {
                                if let photo = entry.car {
                                    if !reduceTransparency {
                                        Ellipse()
                                            .fill(ink.opacity(0.20))
                                            .frame(width: stage.size.width * 0.76, height: 5)
                                            .blur(radius: 3)
                                            .offset(y: stage.size.height * 0.25)
                                    }
                                    Image(uiImage: photo).resizable().scaledToFit()
                                } else {
                                    Image(systemName: "car.side.fill")
                                        .font(.system(size: 29, weight: .light))
                                        .foregroundStyle(sub)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    VStack(spacing: compact ? 2 : 3) {
                        ForEach(["range", "oil", "fuel"], id: \.self) { id in
                            mediumMetric(id, s, compact: compact)
                        }
                    }
                    .frame(width: geo.size.width * 0.35)
                    .frame(maxHeight: .infinity)
                }
                .frame(height: contentHeight)

                HStack(spacing: 6) {
                    ForEach(Self.mediumActions, id: \.self) { id in
                        actionCell(id, s, compact: compact)
                    }
                }
                .frame(height: keysHeight)
            }
        }
        .widgetURL(URL(string: "cherycar://status"))
    }

    private func mediumMetric(_ id: String, _ snap: Snapshot, compact: Bool) -> some View {
        let dv = snap.dataValue(id)
        return VStack(alignment: .leading, spacing: 0) {
            Text(snap.dataLabel(id))
                .font(.system(size: compact ? 9 : 10, weight: .medium))
                .foregroundStyle(sub)
            metricValue(dv.value, unit: dv.unit, size: compact ? 13 : 15,
                        tint: ink, unitSize: compact ? 9 : 10)
            if id == "oil" {
                fuelBar(snap).frame(height: 2)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            if !reduceTransparency {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(0.34))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.48), lineWidth: 0.7)
                    }
                    .shadow(color: ink.opacity(0.06), radius: 3, y: 1)
            } else {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.78))
            }
        }
    }

    private static let mediumActions = ["lock", "engine", "air", "find"]

    private func largeView(_ s: Snapshot) -> some View {
        let ids = Array(entry.dataIDs.prefix(4))
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(carName)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 2)
                lockPill(s)
            }
            .layoutPriority(1)
            if let photo = entry.car {
                carStage(photo)
                    .frame(minHeight: 34)
            }
            if !ids.isEmpty {
                largeDataGrid(s, ids: ids)
                    .layoutPriority(1)
            }
            if !entry.buttons.isEmpty {
                HStack(spacing: 7) {
                    ForEach(Array(entry.buttons.prefix(4)), id: \.self) { id in
                        actionCell(id, s, large: true)
                    }
                }
                .layoutPriority(1)
            }
            if entry.car == nil {
                // 不造一张假车图，也不把车控推到远离数据的底边。
                Label("车图待同步", systemImage: "photo")
                    .font(.system(size: 10))
                    .foregroundStyle(sub)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
        return VStack(alignment: .leading, spacing: 1) {
            Text(s.dataLabel(id))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(largeSub)
                .lineLimit(1)
            metricValue(dv.value, unit: dv.unit, size: id == "range" ? 21 : 18,
                        tint: id == "range" ? largeAccent : largeInk, unitSize: 10)
            if id == "oil" {
                fuelBar(s, dark: largeDark)
                    .frame(height: 3)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 49)
        .background { frostedTile() }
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

    /// 忙碌时变灰（用户 2026-12-11 要求：点下变灰显示「执行中」）：
    /// 文字/图标/转圈都走灰色，底面也压一层灰，整格呈不可点状态。
    /// 之前是青色（cockpitTeal），用户要的是灰色。
    private func actionTint(_ busy: Bool) -> Color {
        guard busy else { return ink }
        return Color.gray
    }

    private func actionSurface(busy: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return shape
            .fill(largeDark ? Color.white.opacity(reduceTransparency ? 0.19 : 0.11)
                            : Color.white.opacity(reduceTransparency ? 0.95 : 0.57))
            .overlay {
                if busy { shape.fill(Color.gray.opacity(largeDark ? 0.35 : 0.18)) }
            }
            .overlay {
                shape.strokeBorder(busy ? actionTint(true).opacity(0.4)
                                         : Color.white.opacity(largeDark ? 0.18 : 0.8), lineWidth: 0.8)
            }
    }

    private func wideCell<I: AppIntent>(_ icon: String, _ label: String, busy: Bool, intent: I) -> some View {
        Button(intent: intent) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(actionTint(busy))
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
            .foregroundStyle(actionTint(busy))
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background { actionSurface(busy: busy) }
            .contentShape(Rectangle())
        }
        .buttonStyle(WidgetActionPressStyle())
    }

    private func largeCell<I: AppIntent>(_ icon: String, _ label: String, busy: Bool, intent: I) -> some View {
        Button(intent: intent) {
            VStack(spacing: 5) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(actionTint(busy))
                        .frame(height: 22)
                    Text("执行中")
                        .font(.system(size: 12, weight: .medium))
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 21, weight: .light))
                        .frame(height: 22)
                    Text(label)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(actionTint(busy))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background { actionSurface(busy: busy) }
            .contentShape(Rectangle())
        }
        .buttonStyle(WidgetActionPressStyle())
    }

    private func controlCell<I: AppIntent>(_ icon: String, _ label: String, busy: Bool, compact: Bool = false, intent: I) -> some View {
        Button(intent: intent) {
            VStack(spacing: 2) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(actionTint(busy))
                        .frame(height: 13)
                    Text("执行中")
                        .font(.system(size: 10))
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .medium))
                    Text(label)
                        .font(.system(size: 10))
                }
            }
            .foregroundStyle(actionTint(busy))
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 31 : 35)
            .background { actionSurface(busy: busy) }
        }
        .buttonStyle(WidgetActionPressStyle())
    }

}

private struct WidgetActionPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(red: 0.16, green: 0.58, blue: 0.53).opacity(0.20))
                        .allowsHitTesting(false)
                }
            }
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
