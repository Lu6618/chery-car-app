import SwiftUI

/// 我的页 v2：扁平 tile 分组卡（车辆信息 + 账号打码 + 关于）+ 退出登录。
struct ProfileView: View {
    @EnvironmentObject private var store: AppStore
    @State private var confirmLogout = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack {
                    Text("我的")
                        .font(.system(size: 29, weight: .bold))
                        .foregroundStyle(Color.softWhite)
                    Spacer()
                }
                .entrance(0)

                vehicleCard
                    .entrance(1)

                groupCard(title: "账号") {
                    StatusRow(label: "手机号", value: maskedPhone)
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "登录状态", value: "已登录", valueColor: .mint)
                }
                .entrance(2)

                groupCard(title: "关于") {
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
                        .background(Color.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(PressableButtonStyle())
                .entrance(4)
                .confirmationDialog("退出登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
                    Button("退出登录", role: .destructive) { store.logout() }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("退出后需要重新短信登录。车控 PIN 从未保存在本机。")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, Space.tabBarHeight + 16)
        }
    }

    private var vehicleCard: some View {
        FlatCard {
            HStack(spacing: 16) {
                Image(systemName: "car.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.titanium)
                    .frame(width: 54, height: 54)
                    .background(Color.bg2, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text(store.session?.carName.isEmpty == false ? store.session!.carName : "我的车辆")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(Color.softWhite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(store.session?.plate ?? "")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.titanium)
                        .tracking(1.5)
                    Text("VIN \(maskedVin)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                }
                Spacer()
            }
        }
    }

    private func groupCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.dimText)
                .tracking(1.2)
                .padding(.horizontal, 4)
            FlatCard(padding: 0) {
                VStack(spacing: 0) { content() }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 4)
            }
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
