import ActivityKit
import SwiftUI
import WidgetKit

/// 灵动岛 / 锁屏呈现（v150，扩展独占——只有渲染职责在本进程，
/// 活动的起 / 更新 / 收尾都在 App 进程的 CarActivityManager）：
/// 深石墨底 + 白字，与 App 深色界面同语言；状态色与桌面组件
/// 一致（成功绿 / 失败琥珀）；执行中在图标对侧转圈。三面共用
/// 同一套状态字形：转圈（执行中）/ 绿勾（成功）/ 琥珀叹号
/// （失败），动作图标与组件按钮同名 SF Symbol。
struct CarControlLiveActivity: Widget {
    private let mint = Color(red: 0.12, green: 0.62, blue: 0.35)
    private let amber = Color(red: 0.69, green: 0.49, blue: 0.18)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CarControlActivityAttributes.self) { context in
            // 锁屏 / 横幅面：图标 + 动作名与状态文案 + 状态字形
            HStack(spacing: 10) {
                Image(systemName: context.attributes.actionIcon)
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.white)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(context.attributes.actionTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(context.state.message)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer()
                statusGlyph(context.state.phase, small: false)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .activityBackgroundTint(Color(red: 0.13, green: 0.13, blue: 0.15))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.attributes.actionIcon)
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(.white)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    statusGlyph(context.state.phase, small: false)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        Text(context.attributes.actionTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        Text(context.state.message)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                }
            } compactLeading: {
                Image(systemName: context.attributes.actionIcon)
                    .font(.system(size: 13, weight: .light))
                    .foregroundStyle(.white)
            } compactTrailing: {
                statusGlyph(context.state.phase, small: true)
            } minimal: {
                Image(systemName: context.attributes.actionIcon)
                    .font(.system(size: 12, weight: .light))
                    .foregroundStyle(.white)
            }
            .keylineTint(mint)
        }
    }

    /// 状态字形（三面共用）：执行中转圈、成功绿勾、失败琥珀叹号
    @ViewBuilder
    private func statusGlyph(_ phase: CarControlActivityAttributes.Phase,
                             small: Bool) -> some View {
        switch phase {
        case .executing:
            ProgressView()
                .controlSize(small ? .mini : .small)
                .tint(.white)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: small ? 13 : 18))
                .foregroundStyle(mint)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: small ? 12 : 17))
                .foregroundStyle(amber)
        }
    }
}
