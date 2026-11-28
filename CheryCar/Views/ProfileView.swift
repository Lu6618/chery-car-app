import SwiftUI

/// 我的页 v5：极简扁平——主人信息 + 车辆/账号/关于发丝线行 + 退出登录。
struct ProfileView: View {
    @EnvironmentObject private var store: AppStore
    @State private var confirmLogout = false
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.white.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    @AppStorage("app.paintChoice") private var paintChoice = PaintChoice.silver.rawValue
    @AppStorage("app.plateNumber") private var plateNumber = ""
    @State private var customColor: Color = Color(uiColor: UIColor(hexString: "#8FB8DD") ?? .white)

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
                    Divider().overlay(Color.hairline)
                    plateEditorRow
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
                    VStack(alignment: .leading, spacing: 0) {
                        bgSwatches
                        Divider().overlay(Color.hairline)
                        paintSwatches
                    }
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

    /// 模型车牌号（用户自设，只存本机）：首页 3D 模型车头/车尾的牌照显示它；留空 = 用账号车牌
    private var plateEditorRow: some View {
        HStack {
            Text("模型车牌")
                .font(.system(size: 14))
                .foregroundStyle(Color.titanium)
            Spacer()
            TextField(store.session?.plate ?? "苏U·5WX81", text: $plateNumber)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.softWhite)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .frame(maxWidth: 170)
        }
        .padding(.vertical, 11)
    }

    /// 背景颜色选择：16 档预置 + 任意自定义色，页面与 3D 场景同步变色
    private var bgSwatches: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 14) {
                ForEach(BgChoice.presets, id: \.rawValue) { choice in
                    Button {
                        bgChoice = choice.rawValue
                    } label: {
                        VStack(spacing: 5) {
                            Circle()
                                .fill(choice.color)
                                .frame(width: 38, height: 38)
                                .overlay(Circle().strokeBorder(Color.hairline, lineWidth: 1))
                                .overlay {
                                    if bgChoice == choice.rawValue {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(Color.titanium)
                                    }
                                }
                            Text(choice.label)
                                .font(.system(size: 10))
                                .foregroundStyle(Color.dimText)
                        }
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            HStack(spacing: 10) {
                ColorPicker("", selection: $customColor, supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 38, height: 38)
                    .onChange(of: customColor) { _, new in
                        bgCustomHex = UIColor(new).hexString
                        bgChoice = BgChoice.custom.rawValue
                    }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("自定义颜色")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.softWhite)
                        if bgChoice == BgChoice.custom.rawValue {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.mint)
                        }
                    }
                    Text("点左侧色盘任意取色，所选即所得；深色背景时文字自动切浅色")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dimText)
                }
                Spacer()
            }
        }
        .padding(.vertical, 8)
        .onAppear {
            customColor = Color(uiColor: UIColor(hexString: bgCustomHex) ?? .white)
        }
    }

    /// 车身颜色（官方 6 色）：改模型的车漆染色，选完回首页即变
    private var paintSwatches: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("车身颜色（官方车漆）")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.softWhite)
                .padding(.top, 14)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 10) {
                ForEach(PaintChoice.allCases, id: \.rawValue) { choice in
                    Button {
                        paintChoice = choice.rawValue
                    } label: {
                        VStack(spacing: 5) {
                            Circle()
                                .fill(choice.color)
                                .frame(width: 38, height: 38)
                                .overlay(Circle().strokeBorder(Color.hairline, lineWidth: 1))
                                .overlay {
                                    if paintChoice == choice.rawValue {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(Color.titanium)
                                    }
                                }
                            Text(choice.label)
                                .font(.system(size: 10))
                                .foregroundStyle(Color.dimText)
                        }
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
        }
        .padding(.bottom, 8)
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
