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
    /// 子页跳转（壳层注入；v211 蓝牙钥匙探针入口要用）
    var go: (ShellPage) -> Void = { _ in }
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var updater = UpdateChecker.shared
    @Environment(\.openURL) private var openURL
    @State private var confirmLogout = false
    @State private var updateSheetInfo: UpdateChecker.Info?
    @State private var updateToast: String?
    @State private var updateToastTick = 0
    @AppStorage("app.driverName") private var driverName = ""

    private var modelLine: String {
        if let model = store.session?.modelLine, !model.isEmpty { return model }
        if let name = store.session?.carName, !name.isEmpty { return name }
        return "—"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ownerHead
                    .entrance(0)
                groupCard("车辆信息") {
                    StatusRow(label: "车型", value: modelLine)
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
                    StatusRow(label: "版本", value: Self.appVersionDisplay)
                    rowDivider
                    updateCheckRow
                    rowDivider
                    StatusRow(label: "服务", value: "雄狮智云 Lion Cloud")
                }
                .entrance(3)
                groupCard("实验") {
                    bleKeyRow
                }
                .entrance(4)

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
                .entrance(5)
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
        .sheet(item: $updateSheetInfo) { info in
            updateSheet(info)
        }
        .overlay(alignment: .bottom) {
            if let toast = updateToast {
                Text(toast)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.82)))
                    .overlay(Capsule().strokeBorder(Color.hairline, lineWidth: 1))
                    .padding(.bottom, 26)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: updateToast)
    }

    // MARK: - 检测更新（v157：「关于」组，手动检查 + 静默状态回显）

    /// 用户可见的版本号：一律读 CFBundleShortVersionString
    /// （MARKETING_VERSION，现行 1.0）；内部构建号只用于更新
    /// 比对，不展示给用户
    static var appVersionDisplay: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    /// 检测更新行：与 StatusRow 同版式。右侧默认显示当前版本
    /// （CFBundleShortVersionString）；静默/手动查到新版时改显
    /// 薄荷色「有新版本」+ 小圆点；检查中转小圈。点按走手动
    /// 检查：有新版弹 sheet、已最新/失败走 toast
    private var updateCheckRow: some View {
        Button {
            Task {
                switch await updater.manualCheck() {
                case .available(let info):
                    updateSheetInfo = info
                case .upToDate:
                    showUpdateToast("已是最新版本")
                case .failed:
                    showUpdateToast("检查失败，请稍后再试")
                }
            }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text("检测更新")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer(minLength: 16)
                if updater.checking {
                    ProgressView()
                        .scaleEffect(0.8)
                } else if let a = updater.available {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.mint)
                            .frame(width: 7, height: 7)
                        Text("有新版本")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color.mint)
                    }
                } else {
                    Text(Self.appVersionDisplay)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.titanium)
                }
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(updater.checking)
    }

    /// 更新说明 sheet：「发现新版本」+ 服务端 notes 原文 +
    /// 去更新（url 为空时不显示该按钮）/ 暂不更新
    private func updateSheet(_ info: UpdateChecker.Info) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("发现新版本")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            if !info.notes.isEmpty {
                Text(info.notes)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.softWhite.opacity(0.85))
                    .lineSpacing(4)
            }
            Spacer(minLength: 0)
            if !info.url.isEmpty, let url = URL(string: info.url) {
                Button {
                    updateSheetInfo = nil
                    openURL(url)
                } label: {
                    Text("去更新")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .fill(LinearGradient(colors: [Color(hex: 0x25B465), Color(hex: 0x1D9D57)],
                                                     startPoint: .top, endPoint: .bottom))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(PressableButtonStyle())
            }
            Button {
                updateSheetInfo = nil
            } label: {
                Text("暂不更新")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.dimText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
        }
        .padding(.horizontal, Space.pagePad)
        .padding(.top, 22)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppBackground())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func showUpdateToast(_ text: String) {
        updateToastTick += 1
        updateToast = text
        let tick = updateToastTick
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if updateToastTick == tick { updateToast = nil }
        }
    }

    // MARK: - 蓝牙钥匙探针入口（v211）

    /// 「蓝牙钥匙」行：与检测更新行同版式，右侧标注「领证探针」
    /// + 箭头，点按进探针页（壳层 .blekey 子页）
    private var bleKeyRow: some View {
        Button {
            go(.blekey)
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text("蓝牙钥匙")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer(minLength: 16)
                HStack(spacing: 6) {
                    Text("领证探针")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.titanium)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.dimText)
                }
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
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
            .frostedPanel(in: Capsule())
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
            .frostedPanel(radius: 14)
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
