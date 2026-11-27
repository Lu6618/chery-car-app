import SwiftUI

/// 首页（爱车）：车辆主视觉 + 真实状态玻璃卡片网格。所有数据来自 getVehicleConditionData。
struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @State private var heroBreathing = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                header
                    .entrance(0)
                hero
                    .entrance(1)
                if store.condition != nil {
                    rangeCard
                        .entrance(2)
                    grid
                        .entrance(3)
                    overviewCard
                        .entrance(4)
                } else if store.isRefreshing {
                    ProgressView()
                        .tint(Color.glacier)
                        .padding(.top, 30)
                } else {
                    emptyState
                        .entrance(2)
                }
                if let err = store.refreshError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.redSoft)
                        .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, Space.tabBarHeight + 16)
        }
        .refreshable { await store.refresh() }
    }

    // MARK: 顶部栏

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text(store.session?.carName.isEmpty == false ? store.session!.carName : "我的车辆")
                    .font(.system(size: 29, weight: .bold))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(store.session?.plate ?? "")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.titanium)
                    .tracking(1.5)
            }
            Spacer()
            HStack(spacing: 7) {
                BreathingDot(active: store.isOnline)
                Text(store.condition == nil ? "连接中" : (store.isOnline ? "在线" : "离线"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(store.isOnline ? Color.mint : Color.dimText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassEffect(.regular, in: Capsule())
            .padding(.top, 6)
        }
    }

    // MARK: 车辆主视觉

    private var hero: some View {
        ZStack {
            Ellipse()
                .fill(Color.glacier.opacity(0.16))
                .frame(width: 320, height: 90)
                .blur(radius: 46)
                .offset(y: 78)
            Image("HeroCar")
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.18), .white.opacity(0.02)],
                                startPoint: .top, endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                )
                .shadow(color: .black.opacity(0.5), radius: 26, y: 14)
                .scaleEffect(heroBreathing ? 1.016 : 1.0)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 5.5).repeatForever(autoreverses: true)) {
                heroBreathing = true
            }
        }
    }

    // MARK: 续航 / 油量（宽卡）

    private var rangeCard: some View {
        GlassCard {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    CardLabel(text: "续航里程", icon: "road.lanes")
                    HStack(alignment: .lastTextBaseline, spacing: 5) {
                        Text(store.condStr("mileageSurplus"))
                            .font(.system(size: 46, weight: .semibold))
                            .foregroundStyle(Color.softWhite)
                            .contentTransition(.numericText())
                        Text("km")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.titanium)
                    }
                }
                Spacer()
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        CardLabel(text: "剩余油量", icon: "fuelpump.fill")
                        HStack(alignment: .lastTextBaseline, spacing: 3) {
                            Text(store.condStr("oilSurplus"))
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(Color.softWhite)
                                .contentTransition(.numericText())
                            Text("%")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.titanium)
                        }
                        oilBar
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("平均油耗")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.dimText)
                        Text("\(store.condStr("averageFuel")) L/100km")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.titanium)
                    }
                }
                .frame(width: 128, alignment: .leading)
            }
        }
    }

    private var oilBar: some View {
        let pct = Double(store.condStr("oilSurplus")) ?? 0
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule()
                    .fill(Color.glacier)
                    .frame(width: max(4, geo.size.width * min(max(pct, 0), 100) / 100))
            }
        }
        .frame(height: 5)
        .animation(.easeInOut(duration: 0.6), value: pct)
    }

    // MARK: 状态网格

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
            statCard(label: "总里程") {
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(store.condStr("odometer"))
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                        .contentTransition(.numericText())
                    Text("km")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.titanium)
                }
            }
            statCard(label: "胎压 kPa") {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                    GridRow {
                        tyre("左前", "leftFrontTyrekPa")
                        tyre("右前", "rightFrontTyrekPa")
                    }
                    GridRow {
                        tyre("左后", "leftRearTyrekPa")
                        tyre("右后", "rightRearTyrekPa")
                    }
                }
            }
            quadCard(label: "车门", pairs: [
                ("左前", store.doorText(store.condStr("frontLeftDoor"))),
                ("右前", store.doorText(store.condStr("frontRightDoor"))),
                ("左后", store.doorText(store.condStr("backLeftDoor"))),
                ("右后", store.doorText(store.condStr("backRightDoor"))),
            ])
            quadCard(label: "车窗", pairs: [
                ("左前", store.winText(store.condStr("frontLeftWindowState"))),
                ("右前", store.winText(store.condStr("frontRightWindowState"))),
                ("左后", store.winText(store.condStr("backLeftWindowState"))),
                ("右后", store.winText(store.condStr("backRightWindowState"))),
            ])
            statCard(label: "后备箱 · 引擎盖") {
                VStack(alignment: .leading, spacing: 6) {
                    stateLine("后备箱", store.doorText(store.condStr("trunkDoor")))
                    stateLine("引擎盖", store.doorText(store.condStr("hood")))
                }
            }
            statCard(label: "发动机") {
                Text(store.condStr("engineState") == "0" ? "熄火" : "运行中")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(store.condStr("engineState") == "0" ? Color.titanium : Color.mint)
                Text(store.condStr("engineState") == "0" ? "车辆静止待命" : "发动机已启动")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
            }
        }
    }

    private func statCard<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        GlassCard(cornerRadius: Space.smallRadius + 4, padding: 15) {
            VStack(alignment: .leading, spacing: 9) {
                CardLabel(text: label)
                content()
            }
        }
    }

    private func quadCard(label: String, pairs: [(String, String)]) -> some View {
        statCard(label: label) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                GridRow {
                    stateLine(pairs[0].0, pairs[0].1)
                    stateLine(pairs[1].0, pairs[1].1)
                }
                GridRow {
                    stateLine(pairs[2].0, pairs[2].1)
                    stateLine(pairs[3].0, pairs[3].1)
                }
            }
        }
    }

    private func stateLine(_ label: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(value == "关闭" ? Color.titanium : Color.amberSoft)
        }
    }

    private func tyre(_ label: String, _ key: String) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
            Text(store.condStr(key))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.softWhite)
                .contentTransition(.numericText())
        }
    }

    // MARK: 概览（宽卡）

    private var overviewCard: some View {
        GlassCard {
            VStack(spacing: 0) {
                StatusRow(label: "车辆状态", value: store.isOnline ? "在线" : "离线",
                          valueColor: store.isOnline ? .mint : .dimText)
                Divider().overlay(Color.white.opacity(0.06))
                StatusRow(label: "当前位置", value: coordText)
                Divider().overlay(Color.white.opacity(0.06))
                StatusRow(label: "数据时间", value: store.condStr("time"))
            }
            .padding(.vertical, -6)
        }
    }

    private var coordText: String {
        guard let c = store.coordinate else { return "-" }
        return String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "car.fill")
                .font(.system(size: 30))
                .foregroundStyle(Color.dimText)
            Text("暂无状态数据，下拉刷新试试")
                .font(.system(size: 14))
                .foregroundStyle(Color.dimText)
        }
        .padding(.top, 26)
    }
}
