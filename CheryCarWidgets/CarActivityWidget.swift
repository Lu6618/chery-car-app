import ActivityKit
import SwiftUI
import WidgetKit

/// 灵动岛 / 锁屏呈现（v151 视觉重做，扩展独占——只有渲染职责在
/// 本进程，活动的起 / 更新 / 收尾都在 App 进程的 CarActivity
/// Manager）。设计按 Lu 批准的预览（island-v151-preview）原样
/// 实现：
/// - 展开面约 96pt：左侧 60pt 车图砖（CarFront 前脸方裁嵌进石
///   墨渐变砖、右下叠 R 标徽章），中部三级字阶（动作名 17pt
///   semibold／状态 13pt 白 62%／车辆语境 11.5pt 白 38%），右
///   侧 46pt 状态徽章。
/// - 状态徽章不用默认 ProgressView（v150 它被系统撑成约 90pt
///   的粗灰圆环，是「廉价感」的元凶）：执行中 = Circle trim
///   自绘细环（轨道白 13%、弧白、线宽约 3pt、圆头）+ 旋转动
///   画，环心嵌动作图标；成功 = 薄荷绿 #1E9E5A 实心盘 + 白
///   勾；失败 = 琥珀 #EFA63C 实心盘 + 白叹号。
/// - 锁屏面：activityBackgroundTint 只吃单色，石墨渐变改在内
///   容视图里自绘（竖向渐变 + 左上径向高光 + 白 12% 发丝
///   边），内容与展开面同构（54pt 车图砖 + 字阶略提亮 +
///   42pt 徽章）。
/// - 岛体纯黑是系统强制，渐变只落在锁屏面与车图砖上。
/// 行为 / 时序 / 文案口径与 v150 一律未动，本文件只管视觉。
struct CarControlLiveActivity: Widget {
    /// App 主题薄荷绿 #1E9E5A（成功态 / keyline）
    private let mint = Color(red: 30.0 / 255, green: 158.0 / 255, blue: 90.0 / 255)
    /// 失败琥珀 #EFA63C
    private let amber = Color(red: 239.0 / 255, green: 166.0 / 255, blue: 60.0 / 255)
    /// 石墨渐变（上 #3B404D → 下 #222329）
    private let graphiteTop = Color(red: 59.0 / 255, green: 64.0 / 255, blue: 77.0 / 255)
    private let graphiteBottom = Color(red: 34.0 / 255, green: 35.0 / 255, blue: 41.0 / 255)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CarControlActivityAttributes.self) { context in
            // 锁屏 / 横幅面：自绘石墨渐变底 + 车图砖 + 三级字阶 + 42pt 徽章
            HStack(spacing: 12) {
                CarTile(size: 54, radius: 15)
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.attributes.actionTitle)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(context.state.message)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    if !context.attributes.vehicleContext.isEmpty {
                        Text(context.attributes.vehicleContext)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.52))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                statusMedallion(context.state.phase,
                                icon: context.attributes.actionIcon, diameter: 42)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
            .background {
                ZStack {
                    LinearGradient(colors: [graphiteTop, graphiteBottom],
                                   startPoint: .top, endPoint: .bottom)
                    RadialGradient(
                        colors: [.white.opacity(0.20), .white.opacity(0)],
                        center: UnitPoint(x: 0.16, y: -0.2),
                        startRadius: 0, endRadius: 260)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 26)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 1)
                    .padding(0.5)
            }
            .activityBackgroundTint(Color(red: 33.0 / 255, green: 34.0 / 255, blue: 40.0 / 255))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    CarTile(size: 60, radius: 17)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.attributes.actionTitle)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(context.state.message)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                        if !context.attributes.vehicleContext.isEmpty {
                            Text(context.attributes.vehicleContext)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.38))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    statusMedallion(context.state.phase,
                                    icon: context.attributes.actionIcon, diameter: 46)
                }
            } compactLeading: {
                Image(systemName: context.attributes.actionIcon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
            } compactTrailing: {
                compactGlyph(context.state.phase)
            } minimal: {
                minimalGlyph(context.state.phase, icon: context.attributes.actionIcon)
            }
            .keylineTint(mint)
        }
    }

    // MARK: - 状态徽章（展开 46pt / 锁屏 42pt）

    /// 执行中：细环 + 环心动作图标；成功：薄荷实心盘 + 白勾；
    /// 失败：琥珀实心盘 + 白叹号
    @ViewBuilder
    private func statusMedallion(_ phase: CarControlActivityAttributes.Phase,
                                 icon: String, diameter: CGFloat) -> some View {
        switch phase {
        case .executing:
            ZStack {
                SpinnerRing(diameter: diameter,
                            lineWidth: max(2.2, diameter * 0.065), sweep: 285)
                Image(systemName: icon)
                    .font(.system(size: diameter * 0.36, weight: .medium))
                    .foregroundStyle(.white)
            }
            .frame(width: diameter, height: diameter)
        case .succeeded:
            ZStack {
                Circle().fill(mint)
                Image(systemName: "checkmark")
                    .font(.system(size: diameter * 0.44, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: diameter, height: diameter)
            .shadow(color: mint.opacity(0.55), radius: diameter * 0.22)
        case .failed:
            ZStack {
                Circle().fill(amber)
                Image(systemName: "exclamationmark")
                    .font(.system(size: diameter * 0.44, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: diameter, height: diameter)
            .shadow(color: amber.opacity(0.55), radius: diameter * 0.22)
        }
    }

    // MARK: - 紧凑面字形（17pt）

    /// 执行中：17pt 细环 + 中心白点；成功 / 失败：17pt 实心盘
    @ViewBuilder
    private func compactGlyph(_ phase: CarControlActivityAttributes.Phase) -> some View {
        switch phase {
        case .executing:
            ZStack {
                SpinnerRing(diameter: 17, lineWidth: 2, sweep: 265)
                Circle().fill(.white).frame(width: 3.2, height: 3.2)
            }
            .frame(width: 17, height: 17)
        case .succeeded:
            ZStack {
                Circle().fill(mint)
                Image(systemName: "checkmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 17, height: 17)
        case .failed:
            ZStack {
                Circle().fill(amber)
                Image(systemName: "exclamationmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 17, height: 17)
        }
    }

    // MARK: - 最小面字形

    /// 执行中：白色动作图标；成功 / 失败：整圆实心盘 + 白字形
    @ViewBuilder
    private func minimalGlyph(_ phase: CarControlActivityAttributes.Phase,
                              icon: String) -> some View {
        switch phase {
        case .executing:
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
        case .succeeded:
            ZStack {
                Circle().fill(mint)
                Image(systemName: "checkmark")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 36, height: 36)
        case .failed:
            ZStack {
                Circle().fill(amber)
                Image(systemName: "exclamationmark")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 36, height: 36)
        }
    }
}

/// 车图砖：石墨渐变底（竖向渐变 + 左上径向高光 + 白 12% 发丝
/// 边）+ 内嵌 CarFront 前脸方裁（四周留 1.5pt 渐变描边）+ 右
/// 下角 R 标徽章（边长约砖的 32%，向外溢 3pt，圆角 30% + 白
/// 18% 描边）。素材与预览同一裁切：hero.jpg 的 (480,300)-
/// (1120,940) 方裁、App 图标的 R 标碎片。
private struct CarTile: View {
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        let badge = size * 0.32
        ZStack {
            RoundedRectangle(cornerRadius: radius)
                .fill(LinearGradient(
                    colors: [Color(red: 59.0 / 255, green: 64.0 / 255, blue: 77.0 / 255),
                             Color(red: 34.0 / 255, green: 35.0 / 255, blue: 41.0 / 255)],
                    startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: radius)
                .fill(RadialGradient(
                    colors: [.white.opacity(0.25), .white.opacity(0)],
                    center: UnitPoint(x: 0.18, y: 0.05),
                    startRadius: 0, endRadius: size * 0.95))
            Image("CarFront")
                .resizable()
                .scaledToFill()
                .frame(width: size - 3, height: size - 3)
                .clipShape(RoundedRectangle(cornerRadius: radius - 1.5))
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            Image("RBadge")
                .resizable()
                .scaledToFill()
                .frame(width: badge, height: badge)
                .clipShape(RoundedRectangle(cornerRadius: badge * 0.30))
                .overlay {
                    RoundedRectangle(cornerRadius: badge * 0.30)
                        .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                }
                .offset(x: 3, y: 3)
        }
    }
}

/// 自绘细线进度环：轨道白 13% + 白弧（圆头），整环匀速旋转。
/// TimelineView 驱动旋转角——Live Activity 里若动画不跑，静态
/// 的 285° 弧 + 环心图标仍然成立（预览即按一帧静图画的）。
private struct SpinnerRing: View {
    let diameter: CGFloat
    let lineWidth: CGFloat
    /// 弧线扫过的角度（展开面 285°、紧凑面 265°）
    var sweep: Double = 285

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let rotation = (t.truncatingRemainder(dividingBy: 1.2) / 1.2) * 360
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.13), lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: sweep / 360)
                    .stroke(.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .rotationEffect(.degrees(rotation))
            .frame(width: diameter, height: diameter)
        }
        .frame(width: diameter, height: diameter)
    }
}
