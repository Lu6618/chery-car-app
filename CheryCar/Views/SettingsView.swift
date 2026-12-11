import SwiftUI
import PhotosUI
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
/// 一个模型；原车型 sheet 里的模型缓存管理改由列表
/// 里独立的「模型缓存」行进入。蓝牙钥匙入口与探针页一并移除。
/// v203：素材授权页与全部署名展示按 Lu 要求整删。
/// v205：设置页按 Lu 参考图复刻——「车模设置」改顶部四格图标
/// 栏（模型大小 / 车身颜色 / 轮毂颜色 / 场景灯光，原「灯光设置」
/// 改名、由点按循环改开页选档）；其余项统一为左图标片长条行；
/// 车牌号码 / 车控密码 / 高德密钥三项改居中弹窗输入（原 sheet
/// 内行内输入框整删）；氛围灯颜色整项移除（Lu 定）。
/// v210：归类改版（Lu 定版结构）——个人中心置顶；车模设置扩
/// 五格（+ 车模转速四档）；新增「车辆设置」组（车牌号码 /
/// 自定义车名 / 验证方式）与「组件设置」组（组件按钮 /
/// 组件数据 / 组件车姿，后两项自小组件按钮 / 车模姿态改名）；
/// 其余通用行（通知 / 高德密钥 / 快捷指令 / 模型缓存 / 内饰
/// 颜色 / App 背景色 / 控制确认）续排在后、一项不丢。
/// v224：通用行里的「模型缓存」改名「模型选择」并移入车模
/// 设置组第一行（先选模型再调其余项）；本卡内容不变（展示
/// 车型选择器本就在卡首行，无第二入口）。原「车控
/// 密码」独立行删除，其管理已存 PIN 的能力并入验证方式：
/// 三模式（免密执行 / 密码验证 / 面容 ID），选免密/面容先录
/// PIN、选面容再当场过一次面容才落盘（v187 规则）。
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
    /// 车漆选择（v220 起分车型，CarPaintPalette）：当前生效车型
    /// 的选中色 id 镜像——真实存储在 app.paintChoice.<kind>，
    /// 本镜像只供本页色圈高亮与预览刷新，进页 / 切换展示车型
    /// 时从色表回填
    @State private var paintSelID = ""
    @AppStorage("app.plateNumber") private var plateNumber = ""
    @AppStorage("app.modelScale") private var modelScale = 1.25
    @AppStorage("app.interiorTint") private var interiorTint = InteriorTint.original.rawValue
    // v205：氛围灯颜色整项移除——app.ambientColor 不再订阅，
    // 外观参数恒 .off（见 poseAppearance）
    @AppStorage("app.rimColor") private var rimColor = RimColor.silver.rawValue
    @AppStorage("app.caliperColor") private var caliperColor = CaliperColor.original.rawValue
    /// 灯光设置（v138）：首页外观光照的灯数量 1/2/3（点按循环，默认 2 =
    /// 现状）；CarShowcase 同键订阅、即时生效。注：app.caliperColor 入口
    /// 已删，但已存值保留、上色照旧（本属性留作存储声明，不再有 UI 写它）
    @AppStorage("app.lightCount") private var lightCount = 3
    /// 展示车型手动覆盖（v199）：存 CarModelKind 的 rawValue，
    /// 空 = 按登录车辆自动识别；CarModelKind.displayKind 直接读
    /// 同一 UserDefaults 键，覆盖优先于自动识别（Lu 用它在自己
    /// 车上预览 PRO 模型；展示与控制分离，不影响车控）
    @AppStorage("app.displayModelOverride") private var displayModelOverride = ""
    @AppStorage("app.amapKey") private var amapKey = ""
    /// 彩云天气 Key（首页天气动画数据源）：与高德 Key 同口径，
    /// 只存本机、不内置默认值；不填则首页天气走免 Key 兜底接口
    @AppStorage("app.caiyunKey") private var caiyunKey = ""
    /// 首页天气总开关（默认开）：关时动画与胶囊都不显示、不拉
    /// 天气数据，首页与加天气前完全一致
    @AppStorage("app.weatherEnabled") private var weatherEnabled = true
    /// 首页天气动画开关（默认开）；关时只留天气胶囊
    @AppStorage("app.weatherAnimation") private var weatherAnimation = true
    /// 天气位置口径：关 = 手机定位（拒权回退车辆位置），开 = 恒用车辆位置
    @AppStorage("app.weatherUseCarLocation") private var weatherUseCarLocation = false
    /// 自定义车名（v118）：非空时全 App 显示它（解析出口 CarNameDisplay）
    @AppStorage("app.customCarName") private var customCarName = ""
    /// 控制确认（v118，默认关）：开时 App 内离散命令先弹确认再执行；
    /// AppStore 的 request* 入口直接读此键，扩展内执行不受影响
    @AppStorage("app.controlConfirm") private var controlConfirm = false
    /// 车控验证方式（v210 三模式）：free = 免密执行 / manual =
    /// 密码验证 / face = 面容 ID。v171 旧值 "pin" 在 onAppear
    /// 迁移为 "free"（旧行为即已存 PIN 静默 = 免密语义，见
    /// Store.swift 的 VerifyMode）；执行侧一律读 VerifyMode
    @AppStorage("app.verifyMethod") private var verifyMethod = "free"
    /// 车模转速（v210）：off / slow / medium / fast，默认
    /// medium = 现行 32 秒一圈；CarShowcase 同键订阅、即时生效
    @AppStorage("app.modelRotateSpeed") private var rotateSpeed = "medium"
    @State private var customColor: Color = Color(uiColor: UIColor(hexString: "#8FB8DD") ?? .white)
    @State private var pinSaved = false
    /// v210：面容切换失败/取消的原因（留在原模式时写在设置页
    /// 车辆设置组验证方式行下方，Lu 定版口径）
    @State private var verifyReason: String?
    /// v210：选免密/面容时还没存 PIN → 先走 PIN 弹窗录入，
    /// 存好后待切换到的模式（free 直接切换 / face 再过面容）
    @State private var pendingModeAfterPin: String?
    @State private var activeSheet: SheetKind?
    /// v205 弹窗输入（车牌号码 / 车控密码 / 高德密钥）：点行打开、
    /// 草稿先进 dialogText，保存才落盘、取消不改（替换原 sheet
    /// 卡里的行内输入框）
    @State private var inputDialog: InputDialogKind?
    @State private var dialogText = ""
    @State private var dialogError: String?
    /// v205 车模设置图标格的高亮格（最近打开过的那格，青色描边）
    @State private var selectedTile: SheetKind?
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
    @State private var poseDraftYaw = 0.0
    @State private var poseDraftPitch = 0.0
    @State private var poseDragStart: (yaw: Double, pitch: Double)?
    /// v141 姿态成品图：松手直渲出的那张（与组件上同一张 PNG），
    /// 非拖动期间卡内展示它而非实时预览——所见即所得；进卡时先读
    /// App Group 里现成的 的透明车图顶上
    @State private var poseProduct: UIImage?
    /// v141：拖动中切回实时预览，松手直渲完成后切回成品图
    @State private var poseDragging = false
    @State private var authStatus: UNAuthorizationStatus = .notDetermined

    /// 结果通知开关的 App Group 落点（与扩展 ControlClient 同组同键）
    private static let notifyGroupID = "group.8c6ed0795f944b89.5"
    private static let notifyEnabledKey = "notify.enabled.v1"

    /// 弹出设置的项（个人中心是跳转页，不在此列；车牌号码 /
    /// 车控密码 / 高德密钥 v205 起走 InputDialogKind 弹窗，不在此列）
    private enum SheetKind: String, Identifiable {
        case modelScale, paint, interior, sceneLights, rotateSpeed
        case verifyMethod, background, notify, carName, shortcuts, widgetButtons
        case widgetData, carPose, widgetPhoto, modelCache
        case bleKey
        case bleProbe
        var id: String { rawValue }
        var title: String {
            switch self {
            case .modelScale: return "模型大小"
            case .paint: return "车身颜色"
            case .interior: return "内饰颜色"
            case .sceneLights: return "场景灯光"
            case .rotateSpeed: return "车模转速"
            case .verifyMethod: return "验证方式"
            case .background: return "App 背景色"
            case .notify: return "通知"
            case .carName: return "自定义车名"
            case .shortcuts: return "快捷指令"
            case .widgetButtons: return "组件按钮"
            case .widgetData: return "组件数据"
            case .carPose: return "组件车姿"
            case .widgetPhoto: return "组件车图"
            case .modelCache: return "模型选择"
            case .bleKey: return "蓝牙钥匙"
            case .bleProbe: return "蓝牙诊断"
            }
        }
    }

    /// v205 居中弹窗输入（替换原 .plate/.pin/.amap sheet 卡；
    /// 后加彩云天气密钥，同走弹窗）
    private enum InputDialogKind: String, Identifiable {
        case plate, pin, amap, caiyun
        var id: String { rawValue }
        var title: String {
            switch self {
            case .plate: return "车牌号码"
            case .pin: return "车控密码"
            case .amap: return "高德密钥"
            case .caiyun: return "彩云天气密钥"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // v210 归类改版（Lu 定版结构）：个人中心置顶 →
                // 车模设置（五格）→ 车辆设置 → 组件设置 → 其余
                // 通用行续后，一项不丢（行清点见各组注释）
                menuRow("person.crop.circle.fill", "个人中心", value: "车辆 · 账号 · 关于") {
                    go(.profile)
                }
                .entrance(0)
                modelSection
                    .entrance(1)
                vehicleSection
                    .entrance(2)
                widgetSection
                    .entrance(3)
                restSection
                    .entrance(4)
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 14)
            .padding(.bottom, 34)
        }
        .onAppear {
            // 已移除车型的旧手动覆盖值清回自动识别
            if !displayModelOverride.isEmpty,
               CarModelKind(rawValue: displayModelOverride) == nil {
                displayModelOverride = ""
            }
            // v210 迁移：v171 旧值 "pin"（已存 PIN 静默 = 免密
            // 语义）改存为 "free"；验证方式镜像回填一次（扩展
            // 侧 authorize 分流用，见 SharedCreds.syncVerifyMode）
            if verifyMethod == "pin" { verifyMethod = "free" }
            SharedCreds.syncVerifyMode(VerifyMode.current)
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
        .onChange(of: verifyMethod) { _, _ in
            // v210：验证方式一切换就同步镜像，扩展侧下一次
            // 后台执行即按新方式分流
            SharedCreds.syncVerifyMode(VerifyMode.current)
        }
        .overlay { inputDialogOverlay }
        .animation(.easeInOut(duration: 0.18), value: inputDialog?.id)
    }

    // MARK: 分组（v210 归类改版：组标题 + 图标格/圆角行，沿用 v205 视觉语言）

    /// 组标题（v205 车模设置同式）
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.dimText)
            .tracking(1.2)
            .padding(.leading, 4)
    }

    // MARK: 车模设置（v205：顶部图标栏，复刻参考图；v210 扩为五格）

    /// 首行「模型选择」（v224 自通用区移入）+ 四格：模型大小
    /// / 车身颜色 / 场景灯光（原
    /// 「灯光设置」改名）/ 车模转速（v210 新增；轮毂颜色格
    /// v224 整项移除、轮毂不再染色）。点格开对应
    /// 设置页（与现状相同的 sheet 内容；场景灯光由旧的点按
    /// 循环改开页选档，落点仍是 app.lightCount）；最近打开
    /// 的格带青色描边高亮。氛围灯颜色格随氛围灯整项移除（Lu 定）
    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("车模设置")
            // v224（Lu 定）：原通用区「模型缓存」行改名「模型
            // 选择」移入本组第一行——先选模型，再调大小/颜色
            // 等；目标页仍是同一张卡（展示车型选择 + 两车型
            // 缓存管理，见 modelCacheCard）
            menuRow("arrow.down.circle.fill", "模型选择", value: modelCacheSummary) {
                activeSheet = .modelCache
            }
            HStack(spacing: 10) {
                modelTile("arrow.up.left.and.arrow.down.right", "模型大小", kind: .modelScale)
                modelTile("car.fill", "车身颜色", kind: .paint)
                modelTile("lightbulb.fill", "场景灯光", kind: .sceneLights)
                modelTile("speedometer", "车模转速", kind: .rotateSpeed)
            }
        }
    }

    // MARK: 车辆设置（v210 新增组：车牌号码 / 自定义车名 / 验证方式）

    /// 三项原为 v205 长条行，v224 统一改图标瓷砖（与车模设置
    /// 同一 moduleTile 组件与式样）；功能与弹窗不变（车牌
    /// 号码仍走居中弹窗输入）；验证方式格下方挂面容切换失败
    /// 的原因文案（verifyReason，留在原模式时写明）
    private var vehicleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("车辆设置")
            HStack(spacing: 10) {
                moduleTile("creditcard.fill", "车牌号码") {
                    openInputDialog(.plate)
                }
                modelTile("car.fill", "自定义车名", kind: .carName)
                modelTile("faceid", "验证方式", kind: .verifyMethod)
            }
            if let verifyReason {
                Text(verifyReason)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.redSoft)
                    .padding(.leading, 4)
            }
        }
    }

    /// 验证方式行摘要（v210 三模式名；旧值迁移前按免密显示，
    /// 与 VerifyMode.current 的映射口径一致）
    private var verifyMethodName: String {
        switch verifyMethod {
        case "face": return "面容 ID"
        case "manual": return "密码验证"
        default: return "免密执行"
        }
    }

    // MARK: 组件设置（v210 新增组：组件按钮 / 组件数据 / 组件车姿）

    /// 三项自 v205 的长条行列迁入本组并改名（小组件按钮 →
    /// 组件按钮、车模姿态 → 组件车姿），v224 统一改图标瓷砖；
    /// 目标页（sheet 内容）与落盘口径全不变
    private var widgetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("组件设置")
            HStack(spacing: 10) {
                modelTile("square.grid.2x2.fill", "组件按钮", kind: .widgetButtons)
                modelTile("chart.bar.fill", "组件数据", kind: .widgetData)
                modelTile("rotate.3d", "组件车姿", kind: .carPose)
            }
            menuRow("photo.on.rectangle", "组件车图", value: "默认车模 / 自定义照片") {
                activeSheet = .widgetPhoto
            }
            menuRow("car.side.fill", "蓝牙钥匙", value: "扫描 · 配对码 · 会话") {
                activeSheet = .bleKey
            }
            menuRow("key.viewfinder", "蓝牙诊断", value: "信号 · 配对观察 · GATT") {
                activeSheet = .bleProbe
            }
        }
    }

    // MARK: 其余通用行（v210：各组之后续排，v205 行样式不变）

    /// 通知 / 高德密钥 / 快捷指令 / 内饰颜色 /
    /// App 背景色 / 控制确认——归类改版后无组归属的现有项
    /// 全部在此，一项不丢（原「模型缓存」行 v224 改名「模型
    /// 选择」移入车模设置组第一行）；v224 统一改图标瓷砖
    /// 两排三格；控制确认是开关项：点格切换，开启时格带
    /// 青色高亮（与 active 口径一致）
    private var restSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                modelTile("bell.fill", "通知", kind: .notify)
                moduleTile("key.fill", "高德密钥") {
                    openInputDialog(.amap)
                }
                modelTile("command", "快捷指令", kind: .shortcuts)
            }
            HStack(spacing: 10) {
                modelTile("paintpalette.fill", "内饰颜色", kind: .interior)
                modelTile("paintbrush.fill", "App 背景色", kind: .background)
                moduleTile("checkmark.shield.fill", "控制确认", active: controlConfirm) {
                    controlConfirm.toggle()
                }
            }
            HStack(spacing: 10) {
                moduleTile("cloud.sun.fill", "彩云密钥",
                           active: !caiyunKey.isEmpty) {
                    openInputDialog(.caiyun)
                }
                moduleTile("house.fill", "首页天气", active: weatherEnabled) {
                    weatherEnabled.toggle()
                }
                moduleTile("sparkles", "天气动画", active: weatherAnimation) {
                    weatherAnimation.toggle()
                }
            }
            HStack(spacing: 10) {
                moduleTile("location.fill", "车辆天气",
                           active: weatherUseCarLocation) {
                    weatherUseCarLocation.toggle()
                }
                Color.clear.frame(maxWidth: .infinity)
                Color.clear.frame(maxWidth: .infinity)
            }
        }
    }

    /// 图标格（v205 车模设置定版式样，v224 起全设置页统一
    /// 复用）：图标在上、名在下；active 时青色描边高亮，其余
    /// 发丝描边；底色走全局 tile 令牌
    private func moduleTile(_ icon: String, _ title: String, active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 21, weight: .light))
                    .foregroundStyle(active ? Color.mint : Color.titanium)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .frostedPanel(radius: 18)
            .overlay(RoundedRectangle(cornerRadius: 18)
                .strokeBorder(active ? Color.mint : Color.hairline,
                              lineWidth: active ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 开 sheet 的图标格：点格记录最近打开格（高亮）并开页
    private func modelTile(_ icon: String, _ title: String, kind: SheetKind) -> some View {
        moduleTile(icon, title, active: selectedTile == kind) {
            selectedTile = kind
            activeSheet = kind
        }
    }

    // MARK: 模型选择（展示车型切换 + 逐车型缓存管理；入口在车模设置组第一行）

    /// 当前生效的展示车型（覆盖优先、否则按登录车辆识别）：
    /// 缓存摘要与姿态预览共用同一解析口，与首页 CarShowcase 一致
    private var resolvedModelKind: CarModelKind {
        CarModelKind.displayKind(carName: store.session?.carName ?? "",
                                 modelLine: store.session?.modelLine ?? "")
    }

    /// 展示车型行：菜单选「自动（按车辆识别）」或两款模型之一，
    /// 选自动即清覆盖键；右侧小字显示当前生效车型
    private var displayModelRow: some View {
        Menu {
            Picker("展示车型", selection: $displayModelOverride) {
                Text("自动（按车辆识别）").tag("")
                ForEach(CarModelKind.allCases, id: \.self) { kind in
                    Text(kind.displayName).tag(kind.rawValue)
                }
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("展示车型")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.softWhite)
                    Text(displayModelOverride.isEmpty
                         ? "自动识别 · 当前 \(resolvedModelKind.displayName)"
                         : "手动指定 · \(resolvedModelKind.displayName)")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dimText)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
    }

    /// 模型缓存管理（两车型各一行：状态 / 下载 / 清除）。模型
    /// 文件不占安装包，首次展示时联网下载到本机缓存，之后离线可用
    private var modelCacheCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            displayModelRow
            modelCacheRow(.arrizo8)
            modelCacheRow(.arrizo8pro)
            modelCacheRow(.tiggo8)
            modelCacheRow(.tiggo8pro)
            modelCacheRow(.tiggo9)
            modelCacheRow(.fulwina9)
            Text("模型文件不占安装包，首次展示时联网下载到本机缓存，之后离线可用。")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
                .padding(.top, 4)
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

    /// 行左图标片（v205 复刻参考图）：30×30 圆角片 + 线性图标，
    /// 长条行与开关行共用
    private func rowIconChip(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 14, weight: .light))
            .foregroundStyle(Color.titanium)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.softWhite.opacity(0.08)))
    }

    /// 整行菜单按钮（v205）：左图标片 + 项名 + 当前值摘要 + 箭头，
    /// 点按弹出该项设置（弹窗输入三项走 InputDialogKind、个人
    /// 中心走页面跳转，都经本行同式呈现）
    private func menuRow(_ icon: String, _ title: String, value: String,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                rowIconChip(icon)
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
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frostedPanel(radius: 20)
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 整行开关（v118 控制确认）：与 menuRow 同容器样式，右侧换成开关
    // v224：toggleRow 随通用行瓷砖化删除（控制确认改点格
    // 切换 + 高亮，见 restSection）；menuRow 保留给个人中心
    // 与模型选择两行使用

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
            case .sceneLights: sceneLightsCard
            case .rotateSpeed: rotateSpeedCard
            case .verifyMethod: verifyMethodCard
            case .background: bgCard
            case .notify: notifyCard
            case .carName: carNameCard
            case .shortcuts: shortcutsCard
            case .widgetButtons: widgetButtonsCard
            case .widgetData: widgetDataCard
            case .carPose: carPoseCard
            case .widgetPhoto: WidgetPhotoCard()
            case .modelCache: modelCacheCard
            case .bleKey: BleKeyView()
            case .bleProbe: BleKeyDiagnosticsView()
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

    // MARK: 场景灯光（v205：原「灯光设置」改名 + 改开页选档）

    /// 首页外观光照的灯数量选档（1–5，落点仍是 app.lightCount、
    /// CarShowcase 即时生效）：旧版在网格格上点按循环，v205 随
    /// 设置页复刻改成开页点选——档位构成与 Coordinator
    /// .applyLightCount 的 v173 三面漫射口径一致
    private var sceneLightsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            lightOption(1, "仅正面方向光")
            lightOption(2, "正面 + 左面")
            lightOption(3, "正面 + 左面 + 右面（三面漫射）")
            lightOption(4, "三面 + 顶部漫射")
            lightOption(5, "四面 + 轮廓光")
            Text("只管首页 3D 模型的外观光照，不影响车辆真实灯光")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
    }

    private func lightOption(_ n: Int, _ desc: String) -> some View {
        let selected = lightCount == n
        return Button {
            lightCount = n
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(n) 盏")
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
            .frostedPanel(radius: 12)
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selected ? Color.mint.opacity(0.55) : Color.hairline,
                              lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 车模转速（v210：四档选档，落点 app.modelRotateSpeed）

    /// 首页车模自转速度选档：关 = 不转、慢 = 0.5×（64 秒一圈）、
    /// 中 = 1×（32 秒一圈，现行速度）、快 = 2×（16 秒一圈）；
    /// CarShowcase 同键订阅、经 Coordinator.applyRotateSpeed
    /// 即时生效。与场景灯光同式点选行
    private var rotateSpeedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            rotateOption(id: "off", title: "关", desc: "车模不自动旋转（拖动旋转不受影响）")
            rotateOption(id: "slow", title: "慢", desc: "64 秒转一圈")
            rotateOption(id: "medium", title: "中", desc: "32 秒转一圈（一直以来的速度）")
            rotateOption(id: "fast", title: "快", desc: "16 秒转一圈")
            Text("只管首页 3D 模型的展示自转，不影响桌面小组件的车图")
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
        }
    }

    private func rotateOption(id: String, title: String, desc: String) -> some View {
        let selected = rotateSpeed == id
        return Button {
            rotateSpeed = id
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
            .frostedPanel(radius: 12)
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selected ? Color.mint.opacity(0.55) : Color.hairline,
                              lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 弹窗输入（v205：车牌号码 / 车控密码 / 高德密钥）

    /// 打开弹窗：草稿预填现值（车控密码预填钥匙串里已存的，
    /// 与旧 pinCard 同口径——本机钥匙串、不出设备），错误清零
    private func openInputDialog(_ kind: InputDialogKind) {
        switch kind {
        case .plate: dialogText = plateNumber
        case .pin: dialogText = PinVault.load() ?? ""
        case .amap: dialogText = amapKey
        case .caiyun: dialogText = caiyunKey
        }
        dialogError = nil
        inputDialog = kind
    }

    /// 保存：校验通过才落盘并关弹窗；车控密码沿用旧 savePin
    /// 的 4–8 位数字校验，不过则留在弹窗内报错、不落盘
    private func saveInputDialog(_ kind: InputDialogKind) {
        let text = dialogText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .plate:
            plateNumber = text
        case .amap:
            amapKey = text
        case .caiyun:
            caiyunKey = text
        case .pin:
            guard text.range(of: #"^\d{4,8}$"#, options: .regularExpression) != nil else {
                dialogError = "密码须为 4–8 位数字"
                return
            }
            PinVault.save(text)
            pinSaved = true
            // v210：若本次录入是验证方式选择流程发起的（选免密/
            // 面容时没存 PIN 先录），存好后关弹窗续切模式——
            // 免密直接切换，面容再当场过一次面容（v187 规则）
            let pending = pendingModeAfterPin
            pendingModeAfterPin = nil
            inputDialog = nil
            if pending == "face" {
                evaluateFaceThenSwitch()
            } else if let pending {
                verifyMethod = pending
            }
            return
        }
        inputDialog = nil
    }

    /// 居中弹窗（与壳层控制确认卡同语言：暗幕 + bg1 卡 +
    /// 发丝描边 + 底部分隔双按钮）：标题 → 明确的单行输入框
    /// （tile 底 + 描边）→ 说明小字 → 取消｜保存。点暗幕 =
    /// 取消（不落盘）。车控密码弹窗另带「清除已存密码」（旧
    /// pinCard 的清除能力保留）；高德弹窗保留免费申请入口
    @ViewBuilder
    private var inputDialogOverlay: some View {
        if let kind = inputDialog {
            ZStack {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture { inputDialog = nil }
                VStack(spacing: 0) {
                    VStack(spacing: 14) {
                        Text(kind.title)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.softWhite)
                            .frame(maxWidth: .infinity)
                        dialogField(kind)
                        if let err = dialogError {
                            Text(err)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.redSoft)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text(dialogHint(kind))
                            .font(.system(size: 11))
                            .foregroundStyle(Color.dimText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if kind == .amap {
                            Link(destination: URL(string: "https://console.amap.com/dev/key/app")!) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("免费申请 Key")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(Color.softWhite)
                                    Text("console.amap.com/dev/key/app")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color.dimText)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if kind == .pin, pinSaved {
                            Button {
                                PinVault.delete()
                                pinSaved = false
                                // v210：免密/面容都依赖已存 PIN，
                                // 清掉后不许停留在该方式——回落到
                                // 密码验证（每次现场输、不依赖预存）
                                if verifyMethod == "free" || verifyMethod == "face" {
                                    verifyMethod = "manual"
                                    verifyReason = "已清除保存的远控密码，验证方式已改为「密码验证」"
                                }
                                inputDialog = nil
                            } label: {
                                Text("清除已存密码")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Color.redSoft)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                    .padding(.top, 20)
                    .padding(.horizontal, 20)
                    Divider().overlay(Color.hairline)
                        .padding(.top, 16)
                    HStack(spacing: 0) {
                        Button { inputDialog = nil } label: {
                            Text("取消")
                                .font(.system(size: 16))
                                .foregroundStyle(Color.softWhite)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableButtonStyle())
                        Divider().overlay(Color.hairline)
                            .frame(height: 26)
                        Button { saveInputDialog(kind) } label: {
                            Text("保存")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color.mint)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
                .frame(width: 320)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.bg1))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
            }
            .transition(.opacity)
        }
    }

    /// 弹窗输入框（三项共用样式：tile 底 + 发丝描边 + 圆角 12；
    /// 车控密码走 SecureField + 数字键盘）
    @ViewBuilder
    private func dialogField(_ kind: InputDialogKind) -> some View {
        Group {
            switch kind {
            case .plate:
                TextField(store.session?.plate ?? "苏U·5WX81", text: $dialogText)
                    .font(.system(size: 15, weight: .semibold))
                    .autocorrectionDisabled()
            case .pin:
                SecureField("4–8 位数字", text: $dialogText)
                    .font(.system(size: 15, weight: .medium))
                    .keyboardType(.numberPad)
            case .amap:
                TextField("粘贴你的高德 Key", text: $dialogText)
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            case .caiyun:
                TextField("粘贴你的彩云天气 Key", text: $dialogText)
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
        }
        .foregroundStyle(Color.softWhite)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frostedPanel(radius: 12)
    }

    private func dialogHint(_ kind: InputDialogKind) -> String {
        switch kind {
        case .plate:
            return "显示在首页模型与小组件车图的牌照上；留空 = 用账号车牌"
        case .pin:
            return "只存这台手机的钥匙串里，不上传、不出设备；执行车控时自动验证免输入。密码若改过，验证失败会自动清除预存并让你重新输入"
        case .amap:
            return "把行程起终点、车辆位置的坐标解析成地名用；只存这台手机，不上传。不填则不解析地名（地图和轨迹不受影响）"
        case .caiyun:
            return "首页天气动画和温度的数据源；只存这台手机，不上传。不填则用免 Key 的兜底接口（数据略简）。「车辆天气」开关在设置页：开 = 显示车辆位置的天气，关 = 手机定位的天气"
        }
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
                VStack(spacing: 8) {
                    ForEach(WidgetButtonsConfig.pool) { item in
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
    /// v154：姿态预览与组件车图共用管线，针对当前生效的展示
    /// 车型（与首页同口径，未下载先走下载）
    /// v199：跟随展示车型解析（覆盖优先），不再恒为艾瑞泽8
    private var poseKind: CarModelKind { resolvedModelKind }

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
                            paint: CarPaintPalette.uiColor(for: poseKind),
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
                .frostedPanel(radius: 16)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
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
                .appendingPathComponent(WidgetCarRender.imageFilename).path) {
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
    ///（v205：ambient 恒 .off，氛围灯已移除）
    private var poseAppearance: ModelAppearance {
        ModelAppearance(
            interior: InteriorTint(rawValue: interiorTint) ?? .original,
            ambient: .off,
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
    /// 全局队列，不卡设置页的手势收尾。
    /// v201：改走 WidgetCarRender 的异步全程——导入经
    /// ModelImportGate 按车型分流（PRO 本体在主线程、其余在
    /// 闸队列），建场/出图在全局队列、成品图回主线程回填；
    /// 旧版在这里经 gate 的 sync 入口等导入，是 v200 的
    /// 主线程/后台 sync 等导入死链之一
    private func renderPoseProduct(yaw: Double, pitch: Double) {
        // v154：只认艾瑞泽8 自身缓存；未就绪直接跳过（组件保持旧图）
        guard let url = poseKind.modelURL() else { return }
        let paint = CarPaintPalette.uiColor(for: poseKind)
        let plate = posePlate
        let appearance = poseAppearance
        let lights = lightCount
        // v142：直渲带上当前真实状态（主线程先打包，渲染在后台队列）
        let state = CarModelState.real(from: store)
        WidgetCarRender.renderAndSave(
            params: (modelURL: url, paint: paint, plate: plate,
                     appearance: appearance, lightCount: lights,
                     yawDeg: yaw, pitchDeg: pitch, state: state),
            workQueue: DispatchQueue.global(qos: .userInitiated),
            completionQueue: .main) { img in
            if let img { poseProduct = img }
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

    // MARK: 车身颜色（v220 起分车型：只列当前生效车型的色表，
    // 选择按车型分别记忆，见 CarPaintPalette）

    private var paintCard: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 8) {
            ForEach(CarPaintPalette.options(for: resolvedModelKind)) { option in
                swatch(ui: option.uiColor, label: option.name, size: 36,
                       selected: paintSelID == option.id) {
                    CarPaintPalette.select(option.id, for: resolvedModelKind)
                    paintSelID = option.id
                }
            }
        }
        .onAppear {
            paintSelID = CarPaintPalette.selectedOption(for: resolvedModelKind).id
        }
        .onChange(of: displayModelOverride) { _, _ in
            paintSelID = CarPaintPalette.selectedOption(for: resolvedModelKind).id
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

    // MARK: 验证方式（v210 三模式：免密执行 / 密码验证 / 面容 ID）

    /// 取代 v171 两档与原「车控密码」独立行（管理已存 PIN 的
    /// 能力并入本卡的选择流程）：
    /// - 免密执行：选时无已存 PIN 先弹 PIN 弹窗录入存好，
    ///   之后执行走已存 PIN 静默验证、不再询问；
    /// - 密码验证：直接切换；执行每次现场输 PIN、不读已存
    ///   （已存留着不删、本方式下不用）；
    /// - 面容 ID：选时先录 PIN（没存时），再当场过一次系统
    ///   面容验证——通过才切换落盘，失败/取消/未录入留在原
    ///   方式并把原因写到设置页验证方式行下方（v187 规则）
    private var verifyMethodCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            verifyOption(id: "free", title: "免密执行",
                         desc: "执行远程操作时用已保存的远控密码自动验证、不再询问；小组件、控制中心与快捷指令在后台同样静默执行",
                         disabled: false)
            verifyOption(id: "manual", title: "密码验证",
                         desc: "每次执行远程操作都现场输入远控密码（与奇瑞汽车 App 里设置的是同一个），不使用已保存的密码；小组件、控制中心与快捷指令在后台无法输密码，会提示改在 App 内执行",
                         disabled: false)
            verifyOption(id: "face", title: "面容 ID",
                         desc: Biometrics.available
                             ? "执行时先过面容，通过后用已保存的远控密码自动完成验证，面容失败可改输密码；切换到本方式时会先当场验证一次面容"
                             : "本机未录入面容或不支持面容，暂不可用",
                         disabled: !Biometrics.available)
            if let verifyReason {
                Text(verifyReason)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.redSoft)
            }
            if (verifyMethod == "free" || verifyMethod == "face"), !pinSaved {
                Text("当前方式依赖已保存的远控密码，但本机还没存：重新点一次上方的方式选项，会先让你输入一次密码保存。")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
            }
            Text("远控密码只存这台手机的钥匙串里，不上传、不出设备；面容与免密执行都依赖它，密码验证不依赖。")
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
        }
    }

    /// 选方式的统一入口（点选项行调）：需要先录 PIN 的先关
    /// sheet 再开 PIN 弹窗（弹窗是主页 overlay，盖在 sheet
    /// 上开不出来），存好后由 saveInputDialog 续切模式
    private func selectVerifyMethod(_ id: String) {
        verifyReason = nil
        switch id {
        case "manual":
            pendingModeAfterPin = nil
            verifyMethod = "manual"
        case "free":
            if pinSaved {
                verifyMethod = "free"
            } else {
                pendingModeAfterPin = "free"
                activeSheet = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    openInputDialog(.pin)
                }
            }
        case "face":
            guard Biometrics.available else { return }
            if pinSaved {
                evaluateFaceThenSwitch()
            } else {
                pendingModeAfterPin = "face"
                activeSheet = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    openInputDialog(.pin)
                }
            }
        default:
            break
        }
    }

    /// 切面容的当场验证（v187 规则）：通过才落盘切换；失败/
    /// 取消留在原方式，原因写回设置页（verifyReason 同时挂
    /// 在车辆设置组验证方式行下方与本卡内）
    private func evaluateFaceThenSwitch() {
        Task {
            if await Biometrics.verify(reason: "验证面容以切换到面容 ID 验证方式") {
                verifyMethod = "face"
                verifyReason = nil
            } else {
                verifyReason = "面容验证未通过（失败或已取消），未切换，仍为「\(verifyMethodName)」"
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
            .frostedPanel(radius: 12)
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selected ? Color.mint.opacity(0.55) : Color.hairline,
                              lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(PressableButtonStyle())
        .opacity(disabled ? 0.45 : 1)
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

    /// 模型选择条目摘要（v199 起，原模型缓存摘要）：当前生效展示车型的缓存状态
    private var modelCacheSummary: String {
        switch modelStore.phase(for: resolvedModelKind) {
        case .ready: return "已下载"
        case .downloading(let p): return "下载中 \(Int((p * 100).rounded()))%"
        case .missing: return "未下载"
        case .failed: return "下载失败"
        }
    }

    // MARK: 通知（v111：结果通知开关存 App Group，扩展发通知前读；系统权限只读展示）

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
        .frostedPanel(radius: 16)
    }
}

// MARK: - 已选区整行拖拽（v140，Lu 定：拖动排序时整行跟手）

private struct WidgetPhotoCard: View {
    @State private var selection: PhotosPickerItem?
    @State private var photo: UIImage?
    @State private var importing = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color.tile)
                    if let photo {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFit()
                            .padding(8)
                            .accessibilityLabel("已选车图")
                    } else {
                        Label("正在使用默认车模", systemImage: "car.side.fill")
                            .foregroundStyle(Color.softWhite)
                    }
                }
                .frame(height: 116)

                HStack {
                    PhotosPicker(selection: $selection, matching: .images) {
                        Label(photo == nil ? "从相册选择" : "更换照片", systemImage: "photo")
                    }
                    Spacer()
                    if photo != nil {
                        Button("恢复默认车模") {
                            do {
                                try WidgetCarPhoto.reset()
                                photo = nil
                                error = nil
                            } catch {
                                photo = WidgetCarPhoto.load()
                                self.error = "未能恢复默认车模，请重试。"
                            }
                        }
                    }
                }
                .foregroundStyle(Color.softWhite)
                .disabled(importing)

                if importing { ProgressView("正在读取照片…") }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(Color.orange)
                }
                Text("照片仅显示在中号和大号桌面小组件中，不改变 App 内的车模。建议选择横图，照片会完整显示。")
                    .font(.footnote)
                    .foregroundStyle(Color.dimText)
            }
        }
        .onAppear { photo = WidgetCarPhoto.load() }
        .task(id: selection) {
            guard let item = selection else { return }
            importing = true
            error = nil
            defer {
                importing = false
                selection = nil
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    error = "无法读取这张照片，请选择另一张。"
                    return
                }
                try Task.checkCancellation()
                photo = try WidgetCarPhoto.save(data)
            } catch is CancellationError {
                // 退出设置页时不写入尚未完成的导入。
            } catch {
                self.error = "未能保存照片，请重试或选择另一张。"
            }
        }
    }
}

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
