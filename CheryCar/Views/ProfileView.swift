import SwiftUI

/// 我的页 v5：极简扁平——主人信息 + 车辆/账号/关于发丝线行 + 退出登录。
struct ProfileView: View {
    @EnvironmentObject private var store: AppStore
    @State private var confirmLogout = false
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.white.rawValue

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
                    StatusRow(label: "驾驶员", value: "主人")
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
                section("外观") {
                    bgSwatches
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
                    Text("退出后需要重新短信登录。车控 PIN 从未保存在本机。")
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
                Text("主人")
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

    /// 背景颜色选择：5 档浅色，页面与 3D 场景同步变色
    private var bgSwatches: some View {
        HStack(spacing: 18) {
            ForEach(BgChoice.allCases, id: \.rawValue) { choice in
                Button {
                    bgChoice = choice.rawValue
                } label: {
                    VStack(spacing: 6) {
                        Circle()
                            .fill(choice.color)
                            .frame(width: 40, height: 40)
                            .overlay(Circle().strokeBorder(Color.hairline, lineWidth: 1))
                            .overlay {
                                if bgChoice == choice.rawValue {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.titanium)
                                }
                            }
                        Text(choice.label)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.dimText)
                    }
                }
                .buttonStyle(PressableButtonStyle())
            }
            Spacer()
        }
        .padding(.vertical, 8)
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
