import SwiftUI

/// 设置页（Lu v43：首页右上角按钮改成设置入口）：车身颜色 / 车牌号码 / App 背景色。
/// 与「我的」页共用同一套 AppStorage，两边改动实时同步；账号与退出登录仍在「我的」，
/// 本页底部留入口。
struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    let go: (ShellPage) -> Void
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.white.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    @AppStorage("app.paintChoice") private var paintChoice = PaintChoice.silver.rawValue
    @AppStorage("app.plateNumber") private var plateNumber = ""
    @State private var customColor: Color = Color(uiColor: UIColor(hexString: "#8FB8DD") ?? .white)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                section("车身颜色") { paintSwatches }
                    .entrance(0)
                section("车牌号码") { plateEditor }
                    .entrance(1)
                section("App 背景色") { bgSwatches }
                    .entrance(2)
                section("账号") { profileLink }
                    .entrance(3)
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 8)
            .padding(.bottom, 34)
        }
    }

    /// 车身颜色（官方 6 色）：改模型的车漆染色，选完回首页即变，小组件车图跟着重渲
    private var paintSwatches: some View {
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
        .padding(.vertical, 8)
    }

    /// 车牌号码（用户自设，只存本机）：首页模型与小组件车图的牌照显示它；留空 = 用账号车牌
    private var plateEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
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
            Text("显示在首页模型与小组件车图的牌照上；留空 = 用账号车牌")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
                .padding(.bottom, 8)
        }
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

    /// 「我的」入口：账号信息与退出登录还在那页
    private var profileLink: some View {
        Button { go(.profile) } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.circle")
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(Color.titanium)
                Text("我的")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Text("账号 / 退出登录")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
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
}
