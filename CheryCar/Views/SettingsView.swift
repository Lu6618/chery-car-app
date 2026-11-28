import SwiftUI
import PhotosUI

/// 设置页（Lu v43 建页 / v44 加车控密码预存 / v45 美化）。
/// v45 美化：每组收进圆角卡片（与详情页瓷砖、首页状态卡同一套语言），
/// 选中的色圈加高亮环 + 按底色明暗取色的对勾；密码已保存状态做成徽章。
/// v70：车漆与模型大小收进「车模设置」组，新增内饰/氛围灯/玻璃膜/轮毂/卡钳。
/// v71：演示控制从设置页拆走——外观归设置页，演示改成首页隐藏模式（双指双击车模进入）。
/// 与「我的」页共用同一套 AppStorage，两边改动实时同步；账号与退出登录仍在「我的」，
/// 本页底部留入口。
struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    let go: (ShellPage) -> Void
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.white.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    @AppStorage("app.stageTheme") private var stageTheme = StageTheme.flat.rawValue
    /// 自定义背景图版本号（v84）：存/清图片后 +1，AppBackground 靠它感知变化
    @AppStorage("app.bgImageVersion") private var bgImageVersion = 0
    /// 背景图源（v85）："custom" 相册图 / "preset:<Name>" 内置预设图，
    /// 与 CustomBackground.source 读同一份 UserDefaults
    @AppStorage("app.bgImageSource") private var bgImageSource = "custom"
    /// 相册选图（v84 背景卡）：picker 选中项 + 当前已存背景图的缩略预览
    @State private var bgPickerItem: PhotosPickerItem?
    @State private var bgPreview: UIImage?
    @AppStorage("app.paintChoice") private var paintChoice = PaintChoice.silver.rawValue
    @AppStorage("app.plateNumber") private var plateNumber = ""
    @AppStorage("app.modelScale") private var modelScale = 1.0
    @AppStorage("app.interiorTint") private var interiorTint = InteriorTint.original.rawValue
    @AppStorage("app.ambientColor") private var ambientColor = AmbientColor.off.rawValue
    @AppStorage("app.glassTint") private var glassTint = 0.92
    @AppStorage("app.rimColor") private var rimColor = RimColor.silver.rawValue
    @AppStorage("app.caliperColor") private var caliperColor = CaliperColor.original.rawValue
    @AppStorage("app.amapKey") private var amapKey = ""
    @State private var customColor: Color = Color(uiColor: UIColor(hexString: "#8FB8DD") ?? .white)
    @State private var pinInput = ""
    @State private var pinSaved = false
    @State private var pinNote: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                group("车模设置") { modelCard }
                    .entrance(0)
                group("车牌号码") { plateCard }
                    .entrance(1)
                group("车控密码") { pinCard }
                    .entrance(2)
                group("App 背景色") { bgCard }
                    .entrance(3)
                group("背景") { bgModeCard }
                    .entrance(4)
                group("蓝牙钥匙") { bleCard }
                    .entrance(5)
                group("高德地图") { amapCard }
                    .entrance(6)
                group("账号") { profileCard }
                    .entrance(7)
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 14)
            .padding(.bottom, 34)
        }
    }

    // MARK: 分组卡片骨架（小标题 + 圆角卡）

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.dimText)
                .tracking(1.2)
                .padding(.leading, 4)
            content()
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
        }
    }

    /// 色圈（车漆与背景色共用）：选中时外加高亮环，对勾按色圈明暗取深/浅色保证看得清
    private func swatch(ui: UIColor, label: String, size: CGFloat, selected: Bool,
                        action: @escaping () -> Void) -> some View {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        return Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(Color(uiColor: ui))
                        .frame(width: size, height: size)
                        .overlay(Circle().strokeBorder(Color.hairline, lineWidth: 1))
                    if selected {
                        Circle()
                            .strokeBorder(Color.softWhite, lineWidth: 2)
                            .frame(width: size + 8, height: size + 8)
                        Image(systemName: "checkmark")
                            .font(.system(size: size * 0.32, weight: .bold))
                            .foregroundStyle(lum > 0.6 ? Color(hex: 0x17181A) : .white)
                    }
                }
                .frame(width: size + 10, height: size + 10)
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(selected ? Color.softWhite : Color.dimText)
            }
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 车身颜色（官方 6 色）

    private var paintCard: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 8) {
            ForEach(PaintChoice.allCases, id: \.rawValue) { choice in
                swatch(ui: choice.uiColor, label: choice.label, size: 36,
                       selected: paintChoice == choice.rawValue) {
                    paintChoice = choice.rawValue
                }
            }
        }
    }

    // MARK: 模型大小（首页 3D 模型默认缩放，只存本机；CarShowcase 读同一 AppStorage 实时生效）

    private var modelScaleCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("模型大小")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Text("\(Int((modelScale * 100).rounded()))%")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
            }
            Slider(value: $modelScale, in: 0.85...1.25, step: 0.05)
            Text("首页 3D 模型的显示大小，100% 为默认")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
    }

    // MARK: 车模设置（v70：模型大小/车漆从独立分组收进来，再加内饰/氛围灯/玻璃膜/轮毂/卡钳）

    /// 子项小标题 + 内容（车模设置卡内的分块版式，与各卡的 15pt 标签行同一语言）
    private func modelBlock<Content: View>(_ title: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(Color.softWhite)
            content()
        }
    }

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            modelScaleCard
            Divider().overlay(Color.hairline)
            modelBlock("车身颜色") { paintCard }
            Divider().overlay(Color.hairline)
            modelBlock("内饰颜色") { interiorCard }
            Divider().overlay(Color.hairline)
            modelBlock("氛围灯颜色") { ambientCard }
            Divider().overlay(Color.hairline)
            glassTintBlock
            Divider().overlay(Color.hairline)
            modelBlock("轮毂颜色") { rimCard }
            Divider().overlay(Color.hairline)
            modelBlock("卡钳颜色") { caliperCard }
        }
    }

    // MARK: 内饰颜色（multiply 染色：原色 = 不变；深色内饰效果更明显）

    private var interiorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 8) {
                ForEach(InteriorTint.allCases, id: \.rawValue) { choice in
                    swatch(ui: choice.uiColor, label: choice.label, size: 36,
                           selected: interiorTint == choice.rawValue) {
                        interiorTint = choice.rawValue
                    }
                }
            }
            Text("给座椅与内饰贴图染色；深色内饰效果更明显")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
    }

    // MARK: 氛围灯颜色（内饰硬饰板发光，座椅不发光；默认关）

    private var ambientCard: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 8) {
            ForEach(AmbientColor.allCases, id: \.rawValue) { choice in
                swatch(ui: choice.uiColor, label: choice.label, size: 36,
                       selected: ambientColor == choice.rawValue) {
                    ambientColor = choice.rawValue
                }
            }
        }
    }

    // MARK: 玻璃膜深浅（不透明度：越大膜越深；默认 92% 与模型烘焙值一致）

    private var glassTintBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("玻璃膜深浅")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Text("\(Int((glassTint * 100).rounded()))%")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
            }
            Slider(value: $glassTint, in: 0.55...0.98, step: 0.01)
            Text("车窗与天窗玻璃的不透明度，数值越大膜越深")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
    }

    // MARK: 轮毂颜色

    private var rimCard: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 8) {
            ForEach(RimColor.allCases, id: \.rawValue) { choice in
                swatch(ui: choice.uiColor, label: choice.label, size: 36,
                       selected: rimColor == choice.rawValue) {
                    rimColor = choice.rawValue
                }
            }
        }
    }

    // MARK: 卡钳颜色（multiply 染色：原色 = 不变）

    private var caliperCard: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 8) {
            ForEach(CaliperColor.allCases, id: \.rawValue) { choice in
                swatch(ui: choice.uiColor, label: choice.label, size: 36,
                       selected: caliperColor == choice.rawValue) {
                    caliperColor = choice.rawValue
                }
            }
        }
    }

    // MARK: 车牌号码（只存本机；留空 = 用账号车牌）

    private var plateCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("模型车牌")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                TextField(store.session?.plate ?? "苏U·5WX81", text: $plateNumber)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .frame(maxWidth: 170)
            }
            Text("显示在首页模型与小组件车图的牌照上；留空 = 用账号车牌")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
    }

    // MARK: 车控密码预存（只存本机钥匙串；执行时自动验证免输）

    private var pinCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: pinSaved ? "lock.shield.fill" : "lock.shield")
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(Color.titanium)
                Text(pinSaved ? "已保存车控密码" : "预填车控密码")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                if pinSaved {
                    Text("执行时免输")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.mint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.mint.opacity(0.14)))
                    Button("清除") {
                        PinVault.delete()
                        pinSaved = false
                        pinInput = ""
                        pinNote = "已清除预存密码，下次执行车控时需手动输入"
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.redSoft)
                    .buttonStyle(PressableButtonStyle())
                } else {
                    SecureField("4–8 位数字", text: $pinInput)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.softWhite)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                        .frame(maxWidth: 110)
                    Button("保存") { savePin() }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                        .buttonStyle(PressableButtonStyle())
                }
            }
            Text(pinNote ?? "只存这台手机的钥匙串里，不上传、不出设备；密码若改过，验证失败会自动清除预存并让你重新输入")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
        .onAppear { pinSaved = PinVault.load() != nil }
    }

    private func savePin() {
        guard pinInput.range(of: #"^\d{4,8}$"#, options: .regularExpression) != nil else {
            pinNote = "密码须为 4–8 位数字"
            return
        }
        PinVault.save(pinInput)
        pinInput = ""
        pinSaved = true
        pinNote = "已保存。下次上锁/解锁会自动验证，不再弹输入框"
    }

    // MARK: App 背景色（16 档预置 + 任意自定义色）

    private var bgCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 12) {
                ForEach(BgChoice.presets, id: \.rawValue) { choice in
                    swatch(ui: choice.uiColor, label: choice.label, size: 42,
                           selected: bgChoice == choice.rawValue) {
                        bgChoice = choice.rawValue
                    }
                }
            }
            Divider().overlay(Color.hairline)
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
        .onAppear {
            customColor = Color(uiColor: UIColor(hexString: bgCustomHex) ?? .white)
        }
    }

    // MARK: 背景（v84：纯色 / 自定义图片二选一；CarShowcase 与 AppBackground
    // 读同一 AppStorage 实时生效。v82 的展厅主题三档已删，旧存值解码失败
    // 时全链路回落 flat，本卡 onAppear 再把失效存值回写 flat 归一）
    // v85：图片档下加内置预设区（Lu 选定 6 张），图源在预设与相册图之间
    // 切换，解析统一走 CustomBackground.currentImage()

    private var bgModeCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(StageTheme.allCases.enumerated()), id: \.element.rawValue) { idx, theme in
                if idx > 0 { Divider().overlay(Color.hairline) }
                stageRow(theme)
            }
            if stageTheme == StageTheme.image.rawValue {
                Divider().overlay(Color.hairline)
                bgPresetGrid
                Divider().overlay(Color.hairline)
                bgImageRow
            }
        }
        .onAppear {
            // v82 旧存值（seamless/studio/ice）不在两档内：回写 flat 归一，
            // 本卡选中态与全链路回落口径一致
            if StageTheme(rawValue: stageTheme) == nil {
                stageTheme = StageTheme.flat.rawValue
            }
            bgPreview = CustomBackground.currentImage()
        }
    }

    /// 内置预设区（仅 image 档展开）：6 张缩略图三列两行，点选即把图源
    /// 切到该预设并 bump 版本号，首页背景立即生效；选中态薄荷描边
    private var bgPresetGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                  spacing: 12) {
            ForEach(CustomBackground.presets) { preset in
                presetCell(preset)
            }
        }
        .padding(.vertical, 12)
    }

    private func presetCell(_ preset: BgPreset) -> some View {
        let selected = bgImageSource == preset.sourceID
        return Button {
            bgImageSource = preset.sourceID
            bgPreview = CustomBackground.presetImage(preset.name)
            bgImageVersion += 1
        } label: {
            VStack(spacing: 6) {
                Group {
                    if let thumb = CustomBackground.presetThumbnail(preset.name) {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.softWhite.opacity(0.08)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(selected ? Color.mint : Color.clear, lineWidth: 2)
                )
                Text(preset.label)
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? Color.softWhite : Color.dimText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 自定义图片行（仅 image 档展开）：缩略图 + 从相册选择/更换 + 清除。
    /// 选图经 CustomBackground 压缩存沙盒并采样亮度，存完 bump 版本号让
    /// AppBackground 立即换图；清除图片同时切回纯色档（Lu 定：清除即回纯色）。
    private var bgImageRow: some View {
        HStack(spacing: 12) {
            Group {
                if let img = bgPreview {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color.softWhite.opacity(0.08)
                        Image(systemName: "photo")
                            .font(.system(size: 16, weight: .light))
                            .foregroundStyle(Color.dimText)
                    }
                }
            }
            .frame(width: 54, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 7) {
                PhotosPicker(selection: $bgPickerItem, matching: .images,
                             photoLibrary: .shared()) {
                    Text(bgPreview == nil ? "从相册选择" : "更换图片")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.softWhite)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.softWhite.opacity(0.10)))
                }
                if bgPreview != nil {
                    Button {
                        CustomBackground.clear()
                        bgImageSource = "custom"
                        bgPreview = nil
                        bgImageVersion += 1
                        stageTheme = StageTheme.flat.rawValue
                    } label: {
                        Text("清除图片")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.dimText)
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            Spacer()
        }
        .padding(.vertical, 10)
        .onChange(of: bgPickerItem) { _, item in
            guard let item else { return }
            Task {
                defer { bgPickerItem = nil }
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let img = UIImage(data: data),
                      CustomBackground.save(img) else { return }
                bgImageSource = "custom"
                bgPreview = CustomBackground.currentImage()
                bgImageVersion += 1
            }
        }
    }

    /// 主题选项行：名称 + 一行说明，选中时右侧 mint 对勾圆（与背景色卡自定义行的
    /// 选中标记同一语言）；整行可点、统一按压反馈
    private func stageRow(_ theme: StageTheme) -> some View {
        let selected = stageTheme == theme.rawValue
        return Button {
            stageTheme = theme.rawValue
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(theme.label)
                        .font(.system(size: 15))
                        .foregroundStyle(Color.softWhite)
                    Text(theme.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dimText)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.mint)
                }
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 蓝牙钥匙（探针入口：扫描车辆 BLE 模块，为蓝牙钥匙功能取证）

    private var bleCard: some View {
        Button { go(.ble) } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.softWhite.opacity(0.10))
                        .frame(width: 36, height: 36)
                    Image(systemName: "key.fill")
                        .font(.system(size: 15, weight: .light))
                        .foregroundStyle(Color.titanium)
                }
                Text("蓝牙钥匙探针")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Text("扫描车辆蓝牙")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 高德地图 Key（行程起终点 / 车辆位置的地名解析；只存本机，可覆盖内置 key）

    private var amapCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("API Key")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                TextField("粘贴你的高德 Key", text: $amapKey)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Color.softWhite)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .frame(maxWidth: 200)
            }
            Text("把行程起终点、车辆位置的坐标解析成地名用；只存这台手机，不上传。不填则不解析地名（地图和轨迹不受影响）")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
    }

    // MARK: 账号（「我的」入口：账号信息与退出登录在那页）

    private var profileCard: some View {
        Button { go(.profile) } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.softWhite.opacity(0.10))
                        .frame(width: 36, height: 36)
                    Image(systemName: "person.fill")
                        .font(.system(size: 15, weight: .light))
                        .foregroundStyle(Color.titanium)
                }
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
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }
}
