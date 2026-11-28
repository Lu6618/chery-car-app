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

    private var emptyView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("奇瑞车控")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
            Text("打开 App 同步数据")
                .font(.system(size: 12))
                .foregroundStyle(Color(white: 0.32))
            Spacer()
            Image(systemName: "car.fill")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(Color(white: 0.32))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(URL(string: "cherycar://status"))
    }

    // 小号：车名 + 状态 + 油量% + 4 图标（小尺寸仅支持整件跳转，图标为视觉呈现）
    private func smallView(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(carName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
                .lineLimit(1)
            Text(s.statusText)
                .font(.system(size: 11))
                .foregroundStyle(Color(white: 0.36))
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(s.oilSurplus)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
                Text("% 油量")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(white: 0.36))
            }
            carPic
                .frame(height: 38)
            Spacer()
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
            .font(.system(size: 14, weight: .light))
            .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
            .frame(maxWidth: .infinity)
    }

    // 中号：左车图 + 右状态，下排 4 个 Link 按钮
    private func mediumView(_ s: Snapshot) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    carPic
                        .frame(height: 56)
                    Text(carName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
                        .lineLimit(1)
                }
                .frame(width: 128, alignment: .leading)
                VStack(alignment: .leading, spacing: 5) {
                    Text(s.fuelRangeText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
                    Text("油耗 \(s.fuelText) · 总里程 \(s.odometer) km")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(white: 0.36))
                    Text(s.statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(white: 0.36))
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

    // 大号：车图 + 完整状态行 + 5 按钮
    private func largeView(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                carPic
                    .frame(height: 74)
                VStack(alignment: .leading, spacing: 4) {
                    Text(carName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
                        .lineLimit(1)
                    Text(s.plate)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(white: 0.36))
                    Text(s.statusText)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(white: 0.36))
                }
                Spacer()
            }
            VStack(spacing: 7) {
                row("油量 / 续航", s.fuelRangeText)
                row("油耗", s.fuelText)
                row("总里程", "\(s.odometer) km")
                row("车门", s.doorText)
                row("车窗", s.windowText)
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
                .font(.system(size: 12))
                .foregroundStyle(Color(white: 0.36))
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
        }
    }

    private func buttonRow(_ items: [(String, String, String)]) -> some View {
        HStack(spacing: 8) {
            ForEach(items, id: \.1) { item in
                Link(destination: URL(string: item.2)!) {
                    VStack(spacing: 3) {
                        Image(systemName: item.0)
                            .font(.system(size: 15, weight: .light))
                        Text(item.1)
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
