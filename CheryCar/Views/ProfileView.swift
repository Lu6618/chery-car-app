import SwiftUI

/// 我的页 v5：极简扁平——主人信息 + 车辆/账号/关于发丝线行 + 退出登录。
struct ProfileView: View {
    @EnvironmentObject private var store: AppStore
    @State private var confirmLogout = false
    @AppStorage("app.driverName") private var driverName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ownerHead
                    .entrance(0)
                section("车辆") {
                    StatusRow(label: "车型", value: "艾瑞泽 8 高能版 2.0T")
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "车名", value: store.session?.carName ?? "-")
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "车牌", value: store.session?.plate ?? "-")
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "VIN", value: maskedVin)
                }
                .entrance(1)
                section("账号") {
                    driverEditorRow
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "手机号", value: maskedPhone)
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "登录状态", value: "已登录", valueColor: .mint)
                }
                .entrance(2)
                section("关于") {
                    StatusRow(label: "应用", value: "奇瑞车控")
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "版本", value: "1.0")
                    Divider().overlay(Color.hairline)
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
    }

    private var ownerHead: some View {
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
        }
        .padding(.bottom, 8)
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

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.dimText)
                .tracking(1.2)
                .padding(.top, 18)
                .padding(.bottom, 2)
            content()
        }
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
