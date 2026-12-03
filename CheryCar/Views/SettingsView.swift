import SwiftUI
import UIKit
import UserNotifications

/// 设置页（Lu v43 建页 / v44 加车控密码预存 / v45 美化）。
/// v70：车漆与模型大小收进「车模设置」组，新增内饰/氛围灯/玻璃膜/轮毂/卡钳。
/// v71：演示控制从设置页拆走——外观归设置页，演示改成首页隐藏模式（双指双击车模进入）。
/// v89 收纳式改版（Lu 定）：每项平时只显示一个按钮（项名 + 当前值摘要），
/// 点按才弹 sheet 进行设置；「车模设置」六项（模型大小 / 车身颜色 /
/// 内饰颜色 / 氛围灯颜色 / 轮毂颜色 / 卡钳颜色）做成一行三个的按钮网格；
/// 玻璃膜深浅整项删除（玻璃不透明度固定 0.92）；个人中心
/// （v149 前叫「账号」）本来就是跳转页，保持整行按钮跳转。与「我的」
/// 页共用同一套 AppStorage，实时同步。
/// v157：车型选择（v153 手动强制/自动识别）整项删除——只留艾瑞泽8
/// 一个模型；原车型 sheet 里的模型缓存管理与素材授权入口改由列表
/// 里独立的「模型缓存」行进入。蓝牙钥匙入口与探针页一并移除。
/// v138：「卡钳颜色」入口删除（app.caliperColor 已存值与上色代码保留、
/// 继续生效，只删入口），原位换「灯光设置」——不是 sheet，点按直接循环
/// 首页外观光照的灯数量（1–5 盏，存 app.lightCount，默认 3）。
struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    /// v154：车模下载/缓存状态（车型页的缓存管理行与姿态页下载提示订阅它）
    @ObservedObject private var modelStore = ModelStore.shared
    let go: (ShellPage) -> Void
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.graphite.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    @AppStorage("app.paintChoice") private var paintChoice = PaintChoice.silver.rawValue
    @AppStorage("app.plateNumber") private var plateNumber = ""
    @AppStorage("app.modelScale") private var modelScale = 1.25
    @AppStorage("app.interiorTint") private var interiorTint = InteriorTint.original.rawValue
    @AppStorage("app.ambientColor") private var ambientColor = AmbientColor.off.rawValue
    @AppStorage("app.rimColor") private var rimColor = RimColor.silver.rawValue
    @AppStorage("app.caliperColor") private var caliperColor = CaliperColor.original.rawValue
    /// 灯光设置（v138）：首页外观光照的灯数量 1/2/3（点按循环，默认 2 =
    /// 现状）；CarShowcase 同键订阅、即时生效。注：app.caliperColor 入口
    /// 已删，但已存值保留、上色照旧（本属性留作存储声明，不再有 UI 写它）
    @AppStorage("app.lightCount") private var lightCount = 3
    @AppStorage("app.amapKey") private var amapKey = ""
    /// 自定义车名（v118）：非空时全 App 显示它（解析出口 CarNameDisplay）
    @AppStorage("app.customCarName") private var customCarName = ""
    /// 控制确认（v118，默认关）：开时 App 内离散命令先弹确认再执行；
    /// AppStore 的 request* 入口直接读此键，扩展内执行不受影响
    @AppStorage("app.controlConfirm") private var controlConfirm = false
    /// 车控验证方式（v171）：pin = 控制密码（旧行为）/ face = 面容 ID
    @AppStorage("app.verifyMethod") private var verifyMethod = "pin"
    @State private var customColor: Color = Color(uiColor: UIColor(hexString: "#8FB8DD") ?? .white)
    @State private var pinInput = ""
    @State private var pinSaved = false
    @State private var pinNote: String?
    /// 点选面容模式的即时验证未通过原因（v187）：就地显示在
    /// 验证方式卡下，模式不切换；通过或切回密码时清空
    @State private var faceCheckNote: String?
    @State private var activeSheet: SheetKind?
    /// v111 通知设置：「执行结果通知」开关（存 App Group，扩展侧发通知前读；
    /// 缺省 = 开）与系统授权状态（进页 / 开 sheet 时刷新）
    @State private var notifyEnabled = true
    /// v137 小组件按钮：选定动作 ID 序（存 App Group，进页时读回；
    /// 每次增删/排序立刻落盘 + 重载组件时间线）
    @State private var widgetButtonIDs: [String] = WidgetButtonsConfig.defaultIDs
    /// v140 组件数据：选定数据 ID 序（存 App Group，进页时读回；
    /// 与小组件按钮同一套多选 + 拖动排序、立刻落盘生效）
    @State private var widgetDataIDs: [String] = WidgetDataConfig.defaultIDs
    /// v140 车模姿态：组件车图的方位 / 俯仰增量（存本机，与
    /// CarShowcase 的 @AppStorage 同键；默认 (0, 0) = 出厂取景）。
    /// 姿态卡里拖动先改草稿值（预览实时跟随），松手才写这两个
    /// 存储值——CarShowcase 收到变化才重渲组件车图，不逐帧重渲
    @AppStorage("app.widgetPoseYaw") private var poseYaw = 0.0
    @AppStorage("app.widgetPosePitch") private var posePitch = 0.0
    /// v175 展示车型手动覆盖："" = 自动识别 / "arrizo8" /
    /// "arrizo8pro" / "tiggo8pro"（v177 追加瑞虎8 PRO；
    /// UserDefaults 键 app.displayModelOverride，
    /// CarModelKind.displayKind 读取；只换展示模型，不影响车控）
    @AppStorage("app.displayModelOverride") private var displayModelOverride = ""
    @State private var poseDraftYaw = 0.0
    @State private var poseDraftPitch = 0.0
    @State private var poseDragStart: (yaw: Double, pitch: Double)?
    /// v141 姿态成品图：松手直渲出的那张（与组件上同一张 PNG），
    /// 非拖动期间卡内展示它而非实时预览——所见即所得；进卡时先读
    /// App Group 里现成的 widget-car.png 顶上
    @State private var poseProduct: UIImage?
    /// v141：拖动中切回实时预览，松手直渲完成后切回成品图
    @State private var poseDragging = false
    @State private var authStatus: UNAuthorizationStatus = .notDetermined
    /// v181 车模诊断导出：生成中 / 待分享文件 / 失败提示
    @State private var diagExporting = false
    @State private var diagShareItem: ModelDiagnostics.ShareItem?
    @State private var diagError: String?
    @State private var diagErrorPresented = false

    /// 结果通知开关的 App Group 落点（与扩展 ControlClient 同组同键）
    private static let notifyGroupID = "group.8c6ed0795f944b89.5"
    private static let notifyEnabledKey = "notify.enabled.v1"

    /// 弹出设置的项（个人中心是跳转页，不在此列）
    private enum SheetKind: String, Identifiable {
        case modelScale, paint, interior, ambient, rim
        case plate, pin, verifyMethod, background, amap, notify, carName, shortcuts, widgetButtons
        case widgetData, carPose, modelCache, license, experiments
        var id: String { rawValue }
        var title: String {
            switch self {
            case .modelScale: return "模型大小"
            case .paint: return "车身颜色"
            case .interior: return "内饰颜色"
            case .ambient: return "氛围灯颜色"
            case .rim: return "轮毂颜色"
            case .plate: return "车牌号码"
            case .pin: return "车控密码"
            case .verifyMethod: return "验证方式"
            case .background: return "App 背景色"
            case .amap: return "高德地图"
            case .notify: return "通知"
            case .carName: return "自定义车名"
            case .shortcuts: return "快捷指令"
            case .widgetButtons: return "小组件按钮"
            case .widgetData: return "组件数据"
            case .carPose: return "车模姿态"
            case .modelCache: return "模型缓存"
            case .license: return "素材授权"
            case .experiments: return "实验功能"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // v149：个人中心入口置顶为设置页第一项（原在列表
                // 末尾的「账号」行，Lu 改名「个人中心」并要求置顶）
                navRow(title: "个人中心", value: "车辆 · 账号 · 关于") { go(.profile) }
                    .entrance(0)
                modelSection
                    .entrance(1)
                VStack(spacing: 10) {
                    menuRow("车牌号码", value: plateNumber.isEmpty ? "账号车牌" : plateNumber) {
                        activeSheet = .plate
                    }
                    menuRow("自定义车名", value: customCarName.isEmpty ? "使用车辆车名" : customCarName) {
                        activeSheet = .carName
                    }
                    menuRow("车控密码", value: pinSaved ? "已保存" : "未保存") {
                        activeSheet = .pin
                    }
                    menuRow("验证方式", value: verifyMethod == "face" ? "面容 ID" : "控制密码") {
                        activeSheet = .verifyMethod
                    }
                    menuRow("App 背景色", value: (BgChoice(rawValue: bgChoice) ?? .graphite).label) {
                        activeSheet = .background
                    }
                    menuRow("高德地图", value: amapKey.isEmpty ? "未填写" : "已填写") {
                        activeSheet = .amap
                    }
                    menuRow("通知", value: notifySummary) {
                        activeSheet = .notify
                    }
                    toggleRow("控制确认", isOn: $controlConfirm)
                    menuRow("快捷指令", value: "22 个动作") {
                        activeSheet = .shortcuts
                    }
                    menuRow("小组件按钮", value: "\(widgetButtonIDs.count) 个") {
                        activeSheet = .widgetButtons
                    }
                    menuRow("组件数据", value: "\(widgetDataIDs.count) 项") {
                        activeSheet = .widgetData
                    }
                    menuRow("车模姿态", value: poseSummary) {
                        activeSheet = .carPose
                    }
                    menuRow("模型缓存", value: modelCacheSummary) {
                        activeSheet = .modelCache
                    }
                    // v191 实验功能区（协议全换第三步）：他的
                    // Lion 长尾目录，仅 Lion 通道车辆显示入口
                    if store.isASC {
                        menuRow("实验功能", value: "长尾目录 · 待实车验证") {
                            activeSheet = .experiments
                        }
                    }
                    permissionRow
                }
                .entrance(2)
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 14)
            .padding(.bottom, 34)
        }
        .onAppear {
            pinSaved = PinVault.load() != nil
            if let v = UserDefaults(suiteName: Self.notifyGroupID)?
                .object(forKey: Self.notifyEnabledKey) as? Bool {
                notifyEnabled = v
            } else if let s = SharedKeychain.load(account: SharedKeychain.notifyAccount) {
                // v160 兜底：组读不到时看钥匙串副本（"1" 开 / "0" 关）
                notifyEnabled = (s == "1")
            }
            widgetButtonIDs = WidgetButtonsConfig.load()
            widgetDataIDs = WidgetDataConfig.load()
            Task { await refreshAuthStatus() }
        }
        .sheet(item: $activeSheet) { kind in
            sheetContent(kind)
        }
        .sheet(item: $diagShareItem) { item in
            ModelShareSheet(urls: item.urls)
        }
        .alert("导出失败", isPresented: $diagErrorPresented) {
            Button("好", role: .cancel) {}
        } message: {
            Text(diagError ?? "")
        }
    }

    // MARK: 车模设置（六个按钮，一行三个）

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("车模设置")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.dimText)
                .tracking(1.2)
                .padding(.leading, 4)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                menuButton("模型大小", value: "\(Int((modelScale * 100).rounded()))%") {
                    activeSheet = .modelScale
                }
                menuButton("车身颜色", value: (PaintChoice(rawValue: paintChoice) ?? .silver).label) {
                    activeSheet = .paint
                }
                menuButton("内饰颜色", value: (InteriorTint(rawValue: interiorTint) ?? .original).label) {
                    activeSheet = .interior
                }
                menuButton("氛围灯颜色", value: (AmbientColor(rawValue: ambientColor) ?? .off).label) {
                    activeSheet = .ambient
                }
                menuButton("轮毂颜色", value: (RimColor(rawValue: rimColor) ?? .silver).label) {
                    activeSheet = .rim
                }
                // v138：原「卡钳颜色」位改「灯光设置」——不弹 sheet，点按
                // 直接循环灯数量（v164 扩到 5 盏：1 仅环境光 → 2 加主方向
                // 光 → 3 再加顶部聚光 → 4 加辅光 → 5 加轮廓光 → 回 1），
                // 摘要即当前盏数；卡钳已存颜色继续生效
                menuButton("灯光设置", value: "\(lightCount) 盏") {
                    lightCount = lightCount % 5 + 1
                }
            }
        }
    }

    // MARK: 模型缓存（v175：双车型——艾瑞泽8 + 艾瑞泽8 PRO）

    /// 展示车型切换 + 模型缓存管理（双车型各一行：状态 / 下载 /
    /// 清除）+ 素材授权入口。模型文件不占安装包，首次展示时
    /// 联网下载到本机缓存，之后离线可用
    private var modelCacheCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            // v175：展示车型手动切换——自动 = 按登录车辆识别；
            // 手动指定只换首页 / 组件的展示模型，车控仍是账号
            // 绑定的车（展示与控制分离，Lu 用它在自己车上切
            // PRO 模型测试）
            VStack(alignment: .leading, spacing: 6) {
                Text("展示车型")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.softWhite)
                Picker("展示车型", selection: $displayModelOverride) {
                    Text("自动").tag("")
                    Text("艾瑞泽8").tag("arrizo8")
                    Text("艾瑞泽8 PRO").tag("arrizo8pro")
                    Text("瑞虎8 PRO").tag("tiggo8pro")
                }
                .pickerStyle(.segmented)
                Text("自动按车辆识别，也可手动指定；只换展示模型，不影响车控。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
            }
            .padding(.vertical, 6)
            modelCacheRow(.arrizo8)
            modelCacheRow(.arrizo8pro)
            modelCacheRow(.tiggo8pro)
            Text("模型文件不占安装包，首次展示时联网下载到本机缓存，之后离线可用。")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
                .padding(.top, 4)
            // v181 车模诊断导出：车模显示问题（玻璃不透、零件
            // 发白之类）排查用——把每个已下载车模按首页同管线
            // 离屏重建，逐零件的分类与材质参数导出成 txt
            Button {
                startModelDiagnosticExport()
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("导出车模诊断")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color.softWhite)
                        Text("排查车模显示问题用：导出各零件的分类与材质参数文件，导出后请把文件发回。")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.dimText)
                    }
                    Spacer()
                    if diagExporting {
                        ProgressView()
                            .tint(Color.dimText)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.dimText)
                    }
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(diagExporting)
            // 素材授权入口（CC BY 4.0 署名页）
            Button {
                activeSheet = .license
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("素材授权")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color.softWhite)
                        Text("车模来源与 CC BY 4.0 授权说明")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.dimText)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.dimText)
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
        }
    }

    /// v154：单车型缓存行——状态文案（已下载大小 / 下载中百分比 /
    /// 未下载 / 失败原因）+ 对应动作（清除 / 下载 / 重试）
    private func modelCacheRow(_ kind: CarModelKind) -> some View {
        let phase = modelStore.phase(for: kind)
        let sizeText = ByteCountFormatter.string(
            fromByteCount: Int64(kind.expectedBytes), countStyle: .file)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.displayName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.softWhite)
                    Text(cacheStatusText(phase, sizeText: sizeText))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dimText)
                        .lineLimit(2)
                }
                Spacer()
                switch phase {
                case .ready:
                    cacheActionButton("清除") { modelStore.clearCache(kind) }
                case .missing:
                    cacheActionButton("下载") { modelStore.startDownload(kind) }
                case .failed:
                    cacheActionButton("重试") { modelStore.startDownload(kind) }
                case .downloading:
                    ProgressView()
                        .tint(Color.dimText)
                }
            }
            if case .downloading(let p) = phase {
                ProgressView(value: p)
                    .progressViewStyle(.linear)
                    .tint(Color.mint)
            }
        }
        .padding(.vertical, 6)
    }

    private func cacheStatusText(_ phase: ModelStore.Phase, sizeText: String) -> String {
        switch phase {
        case .ready: return "已下载 · \(sizeText)"
        case .downloading(let p): return "下载中 \(Int((p * 100).rounded()))%"
        case .missing: return "未下载（约 \(sizeText)）"
        case .failed(let msg): return "下载失败：\(msg)"
        }
    }

    /// 缓存行的小胶囊按钮（与姿态卡「恢复默认」同款）
    private func cacheActionButton(_ title: String,
                                   action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.softWhite)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.softWhite.opacity(0.12)))
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// v181 车模诊断导出启动：外观参数与首页同源（同一批
    /// @AppStorage 设置），后台生成、完成回主线程弹分享面板；
    /// 失败原因直接弹给用户，不静默
    private func startModelDiagnosticExport() {
        diagExporting = true
        let paint = (PaintChoice(rawValue: paintChoice) ?? .silver).uiColor
        let appearance = ModelAppearance(
            interior: InteriorTint(rawValue: interiorTint) ?? .original,
            ambient: AmbientColor(rawValue: ambientColor) ?? .off,
            rim: RimColor(rawValue: rimColor) ?? .silver,
            caliper: CaliperColor(rawValue: caliperColor) ?? .original)
        ModelDiagnostics.export(paint: paint, appearance: appearance) { result in
            diagExporting = false
            switch result {
            case .success(let urls):
                diagShareItem = ModelDiagnostics.ShareItem(urls: urls)
            case .failure(let err):
                diagError = err.message
                diagErrorPresented = true
            }
        }
    }

    // MARK: 素材授权（v154：CC BY 4.0 署名页）

    /// 署名页：双车型各一节——艾瑞泽8 列全作品名、作者、
    /// Sketchfab 原页、许可证与改动说明，链接可点；艾瑞泽8
    /// PRO 是奇瑞官方车模，列来源与改动说明。文案保持设置页
    /// 的平实口吻
    private var licenseCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("App 里的 3D 车模：艾瑞泽8 来自 Sketchfab 作者 GARAGISTA 的作品，按 CC BY 4.0 授权使用；艾瑞泽8 PRO 为奇瑞官方车模；瑞虎8 PRO 为 3D66 购置模型。出处和改动说明都列在这里。")
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
            modelLicenseSection(.arrizo8)
            modelLicenseSection(.arrizo8pro)
            modelLicenseSection(.tiggo8pro)
        }
    }

    private func modelLicenseSection(_ kind: CarModelKind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(kind.workName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            if kind == .arrizo8 {
                licenseLine(label: "作者", value: "GARAGISTA")
                HStack(spacing: 6) {
                    Text("来源")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .frame(width: 52, alignment: .leading)
                    Link("Sketchfab 原作品页", destination: kind.sourcePageURL)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.mint)
                }
                HStack(spacing: 6) {
                    Text("许可证")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .frame(width: 52, alignment: .leading)
                    Link("Creative Commons Attribution 4.0",
                         destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.mint)
                }
            } else {
                licenseLine(label: "来源", value: kind.attributionLine)
            }
            licenseLine(label: "改动", value: kind.modificationNote)
        }
    }

    private func licenseLine(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(Color.softWhite)
        }
    }

    /// 网格小按钮：项名 + 当前值摘要，点按弹出该项设置
    private func menuButton(_ title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 整行菜单按钮：项名 + 当前值摘要 + 箭头，点按弹出该项设置
    private func menuRow(_ title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Text(value)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 整行跳转按钮（个人中心：目标是页面而非弹窗，保持跳转）。
    /// v118：去掉这两项原有的图标——其他设置项都没有图标，整页统一无图标
    private func navRow(title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Text(value)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 功能权限状态行（v186）：按车能力集的拉取状态摆在
    /// 明面上——已获取 N 项 / 获取失败 / 未获取，下面一行
    /// 是最近一次拉取的脱敏摘要（通道 / 结果码 / 条目数），
    /// 右侧「重新获取」绕过节流强制重拉。v185 拉不到表时
    /// 静默失败、按钮全藏却无从定位，补此行防再盲猜
    private var permissionRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("功能权限")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Text(store.capFetchSummary.isEmpty
                     ? "本车功能按钮按服务端权限表显示"
                     : store.capFetchSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                    .lineLimit(2)
            }
            Spacer()
            Text(store.permissionStatusText)
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
                .lineLimit(1)
            if store.capFetchState == .fetching {
                ProgressView()
                    .tint(Color.dimText)
            } else {
                Button("重新获取") { store.retryCapabilities() }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.mint)
                    .buttonStyle(PressableButtonStyle())
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }

    /// 整行开关（v118 控制确认）：与 menuRow 同容器样式，右侧换成开关
    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(Color.softWhite)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(Color.mint)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }

    // MARK: 弹出设置（标题栏 + 完成；内容沿用各设置项原有控件与口径）

    @ViewBuilder
    private func sheetContent(_ kind: SheetKind) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(kind.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Button("完成") { activeSheet = nil }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .buttonStyle(PressableButtonStyle())
            }
            switch kind {
            case .modelScale: modelScaleCard
            case .paint: paintCard
            case .interior: interiorCard
            case .ambient: ambientCard
            case .rim: rimCard
            case .plate: plateCard
            case .pin: pinCard
            case .verifyMethod: verifyMethodCard
            case .background: bgCard
            case .amap: amapCard
            case .notify: notifyCard
            case .carName: carNameCard
            case .shortcuts: shortcutsCard
            case .widgetButtons: widgetButtonsCard
            case .widgetData: widgetDataCard
            case .carPose: carPoseCard
            case .modelCache: modelCacheCard
            case .license: licenseCard
            case .experiments: ExperimentView()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.pagePad)
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppBackground())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: 小组件按钮（v137：多选 + 拖动排序，存 App Group 立刻生效）

    /// 已选区（按渲染序，排序走行右「≡」拖动柄——v140 改整行跟手
    /// 拖拽，见 DragReorderList；行身不是按钮、点按不误触；取消选择
    /// 走下方全部动作区）+ 全部动作池（点按切换选/不选）；每次增删/
    /// 排序立刻落盘 App Group 并重载组件时间线，不用等。截断口径在卡尾注明
    private var widgetButtonsCard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("已选按钮 · 按住 ≡ 拖动整行排序")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.2)
                if widgetButtonIDs.isEmpty {
                    Text("未选择任何按钮，组件上不显示按钮行")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dimText)
                        .padding(.vertical, 6)
                } else {
                    DragReorderList(ids: $widgetButtonIDs, nameIcon: { id in
                        WidgetButtonsConfig.item(id).map { ($0.name, $0.icon) }
                    }, onCommit: { WidgetButtonsConfig.save(widgetButtonIDs) })
                }
                Text("全部动作")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.2)
                // v185：可选池按本车能力集过滤——权限表不支持的
                // 按钮不列（已选但不支持的不在此列、组件渲染时
                // 也会被剔除，存储的选择不动，换回支持的车 /
                // 能力恢复后原样回来）；无权限表时池为空
                // （fail-closed），下方给一行说明免得看着像坏了
                if store.capabilitySet == nil {
                    Text("未获取到本车功能权限，暂无可选按钮（联网后自动刷新）")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dimText)
                        .padding(.vertical, 6)
                }
                VStack(spacing: 8) {
                    ForEach(WidgetButtonsConfig.pool.filter {
                        WidgetButtonsConfig.isSupported($0.id, caps: store.capabilitySet)
                    }) { item in
                        widgetButtonRow(item, selected: widgetButtonIDs.contains(item.id))
                    }
                }
                Text("中号组件显示前 4 个、大号前 12 个（每排 4 个、最多 3 排）、小号前 2 个（带文字按钮），超出的按顺序截断。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.dimText)
            }
        }
    }

    private func widgetButtonRow(_ item: WidgetButtonsConfig.Item, selected: Bool) -> some View {
        Button {
            toggleWidgetButton(item.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon)
                    .font(.system(size: 15, weight: .light))
                    .frame(width: 24)
                Text(item.name)
                    .font(.system(size: 14.5))
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 17))
                    .foregroundStyle(selected ? Color.mint : Color.dimText)
            }
            .foregroundStyle(Color.softWhite)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.softWhite.opacity(selected ? 0.10 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func toggleWidgetButton(_ id: String) {
        if let idx = widgetButtonIDs.firstIndex(of: id) {
            widgetButtonIDs.remove(at: idx)
        } else {
            widgetButtonIDs.append(id)
        }
        WidgetButtonsConfig.save(widgetButtonIDs)
    }

    // MARK: 组件数据（v140：多选 + 拖动排序，与小组件按钮同机制同交互）

    /// 已选区（整行跟手拖拽，DragReorderList）+ 全部数据池（点按
    /// 切换）；每次增删/排序立刻落盘 App Group 并重载组件时间线。
    /// 数据池只含快照已有字段，不造数。截断与让位口径在卡尾注明
    private var widgetDataCard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("已选数据 · 按住 ≡ 拖动整行排序")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.2)
                if widgetDataIDs.isEmpty {
                    Text("未选择任何数据，组件上不显示数据区")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dimText)
                        .padding(.vertical, 6)
                } else {
                    DragReorderList(ids: $widgetDataIDs, nameIcon: { id in
                        WidgetDataConfig.item(id).map { ($0.name, $0.icon) }
                    }, onCommit: { WidgetDataConfig.save(widgetDataIDs) })
                }
                Text("全部数据")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dimText)
                    .tracking(1.2)
                VStack(spacing: 8) {
                    ForEach(WidgetDataConfig.pool) { item in
                        widgetDataRow(item, selected: widgetDataIDs.contains(item.id))
                    }
                }
                Text("小号组件显示前 4 项、中号与大号前 6 项，超出的按顺序截断。车门状态选入数据区后，组件顶部的锁车徽章与状态徽标自动让位，不重复显示。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.dimText)
            }
        }
    }

    private func widgetDataRow(_ item: WidgetDataConfig.Item, selected: Bool) -> some View {
        Button {
            toggleWidgetData(item.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon)
                    .font(.system(size: 15, weight: .light))
                    .frame(width: 24)
                Text(item.name)
                    .font(.system(size: 14.5))
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 17))
                    .foregroundStyle(selected ? Color.mint : Color.dimText)
            }
            .foregroundStyle(Color.softWhite)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.softWhite.opacity(selected ? 0.10 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func toggleWidgetData(_ id: String) {
        if let idx = widgetDataIDs.firstIndex(of: id) {
            widgetDataIDs.remove(at: idx)
        } else {
            widgetDataIDs.append(id)
        }
        WidgetDataConfig.save(widgetDataIDs)
    }

    // MARK: 车模姿态（v140：拖定组件车图的渲染角度）

    /// 姿态预览（与组件车图共用 WidgetCarRender 管线，所见即所得）
    /// + 拖动手势：横拖转方位（全周）、纵拖调俯仰（增量钳 −12…30）。
    /// 拖动中只改草稿值驱动实时预览，松手写 @AppStorage 并立刻直渲
    /// 一次组件车图（renderPoseProduct，不依赖首页更新周期），
    /// 成品图回填卡内展示；首页 SceneCarView 的去重重渲链保留为兜底
    /// v154：姿态预览针对当前展示车型（与首页同口径，未下载先走下载）
    /// v175：车型改按会话识别 + 手动覆盖（displayKind），不再写死
    private var poseKind: CarModelKind {
        CarModelKind.displayKind(carName: store.session?.carName ?? "",
                                 modelLine: store.session?.modelLine ?? "")
    }

    private var carPoseCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let url = poseKind.modelURL() {
                // v141：显示框宽高比钉成渲染画布的 1.6（旧版固定高
                // 190、整卡宽 ≈1.88，取景与成品图天然不一致）；非拖动
                // 期间展示直渲成品图（与组件上同一张），拖动中切实时
                // 预览——预览里是什么样，组件上就是什么样
                ZStack {
                    if let img = poseProduct, !poseDragging {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                    } else {
                        WidgetCarPosePreview(
                            modelURL: url,
                            paint: (PaintChoice(rawValue: paintChoice) ?? .silver).uiColor,
                            plate: posePlate,
                            appearance: poseAppearance,
                            lightCount: lightCount,
                            state: CarModelState.real(from: store),
                            yawDeg: poseDraftYaw,
                            pitchDeg: poseDraftPitch)
                    }
                }
                .aspectRatio(960.0 / 600.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .gesture(poseDragGesture)
                Text("拖动车模选角度：左右拖转一圈、上下拖调俯仰。松手即保存，桌面小组件上的车图随之换成这个姿态；首页车模不受影响。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                HStack {
                    Text("方位 \(Int(poseDraftYaw.rounded()))° · 俯仰 \(Int(poseDraftPitch.rounded()))°")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                    Spacer()
                    Button("恢复默认") {
                        poseDraftYaw = 0
                        poseDraftPitch = 0
                        poseYaw = 0
                        posePitch = 0
                        renderPoseProduct(yaw: 0, pitch: 0)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                    .buttonStyle(PressableButtonStyle())
                }
            } else {
                poseDownloadPrompt
            }
        }
        .onAppear {
            poseDraftYaw = poseYaw
            poseDraftPitch = posePitch
            // 进卡先把组件上现用的那张图顶进卡里（与当前已存姿态对应）
            if poseProduct == nil,
               let dir = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: WidgetBridge.groupID),
               let img = UIImage(contentsOfFile: dir
                .appendingPathComponent("widget-car.png").path) {
                poseProduct = img
            }
        }
    }

    /// v154：姿态卡的下载提示（模型未就绪时）：自动开下、
    /// 显示进度 / 失败重试，就绪后卡片自动切回姿态预览
    private var poseDownloadPrompt: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(poseKind.displayName) 的模型还没下载好，下载完就能调姿态。")
                .font(.system(size: 13))
                .foregroundStyle(Color.dimText)
            switch modelStore.phase(for: poseKind) {
            case .downloading(let p):
                ProgressView(value: p)
                    .progressViewStyle(.linear)
                    .tint(Color.mint)
                Text("下载中 \(Int((p * 100).rounded()))%")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
            case .failed(let msg):
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                cacheActionButton("重试") { modelStore.startDownload(poseKind) }
            default:
                ProgressView()
                    .tint(Color.dimText)
            }
        }
        .onAppear { ModelStore.shared.ensure(poseKind) }
    }

    /// 预览车牌：与首页 CarShowcase.effectivePlate 同口径（自设优先）
    private var posePlate: String {
        plateNumber.isEmpty ? (store.session?.plate ?? "苏U·5WX81") : plateNumber
    }

    /// 预览外观参数组：与首页 CarShowcase.appearance 同口径
    private var poseAppearance: ModelAppearance {
        ModelAppearance(
            interior: InteriorTint(rawValue: interiorTint) ?? .original,
            ambient: AmbientColor(rawValue: ambientColor) ?? .off,
            rim: RimColor(rawValue: rimColor) ?? .silver,
            caliper: CaliperColor(rawValue: caliperColor) ?? .original)
    }

    private var poseDragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                poseDragging = true
                if poseDragStart == nil {
                    poseDragStart = (yaw: poseDraftYaw, pitch: poseDraftPitch)
                }
                guard let start = poseDragStart else { return }
                var y = (start.yaw + Double(v.translation.width) * 0.45)
                    .truncatingRemainder(dividingBy: 360)
                if y < 0 { y += 360 }
                poseDraftYaw = y
                poseDraftPitch = min(max(start.pitch + Double(v.translation.height) * 0.22, -12), 30)
            }
            .onEnded { _ in
                poseDragStart = nil
                poseDragging = false
                poseYaw = poseDraftYaw
                posePitch = poseDraftPitch
                // v141：保存即直渲——不等首页 updateUIView 的更新周期，
                // 退回桌面时组件图已是新姿态（旧链路只靠首页重渲，
                // 设置 sheet 盖着首页时迟迟不触发，是「调了没换」的主因）
                renderPoseProduct(yaw: poseDraftYaw, pitch: poseDraftPitch)
            }
    }

    /// v141：按给定姿态在后台直渲组件车图（写 App Group + 重载
    /// 时间线在 WidgetCarRender.renderAndSave 内完成），完成后把
    /// 成品图回填卡内展示。渲染是重活（载模 + 两帧离屏），放
    /// 全局队列，不卡设置页的手势收尾
    private func renderPoseProduct(yaw: Double, pitch: Double) {
        // v154：只认当前展示车型（poseKind）自身缓存；未就绪直接跳过（组件保持旧图）
        guard let url = poseKind.modelURL() else { return }
        let paint = (PaintChoice(rawValue: paintChoice) ?? .silver).uiColor
        let plate = posePlate
        let appearance = poseAppearance
        let lights = lightCount
        // v142：直渲带上当前真实状态（主线程先打包，渲染在后台队列）
        let state = CarModelState.real(from: store)
        DispatchQueue.global(qos: .userInitiated).async {
            let img = WidgetCarRender.renderAndSave(
                modelURL: url, paint: paint, plate: plate,
                appearance: appearance, lightCount: lights,
                yawDeg: yaw, pitchDeg: pitch, state: state)
            if let img {
                DispatchQueue.main.async { poseProduct = img }
            }
        }
    }

    // MARK: 色圈（车漆与背景色共用）

    /// 选中时外加高亮环，对勾按色圈明暗取深/浅色保证看得清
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

    // MARK: 模型大小（首页 3D 模型默认缩放，只存本机；CarShowcase 读同一 AppStorage 实时生效）

    private var modelScaleCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("显示大小")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Text("\(Int((modelScale * 100).rounded()))%")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
            }
            Slider(value: $modelScale, in: 0.85...1.25, step: 0.05)
            Text("首页 3D 模型的显示大小，125% 为默认")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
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

    // MARK: 验证方式（v171：控制密码 / 面容 ID 二选一）

    private var verifyMethodCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            verifyOption(id: "pin", title: "控制密码",
                         desc: "需要验证时输入车控密码；已在「车控密码」中保存的，自动验证免输入",
                         disabled: false)
            // v187（Lu 定）：面容行不再按 Biometrics.available
            // 置灰禁用——点选那一刻就调起一次面容验证，通过
            // 才切换并落盘；不可用/未通过就地给原因（见
            // selectVerifyMethod），用户当场知道为什么，而不是
            // 选了个永远不触发的模式还蒙在鼓里
            verifyOption(id: "face", title: "面容 ID",
                         desc: "点选后先验证一次面容，通过才会切换；控制时先过面容，通过后用已保存的车控密码自动完成验证，面容失败可改输密码",
                         disabled: false)
            if let faceCheckNote {
                Text(faceCheckNote)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.redSoft)
            }
            if verifyMethod == "face", !pinSaved {
                Text("首次控制时需先输一次 PIN，之后即可用面容（输对后会自动保存，也可以先在「车控密码」里预存）。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
            }
            Text("小组件、控制中心与快捷指令在后台执行、无法弹面容，仍用已保存的密码自动验证，不受此设置影响。")
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
        }
    }

    /// 验证方式点选（v187）：切回控制密码直接切、不需要验证；
    /// 切到面容先即时验证一次——通过才把 verifyMethod 落盘
    /// 为 face，失败/取消/未录入/策略不可用都不切换，原因经
    /// faceCheckNote 就地显示。这次验证同时是配置自检：
    /// 面容策略在本机/本应用到底能不能评估，当场暴露
    private func selectVerifyMethod(_ id: String) {
        if id == "pin" {
            verifyMethod = "pin"
            faceCheckNote = nil
            return
        }
        guard verifyMethod != "face" else { return }
        Task {
            switch await Biometrics.checkForSelection(reason: "验证面容以启用面容 ID 验证方式") {
            case .passed:
                verifyMethod = "face"
                faceCheckNote = nil
            case .refused(let why):
                faceCheckNote = why
            }
        }
    }

    private func verifyOption(id: String, title: String, desc: String,
                              disabled: Bool) -> some View {
        let selected = verifyMethod == id
        return Button {
            if !disabled { selectVerifyMethod(id) }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.softWhite)
                    Text(desc)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.mint)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.tile))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selected ? Color.mint.opacity(0.55) : Color.hairline,
                              lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(PressableButtonStyle())
        .opacity(disabled ? 0.45 : 1)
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

    // MARK: 高德地图 Key（行程起终点 / 车辆位置的地名解析；只存本机）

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
            // v90：免费申请入口（点开跳 Safari 到高德开放平台创建 Key 页）
            Link(destination: URL(string: "https://console.amap.com/dev/key/app")!) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("免费申请 Key")
                        .font(.system(size: 13, weight: .medium))
                    Text("console.amap.com/dev/key/app")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dimText)
                }
            }
            .padding(.top, 4)
        }
    }

    /// 车模姿态条目摘要（v140）：出厂角度与已自定义两态
    private var poseSummary: String {
        (poseYaw == 0 && posePitch == 0) ? "默认角度" : "已自定义"
    }

    /// 模型缓存条目摘要（v175）：当前展示车型（poseKind =
    /// displayKind）模型缓存的当前状态
    private var modelCacheSummary: String {
        switch modelStore.phase(for: poseKind) {
        case .ready: return "已下载"
        case .downloading(let p): return "下载中 \(Int((p * 100).rounded()))%"
        case .missing: return "未下载"
        case .failed: return "下载失败"
        }
    }

    // MARK: 通知（v111：结果通知开关存 App Group，扩展发通知前读；系统权限只读展示）

    /// 条目摘要：「结果通知 开 / 系统 已允许」口径
    private var notifySummary: String {
        "\(notifyEnabled ? "结果通知 开" : "结果通知 关") / 系统 \(authStatusLabel)"
    }

    private var authStatusLabel: String {
        switch authStatus {
        case .authorized, .provisional, .ephemeral: return "已允许"
        case .denied: return "未允许"
        default: return "未询问"
        }
    }

    private func refreshAuthStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authStatus = settings.authorizationStatus
    }

    private var notifyCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("执行结果通知")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Toggle("", isOn: $notifyEnabled)
                    .labelsHidden()
                    .tint(Color.mint)
                    .onChange(of: notifyEnabled) { _, new in
                        UserDefaults(suiteName: Self.notifyGroupID)?
                            .set(new, forKey: Self.notifyEnabledKey)
                        // v160 双写：开关同步进钥匙串兜底，扩展读时
                        // 组优先、兜底次之（见 ControlClient.notify）
                        SharedKeychain.save(new ? "1" : "0",
                                            account: SharedKeychain.notifyAccount)
                    }
            }
            Text("在桌面小组件 / 控制中心点按钮执行后，发一条通知告知成功或失败原因；关掉则不再发（按钮执行本身不受影响）")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
            Divider().overlay(Color.hairline)
            HStack(spacing: 10) {
                Text("系统通知权限")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                Text(authStatusLabel)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.dimText)
                if authStatus == .denied {
                    Button("去设置开启") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                    .buttonStyle(PressableButtonStyle())
                } else if authStatus == .notDetermined {
                    Button("开启") {
                        Task {
                            await NotificationPermission.requestIfNeeded()
                            await refreshAuthStatus()
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                    .buttonStyle(PressableButtonStyle())
                }
            }
            Text("系统未允许时结果通知发不出来（iOS 规则）；从系统设置回来后本页会自动刷新状态")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
        .task { await refreshAuthStatus() }
    }

    // MARK: 自定义车名（v118：只存本机；留空 = 用车辆真实车名）

    private var carNameCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("显示车名")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.softWhite)
                Spacer()
                TextField(store.session?.carName ?? "艾瑞泽8高能版2.0T", text: $customCarName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .frame(maxWidth: 170)
            }
            Text("自定义后，首页、详情页与桌面小组件都显示这个名字；留空则恢复车辆真实车名（当前：\(store.session?.carName ?? "—")）")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
    }

    // MARK: 快捷指令（v118 清单 / v121 改纯展示横排模块）

    /// 快捷指令展示目录（v121 建 / v122 补至 16 个 / v123 补至
    /// 22 个）：与 CarIntents.swift 的 22 个 AppIntent 一一对应
    /// （名称/图标/短语以 CarIntents 为准，此处只作展示数据，
    /// 不执行任何动作）。带短语的 10 个是 AppShortcutsProvider
    /// 注册的短语；其余真指令 6 个（天窗 3 个 + 后备箱锁 +
    /// 主驾座椅加热开/关）受系统短语上限未占短语位，
    /// phrase = nil；v123 占位 6 个（尾门开/关、方向盘加热
    /// 开/关、一键升温开/关）pending = true，模块上以徽标
    /// 标待开放。phrase 仅作数据留档（v134 起模块不再
    /// 显示短语小字）。
    private struct ShortcutDisplayItem: Identifiable {
        let id: String
        let name: String
        let icon: String
        let phrase: String?
        var pending: Bool = false
    }

    private static let shortcutDisplayItems: [ShortcutDisplayItem] = [
        .init(id: "lock", name: "锁车", icon: "lock.fill", phrase: "用瑞云智行锁车"),
        .init(id: "unlock", name: "解锁", icon: "lock.open.fill", phrase: "用瑞云智行解锁"),
        .init(id: "start", name: "远程启动", icon: "power", phrase: "用瑞云智行启动车辆"),
        .init(id: "stop", name: "熄火", icon: "power", phrase: "用瑞云智行熄火"),
        .init(id: "find", name: "寻车", icon: "megaphone.fill", phrase: "用瑞云智行寻车"),
        .init(id: "vent", name: "车窗通风", icon: "wind", phrase: "用瑞云智行车窗通风"),
        .init(id: "closeWindows", name: "关闭车窗", icon: "rectangle.inset.filled", phrase: "用瑞云智行关闭车窗"),
        .init(id: "openWindows", name: "打开车窗", icon: "rectangle.inset.filled", phrase: "用瑞云智行打开车窗"),
        .init(id: "acOn", name: "开空调", icon: "snowflake", phrase: "用瑞云智行开空调"),
        .init(id: "acOff", name: "关空调", icon: "snowflake", phrase: "用瑞云智行关空调"),
        .init(id: "sunroofOpen", name: "打开天窗", icon: "sun.max.fill", phrase: nil),
        .init(id: "sunroofTilt", name: "天窗翘起", icon: "sun.max.fill", phrase: nil),
        .init(id: "sunroofClose", name: "关闭天窗", icon: "sun.max.fill", phrase: nil),
        .init(id: "trunk", name: "打开后备箱锁", icon: "car.rear.fill", phrase: nil),
        .init(id: "seatHeatOn", name: "打开主驾座椅加热", icon: "flame.fill", phrase: nil),
        .init(id: "seatHeatOff", name: "关闭主驾座椅加热", icon: "flame.fill", phrase: nil),
        .init(id: "tailgateOpen", name: "打开尾门", icon: "car.rear.fill", phrase: nil, pending: true),
        .init(id: "tailgateClose", name: "关闭尾门", icon: "car.rear.fill", phrase: nil, pending: true),
        .init(id: "wheelHeatOn", name: "打开方向盘加热", icon: "steeringwheel", phrase: nil, pending: true),
        .init(id: "wheelHeatOff", name: "关闭方向盘加热", icon: "steeringwheel", phrase: nil, pending: true),
        .init(id: "oneKeyWarmOn", name: "打开一键升温", icon: "thermometer.sun.fill", phrase: nil, pending: true),
        .init(id: "oneKeyWarmOff", name: "关闭一键升温", icon: "thermometer.sun.fill", phrase: nil, pending: true),
    ]

    /// 快捷指令卡（v121，Lu 定：语音用回原 App Intents 免跳转
    /// 通道，v120 的逐条添加语音通道整套撤销）：22 个
    /// 功能项横排模块一览，纯展示——无添加按钮、不弹
    /// sheet、不跳任何 App。其中 16 个是已接通的真动作；
    /// v123 占位 6 个标「待开放」，执行时只回未开放提示、
    /// 不发任何车辆命令。v134（Lu 07:44 定）：模块里的
    /// 短语小字整行移除、每行改 3 个、模块相应变大。
    private var shortcutsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("在快捷指令中选择 → 瑞云智行 → 对应的快捷指令，直接对 Siri 说出短语即可。")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                          spacing: 10) {
                    ForEach(Self.shortcutDisplayItems) { item in
                        shortcutModule(item)
                    }
                }
            }
        }
    }

    /// 一个功能模块（v134：一行 3 个，模块变大）：只留
    /// 图标 + 功能名——功能名下面的短语小字整行移除（Lu
    /// 07:44 定，含预置短语与「无预置短语」两类）。占位
    /// 动作的「待开放 · 参数待抓包」是状态标记、不是短语
    /// 小字，改为名称下方一枚琥珀色胶囊徽标呈现，且整体
    /// 略降强调（图标/名称降透明度）。样式与全页卡片同
    /// 语言（tile 底 + 发丝描边）
    private func shortcutModule(_ item: ShortcutDisplayItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                Circle()
                    .fill(Color.softWhite.opacity(0.10))
                    .frame(width: 36, height: 36)
                Image(systemName: item.icon)
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(Color.titanium)
            }
            .opacity(item.pending ? 0.55 : 1)
            Text(item.name)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.softWhite)
                .opacity(item.pending ? 0.65 : 1)
                .lineLimit(2)
            if item.pending {
                Text("待开放 · 参数待抓包")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.amberSoft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.amberSoft.opacity(0.14)))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hairline, lineWidth: 1))
    }
}

