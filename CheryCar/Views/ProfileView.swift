import SwiftUI

/// 我的页（个人中心）：页头（主人信息 + 签到入口）+ 三组信息
/// 卡片 + 退出登录。
/// v149 分组美化：原扁平发丝线行按 4/3/3 归置——「车辆信息」
/// （车型/车名/车牌/VIN）、「账号信息」（驾驶员/手机号/登录
/// 状态）、「关于」（应用/版本/服务），各组进一张分组卡片
/// （Color.tile + 圆角 14，与详情页模块同一设计语言），组标
/// 题在卡外左上、行距与字阶沿用 StatusRow 的 15pt/13pt 口径，
/// 不再是大白板上的散行。原有行与动作（驾驶员名自定义等）
/// 全部保留、归属按语义未动。
/// v149 签到：页头右上角签到胶囊（与首页设置齿轮同为页头右侧
/// 元素），显示今日状态（未签/已签到/签到失败）；自动签到在
/// AppStore（每次进前台检查、先查服务端状态、异步执行），
/// 这里是状态展示 + 手动签到/重试的兜底入口。积分与连续签
/// 到天数显示在胶囊下方的页头副行里。
struct ProfileView: View {
    @EnvironmentObject private var store: AppStore
    @State private var confirmLogout = false
    @AppStorage("app.driverName") private var driverName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ownerHead
                    .entrance(0)
                groupCard("车辆信息") {
                    StatusRow(label: "车型", value: "艾瑞泽 8 高能版 2.0T")
                    rowDivider
                    StatusRow(label: "车名", value: store.session?.carName ?? "-")
                    rowDivider
                    StatusRow(label: "车牌", value: store.session?.plate ?? "-")
                    rowDivider
                    StatusRow(label: "VIN", value: maskedVin)
                }
                .entrance(1)
                groupCard("账号信息") {
                    driverEditorRow
                    rowDivider
                    StatusRow(label: "手机号", value: maskedPhone)
                    rowDivider
                    StatusRow(label: "登录状态", value: "已登录", valueColor: .mint)
                }
                .entrance(2)
                groupCard("关于") {
                    StatusRow(label: "应用", value: "瑞云智行")
                    rowDivider
                    StatusRow(label: "版本", value: "1.0")
                    rowDivider
                    StatusRow(label: "服务", value: "雄狮智云 Lion Cloud")
                }
                .entrance(3)

                Button {
                    confirmLogout = true
                } label: {
                    Text("退出登录")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.redSoft)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.top, 22)
                .entrance(4)
                .confirmationDialog("退出登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
                    Button("退出登录", role: .destructive) { store.logout() }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("退出后需要重新短信登录。设置页预存的车控密码会一并清除。")
                }
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 8)
            .padding(.bottom, 34)
        }
        .task { store.refreshCheckinDisplay() }
    }

    // MARK: - 页头（主人信息 + 签到入口）

    private var ownerHead: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.07))
                        .frame(width: 52, height: 52)
                    Image(systemName: "person.fill")
                        .font(.system(size: 21, weight: .light))
                        .foregroundStyle(Color.titanium)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(driverName.isEmpty ? "主人" : driverName)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                    Text(store.session?.carName.isEmpty == false ? store.session!.carName : "艾瑞泽8")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                }
                Spacer()
                checkinPill
            }
            if let line = checkinSubline {
                HStack {
                    Spacer()
                    Text(line.text)
                        .font(.system(size: 11))
                        .foregroundStyle(line.isError ? Color.redSoft : Color.dimText)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .padding(.bottom, 4)
    }

    /// 签到胶囊（页头右上角）：按今日状态换面——未签 = 「签到」
    /// 可点执行；查询/执行中 = 转圈「签到中」；已签 = 对勾
    /// 「已签到」（点按只刷新状态）；失败 = 「签到失败」可点
    /// 重试。状态源 = AppStore.checkin（自动流 + 本页刷新共同
    /// 维护），本页不自持签到逻辑
    private var checkinPill: some View {
        Button {
            switch store.checkin.phase {
            case .signed:
                store.refreshCheckinDisplay()
            case .checking:
                break
            default:
                store.manualCheckin()
            }
        } label: {
            HStack(spacing: 5) {
                switch store.checkin.phase {
                case .signed:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text("已签到")
                case .checking:
                    ProgressView()
                        .scaleEffect(0.75)
                    Text("签到中")
                case .failed:
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text("签到失败")
                default:
                    Image(systemName: "calendar.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                    Text("签到")
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(checkinPillColor)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.tile))
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var checkinPillColor: Color {
        switch store.checkin.phase {
        case .signed: return .mint
        case .failed: return Color.redSoft
        default: return Color.titanium
        }
    }

    /// 签到副行（胶囊下方右对齐）：常态显示「积分 N · 连续
    /// 签到 M 天」（查到几项显示几项）；失败时显示失败原因原
    /// 文（服务端 message / 网络与登录提示），不伪装成功
    private var checkinSubline: (text: String, isError: Bool)? {
        if store.checkin.phase == .failed, let msg = store.checkin.message, !msg.isEmpty {
            return (msg, true)
        }
        var parts: [String] = []
        if let p = store.checkin.points { parts.append("积分 \(p)") }
        if let s = store.checkin.streak { parts.append("连续签到 \(s) 天") }
        guard !parts.isEmpty else { return nil }
        return (parts.joined(separator: " · "), false)
    }

    // MARK: - 分组卡片

    /// 分组卡片：组标题（卡外左上，12pt 弱化 + 字距，与原分节
    /// 标题同字阶）在上，行组进 Color.tile 圆角 14 卡内，行间
    /// 发丝线分隔、左右内边距 14——与详情页模块同一语言
    private func groupCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.dimText)
                .tracking(1.2)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
        }
        .padding(.top, 20)
    }

    private var rowDivider: some View {
        Divider().overlay(Color.hairline)
    }

    /// 驾驶员名称（Lu v44 可自定义，只存本机）：页头与账号行显示它；留空 = 主人
    private var driverEditorRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("驾驶员")
                .font(.system(size: 15))
                .foregroundStyle(Color.softWhite)
            Spacer(minLength: 16)
            TextField("主人", text: $driverName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.titanium)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .frame(maxWidth: 170)
        }
        .padding(.vertical, 13)
    }

    private var maskedPhone: String {
        let p = store.session?.phone ?? ""
        guard p.count == 11 else { return p.isEmpty ? "-" : p }
        return String(p.prefix(3)) + "****" + String(p.suffix(4))
    }

    private var maskedVin: String {
        let v = store.session?.vin ?? ""
        guard v.count > 8 else { return v.isEmpty ? "-" : v }
        return String(v.prefix(3)) + "••••••••" + String(v.suffix(4))
    }
}
