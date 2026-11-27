import SwiftUI

/// 车辆详情页 v5：车型文案 + 全部真实状态字段的扁平列表（极简排版，发丝线分隔）。
/// 车门锁状态优先取 B 线 rt/data 的 doorLock（0=已锁/1=未锁，规范实测口径），
/// 其余字段与 A 线 getVehicleConditionData 同名同源。缺失字段不展示（不虚构）。
struct DetailView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var bline: BLineStore
    let go: (ShellPage) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                vehicleHead
                    .entrance(0)
                controlLink
                    .entrance(1)
                Divider().overlay(Color.hairline)
                    .padding(.top, 6)
                statusList
                    .entrance(2)
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 8)
            .padding(.bottom, 34)
        }
        .refreshable {
            await store.refresh()
            await bline.refreshRt(store)
        }
    }

    // MARK: 车型头

    private var vehicleHead: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(store.session?.carName.isEmpty == false ? store.session!.carName : "艾瑞泽8")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            Text("2024 款奇瑞艾瑞泽 8 高能版 2.0T 自动御+ · 钻石银")
                .font(.system(size: 13))
                .foregroundStyle(Color.titanium)
            HStack(spacing: 14) {
                Text(store.session?.plate ?? "")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.2)
                HStack(spacing: 6) {
                    BreathingDot(active: store.isOnline)
                    Text(store.isOnline ? "在线" : "离线")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                }
            }
            .padding(.top, 2)
        }
        .padding(.bottom, 10)
    }

    private var controlLink: some View {
        Button { go(.control) } label: {
            HStack(spacing: 14) {
                Image(systemName: "lock.rotation")
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(Color.titanium)
                    .frame(width: 24, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text("车辆控制")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.softWhite)
                    Text("解锁 / 上锁 / 后备箱 / 空调 / 寻车")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 状态列表（仅展示接口实际返回的字段）

    private struct Row: Identifiable {
        let id = UUID()
        let label: String
        let value: String
        var color: Color = .titanium
    }

    private func rows() -> [Row] {
        var out: [Row] = []
        func add(_ label: String, _ value: String, _ color: Color = .titanium) {
            if value != "-" { out.append(Row(label: label, value: value, color: color)) }
        }
        let lock = bline.doorLockText(store)
        add("车门锁", lock, lock == "已锁" ? .titanium : .amberSoft)
        let doors = ["frontLeftDoor", "frontRightDoor", "backLeftDoor", "backRightDoor"].map { store.condStr($0) }
        if doors.contains(where: { $0 != "-" }) {
            add("车门",
                "左前\(store.doorText(doors[0])) · 右前\(store.doorText(doors[1])) · 左后\(store.doorText(doors[2])) · 右后\(store.doorText(doors[3]))")
        }
        let wins = ["frontLeftWindowState", "frontRightWindowState", "backLeftWindowState", "backRightWindowState"].map { store.condStr($0) }
        if wins.contains(where: { $0 != "-" }) {
            add("车窗",
                "左前\(store.winText(wins[0])) · 右前\(store.winText(wins[1])) · 左后\(store.winText(wins[2])) · 右后\(store.winText(wins[3]))")
        }
        add("后备箱", store.doorText(store.condStr("trunkDoor")))
        add("引擎盖", store.doorText(store.condStr("hood")))
        add("天窗", store.doorText(store.condStr("sunroofState")))
        let eng = store.condStr("engineState")
        if eng != "-" {
            add("发动机", eng == "0" ? "熄火" : "运行中", eng == "0" ? .titanium : .mint)
        }
        let air = store.condStr("airState")
        if air != "-" {
            add("空调", air == "0" ? "已关闭" : "运行中")
        }
        add("油量", store.condStr("oilSurplus") == "-" ? "-" : "\(store.condStr("oilSurplus")) %")
        add("续航里程", store.condStr("mileageSurplus") == "-" ? "-" : "\(store.condStr("mileageSurplus")) km")
        add("总里程", store.condStr("odometer") == "-" ? "-" : "\(store.condStr("odometer")) km")
        add("平均油耗", store.condStr("averageFuel") == "-" ? "-" : "\(store.condStr("averageFuel")) L/100km")
        let tyres = ["leftFrontTyrekPa", "rightFrontTyrekPa", "leftRearTyrekPa", "rightRearTyrekPa"].map { store.condStr($0) }
        if tyres.contains(where: { $0 != "-" }) {
            add("胎压", "左前\(tyres[0]) · 右前\(tyres[1]) · 左后\(tyres[2]) · 右后\(tyres[3]) kPa")
        }
        if let c = store.coordinate {
            add("位置", String(format: "%.5f, %.5f", c.latitude, c.longitude))
        }
        add("数据时间", store.condStr("time"))
        return out
    }

    private var statusList: some View {
        let list = rows()
        return VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { idx, row in
                StatusRow(label: row.label, value: row.value, valueColor: row.color)
                if idx < list.count - 1 {
                    Divider().overlay(Color.hairline)
                }
            }
            if list.isEmpty {
                Text("暂无状态数据，下拉刷新试试")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.dimText)
                    .padding(.vertical, 26)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }
}