// MARK: - 已选区整行拖拽（v140，Lu 定：拖动排序时整行跟手）

/// 已选列表的整行跟手拖拽（「小组件按钮」「组件数据」两处共用）：
/// 行右「≡」柄长按 0.18 秒激活拖拽——被拖的**整行**浮起（底色
/// 加深 + 阴影 + 微放大 + zIndex 置顶），严格跟随手指纵向位移；
/// 手指跨过一行行距时数组即时重排、其余行带动画让位，拖行偏移
/// 按新旧序号差逐行补偿，行身始终贴在手指下不脱节；松手落位。
/// v139 的 .draggable 只把柄图标做拖影、落位才 swap 两项，
/// 不是整行跟手，本组件整套替换之。行高定值（44）+ 行距定值
/// （8）使行距步长确定，跨行判定不依赖运行时测量。
private struct DragReorderList: View {
    @Binding var ids: [String]
    /// ID →（名称, 图标）：两个配置池的行内容都只是图标 + 名称
    let nameIcon: (String) -> (name: String, icon: String)?
    /// 每次换位与落位后调用（父视图落盘 + 重载组件）
    let onCommit: () -> Void

    @State private var dragID: String?
    @State private var startIndex = 0
    @State private var translation: CGFloat = 0

    private let rowHeight: CGFloat = 44
    private let rowSpacing: CGFloat = 8
    private var stride: CGFloat { rowHeight + rowSpacing }

