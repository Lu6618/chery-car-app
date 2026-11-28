import WidgetKit
import SwiftUI

/// 奇瑞车控桌面小组件（仿参考视频三档）：近黑极简、白字线性图标。
/// 数据只读主 App 写入 App Group 的展示快照（字段契约与主 App WidgetBridge 对应）；
/// 读不到快照（签名/容器不通）时优雅降级为「打开 App 同步数据」。
/// 按钮一律 Link 深链接打开主 App（widget 进程不直接发车控请求）：
/// cherycar://unlock|lock|status|location|refresh。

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
}

// MARK: - Timeline

struct Entry: TimelineEntry {
    let date: Date
    let snap: Snapshot?
    /// 主 App 渲好写进 App Group 的本车模型图（无则回退包内 HeroCar 占位图）
    let car: UIImage?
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

    func placeholder(in context: Context) -> Entry {
        Entry(date: Date(), snap: nil, car: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: Date(), snap: Self.load(), car: Self.carImage()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let entry = Entry(date: Date(), snap: Self.load(), car: Self.carImage())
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
        return n.isEmpty ? "奇瑞车控" : n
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

    private var emptyView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("奇瑞车控")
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

    // 小号（v47 美化）：车名 + 锁车徽章 / 油量大字 + 油量条 + 续航 与车图并排 / 图标排
    private func smallView(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(carName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                Spacer()
                lockPill(s)
            }
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(s.oilSurplus)
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(ink)
                        Text("% 油量")
                            .font(.system(size: 10))
                            .foregroundStyle(sub)
                    }
                    fuelBar(s)
                        .frame(width: 60, height: 4)
                    Text("续航 \(s.mileageSurplus) km")
                        .font(.system(size: 10))
                        .foregroundStyle(sub)
                }
                Spacer()
                carPic
                    .frame(height: 42)
            }
            Spacer()
            Divider().background(Color.black.opacity(0.06))
            HStack(spacing: 0) {
                miniIcon("lock.open.fill")
                miniIcon("lock.fill")
                miniIcon("car.fill")
                miniIcon("location.fill")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(URL(string: "cherycar://status"))
    }

    private func miniIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .light))
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity)
    }

    // 中号（v47 美化）：左车图 + 车名，右四行（油量续航 / 油量条 / 油耗 / 总里程·状态），下排 4 个 Link 按钮
    // 油耗与总里程拆行，治旧版「总里程 2201…」被截断
    private func mediumView(_ s: Snapshot) -> some View {
        VStack(spacing: 9) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    carPic
                        .frame(height: 58)
                    Text(carName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                }
                .frame(width: 132, alignment: .leading)
                VStack(alignment: .leading, spacing: 5) {
                    Text(s.fuelRangeText)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    fuelBar(s)
                        .frame(width: 118, height: 4)
                    Text("油耗 \(s.fuelText)")
                        .font(.system(size: 12))
                        .foregroundStyle(sub)
                        .lineLimit(1)
                    Text("总里程 \(s.odometer) km · \(s.statusText)")
                        .font(.system(size: 12))
                        .foregroundStyle(sub)
                        .lineLimit(1)
                }
                Spacer()
            }
            buttonRow([
                ("lock.open.fill", "解锁", "cherycar://unlock"),
                ("lock.fill", "上锁", "cherycar://lock"),
                ("car.fill", "车况", "cherycar://status"),
                ("location.fill", "位置", "cherycar://location"),
            ])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // 大号（v47 美化）：车图 + 车名/车牌/锁车徽章；油量块（量条）；状态行带分隔线；更新时间；5 按钮
    private func largeView(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                carPic
                    .frame(height: 84)
                VStack(alignment: .leading, spacing: 5) {
                    Text(carName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    Text(s.plate)
                        .font(.system(size: 12))
                        .foregroundStyle(sub)
                    lockPill(s)
                }
                Spacer()
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("油量")
                        .font(.system(size: 12))
                        .foregroundStyle(sub)
                    Spacer()
                    Text("\(s.oilSurplus)% · 续航 \(s.mileageSurplus) km")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ink)
                }
                fuelBar(s)
                    .frame(height: 6)
            }
            VStack(spacing: 0) {
                row("油耗", s.fuelText)
                Divider().opacity(0.55)
                row("总里程", "\(s.odometer) km")
                Divider().opacity(0.55)
                row("车门", s.doorText)
                Divider().opacity(0.55)
                row("车窗", s.windowText)
            }
            HStack {
                Spacer()
                Text(updatedText(s))
                    .font(.system(size: 10))
                    .foregroundStyle(Color(white: 0.55))
            }
            Spacer()
            buttonRow([
                ("lock.open.fill", "解锁", "cherycar://unlock"),
                ("lock.fill", "上锁", "cherycar://lock"),
                ("car.fill", "车况", "cherycar://status"),
                ("location.fill", "位置", "cherycar://location"),
                ("arrow.clockwise", "刷新", "cherycar://refresh"),
            ])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(sub)
            Spacer()
            Text(value)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(ink)
        }
        .padding(.vertical, 7.5)
    }

    private func buttonRow(_ items: [(String, String, String)]) -> some View {
        HStack(spacing: 8) {
            ForEach(items, id: \.1) { item in
                Link(destination: URL(string: item.2)!) {
                    VStack(spacing: 3) {
                        Image(systemName: item.0)
                            .font(.system(size: 16, weight: .light))
                        Text(item.1)
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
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
        .configurationDisplayName("奇瑞车控")
        .description("车辆状态与快捷控制")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct CheryCarWidgets: WidgetBundle {
    var body: some Widget {
        CarWidget()
    }
}