    var body: some View {
        VStack(spacing: rowSpacing) {
            ForEach(ids, id: \.self) { id in
                if let ni = nameIcon(id) {
                    row(id: id, name: ni.name, icon: ni.icon)
                }
            }
        }
    }

    private func row(id: String, name: String, icon: String) -> some View {
        let isDragging = dragID == id
        let idx = ids.firstIndex(of: id) ?? 0
        // 拖行偏移 = 手指位移 − 已跨行数 × 行距：数组重排后布局位置
        // 每跨一行跳一格，偏移同步补偿，行身不跳、不与手指脱节
        let yOff = isDragging ? translation - CGFloat(idx - startIndex) * stride : 0
        return HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .light))
                .frame(width: 24)
            Text(name)
                .font(.system(size: 14.5))
            Spacer()
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.dimText)
                .frame(width: 44, height: 30)
                .contentShape(Rectangle())
                .gesture(dragGesture(for: id))
        }
        .foregroundStyle(Color.softWhite)
        .padding(.horizontal, 12)
        .frame(height: rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.softWhite.opacity(isDragging ? 0.16 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.hairline, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .scaleEffect(isDragging ? 1.02 : 1)
        .shadow(color: .black.opacity(isDragging ? 0.35 : 0),
                radius: isDragging ? 10 : 0, y: isDragging ? 4 : 0)
        .offset(y: yOff)
        .zIndex(isDragging ? 1 : 0)
    }

    /// 长按激活 + 拖动（长按先行让外层 ScrollView 的滚动手势
    /// 让位）；跨行即重排（带动画让位）并回调落盘，落位再存一次
    private func dragGesture(for id: String) -> some Gesture {
        LongPressGesture(minimumDuration: 0.18)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .onChanged { value in
                switch value {
                case .first(true):
                    if dragID == nil {
                        dragID = id
                        startIndex = ids.firstIndex(of: id) ?? 0
                        translation = 0
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                case .second(true, let drag):
                    guard dragID == id, let drag else { return }
                    translation = drag.translation.height
                    let steps = Int((translation / stride).rounded())
                    let target = min(max(startIndex + steps, 0), ids.count - 1)
                    if let cur = ids.firstIndex(of: id), cur != target {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            ids.move(fromOffsets: IndexSet(integer: cur),
                                     toOffset: target > cur ? target + 1 : target)
                        }
                        onCommit()
                    }
                default:
                    break
                }
            }
            .onEnded { _ in
                guard dragID == id else { return }
                withAnimation(.easeInOut(duration: 0.18)) {
                    dragID = nil
                    translation = 0
                }
                onCommit()
            }
    }
}
