import SwiftUI
import SceneKit
import WidgetKit
import AVFoundation

/// 车辆展示区（首页中央，约屏幕 38% 高）。
///
/// 真实 3D 路线：模型文件就绪后用 SceneKit 呈现——真实光照/材质、
/// 缓慢自转（交互暂停、3 秒后恢复）、拖动 360°、捏合缩放、双指双击进入
/// 演示模式（v71 隐藏入口）。
///
/// v154（在线下载）：模型不再内置进包——生效车型的缓存文件就绪
/// （ModelStore 校验通过）才建 SceneCarView；未就绪（未下载 /
/// 下载中 / 失败）显示下载卡（进度 / 重试），下载完成自动切换
/// 加载。不再有占位图回退（旧 HeroCar 羽化图分支已删）。
///
/// v118（UI 大改）：俯视模式整套取消——单击车模不再切俯视，改回调
/// HomeView 展开/收起首页控制层；展开进度经 liftProgress 下发，模型
/// 随之平移上移 + 缩小（相机平移 + scale 插值，见 Coordinator.setLift）。
/// 胎压不再在本视图叠加标签（改走首页顶部状态条，HomeView 绘制）。
struct CarShowcase: View {
    /// 控制层展开进度（v118）：0 = 收起（首页常态）、1 = 展开。
    /// HomeView 点击切换的弹簧动画写它（v120：黑条拖动已删），本
    /// 视图逐帧透传给 Coordinator，模型平移缩放与 UI 进度严格同拍
    var liftProgress: Double = 0
    /// 单击车模（v118）：俯视取消后，单击 = 请 HomeView 切换控制层
    /// 展开/收起（空调面板打开时单击先被面板关闭逻辑消费，不到这里）
    var onModelTap: (() -> Void)? = nil
    /// 首页是否在最前（v50）：被子页盖住时暂停 3D 渲染，常驻不重建但不白烧 GPU
    var isActive: Bool = true
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.graphite.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    /// 车漆选择（v220 起分车型，见 CarPaintPalette）：存储键随
    /// 生效车型而变、无法用固定键 @AppStorage 订阅，改以
    /// UserDefaults 变更通知触发重读（设置页写键即广播；
    /// SceneCarView 侧按 appliedPaint 去重，无变化不重建材质）
    @State private var paintRefresh = 0
    @AppStorage("app.plateNumber") private var plateSetting = ""
    /// 默认模型大小系数（设置页可调，0.85–1.25；乘在 normalize 归一化缩放之上）
    @AppStorage("app.modelScale") private var modelScale = 1.25
    // 车模外观参数（v70 车模设置页）：与车漆同路——任一变化，SceneCarView 整组重跑材质处理
    @AppStorage("app.interiorTint") private var interiorTint = InteriorTint.original.rawValue
    // v205：氛围灯移除——app.ambientColor 订阅一并删除（见 appearance 注）
    @AppStorage("app.rimColor") private var rimColor = RimColor.silver.rawValue
    @AppStorage("app.caliperColor") private var caliperColor = CaliperColor.original.rawValue
    /// 灯光设置（v138，设置页点按循环）：首页外观光照的灯数量 1/2/3，
    /// 默认 2 = 现状（环境光 + 主方向光）；经 SceneCarView 下发
    /// Coordinator.applyLightCount，即时生效；只管外观页，内饰页不走
    @AppStorage("app.lightCount") private var lightCount = 3
    /// 车模转速（v210，设置页「车模设置」四档）：off / slow /
    /// medium / fast，默认 medium = 现行 32 秒一圈；经 SceneCarView
    /// 下发 Coordinator.applyRotateSpeed，即时生效
    @AppStorage("app.modelRotateSpeed") private var rotateSpeed = "medium"
    /// 组件车模姿态（v140，设置页「车模姿态」拖定）：方位 / 俯仰增量，
    /// 默认 (0, 0) = 组件车图出厂取景；经 SceneCarView 透传给离屏
    /// 渲染，首页展示相机不受影响
    @AppStorage("app.widgetPoseYaw") private var widgetPoseYaw = 0.0
    @AppStorage("app.widgetPosePitch") private var widgetPosePitch = 0.0
    // 首页演示模式（v71）：演示状态是 HomeView 的内存态，经 props 下发——
    // demoState 非 nil = 手动模式全量覆盖；nil = 零覆盖（真实跟随 / 退出演示 / 动态跟随开）
    var demoState: CarModelState? = nil
    /// 演示车灯直连通道（v79）：演示手动模式下 = HomeView 的 demoLightsOn，
    /// 其余情形（未进演示 / 动态跟随 / 已退出）= nil。不经 CarModelState 快照
    /// 与 Coordinator 合并层 diff，SceneCarView.updateUIView 直接送
    /// Coordinator.applyDemoLights → setLights 落灯——车灯是前三轮唯一在
    /// 快照链末端失效的项，本版给它一条绕过快照的独立通道（快照里的
    /// lightsOn 字段保留不动，合并层分支仍在，两条路写同一个权威状态）。
    var demoLights: Bool? = nil
    /// 演示一键启动直连通道（v224）：演示手动模式下 = HomeView 的
    /// demoEngineOn，其余情形 = nil。与车灯通道同构（演示无独立
    /// 发动机状态项，不进 CarModelState 快照）
    var demoEngine: Bool? = nil
    /// 双指双击车模（隐藏入口）→ 请 HomeView 进入演示模式
    var onEnterDemo: (() -> Void)? = nil
    /// 空调面板开合（v114 面板落位 / v118 迁入首页控制层）：面板打开时
    /// 场景单击 = 点空白收起面板（HomeView 注入 onBlankTap），不切换控制层
    var acPanelOpen: Bool = false
    var onBlankTap: (() -> Void)? = nil

    /// 车模外观参数组（传给 SceneCarView；Equatable 供 updateUIView 按值检测变化）
    private var appearance: ModelAppearance {
        // v89：玻璃膜深浅设置删除——glassTint 不再读 app.glassTint，
        // 用 ModelAppearance 默认 0.92（与 v69 模型烘焙值一致）
        // v205：氛围灯整项移除（Lu 定）——外观参数恒 .off，
        // 已存的 app.ambientColor 不再被读取（光带机制保留
        // 在代码里、恒不亮，与卡钳颜色同例：删入口、留代码）
        ModelAppearance(
            interior: InteriorTint(rawValue: interiorTint) ?? .original,
            ambient: .off,
            rim: RimColor(rawValue: rimColor) ?? .silver,
            caliper: CaliperColor(rawValue: caliperColor) ?? .original)
    }

    @EnvironmentObject private var store: AppStore
    /// v154：车模下载/缓存状态（订阅它，下载完成首页自动切到模型）
    @ObservedObject private var modelStore = ModelStore.shared

    /// v233：WebView 展示位加载失败标记——置位后本次展示回退
    /// SceneKit（按自动识别车型，见 sceneKind）；切换展示车型
    /// 时复位，下次选回官网渲染重新尝试
    @State private var webViewerFailed = false

    /// 模型车牌：用户在「我的」自设优先，留空用账号车牌
    private var effectivePlate: String {
        plateSetting.isEmpty ? (store.session?.plate ?? "苏U·5WX81") : plateSetting
    }

    /// 模型状态快照（v66）：全部来自真实 condition，只驱动展示层动画——
    /// 车门/车窗/天窗/后备箱的开合与车灯亮灭都跟随车辆实际上报状态。
    /// v71 起另有首页演示模式（双指双击进入）：HomeView 把手动值打包成 demoState 下发，
    /// Coordinator 合并层里非 nil 即全量覆盖，nil 即回到这里的真实状态。
    /// 打包逻辑 v142 抽到 CarModelState.real(from:)，与组件车图渲染共用同一份。
    private var modelState: CarModelState { CarModelState.real(from: store) }

    /// v199：展示车型三选——登录会话车型名自动识别 + 设置页
    /// 手动覆盖（app.displayModelOverride，覆盖优先）；只决定
    /// 下面加载哪个模型文件，不影响车控
    private var modelKind: CarModelKind {
        CarModelKind.displayKind(carName: store.session?.carName ?? "",
                                 modelLine: store.session?.modelLine ?? "")
    }

    var body: some View {
        _ = paintRefresh   // 车漆（分车型键）变更经通知重读
        return Group {
            if modelKind.isWebViewer && !webViewerFailed {
                // v233：官网渲染展示位——WebView 整包渲染 + 实时
                // 状态驱动（WebCarShowcase）；报错经 onError 回
                // 落到下面的 SceneKit 路（sceneKind 自动识别）
                WebCarShowcase(
                    state: demoState ?? modelState,
                    lights: demoLights ?? (demoState ?? modelState).lightsOn,
                    paintIndex: webPaintIndex,
                    autoRotate: rotateSpeed != "off",
                    // v235：控制层唤起态（与驱动控制坞的
                    // liftProgress 同源）下发页面双机位
                    panelExpanded: liftProgress > 0.5,
                    onModelTap: onModelTap,
                    onEnterDemo: onEnterDemo,
                    acPanelOpen: acPanelOpen,
                    onBlankTap: onBlankTap,
                    onError: { webViewerFailed = true })
                    .id(modelKind.rawValue)
            } else {
                sceneKitBody
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UserDefaults.didChangeNotification)) { _ in
            paintRefresh &+= 1
        }
        .onChange(of: modelKind) { _, _ in webViewerFailed = false }
    }

    /// WebView 车漆下标：当前所选色在本车型色表中的位置
    ///（页面 setPaint 按下标取 meta.json 同序漆面参数）
    private var webPaintIndex: Int {
        let opts = CarPaintPalette.options(for: .tiggo9xWeb)
        let sel = CarPaintPalette.selectedOption(for: .tiggo9xWeb)
        return opts.firstIndex(where: { $0.id == sel.id }) ?? 0
    }

    /// SceneKit 路的生效车型：常态 = modelKind 本人；仅 WebView
    /// 回退态换成自动识别车型（覆盖被官网渲染占用时不拿它的
    /// rawValue 去查 USDZ 缓存）
    private var sceneKind: CarModelKind {
        if modelKind.isWebViewer && webViewerFailed {
            return CarModelKind.autoKind(carName: store.session?.carName ?? "",
                                         modelLine: store.session?.modelLine ?? "")
        }
        return modelKind
    }

    /// SceneKit 展示路（v154 起的原首页管线，逐字保留）：按生效
    /// 车型的缓存阶段分流——就绪才建 3D 场景；未就绪一律走
    /// 下载卡（自动开下、进度、失败重试），不再有占位图分支
    private var sceneKitBody: some View {
        let phase = modelStore.phase(for: sceneKind)
        return ZStack {
            switch phase {
            case .ready(let url):
                SceneCarView(modelURL: url, bg: BgPalette.uiColor(choice: bgChoice, customHex: bgCustomHex),
                             paint: CarPaintPalette.uiColor(for: sceneKind),
                             plate: effectivePlate, isActive: isActive, modelScale: modelScale,
                             appearance: appearance,
                             lightCount: lightCount,
                             rotateSpeed: rotateSpeed,
                             widgetPoseYaw: widgetPoseYaw,
                             widgetPosePitch: widgetPosePitch,
                             demoState: demoState,
                             demoLights: demoLights,
                             demoEngine: demoEngine,
                             onTwoFingerDoubleTap: onEnterDemo,
                             liftProgress: liftProgress,
                             onModelTap: onModelTap,
                             acPanelOpen: acPanelOpen,
                             onBlankTap: onBlankTap,
                             modelState: modelState)
                    // 场景视图按车型标识整体重建（makeUIView 重新
                    // 加载模型并设 rig 门控），不走 updateUIView
                    .id(sceneKind.rawValue)
            case .missing, .downloading, .failed:
                ModelDownloadOverlay(kind: sceneKind, phase: phase,
                                     bg: BgPalette.color(choice: bgChoice, customHex: bgCustomHex))
            }
        }
    }

}

/// 车模下载卡（v154）：生效车型缓存未就绪时占首页车模区——
/// 未下载自动开下（onAppear → ModelStore.ensure）、下载中显示
/// 进度条 + 百分比、失败显示原因原文 + 重试按钮；下载完成由
/// CarShowcase 的阶段派生自动切到 SceneCarView，本卡不做任何
/// 占位图伪装。背景填当前页面底色，与 3D 场景背景同口径无缝。
private struct ModelDownloadOverlay: View {
    let kind: CarModelKind
    let phase: ModelStore.Phase
    let bg: Color

    private var sizeText: String {
        ByteCountFormatter.string(fromByteCount: Int64(kind.expectedBytes),
                                  countStyle: .file)
    }

    var body: some View {
        ZStack {
            bg
            VStack(spacing: 12) {
                Image(systemName: "car.side")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(Color.dimText)
                Text("\(kind.displayName) 车模")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                switch phase {
                case .downloading(let p):
                    ProgressView(value: p)
                        .progressViewStyle(.linear)
                        .tint(Color.mint)
                        .frame(width: 220)
                    Text("下载中 \(Int((p * 100).rounded()))% · 共 \(sizeText)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                case .failed(let msg):
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button {
                        ModelStore.shared.startDownload(kind)
                    } label: {
                        Text("重试")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.softWhite)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                    }
                    .buttonStyle(PressableButtonStyle())
                default:
                    Text("首次使用需联网下载（约 \(sizeText)），之后离线可用")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                    ProgressView()
                        .tint(Color.dimText)
                }
            }
        }
        .onAppear { ModelStore.shared.ensure(kind) }
    }
}

// MARK: - 模型导入通道（v200 串行闸；v201 改请求 + 回调制）

/// SCNScene(url:) 全量导入的通道分流（v201）：非 PRO 走一条
/// userInitiated 串行队列后台导入（v200 同制：同一份模型文件
/// 不再被两处并发全量导入，PRO 14.5MB / 430k 面两份导入同时
/// 抢 CPU 与内存带宽是 v199 卡顿账的一笔）；PRO 这份文件
/// （pxr 自转、430,548 面、clearcoat、18 贴图）的导入必须留
/// 在主线程——v200 把它放上后台队列后，实机导这份文件时楔
/// 死在 SceneKit 的 USD 导入内部永不返回，主线程随后又卡在
/// 同一 SceneKit 共享上下文上，整 App 永冻（诊断实证；同一
/// 文件在 v199 主线程导入可完成、同一队列导艾瑞泽8 正常，
/// 我方队列图无 sync 环，环闭在 SceneKit 内部）。原则：不再
/// 让这份文件的导入离开主线程。本闸只提供「请求 + 完成回
/// 调」接口，不再有任何 sync 等待入口——调用方一律异步拿
/// 结果，全工程不存在「主线程 sync 等队列等导入」的路径。
/// 首页 PRO 不走本闸（整段管线要在主线程延迟回合里同步跑
/// 完，见 Coordinator.beginProModelLoad）；本闸的 PRO 分支
/// 供组件车图管线与姿态预览用（导入本体排主队列、结果回
/// 调用方队列交接）
enum ModelImportGate {
    private static let queue = DispatchQueue(label: "cherycar.modelimport",
                                             qos: .userInitiated)
    static func async(_ work: @escaping () -> Void) {
        queue.async(execute: work)
    }

    /// 请求导入一份模型：非 PRO 在闸队列导入；PRO 把导入本
    /// 体排进主队列（调用方须已让出帧时机——组件管线在后台
    /// 队列发起请求、天然满足；姿态预览在 makeUIView 发起、
    /// 视图先以空场上屏）。结果（失败为 nil）在
    /// completionQueue 上回调交付
    static func importScene(url: URL, kind: CarModelKind,
                            completionQueue: DispatchQueue,
                            completion: @escaping (SCNScene?) -> Void) {
        if kind.usesProPipeline {
            DispatchQueue.main.async {
                let scene = try? SCNScene(url: url, options: nil)
                completionQueue.async { completion(scene) }
            }
        } else {
            queue.async {
                let scene = try? SCNScene(url: url, options: nil)
                completionQueue.async { completion(scene) }
            }
        }
    }
}

// MARK: - SceneKit 视图（仅当模型缓存就绪时才会实例化）

/// 模型状态快照（v66）：CarShowcase 从真实 condition 打包，Coordinator 据此驱动
/// 车门/车窗/天窗/后备箱/车灯的展示动画。数组顺序统一为 左前/右前/左后/右后。
struct CarModelState: Equatable {
    var doors: [Bool]       // true = 开
    var windows: [Float]    // 玻璃下滑比例（0 = 升满，相对玻璃自身高度）
    var sunroof: Int        // 0 = 关，1 = 翘起，2 = 打开（后滑）
    var trunkOpen: Bool
    /// 引擎盖（v80）：纯演示字段——真车无远程开机盖功能、也无开关状态上报，
    /// 真实快照恒 false，只有演示手动快照能置 true
    var hoodOpen: Bool = false
    var lightsOn: Bool      // 未锁 = 点亮
    var mirrorsFolded: Bool // 跟随车锁：已锁 = 折叠、未锁 = 展开
    /// 演示氛围灯覆盖（v72 追加）：nil = 不覆盖（真实快照恒 nil，模型按设置色发光）；
    /// 非 nil 仅出现在演示手动快照里（true/false = 演示开关）。默认 nil，
    /// CarShowcase.modelState 不设它——氛围灯不是车辆状态，不进 applyEffectiveState
    var ambientOn: Bool? = nil
}

extension CarModelState {
    /// 真实车况 → 模型状态打包（v66 口径，v142 从 CarShowcase.modelState
    /// 抽出共用）：首页展示动画与组件车图渲染（WidgetCarRender）调同一份，
    /// 保证两处镜像的键与语义永远一致（与 DetailView/Theme 的 doorText /
    /// 车窗命令字段Text / sunroofText 同口径）。@MainActor：AppStore
    /// 是主 actor 隔离，condStr 只能在主 actor 上下文同步调
    /// （三个调用方都是 View，天然满足）
    @MainActor
    static func real(from store: AppStore) -> CarModelState {
        func door(_ k: String) -> Bool { store.condStr(k) == "1" }
        func win(_ k: String) -> Float {
            // v171：跨车型统一判定（通风含 9、全开含开度码 10…15）
            switch AppStore.windowPose(store.condStr(k)) {
            case .ventilating: return 0.26   // 通风：下滑玻璃高 × 0.26
            case .opened: return 0.78        // 打开：下滑玻璃高 × 0.78
            default: return 0                // 关闭/运动中/缺失按关
            }
        }
        // v171：车模天窗姿态改走统一判定（此前只认 6=开，Lu 车的
        // 7=开反而落到关闭，与按钮口径不一致）
        let sr: Int
        switch store.sunroofPose {
        case .tilted: sr = 1        // 翘起
        case .opened: sr = 2        // 打开（后滑）
        default: sr = 0             // 关闭 / 无数据按关
        }
        return CarModelState(
            doors: [door(K.frontLeftDoor), door(K.frontRightDoor),
                    door(K.backLeftDoor), door(K.backRightDoor)],
            windows: [win(K.frontLeftWindowState), win(K.frontRightWindowState),
                      win(K.backLeftWindowState), win(K.backRightWindowState)],
            sunroof: sr,
            trunkOpen: store.condStr(K.trunkDoor) == "1",
            hoodOpen: false,   // 引擎盖无状态上报（v80），真实快照恒关
            lightsOn: store.condStr(K.doorLock) == "1",
            // 后视镜「跟随车锁」：上锁（车锁状态字段=0）折叠、解锁展开（真车锁车自动折叠）
            mirrorsFolded: store.condStr(K.doorLock) == "0")
    }
}

/// 车模外观参数组（v70 车模设置页）：内饰染色 / 氛围灯 / 轮毂 / 卡钳
///（v89 删玻璃膜深浅设置，glassTint 固定默认 0.92 = v69 烘焙值）。
/// 与车漆同路：任一变化，Coordinator 整组重建材质（v72 rebuildAppearance：
/// 以原始材质副本为底新建材质对象整体替换 geo.materials，不再原地改已渲染材质）。
struct ModelAppearance: Equatable {
    var glassTint: Double = 0.92     // 玻璃不透明度：v89 起固定此值（设置项已删）
    var interior: InteriorTint = .original
    var ambient: AmbientColor = .off
    var rim: RimColor = .silver
    var caliper: CaliperColor = .original
}

private struct SceneCarView: UIViewRepresentable {
    let modelURL: URL
    let bg: UIColor
    let paint: UIColor
    let plate: String
    var isActive: Bool = true
    /// 默认模型大小系数（app.modelScale，0.85–1.25）
    var modelScale: Double = 1.25
    /// 车模外观参数组（interiorTint / ambientColor / rimColor / caliperColor；glassTint v89 起固定默认）
    var appearance: ModelAppearance = ModelAppearance()
    /// 灯光设置（v138；app.lightCount，1/2/3，默认 2 = 现状）：updateUIView
    /// 下发 Coordinator.applyLightCount，即时切换外观光照的灯数量
    var lightCount: Int = 3
    /// 车模转速（v210；app.modelRotateSpeed 四档 off/slow/medium/
    /// fast）：makeUIView 注入初值、updateUIView 下发
    /// Coordinator.applyRotateSpeed，即时切换自转速度
    var rotateSpeed: String = "medium"
    /// 组件车模姿态（v140；app.widgetPoseYaw / app.widgetPosePitch，
    /// 设置页「车模姿态」拖定）：只影响小组件车图的离屏渲染机位，
    /// 首页相机不走这里；updateUIView 透传渲染去重，角度变了才重渲
    var widgetPoseYaw: Double = 0
    var widgetPosePitch: Double = 0
    /// 首页演示模式的手动覆盖快照（v71；nil = 零覆盖，模型跟随真实状态）
    var demoState: CarModelState? = nil
    /// 演示车灯直连通道（v79；非 nil = 演示手动模式的车灯值，updateUIView
    /// 直接送 Coordinator.applyDemoLights，不经快照/diff）
    var demoLights: Bool? = nil
    /// 演示一键启动直连通道（v224；与 demoLights 同构，updateUIView
    /// 直接送 Coordinator.applyDemoEngine）
    var demoEngine: Bool? = nil
    /// 双指双击车模 → 进入演示模式（Coordinator 手势回调）
    var onTwoFingerDoubleTap: (() -> Void)? = nil
    /// 控制层展开进度（v118）：透传 Coordinator.setLift，驱动模型平移缩放
    var liftProgress: Double = 0
    /// 单击车模（v118）：请 HomeView 切换控制层展开/收起
    var onModelTap: (() -> Void)? = nil
    /// 空调面板开合（v114 / v118 迁入首页控制层）：true 时场景单击 =
    /// 点空白收面板（走 onBlankTap），不切换控制层
    var acPanelOpen: Bool = false
    var onBlankTap: (() -> Void)? = nil
    let modelState: CarModelState

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> SCNView {
        // v200：车型先定——渲染规格（帧率 / 地面反射 / 渲染模式）
        // 与 Coordinator 的 rig 门控都按它分流
        let kind = CarModelKind.from(url: modelURL)
        let view = SCNView()
        view.backgroundColor = .clear
        // v204：PRO 渲染规格改静态定版——建视图时就关抗锯齿、
        // 分辨率系数钳 2.0，全程不变。v203 曾在手势开始/结束
        // 时动态切换这两项，切换本身触发视图重栅格化：手势
        // 一动画面先「放大一下」跳一帧、旋转不跟手（Lu 真
        // 机报）。静态规格与 v203 手势期的降载规格相同（像
        // 素量约原生 44%），只是从第一帧起就如此、无切换
        // 瞬态；静止画质因此略降，是跟手优先的取舍。其余
        // 车型维持 MSAA 4X + 原生分辨率原样
        view.antialiasingMode = kind.usesProPipeline ? .none : .multisampling4X
        if kind.usesProPipeline {
            view.contentScaleFactor = min(view.contentScaleFactor, 2.0)
        }
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = false
        // v200：PRO 改按需渲染（rendersContinuously = false，
        // 理由见 updateUIView 的同名改动）；其余车型恒连续（原样）
        view.rendersContinuously = !kind.usesProPipeline
        // ProMotion 120Hz（v48 流畅度）：默认上限 60，旋转/拖动在 15 Pro Max 上发涩
        // v200：PRO 降到 60——430k 面在 120Hz 下 GPU 持续饱和
        //（诊断实证的「进首页卡死」一半账），60 帧对展示旋转
        // 已足够；其余车型维持 120
        view.preferredFramesPerSecond = kind.usesProPipeline ? 60 : 120

        let scene = SCNScene()
        // 场景背景跟随用户自选的 app 背景色，展示区与页面无缝一体
        scene.background.contents = bg
        view.scene = scene
        context.coordinator.attach(view: view)
        // v153：按实际所载模型给 Coordinator 定车型（rig 门控的依据）
        context.coordinator.modelKind = kind
        context.coordinator.rotateSpeed = rotateSpeed
        context.coordinator.onDemoRequest = onTwoFingerDoubleTap
        context.coordinator.onModelTap = onModelTap

        // 环境反射（PBR 金属漆面需要）：代码生成的暗色渐变环境图
        scene.lightingEnvironment.contents = Self.environmentImage()
        scene.lightingEnvironment.intensity = Self.envIntensity(bg)
        context.coordinator.baseEnvIntensity = Self.envIntensity(bg)

        // 相机（默认前 3/4 视角）
        let camNode = SCNNode()
        camNode.camera = SCNCamera()
        camNode.camera?.zFar = 100
        // v196（移回 v193）：近平面显式压到 0.1——捏合缩放的钳制保证
        // 相机距车体表面 ≥0.30（见 Coordinator.safePinchFactor），近
        // 平面必须比这更近才不会把车体表面切掉（此前未设、走系统默
        // 认，最大倍率时表面进入近平面即穿模）；zFar/zNear = 1000，
        // 本场景深度范围内精度足够
        camNode.camera?.zNear = 0.1
        // 初始 FOV 在创建时就按屏幕宽高比定死（与 updateUIView 里同一公式）：
        // 只靠 updateUIView 校正时，从子页返回会重建整个首页视图，可能等不到第二次
        // 更新，FOV 停在 SCNCamera 默认值上——默认模型大小就变了（Lu 报的 bug，v45 修）
        let screen = UIScreen.main.bounds
        if screen.width > 0, screen.height > 0 {
            let aspect = Float(screen.width / screen.height)
            camNode.camera?.fieldOfView = CGFloat(2 * atan(0.5206 / aspect) * 180 / .pi)
        }
        Coordinator.setCamera(camNode, position: SCNVector3(4.29, 2.70, 4.29),
                              target: SCNVector3(0, -0.8, 0), up: SCNVector3(0, 1, 0))
        scene.rootNode.addChildNode(camNode)
        context.coordinator.cameraNode = camNode

        // 灯光：环境光常驻 + v173 三面漫射方向光组（正/左/右/顶 +
        // 轮廓光，节点在下面逐个建）；强度由 Coordinator
        // .applyLightCount 按档开关，默认 3 档 = 正+左+右三面
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 100
        scene.rootNode.addChildNode(ambient)

        // v173 三面漫射（Lu 定：正/左/右三面 + 顶部，全漫射、
        // 不要聚焦照射）：四盏全是方向光——平行光没有光锥和
        // 热点、照射面天然均匀散开；分别从车头正前方 (+Z)、
        // 左侧 (+X)、右侧 (−X)、正上方打过来。节点常驻、初始
        // 0，applyLightCount 按档接管（默认 3 档 = 正+左+右）
        let front = SCNNode()
        front.light = SCNLight()
        front.light?.type = .directional
        front.light?.intensity = 0
        front.light?.castsShadow = false
        front.position = SCNVector3(0, 7, 11)
        front.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(front)
        context.coordinator.frontNode = front

        let left = SCNNode()
        left.light = SCNLight()
        left.light?.type = .directional
        left.light?.intensity = 0
        left.light?.castsShadow = false
        left.position = SCNVector3(11, 7, 0)
        left.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(left)
        context.coordinator.leftNode = left

        let right = SCNNode()
        right.light = SCNLight()
        right.light?.type = .directional
        right.light?.intensity = 0
        right.light?.castsShadow = false
        right.position = SCNVector3(-11, 7, 0)
        right.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(right)
        context.coordinator.rightNode = right

        // 顶部漫射（取代旧聚光：方向光无光锥，照射均匀散开）
        let top = SCNNode()
        top.light = SCNLight()
        top.light?.type = .directional
        top.light?.intensity = 0
        top.light?.castsShadow = false
        top.position = SCNVector3(0, 12, 1.5)
        top.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(top)
        context.coordinator.topNode = top

        let rim = SCNNode()
        rim.light = SCNLight()
        rim.light?.type = .directional
        rim.light?.intensity = 0
        rim.light?.castsShadow = false
        rim.position = SCNVector3(-2, 7, -8)
        rim.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(rim)
        context.coordinator.rimNode = rim
        context.coordinator.applyLightCount(lightCount)

        // 镜面反射地面（Lu v33 要求，展厅倒影效果）：SCNFloor 实时反射车身，反射随距离衰减；
        // 地面色跟随用户自选背景色，与页面无缝一体。从车底下方看时地板单面剔除，不挡底盘视角。
        // v206：PRO 地板反射曾临时关回 0（二分排障避险）；
        // v210：三份 .ips 已定案闪退真凶是玻璃贴图 CGImage
        // 直包（v208 已修）、与反射无关——PRO 反射无罪回开，
        // 三车型统一 0.45、与艾瑞泽8 完全同口径；PRO 同时
        // 不再挂静态阴影斑（见 preparePivot）。PRO 的静态
        // 渲染规格（AA 关 + 分辨率钳 2.0，v204）保留不动
        //（applyBackground 里的同名赋值已同步统一）
        let floorGeo = SCNFloor()
        floorGeo.reflectivity = 0.45
        floorGeo.reflectionFalloffStart = 1.5
        floorGeo.reflectionFalloffEnd = 8
        floorGeo.firstMaterial?.diffuse.contents = bg
        // 地面不吃光照（恒定色 = 背景色）：受光时地面会比纯色背景暗一截，在画面里拉出
        // 一条地平线色块，破坏一体化（Lu v35 要求首页背景与模型板块融为一体）。反射不受影响。
        floorGeo.firstMaterial?.lightingModel = .constant
        let floorNode = SCNNode(geometry: floorGeo)
        floorNode.name = "reflectFloor"
        scene.rootNode.addChildNode(floorNode)

        // v200：模型导入改两段式（异步化）——旧管线把 SCNScene
        // (url:) 全量导入 + normalize + capturePristine +
        // rebuildAppearance + applyPlateTexture + setupModelState
        // 全压在 makeUIView 的主线程里同步跑完才返回；PRO
        //（430k 面 / 14.5MB）的导入长达数十秒，期间主线程整
        // 段堵死，启动图退出计时器同在主队列跟着被堵（表象
        // 「启动几十秒」），导入后又满负荷渲染（表象「进首
        // 页卡死」），诊断实证。改法：这里只把空场景（背景 /
        // 相机 / 灯光 / 地板，全是轻量节点）建好立刻上屏，导
        // 入与整条准备管线由 Coordinator.beginModelLoad 完成
        // 后再回主线程 commitModelLoad 挂载——启动图按原时序
        // 退、首页 UI 先出、车随后经 armIntro 原入场逻辑落位
        //（驶入/钉固机制不变，不闪现）。
        // v201 分流：非 PRO 维持 v200 的闸队列后台准备 + 主
        // 线程挂载；PRO 这份文件的导入离主线程必楔死（v200
        // 实机诊断），改走主线程延迟回合（占位卡先上屏、启
        // 动图退出后整段管线在主线程同步跑完直接 commit，
        // 见 beginProModelLoad），并带防砖标记兜底
        context.coordinator.beginModelLoad(modelURL: modelURL, paint: paint,
                                           plate: plate, appearance: appearance,
                                           modelScale: modelScale,
                                           demoState: demoState)
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.onModelTap = onModelTap
        // 首页被子页盖住时暂停渲染（v50）：首页常驻省掉重建开销，但不白烧 GPU；
        // 旋转等场景动画随 isPlaying 一起冻结，回到首页从原位继续
        uiView.isPlaying = isActive
        // v200：PRO 改按需渲染——rendersContinuously = false 时
        // SceneKit 只在有动作/事务动画进行、或场景内容变化时逐
        // 帧渲染，真正静止（无自转/无状态动画/无手势）时停渲，
        // 不再以连续渲染满负荷空转；自转、入场、PRO 参数轨道、
        // 升降平滑（逐帧写相机）都是动画源，进行中照常逐帧出
        // 图。其余车型维持 isActive 连续渲染原样
        uiView.rendersContinuously = context.coordinator.modelKind.usesProPipeline
            ? false : isActive
        // 背景色被用户改动时，3D 场景同步换色（深底同步提环境光，银车不发暗）
        context.coordinator.baseEnvIntensity = Self.envIntensity(bg)
        // 场景背景与反射地面归 Coordinator.applyBackground 统一管理
        // （内部按 bg 去重）——纯色背景 + 纯色地面（v81 口径）
        context.coordinator.applyBackground(bg: bg, view: uiView)
        // 视角按板块宽高比校正：3/4 视图锁定水平视角 55°（全屏竖板块下车不被左右裁切、
        // 默认大小由相机距离决定）。v118：俯视取消，只剩这一套口径
        if let cam = context.coordinator.cameraNode?.camera,
           uiView.bounds.width > 0, uiView.bounds.height > 0 {
            let aspect = Float(uiView.bounds.width / uiView.bounds.height)
            cam.fieldOfView = CGFloat(2 * atan(0.5206 / aspect) * 180 / .pi)
        }
        uiView.scene?.lightingEnvironment.intensity = Self.envIntensity(bg)
        // 灯光设置（v138）：灯数量变化即时落到场景（Coordinator 按值去重）
        context.coordinator.applyLightCount(lightCount)
        // 车模转速（v210）：档位变化即时落到自转动作（Coordinator 按值去重）
        context.coordinator.applyRotateSpeed(rotateSpeed)
        // 空调面板开合对账（v114）：场景单击的落法由 Coordinator
        // .handleTap 按此分流（开 = 收面板、关 = 切换控制层）
        context.coordinator.acPanelOpen = acPanelOpen
        context.coordinator.onBlankTap = onBlankTap
        // 控制层展开进度（v118）：模型平移缩放与 UI 同拍（Coordinator
        // 内部按值去重，无变化 no-op，不打扰拖动旋转/捏合的手势相机）
        context.coordinator.setLift(Float(liftProgress))
        // 车模外观参数（车漆 / 玻璃膜 / 内饰 / 氛围灯 / 轮毂 / 卡钳）任一变化：
        // 整组重建材质（v72：新建材质对象整体替换，不原地改已渲染材质）
        if context.coordinator.appliedAppearance != appearance
            || context.coordinator.appliedPaint?.isEqual(paint) != true {
            context.coordinator.reapplyAppearance(paint: paint, appearance: appearance)
        }
        // 车牌号被改动时，前后牌照同步重绘（v203：PRO 走自家
        // 车牌贴图通道、底图是导入时缓存的原贴图；其余车型
        // 走图集通道）
        if context.coordinator.currentPlate != plate {
            if context.coordinator.modelKind == .arrizo8pro {
                // v207 二分：车牌装饰停用期间不重绘（plateMaterials
                // 本就为空），只同步 currentPlate 记账
                if SceneCarView.proPlateDecorationEnabled,
                   let img = context.coordinator.proPlateImage(text: plate) {
                    for mat in context.coordinator.plateMaterials { mat.diffuse.contents = img }
                }
            } else if let img = Self.plateAtlasImage(plate) {
                for mat in context.coordinator.plateMaterials { mat.diffuse.contents = img }
            }
            context.coordinator.currentPlate = plate
        }
        // 模型大小设置变更时同步到 pivot 缩放（Coordinator 内部按值去重）
        context.coordinator.setModelScale(Float(modelScale))
        // 演示覆盖变更时转发给 Coordinator 合并层（内部按值去重，变了才重算有效状态）
        context.coordinator.setDemoState(demoState)
        // v66：车辆真实状态 → 模型动画（Coordinator 合并演示覆盖后按有效值去重，同值 no-op）
        context.coordinator.applyModelState(modelState)
        // v79：车灯直连通道收尾——演示车灯值绕过快照/diff 直接落灯
        //（Coordinator 内部按值去重，变了才调 setLights；放在 applyModelState
        // 之后，让同一次更新里直连通道拥有最终话语权）
        context.coordinator.applyDemoLights(demoLights)
        // v224：一键启动直连通道（同车灯口径，内部按值去重）
        context.coordinator.applyDemoEngine(demoEngine)
        // 小组件用的本车模型渲染图：车漆/车牌/灯数量/姿态角度/真实
        // 状态变了才重渲（Coordinator 内部去重，没变不反复渲）
        context.coordinator.renderWidgetCarIfNeeded(
            modelURL: modelURL, paint: paint, plate: plate, appearance: appearance,
            lightCount: lightCount,
            yawDeg: widgetPoseYaw, pitchDeg: widgetPosePitch,
            state: modelState)
    }

    /// 深色背景下提一点环境光强，保证银车在黑底上不发暗
    private static func envIntensity(_ bg: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard bg.getRed(&r, green: &g, blue: &b, alpha: &a) else { return 0.38 }
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return lum < 0.45 ? 0.7 : 0.38
    }

    /// 组件车图机位（v140 车模姿态 → v141 改适配取景）：方位/俯仰
    /// 口径不变（方位 45° + yawDeg 全周，俯仰 16.96° + pitchDeg、
    /// 总俯仰钳 [4°, 48°]），但距离不再写死——由 WidgetCarRender
    /// .fittedCamera 按所选姿态下车身的投影范围反解，使任何角度下
    /// 车在画布里都居中、装满、大小一致（旧写死距离 5.588 在正面
    /// 姿态下车只占中间窄一条、两侧全是空白，组件里显示出来又小
    /// 又偏——Lu v141 截图实证）

    // MARK: 模型处理

    /// 归一化：最长边 → 4.4 单位，x/z 居中，底部贴地
    static func normalize(_ node: SCNNode) {
        let (minB, maxB) = node.boundingBox
        let size = SCNVector3(maxB.x - minB.x, maxB.y - minB.y, maxB.z - minB.z)
        let longest = max(size.x, size.z, 0.001)
        let scale = 4.4 / longest
        node.scale = SCNVector3(scale, scale, scale)
        node.position = SCNVector3(-(minB.x + maxB.x) / 2 * scale, -minB.y * scale, -(minB.z + maxB.z) / 2 * scale)
    }

    /// 材质是否带贴图（USD 导入后 diffuse.contents 为图片而非颜色）
    private static func hasTexture(_ mat: SCNMaterial) -> Bool {
        guard let c = mat.diffuse.contents else { return false }
        return !(c is UIColor)
    }

    /// 对单个材质施加外观分支规则（v72：从原 applyMaterials 拆出，供 Coordinator 的
    /// rebuildAppearance 对「以原始副本为底新建的材质」逐个调用）。
    /// 分类键 = 节点名 + 材质名（USDZ 的部件名在材质上，如 CarPaint / D_glass / tire / Rim），
    /// 分支顺序与判定沿原 applyMaterials（已用 usd-core 对全模型 103 个 mesh 逐个核过）；
    /// v74 仅在内饰组扩围：door_map 在 paint 之前截入内饰组、Interior_Map_1 改走预染色贴图。
    /// 带贴图的材质不覆盖 diffuse（贴图里有灯组、徽标、轮胎纹理），车漆改用 multiply 染色保留细节。
    /// 返回 true = 车漆材质（供 rebuild 收集 paintMaterials）。
    /// v73 起氛围灯不在这里落地：真实艾瑞泽8 是环绕式细光带（仪表台贯穿四门），
    /// 不是整面内饰发光——光带是独立几何 + 专用材质，由 Coordinator 的
    /// setupAmbientStrips / updateAmbientStrips 驱动，本函数不碰任何 emission。
    /// 车漆材质参数（v163）：按所选漆色查表——只有珍珠白是特例
    /// （低金属 + 清漆层，见 paint 分支注释），其余颜色返回全 App
    /// 一直在用的定版参数。按颜色分量比对（paint 一路传的都是
    /// PaintChoice.uiColor 的原值），不改任何调用链签名。
    private static func paintSpec(for paint: UIColor)
        -> (metalness: CGFloat, roughness: CGFloat, clearCoat: CGFloat, clearCoatRoughness: CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if paint.getRed(&r, green: &g, blue: &b, alpha: &a) {
            var pr: CGFloat = 0, pg: CGFloat = 0, pb: CGFloat = 0, pa: CGFloat = 0
            if PaintChoice.pearlWhite.uiColor.getRed(&pr, green: &pg, blue: &pb, alpha: &pa),
               abs(r - pr) < 0.004, abs(g - pg) < 0.004, abs(b - pb) < 0.004 {
                return (metalness: 0.08, roughness: 0.20, clearCoat: 1.0, clearCoatRoughness: 0.05)
            }
        }
        return (metalness: 0.85, roughness: 0.36, clearCoat: 0.0, clearCoatRoughness: 0.0)
    }

    private static func applyAppearance(to mat: SCNMaterial, nodeName: String, paint: UIColor,
                                        appearance: ModelAppearance) -> Bool {
        mat.lightingModel = .physicallyBased
        let key = nodeName + "|" + (mat.name ?? "").lowercased()
        if key.contains("glass") || key.contains("window") {
            // 太阳膜质感（Lu v68 定）：近黑、低金属——像贴了深色膜，
            // 不再是 0.25 的淡透光（实机看像没玻璃）。不透明度固定 0.92
            //（v89 删「玻璃膜深浅」设置项；appearance.glassTint 恒为默认值）。
            // v72 四件套一起写到新材质上：diffuse 近黑带蓝（alpha 保持 1）、
            // transparency = 钳制后的膜深、transparent 贴图清空、透明模式显式 .aOne；
            // isDoubleSided 沿 v66 起玻璃 clone 的口径（双面渲染，防某些角度玻璃消失）。
            mat.diffuse.contents = UIColor(red: 0.03, green: 0.04, blue: 0.05, alpha: 1)
            mat.metalness.contents = 0.2
            mat.roughness.contents = 0.06
            mat.transparency = CGFloat(min(max(appearance.glassTint, 0.55), 0.98))
            mat.transparent.contents = nil
            mat.transparencyMode = .aOne
            mat.isDoubleSided = true
        } else if key.contains("break") {
            // 刹车卡钳（v70）：breaks 材质（带刹车盘贴图），multiply 染色（原色 = 白不变）。
            // 必须排在 rim/hub 分支之前——卡钳节点名带 hub（hub_Brake_Disc_*），否则会被轮毂分支抢走
            if hasTexture(mat) {
                mat.multiply.contents = appearance.caliper.uiColor
            } else if appearance.caliper != .original {
                mat.diffuse.contents = appearance.caliper.uiColor
            }
            mat.metalness.contents = 0.35
            mat.roughness.contents = 0.45
            mat.transparency = 1.0
        } else if key.contains("tire") || key.contains("tyre") {
            if !hasTexture(mat) {
                mat.diffuse.contents = UIColor(white: 0.02, alpha: 1)
            }
            mat.metalness.contents = 0.0
            mat.roughness.contents = 0.95
            mat.transparency = 1.0
        } else if key.contains("rim") || key.contains("wheel") || key.contains("hub") {
            // 轮毂金属件：v224 起「轮毂颜色」设置整项移除、染色
            // 停用——本分支只占位拦截（防 hub 件落入后续 plastic /
            // paint 分支被二次改色），材质一律保持模型作者原样，
            // 不写任何参数。app.rimColor 已存值保留无害残留、
            // 不再被读取生效（appearance.rim 字段仅存续兼容）
        } else if key.contains("plastic") || key.contains("trim") || key.contains("black") {
            if !hasTexture(mat) {
                mat.diffuse.contents = UIColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
            }
            mat.metalness.contents = 0.1
            mat.roughness.contents = 0.55
            mat.transparency = 1.0
        } else if key.contains("seat") || key.contains("interior") || key.contains("door_map") {
            // 内饰组（v74）：座椅 seats_map、座舱 Interior_Map_1、车门内板 door_Map 同归内饰色。
            // door_Map 整张贴图都是门内板件（内饰板/扶手/音响罩/按键区，已离线核过，无外皮），
            // 此前被 paint 分支的 "door" 子串抢走，本版在 paint 之前截住、整张染内饰色。
            let matName = (mat.name ?? "").lowercased()
            if matName == "interior_map_1", appearance.interior != .original,
               let tinted = Coordinator.interiorTintTexture(for: appearance.interior) {
                // Interior_Map_1 不走材质级 multiply（v74）：A/B 柱饰板与顶棚侧轨跟座舱
                // 同属这一张贴图，multiply 会把柱子一起染了（Lu 定：柱子不改色）。
                // 改用包内预染色贴图 InteriorMap1-<rawValue>.jpg——已按 UV 掩膜逐像素算好，
                // 柱/轨区域保持原样、其余内饰区域已乘上对应色；此处 multiply 保持白色不叠乘。
                mat.diffuse.contents = tinted
                mat.multiply.contents = UIColor.white
            } else if hasTexture(mat) {
                // 内饰染色（v70）：multiply 染色，原色 = 白（不变）；
                // multiply 只能压暗/染色，深色内饰效果更明显。
                // 预染色贴图缺失/加载失败时 Interior_Map_1 也兜底回这条路，不崩。
                mat.multiply.contents = appearance.interior.uiColor
            } else {
                mat.diffuse.contents = UIColor(white: 0.07, alpha: 1)
            }
            // 氛围灯不在此发光（v73）：v72 曾把 emission 写在 Interior_Map_1 整张
            // 座舱贴图上，实机整舱红彤彤一片——真实艾瑞泽8 是环绕细光带，
            // 改由独立光带几何呈现（见 Coordinator.setupAmbientStrips）。
            mat.metalness.contents = 0.0
            mat.roughness.contents = 0.9
            mat.transparency = 1.0
        } else if key.contains("light") || key.contains("lamp") || key.contains("led") {
            // 灯组：原样保留贴图与颜色（发光分色由 rebuild 按节点名 token 另行写入，见 B）
            mat.metalness.contents = 0.1
            mat.roughness.contents = 0.4
            mat.transparency = 1.0
        } else if key.contains("paint") || key.contains("body") || key.contains("door") || key.contains("car") || key.contains("texture") {
            // 车漆：有贴图用 multiply 染色保细节，无贴图直接给漆色（paint 由用户所选官方色决定）
            if hasTexture(mat) {
                mat.multiply.contents = paint
            } else {
                mat.diffuse.contents = paint
            }
            // 珍珠白单独一套漆面参数（v163；v164 按 Lu「不够白」再提白）：
            // 原先与其它颜色共用金属度 0.85 / 粗糙度 0.36，近白色被压成
            // 灰金属感、看着像浅灰不像珍珠白。珍珠漆本体是珠光层 +
            // 清漆层：基色近纯白（Theme 珍珠白 0xFAFAF8）、金属度压低
            // 保住白色漫反射、粗糙度降低、再加满清漆（clearCoat）
            // 出珠光深度与高光。
            // 其余颜色参数一字不动（钻石银是 Lu 定版口径）。
            let spec = paintSpec(for: paint)
            mat.metalness.contents = spec.metalness
            mat.roughness.contents = spec.roughness
            mat.clearCoat.contents = spec.clearCoat
            mat.clearCoatRoughness.contents = spec.clearCoatRoughness
            mat.transparency = 1.0
            return true
        }
        // 未知材质：保留 USD 原样（diffuse/金属度/粗糙度都不动）
        return false
    }

    // MARK: 车牌（模型自带前后牌照框，名字含 chepai，与灯组共用 Texture_Map 图集）
    // 做法：不外挂面片（位置/比例全靠估算，两版都没贴准），而是把号牌直接画进图集的两个
    // 牌照区块，再把牌照框节点的材质换成这张改过的图集——位置、大小、朝向全是模型原生的。
    // 区块位置由模型 UV 实测：前牌 x15 y15 722×241、后牌 x17 y265 721×241（1024×1024 图集）。
    // 镜像关系已用原图集验证：前牌原字水平镜像、后牌原字垂直镜像，画时同样镜像，车上才正。

    /// 牌照设计（蓝牌白字）画到指定矩形内（调用方负责设置镜像变换）
    private static func drawPlateDesign(in rect: CGRect, text: String) {
        let path = UIBezierPath(roundedRect: rect.insetBy(dx: 4, dy: 4), cornerRadius: 26)
        UIColor(red: 0.02, green: 0.24, blue: 0.60, alpha: 1).setFill()
        path.fill()
        UIColor.white.setStroke()
        path.lineWidth = 9
        path.stroke()
        let display = text.isEmpty ? "苏U·5WX81" : text
        var fontSize: CGFloat = 150
        var attrs: [NSAttributedString.Key: Any] = [:]
        var textSize = CGSize.zero
        while fontSize > 30 {
            attrs = [.font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
                     .foregroundColor: UIColor.white]
            textSize = NSAttributedString(string: display, attributes: attrs).size()
            if textSize.width <= rect.width - 60 { break }
            fontSize -= 10
        }
        NSAttributedString(string: display, attributes: attrs)
            .draw(at: CGPoint(x: rect.midX - textSize.width / 2,
                              y: rect.midY - textSize.height / 2))
    }

    /// 把号牌画进图集（包内 TextureMapAtlas.jpg = 模型原图集）的两个牌照区块，返回整张改好的图集
    private static func plateAtlasImage(_ text: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: "TextureMapAtlas", withExtension: "jpg"),
              let base = UIImage(contentsOfFile: url.path) else { return nil }
        let size = CGSize(width: 1024, height: 1024)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            base.draw(in: CGRect(origin: .zero, size: size))
            let cg = ctx.cgContext
            // 前牌区块：水平镜像
            let front = CGRect(x: 15, y: 15, width: 722, height: 241)
            cg.saveGState()
            cg.translateBy(x: front.midX, y: front.midY)
            cg.scaleBy(x: -1, y: 1)
            cg.translateBy(x: -front.midX, y: -front.midY)
            drawPlateDesign(in: front, text: text)
            cg.restoreGState()
            // 后牌区块：垂直镜像
            let rear = CGRect(x: 17, y: 265, width: 721, height: 241)
            cg.saveGState()
            cg.translateBy(x: rear.midX, y: rear.midY)
            cg.scaleBy(x: 1, y: -1)
            cg.translateBy(x: -rear.midX, y: -rear.midY)
            drawPlateDesign(in: rear, text: text)
            cg.restoreGState()
        }
    }

    /// 找到模型自带的牌照框节点（名字含 chepai），把它们的材质换成「画了号牌的图集」。
    /// 返回换好的材质，供车牌号变更时重绘。
    static func applyPlateTexture(to pivot: SCNNode, text: String) -> [SCNMaterial] {
        guard let img = plateAtlasImage(text) else { return [] }
        var mats: [SCNMaterial] = []
        pivot.enumerateChildNodes { node, _ in
            guard let geo = node.geometry,
                  (node.name ?? "").lowercased().contains("chepai") else { return }
            let cloned = geo.materials.map { src -> SCNMaterial in
                let m = src.copy() as! SCNMaterial
                m.diffuse.contents = img
                m.multiply.contents = UIColor.white // 牌照不随车漆染色
                m.metalness.contents = 0.1
                m.roughness.contents = 0.6
                return m
            }
            geo.materials = cloned
            mats.append(contentsOf: cloned)
        }
        return mats
    }

    // MARK: PRO 精修（v203：玻璃透度 / 自绘车牌）

    /// 材质贴图内容取图（v205 白名单收口，v208 修正归因）：
    /// 只认 UIImage / CGImage 两支。String / URL / Data 三
    /// 支已删——理由是模型代码不该对导入器给的值做
    /// Data(contentsOf:) / UIImage(contentsOfFile:) 这类同
    /// 步 IO（与闪退无关，v204 的「URL 分支」归因是误判）。
    /// v204 起切 PRO 闪退的真凶（三份 .ips 实证）是本函数
    /// 的 CGImage 直包分支：PRO 玻璃材质的 diffuse.contents
    /// 是 USD 导入器给出的 CGImage，直接 UIImage(cgImage:)
    /// 重包装时被 iOS 27 的 UIKit 断言拒绝
    /// （NSInternalInconsistencyException → abort）。故
    /// CGImage 一律先光栅化（自建上下文重绘）再包，永远不
    /// 直包导入器的 CGImage；取不到图返回 nil，调用方走
    /// 既有合成兜底
    static func image(fromContents contents: Any?) -> UIImage? {
        switch contents {
        case let img as UIImage:
            return img
        case let cg as CGImage:
            let w = cg.width, h = cg.height
            guard w > 0, h > 0,
                  let ctx = CGContext(data: nil, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
            guard let out = ctx.makeImage() else { return nil }
            return UIImage(cgImage: out)
        default:
            return nil
        }
    }

    /// PRO 玻璃透度对齐（v203）：Lu 反馈 PRO 玻璃太透。实测
    /// 数据：PRO 玻璃贴图（T_Ext_Glass.png 256²）alpha 均值
    /// 0.645、分布 0.22–0.95（离线实测）；艾瑞泽8 玻璃是
    /// 0.92 不透明的近黑膜（applyAppearance 玻璃分支定版：
    /// diffuse 近黑 + transparency 0.92 + .aOne）。本函数只
    /// 动透度：把 PRO 贴图的 alpha 重映射到均值 0.92（图内
    /// 分布即 alpha 用法原样保留），diffuse 与 transparent
    /// 两处同换（导入器把 alpha 落在哪条通道上不确定，两边
    /// 同图才确定生效）；transparency 标量归 1、模式对齐
    /// .aOne。贴图 RGB、金属度 0.8 / 粗糙度 0 等作者参数
    /// 一律不动
    static func applyProGlassOpacity(to mat: SCNMaterial) {
        if let img = image(fromContents: mat.diffuse.contents),
           let remapped = proGlassRemappedImage(img) {
            mat.diffuse.contents = remapped
            mat.transparent.contents = remapped
        }
        mat.transparency = 1.0
        mat.transparencyMode = .aOne
    }

    /// 瑞虎8 PRO 玻璃保真（v222）：与 applyProGlassOpacity 同款
    /// 的双通道保险（diffuse / transparent 同图、transparency
    /// 归 1、.aOne），但不做 alpha 重映射——虎八玻璃贴图是
    /// 作者原生的深色玻璃观感（RGB 均值近黑、alpha 均值
    /// 0.283、金属 0.813 / 粗糙 0），PRO 的 0.92 均值标准是按
    /// 艾瑞泽8 PRO 自家贴图（alpha 均值 0.645）标定的，套到
    /// 虎八头上会把玻璃抬成近不透明的浅色镜面板（Lu v221
    /// 实机截图实证）。故虎八只落原图、作者参数整组保留；
    /// 艾瑞泽8 PRO 仍走 applyProGlassOpacity 原路，一字不动
    static func applyProGlassAuthored(to mat: SCNMaterial) {
        // v223：虎款玻璃无贴图（作者口径 = 深色 factor +
        // opacity 0.7 常量），取不到图时整段跳过——导入器落
        // 下的 authored 透度原样保留，绝不把 transparency
        // 标量强行归 1（那会把无贴图玻璃抬成不透明）。虎八
        // PRO 玻璃恒有贴图，本函数的既有行为一字不变
        if let img = image(fromContents: mat.diffuse.contents) {
            mat.diffuse.contents = img
            mat.transparent.contents = img
            mat.transparency = 1.0
            mat.transparencyMode = .aOne
        }
    }

    /// 虎款内饰图集材质名判定（v228）：座椅 seat_map_c /
    /// 门板 door_map_c / 中控 zhongkong_map_c / inner 系
    /// 图集材质——官网口径均为 MeshBasicMaterial（无光照、
    /// 贴图直出），双色内饰（橙棕 + 黑）全烘焙在图集里。
    /// 仅 tiggo8 命中（材质名是虎款模型自带的命名）
    static func isTigerInteriorAtlas(_ name: String) -> Bool {
        name.contains("seat_map") || name.contains("door_map")
            || name.contains("zhongkong") || name.contains("inner_map")
            || name.contains("_inner")
    }

    /// v205：首页主线程导入回合与组件渲染队列都会走到玻璃
    /// 重映射，静态缓存读写加锁收口（重活在锁外算，最坏
    /// 情况重复算一次，不互相踩）
    private static let proGlassCacheLock = NSLock()
    private static var proGlassCache: (source: UIImage, result: UIImage)?

    /// 玻璃 alpha 仿射重映射 a' = k·a + (1−k)：k 按源图实测
    /// 均值现解、使映射后均值 = 0.92（源均值 0.645 时
    /// k ≈ 0.225，映射后 alpha 带 0.82–0.99，分布形状不
    /// 变）；均值已 ≥ 0.92 时原样返回。RGB 按 a'/a 同步缩
    /// 放——预乘空间里保持未预乘颜色不变。结果按源图实例
    /// 缓存（同一模型只算一次）
    static func proGlassRemappedImage(_ src: UIImage) -> UIImage? {
        proGlassCacheLock.lock()
        let cached = proGlassCache
        proGlassCacheLock.unlock()
        if let cached, cached.source === src { return cached.result }
        guard let cg = src.cgImage else { return nil }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return nil }
        // 画布由系统分配缓冲（行宽可能带填充，索引一律走
        // ctx.bytesPerRow，不假设 w*4）
        guard let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let base = ctx.data
        else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        let bpr = ctx.bytesPerRow
        let ptr = base.bindMemory(to: UInt8.self, capacity: bpr * h)
        var sum = 0.0
        for row in 0..<h {
            for col in 0..<w { sum += Double(ptr[row * bpr + col * 4 + 3]) }
        }
        let mean = sum / Double(w * h) / 255.0
        guard mean > 0.01, mean < 0.92 else { return src }
        let k = min(max((1 - 0.92) / (1 - mean), 0.05), 1)
        let lift = (1 - k) * 255
        for row in 0..<h {
            for col in 0..<w {
                let i = row * bpr + col * 4
                let a = Double(ptr[i + 3])
                let na = k * a + lift
                if a > 0.5 {
                    let s = na / a
                    ptr[i] = UInt8(min(255, Double(ptr[i]) * s))
                    ptr[i + 1] = UInt8(min(255, Double(ptr[i + 1]) * s))
                    ptr[i + 2] = UInt8(min(255, Double(ptr[i + 2]) * s))
                }
                ptr[i + 3] = UInt8(na.rounded())
            }
        }
        guard let outCG = ctx.makeImage() else { return nil }
        let result = UIImage(cgImage: outCG)
        proGlassCacheLock.lock()
        proGlassCache = (src, result)
        proGlassCacheLock.unlock()
        return result
    }

    /// PRO 原车牌贴图（底图）缓存：同一模型文件只取一次，
    /// 后续重绘（车牌号变更）都以它为底，不在已画图上叠画
    /// v206：与 proGlassCache 同款加锁——这份缓存被首页主
    /// 线程回合与组件 renderQueue 并发读写，此前无锁，是
    /// 代码里能指名的真实竞态（审计判断）；读/写都过锁，
    /// 提取重活在锁外做（最坏重复取一次，不阻塞）
    private static let proPlateBaseCacheLock = NSLock()
    private static var proPlateBaseCache: UIImage?

    private static func cachedProPlateBase() -> UIImage? {
        proPlateBaseCacheLock.lock()
        defer { proPlateBaseCacheLock.unlock() }
        return proPlateBaseCache
    }

    private static func storeProPlateBase(_ img: UIImage) {
        proPlateBaseCacheLock.lock()
        proPlateBaseCache = img
        proPlateBaseCacheLock.unlock()
    }

    /// PRO 车牌节点名（USD prim 名，导入后即节点名，文件
    /// 侧实证：/root/Car/Car_Body/Body_External/Body_Plate
    /// 与 /root/Car/Car_Trunk/Trunk_Body/Trunk_Body_External
    /// /Trunk_Body_Plate，均为 Xform、网格挂其下）。v204 起
    /// 车牌定位一律走节点名，不再依赖导入后的材质命名
    private static let proPlateNodeNames: Set<String> = ["Body_Plate", "Trunk_Body_Plate"]

    /// 收集 PRO 车牌几何（命中节点自身 + 其全部子孙的几
    /// 何，去重）。返回（命中节点数, 几何数组）
    static func proPlateGeometries(from root: SCNNode)
        -> (nodes: Int, geos: [SCNGeometry]) {
        var nodes = 0
        var geos: [SCNGeometry] = []
        var seen = Set<ObjectIdentifier>()
        root.enumerateChildNodes { node, _ in
            guard let name = node.name,
                  proPlateNodeNames.contains(name) else { return }
            nodes += 1
            var targets: [SCNNode] = [node]
            node.enumerateChildNodes { sub, _ in targets.append(sub) }
            for t in targets {
                guard let g = t.geometry,
                      seen.insert(ObjectIdentifier(g)).inserted else { continue }
                geos.append(g)
            }
        }
        return (nodes, geos)
    }

    /// 从模型树里取 PRO 车牌原贴图（车牌几何首个材质的
    /// diffuse）；缓存命中直接返回。取不到时返回 nil 并把
    /// contents 的实际类型打进系统日志（NSLog），供下次
    /// 排查定性——v203 在此处静默失败、无据可查
    static func proPlateBaseImage(from root: SCNNode) -> UIImage? {
        if let cached = cachedProPlateBase() { return cached }
        let (_, geos) = proPlateGeometries(from: root)
        guard let geo = geos.first, let mat = geo.materials.first else {
            NSLog("[proplate] base: no plate geometry found")
            return nil
        }
        if let img = image(fromContents: mat.diffuse.contents) {
            storeProPlateBase(img)
            return img
        }
        NSLog("[proplate] base: diffuse.contents type=%@",
              String(describing: type(of: mat.diffuse.contents as Any)))
        return nil
    }

    /// 合成兜底底图（v204）：原贴图万一仍取不到，按文件侧
    /// 实测版式程序生成一张 512×512 底图（黑底 + 牌带
    /// x 4–506 / y 182–327），保证自绘号牌无论如何能落地。
    /// 牌带填标准车牌蓝（v209）：底图永远只是 proPlateImage
    /// 的画布、牌带会被整幅重绘，这里填蓝只为兜底口径与
    /// 成品一致。正常路径（取到原图）不走这里
    static func proPlateSyntheticBase() -> UIImage {
        let size = CGSize(width: 512, height: 512)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let band = CGRect(x: 4, y: 182, width: 503, height: 146)
            UIColor(red: 0.0, green: 104.0 / 255.0, blue: 183.0 / 255.0,
                    alpha: 1).setFill()
            ctx.fill(band)
        }
    }

    /// PRO 自绘车牌（v209 改真实蓝牌样式）：在原贴图
    /// 512×512 的牌带区域（x 4–506 / y 182–327，文件侧实测
    /// 的原黄牌全幅，含末行末列）整幅重绘标准蓝牌——蓝底
    /// （车牌蓝 + 轻微竖向渐变）+ 白色内边框 + 白字号码，
    /// 不再沿用模型自带的黄牌展示底、也不留左侧标区，号
    /// 码居中撑满整牌（真实车牌无 logo）。字号以「撑满」
    /// 标定：系统窄体粗字（真实车牌的窄体比例），字形高
    /// 约牌带高 74%、整串宽约牌带宽 88%（横向缩放钳
    /// [0.62, 1.12] 吸收串长差异），分隔点「·」保留。号牌
    /// 来源与艾瑞泽8 同一 plate 入参。
    /// 方向（v204 更正，v209 沿用）：v202 文件侧已把 UV 的
    /// V 翻正，图像空间与车上方向一致，字正向落图（离线
    /// PIL 复刻 v209-check 已验：蓝底白字、字撑满、无出
    /// 界、黄边零残留）
    static func proPlateImage(text: String, base: UIImage) -> UIImage {
        let size = CGSize(width: 512, height: 512)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            base.draw(in: CGRect(origin: .zero, size: size))
            let cg = ctx.cgContext
            let band = CGRect(x: 4, y: 182, width: 503, height: 146)
            // 蓝底：整幅覆盖牌带（原牌四角近直角，不做圆角
            // 裁切，否则四角会露出原黄牌的抗锯齿边）
            cg.saveGState()
            UIBezierPath(rect: band).addClip()
            let top = UIColor(red: 0.0, green: 104.0 / 255.0,
                              blue: 183.0 / 255.0, alpha: 1)
            let bottom = UIColor(red: 0.0, green: 70.0 / 255.0,
                                 blue: 145.0 / 255.0, alpha: 1)
            if let grad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [top.cgColor, bottom.cgColor] as CFArray,
                locations: [0.0, 1.0]) {
                cg.drawLinearGradient(
                    grad, start: CGPoint(x: band.midX, y: band.minY),
                    end: CGPoint(x: band.midX, y: band.maxY), options: [])
            }
            cg.restoreGState()
            // 白色内边框
            let border = UIBezierPath(
                roundedRect: band.insetBy(dx: 6, dy: 6), cornerRadius: 4)
            UIColor.white.setStroke()
            border.lineWidth = 4
            border.stroke()
            // 白字撑满：字号由字形高目标反推（汉字字形墨迹
            // 高 ≈ 0.88 × 字号；纯拉丁串改用 capHeight 口径）
            let display = text.isEmpty ? "苏U·5WX81" : text
            let targetGlyphH = band.height * 0.74
            let targetW = band.width * 0.88
            let hasCJK = display.unicodeScalars.contains {
                (0x4E00...0x9FFF).contains($0.value)
            }
            var fontSize = targetGlyphH / 0.88
            if !hasCJK {
                let probe = UIFont.systemFont(ofSize: 100, weight: .bold,
                                              width: .condensed)
                fontSize = targetGlyphH / (probe.capHeight / 100)
            }
            let font = UIFont.systemFont(ofSize: fontSize, weight: .bold,
                                         width: .condensed)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: UIColor.white]
            let astr = NSAttributedString(string: display, attributes: attrs)
            let textSize = astr.size()
            let sx = min(1.12, max(0.62, targetW / textSize.width))
            cg.saveGState()
            cg.translateBy(x: band.midX, y: band.midY)
            cg.scaleBy(x: sx, y: 1)
            astr.draw(at: CGPoint(x: -textSize.width / 2,
                                  y: -textSize.height / 2))
            cg.restoreGState()
        }
    }

    /// PRO 自绘车牌装饰总开关。v207 曾置 false 做二分，
    /// 随后三份 .ips 实证真凶是玻璃取图的 CGImage 直包
    /// （见 image(fromContents:) 注释），车牌无罪——v208
    /// 随光栅化修复回开。关闭时所有调用点跳过
    /// applyProPlateTexture（代码保留不删），PRO 车牌显示
    /// 模型自带 v3 贴图
    static let proPlateDecorationEnabled = true

    /// PRO 自绘车牌落地（v204 改按节点名定位）：命中
    /// Body_Plate（前）/ Trunk_Body_Plate（后，后者在后备
    /// 箱动画组内）两个节点，取其自身与子孙的几何，逐几何
    /// 把材质克隆后只换 diffuse 为「原贴图 + 号牌字」——只
    /// 换材质，节点与变换一律不动（后牌随后备箱动画组照
    /// 常开合）。v203 按材质名 M_Ext_Plate 匹配，真机零命
    /// 中（车牌纹丝没动）：导入后的材质命名/贴图内容类型
    /// 都不可靠，节点名是文件侧实证过的稳定锚点。底图取
    /// 不到时走合成兜底（版式实测值），保证号牌必落地；
    /// 命中数打系统日志（NSLog）自检。返回换好的材质，
    /// 供车牌号变更时重绘（updateUIView 经
    /// Coordinator.proPlateImage 以缓存底图重画、只换
    /// diffuse.contents）
    static func applyProPlateTexture(to pivot: SCNNode, text: String) -> [SCNMaterial] {
        let base: UIImage
        if let extracted = proPlateBaseImage(from: pivot) {
            base = extracted
        } else {
            // 兜底底图同样进缓存：重绘时 proPlateBaseImage
            // 若再对已换材质的活树取图，会把画好的图当底图
            // 缓存下来、越改越叠——先把干净兜底钉进缓存
            let synthetic = proPlateSyntheticBase()
            storeProPlateBase(synthetic)
            base = synthetic
            NSLog("[proplate] base fell back to synthetic")
        }
        let drawn = proPlateImage(text: text, base: base)
        let (hitNodes, geos) = proPlateGeometries(from: pivot)
        var mats: [SCNMaterial] = []
        for geo in geos {
            let cloned = geo.materials.map { src -> SCNMaterial in
                let m = src.copy() as! SCNMaterial
                m.diffuse.contents = drawn
                m.multiply.contents = UIColor.white // 牌照不随车漆染色
                return m
            }
            geo.materials = cloned
            mats.append(contentsOf: cloned)
        }
        NSLog("[proplate] apply hitNodes=%ld geoms=%ld", hitNodes, geos.count)
        return mats
    }

    // MARK: 程序生成贴图（环境 / 地面 / 接触阴影）

    private static func gradientImage(size: CGSize, stops: [(CGFloat, UIColor)]) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let colors = stops.map { $0.1.cgColor } as CFArray
            let locations = stops.map { $0.0 }
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
                ctx.cgContext.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0),
                                                 end: CGPoint(x: 0, y: size.height), options: [])
            }
        }
    }

    static func environmentImage() -> UIImage {
        // v173 三面柔光环境（Lu 定：车身只反射光线、不反射灯盏）：
        // 旧版是暗底 + 一条窄亮带，亮带会在车顶/引擎盖上映出一条
        // 明确的「灯带」形状。新版 1024×512 等距圆柱图：暗色影棚
        // 底 + 正/左/右三个大面积径向柔光团（约 120° 方位间隔、
        // 边缘全羽化、彼此交叠）+ 顶部一团宽 glow——漆面只留下
        // 宽而软的光泽起伏，没有任何灯具形状。柔光团横向按周期
        // 各画三份，保证等距图接缝处连续
        let size = CGSize(width: 1024, height: 512)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let space = CGColorSpaceCreateDeviceRGB()
            let baseColors = [
                UIColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 1).cgColor,
                UIColor(red: 0.13, green: 0.15, blue: 0.18, alpha: 1).cgColor,
                UIColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1).cgColor,
                UIColor(white: 0.02, alpha: 1).cgColor,
            ] as CFArray
            if let base = CGGradient(colorsSpace: space, colors: baseColors,
                                     locations: [0.0, 0.45, 0.68, 1.0]) {
                cg.drawLinearGradient(base, start: CGPoint(x: 0, y: 0),
                                      end: CGPoint(x: 0, y: size.height), options: [])
            }
            func softGlow(center: CGPoint, radius: CGFloat, alpha: CGFloat) {
                let colors = [
                    UIColor(red: 0.93, green: 0.96, blue: 1.0, alpha: alpha).cgColor,
                    UIColor(red: 0.93, green: 0.96, blue: 1.0, alpha: 0).cgColor,
                ] as CFArray
                guard let grad = CGGradient(colorsSpace: space, colors: colors,
                                            locations: [0.0, 1.0]) else { return }
                cg.drawRadialGradient(grad, startCenter: center, startRadius: 0,
                                      endCenter: center, endRadius: radius,
                                      options: [.drawsAfterEndLocation])
            }
            // 顶部宽 glow（漫射天光感）
            softGlow(center: CGPoint(x: 512, y: -80), radius: 470, alpha: 0.30)
            // 正 / 左 / 右三团柔光（高度约在地平线之上 35°）
            for cx in [170.0, 512.0, 854.0] as [CGFloat] {
                for dx in [-1024.0, 0.0, 1024.0] as [CGFloat] {
                    softGlow(center: CGPoint(x: cx + dx, y: 150),
                             radius: 330, alpha: 0.50)
                }
            }
        }
    }

    private static func radialImage(size: CGSize, center: UIColor, edge: UIColor) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let colors = [center.cgColor, edge.cgColor] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                ctx.cgContext.drawRadialGradient(grad, startCenter: c, startRadius: 0,
                                                 endCenter: c, endRadius: size.width / 2, options: [])
            }
        }
    }

    private static func groundImage() -> UIImage {
        // 边缘淡出到全透明：地面与页面底色无缝衔接，不再出现矩形边
        radialImage(size: CGSize(width: 512, height: 512),
                    center: UIColor(red: 0.74, green: 0.72, blue: 0.70, alpha: 1),
                    edge: UIColor(red: 0.702, green: 0.682, blue: 0.659, alpha: 1))
    }

    static func shadowBlobImage() -> UIImage {
        radialImage(size: CGSize(width: 256, height: 128),
                    center: UIColor(white: 0, alpha: 0.30),
                    edge: UIColor(white: 0, alpha: 0))
    }

    // MARK: Coordinator（横向自转 + 手动横向拖动 + 单击切换控制层）

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// 单击车模（v118）→ 请 HomeView 切换控制层展开/收起（updateUIView 注入）
        var onModelTap: (() -> Void)?
        /// 双指双击车模（隐藏入口）→ 请 HomeView 进入演示模式（makeUIView 注入）
        var onDemoRequest: (() -> Void)?
        /// v153：本场模型的车型（makeUIView / prepareWidgetPivot 按所载
        /// 模型注入）。rig（车门/车窗/天窗/后备箱/引擎盖/车灯/氛围灯
        /// 光带）按艾瑞泽8 的分件建置；v157 起车型恒为艾瑞泽8，
        /// 下方各处按 kind 的门控恒走艾瑞泽8 分支
        var modelKind: CarModelKind = .arrizo8
        /// 四轮中心（模型局部坐标 = USD 原始世界坐标，usd-core 实测 hub_tire
        /// 合并网格按 x 符号拆半求得；左 = +X——lf_door 在 +X 侧实测；
        /// 顺序 [左前, 右前, 左后, 右后]，前轴 z +1.45 / 后轴 z −1.31）
        private static let wheelCenters: [SCNVector3] = [
            SCNVector3(0.790, 0.34, 1.453), SCNVector3(-0.791, 0.34, 1.452),
            SCNVector3(0.791, 0.34, -1.312), SCNVector3(-0.791, 0.34, -1.313)]
        /// 轮胎半径（模型局部坐标，同次实测：直径 ≈ 0.686）
        private static let wheelRadius: Float = 0.343

        /// 首页静止构图的基准相机位（3/4 视角；控制层展开时在此基础上
        /// 整体下移取景，见 setLift——pos/target 同步平移、偏移向量不变，
        /// 俯仰/捏合的既有数学全部不受影响）
        private static let homeRestPos = SCNVector3(4.29, 2.70, 4.29)
        private static let homeRestTarget = SCNVector3(0, -0.8, 0)
        /// 当前视角的默认相机位（捏合缩放以此为基准，松手弹回这里；
        /// 随控制层展开进度由 setLift 维护为平移后的值）
        private var restPos = SCNVector3(4.29, 2.70, 4.29)
        private var restTarget = SCNVector3(0, -0.8, 0)
        private var restUp = SCNVector3(0, 1, 0)
        /// 控制层展开进度（v118，0 收起 / 1 展开）：模型 scale 乘
        /// (1 − 0.12p) 缩小、相机取景下移 0.35p 世界单位（车在画面里
        /// 上移）。v119 回调（Lu 实机：v118 的 0.65 下移 + ×0.85 缩小
        /// 叠加过高的控制层，展开后整车被顶出画面看不见）：平移收到
        /// 0.35、缩放到 ×0.88，配合 v119 紧凑控制层（总高约 350pt），
        /// 展开态整车完整落在状态卡与控制层之间的带内。
        /// v120 平滑化（Lu 实机：点按切换时车模大小一跳一跳）：liftP
        /// 是平滑后的当前值、只由场景侧 DisplayLink 逐帧推进
        /// （liftTick）；setLift 只记目标 liftTarget，与 SwiftUI 侧
        /// layerProgress 的步进下发彻底解耦
        private var liftP: Float = 0
        /// setLift 记下的目标值（0 收起 / 1 展开）
        private var liftTarget: Float = 0
        /// 相机手势（拖动旋转 / 捏合）进行中：平滑器不直接写相机
        /// （手势自己按 rest 基准写，lift 是 pos/target 等量平移、
        /// 相对偏移不变，手势写出的相机自动跟随漂移，不打架）
        private var cameraGestureActive = false
        /// （v204：v203 的手势期渲染降级动态切换已整体拆
        /// 除——切换触发重栅格化、手势一动画面先跳一帧。
        /// PRO 的降载规格改在 makeUIView 建视图时静态定版，
        /// 手势路径不再碰任何视图渲染参数）
        /// 手势松手恢复事务（SCNTransaction 0.55 / 0.35s）的截止
        /// 时刻：此前平滑器不写相机，免得逐帧落位与事务动画抢相机
        private var cameraRestoreUntil: TimeInterval = 0
        private var liftLink: CADisplayLink?
        private lazy var liftLinkProxy: LiftLinkProxy = {
            let proxy = LiftLinkProxy()
            proxy.owner = self
            return proxy
        }()

        /// DisplayLink 弱引用转发（CADisplayLink 强持 target，
        /// Coordinator 直接当 target 会循环引用）
        private final class LiftLinkProxy: NSObject {
            weak var owner: Coordinator?
            @objc func tick(_ link: CADisplayLink) { owner?.liftTick(link) }
        }

        /// 展开进度 p 下的静止相机位：基准位整体下移 0.35p（pos 与
        /// target 同步平移 = 纯取景平移，车仍贴地、不悬空）
        private func liftedRest(_ p: Float) -> (pos: SCNVector3, target: SCNVector3) {
            let dy = -0.35 * p
            return (SCNVector3(Self.homeRestPos.x, Self.homeRestPos.y + dy, Self.homeRestPos.z),
                    SCNVector3(Self.homeRestTarget.x, Self.homeRestTarget.y + dy, Self.homeRestTarget.z))
        }

        /// 控制层展开进度下发（updateUIView 调用）：v120 起只记
        /// 目标值并启动逐帧平滑（liftTick），不再立即落位——
        /// SwiftUI 侧 layerProgress 是步进式下发的，立即落位会让
        /// 车模大小与位置一跳一跳（Lu 实测）
        func setLift(_ p: Float) {
            let v = min(max(p, 0), 1)
            guard v != liftTarget else { return }
            liftTarget = v
            if liftLink == nil {
                let link = CADisplayLink(target: liftLinkProxy,
                                         selector: #selector(LiftLinkProxy.tick(_:)))
                link.preferredFramesPerSecond = 120
                link.add(to: .main, forMode: .common)
                liftLink = link
            }
        }

        /// 逐帧平滑（主线程 DisplayLink）：指数趋近目标，τ = 0.11s
        /// → 约 0.4s 收敛，与控制层弹簧（response 0.42）观感同拍，
        /// 收敛后停表。rest 基准与模型 scale 每帧按平滑值更新；
        /// 相机本体只在无手势、无松手恢复事务时由这里落位。自转
        /// 是 pivot 上的 SCNAction，与本平滑器互不相干
        fileprivate func liftTick(_ link: CADisplayLink) {
            let dt = Float(min(max(link.targetTimestamp - link.timestamp, 0.001), 0.05))
            let k = 1 - expf(-dt / 0.11)
            var v = liftP + (liftTarget - liftP) * k
            if abs(liftTarget - v) < 0.0015 { v = liftTarget }
            liftP = v
            let rest = liftedRest(v)
            restPos = rest.pos
            restTarget = rest.target
            if !cameraGestureActive, CACurrentMediaTime() > cameraRestoreUntil,
               let cam = cameraNode {
                Self.setCamera(cam, position: rest.pos, target: rest.target, up: restUp)
            }
            applyModelScale()
            if v == liftTarget {
                link.invalidate()
                liftLink = nil
            }
        }
        weak var cameraNode: SCNNode?
        private weak var carPivot: SCNNode?
        weak var scnView: SCNView?

        // MARK: 空调面板（v114 面板落位 / v118 迁入首页控制层 / v119 生长式）
        //
        // v111–v113 的控制页钻入（flyInteriorCamera 单段弧线 + 内饰
        // 玻璃/打光切换 + 本场景 InteriorCoordinator 气流/环视）经 Lu
        // 22:00 改定全部拆除。空调页（ACView / InteriorSceneView）的
        // 内饰视角是另一套，不受影响。
        // v119（Lu 定）：面板改从「空调」瓷砖里生长出来占满控制层、
        // 按钮组全隐，收起缩回瓷砖（HomeView 的 matchedGeometry）；
        // v114–v118 的「九宫格上方常设槽位」正式作废。本场景只保留
        // 单击落法对账：面板打开时场景单击 = 点空白收面板（面板是
        // SwiftUI 浮层、点不到场景层）。

        /// 空调面板是否打开（updateUIView 注入，handleTap 据此分流）
        var acPanelOpen = false
        /// 面板打开时场景单击的回调（HomeView 注入：收起面板）
        var onBlankTap: (() -> Void)?

        /// 车漆材质（车身颜色变更时同步换色）与前后牌照材质（车牌号变更时同步重绘）
        var paintMaterials: [SCNMaterial] = []
        var plateMaterials: [SCNMaterial] = []
        var currentPlate: String = ""
        /// 当前背景色对应的环境光基准强度（updateUIView 据此设环境反射强度）
        var baseEnvIntensity: CGFloat = 0.38
        /// 灯光设置（v173 三面漫射）：正/左/右/顶部方向光 + 轮廓光
        /// 节点（makeUIView 注入），强度由 applyLightCount 按档开关；
        /// 已落地档位（-1 = 尚未落地）
        var frontNode: SCNNode?
        var leftNode: SCNNode?
        var rightNode: SCNNode?
        var topNode: SCNNode?
        var rimNode: SCNNode?
        var appliedLightCount = -1
        /// 车模转速（v210）：当前档位 raw（off/slow/medium/fast，
        /// makeUIView 注入、applyRotateSpeed 更新）与「自转应转」
        /// 记账——startAutoRotate 置真、手势拖动置假（松手经
        /// startAutoRotate 恢复）；档位切换时据此决定是否当场
        /// 重启自转动作
        var rotateSpeed: String = "medium"
        private var spinWanted = false
        private var yaw: Float = 0
        private var lastPanEnd: Date = .distantPast
        /// 开场驶入（Lu v40）：启动动画结束后车从右侧驶入，停稳才开始自转；只播一次
        private var introPlayed = false
        private var introObserver: NSObjectProtocol?
        /// 小组件模型渲染图：归一化后的模型原位（克隆渲染时复位用，避开自转/驶入的实时变换）
        private var homePosition = SCNVector3(0, 0, 0)
        private var lastRenderPaint: UIColor?
        private var lastRenderPlate: String?
        /// v153：组件图去重键纳入所选模型——只换展示车型（其余参数
        /// 不变）时也必须重渲，否则组件上还是旧车型的图
        private var lastRenderModelURL: URL?
        private var lastRenderLightCount: Int?
        /// 组件车图姿态去重（v140）：上次重渲用的方位 / 俯仰增量
        private var lastRenderYaw: Double?
        private var lastRenderPitch: Double?
        /// 组件车图状态去重（v142）：上次重渲用的真实状态快照——状态
        /// 本身就是签名，车况有新数据且状态变了才重渲（Equatable 全等比对）
        private var lastRenderState: CarModelState?
        /// 入场收尾标记（v147）：playIntro 播完或被 cancelIntro 取消才置真。
        /// 未置真期间 renderWidgetCarIfNeeded 只把最新参数存进
        /// pendingWidgetRender 挂起、不真渲——组件车图离屏重渲是同步
        /// 主线程重活（重载 USDZ 建场 + 新 SCNRenderer 两次 960×600
        /// MSAA 快照 + PNG 编码），冷启动首份车况恰在入场窗内到达时
        /// 它会在滑行中段把主线程堵死数百毫秒、画面冻住一拍（Lu
        /// v146 实测「开出来中间会停顿一下」的根因）。收尾时由
        /// flushPendingWidgetRender 用最新参数补渲一次。
        private var introCompleted = false
        private var pendingWidgetRender: (modelURL: URL, paint: UIColor, plate: String,
                                          appearance: ModelAppearance, lightCount: Int,
                                          yawDeg: Double, pitchDeg: Double,
                                          state: CarModelState)?
        /// 组件车图稳定窗调度（v149）：入场之后状态连续变化时（动态
        /// 跟随），重渲请求先攒进 pendingWidgetRender、只排一个静默
        /// 窗的 DispatchWorkItem——窗内再来新状态就顺延，静默满
        /// 0.9s 才用最新参数渲一次；攒批上限 4s（自第一笔挂起计），
        /// 到顶立即渲，防长跟随里组件图无限期不更新
        private var widgetRenderWork: DispatchWorkItem?
        private var widgetRenderPendingSince: Date?

        /// 手动设定相机位置与朝向：由 position/target/up 唯一确定旋转矩阵。
        /// 不用 look(at:)——它对相机节点的 localFront 约定在 v9 把相机转得背对场景（看不到车），
        /// 且正上方时 up 歧义会把滚转带进正常视角。手动基向量构造无歧义。
        static func setCamera(_ cam: SCNNode, position: SCNVector3, target: SCNVector3, up: SCNVector3) {
            func sub(_ a: SCNVector3, _ b: SCNVector3) -> SCNVector3 {
                SCNVector3(a.x - b.x, a.y - b.y, a.z - b.z)
            }
            func cross(_ a: SCNVector3, _ b: SCNVector3) -> SCNVector3 {
                SCNVector3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
            }
            func norm(_ a: SCNVector3) -> SCNVector3 {
                let l = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
                return SCNVector3(a.x / l, a.y / l, a.z / l)
            }
            let z = norm(sub(position, target))   // 相机 +Z：由目标指向相机（视线反方向）
            let x = norm(cross(up, z))            // 相机 +X（右）
            let y = cross(z, x)                   // 相机 +Y（屏幕上）
            var m = SCNMatrix4()
            m.m11 = x.x; m.m12 = x.y; m.m13 = x.z; m.m14 = 0
            m.m21 = y.x; m.m22 = y.y; m.m23 = y.z; m.m24 = 0
            m.m31 = z.x; m.m32 = z.y; m.m33 = z.z; m.m34 = 0
            m.m41 = 0; m.m42 = 0; m.m43 = 0; m.m44 = 1
            cam.transform = m
            cam.position = position
        }

        func attach(view: SCNView) {
            scnView = view
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.delegate = self
            view.addGestureRecognizer(pan)
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.numberOfTapsRequired = 1
            view.addGestureRecognizer(tap)
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
            view.addGestureRecognizer(pinch)
            // 演示模式隐藏入口（v71）：双指双击车模。cancelsTouchesInView = false +
            // delegate 允许同时识别——识别成败都不吞捏合/拖动；单击识别器只认单指，
            // 双指落点天然不触发它，单击切换控制层的现有行为不动。
            let demoTap = UITapGestureRecognizer(target: self,
                                                 action: #selector(handleTwoFingerDoubleTap(_:)))
            demoTap.numberOfTouchesRequired = 2
            demoTap.numberOfTapsRequired = 2
            demoTap.cancelsTouchesInView = false
            demoTap.delegate = self
            view.addGestureRecognizer(demoTap)
        }

        /// v200 模型异步导入的就绪门：makeUIView 先建空场景上屏，
        /// 导入完成（非 PRO 在闸队列后台、PRO 在主线程延迟回合）
        /// 后由 commitModelLoad 置真。此前（false）状态/灯光入口只存
        /// 最新值、不落 rig——applyEffectiveState / applyDemoLights /
        /// setDemoState 的材质重申都被它挡住（rig 尚不存在，且后
        /// 台段正在写 rig 字段，主线程并发读会读到半成品）；commit
        /// 时以首次落位（无动画）把积压的最新值一次性落下，状态
        /// 不丢。组件车图管线的临时 Coordinator 不走本门（见
        /// prepareWidgetPivot 的预置）
        private var modelLoaded = false
        /// 加载代次：SceneCarView 按车型 .id 重建时新 Coordinator
        /// 接管，旧实例的后台段即便迟到也被代次挡下（实例本身随
        /// 视图销毁，weak self 已足够，这里是双保险）
        private var loadToken = 0

        /// PRO 主线程延迟回合（v201）的挂起件：等启动图退出广
        /// 播的观察者 + 广播万一不到的兜底延时件 + 防重复起步
        /// 标记（广播与兜底谁先到谁起步，另一个被标记挡下）
        private var proSplashObserver: NSObjectProtocol?
        private var proFallbackWork: DispatchWorkItem?
        private var proRoundStarted = false
        /// PRO 加载占位卡（UIKit 版，与 ModelDownloadOverlay
        /// 同款式：底色面 + 转圈 + 文案）：挂在 SCNView 上、
        /// 导入回合开始前先上屏画过帧，commit 后撤掉
        private var modelLoadingOverlay: UIView?

        /// 模型导入两段式·后台段（v200；v201 起只走非 PRO）：
        /// 在 ModelImportGate 串行队列上完成旧 makeUIView 同步
        /// 管线的全部准备工作（SCNScene 全量导入 →
        /// preparePivot 准备段），做完回主线程 commitModelLoad
        /// 挂载。导入失败（try? 落空）直接收尾不 commit——与
        /// 旧版 `if let` 落空时只剩空场景的行为一致。
        /// PRO 不走这里：这份文件的导入离主线程必楔死（诊断
        /// 实证，见 ModelImportGate 头注），改走下面的主线程
        /// 延迟回合（beginProModelLoad）
        func beginModelLoad(modelURL: URL, paint: UIColor, plate: String,
                            appearance: ModelAppearance, modelScale: Double,
                            demoState: CarModelState?) {
            // 前置存值（与旧管线的相对顺序一致）：setModelScale
            // 只存 userScale——v126 钉固口径：setCarPivot 内的
            // applyModelScale 是 pivot.scale 的首次写入，必须
            // 此刻 userScale 已是设置值，首次写入即最终值；
            // setDemoState 在未就绪时只存覆盖值（合并层被
            // modelLoaded 挡住），commit 时随首次落位生效
            setModelScale(Float(modelScale))
            setDemoState(demoState)
            loadToken += 1
            let token = loadToken
            if modelKind.usesProPipeline {
                beginProModelLoad(modelURL: modelURL, paint: paint,
                                  plate: plate, appearance: appearance,
                                  token: token)
                return
            }
            ModelImportGate.async { [weak self] in
                guard let self else { return }
                guard let carScene = try? SCNScene(url: modelURL, options: nil)
                else { return }
                let prepared = self.preparePivot(carScene: carScene,
                                                 paint: paint, plate: plate,
                                                 appearance: appearance)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.loadToken == token else { return }
                    self.commitModelLoad(pivot: prepared.pivot,
                                         paintMats: prepared.paintMats,
                                         plateMats: prepared.plateMats,
                                         paint: paint,
                                         appearance: appearance, plate: plate)
                }
            }
        }

        /// 导入后准备段（两条导入通道共用同一份实现）：pivot
        /// 组装 → normalize → capturePristine（v72：必须赶在任
        /// 何材质处理之前）→ rebuildAppearance（PRO 内部自带
        /// 跳过）→ applyPlateTexture → setupModelState（rig
        /// 建置，PRO 走 setupProRig）→ 接地阴影（v172），顺序
        /// 与 v199/v200 管线逐一一致。纯节点树操作、不碰
        /// scnView，在哪个线程跑由调用方决定（非 PRO 在闸队
        /// 列、PRO 在主线程回合）
        /// deferProDecoration（v205，仅 PRO 主线程回合传
        /// true）：车牌自绘与玻璃重映射不在本段做（plateMats
        /// 返回空），改由回合在防砖标记清除后调
        /// applyProDecoration 补做——装饰永不进防砖窗口
        private func preparePivot(carScene: SCNScene, paint: UIColor,
                                  plate: String,
                                  appearance: ModelAppearance,
                                  deferProDecoration: Bool = false)
            -> (pivot: SCNNode, paintMats: [SCNMaterial], plateMats: [SCNMaterial]) {
            let pivot = SCNNode()
            for child in carScene.rootNode.childNodes {
                child.removeFromParentNode()
                pivot.addChildNode(child)
            }
            SceneCarView.normalize(pivot)
            capturePristine(pivot)
            let paintMats = rebuildAppearance(pivot, paint: paint,
                                              appearance: appearance,
                                              deferProGlass: deferProDecoration)
            // v203：PRO 的车牌是独立 prim + 自带贴图（无
            // chepai 节点、图集通道零命中），走 PRO 专用通
            // 道；其余车型沿用图集通道。v205：PRO 延迟装饰
            // 时本段跳过，回合尾单独补做
            let plateMats: [SCNMaterial]
            if deferProDecoration {
                plateMats = []
            } else if modelKind == .arrizo8pro {
                // v207 二分：开关关闭时整段跳过（见
                // proPlateDecorationEnabled），不落图集通道
                plateMats = SceneCarView.proPlateDecorationEnabled
                    ? SceneCarView.applyProPlateTexture(to: pivot, text: plate)
                    : []
            } else {
                plateMats = SceneCarView.applyPlateTexture(to: pivot, text: plate)
            }
            setupModelState(pivot)
            // v172 接地阴影（与旧管线同制同位：rig/材质管线
            // 之后挂 pivot，不进任何收集口径）
            // v210：官方管线车型跳过阴影斑——其地板实时反射
            // 已回开（v208 修掉真凶后与艾瑞泽8 对齐），接地感
            // 由反射承担、不再叠静态斑；艾瑞泽8/瑞虎8 维持原样
            if !modelKind.usesProPipeline {
                let shadowMat = SCNMaterial()
                shadowMat.diffuse.contents = SceneCarView.shadowBlobImage()
                shadowMat.lightingModel = .constant
                shadowMat.writesToDepthBuffer = false
                let groundShadow = SCNNode(geometry: SCNPlane(width: 3.4, height: 5.4))
                groundShadow.geometry?.materials = [shadowMat]
                groundShadow.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
                groundShadow.position = SCNVector3(0, 0.01, 0)
                groundShadow.name = "groundShadow"
                pivot.addChildNode(groundShadow)
            }
            return (pivot, paintMats, plateMats)
        }

        /// PRO 主线程延迟回合·调度（v201）：makeUIView 已先建
        /// 空场景上屏，这里先把加载占位卡挂上（画过帧再说），
        /// 然后等两个时机都到齐才起回合——① 第一帧已画完
        /// （占位卡与空场景都真正上过屏）；② 启动图退出序列
        /// 已触发（SplashState.done / .cherySplashDone 广播，
        /// 与硬切同帧）。冷启时启动图盖着约 1.35s，回合在其
        /// 后起步：用户先看到首页 UI + 占位卡，再承受导入的
        /// 同步耗时（v199 主线程导入实测有界、数秒量级），不
        /// 再像 v199 那样把启动图连同退出计时器一起堵死、也
        /// 不像 v200 那样把导入放后台楔死。已过启动图（如登
        /// 录后才进首页）直接下一拍起步。广播万一不到有 2.5s
        /// 兜底件保底起步，回合绝不无限期挂起
        private func beginProModelLoad(modelURL: URL, paint: UIColor,
                                       plate: String,
                                       appearance: ModelAppearance,
                                       token: Int) {
            showModelLoadingOverlay()
            let start = { [weak self] in
                guard let self, self.loadToken == token,
                      !self.proRoundStarted else { return }
                self.proRoundStarted = true
                if let o = self.proSplashObserver {
                    NotificationCenter.default.removeObserver(o)
                    self.proSplashObserver = nil
                }
                self.proFallbackWork?.cancel()
                self.proFallbackWork = nil
                // 再让一拍主队列：占位卡完整画过一帧、启动图
                // 退出序列已收尾，才开始同步导入回合
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.loadToken == token else { return }
                    self.runProImportRound(modelURL: modelURL, paint: paint,
                                           plate: plate, appearance: appearance)
                }
            }
            if SplashState.done {
                DispatchQueue.main.async(execute: start)
            } else {
                proSplashObserver = NotificationCenter.default.addObserver(
                    forName: .cherySplashDone, object: nil, queue: .main) { _ in
                    start()
                }
                let fallback = DispatchWorkItem(block: start)
                proFallbackWork = fallback
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5,
                                              execute: fallback)
            }
        }

        /// PRO 主线程延迟回合·执行（v201；v205 装饰出窗）：
        /// 结构段在主线程同步跑完（导入 → preparePivot 的组
        /// 装/normalize/capturePristine/外观骨架/rig 建置），
        /// 与 v199 主线程导入同一条路径（慢但有界）。回合开
        /// 始前先落防砖标记，结构段一过立即清——进程若死在
        /// 这段里，标记留存、下次冷启由 ProImportGuard 回退
        /// 展示车型（见 CarModelSelection 头注）。标记清除之
        /// 后才执行装饰段（车牌自绘 + 玻璃重映射，
        /// applyProDecoration）：装饰失败只跳过装饰，永不置
        /// 标记、永不拖垮已导入的车模（v205，v204 车牌取图
        /// 闪退的教训）。导入失败与旧版落空行为一致：撤占
        /// 位、只剩空场景、不 commit
        private func runProImportRound(modelURL: URL, paint: UIColor,
                                       plate: String,
                                       appearance: ModelAppearance) {
            ProImportGuard.markImportStarted()
            let prepared: (pivot: SCNNode, paintMats: [SCNMaterial],
                           plateMats: [SCNMaterial])?
            if let carScene = try? SCNScene(url: modelURL, options: nil) {
                prepared = preparePivot(carScene: carScene, paint: paint,
                                        plate: plate, appearance: appearance,
                                        deferProDecoration: true)
            } else {
                prepared = nil
            }
            // 结构段完成点 = 标记清除点（导入 + normalize +
            // capturePristine + rig 建置都已落）
            ProImportGuard.markImportFinished()
            hideModelLoadingOverlay()
            guard let prepared else { return }
            // 装饰段（标记已清）：车牌 + 玻璃，出事只丢装饰
            let plateMats = applyProDecoration(pivot: prepared.pivot,
                                               plate: plate)
            commitModelLoad(pivot: prepared.pivot,
                            paintMats: prepared.paintMats,
                            plateMats: plateMats, paint: paint,
                            appearance: appearance, plate: plate)
        }

        /// PRO 加载占位卡上屏（v201）：与 ModelDownloadOverlay
        /// 同款式（页面底色整面 + 转圈 + 车型文案）的 UIKit
        /// 版，挂在 SCNView 最上层；不拦触摸（加载期间场景本
        /// 无可交互内容，手势落空无害）。commit / 导入失败后
        /// 由 hideModelLoadingOverlay 撤掉
        private func showModelLoadingOverlay() {
            guard let view = scnView, modelLoadingOverlay == nil else { return }
            let overlay = UIView()
            overlay.translatesAutoresizingMaskIntoConstraints = false
            overlay.backgroundColor =
                (view.scene?.background.contents as? UIColor)
                ?? UIColor(red: 0.16, green: 0.15, blue: 0.20, alpha: 1)
            overlay.isUserInteractionEnabled = false
            let spinner = UIActivityIndicatorView(style: .large)
            spinner.color = .white
            spinner.startAnimating()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            let label = UILabel()
            label.text = "\(modelKind.displayName) 车模加载中"
            label.font = .systemFont(ofSize: 13)
            label.textColor = UIColor.white.withAlphaComponent(0.55)
            let stack = UIStackView(arrangedSubviews: [spinner, label])
            stack.axis = .vertical
            stack.spacing = 12
            stack.alignment = .center
            stack.translatesAutoresizingMaskIntoConstraints = false
            overlay.addSubview(stack)
            view.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                overlay.topAnchor.constraint(equalTo: view.topAnchor),
                overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                stack.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
            ])
            modelLoadingOverlay = overlay
        }

        private func hideModelLoadingOverlay() {
            modelLoadingOverlay?.removeFromSuperview()
            modelLoadingOverlay = nil
        }

        /// 模型导入两段式·挂载段（v200，主线程）：把后台备好的
        /// pivot 挂进已上屏的场景，补齐旧管线在导入后的收尾
        /// 赋值（外观/牌照账面、setCarPivot），置就绪门后以首次
        /// 落位（无动画）落下加载期间积压的最新状态（真实状态 +
        /// 演示覆盖 + 演示车灯 + 氛围灯），最后 armIntro 按原入
        /// 场逻辑接手（启动图广播/直接驶入，与旧时序一致）
        private func commitModelLoad(pivot: SCNNode, paintMats: [SCNMaterial],
                                     plateMats: [SCNMaterial], paint: UIColor,
                                     appearance: ModelAppearance, plate: String) {
            guard let scene = scnView?.scene else { return }
            scene.rootNode.addChildNode(pivot)
            paintMaterials = paintMats
            appliedPaint = paint
            appliedAppearance = appearance
            plateMaterials = plateMats
            currentPlate = plate
            setCarPivot(pivot)
            modelLoaded = true
            applyEffectiveState()
            // 演示车灯直连通道在未就绪时只存了 lastDemoLights：
            // 清掉去重账重走一次 applyDemoLights，把值真正落灯
            if let dl = lastDemoLights {
                lastDemoLights = nil
                applyDemoLights(dl)
            }
            // v224：一键启动直连通道同口径重放
            if let de = lastDemoEngine {
                lastDemoEngine = nil
                applyDemoEngine(de)
            }
            applyLampState()
            updateAmbientStrips()
            armIntro(pivot)
        }

        /// 双指双击 → 进入演示模式（v118：俯视取消后无地盘之争，恒可进）
        @objc private func handleTwoFingerDoubleTap(_ g: UITapGestureRecognizer) {
            guard g.state == .recognized else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onDemoRequest?()
        }

        /// 双指捏合缩放：相机沿视线推近/拉远（倍率钳制 0.6–1.7，Lu v39 定上限再收一点），松手平滑弹回默认距离
        @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
            guard let cam = cameraNode else { return }
            switch g.state {
            case .began:
                cameraGestureActive = true
            case .changed:
                // v196 移回 v193 的解法：放大上限改按车体真实包围盒解
                // （safePinchFactor）。v27 的朝向公式（半长 2.2 / 半宽
                // 0.92 + 1.0 余量）量的是「相机到目标点的距离」，而目标
                // 点在车底下方 0.8 处、与车体表面距离是两回事——且
                // restDist/minDist 恒 ≥ 2.19，fMax 从未低于 1.7 上限、
                // 公式实际从未生效：最大倍率时相机距车体表面只剩
                // 0.10–0.26（离线按出货模型包围盒全域扫描），表面进入
                // 近平面即穿模（Lu v193 复报、回退版 195 再报）。
                var fCap: Float = 1.7
                if let pivot = carPivot {
                    fCap = min(fCap, safePinchFactor(pivot: pivot, clearance: 0.30))
                }
                let f = min(max(Float(g.scale), 0.6), fCap)
                let p = SCNVector3(restTarget.x + (restPos.x - restTarget.x) / f,
                                   restTarget.y + (restPos.y - restTarget.y) / f,
                                   restTarget.z + (restPos.z - restTarget.z) / f)
                Self.setCamera(cam, position: p, target: restTarget, up: restUp)
            case .ended, .cancelled, .failed:
                cameraGestureActive = false
                cameraRestoreUntil = CACurrentMediaTime() + 0.35
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0.35
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeOut)
                Self.setCamera(cam, position: restPos, target: restTarget, up: restUp)
                SCNTransaction.commit()
            default:
                break
            }
        }

        /// v196（移回 v193）捏合缩放安全倍率：相机沿 C(λ) = restTarget +
        /// λ·(restPos − restTarget) 推进（λ = 1/f，λ=1 为 rest 位）。把
        /// 射线变换到 pivot 局部空间（其 boundingBox 在此轴对齐、随所载
        /// 模型自动适配），包围盒按 δ = clearance / 最小世界缩放膨胀后
        /// 做 slab 测试：射线穿出膨胀盒的 λ 即放大下限，倍率上限 =
        /// 1/λ。膨胀按最小缩放换算，保证世界空间里相机距包围盒表面
        /// ≥ clearance；包围盒是车体外接盒（角部含空域），实际车体
        /// 表面只会更远。射线不穿膨胀盒 → 无约束返回 1.7；rest 位已在
        /// 膨胀盒内（不应发生）→ 返回 1.0 只许缩小。
        private func safePinchFactor(pivot: SCNNode, clearance: Float) -> Float {
            let pres = pivot.presentation
            let tl = pres.convertPosition(restTarget, from: nil)
            let tr = pres.convertPosition(restPos, from: nil)
            let o = [tr.x - tl.x, tr.y - tl.y, tr.z - tl.z]
            let t = [tl.x, tl.y, tl.z]
            let (minB, maxB) = pivot.boundingBox
            let wt = pres.worldTransform
            let sx = sqrt(wt.m11 * wt.m11 + wt.m12 * wt.m12 + wt.m13 * wt.m13)
            let sy = sqrt(wt.m21 * wt.m21 + wt.m22 * wt.m22 + wt.m23 * wt.m23)
            let sz = sqrt(wt.m31 * wt.m31 + wt.m32 * wt.m32 + wt.m33 * wt.m33)
            let minScale = min(sx, sy, sz)
            guard minScale > 0.0001 else { return 1.7 }
            let d = clearance / minScale
            let lo = [minB.x - d, minB.y - d, minB.z - d]
            let hi = [maxB.x + d, maxB.y + d, maxB.z + d]
            var enter: Float = -Float.greatestFiniteMagnitude
            var exit: Float = Float.greatestFiniteMagnitude
            for i in 0..<3 {
                if abs(o[i]) < 1e-9 {
                    if t[i] < lo[i] || t[i] > hi[i] { return 1.7 }
                } else {
                    var t1 = (lo[i] - t[i]) / o[i]
                    var t2 = (hi[i] - t[i]) / o[i]
                    if t1 > t2 { swap(&t1, &t2) }
                    enter = max(enter, t1)
                    exit = min(exit, t2)
                }
            }
            if exit < enter || exit <= 0 { return 1.7 }
            if exit >= 1 { return 1.0 }
            return min(1.7, 1.0 / exit)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        /// 旋转触区收窄到车模本身（v119，Lu 实机反馈）：此前整个场景
        /// 平面都能拖动旋转，拖黑条/划空白经常误触成转车模。改为——
        /// 平移（旋转）识别器开始前先对落点做 SceneKit hitTest，只有
        /// 命中 carPivot 子树（车身本体）才允许开始；落在背景 / 地板 /
        /// 空白处直接不开始（什么都不发生；空调面板开着时空白处仍由
        /// 单击 handleTap 收面板，不受影响）。黑条是 SwiftUI 浮层、
        /// 手势天然不到场景层。捏合与双指双击演示入口不受此限。
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g is UIPanGestureRecognizer,
                  let view = scnView, let pivot = carPivot else { return true }
            let hits = view.hitTest(g.location(in: view), options: nil)
            return hits.contains { hit in
                var node: SCNNode? = hit.node
                while let cur = node {
                    if cur === pivot { return true }
                    node = cur.parent
                }
                return false
            }
        }

        func setCarPivot(_ pivot: SCNNode) {
            carPivot = pivot
            homePosition = pivot.position
            baseScale = pivot.scale.x   // normalize() 已把归一化系数写进 pivot.scale
            applyModelScale()
        }

        /// 模型大小：normalize 归一化系数（baseScale）× 有效系数。用户系数
        /// （userScale，设置页 app.modelScale，0.85–1.25）作用于首页；
        /// v118 起再乘控制层展开系数 (1 − 0.12 × liftP)：展开时模型缩到
        /// 约 ×0.88（v119 回调，v118 的 ×0.85 过头）。v118 前的俯视恒
        /// 0.7 已随俯视取消作废。
        /// 有效 scale 统一在 applyModelScale() 里计算，setCarPivot /
        /// setModelScale / setLift 三处都走它。只改 pivot.scale，与驶入
        /// 动画动的 position/eulerAngles、自转的旋转都互不冲突。
        private var baseScale: Float = 1
        private var userScale: Float = 1.25

        func setModelScale(_ s: Float) {
            let clamped = min(max(s, 0.85), 1.25)
            guard clamped != userScale else { return }
            userScale = clamped
            applyModelScale()
        }

        private func applyModelScale() {
            guard let pivot = carPivot else { return }
            // v115 姿态（Lu 22:35：低趴一点、整体拉长一点点）：在均匀系数
            // 之上叠非均匀分量——高（Y）×0.93、长（Z）×1.04、宽（X）不动。
            // rig 全挂同一 pivot 继承此缩放，自洽。ACView 的
            // InteriorSceneView 是独立场景、不经此函数，内饰实测机位
            // 不受影响。
            let v = baseScale * userScale * (1 - 0.12 * liftP)
            pivot.scale = SCNVector3(v, v * 0.93, v * 1.04)
        }

        /// 已应用到场景的外观参数（updateUIView 按值对比，变了才整组重建材质）
        var appliedPaint: UIColor?
        var appliedAppearance: ModelAppearance?

        // MARK: 外观材质重建（v72）

        /// 每个 geometry 的原始材质副本（makeUIView 里任何材质处理之前捕获，重建以它为底）。
        /// 运行时「原地改已渲染材质」在本 App 里反复实机失效（v66/v68 玻璃、v70/v71 五项全灭），
        /// 而「新建材质对象再整体赋给 geometry」是 applyPlateTexture 一直在用的活路——
        /// v72 起外观系统整体换成重建式：每次都从未被改过的原始副本出发，不留累积状态。
        private var pristineMats: [ObjectIdentifier: [SCNMaterial]] = [:]

        /// 当前车灯开关：灯光的唯一权威状态，v79 起只经 setLights(on:) 写入
        /// （真实路径的合并层分支与演示直连通道都收口到它）。applyLampState
        /// 只读它、把结果写进自建灯材质（lampMats），不再经任何 USD 派生
        /// 材质或重建路径（见 setupLampMaterials）。
        var currentLightsOn: Bool = false

        /// 自建灯材质（v78）：setupLampMaterials 为每个灯几何新建的代码材质
        /// （与氛围灯光带的专用材质同构——光带在实机能亮，USD 派生材质副本上
        /// 写 emission 三轮无效，故灯组整体换成这套）。isHead 决定分色
        /// （大灯白 / 尾灯红，Lu 定）。rebuildAppearance 按 token 跳过灯几何、
        /// 永不碰这批材质；状态写入只剩 applyLampState 一条路。
        /// v79：元组加 offDiffuse——setupLampMaterials 时逐材质保存的 pristine
        /// diffuse.contents（贴图或颜色的原引用），供 applyLampState 的
        /// diffuse 互换通道在关灯时原样换回。
        private var lampMats: [(mat: SCNMaterial, isHead: Bool, offDiffuse: Any?)] = []

        /// 灯组节点名 token（usd-core 逐 prim 核过）：大灯两件 / 尾灯四件
        private static let headlightTokens = ["qiandadeng_headlight_glass", "qiandadeng_headlight_map_c"]
        private static let taillightTokens = ["weideng_glass", "weideng_red_plastic",
                                              "weideng_map_c", "weideng_map_fanguangban"]

        /// 捕获原始材质：遍历 root 全部 geometry 节点，每个 geometry 的 materials 各 copy 一份。
        /// 必须在任何材质处理之前调用（makeUIView 里紧跟 normalize 之后）。
        func capturePristine(_ root: SCNNode) {
            var map: [ObjectIdentifier: [SCNMaterial]] = [:]
            for node in geometryNodes(root) {
                guard let geo = node.geometry else { continue }
                map[ObjectIdentifier(geo)] = geo.materials.map { $0.copy() as! SCNMaterial }
            }
            pristineMats = map
        }

        /// 预染色内饰贴图缓存（v74）：InteriorMap1-<InteriorTint.rawValue>.jpg 位于包根，
        /// 按 rawValue 缓存加载结果，避免每次外观重建都读盘。加载失败返回 nil，
        /// 调用方（applyAppearance）兜底回 multiply 染色。
        private static var interiorTintCache: [String: UIImage] = [:]

        static func interiorTintTexture(for tint: InteriorTint) -> UIImage? {
            if let cached = interiorTintCache[tint.rawValue] { return cached }
            guard let url = Bundle.main.url(forResource: "InteriorMap1-\(tint.rawValue)",
                                            withExtension: "jpg"),
                  let img = UIImage(contentsOfFile: url.path) else { return nil }
            interiorTintCache[tint.rawValue] = img
            return img
        }

        /// 外观重建：遍历全部 geometry 节点（chepai 跳过——牌照材质归 applyPlateTexture 管），
        /// 每个 geometry 以 pristine 副本为底逐个再 copy 出新材质、按 applyAppearance 的
        /// 同一套分支规则写外观参数，最后 geo.materials 整体替换成新数组。
        /// 遍历走 geometryNodes（递归整棵 pivot），门/天窗 pivot 内的节点天然覆盖。
        /// v78：灯几何（大灯/尾灯 token）与 chepai、光带同等对待——直接跳过，
        /// 它们的材质是 setupLampMaterials 装的代码自建材质，重建永不碰；
        /// 此前「替换后写分色 emission + 收尾 applyLampState 现场收集补写」的
        /// v75 结构整段删除（实机三轮开灯无反应，不留两套）。
        /// 返回收集到的车漆材质（同步 paintMaterials）。
        @discardableResult
        func rebuildAppearance(_ root: SCNNode, paint: UIColor,
                               appearance: ModelAppearance,
                               deferProGlass: Bool = false) -> [SCNMaterial] {
            // v199：PRO 官方模型材质保持作者原样，不走下面的
            // 分类染色——分类键是艾瑞泽8 的材质 / 节点名口径，
            // 套到官方材质名上会误染（Car_Int / Car_Leather 含
            // "car" 会被车漆分支抢走、M_Ext_Wheel 会被轮毂分支
            // 抹掉贴图、M_Ext_CarShadow 的地面阴影会被写成不
            // 透明车漆）。
            // v203：PRO 改走精修分支（rebuildProAppearance）：
            // 只开车漆染色与玻璃透度两处，其余官方材质仍整组
            // 保真；内饰等其余部分一律用官方 GLB 转换的原始材质
            // v220：瑞虎8 PRO 同入精修分支（其漆面材质名
            // Car_Paint 在精修分支内一并命中）
            if modelKind.usesProPipeline {
                return rebuildProAppearance(root, paint: paint,
                                            deferGlass: deferProGlass)
            }
            var paintMats: [SCNMaterial] = []
            for node in geometryNodes(root) {
                guard let geo = node.geometry,
                      let pristine = pristineMats[ObjectIdentifier(geo)] else { continue }
                let nodeName = (node.name ?? "").lowercased()
                if nodeName.contains("chepai") { continue }
                // 氛围灯光带（v73）：独立几何 + 专用材质，不走外观重建
                //（光带建于 setupModelState，晚于 capturePristine，本就没有 pristine
                // 副本会被上面的 guard 挡下；这里按名显式跳过做双保险）
                if nodeName.hasPrefix("ambientstrip") { continue }
                // 发动机舱盖板（v85）：代码自建几何 + 自建材质（setupEngineBay，
                // 建于 setupModelState 的机盖 rig 之后、晚于 capturePristine，
                // 同样没有 pristine 副本会被 guard 挡下，这里按名跳过做双保险）
                if nodeName.hasPrefix("enginebay") { continue }
                // 车灯（v78）：灯几何挂的是自建材质（setupLampMaterials），与光带
                // 同等对待——按 token 跳过，重建永不碰（关灯外观由自建材质的
                // pristine 搬运保证，发光只归 applyLampState）
                if Self.headlightTokens.contains(where: { nodeName.contains($0) }) ||
                    Self.taillightTokens.contains(where: { nodeName.contains($0) }) { continue }
                let fresh = pristine.map { src -> SCNMaterial in
                    let m = src.copy() as! SCNMaterial
                    if SceneCarView.applyAppearance(to: m, nodeName: nodeName,
                                                    paint: paint, appearance: appearance) {
                        paintMats.append(m)
                    }
                    return m
                }
                geo.materials = fresh
            }
            // 氛围灯光带跟随最新外观/覆盖状态收尾（光带未建时内部 no-op）
            updateAmbientStrips()
            return paintMats
        }

        /// PRO 外观精修（v203）：在 v199「官方材质整组保真」
        /// 的底线上只开两处——
        /// ① 车漆：PRO 的 M_Ext_Paint / 瑞虎8 PRO 的 Car_Paint
        ///（v220 增）：以 pristine 副本为底，只把 diffuse 换成
        /// 用户所选漆色（分车型色表 CarPaintPalette，经
        /// SceneCarView 的 paint 入参到此）；PRO 的 AO
        ///（occlusion 通道）、金属度 / 粗糙度 / 清漆全部留在
        /// 副本上原样不动；瑞虎8 PRO 的 Car_Paint 本无底色贴
        /// 图，diffuse 直填即出厂口径；
        /// v221 例外：所选选项携带官方 PBR 参数时（目前仅瑞
        /// 虎8 PRO 色表），金属度 / 粗糙度 / 清漆 / 清漆粗糙
        /// 度按参数覆盖副本原值——参数只认 physicallyBased
        /// 光照模型，副本在本分支显式钉死（USD 的
        /// UsdPreviewSurface 导入后本就是该模型，此为双保
        /// 险）；不带参数的选项行为与此前完全一致；
        /// ② 玻璃 M_Ext_Glass（两车型同名）：以 pristine 副本
        /// 为底处理透度——艾瑞泽8 PRO 重映射其自带贴图的
        /// alpha 把整体透度抬到艾瑞泽8 的观感带（见
        /// SceneCarView.applyProGlassOpacity）；瑞虎8 PRO
        /// 自带贴图已是作者定版的深色玻璃，v222 起只落原图
        /// 保真、不重映射（见 applyProGlassAuthored）。两路
        /// 的贴图本体内分布、金属度 / 粗糙度等作者参数不动。
        /// 其余材质一律 pristine 原样复制换新（重建式、无累
        /// 积状态，与非 PRO 同纪律）；车牌几何整跳过（PRO 材
        /// 质归 applyProPlateTexture，同艾瑞泽8 的 chepai 口
        /// 径；瑞虎8 PRO 无 M_Ext_Plate 材质、其车牌与图集共
        /// 材质 M_Ext_Image，不命中跳过也不被任何分支改动，
        /// 车牌图样已在模型贴图内涂改完成）。返回车漆材质
        ///（paintMaterials 同口径记账）
        /// deferGlass（v205）：PRO 主线程导入回合专用——玻璃
        /// 重映射属装饰、移出防砖窗口（见 runProImportRound），
        /// 本轮玻璃只装 pristine 副本，重映射由标记清除后的
        /// applyProDecoration 对已装材质原地补做
        @discardableResult
        func rebuildProAppearance(_ root: SCNNode, paint: UIColor,
                                  deferGlass: Bool = false) -> [SCNMaterial] {
            var paintMats: [SCNMaterial] = []
            for node in geometryNodes(root) {
                guard let geo = node.geometry,
                      let pristine = pristineMats[ObjectIdentifier(geo)] else { continue }
                if pristine.contains(where: {
                    ($0.name ?? "").lowercased().contains("m_ext_plate")
                }) { continue }
                let fresh = pristine.map { src -> SCNMaterial in
                    let m = src.copy() as! SCNMaterial
                    let name = (m.name ?? "").lowercased()
                    // v223：虎款车漆材质名 cheqi（按车型门控
                    // 命中，其余车型材质名口径不变）
                    if name.contains("m_ext_paint") || name.contains("car_paint")
                        || (modelKind == .tiggo8 && name == "cheqi") {
                        m.diffuse.contents = paint
                        // v221：选项带官方 PBR 参数（瑞虎8 PRO
                        // 色表）时全套写入漆面副本；按本车型当
                        // 前选择查表，与 paint 入参（= 该选项的
                        // albedo 色）同源。其余车型选项不带参
                        // 数，此段不触发、原值保留
                        let option = CarPaintPalette.selectedOption(for: modelKind)
                        if option.hasPBRParams {
                            m.lightingModel = .physicallyBased
                            m.metalness.contents = CGFloat(option.metallic!)
                            m.roughness.contents = CGFloat(option.roughness!)
                            m.clearCoat.contents = CGFloat(option.clearcoat!)
                            m.clearCoatRoughness.contents = CGFloat(option.clearcoatRoughness!)
                        }
                        paintMats.append(m)
                    } else if name.contains("m_ext_glass")
                                || (modelKind == .tiggo8 && name == "glass"),
                              !deferGlass {
                        // v222：玻璃处理按车型分流——瑞虎8 PRO
                        // 保作者原图（applyProGlassAuthored），
                        // 艾瑞泽8 PRO 维持 0.92 重映射原路
                        // v223：虎款车窗玻璃材质名 glass（精确
                        // 命中，不碰 headlight_glass 灯玻璃），
                        // 同走作者原图保真路
                        if modelKind == .tiggo8pro || modelKind == .tiggo8 {
                            SceneCarView.applyProGlassAuthored(to: m)
                        } else {
                            SceneCarView.applyProGlassOpacity(to: m)
                        }
                    } else if modelKind == .tiggo8
                                && SceneCarView.isTigerInteriorAtlas(name) {
                        // v228：虎款内饰图集在官网是
                        // MeshBasicMaterial（无光照、贴图
                        // 直出、toneMapped false）——双色
                        // 内饰全烘焙在贴图里。导入后按 lit
                        // PBR 走舞台光会把深色图集压成一片
                        // 单色（Lu v224 实机反馈「车里面全
                        // 部都是一个颜色」）。改 .constant
                        // 无光照直出：diffuse 只留贴图本体，
                        // 不染色、不提亮；金属 / 粗糙在
                        // .constant 下不参与，原值保留不动。
                        // 轮胎 luntai 的 v224 压暗 hack 已
                        // 随本版删除，恒 pristine 作者原值
                        //（贴图 + 法线 + AO、金属 0.33 /
                        // 粗糙 0.97）
                        m.lightingModel = .constant
                    }
                    return m
                }
                geo.materials = fresh
            }
            // v224：外观重建会把虎款演示效果（开灯 / 一键启动
            // 的材质替换）一并冲掉，重建收尾按演示记账重落一次
            if modelKind == .tiggo8 {
                applyTigerDemoEffects(to: root)
            }
            return paintMats
        }

        /// PRO 装饰段（v205）：车牌自绘 + 玻璃重映射。原先
        /// 两者都在 preparePivot 里、落在 ProImportGuard 防
        /// 砖窗口内——装饰一旦出事（v204 车牌取图闪退即是）
        /// 会把已导入的车模一起拖死、标记留存误伤下次冷启。
        /// v205 起主线程回合把装饰移到标记清除之后单独执行
        /// （本方法只由 runProImportRound 在 markImportFinished
        /// 之后调用）：装饰失败只跳过装饰，车模本体与 rig
        /// 不受影响。玻璃对已装上的 fresh 副本按材质名原地
        /// 重映射（与 rebuildProAppearance 内的命中口径同
        /// 一）；车牌沿用 applyProPlateTexture（节点名定
        /// 位、合成兜底、[proplate] 日志全保留），返回其材
        /// 质供 commitModelLoad 记账
        func applyProDecoration(pivot: SCNNode, plate: String) -> [SCNMaterial] {
            for node in geometryNodes(pivot) {
                guard let geo = node.geometry else { continue }
                for m in geo.materials
                where (m.name ?? "").lowercased().contains("m_ext_glass")
                    || (modelKind == .tiggo8
                        && (m.name ?? "").lowercased() == "glass") {
                    // v222：与 rebuildProAppearance 同口径分流
                    // v223：虎款 glass 同走作者原图保真路
                    if modelKind == .tiggo8pro || modelKind == .tiggo8 {
                        SceneCarView.applyProGlassAuthored(to: m)
                    } else {
                        SceneCarView.applyProGlassOpacity(to: m)
                    }
                }
            }
            // v207 二分：车牌装饰停用期间返回空（玻璃重映射
            // 已在上方照常完成），PRO 车牌显示模型自带贴图
            // v220：车牌自绘仅艾瑞泽8 PRO——瑞虎8 PRO 的车牌
            // 与整车图集共用 M_Ext_Image 材质，没有可单独换
            // 图的车牌材质，自绘通道不适用（其车牌已在模型
            // 贴图内涂改为蓝牌底，自定义号码不上模型）
            // v223：虎款同理不进自绘通道（本 guard 恒只放行
            // arrizo8pro，虎款自定义车牌号不上模型）
            guard modelKind == .arrizo8pro,
                  SceneCarView.proPlateDecorationEnabled else { return [] }
            return SceneCarView.applyProPlateTexture(to: pivot, text: plate)
        }

        /// v109 空调页车内视角：把一棵刚加载的模型树处理成可直接摆进内饰
        /// 场景的 pivot——与首页 makeUIView 同一条管线（归一化 → pristine
        /// 捕获 → 外观重建 → 氛围光带），但不装骨架 / 车灯 / 牌照 / 驶入
        /// 动画：内饰是静态视角，那些状态系统用不到，且 rig 会改节点父子
        /// 关系、徒增风险。氛围判定靠 appliedAppearance（rebuildAppearance
        /// 收尾的 updateAmbientStrips 读它），故先赋值再重建；光带建于重建
        /// 之后，再显式刷新一次发光状态。
        static func prepareInteriorPivot(from carScene: SCNScene, paint: UIColor,
                                         appearance: ModelAppearance) -> SCNNode {
            let pivot = SCNNode()
            for child in carScene.rootNode.childNodes {
                child.removeFromParentNode()
                pivot.addChildNode(child)
            }
            SceneCarView.normalize(pivot)
            let c = Coordinator()
            c.capturePristine(pivot)
            c.appliedAppearance = appearance
            c.rebuildAppearance(pivot, paint: paint, appearance: appearance)
            c.setupAmbientStrips(pivot)
            c.updateAmbientStrips()
            return pivot
        }

        /// 组件车图专用 pivot（v142）：与 prepareInteriorPivot 同一条外观
        /// 管线（normalize → capturePristine → rebuildAppearance → 氛围灯
        /// 光带），再补首页同款 rig 建置（setupModelState：车灯自建材质 +
        /// 门/镜/轮/天窗/后备箱/引擎盖 pivot + 发动机舱盖板）并按传入的
        /// 真实状态首次无动画落位（applyModelState 首次应用事务时长为 0）。
        /// 组件图自此恢复低趴（建场后由 WidgetCarRender 叠 stance）+ 实时
        /// 状态，不再是 v141 的静态标准车；姿态预览共用同一条建场，统一不破
        static func prepareWidgetPivot(from carScene: SCNScene, paint: UIColor,
                                       appearance: ModelAppearance,
                                       state: CarModelState,
                                       kind: CarModelKind) -> SCNNode {
            let pivot = SCNNode()
            for child in carScene.rootNode.childNodes {
                child.removeFromParentNode()
                pivot.addChildNode(child)
            }
            SceneCarView.normalize(pivot)
            let c = Coordinator()
            c.modelKind = kind
            // v200：临时 Coordinator 的 pivot 是调用方同步备好
            // 的，不走首页的两段式加载——预置就绪门，否则
            // applyModelState 被 modelLoaded 挡下、组件图丢状态
            c.modelLoaded = true
            c.capturePristine(pivot)
            c.appliedAppearance = appearance
            c.rebuildAppearance(pivot, paint: paint, appearance: appearance)
            c.setupAmbientStrips(pivot)
            c.updateAmbientStrips()
            c.setupModelState(pivot)
            c.applyModelState(state)
            return pivot
        }

        /// 灯材质安装（v78）：setupModelState 开头调一次（capturePristine 之后）。
        /// 为每个灯几何（token 沿用现表；含 v78 新拆的 trunk_weideng_* 中间段，
        /// 名字带 weideng token 天然命中）新建一个代码 SCNMaterial——与氛围灯
        /// 光带的专用材质同构（光带是代码新建材质 + 代码新建几何，实机能亮；
        /// 灯组此前一直在 USD 派生材质的副本上写 emission，v72 重建写、v75
        /// 现场收集、v77 隔离三轮实机都不亮，问题集中在那类材质的 emission
        /// 通道/引用环节，本版整类绕开）。
        /// 外观搬运：diffuse.contents 直接引用 pristine 材质的 diffuse.contents
        ///（贴图或颜色照搬），diffuse 强度 / multiply / transparent /
        /// transparency / transparencyMode / metalness / roughness / normal /
        /// ambient / specular / shininess / fresnelExponent / 双面等外观参数
        /// 照 pristine 抄——关灯时外观与此前一致；paint 等分支对灯几何的
        /// 原有处理自此让位给本机制（rebuildAppearance 按 token 跳过灯几何）。
        /// 装好后由 lampMats 持有引用，applyLampState 是唯一的灯光写入方。
        /// v79：每个新材质同时把 pristine 的 diffuse.contents 原引用存进
        /// lampMats 的 offDiffuse（与装给新材质的是同一个引用）——关灯时
        /// applyLampState 的 diffuse 通道靠它换回关灯外观。
        func setupLampMaterials(_ root: SCNNode) {
            var lamps: [(mat: SCNMaterial, isHead: Bool, offDiffuse: Any?)] = []
            for node in geometryNodes(root) {
                guard let geo = node.geometry,
                      let pristine = pristineMats[ObjectIdentifier(geo)] else { continue }
                let nodeName = (node.name ?? "").lowercased()
                let isHead = Self.headlightTokens.contains(where: { nodeName.contains($0) })
                let isTail = Self.taillightTokens.contains(where: { nodeName.contains($0) })
                guard isHead || isTail else { continue }
                var fresh: [SCNMaterial] = []
                for src in pristine {
                    let m = SCNMaterial()
                    m.lightingModel = .physicallyBased
                    m.diffuse.contents = src.diffuse.contents
                    m.diffuse.intensity = src.diffuse.intensity
                    m.multiply.contents = src.multiply.contents
                    m.transparent.contents = src.transparent.contents
                    m.transparency = src.transparency
                    m.transparencyMode = src.transparencyMode
                    m.metalness.contents = src.metalness.contents
                    m.roughness.contents = src.roughness.contents
                    m.normal.contents = src.normal.contents
                    m.ambient.contents = src.ambient.contents
                    m.specular.contents = src.specular.contents
                    m.shininess = src.shininess
                    m.fresnelExponent = src.fresnelExponent
                    m.isDoubleSided = src.isDoubleSided
                    fresh.append(m)
                    lamps.append((mat: m, isHead: isHead, offDiffuse: src.diffuse.contents))
                }
                geo.materials = fresh
            }
            lampMats = lamps
            applyLampState()
        }

        /// 车灯开关唯一入口（v79）：维护权威状态 currentLightsOn 并落灯。
        /// 两条来路都收口到这里——真实路径（applyEffectiveState 灯光分支，
        /// 触发条件不变）与演示直连通道（applyDemoLights）。调用方负责
        /// SCNTransaction 淡变语境（两条来路都是 0.4 秒），本函数只写状态。
        func setLights(on: Bool) {
            currentLightsOn = on
            applyLampState()
        }

        /// 演示车灯直连通道的落点（v79）：HomeView.demoLightsOn 经
        /// CarShowcase.demoLights prop 直达 updateUIView，不经 CarModelState
        /// 快照与 applyEffectiveState 的 diff（前三轮灯是快照链末端唯一失效
        /// 的项，本版把这条路从快照里摘出来单独走）。值与上次不同才动作；
        /// 变回 nil（退出演示 / 动态跟随开）只记账不落灯——合并层随即以
        /// 真实状态接管（其灯光分支按有效值 diff 触发 setLights）。
        private var lastDemoLights: Bool? = nil
        func applyDemoLights(_ v: Bool?) {
            guard v != lastDemoLights else { return }
            lastDemoLights = v
            // v224：虎款演示开灯效果与演示车灯同通道记账
            //（nil = 退出演示 / 动态跟随 → 虎款效果还原）
            tigerDemoLightsOn = v ?? false
            guard let v else {
                if modelLoaded { applyTigerDemoEffects() }
                return
            }
            // v200：未就绪只存值（lastDemoLights 已记账），
            // commit 时清账重走本函数真正落灯
            guard modelLoaded else { return }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.4
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            setLights(on: v)
            applyTigerDemoEffects()
            SCNTransaction.commit()
        }

        /// 虎款演示效果记账（v224；仅 tiggo8、仅演示手动模式
        /// 经直连通道下发，其余车型 / 真实路径恒为关态）
        private var tigerDemoLightsOn = false
        private var tigerDemoEngineOn = false
        private var lastDemoEngine: Bool? = nil

        /// 演示一键启动直连通道的落点（v224，与 v79 车灯通道
        /// 同构）：HomeView.demoEngineOn 经 CarShowcase.demoEngine
        /// prop 直达。演示模式没有独立的发动机状态项（
        /// CarModelState 无此字段），故不进快照、单独走直连——
        /// 与车灯当年前三轮失效后摘出快照的处置一致。值变才
        /// 动作；nil（退出演示 / 动态跟随）只记账并还原虎款
        /// 轮胎材质，合并层不涉及发动机、无接管方
        func applyDemoEngine(_ v: Bool?) {
            guard v != lastDemoEngine else { return }
            lastDemoEngine = v
            tigerDemoEngineOn = v ?? false
            // v228：音效与材质 / 轮转同开关——关（false /
            // nil 退出演示）立即停声；开声在就绪门之后起
            //（未就绪时 commit 重放会再进本函数补起）
            if v != true { tigerEngineSound(on: false) }
            guard modelLoaded else { return }
            if v == true { tigerEngineSound(on: true) }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.4
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            applyTigerDemoEffects()
            SCNTransaction.commit()
        }

        /// 虎款一键启动音效（v228，官网 toSport 同口径）：
        /// qidong 启动声播一次 + xingshi 行驶声循环（官网
        /// 靠 onended 重播，本机用 numberOfLoops = -1 等价
        /// 落地）。音频会话 .playback + mixWithOthers：不
        /// 抢断其他 App 的声音，停声时 notifyOthersOnDeactivation
        /// 礼让恢复。官网开启动作还会暂停其页面背景音乐，
        /// 本 App 无背景音乐，无对应项
        private var tigerStartPlayer: AVAudioPlayer?
        private var tigerDrivePlayer: AVAudioPlayer?

        private func tigerEngineSound(on: Bool) {
            if on {
                guard modelKind == .tiggo8 else { return }
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, options: [.mixWithOthers])
                try? session.setActive(true)
                if tigerStartPlayer == nil,
                   let url = Bundle.main.url(forResource: "qidong", withExtension: "mp3") {
                    tigerStartPlayer = try? AVAudioPlayer(contentsOf: url)
                }
                if tigerDrivePlayer == nil,
                   let url = Bundle.main.url(forResource: "xingshi", withExtension: "mp3") {
                    let p = try? AVAudioPlayer(contentsOf: url)
                    p?.numberOfLoops = -1
                    tigerDrivePlayer = p
                }
                tigerStartPlayer?.stop()
                tigerStartPlayer?.currentTime = 0
                tigerStartPlayer?.play()
                if tigerDrivePlayer?.isPlaying != true {
                    tigerDrivePlayer?.currentTime = 0
                    tigerDrivePlayer?.play()
                }
            } else {
                tigerStartPlayer?.stop()
                tigerDrivePlayer?.stop()
                try? AVAudioSession.sharedInstance().setActive(
                    false, options: [.notifyOthersOnDeactivation])
            }
        }

        /// 虎款车轮自转记账（v228）：官网 lungu_zhuan 片段
        /// 实测（原始 GLB 采样）= Dummy006 / Dummy007 两轴
        /// 组绕本地 Y 轴负向匀速转、0.5 秒整圈（720°/s；
        /// 片段里 hu_qianbaowei_cheqi_1 的旋转通道恒定不
        /// 动，不落）。开时存两组原始 orientation，关时摘
        /// 动作并精确还原；重复调用按记账去重
        private var tigerWheelSpinRest: [(node: SCNNode, orientation: SCNQuaternion)] = []
        private var tigerWheelsSpinning = false

        private func setTigerWheelSpin(_ on: Bool, root: SCNNode) {
            if on {
                guard !tigerWheelsSpinning else { return }
                var rest: [(node: SCNNode, orientation: SCNQuaternion)] = []
                for name in ["Dummy006", "Dummy007"] {
                    guard let n = root.childNode(withName: name, recursively: true)
                    else { continue }
                    rest.append((n, n.orientation))
                    let spin = SCNAction.repeatForever(
                        SCNAction.rotateBy(x: 0, y: -2 * CGFloat.pi, z: 0, duration: 0.5))
                    n.runAction(spin, forKey: "tigerWheelSpin")
                }
                tigerWheelSpinRest = rest
                tigerWheelsSpinning = !rest.isEmpty
            } else {
                guard tigerWheelsSpinning else { return }
                for (n, o) in tigerWheelSpinRest {
                    n.removeAction(forKey: "tigerWheelSpin")
                    n.orientation = o
                }
                tigerWheelSpinRest = []
                tigerWheelsSpinning = false
            }
        }

        /// 虎款演示效果落地（v224 立、v228 按官网原口径
        /// 修订）：官网 Fontre 的 ModelSwitching 口径
        ///（model.config.json 实证）——
        /// 开灯 kaideng：隐藏前大灯玻璃盖 hu_dadeng_glass；
        /// 尾门灯壳玻璃 trunk_wd_dengke_glass 换 kaideng_glass
        ///（#1F1F1F、opacity 0.1、金属 0.4、粗糙 0、清漆 1）；
        /// 尾门红塑料 trunk_wd_red_plastic 换 kaideng_xiaoguo
        ///（#FF0000、金属 1、粗糙 0.57、envMapIntensity 10、
        /// 无 emissive——v228 删去 v224 自创的红色 emission，
        /// emissive 显式归黑）。一键启动 yijianqidong：两
        /// 轮胎几何（hub_luntai / hub_luntai_B）材质换启动版
        ///（MeshPhysicalMaterial 原口径：同贴图 + 法线、
        /// multiply #1C1C1C、去 AO、金属 0 / 粗糙 1），还原
        /// yijianqidong_huanyuan 即回 pristine luntai 作者
        /// 原值；同时两轴组车轮自转（lungu_zhuan，见
        /// setTigerWheelSpin）与音效（见 applyDemoEngine 的
        /// tigerEngineSound）随开关同行。官网的灯光辉光靠
        /// 引擎精灵图（SpriteLights）与 envMapIntensity，
        /// SceneKit 无对应物——前 LED（hu_dadeng_LED）与
        /// 尾门 LED（trunk_wd_led）以 emission 补光（与 App
        /// 车灯自建材质同口径）。配置里另有
        /// light_map_c_kaideng 灯图集材质，但 ModelSwitching
        /// 任何条目都未引用它（官网运行时不换图集），故不换。
        /// 全部走 pristine 副本换新（不原地改材质）；关态 /
        /// nil 时同一函数以关态重落即精确还原。外观重建
        /// 收尾与模型加载完成重放都会再调本函数防冲掉
        func applyTigerDemoEffects(to root: SCNNode? = nil) {
            guard modelKind == .tiggo8,
                  let root = root ?? carPivot else { return }
            root.childNode(withName: "hu_dadeng_glass", recursively: true)?
                .isHidden = tigerDemoLightsOn
            for node in geometryNodes(root) {
                guard let geo = node.geometry,
                      let pristine = pristineMats[ObjectIdentifier(geo)]
                else { continue }
                // 几何节点名可能是 USD 的 prim 名，语义名在
                // 父 Xform 上——两者拼接匹配（与 rig 的
                // childNode(withName:) 口径互补）
                let nn = ((node.name ?? "") + "/" + (node.parent?.name ?? ""))
                    .lowercased()
                if nn.contains("trunk_wd_dengke_glass") {
                    geo.materials = pristine.map { src in
                        let m = src.copy() as! SCNMaterial
                        if tigerDemoLightsOn {
                            m.lightingModel = .physicallyBased
                            m.diffuse.contents = UIColor(white: 0x1F / 255.0, alpha: 1)
                            m.transparency = 0.9
                            m.metalness.contents = CGFloat(0.4)
                            m.roughness.contents = CGFloat(0)
                            m.clearCoat.contents = CGFloat(1)
                        }
                        return m
                    }
                } else if nn.contains("trunk_wd_red_plastic") {
                    geo.materials = pristine.map { src in
                        let m = src.copy() as! SCNMaterial
                        if tigerDemoLightsOn {
                            m.lightingModel = .physicallyBased
                            m.diffuse.contents = UIColor(red: 1, green: 0, blue: 0, alpha: 1)
                            m.metalness.contents = CGFloat(1)
                            m.roughness.contents = CGFloat(0.57)
                            // v228：官网 kaideng_xiaoguo 无
                            // emissive，显式归黑（v224 自创的
                            // 红色 emission 已删）
                            m.emission.contents = UIColor.black
                            m.emission.intensity = 0
                        }
                        return m
                    }
                } else if nn.contains("hu_dadeng_led") {
                    geo.materials = pristine.map { src in
                        let m = src.copy() as! SCNMaterial
                        if tigerDemoLightsOn {
                            m.emission.contents = UIColor.white
                            m.emission.intensity = 2.0
                        }
                        return m
                    }
                } else if nn.contains("trunk_wd_led") {
                    geo.materials = pristine.map { src in
                        let m = src.copy() as! SCNMaterial
                        if tigerDemoLightsOn {
                            m.emission.contents = UIColor(red: 1, green: 0.06, blue: 0.04, alpha: 1)
                            m.emission.intensity = 2.0
                        }
                        return m
                    }
                } else if nn.contains("hub_luntai")
                            || pristine.contains(where: {
                                ($0.name ?? "").lowercased() == "luntai"
                            }) {
                    geo.materials = pristine.map { src in
                        let m = src.copy() as! SCNMaterial
                        if tigerDemoEngineOn {
                            // v228 yijianqidong（官网
                            // MeshPhysicalMaterial 原口径）：
                            // 同贴图 + 法线（照 pristine）、
                            // multiply #1C1C1C、去 AO、金属 0 /
                            // 粗糙 1（three.js 默认值）。v224
                            // 的纯黑事故源于 #1C1C1C 叠在 0.5
                            // 压暗的改造基底上；本版基底已恢复
                            // 作者原值，此处从 pristine 直出，
                            // 关态即 pristine luntai 原样
                            m.lightingModel = .physicallyBased
                            m.multiply.contents = UIColor(white: 0x1C / 255.0, alpha: 1)
                            m.metalness.contents = CGFloat(0)
                            m.roughness.contents = CGFloat(1)
                            m.ambientOcclusion.contents = nil
                        }
                        return m
                    }
                }
            }
            // v228：车轮自转与一键启动同开关（官网
            // playWheel("lungu_zhuan") 的动作本体）
            setTigerWheelSpin(tigerDemoEngineOn, root: root)
        }

        /// 车灯生效（v79 双通道）：只遍历 Coordinator 持有的自建材质
        ///（lampMats），两个通道同时写——
        /// 通道一 emission（v78 路线保留）：分色（大灯纯白 / 尾灯红，Lu 定）
        /// + 强度（currentLightsOn ? 3.0 : 0，本版由 2.5 提到 3.0）。
        /// 通道二 diffuse 互换（v79 新增）：开灯时 diffuse.contents 换成纯
        /// 发光色（大灯近白 (1, 0.98, 0.92) / 尾灯红 (1, 0.05, 0.03)），
        /// 关灯时换回 setupLampMaterials 保存的 offDiffuse（pristine 原引用）。
        /// 为什么双写：v72/v75/v78 三轮纯 emission 在这批 USD 几何上实机
        /// 全灭，而 diffuse 是本模型已实证有效的通道（车漆 multiply、内饰
        /// 染色、玻璃、卡钳全靠它生效）——无论 emission 是否被吞，开关都
        /// 有肉眼可见的变化。关灯外观的其余参数（transparency 等）不动。
        /// 调用点：setLights（唯一入口）、setDemoState 收尾（无条件重申
        /// 一次，堵状态路径的漏）、setupLampMaterials 装好后（初始化）。
        func applyLampState() {
            let intensity: CGFloat = currentLightsOn ? 3.0 : 0
            for lamp in lampMats {
                lamp.mat.emission.contents = lamp.isHead
                    ? UIColor.white
                    : UIColor(red: 1.0, green: 0.06, blue: 0.04, alpha: 1)
                lamp.mat.emission.intensity = intensity
                if currentLightsOn {
                    lamp.mat.diffuse.contents = lamp.isHead
                        ? UIColor(red: 1.0, green: 0.98, blue: 0.92, alpha: 1)
                        : UIColor(red: 1.0, green: 0.05, blue: 0.03, alpha: 1)
                } else {
                    lamp.mat.diffuse.contents = lamp.offDiffuse
                }
            }
        }

        // MARK: 背景（v87：图片主题整套移除，恒纯色单一路径）

        /// 已应用的纯色值（updateUIView 高频调用，按值去重，变了才应用）
        private var appliedBgColor: UIColor?

        /// 背景应用：scene.background = 所选背景色，SCNFloor 纯色 diffuse
        /// + reflectivity 三车型统一 0.45（v210：PRO 反射回开，见 makeUIView 注）、不透明（即 v86 的 flat 口径）；lightingModel
        /// 恒 .constant（地板创建时即此值，v35 定版：地面不吃光照、恒定
        /// 色 = 背景色，不拉地平线色块）
        /// 舞台节点挂 scene.rootNode，rebuildAppearance / capturePristine
        /// 只遍历 carPivot，天然不碰
        /// 灯光设置（v173 三面漫射，取代 v138–v164 的主光/聚光/辅光
        /// 旧制）：首页外观光照的灯数量——1 = 正面方向光 430，
        /// 2 = +左面 430，3 = +右面 430（默认档 = 正/左/右三面），
        /// 4 = +顶部漫射 320，5 = +轮廓光 380（后上勾边）。四盏
        /// 主光全是方向光、全不投阴影，照射均匀散开。设置页点按
        /// 循环切换，经 updateUIView 下发、按值去重、即时生效；
        /// 只管首页外观场景，内饰页（InteriorSceneView）不走这里。
        func applyLightCount(_ n: Int) {
            let count = min(max(n, 1), 5)
            guard count != appliedLightCount else { return }
            appliedLightCount = count
            // v173 三面漫射口径：1 = 正面，2 = +左面，3 = +右面
            // （默认档即正/左/右三面），4 = +顶部漫射，5 = +轮廓光
            frontNode?.light?.intensity = count >= 1 ? 430 : 0
            leftNode?.light?.intensity = count >= 2 ? 430 : 0
            rightNode?.light?.intensity = count >= 3 ? 430 : 0
            topNode?.light?.intensity = count >= 4 ? 320 : 0
            rimNode?.light?.intensity = count >= 5 ? 380 : 0
        }

        func applyBackground(bg: UIColor, view: SCNView) {
            guard appliedBgColor?.isEqual(bg) != true,
                  let scene = view.scene else { return }
            appliedBgColor = bg
            let root = scene.rootNode
            let floorNode = root.childNode(withName: "reflectFloor", recursively: false)
            let floor = floorNode?.geometry as? SCNFloor
            let floorMat = floorNode?.geometry?.firstMaterial
            scene.background.contents = bg
            floorMat?.lightingModel = .constant
            floorMat?.diffuse.contents = bg
            floorMat?.transparency = 1
            // v210：与 makeUIView 的地板创建同口径——三车型
            // 统一 0.45（PRO 反射回开，.ips 已证与闪退无关）
            floor?.reflectivity = 0.45
        }

        /// 车模外观参数（车漆 / 玻璃膜 / 内饰 / 氛围灯 / 轮毂 / 卡钳）变更时整组重建
        func reapplyAppearance(paint: UIColor, appearance: ModelAppearance) {
            guard let pivot = carPivot else { return }
            paintMaterials = rebuildAppearance(pivot, paint: paint, appearance: appearance)
            appliedPaint = paint
            appliedAppearance = appearance
        }

        /// PRO 车牌号变更重绘（v203，updateUIView 调用）：底图
        /// 取导入时缓存的原贴图（applyProPlateTexture 已填
        /// 缓存），重画后由调用方写回 plateMaterials 的
        /// diffuse.contents。v204：底图取不到时与导入时同
        /// 口径走合成兜底，不再静默放弃重绘
        func proPlateImage(text: String) -> UIImage? {
            guard let pivot = carPivot else { return nil }
            let base = SceneCarView.proPlateBaseImage(from: pivot)
                ?? SceneCarView.proPlateSyntheticBase()
            return SceneCarView.proPlateImage(text: text, base: base)
        }

        /// 转速档位 → 速度倍率（v210）：medium = 1× = 现行
        /// 32 秒一圈；slow = 0.5×（64 秒）、fast = 2×（16 秒）、
        /// off = 0（不转）
        static func rotateFactor(_ raw: String) -> Double {
            switch raw {
            case "off": return 0
            case "slow": return 0.5
            case "fast": return 2
            default: return 1
            }
        }

        /// 横向 360° 自动旋转（只转 yaw，永远看不到车底）：
        /// 一圈时长 = 32 秒 / 当前转速倍率；off 档只记账不挂动作
        func startAutoRotate(_ pivot: SCNNode) {
            spinWanted = true
            let factor = Self.rotateFactor(rotateSpeed)
            guard factor > 0 else {
                pivot.removeAction(forKey: "spin")
                return
            }
            let spin = SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0,
                                          duration: 32 / factor)
            pivot.runAction(SCNAction.repeatForever(spin), forKey: "spin")
        }

        /// 转速档位下发（v210，updateUIView 调用）：按值去重；
        /// 自转应转且不在手势中时当场以新档重启动作（rotateBy
        /// 是相对旋转，重启不跳角度）；手势中只记账，松手
        /// startAutoRotate 自然按新档起转
        func applyRotateSpeed(_ raw: String) {
            guard raw != rotateSpeed else { return }
            rotateSpeed = raw
            guard let pivot = carPivot, spinWanted,
                  !cameraGestureActive else { return }
            startAutoRotate(pivot)
        }

        /// 开场驶入准备：启动动画还在播时等它结束的广播；已结束（如登录后才进首页）直接播
        func armIntro(_ pivot: SCNNode) {
            if SplashState.done {
                playIntro(pivot)
            } else {
                // v145：内容层提前挂载在启动图下面渲染（RootView
                // v145 时序），此刻起就把车钉在入场起点（屏幕右侧
                // 外，与 playIntro 起点同值、先按最终公式申明
                // scale）——交接淡出开始的那一帧起，车要么还在画
                // 外起点、要么已在滑行途中，绝不先以落位姿态在画
                // 面中部露脸再跳去起点（旧时序下淡出头一两帧车是
                // 落位姿态，是 Lu 录屏里「中部先空/中途弹出」观感
                // 的一半来源）。广播到达后 playIntro 照常起步，
                // 起点同值、重复钉固无副作用
                applyModelScale()
                // v173：钉固点 = 弧线驶入起点 P0 与起步 yaw（与
                // playIntro 内贝塞尔起点/初始切线同值：切线
                // (−2.55, 0.90) → yaw = atan2(−2.55, 0.90) ≈ −1.231）
                pivot.position = SCNVector3(6.89, 0, -3.21)
                pivot.eulerAngles = SCNVector3(0, -1.231, 0)
                introObserver = NotificationCenter.default.addObserver(
                    forName: .cherySplashDone, object: nil, queue: .main) { [weak self] _ in
                    self?.playIntro(pivot)
                }
            }
        }

        /// 开场驶入（Lu v40 首创；v117 曾改左后远处斜线驶入；v126 改回
        /// 屏幕右侧滑入；v173 改为右前方打方向弧线驶入，Lu 实测
        /// v172 直线版「闪进来、飘进来」后定）：三次贝塞尔弧线，
        /// 车头咬合切线、前轮带转向角、轮转按弧长同步，1.8s 刹车
        /// 型减速，广播与启动页硬切同帧、全程可见（细节见函数内
        /// 注）。落位位置/朝向/相机取景与静止构图严丝合缝；停稳
        /// 后角度留在终值不复位。地面是 SCNFloor（无限延展），
        /// 起点仍在地板之上。
        func playIntro(_ pivot: SCNNode) {
            guard !introPlayed else { return }
            introPlayed = true
            if SplashState.introPlayedThisLaunch {
                // 本次启动已播过驶入（如退出重登后首页重建）：不再重播，
                // 车直接归位自转（Lu v51：只有冷启动才从右侧开出来）
                if let o = introObserver {
                    NotificationCenter.default.removeObserver(o)
                    introObserver = nil
                }
                pivot.position = SCNVector3(0, 0, 0)
                pivot.eulerAngles = SCNVector3(0, 0, 0)
                startAutoRotate(pivot)
                // v147：本径没有入场过程，组件车图挂起直接放行
                introCompleted = true
                flushPendingWidgetRender()
                return
            }
            SplashState.introPlayedThisLaunch = true
            if let o = introObserver {
                NotificationCenter.default.removeObserver(o)
                introObserver = nil
            }
            // v173 入场重做（Lu 实测 v172 后定，两条根因）：
            // ①「闪进来」——广播旧制在硬切前 0.35s 发出，车在启动
            // 图下空跑大半程，露脸时已近落位；已改 CheryCarApp：
            // 广播与硬切同帧，启动页结束、车已加载完才起步，全程
            // 可见。②「飘进来」——旧路径 yaw 恒 0 直线平移，像传
            // 送带横移；新入场是从右前方打方向开进来：三次贝塞尔
            // 弧线（地面内），车头全程咬合路径切线（起步 yaw ≈
            // −70°、末段收直为 0），前轮带转向角（中段最足、两头
            // 归零），轮转按弧长 ÷ 轮半径与路程严格同步。速度 =
            // 1−(1−t)^2.4 的刹车型减速、全程 1.8s（v172 的 0.9s
            // 四次方曲线峰值过陡，观感仍是「唰」一下）。落位后接
            // v172 的刹车点头 settle。
            // 弧线控制点：P0 在落位相机右前方画外（逐项核过整车
            // 含倒影不出画、且离相机够远不糊脸）；P2 在落位正
            // 后方，末段沿 +Z 正直开进车位，收尾姿态与静止构图
            // 严丝合缝。起步前按最终公式重申 scale（v126 钉固，
            // 入场全程即设置值）。
            applyModelScale()
            let p0 = (x: 6.89, z: -3.21)
            let p1 = (x: 4.34, z: -2.31)
            let p2 = (x: 0.0, z: -2.4)
            let p3 = (x: 0.0, z: 0.0)
            func bez(_ u: Double) -> (x: Double, z: Double) {
                let v = 1 - u
                let a = v * v * v, b = 3 * v * v * u
                let c = 3 * v * u * u, d = u * u * u
                return (a * p0.x + b * p1.x + c * p2.x + d * p3.x,
                        a * p0.z + b * p1.z + c * p2.z + d * p3.z)
            }
            func bezTan(_ u: Double) -> (x: Double, z: Double) {
                let v = 1 - u
                return (3 * v * v * (p1.x - p0.x) + 6 * v * u * (p2.x - p1.x) + 3 * u * u * (p3.x - p2.x),
                        3 * v * v * (p1.z - p0.z) + 6 * v * u * (p2.z - p1.z) + 3 * u * u * (p3.z - p2.z))
            }
            // 弧长表（201 点采样累积弦长）：轮转角 = 已行弧长 ÷
            // 轮半径，与路径形状无关地严格同步
            var arcTable: [Double] = [0]
            var prevPt = bez(0)
            for i in 1...200 {
                let pt = bez(Double(i) / 200)
                arcTable.append(arcTable[i - 1] + hypot(pt.x - prevPt.x, pt.z - prevPt.z))
                prevPt = pt
            }
            let totalLen = arcTable[200]
            func arcLen(_ u: Double) -> Double {
                let f = min(max(u, 0), 1) * 200
                let i = min(Int(f), 199)
                return arcTable[i] + (arcTable[i + 1] - arcTable[i]) * (f - Double(i))
            }
            let startTan = bezTan(0)
            let startYaw = atan2(startTan.x, startTan.z)
            pivot.position = SCNVector3(Float(p0.x), 0, Float(p0.z))
            pivot.eulerAngles = SCNVector3(0, Float(startYaw), 0)
            // 轮胎世界半径（模型局部实测 0.343 × pivot 当前缩放）
            let wheelR = 0.343 * Double(pivot.scale.x)
            let drive = SCNAction.customAction(duration: 1.8) { [weak self] node, elapsed in
                guard let self else { return }
                let rawT = min(max(Double(elapsed) / 1.8, 0), 1)
                let u = 1 - pow(1 - rawT, 2.4)
                let pt = bez(u)
                let tan = bezTan(u)
                node.position = SCNVector3(Float(pt.x), 0, Float(pt.z))
                var e = node.eulerAngles
                e.y = Float(atan2(tan.x, tan.z))
                node.eulerAngles = e
                let roll = Float(arcLen(u) / wheelR)
                // 前轮转向角：中段最足（≈22°）、两头归零——打方向
                // 的可见证据；轮序 [左前, 右前, 左后, 右后]
                let steer = Float(0.38 * sin(Double.pi * u))
                for (idx, w) in self.wheelPivots.enumerated() {
                    w.eulerAngles.x = roll
                    if idx < 2 { w.eulerAngles.y = steer }
                }
            }
            // v172 停稳俯仰（与减速曲线配套）：落位后车身绕横轴走
            // 一个刹车点头——0.11s 内压到约 0.75°，随后阻尼衰减、
            // 过零一次（悬架回弹）收束回 0，总长 0.6s。编进同一
            // group（先等驶入的 1.8s）：与驶入同生共死，
            // cancelIntro 摘组即连带取消（车已归位、无从俯仰）
            let settle = SCNAction.customAction(duration: 0.6) { node, elapsed in
                let u = min(max(Double(elapsed) / 0.6, 0), 1)
                let amp = 0.013
                let th: Double
                if u < 0.18 {
                    th = amp * (u / 0.18)
                } else {
                    let v = (u - 0.18) / 0.82
                    th = amp * cos(v * .pi * 1.5) * exp(-(u - 0.18) * 2.0)
                }
                var e = node.eulerAngles
                e.x = Float(th)
                node.eulerAngles = e
            }
            let settleSeq = SCNAction.sequence([SCNAction.wait(duration: 1.8), settle])
            let group = SCNAction.group([drive, settleSeq])
            pivot.runAction(group, forKey: "intro") { [weak self] in
                guard let self else { return }
                // 收尾把轮角/转向角钉在终值（最后一帧 customAction
                // 未及跑时兜底）：滚角 = 全程弧长 ÷ 轮半径、前轮
                // 转向归零、车头 yaw 与俯仰同钉回 0
                let finalRoll = Float(totalLen / wheelR)
                for (idx, w) in self.wheelPivots.enumerated() {
                    w.eulerAngles.x = finalRoll
                    if idx < 2 { w.eulerAngles.y = 0 }
                }
                var pe = pivot.eulerAngles
                pe.x = 0
                pe.y = 0
                pivot.eulerAngles = pe
                self.startAutoRotate(pivot)
                // v147：入场收尾——放行入场期间挂起的组件车图重渲
                self.introCompleted = true
                self.flushPendingWidgetRender()
            }
        }

        /// 驶入途中被用户操作（拖动）：取消驶入，车直接归位
        func cancelIntro(_ pivot: SCNNode) {
            introPlayed = true
            SplashState.introPlayedThisLaunch = true   // 中途取消也算播过，之后不再重播
            if let o = introObserver {
                NotificationCenter.default.removeObserver(o)
                introObserver = nil
            }
            if pivot.action(forKey: "intro") != nil {
                pivot.removeAction(forKey: "intro")
                pivot.position = SCNVector3(0, 0, 0)
                // v173：弧线驶入带 yaw 与前轮转向角，取消时一并归位
                pivot.eulerAngles = SCNVector3(0, 0, 0)
                for (idx, w) in wheelPivots.enumerated() where idx < 2 {
                    w.eulerAngles.y = 0
                }
            }
            // v147：入场被取消同样算收尾——放行挂起的组件车图重渲
            introCompleted = true
            flushPendingWidgetRender()
        }

        /// 小组件车图去重：车漆、车牌、灯数量、姿态角度或真实状态变了
        /// 才重渲（updateUIView 高频调用，靠这里挡住；都没变绝不反复渲）。
        /// v142 起状态纳入去重键：车况 3 秒轮询有新数据且状态变化时
        /// 跟着重渲，组件上的车与数字快照同新鲜度地反映开合/灯光。
        /// v147 起多一道入场闸：入场未收尾（introCompleted == false）
        /// 时只把最新参数挂起、绝不真渲（根因见 introCompleted 注释），
        /// 收尾由 flushPendingWidgetRender 补渲；挂起期间不更新去重
        /// 键，后续 updateUIView 会以最新值覆盖挂起参数，不丢不旧。
        /// v149 起入场后也不再同步真渲（Lu 12:42 实报：App 整体变
        /// 卡、动态跟随动作卡顿——2026-11-29 验过的跟随流畅度出现
        /// 回归）。账算在本函数头上：v142 把状态纳入去重键后，每次
        /// updateUIView 只要状态与上次不同就同步走一遍
        /// renderAndSave 全程——SCNScene(url:) 重载 10,991,055 B
        /// 的 USDZ 并建整场（prepareWidgetPivot 全管线）+ 新
        /// SCNRenderer 两次 960×600 MSAA4X 离屏快照 + PNG 编码
        /// + 写盘，全程主线程（单次量级与 v147 实测冻住入场的那
        /// 次同源，数百毫秒）。动态跟随恰是状态连续变化的过程：
        /// 每变一次先在主线程堵一发，跟随动画的帧被成段吃掉；平
        /// 时 3 秒轮询遇状态变化同理，构成整体卡顿。修法两层：
        /// ① 本函数只攒批 + 稳定窗调度（静默 0.9s / 上限 4s，
        /// 见 scheduleWidgetRenderFlush），跟随进行中不派发；
        /// ② flush 后真渲走 WidgetCarRender 的后台串行队列且只
        /// 渲最新一份（见 renderAndSaveAsync）。修后本函数在主线
        /// 程只剩 Equatable 去重比对 + 存参数 + 重排一个
        /// DispatchWorkItem，微秒级；跟随动画期间主线程不再出现
        /// 百毫秒级同步块。渲染质量/状态同步口径与 v142 定版完
        /// 全一致，只是换了线程与时机。
        func renderWidgetCarIfNeeded(modelURL: URL, paint: UIColor, plate: String,
                                     appearance: ModelAppearance, lightCount: Int,
                                     yawDeg: Double, pitchDeg: Double,
                                     state: CarModelState) {
            if let p = lastRenderPaint, p.isEqual(paint), lastRenderPlate == plate,
               lastRenderModelURL == modelURL,
               lastRenderLightCount == lightCount,
               lastRenderYaw == yawDeg, lastRenderPitch == pitchDeg,
               lastRenderState == state { return }
            if !introCompleted {
                pendingWidgetRender = (modelURL: modelURL, paint: paint, plate: plate,
                                       appearance: appearance, lightCount: lightCount,
                                       yawDeg: yawDeg, pitchDeg: pitchDeg, state: state)
                return
            }
            // v149：入场后同样只攒不渲——存最新参数 + 稳定窗调度；
            // 去重键改在 flush 真正派发时落账（与入场闸同一口径：
            // 挂起期间不落账，后续更新以最新值覆盖，不丢不旧）
            pendingWidgetRender = (modelURL: modelURL, paint: paint, plate: plate,
                                   appearance: appearance, lightCount: lightCount,
                                   yawDeg: yawDeg, pitchDeg: pitchDeg, state: state)
            scheduleWidgetRenderFlush()
        }

        /// 稳定窗调度（v149）：每来一笔新挂起就重排——静默 0.9s
        /// 后 flush；本轮攒批已满 4s 则不等静默、下一拍就 flush
        /// （长跟随里状态持续变化时组件图至多滞后约 4s+一轮渲
        /// 染，不会无限期不更新）
        private func scheduleWidgetRenderFlush() {
            if widgetRenderPendingSince == nil { widgetRenderPendingSince = Date() }
            widgetRenderWork?.cancel()
            let waited = Date().timeIntervalSince(widgetRenderPendingSince ?? Date())
            // v200：PRO 的一次离屏重渲要全量导入 430k 面模型，
            // 静默窗由 0.9s 放宽到 2s——动态跟随里短时多次状态
            // 变化攒得更厚、少渲几轮（攒批上限仍 4s 不变，去重
            // 键在 renderWidgetCarIfNeeded 已按全参数比对、同
            // 状态不重复渲）；其余车型维持 0.9s
            let quiet: TimeInterval = modelKind.usesProPipeline ? 2.0 : 0.9
            let delay = waited >= 4 ? 0 : quiet
            let work = DispatchWorkItem { [weak self] in
                self?.flushPendingWidgetRender()
            }
            widgetRenderWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        /// 把挂起的组件车图重渲派发出去（只派发最新一份；去重键
        /// 在此时才落账，与派发严格同拍）。v147 起供入场收尾调
        /// 用；v149 起稳定窗到点也走这里，且真渲已改为后台队列
        /// 异步执行（见 renderWidgetCar）——本函数在主线程只剩
        /// 落账 + 塞槽
        private func flushPendingWidgetRender() {
            guard introCompleted, let p = pendingWidgetRender else { return }
            pendingWidgetRender = nil
            widgetRenderWork?.cancel()
            widgetRenderWork = nil
            widgetRenderPendingSince = nil
            lastRenderPaint = p.paint
            lastRenderPlate = p.plate
            lastRenderModelURL = p.modelURL
            lastRenderLightCount = p.lightCount
            lastRenderYaw = p.yawDeg
            lastRenderPitch = p.pitchDeg
            lastRenderState = p.state
            renderWidgetCar(modelURL: p.modelURL, paint: p.paint, plate: p.plate,
                            appearance: p.appearance, lightCount: p.lightCount,
                            yawDeg: p.yawDeg, pitchDeg: p.pitchDeg, state: p.state)
        }

        /// 小组件车图渲染（v141 起委托 WidgetCarRender 共用渲染器）：
        /// 与设置页姿态预览同一条建场/取景/出图管线。v141 曾为统一口径
        /// 把组件图改成静态标准车，v142 按 Lu 要求恢复低趴 + 实时状态：
        /// 建场走 prepareWidgetPivot（首页同款 rig + 真实状态落位）并叠
        /// stance 缩放，预览同管线——统一与状态两者都保住。
        /// v149：本入口只把参数塞进 WidgetCarRender 的后台串行队
        /// 列（只渲最新一份），不在主线程真渲——账见
        /// renderWidgetCarIfNeeded 头注
        func renderWidgetCar(modelURL: URL, paint: UIColor, plate: String,
                             appearance: ModelAppearance, lightCount: Int,
                             yawDeg: Double, pitchDeg: Double,
                             state: CarModelState) {
            WidgetCarRender.renderAndSaveAsync((modelURL: modelURL, paint: paint,
                                                plate: plate, appearance: appearance,
                                                lightCount: lightCount,
                                                yawDeg: yawDeg, pitchDeg: pitchDeg,
                                                state: state))
        }

        /// 拖动旋转：横向转 yaw（车身自转轴）；纵向调相机俯仰角，但只允许从初始角度向上抬
        /// （手指下滑看车顶），不允许压到初始角度以下（Lu v35 定：不能向上滑看车底，
        /// 取消 v32 的无限制 orbit）。俯仰方位固定在 3/4 平面内，up 恒为世界向上。
        /// 拖动时暂停自转；松手时相机平滑恢复到固定 3/4 视角并立即恢复自转（Lu v32 要求）。
        @objc private func handlePan(_ g: UIPanGestureRecognizer) {
            guard let pivot = carPivot, let view = g.view else { return }
            switch g.state {
            case .began:
                cameraGestureActive = true
                spinWanted = false
                pivot.removeAction(forKey: "spin")
                cancelIntro(pivot)
                yaw = pivot.eulerAngles.y
            case .ended, .cancelled, .failed:
                cameraGestureActive = false
                cameraRestoreUntil = CACurrentMediaTime() + 0.55
                lastPanEnd = Date()
                startAutoRotate(pivot)
                // 松手恢复固定角度：飞回当前展开进度下的标准 3/4 视角
                //（rest 基准同步复位，捏合以此为基准；v118：基准位经
                // liftedRest 按 liftP 平移，展开态松手不把车拽回收起构图）
                if let cam = cameraNode {
                    let rest = liftedRest(liftP)
                    restPos = rest.pos
                    restTarget = rest.target
                    restUp = SCNVector3(0, 1, 0)
                    SCNTransaction.begin()
                    SCNTransaction.animationDuration = 0.55
                    SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    Self.setCamera(cam, position: restPos, target: restTarget, up: restUp)
                    SCNTransaction.commit()
                }
            default:
                break
            }
            guard g.state == .changed, let cam = cameraNode else { return }
            let t = g.translation(in: view)
            g.setTranslation(.zero, in: view)
            yaw += Float(t.x) * 0.0075
            pivot.eulerAngles = SCNVector3(0, yaw, 0)
            if t.y != 0 {
                // 纵向俯仰钳制：下限 = 初始视角俯仰角 30°（≈0.5236，Lu v38 定），
                // 上限 1.35（约 77°，接近俯视但不越过车顶）。手指下滑 → 俯仰角变大 →
                // 相机升高看车顶；手指上滑最多回到初始角度，看不到车底。
                let off = SCNVector3(restPos.x - restTarget.x,
                                     restPos.y - restTarget.y,
                                     restPos.z - restTarget.z)
                let len = sqrt(off.x * off.x + off.y * off.y + off.z * off.z)
                let horiz = sqrt(off.x * off.x + off.z * off.z)
                let el = min(max(atan2(off.y, horiz) + Float(t.y) * 0.005, 0.5236), 1.35)
                let ch = len * cos(el) * 0.70710678
                restPos = SCNVector3(restTarget.x + ch,
                                     restTarget.y + len * sin(el),
                                     restTarget.z + ch)
                restUp = SCNVector3(0, 1, 0)
                Self.setCamera(cam, position: restPos, target: restTarget, up: restUp)
            }
        }

        // MARK: 向量小工具（orbit 连续旋转用）

        static func vnorm(_ a: SCNVector3) -> SCNVector3 {
            let l = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
            return l > 0 ? SCNVector3(a.x / l, a.y / l, a.z / l) : a
        }

        static func vcross(_ a: SCNVector3, _ b: SCNVector3) -> SCNVector3 {
            SCNVector3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        }

        /// Rodrigues 旋转：向量 v 绕单位轴 axis 转 angle 弧度
        static func vrotate(_ v: SCNVector3, axis: SCNVector3, angle: Float) -> SCNVector3 {
            let c = cos(angle), s = sin(angle)
            let kxv = vcross(axis, v)
            let kdv = axis.x * v.x + axis.y * v.y + axis.z * v.z
            return SCNVector3(v.x * c + kxv.x * s + axis.x * kdv * (1 - c),
                              v.y * c + kxv.y * s + axis.y * kdv * (1 - c),
                              v.z * c + kxv.z * s + axis.z * kdv * (1 - c))
        }

        /// 单击车辆（v118）：切换首页控制层展开/收起（俯视已取消）。
        /// 刚拖动结束的那一下不触发（防误触）。
        @objc private func handleTap(_ g: UITapGestureRecognizer) {
            if Date().timeIntervalSince(lastPanEnd) < 0.25 { return }
            // 空调面板打开时，单击场景 = 点空白收起面板（与再点空调
            // 瓷砖并列的关闭方式），不切换控制层。面板与九宫格是
            // SwiftUI 浮层、点不到场景层
            if acPanelOpen {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onBlankTap?()
                return
            }
            // 顶部顶栏带是浮层 UI（车名 / 设置按钮）：收起态点在那一带
            // 落空时不触发切换，治「点击车辆名称有时会误触」（Lu v44）；
            // 展开态车模上移、构图主体就在上方，不再设此豁免带
            if liftP < 0.5, let v = scnView, g.location(in: v).y < 120 { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onModelTap?()
        }

        // MARK: 模型状态动画（v66：玻璃加深 / 车灯 / 车门 / 车窗 / 天窗 / 后备箱）

        /// 一扇门的动画骨架：铰链 pivot + 玻璃滑动节点（下标与状态数组对齐，缺失为 nil）
        private struct DoorRig {
            let pivot: SCNNode
            let openAngle: Float          // 开门目标 yaw（左 −55° / 右 +55°，符号已验算）
            let glass: SCNNode?           // 该门玻璃顶层节点（已在 pivot 内）
            let glassHomeY: Float         // 玻璃节点初始 local y（下滑只做相对偏移）
            let glassHeight: Float        // 玻璃高（pivot 空间），下滑量 = 比例 × 此值
        }

        /// 一面后视镜的动画骨架：内侧下缘子 pivot + 折叠目标 yaw（符号见 makeMirrorRig）
        private struct MirrorRig {
            let pivot: SCNNode
            let foldedAngle: Float        // 左 +65° / 右 −65°（v78 校准，见 makeMirrorRig）
        }

        private var doorRigs: [DoorRig?] = []   // 顺序：左前 / 右前 / 左后 / 右后
        private var mirrorRigs: [MirrorRig] = []  // 左 / 右（在门 pivot 内，随门走）
        private var wheelPivots: [SCNNode] = []   // 四轮 pivot（v115，顺序同 wheelCenters：左前 / 右前 / 左后 / 右后）
        private var sunroofPivot: SCNNode?
        private var sunroofHome = SCNVector3(0, 0, 0)
        private var sunroofSlide: Float = 0
        private var trunkPivot: SCNNode?
        private var hoodPivot: SCNNode?

        // MARK: PRO 官方动画（v199：参数表驱动，与艾瑞泽8 的合成
        // pivot rig 完全分家——官方枢轴 + 官方轨道，见 ProAnimation）

        /// 一条 PRO clip 的驱动盒：目标节点 + 轨道 + 当前进度。
        /// 进度由 SCNAction 逐帧回写（渲染线程）与状态层读取
        /// （主线程）共享，故用类盒单例持有，字典本身只在
        /// setupProRig 时整体换新
        private final class ProDriver {
            /// 一条 clip 的全部节点绑定（PRO 恒 1 个；瑞虎8
            /// PRO 后备箱 5 个：盖体 + 四段撑杆，同 progress
            /// 一起采样落位）
            let bindings: [(node: SCNNode, track: ProAnimationTable.Track)]
            let duration: Float
            var current: Float = 0
            init(bindings: [(node: SCNNode, track: ProAnimationTable.Track)],
                 duration: Float) {
                self.bindings = bindings
                self.duration = duration
            }
            /// 主节点（动作挂载点：多绑定时挂在第一个节点上，
            /// 闭包内逐绑定落位）
            var node: SCNNode { bindings[0].node }
            func apply(progress: Float) {
                for b in bindings {
                    ProAnimationTable.apply(b.track, progress: progress, to: b.node)
                }
            }
        }

        /// 全部 PRO 驱动盒（key = clip 名）；空 = 非 PRO 车型 /
        /// 参数表缺失，PRO 状态应用整体 no-op
        private var proDrivers: [String: ProDriver] = [:]
        /// PRO 目标节点导入时的 local TRS（home）：在 normalize
        /// 之后、任何驱动之前捕获——仅作落位基准记录，驱动写
        /// 的是参数表绝对值（首帧 = rest，与 home 等价）
        private var proHome: [String: (pos: SCNVector3, ori: SCNQuaternion)] = [:]
        // 车灯自建材质 lampMats 声明在外观区（currentLightsOn 旁，v78）
        /// 氛围灯光带（v73）：五条光带共用的一个专用材质（发光只动它，
        /// 与外观重建完全隔离——重建按节点名 ambientStrip 前缀跳过光带节点）
        private var ambientStripMats: [SCNMaterial] = []
        /// 氛围灯光带节点（v149）：关灯时整条隐藏（见 updateAmbientStrips
        /// 头注）——节点引用独立保存，门带重挂进门 pivot 后引用仍有效
        private var ambientStripNodes: [SCNNode] = []
        /// 真实状态（applyModelState 收到的原样）与合并演示覆盖后的有效状态（实际驱动动画的）
        private var lastRawState: CarModelState?
        private var lastEffectiveState: CarModelState?
        // 首页演示模式的手动覆盖（v71，纯展示层内存态）：非 nil = 六项全量覆盖；
        // nil = 零覆盖（未进演示 / 动态跟随开 / 已退出），模型回到真实状态跟随
        private var demoOverride: CarModelState?

        // MARK: 节点查找小工具（状态动画专用）

        /// 名字命中 pred、且祖先（到 root 为止）都没命中的最顶层节点
        private func topmostNodes(_ root: SCNNode, matching pred: (String) -> Bool) -> [SCNNode] {
            var out: [SCNNode] = []
            func walk(_ node: SCNNode, ancestorMatched: Bool) {
                for child in node.childNodes {
                    let hit = pred((child.name ?? "").lowercased())
                    if hit && !ancestorMatched { out.append(child) }
                    walk(child, ancestorMatched: ancestorMatched || hit)
                }
            }
            walk(root, ancestorMatched: false)
            return out
        }

        /// root 子树内全部带几何体的节点（含 root 本身）
        private func geometryNodes(_ root: SCNNode) -> [SCNNode] {
            var out: [SCNNode] = []
            if root.geometry != nil { out.append(root) }
            root.enumerateChildNodes { n, _ in
                if n.geometry != nil { out.append(n) }
            }
            return out
        }

        /// 一组几何节点在 space 空间里的并集包围盒（铰链/滑程运行时求，不写死数值）
        private func unionBBox(_ nodes: [SCNNode], in space: SCNNode) -> (min: SCNVector3, max: SCNVector3) {
            var mn = SCNVector3(Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude)
            var mx = SCNVector3(-Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude)
            for node in nodes {
                let (bmn, bmx) = node.boundingBox
                for cx in [bmn.x, bmx.x] {
                    for cy in [bmn.y, bmx.y] {
                        for cz in [bmn.z, bmx.z] {
                            let world = node.convertPosition(SCNVector3(cx, cy, cz), to: nil)
                            let p = space.convertPosition(world, from: nil)
                            mn = SCNVector3(min(mn.x, p.x), min(mn.y, p.y), min(mn.z, p.z))
                            mx = SCNVector3(max(mx.x, p.x), max(mx.y, p.y), max(mx.z, p.z))
                        }
                    }
                }
            }
            return (mn, mx)
        }

        /// 建 pivot 并把 nodes 保世界变换地挂到它下面（铰链旋转的地基）。
        /// v75 协议（顺序写错就全车散架）：pivot 先加进 parent 并设好 position
        ///（= parent 空间的铰链点）；再逐个节点在它还挂在原父级时求
        /// pivot.convertTransform(node.transform, from: node.parent)，然后才摘下、
        /// 挂入、回填该 transform。调用方须保证 hinge 与 nodes 的包围盒都在
        /// parent 的空间里求（rig 的 parent 自 v75 起一律是 carRoot，见 setupModelState）。
        private func makePivot(parent: SCNNode, at hinge: SCNVector3, nodes: [SCNNode]) -> SCNNode {
            let pivot = SCNNode()
            parent.addChildNode(pivot)
            pivot.position = hinge
            for node in nodes {
                guard let oldParent = node.parent else { continue }
                let t = pivot.convertTransform(node.transform, from: oldParent)
                node.removeFromParentNode()
                pivot.addChildNode(node)
                node.transform = t
            }
            return pivot
        }

        // MARK: PRO 官方动画驱动（v199）

        /// 官方管线 rig 建置：按名直达官方 Xform 组（名字在
        /// 全模型各出现恰好一次，已离线核过），捕获其导入后
        /// local TRS 为 home。不调 makePivot、不合成铰链——
        /// 枢轴就是作者建在铰链处的节点本身。油箱盖节点一并
        /// 登记（PRO 参数表里有它的 clip），但 CarModelState
        /// 无对应状态字段，本版不驱动（MAP §4：不要硬塞进
        /// 现有状态）。
        /// v220 泛化：clip 与节点名按当前车型的参数表取——
        /// PRO 17 条（clip 名 = 节点名、单绑定）；瑞虎8 PRO
        /// 6 条（门 ×4 / 天窗 / 后备箱，其中后备箱一条 clip
        /// 绑 5 个节点）。表中没有的 clip 不登记，对应状态驱
        /// 动天然 no-op（瑞虎8 PRO 无车窗 / 后视镜 / 把手 /
        /// 油箱盖官方动画，即是此理）
        private func setupProRig(_ carRoot: SCNNode) {
            proDrivers = [:]
            proHome = [:]
            let table = ProAnimationTable.clips(for: modelKind)
            let names: [String]
            switch modelKind {
            case .arrizo8pro:
                names = ["Door_LF", "Door_RF", "Door_LB", "Door_RB",
                         "Door_LF_Window", "Door_RF_Window",
                         "Door_LB_Window", "Door_RB_Window",
                         "Door_LF_Handle", "Door_RF_Handle",
                         "Door_LB_Handle", "Door_RB_Handle",
                         "Door_LF_RearviewMirror", "Door_RF_RearviewMirror",
                         "Roof_Sunroof", "Trunk_Body", "Body_FuelTankCap"]
            case .tiggo8pro:
                names = ["Door_LF", "Door_RF", "Door_LB", "Door_RB",
                         "Roof_Sunroof", "Trunk_Body"]
            case .tiggo8:
                // v223 第五代瑞虎8·虎款：官方动画只有四门 /
                // 尾门 / 车窗三组（车窗是全车玻璃一条耦合
                // clip，见 applyProState 的虎款分支）；无天
                // 窗 / 后视镜 / 把手 clip，对应驱动不建
                names = ["Door_LF", "Door_RF", "Door_LB", "Door_RB",
                         "Trunk_Body", "Windows"]
            default:
                names = []
            }
            for name in names {
                guard let clip = table[name] else { continue }
                var bindings: [(node: SCNNode, track: ProAnimationTable.Track)] = []
                for binding in clip.bindings {
                    guard let node = carRoot.childNode(withName: binding.name,
                                                       recursively: true)
                    else { continue }
                    proHome[binding.name] = (node.position, node.orientation)
                    bindings.append((node, binding.track))
                }
                guard !bindings.isEmpty else { continue }
                proDrivers[name] = ProDriver(bindings: bindings,
                                             duration: clip.duration)
            }
        }

        /// 把一条 clip 驱动到目标 progress：首次 / 不动画时直接
        /// 采样落位；动画时用 SCNAction.customAction 从当前进度
        /// 沿官方轨道推进 / 回退（时长 = 进度差 × clip 时长，
        /// 天窗三态的过渡时长天然按轨道弧长：关↔翘起 0.3333 秒、
        /// 翘起↔打开 1.1667 秒）。禁用 SCNTransaction 的
        /// easeInEaseOut + 端点 euler 写法——会抹掉官方剖面
        /// （车窗 key20 速率切换、天窗两段式），且 euler 口径对
        /// 右门镜像组是错的（MAP §6.2）
        private func proDrive(_ clip: String, toProgress target: Float,
                              animated: Bool) {
            guard let driver = proDrivers[clip] else { return }
            let node = driver.node
            node.removeAction(forKey: "pro_" + clip)
            let from = driver.current
            guard animated, from != target else {
                driver.current = target
                driver.apply(progress: target)
                return
            }
            let duration = TimeInterval(abs(target - from)) * TimeInterval(driver.duration)
            node.runAction(SCNAction.customAction(duration: duration) { _, elapsed in
                let p = duration > 0
                    ? from + (target - from) * Float(elapsed / CGFloat(duration))
                    : target
                driver.current = p
                driver.apply(progress: p)
            }, forKey: "pro_" + clip)
        }

        /// 门把手瞬时轨道：首末帧都是 rest、峰值在 0.5 秒——
        /// 只能作开关门切换时的伴随动作，触发后独立跑完 1 秒
        /// 自回位，不参与 progress 状态机（MAP §4）
        private func proPlayHandle(_ clip: String) {
            guard let driver = proDrivers[clip] else { return }
            let node = driver.node
            node.removeAction(forKey: "pro_" + clip)
            driver.current = 0
            let duration = TimeInterval(driver.duration)
            node.runAction(SCNAction.customAction(duration: duration) { _, elapsed in
                let p = duration > 0 ? min(Float(elapsed / CGFloat(duration)), 1) : 1
                driver.current = p
                driver.apply(progress: p)
            }, forKey: "pro_" + clip)
        }

        /// PRO 状态应用（applyEffectiveState 的 PRO 分支）：绑定
        /// 口径见 ANIMATION-MAP §4——门 0/1 沿轨道、窗 progress
        /// 直接采样官方耦合轨道（不做端点混合）、镜 0/1、天窗
        /// 三态 = 轨道时间 0 / 0.3333 / 1.5 秒（progress =
        /// 时间 / 1.5；翘起停在 key 10 的官方姿态，不是整条的
        /// 1/3）、后备箱 0/1。引擎盖无官方 clip（真实快照恒
        /// false），不驱动
        private func applyProState(_ s: CarModelState, first: Bool,
                                   prev: CarModelState?) {
            let doorClips = ["Door_LF", "Door_RF", "Door_LB", "Door_RB"]
            let windowClips = ["Door_LF_Window", "Door_RF_Window",
                               "Door_LB_Window", "Door_RB_Window"]
            let handleClips = ["Door_LF_Handle", "Door_RF_Handle",
                               "Door_LB_Handle", "Door_RB_Handle"]
            for i in 0..<4 {
                if i < s.doors.count, first || prev?.doors[i] != s.doors[i] {
                    proDrive(doorClips[i], toProgress: s.doors[i] ? 1 : 0,
                             animated: !first)
                    if !first { proPlayHandle(handleClips[i]) }
                }
                if i < s.windows.count, first || prev?.windows[i] != s.windows[i] {
                    proDrive(windowClips[i], toProgress: s.windows[i],
                             animated: !first)
                }
            }
            // v223 虎款车窗：官方只有一条全车玻璃耦合 clip
            //（open_window），没有逐窗轨道——四窗状态合成一
            // 个进度（取最大值：任一窗未全关即按最开的那扇
            // 落位）驱动 "Windows"；上面的逐窗 proDrive 对
            // 虎款无对应 driver、天然 no-op。天窗 / 后视镜虎
            // 款同样无 clip，下方两段对虎款自动 no-op
            if modelKind == .tiggo8 {
                let combined = s.windows.max() ?? 0
                let prevCombined = prev?.windows.max() ?? 0
                if first || prevCombined != combined {
                    proDrive("Windows", toProgress: combined,
                             animated: !first)
                }
            }
            if first || prev?.mirrorsFolded != s.mirrorsFolded {
                let target: Float = s.mirrorsFolded ? 1 : 0
                proDrive("Door_LF_RearviewMirror", toProgress: target,
                         animated: !first)
                proDrive("Door_RF_RearviewMirror", toProgress: target,
                         animated: !first)
            }
            if first || prev?.sunroof != s.sunroof {
                let target: Float
                switch s.sunroof {
                case 1:
                    // 翘起停点（轨道时间）：PRO = 0.3333 秒（key 10
                    // 的官方两段式停点）；瑞虎8 PRO 的官方轨道是
                    // 滑移 + 同步微翘的单一耦合运动、无独立停点，
                    // 取 0.5 秒处的轨道姿态作翘起位（v220）
                    let tiltTime: Float = modelKind == .tiggo8pro ? 0.5 : 0.3333333
                    let dur = proDrivers["Roof_Sunroof"]?.duration ?? 1.5
                    target = tiltTime / dur
                case 2: target = 1                        // 打开 = 轨道末帧
                default: target = 0
                }
                proDrive("Roof_Sunroof", toProgress: target, animated: !first)
            }
            if first || prev?.trunkOpen != s.trunkOpen {
                proDrive("Trunk_Body", toProgress: s.trunkOpen ? 1 : 0,
                         animated: !first)
            }
        }

        /// 模型状态动画地基（模型加载完成后调一次）：车门 / 后视镜 / 天窗 /
        /// 后备箱 / 引擎盖 pivot 化。v78 起灯材质也在这里装（setupLampMaterials：代码
        /// 自建材质，与外观重建彻底分家——rebuildAppearance 按 token 跳过
        /// 灯几何）；玻璃仍归 rebuildAppearance 的玻璃分支。
        /// v75 坐标系重建：车门 / 天窗 / 后备箱的 rig pivot 一律改挂 carRoot、铰链
        /// 一律在 carRoot 空间求。此前 pivot 建在各零件原来的 FBX Xform 父节点下，
        /// 那些父级帧相对车身是转过的，pivot 的本地 X/Y 轴在车空间里是斜的——
        /// 绕 X 转出后备箱斜掀、绕 Y 转出后视镜往外翻（v72/v73 两版翻符号都治不好，
        /// 正是轴歪的指纹）。carRoot 是标准右手帧（X 车宽、Y 上、Z 车长、+Z 车头），
        /// v75 起全部角度常量按标准帧验算取值。后视镜 rig 仍挂门 pivot 内随门联动
        ///（门 pivot 帧已正，关闭时与车空间一致，镜内相对关系不变）。
        func setupModelState(_ carRoot: SCNNode) {
            // v199：PRO 走独立分支（官方枢轴 + 参数表驱动），
            // 不进下面的艾瑞泽8 合成 rig；v220：瑞虎8 PRO 同走
            if modelKind.usesProPipeline {
                setupProRig(carRoot)
                return
            }
            // rig 按艾瑞泽8 的分件前缀收集（灯组 token、门/窗/天窗/
            // 后备箱/机盖）；状态应用层（applyEffectiveState）对空
            // rig 全部 no-op，不会崩
            guard modelKind == .arrizo8 else { return }
            // —— 2b. 车灯自建材质（v78：装在 rig 之前；材质挂在 geometry 上，
            // 与 pivot 化互不影响）——
            setupLampMaterials(carRoot)

            // —— 3. 四门 pivot（铰链按门组 bbox 运行时求）——
            doorRigs = ["lf_door_", "rf_door_", "lr_door_", "rr_door_"].map { prefix in
                makeDoorRig(carRoot, prefix: prefix)
            }

            // —— 3b. 后视镜 pivot（镜子已随门组进了门 pivot，这里再给它
            // 套一层自己的子 pivot 供折叠旋转；门开合与镜折是父子两层，互不干扰）——
            mirrorRigs = ["lf_door_", "rf_door_"].compactMap { prefix in
                makeMirrorRig(carRoot, prefix: prefix)
            }

            // —— 3c. 四轮 pivot（v115，Lu 22:37：入场驶入时四轮要转起来）——
            // 轮件原本每轴 4 个 prim 横跨左右两轮，已离线按世界 x 符号拆成
            // 单轮 prim（名尾 _wFL/_wFR/_wRL/_wRR，材质与面包围盒核验过），
            // 这里逐轮以实测轮心（wheelCenters，与胎压投影同源）为铰链建
            // pivot，旋转轴 = carRoot 的 X（车轴方向）。刹车件
            // hub_Brake_Disc_* 不在收集内——卡钳/刹车盘保持不转（Lu 定）。
            wheelPivots = []
            for (i, suffix) in ["_wfl", "_wfr", "_wrl", "_wrr"].enumerated() {
                let nodes = topmostNodes(carRoot) { $0.hasSuffix(suffix) }
                if !nodes.isEmpty {
                    wheelPivots.append(makePivot(parent: carRoot,
                                                 at: Self.wheelCenters[i], nodes: nodes))
                }
            }

            // —— 5a. 天窗 pivot（前片 car_body_top_glass；后片 _1 是全景玻璃，不动）——
            let panelNodes = topmostNodes(carRoot) { name in
                name.contains("car_body_top_glass") && !name.contains("car_body_top_glass_1")
            }
            if !panelNodes.isEmpty {
                // v75：铰链在 carRoot 空间求、pivot 挂 carRoot（不再用零件原 FBX 父级）
                let bb = unionBBox(panelNodes.flatMap { geometryNodes($0) }, in: carRoot)
                let hinge = SCNVector3((bb.min.x + bb.max.x) / 2, (bb.min.y + bb.max.y) / 2, bb.max.z - 0.02)
                let pivot = makePivot(parent: carRoot, at: hinge, nodes: panelNodes)
                sunroofPivot = pivot
                sunroofHome = pivot.position
                sunroofSlide = (bb.max.z - bb.min.z) * 0.82
            }

            // —— 5b. 后备箱 pivot（v72 修正组员与铰链；v77 修正收集谓词）——
            // 只收 trunk_ 前缀的盖组（盖面 cheqi×2、内衬 neishi、后牌照板 map_c_chepai、
            // 标志 metal_logo、plastic、撑杆 shengjianggan、logo_red）。
            // houbeixiang_* 是固定箱体（底座），绝不进旋转组。v77 真因（离线按
            // topmostNodes 全深度游走模拟实锤）：旧谓词用 contains("trunk_")，
            // 箱体网格的包装节点名 houbeixiang_map_c_trunk_map_0 因材质名 trunk_map
            // 含 "trunk_" 被误收进 pivot——开盖时整个箱体被连底座一起带起来
            //（Lu v75 截图：盖下挂着的大黑盘就是它）。v72 注释口径写的是「只收
            // 前缀」但代码是 contains，口径与代码不符才漏了三版。改 hasPrefix
            //（8 件盖组 Xform 均以 trunk_ 开头）+ houbeixiang 显式排除双保险。
            // v78：贯穿尾灯中间段随盖走（Lu 实测 v77 尾灯留在原地）——中间段在
            // 模型里本就是独立 prim（weideng_glass_1 / red_plastic_1 / map_c_1 /
            // black_plastic_1，|x| ≤ 0.60，与盖宽 ±0.61 严丝合缝；两角 prim
            // 全部 |x| ≥ 0.59 且无中心几何，天然留在车身），已离线整件改名为
            // trunk_weideng_glass / trunk_weideng_red_plastic /
            // trunk_weideng_map_c / trunk_weideng_black_plastic，前缀谓词天然
            // 收齐（成员 8 → 12）；名字仍含 weideng_* token，车灯自建材质
            //（setupLampMaterials）继续命中中间段。铰链仍只按 trunk_cheqi
            // 两件求（下方 lidGeos 过滤不变，新件名不含 trunk_cheqi，不入
            // 铰链计算）。
            let trunkNodes = topmostNodes(carRoot) { name in
                name.hasPrefix("trunk_") && !name.contains("houbeixiang")
            }
            if !trunkNodes.isEmpty {
                // 铰链只按盖面两件（trunk_cheqi*）的并集 bbox 求：实测盖面
                // y 最高 1.17、z 最前 −1.85，铰链落在盖子前上缘。
                // v75：bbox 改在 carRoot 空间求、pivot 挂 carRoot（标准帧，见 setupModelState 头注）
                let lidGeos = trunkNodes.flatMap { geometryNodes($0) }.filter {
                    ($0.name ?? "").lowercased().contains("trunk_cheqi")
                }
                let bb = unionBBox(lidGeos.isEmpty ? trunkNodes.flatMap { geometryNodes($0) } : lidGeos,
                                   in: carRoot)
                let hinge = SCNVector3(0, bb.max.y - 0.03, bb.max.z - 0.02)
                trunkPivot = makePivot(parent: carRoot, at: hinge, nodes: trunkNodes)
            }

            // —— 5c. 引擎盖 pivot（v80：纯演示，真车无远程开机盖、不接任何真车
            // 命令，真实快照 hoodOpen 恒 false，只有演示手动快照能打开）——
            // 机盖外板原本不是独立 prim：它合并在 car_body_CarPaint_0 里，已离线
            // 按连通域整簇拆出（单连通簇 2,966 面，world bbox x ±0.806、
            // y 0.820–0.997、z +1.187–+2.237，完整覆盖发动机舱上方；左右翼子板
            // 是相邻的独立连通簇、保险杠/格栅同理，都留在车身；舱内无第二层
            // 内衬簇），成独立 prim yinqinggai_panel（CarPaint；分类模拟：
            // 键 yinqinggai_panel_carpaint_0|carpaint 与原网格同走 paint 分支）。
            // 铰链在机盖后缘（挡风玻璃根部）：carRoot 标准帧 +Z 是车头，机盖簇
            // 的后缘是其 bbox 的 minZ 端——与后备箱相反（箱盖占负 z 区、其玻璃
            // 侧缘是 maxZ；机盖占正 z 区、玻璃侧缘是 minZ），故铰链取
            // (0, maxY−0.02, minZ+0.03)。开角 −52° 标准帧验算：铰链在后缘、
            // 盖前缘相对 z 为正，绕 X 负角时前缘 y' = −z·sinθ > 0 升起 ✓
            //（正角会把前缘压进发动机舱）。pivot 挂 carRoot、铰链在 carRoot
            // 空间求（v75 帧口径，与车门/后备箱一致）。
            let hoodNodes = topmostNodes(carRoot) { name in
                name == "yinqinggai_panel"
            }
            if !hoodNodes.isEmpty {
                let bb = unionBBox(hoodNodes.flatMap { geometryNodes($0) }, in: carRoot)
                let hinge = SCNVector3(0, bb.max.y - 0.02, bb.min.z + 0.03)
                hoodPivot = makePivot(parent: carRoot, at: hinge, nodes: hoodNodes)
            }

            // —— 5d. 发动机舱盖板（v88：机盖几何克隆下沉封口，静态挂
            // carRoot、不进 hood rig，盖合时藏在机盖下、开盖时露出；
            // 见 setupEngineBay）——
            setupEngineBay(carRoot)

            // —— 6. 氛围灯光带（v73：环绕式光带，替代 v72 的整面内饰发光）——
            setupAmbientStrips(carRoot)
            updateAmbientStrips()
        }

        /// 氛围灯光带几何（v73）：真实艾瑞泽8 的氛围灯是一条细光带从仪表台贯穿到
        /// 四门门板，柔和勾勒轮廓——所以用 5 条薄盒细带（截面 0.014×0.014）贴着
        /// 饰板走线，而不是给整张内饰贴图发光。坐标为模型原始单位（usd-core 实测
        /// 包围盒推导位，+Z 车头）：仪表台带沿 X 贯穿挂车身；四门带沿 Z 贴门板上沿，
        /// 先在 carRoot 空间建好，再保世界变换挂进对应门的 pivot——开门时光带随门走。
        /// 五带共用一个专用材质，发光由 updateAmbientStrips 统一驱动。
        private func setupAmbientStrips(_ carRoot: SCNNode) {
            // 光带坐标是艾瑞泽8 座舱实测值（prepare* 管线直调
            // 本函数，故在此处一并门控）
            guard modelKind == .arrizo8 else { return }
            let mat = SCNMaterial()
            mat.lightingModel = .physicallyBased
            mat.diffuse.contents = UIColor(white: 0.02, alpha: 1)
            mat.emission.contents = UIColor(hex: 0x7FD4FF)
            mat.emission.intensity = 0
            ambientStripMats = [mat]
            ambientStripNodes = []
            func strip(_ name: String, size: SCNVector3, pos: SCNVector3) -> SCNNode {
                let box = SCNBox(width: CGFloat(size.x), height: CGFloat(size.y),
                                 length: CGFloat(size.z), chamferRadius: 0)
                box.materials = [mat]
                let n = SCNNode(geometry: box)
                n.name = name
                n.position = pos
                return n
            }
            // 仪表台带：沿 X 贯穿，直接挂车身（不随门动）
            let dashStrip = strip("ambientStripDash",
                                  size: SCNVector3(1.24, 0.014, 0.014),
                                  pos: SCNVector3(0, 0.97, 0.735))
            carRoot.addChildNode(dashStrip)
            ambientStripNodes.append(dashStrip)
            // 四门带：doorRigs 顺序 左前 / 右前 / 左后 / 右后，x 正负镜像
            let doorSpecs: [(rig: Int, name: String, x: Float, z: Float)] = [
                (0, "ambientStripDoorLF", 0.648, 0.43),
                (1, "ambientStripDoorRF", -0.648, 0.43),
                (2, "ambientStripDoorLR", 0.648, -0.55),
                (3, "ambientStripDoorRR", -0.648, -0.55),
            ]
            for spec in doorSpecs {
                let s = strip(spec.name,
                              size: SCNVector3(0.014, 0.014, 0.80),
                              pos: SCNVector3(spec.x, 0.98, spec.z))
                carRoot.addChildNode(s)
                ambientStripNodes.append(s)
                if spec.rig < doorRigs.count, let rig = doorRigs[spec.rig] {
                    let world = s.worldTransform
                    rig.pivot.addChildNode(s)
                    s.transform = rig.pivot.convertTransform(world, from: nil)
                }
            }
        }

        /// 氛围灯光带驱动（v73）：有效判定沿用 v72——演示覆盖（demoAmbientOn）
        /// 优先（开且设置色为关 → 冰蓝兜底；关 → 不亮），无覆盖时按设置色
        ///（选了颜色即亮）。结果只作用于光带共用材质：开 → emission = 有效色、
        /// intensity 2.0；关 → intensity 0。触发点：setupModelState 建带后、
        /// rebuildAppearance 收尾、setDemoState 里 ambientOn 变化时。
        /// v149：关灯时整条光带隐藏（isHidden）。光带材质 diffuse 是近黑
        ///（white 0.02）、关灯时 emission 又归零——五条带就成了五根黑管子
        /// 贴在内饰上：仪表台一根横贯、两侧门带前后两段在俯视/透过玻璃看
        /// 连成一线、贯穿 B 柱区（Lu 12:40 实报；离线查证：模型原始几何里
        /// 没有任何对应的管状 prim，usd-core 按「长轴 ≥0.70、其余两轴
        /// ≤0.10、座舱范围内」全扫零命中，三根管子就是这五条带）。三条建
        /// 场管线（首页 setupModelState、内饰 prepareInteriorPivot、组件
        /// prepareWidgetPivot）都经本函数收尾，故首页与空调内饰页同修。
        /// 氛围灯的本职是发光体，关灯时正确的样子是「不在场」：换成任何
        /// 实色（浅灰透镜色之类）在深色内饰上仍是一条异物线，隐藏是唯一
        /// 在所有角度下零伪影的状态。亮灯路径不变：节点显形 + 发光同拍。
        func updateAmbientStrips() {
            guard !ambientStripMats.isEmpty else { return }
            let emission: UIColor?
            if let on = demoAmbientOn {
                emission = on ? (appliedAppearance?.ambient.emissionColor ?? UIColor(hex: 0x7FD4FF)) : nil
            } else {
                emission = appliedAppearance?.ambient.emissionColor
            }
            for m in ambientStripMats {
                if let c = emission {
                    m.emission.contents = c
                    m.emission.intensity = 2.0
                } else {
                    m.emission.intensity = 0
                }
            }
            let lit = emission != nil
            for n in ambientStripNodes { n.isHidden = !lit }
        }

        /// 发动机舱盖板（v88 定版，Lu 亲自定的原理）：不再量舱口轮廓——
        /// 把引擎盖板（yinqinggai_panel）的几何原样克隆一份，按机盖闭合
        /// 位姿保世界变换挂回 carRoot，再整体下沉到顶面 y 0.60。形状与
        /// 舱口天然严丝合缝，开盖时克隆留在原地封口；它不进 hood rig，
        /// 机盖开合与它无关。历史：v85 矩形 Box、v86 矩形平面都按估的
        /// 舱口尺寸（1.58 × 0.99、中心 z 1.745）做，Lu 实测后半舱没盖满
        /// ——矩形与真实开口对不上，克隆路线让这个问题不复存在。
        /// 下沉量运行时按机盖 bbox 求：sink = bb.max.y − 0.60（离线核对：
        /// 机盖 carRoot 空间 bbox x ±0.806、y 0.820–0.997、z 1.187–2.237，
        /// sink ≈ 0.397；克隆面与周边板件的关系离线验过——舱中央下方是
        /// 底盘面 y≈0.20、克隆面 0.48–0.59 远在其上；后缘压到风挡根部
        /// 雨刮盖板（0.95）之下、前角压到翼子板/灯框边（0.83）之下、
        /// 两侧压到内衬边（0.68–0.71）之下，全是「盖沿塞进周边板件下方」
        /// 的自然关系，无共面 z 争）。克隆几何必须 copy 出新对象再换
        /// 材质：与原机盖共用同一 geometry 对象的话，换材质会连真机盖
        /// 一起换、且新对象不在 pristineMats 里、rebuildAppearance 的
        /// guard 天然跳过（节点名再改 enginebay 前缀做双保险）。
        /// CHERY 字不套克隆几何（它的 UV 是车漆图集，字必乱）：单独一
        /// 块小平面贴在克隆盖板中央上方，贴图只有白字、其余全透明。
        private func setupEngineBay(_ carRoot: SCNNode) {
            let charcoal = UIColor(red: 0.115, green: 0.12, blue: 0.13, alpha: 1)
            guard let hoodTop = topmostNodes(carRoot) { $0 == "yinqinggai_panel" }.first,
                  let hoodParent = hoodTop.parent else { return }
            let bb = unionBBox(geometryNodes(hoodTop), in: carRoot)
            let cx = (bb.min.x + bb.max.x) / 2
            let cz = (bb.min.z + bb.max.z) / 2
            // 下沉量：克隆顶面落到 y 0.60（与 v86/v87 平板同高，盖合时
            // 在机盖下表面最低点 0.82 之下、不打架）
            let sink = bb.max.y - 0.60

            // 兜底平板（y 0.40）：纯深灰哑光、无字无件；低于克隆最低点
            //（前唇 ≈0.42）、高于舱底底盘面（≈0.20），只挡斜角下边缘
            // 万一露出的黑洞。
            // v148 修正（Lu 12:20 截图：前保险杠两角各探出一块深色板）：
            // 旧版按机盖 bbox 全尺寸矩形做（×1.0），但平板高度（0.40）
            // 处车体截面比机盖高度处窄、短——usd-core 同帧实测：该高度
            // 车角带内车体最前只到 z≈1.98、z>1.95 时 |x|≤0.66，而矩形
            // 前角在 (±0.705, 2.047)，两角各探出约 0.1（克隆盖板本体
            // 前带仅 ±0.528、不探出，元凶就是这块兜底平板）。改足迹
            // 内缩：宽 ×0.84、长 ×0.86、中心再向后移 0.02 倍长——前角
            // 落到 (±0.59, ≈1.96)，回到该高度车体轮廓内；平板只作
            // 底部封口，边缘内缩出的窄缝被翼子板内衬与克隆盖板遮挡。
            let backMat = SCNMaterial()
            backMat.lightingModel = .physicallyBased
            backMat.diffuse.contents = charcoal
            backMat.roughness.contents = 0.7
            backMat.metalness.contents = 0.05
            backMat.isDoubleSided = true
            let back = SCNNode(geometry: SCNPlane(width: CGFloat((bb.max.x - bb.min.x) * 0.84),
                                                  height: CGFloat((bb.max.z - bb.min.z) * 0.86)))
            back.geometry?.materials = [backMat]
            back.name = "enginebayBackPlate"
            back.position = SCNVector3(cx, 0.40, cz - (bb.max.z - bb.min.z) * 0.02)
            back.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
            carRoot.addChildNode(back)

            // 主盖板：机盖几何克隆 + 深炭灰哑光纯色材质
            let coverMat = SCNMaterial()
            coverMat.lightingModel = .physicallyBased
            coverMat.diffuse.contents = charcoal
            coverMat.roughness.contents = 0.6
            coverMat.metalness.contents = 0.05
            coverMat.isDoubleSided = true
            let cover = hoodTop.clone()
            var stack: [SCNNode] = [cover]
            while let n = stack.popLast() {
                if let g = n.geometry {
                    let copy = g.copy() as! SCNGeometry
                    copy.materials = [coverMat]
                    n.geometry = copy
                }
                n.name = "enginebayCoverPart"
                stack.append(contentsOf: n.childNodes)
            }
            cover.name = "enginebayCoverPlate"
            carRoot.addChildNode(cover)
            // 保世界变换协议（同 makePivot）：先按原父级把闭合位姿换算到
            // carRoot 空间，再沿 y 下沉 sink
            cover.transform = carRoot.convertTransform(hoodTop.transform, from: hoodParent)
            cover.position.y -= sink

            // CHERY 字小平面：平放在克隆盖板中央上方。高度 = 克隆顶面
            // − 0.004 = 0.596（离线核对，carRoot 空间：平面足迹内克隆面
            // 最高 ≈0.590、在足迹后缘 z≈1.48 处，字面高出 0.006 不相交；
            // 字形区（z 1.68–1.75）克隆面 ≈0.55–0.56，字浮高约 0.04，
            // 透明底 + 俯视为主视角，看不出浮）。字向与旧口径一致：
            // 画布顶边朝 −Z（挡风玻璃），俯视车头朝下时正读
            let letterMat = SCNMaterial()
            letterMat.lightingModel = .physicallyBased
            let letters = Self.engineCoverLettersTexture()
            letterMat.diffuse.contents = letters
            letterMat.transparent.contents = letters
            letterMat.roughness.contents = 0.55
            letterMat.metalness.contents = 0.1
            letterMat.isDoubleSided = true
            letterMat.writesToDepthBuffer = false
            let letterNode = SCNNode(geometry: SCNPlane(width: 0.75, height: 0.47))
            letterNode.geometry?.materials = [letterMat]
            letterNode.name = "enginebayCoverLetters"
            letterNode.position = SCNVector3(cx, bb.max.y - sink - 0.004, cz)
            letterNode.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
            letterNode.renderingOrder = 5
            carRoot.addChildNode(letterNode)
        }

        /// 机舱盖板 CHERY 字贴图：全透明底、只有中央一行白色粗体 CHERY。
        /// 画布 1024 × 642 与小平面（0.75 × 0.47）同宽高比；字号按
        /// 「与 v87 平板时代的字同大」反推——旧口径是 100pt 画在映射到
        /// 1.58 宽平板的画布上，字宽约占画布 42%；小平面的画布映射到
        /// 0.75 宽，要字宽不变（≈0.67），字号放大约 2.1 倍 → 210pt、
        /// kern 31。文字在画布里正着画——平面 euler −π/2 铺平后画布
        /// 顶边落在 −Z 侧，字母顶部朝挡风玻璃、俯视正读（历版同口径）
        private static func engineCoverLettersTexture() -> UIImage {
            let size = CGSize(width: 1024, height: 642)
            let format = UIGraphicsImageRendererFormat()
            format.opaque = false
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                let font = UIFont.systemFont(ofSize: 210, weight: .heavy)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: UIColor(white: 0.93, alpha: 1),
                    .kern: 31,
                ]
                let text = NSAttributedString(string: "CHERY", attributes: attrs)
                let ts = text.size()
                // kern 给末字也加一份字距，居中时回补半份免得视觉偏左
                text.draw(at: CGPoint(x: (size.width - ts.width) / 2 + 15.5,
                                      y: (size.height - ts.height) / 2))
            }
        }

        /// 一扇门的 pivot 骨架：该门全部前缀节点保位姿挂到铰链 pivot 下；
        /// 玻璃顶层节点单独留引用供升降（在 pivot 内，下滑改 local y，与开门互不冲突）
        private func makeDoorRig(_ carRoot: SCNNode, prefix: String) -> DoorRig? {
            let tops = topmostNodes(carRoot) { $0.contains(prefix) }
            guard !tops.isEmpty else { return nil }
            // v75：pivot 挂 carRoot、铰链在 carRoot 空间求（不再用零件原 FBX 父级——
            // 父级帧是歪的，pivot 本地轴跟着歪，开门/折镜的旋转轴都不在车空间里）
            let parent = carRoot
            // 铰链按门板件（漆面/骨架/塑料/金属）并集 bbox 求：玻璃、饰条、后视镜不参与
            // （后视镜外伸会把铰链 x 拉偏），但 reparent 时整门都跟走
            let allGeos = tops.flatMap { geometryNodes($0) }
            let panelGeos = allGeos.filter { n in
                let nm = (n.name ?? "").lowercased()
                return nm.contains("_map_c") || nm.contains("cheqi")
                    || nm.contains("plastic") || nm.contains("metal")
            }
            let bb = unionBBox(panelGeos.isEmpty ? allGeos : panelGeos, in: parent)
            let left = (bb.min.x + bb.max.x) / 2 > 0
            let hinge = SCNVector3((left ? Float(1) : Float(-1)) * (max(abs(bb.min.x), abs(bb.max.x)) - 0.02),
                                   bb.min.y,
                                   bb.max.z - 0.05)
            let pivot = makePivot(parent: parent, at: hinge, nodes: tops)
            let glass = tops.first { ($0.name ?? "").lowercased().contains("glass") }
            var glassHeight: Float = 0
            if let g = glass {
                let gb = unionBBox(geometryNodes(g), in: pivot)
                glassHeight = gb.max.y - gb.min.y
            }
            return DoorRig(pivot: pivot,
                           openAngle: (left ? Float(-55) : Float(55)) * .pi / 180,
                           glass: glass,
                           glassHomeY: glass?.position.y ?? 0,
                           glassHeight: glassHeight)
        }

        /// 一面后视镜的折叠骨架（v70 建、v72 改三件套、v77 扩到五件）：整组节点（此时
        /// 已在门 pivot 内）保世界变换挂到一个子 pivot 下，折叠 = 子 pivot 绕竖轴（Y）旋转。
        /// v72 根因修正：`*_door_daochejing` 节点下只有镜片一个 mesh，镜壳是同门的另两个
        /// 独立节点——`*_door_black_plastic_1`（壳体）与 `*_door_shitiao_map_c`（镀铬饰条），
        /// usd-core 实测三件 bbox 都挤在镜位小范围（左例：镜片 x[0.86,1.02] y[1.00,1.13]
        /// z[0.64,0.72]；壳体 x[0.80,1.04] y[0.93,1.03] z[0.62,0.88]；饰条与壳体几乎同域）。
        /// v70 只转镜片 → Lu 报「只折叠了镜片」。v72 按门前缀收齐三件一起转；
        /// 哪件缺失就少收哪件（镜片必在，缺了整面镜 rig 不建）。
        /// v77 再补两件（Lu 纠正：外壳没跟着折）：车漆色外壳原本不是独立节点，而是
        /// 合并在 `*_door_cheqi_1` 漆面网格里的 6 个连通簇（482 面/侧，镜位
        /// x[0.82,1.05] y[1.02,1.14] z[0.62,0.86]），镜片的塑料 bezel 六层壳合并在
        /// `*_door_plastic` 里（288 面/侧）——两簇都已离线按连通域从原网格拆出、
        /// 成独立 prim `*_door_daochejing_housing`（CarPaint）与
        /// `*_door_daochejing_bezel`（Plastic），名字带 daochejing 故被本 rig 的
        /// token 谓词天然收齐（分类模拟与原网格同分支：housing 走 paint、bezel
        /// 走 plastic，外观不变）。rig 成员自 v77 起每侧五件。
        /// v78 再补第六件（Lu 实测 v77：折叠后镜座下方留一条黑线）：镜体头顶的
        /// 分层壳中有一层贴图层（83 面/侧，y[1.058,1.071] 的薄壳，bbox
        /// x[0.927,1.050] z[0.609,0.810]）合并在 `*_door_map_c` 里，与 housing
        /// 的 CarPaint 层在同一叠层里交错——v77 拆 bezel/housing 时漏了它。
        /// 已离线按连通域整簇拆出、成独立 prim `*_door_daochejing_strip`
        ///（door_Map，分类与原网格同走内饰分支），rig 成员自 v78 起每侧六件。
        /// 铰链点取三件并集 bbox 的内侧下缘前点：x = 靠车身中线的一侧（左镜 min.x /
        /// 右镜 max.x）、y = min.y、z = maxZ − 0.05（v76 校准：折叠轴在镜座前缘根部；
        /// 此前 z 取前后中点，镜体绕自身中段画弧，实机只收到一半、贴不平）。
        /// 折叠符号（v75 标准帧）：v72 取左 +75° / 右 −75° 实机朝车头翻、v73 互换
        /// 后又往外翻且不完整——两版符号都错，根因不在符号而在轴：镜 pivot 当时挂在
        /// FBX 父级帧下，本地 Y 轴在车空间里是斜的。v75 门 pivot 已改挂 carRoot
        ///（标准帧），镜 pivot 在门内相对关系不变、帧随之归正，符号恢复标准帧
        /// 验算：铰链在内侧、镜体在铰链外侧（左侧 +X 方向），左镜正角绕 Y 使
        /// 外侧点 z 变负 = 向车尾收拢贴门；右镜镜像负角。角度沿革：v75 方向对后
        /// 曾误判「角度不足」，v76 加到 100° 仍显不贴——真因是外壳没跟折（见
        /// 上段），不是角度；v77 补齐外壳后退回 75°，Lu 实测仍偏大（原话
        /// 「折叠角度大了」），**v78 回调到 65°**；符号与铰链（v76 镜座前缘）
        /// 都不变。
        private func makeMirrorRig(_ carRoot: SCNNode, prefix: String) -> MirrorRig? {
            let tokens = ["daochejing", "black_plastic_1", "shitiao_map_c"]
            // 组合谓词一把收：topmost 语义保证收到的节点互不为祖先/后代
            let nodes = topmostNodes(carRoot) { name in
                name.contains(prefix) && tokens.contains(where: { name.contains($0) })
            }
            // 镜片必在；其余两件有几件收几件
            guard let pane = nodes.first(where: { ($0.name ?? "").lowercased().contains("daochejing") }),
                  let parent = pane.parent else { return nil }
            let geos = nodes.flatMap { geometryNodes($0) }
            guard !geos.isEmpty else { return nil }
            let bb = unionBBox(geos, in: parent)
            let left = prefix.hasPrefix("lf")   // 与门 rig 同口径：+x = 左
            let hinge = SCNVector3(left ? bb.min.x : bb.max.x,
                                   bb.min.y,
                                   bb.max.z - 0.05)
            let pivot = makePivot(parent: parent, at: hinge, nodes: nodes)
            return MirrorRig(pivot: pivot,
                             foldedAngle: (left ? Float(65) : Float(-65)) * .pi / 180)
        }

        /// 演示氛围灯覆盖（v72）：由 setDemoState 从演示快照的 ambientOn 同步；
        /// nil = 无覆盖（未进演示 / 动态跟随开 / 已退出），rebuild 时按设置色发光
        var demoAmbientOn: Bool? = nil

        /// 演示覆盖转发入口（照 setModelScale 的模式）：值变了才重算有效状态。
        /// 氛围灯不在 applyEffectiveState 的管辖内（不是车辆状态）：它的覆盖值单独
        /// 同步到 demoAmbientOn。v77 隔离：氛围灯变化只刷光带（updateAmbientStrips），
        /// 不许再触发外观重建——v72 遗留的「氛围灯变化 → rebuildAppearance 全量
        /// 重建」在 v73 光带独立成专用材质后已无必要，却让每次切氛围灯都把全车
        /// 材质整体替换一遍，车灯 emission 只靠重建收尾的 applyLampState 补写、
        /// 任一时序脱节灯就被冲掉（Lu 实测「氛围灯和车灯好像有冲突」）。设置页改
        /// 氛围灯颜色仍走 reapplyAppearance 重建（收尾补刷光带），不变；车灯自
        /// v78 起与重建完全无关（自建材质），不在此列。
        func setDemoState(_ s: CarModelState?) {
            let newAmbient = s?.ambientOn
            let ambientChanged = newAmbient != demoAmbientOn
            demoAmbientOn = newAmbient
            if s != demoOverride {
                demoOverride = s
                applyEffectiveState()
            }
            // v200：未就绪时下面两处材质重申一并挡住（光带/灯
            // 材质尚不存在，且后台段正在建它们）；commit 时
            // 统一补做（commitModelLoad 收尾）
            guard modelLoaded else { return }
            if ambientChanged {
                updateAmbientStrips()
            }
            // v78：任何演示开关变化都在收尾无条件重申一次灯状态——自建材质
            // 引用直写，便宜且堵死状态路径的漏（旧的「rebuild 收尾补写」已删）
            applyLampState()
        }

        /// 状态同步入口：CarShowcase 在 condition 变化时经 updateUIView 转发调用。
        /// 只存原始真实状态，实际动画走合并层 applyEffectiveState。
        func applyModelState(_ s: CarModelState) {
            lastRawState = s
            applyEffectiveState()
        }

        /// 合并层：有效状态 = 演示覆盖 ?? 真实状态。演示模式手动时 HomeView 下发全量
        /// 快照（含 v71 新增的车灯手动值，emission 仍由下面 lightsOn 分支驱动）；
        /// 覆盖为 nil 时真实状态原样生效（后视镜跟随车锁、车灯随锁都在真实快照里）。
        /// 与上次有效值同值直接 no-op（condition 周期刷新，不能反复重启动画）；
        /// 首次应用（lastEffectiveState == nil）无动画直接到位。
        private func applyEffectiveState() {
            // v200：模型未就绪（异步导入中）只存值不落 rig——
            // lastRawState / demoOverride 已由入口存好，commit
            // 时本函数以首次落位（lastEffectiveState 仍为 nil
            // → first = true、无动画）把最新值一次性落下
            guard modelLoaded else { return }
            guard let raw = lastRawState else { return }
            let s = demoOverride ?? raw
            guard s != lastEffectiveState else { return }
            let first = lastEffectiveState == nil
            let prev = lastEffectiveState
            lastEffectiveState = s

            // v199：PRO 车型整段走参数表驱动分支（官方枢轴 +
            // 官方轨道）；PRO 不装车灯自建材质（lampMats 恒
            // 空），下面的灯光 / 合成 rig 分支对它都不适用
            // v220：瑞虎8 PRO 同走此分支（其参数表无车窗 /
            // 后视镜 / 把手 clip，对应驱动天然 no-op）
            if modelKind.usesProPipeline {
                applyProState(s, first: first, prev: prev)
                return
            }

            // 车灯：未锁点亮 / 已锁熄灭，0.4 秒淡变。触发条件不变（首次 /
            // 有效值变化），v79 起事务内改调 setLights(on:) 收口——与演示
            // 直连通道（applyDemoLights）写同一个权威状态 currentLightsOn，
            // 落灯走 applyLampState 的 emission + diffuse 双通道
            if first || prev?.lightsOn != s.lightsOn {
                SCNTransaction.begin()
                SCNTransaction.animationDuration = first ? 0 : 0.4
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                setLights(on: s.lightsOn)
                SCNTransaction.commit()
            }

            // 车门开合（0.7 秒）+ 车窗升降（0.6 秒，玻璃 local y 相对偏移）
            for (i, rigOpt) in doorRigs.enumerated() {
                guard i < s.doors.count, i < s.windows.count, let rig = rigOpt else { continue }
                if first || prev?.doors[i] != s.doors[i] {
                    SCNTransaction.begin()
                    SCNTransaction.animationDuration = first ? 0 : 0.7
                    SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    rig.pivot.eulerAngles = SCNVector3(0, s.doors[i] ? rig.openAngle : 0, 0)
                    SCNTransaction.commit()
                }
                if let g = rig.glass, first || prev?.windows[i] != s.windows[i] {
                    SCNTransaction.begin()
                    SCNTransaction.animationDuration = first ? 0 : 0.6
                    SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    g.position.y = rig.glassHomeY - s.windows[i] * rig.glassHeight
                    SCNTransaction.commit()
                }
            }

            // 天窗：翘起 = 前缘 pivot 绕 X +7°（后缘上翘）；打开 = 后滑 0.82 倍板长 + 微抬 0.02
            if let pivot = sunroofPivot, first || prev?.sunroof != s.sunroof {
                SCNTransaction.begin()
                SCNTransaction.animationDuration = first ? 0 : 0.6
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                switch s.sunroof {
                case 1:
                    pivot.position = sunroofHome
                    pivot.eulerAngles = SCNVector3(Float(7) * .pi / 180, 0, 0)
                case 2:
                    pivot.position = SCNVector3(sunroofHome.x, sunroofHome.y + 0.02, sunroofHome.z - sunroofSlide)
                    pivot.eulerAngles = SCNVector3(0, 0, 0)
                default:
                    pivot.position = sunroofHome
                    pivot.eulerAngles = SCNVector3(0, 0, 0)
                }
                SCNTransaction.commit()
            }

            // 后备箱：前上缘 pivot 绕 X +48° 掀盖（v75 标准帧验算：pivot 已挂
            // carRoot，铰链在盖前上缘、盖后缘 z 为负，+X 旋转后缘升起）。
            // 历史：v72 在 FBX 父级歪轴下 +48° 把盖转进箱体、v73 翻 −48° 又斜掀——
            // 都是轴歪的症状，帧归正后恢复 +48°，别再翻符号。
            if let pivot = trunkPivot, first || prev?.trunkOpen != s.trunkOpen {
                SCNTransaction.begin()
                SCNTransaction.animationDuration = first ? 0 : 0.7
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                pivot.eulerAngles = SCNVector3(s.trunkOpen ? Float(48) * .pi / 180 : 0, 0, 0)
                SCNTransaction.commit()
            }

            // 引擎盖（v80，纯演示）：后缘 pivot 绕 X −52°、前缘升起（验算见
            // setupModelState 5c：铰链在机盖后缘 = 簇 bbox 的 minZ 端）。
            // 真实快照恒 false，此分支实际只被演示手动快照触发；0.7 秒与后备箱同档。
            if let pivot = hoodPivot, first || prev?.hoodOpen != s.hoodOpen {
                SCNTransaction.begin()
                SCNTransaction.animationDuration = first ? 0 : 0.7
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                pivot.eulerAngles = SCNVector3(s.hoodOpen ? Float(-52) * .pi / 180 : 0, 0, 0)
                SCNTransaction.commit()
            }

            // 后视镜折叠：有效值在合并层已定（真实态 = 跟随车锁，车锁状态字段 变化经
            // raw.mirrorsFolded 触发，与车灯联动同路；演示态 = HomeView 手动值）；
            //子 pivot 绕内侧竖轴收拢/展开，0.6 秒
            if first || prev?.mirrorsFolded != s.mirrorsFolded {
                SCNTransaction.begin()
                SCNTransaction.animationDuration = first ? 0 : 0.6
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                for rig in mirrorRigs {
                    rig.pivot.eulerAngles = SCNVector3(0, s.mirrorsFolded ? rig.foldedAngle : 0, 0)
                }
                SCNTransaction.commit()
            }
        }
    }
}

// MARK: - 空调页车内视角（v109）

/// 车内视角（空调页页头）：与首页同一台 arrizo8 模型、同一套外观管线
/// （Coordinator.prepareInteriorPivot），相机搬进座舱——前排两座椅之间、
/// 靠背上方，越过中控看仪表台 / 方向盘 / 中控屏（构图对官方空调页）。
/// 相机参数由 usd-core 离线实测内饰几何推导（归一化 carRoot 空间，
/// 2026-11-29 measure_interior.py）：整车 z ∈ [−2.2, 2.2]、高 1.336；
/// 前排靠背顶 y 1.130（顶部 z ∈ [−0.215, −0.067]）、座椅间隙内中控
/// 最高 y 0.881；车顶内衬 y ≈ 1.26；仪表台顶面 y ≈ 0.93、朝舱面
/// z ≈ 0.54（主驾侧）–0.75（副驾侧）；方向盘中心 ≈ (0.39, 0.78, 0.62)。
/// 相机 (0, 1.17, −0.32) → 目标 (0, 0.80, 1.00)：在靠背顶上方 0.04、
/// 头枕后方约 0.1，既越过靠背又不顶头衬；FOV 57，近平面 0.05 防靠背穿模。
/// v113：Lu 评视角太小、要广角——FOV 57 → 75，机位同步小幅后退到
/// (0, 1.17, −0.39)（目标不变），A 柱与整个仪表台宽度进画。
/// 玻璃在外观重建后整体换成内饰专用浅透材质（新建材质整体替换，沿全 App
/// 材质纪律）：D_glass 的车外口径是 0.92 深膜，从车内看会把风挡糊成黑墙；
/// 换浅透后能看穿风挡 / 侧窗，构图才成立。灯组玻璃（light_glass）不碰。
/// 出风口气流（展示层）：airflowOn（= condition 的 空调字段 为开）时从四个
/// 出风口发出半透明流线粒子，朝座舱缓缓漂移、边走边长、首尾淡入淡出；
/// 关时整体约 0.8 秒淡出。粒子锚点同为实测值（仪表台朝舱面逐区求得）。
/// v111 两修（Lu v110 实机截图）：① 过曝——首页口径的环境强度（深底
/// 0.7 + 亮带环境图）+ 环境光 140 + 座舱点光 240 灌进浅色内饰座舱，
/// 整个舱糊成一片白、纹理层次全灭；改内饰专用克制打光（环境固定
/// 0.30、环境光 60、主光 320 塑形、点光 80、曝光 −0.25、背景深色
/// 兜底），贴图链本身经核查真实生效（与首页同一条外观管线），病根
/// 纯在光强账。v112 注：Lu v111 录屏里座舱发黑经实机定性是**穿模**
/// （机位落点贴几何），不是曝光——光强保持本版参数不动。② 视角
/// 可拖动环视（InteriorCoordinator 环视段）：一指
/// 拖动原地转头，yaw ±1.0 rad / 总 pitch [−0.60, +0.30] rad 钳制，
/// 松手轻惯性、停在当前角度。
// MARK: - 组件车图共用渲染器（v141）

/// 小组件车图的唯一渲染管线：首页 Coordinator.renderWidgetCar、
/// 设置页姿态保存的直渲、姿态预览的实时画面，三处共用同一套
/// 建场（白底 / 环境 0.7 / 同款灯组 / 柔影 / prepareWidgetPivot
/// 外观管线 + rig + 牌照图集）、同一套适配取景（fittedCamera）、
/// 同一画布（960×600）——预览里是什么样，组件上就是什么样。
/// v141 前的病根：首页渲染克隆活模型（带 stance 缩放/userScale/
/// 实时骨架），预览是静态标准车，大小形状对不上；且取景距离写死，
/// 正面姿态下车只占画布中间窄一条，两侧全是空白。
/// v142：Lu 不接受 v141「为统一改静态标准车」的取舍——建场换
/// prepareWidgetPivot（首页同款 rig 按最新车况落位）并叠与首页
/// 相同的 stance 非均匀缩放，低趴 + 实时状态恢复；首页的
/// userScale / lift / 入场动画不进组件渲染，取景仍走 fittedCamera。
enum WidgetCarRender {
    /// 画布（宽高比 1.6；姿态预览的显示框按同一宽高比取，所见即所得）
    static let canvasSize = CGSize(width: 960, height: 600)

    /// 渲染参数打包（首页 Coordinator 的挂起槽与本渲染器的后台
    /// 队列槽共用一份形状）
    typealias Params = (modelURL: URL, paint: UIColor, plate: String,
                        appearance: ModelAppearance, lightCount: Int,
                        yawDeg: Double, pitchDeg: Double,
                        state: CarModelState)

    /// 后台渲染通道（v149）：串行队列 + 只渲最新一份。组件车图
    /// 重渲是数百毫秒级重活（重载 11MB USDZ 建整场 + 两次
    /// 960×600 离屏快照 + PNG 编码）——v147 只把它挡在入场窗
    /// 外，入场后每次真实状态变化仍在主线程同步渲（见
    /// Coordinator.renderWidgetCarIfNeeded 头注的回归账）。
    /// 本通道把真渲整体搬到这条 utility 串行队列：调用方只把
    /// 参数塞进 renderQueued 槽（微秒级），队列忙时新参数直接
    /// 覆盖槽内旧参数（中间态不渲、只渲最新），忙完一轮自动接
    /// 槽内的下一份。建的是独立场景（SCNScene(url:) 新树 +
    /// 独立 SCNRenderer），与首页活场景不共享节点，后台构建/
    /// 快照是 SceneKit 的标准安全用法；设置页姿态直渲早已在
    /// 全局队列跑同一条 renderAndSave（v141 起），本通道与之
    /// 同构。写盘用 atomic、reloadAllTimelines 为跨进程调用，
    /// 均可后台执行。
    private static let renderQueue = DispatchQueue(label: "cherycar.widgetrender",
                                                     qos: .utility)
    private static let renderLock = NSLock()
    private static var renderBusy = false
    private static var renderQueued: Params?

    /// 异步出图（v149）：塞槽即回，真渲在后台队列；渲染质量与
    /// 同步版 renderAndSave 完全一致（同一条管线，只是换线程
    /// + 合并中间态）
    static func renderAndSaveAsync(_ p: Params) {
        renderLock.lock()
        renderQueued = p
        if renderBusy {
            renderLock.unlock()
            return
        }
        renderBusy = true
        renderLock.unlock()
        renderQueue.async { drainRenderQueue() }
    }

    private static func drainRenderQueue() {
        renderLock.lock()
        guard let p = renderQueued else {
            renderBusy = false
            renderLock.unlock()
            return
        }
        renderQueued = nil
        renderLock.unlock()
        // v201：真渲改异步链——导入经 ModelImportGate 按车型
        // 分流（PRO 的导入本体在主线程跑、结果回调回本队列），
        // 建场/出图/写盘在本队列完成后再接槽内下一份。本队列
        // 全程不阻塞等导入：PRO 导入在主线程跑的那几秒里本队
        // 列只是空转等待回调，与主线程之间无 sync 环
        renderAndSave(params: p, workQueue: renderQueue,
                      completionQueue: renderQueue) { _ in
            drainRenderQueue()
        }
    }

    /// 建场（导入后段）：返回场景、相机节点与车身世界包围盒
    /// （取景适配用）。导入本体由 ModelImportGate 按车型分流
    /// 完成（v201），本函数只做导入后的装配——灯组/阴影/
    /// prepareWidgetPivot/牌照/相机；state = 最新一份真实车
    /// 况打包（CarModelState.real），建场时已按它落好门/窗/
    /// 天窗/后备箱/后视镜/车灯的骨架状态。在哪个队列跑由调
    /// 用方决定（离屏渲染管线在 renderQueue、姿态预览在主
    /// 线程）
    static func buildScene(imported carScene: SCNScene, modelURL: URL,
                           paint: UIColor, plate: String,
                           appearance: ModelAppearance, lightCount: Int,
                           state: CarModelState)
        -> (scene: SCNScene, cam: SCNNode, bounds: (min: SCNVector3, max: SCNVector3))? {
        let scene = SCNScene()
        scene.background.contents = UIColor.white
        scene.lightingEnvironment.contents = SceneCarView.environmentImage()
        // v138：环境强度与首页深底口径一致的 0.7（银漆靠环境反射，
        // 写死 0.55 时组件车图发黑的根因，见 git 历史 v138 注）
        scene.lightingEnvironment.intensity = 0.7
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 120
        scene.rootNode.addChildNode(ambient)
        // v173 三面漫射与首页同口径（正/左/右 + 顶部，全方向光）；
        // 量级按组件原主光 700 的比例放大（侧 500 / 顶 380）
        let front = SCNNode()
        front.light = SCNLight()
        front.light?.type = .directional
        front.light?.intensity = lightCount >= 1 ? 500 : 0
        front.light?.castsShadow = false
        front.position = SCNVector3(0, 7, 11)
        front.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(front)
        let left = SCNNode()
        left.light = SCNLight()
        left.light?.type = .directional
        left.light?.intensity = lightCount >= 2 ? 500 : 0
        left.light?.castsShadow = false
        left.position = SCNVector3(11, 7, 0)
        left.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(left)
        let right = SCNNode()
        right.light = SCNLight()
        right.light?.type = .directional
        right.light?.intensity = lightCount >= 3 ? 500 : 0
        right.light?.castsShadow = false
        right.position = SCNVector3(-11, 7, 0)
        right.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(right)
        let top = SCNNode()
        top.light = SCNLight()
        top.light?.type = .directional
        top.light?.intensity = lightCount >= 4 ? 380 : 0
        top.light?.castsShadow = false
        top.position = SCNVector3(0, 12, 1.5)
        top.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(top)
        let rim = SCNNode()
        rim.light = SCNLight()
        rim.light?.type = .directional
        rim.light?.intensity = lightCount >= 5 ? 440 : 0
        rim.light?.castsShadow = false
        rim.position = SCNVector3(-2, 7, -8)
        rim.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(rim)
        let shadowMat = SCNMaterial()
        shadowMat.diffuse.contents = SceneCarView.shadowBlobImage()
        shadowMat.lightingModel = .constant
        shadowMat.writesToDepthBuffer = false
        let shadow = SCNNode(geometry: SCNPlane(width: 3.4, height: 5.4))
        shadow.geometry?.materials = [shadowMat]
        shadow.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        shadow.position = SCNVector3(0, 0.01, 0)
        scene.rootNode.addChildNode(shadow)
        // v153：按所载模型定车型——rig 门控与 stance 都按它分流
        let kind = CarModelKind.from(url: modelURL)
        let pivot = SceneCarView.Coordinator.prepareWidgetPivot(
            from: carScene, paint: paint, appearance: appearance, state: state,
            kind: kind)
        // v142 低趴：与首页 applyModelScale 同口径的 stance 非均匀缩放
        // （在 normalize 均匀系数之上叠 Y×0.93 / Z×1.04、X 不动）；
        // userScale 与 lift 是首页专属，不进组件渲染——v 取均匀系数本身
        // v153：stance 是艾瑞泽8 的实测姿态修正（v157 起恒叠加）
        let base = pivot.scale.x
        if kind == .arrizo8 {
            pivot.scale = SCNVector3(base, base * 0.93, base * 1.04)
        }
        _ = SceneCarView.applyPlateTexture(to: pivot, text: plate)
        // v203：PRO 无 chepai 节点、上面的图集通道零命中，
        // 组件车图走 PRO 专用车牌通道补一刀（与首页同图）
        // v207 二分：开关关闭时组件车图同样跳过 PRO 车牌装饰
        if kind == .arrizo8pro && SceneCarView.proPlateDecorationEnabled {
            _ = SceneCarView.applyProPlateTexture(to: pivot, text: plate)
        }
        scene.rootNode.addChildNode(pivot)
        let cam = SCNNode()
        cam.camera = SCNCamera()
        cam.camera?.fieldOfView = 38
        cam.camera?.zFar = 100
        scene.rootNode.addChildNode(cam)
        return (scene, cam, worldBounds(of: pivot))
    }

    /// 车身世界包围盒（取景适配的唯一输入）。v143 根因修复：此前直接
    /// 读容器节点 pivot.boundingBox——该聚合盒在这套 USD 深层级 +
    /// rig 重挂的节点树上实机返回的盒比车身大一圈且中心偏移，
    /// fittedCamera 公式本身经 usd-core 实测包围盒代入验证无误，
    /// 错的是这个输入：组件图里车只占一小块、还偏左上（Lu v142
    /// 截图实证）。改与首页 rig 同款的逐几何求并集（unionBBox
    /// 同方法、v75 起实机验证）：遍历 pivot 下全部几何节点，各自
    /// boundingBox 的 8 个角点经 convertPosition 变换到场景空间
    /// 求并集——叶子几何盒 + 变换链都是实机验证过的量，得出的
    /// 才是车身真盒。另加病理护栏：任一轴总尺寸超过闭合车身
    /// 实测尺寸（usd-core：归一化 + stance 后约 1.84 × 1.24 ×
    /// 4.58）的 1.6 倍时，以并集盒中心为准钳到 1.6 倍——防个别
    /// 游离节点再次把取景撑爆（开门/开盖的正常外摆在 1.6 倍内）
    static func worldBounds(of pivot: SCNNode) -> (min: SCNVector3, max: SCNVector3) {
        var mn = SCNVector3(Float.greatestFiniteMagnitude,
                            Float.greatestFiniteMagnitude,
                            Float.greatestFiniteMagnitude)
        var mx = SCNVector3(-Float.greatestFiniteMagnitude,
                            -Float.greatestFiniteMagnitude,
                            -Float.greatestFiniteMagnitude)
        var stack: [SCNNode] = [pivot]
        while let node = stack.popLast() {
            // v205 兜底：接地阴影面（groundShadow）不是车体，
            // 哪条管线把它挂进 pivot 都不许进取景盒（3.4×5.4
            // 的面比车身还大、进盒必把车压小）
            if let geo = node.geometry, node.name != "groundShadow" {
                let (bmn, bmx) = geo.boundingBox
                for cx in [bmn.x, bmx.x] {
                    for cy in [bmn.y, bmx.y] {
                        for cz in [bmn.z, bmx.z] {
                            let p = node.convertPosition(SCNVector3(cx, cy, cz), to: nil)
                            mn = SCNVector3(min(mn.x, p.x), min(mn.y, p.y), min(mn.z, p.z))
                            mx = SCNVector3(max(mx.x, p.x), max(mx.y, p.y), max(mx.z, p.z))
                        }
                    }
                }
            }
            stack.append(contentsOf: node.childNodes)
        }
        guard mn.x <= mx.x else {
            // 无几何兜底（不应发生）：退回旧聚合盒口径
            let bb = pivot.boundingBox
            let sc = pivot.scale
            let p = pivot.position
            func w(_ v: SCNVector3) -> SCNVector3 {
                SCNVector3(p.x + v.x * sc.x, p.y + v.y * sc.y, p.z + v.z * sc.z)
            }
            return (w(bb.min), w(bb.max))
        }
        // 病理护栏：单轴总尺寸钳到闭合车身实测的 1.6 倍（盒中心不动）
        let caps = SCNVector3(1.84 * 1.6, 1.24 * 1.6, 4.58 * 1.6)
        func clampAxis(_ lo: Float, _ hi: Float, _ cap: Float) -> (Float, Float) {
            guard hi - lo > cap else { return (lo, hi) }
            let c = (lo + hi) / 2
            return (c - cap / 2, c + cap / 2)
        }
        let (x0, x1) = clampAxis(mn.x, mx.x, caps.x)
        let (y0, y1) = clampAxis(mn.y, mx.y, caps.y)
        let (z0, z1) = clampAxis(mn.z, mx.z, caps.z)
        return (SCNVector3(x0, y0, z0), SCNVector3(x1, y1, z1))
    }

    /// 适配取景（v141）：方位/俯仰与旧 widgetCamera 同口径，距离按
    /// 当前姿态下包围盒 8 个角点在相机右/上轴的投影范围反解——
    /// 任何角度下车都恰好装满画布（留 6% 边距）、以包围盒中心
    /// 为画面中心，大小不随姿态变。FOV 38 与画布 960×600 是
    /// 预览与渲染的共用常量，两边代入同一公式结果逐位一致
    static func fittedCamera(yawDeg: Double, pitchDeg: Double,
                             bounds: (min: SCNVector3, max: SCNVector3))
        -> (pos: SCNVector3, target: SCNVector3) {
        let az = (45 + yawDeg) * Double.pi / 180
        let el = min(max(16.96 + pitchDeg, 4), 48) * Double.pi / 180
        // u = 画面中心 → 相机方向；f = 相机前向
        let u = SCNVector3(Float(cos(el) * cos(az)), Float(sin(el)),
                           Float(cos(el) * sin(az)))
        let f = SCNVector3(-u.x, -u.y, -u.z)
        func cross(_ a: SCNVector3, _ b: SCNVector3) -> SCNVector3 {
            SCNVector3(a.y * b.z - a.z * b.y,
                       a.z * b.x - a.x * b.z,
                       a.x * b.y - a.y * b.x)
        }
        func dot(_ a: SCNVector3, _ b: SCNVector3) -> Float {
            a.x * b.x + a.y * b.y + a.z * b.z
        }
        var r = cross(f, SCNVector3(0, 1, 0))
        let rl = sqrt(dot(r, r))
        r = SCNVector3(r.x / rl, r.y / rl, r.z / rl)
        let upv = cross(r, f)
        let c = SCNVector3((bounds.min.x + bounds.max.x) / 2,
                           (bounds.min.y + bounds.max.y) / 2,
                           (bounds.min.z + bounds.max.z) / 2)
        // v205 紧贴取景（Lu 定，组件车显小的取景侧主因）：原
        // 公式按包围盒八角装满——八角多为空气（车顶前后上方
        // 的空角），车身轮廓实际只占画面约七成。拟合前把盒
        // 绕中心收 0.92、边距 1.06 → 1.03：收掉的主要是空角，
        // 默认姿态下车身本体不裁；取景盒本身只由车体几何
        // 并集构成（worldBounds 已按名排除接地阴影面，地面/
        // 阴影从不进盒）
        let tb = (min: SCNVector3(c.x + (bounds.min.x - c.x) * 0.92,
                                  c.y + (bounds.min.y - c.y) * 0.92,
                                  c.z + (bounds.min.z - c.z) * 0.92),
                  max: SCNVector3(c.x + (bounds.max.x - c.x) * 0.92,
                                  c.y + (bounds.max.y - c.y) * 0.92,
                                  c.z + (bounds.max.z - c.z) * 0.92))
        let tanV = tan(Float(19 * Double.pi / 180))
        let tanH = tanV * Float(canvasSize.width / canvasSize.height)
        var d: Float = 2.0
        for x in [tb.min.x, tb.max.x] {
            for y in [tb.min.y, tb.max.y] {
                for z in [tb.min.z, tb.max.z] {
                    let o = SCNVector3(x - c.x, y - c.y, z - c.z)
                    let t = dot(o, f)
                    d = max(d, abs(dot(o, r)) / tanH - t,
                            abs(dot(o, upv)) / tanV - t)
                }
            }
        }
        d *= 1.03
        return (SCNVector3(c.x + u.x * d, c.y + u.y * d, c.z + u.z * d), c)
    }

    /// 出图（导入后段）：建场 → 适配取景落相机 → 离屏渲染
    /// （先预热一帧丢弃再正式截，v138 稳态口径：冷截首帧
    /// 环境/纹理未就绪会更暗）
    static func renderImage(imported carScene: SCNScene, params p: Params) -> UIImage? {
        guard let built = buildScene(imported: carScene, modelURL: p.modelURL,
                                     paint: p.paint, plate: p.plate,
                                     appearance: p.appearance,
                                     lightCount: p.lightCount,
                                     state: p.state) else { return nil }
        let wc = fittedCamera(yawDeg: p.yawDeg, pitchDeg: p.pitchDeg, bounds: built.bounds)
        SceneCarView.Coordinator.setCamera(built.cam, position: wc.pos,
                                           target: wc.target, up: SCNVector3(0, 1, 0))
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = built.scene
        renderer.pointOfView = built.cam
        _ = renderer.snapshot(atTime: 0, with: canvasSize,
                              antialiasingMode: .multisampling4X)
        return renderer.snapshot(atTime: CACurrentMediaTime(), with: canvasSize,
                                 antialiasingMode: .multisampling4X)
    }

    /// 异步全程（v201）：导入经 ModelImportGate 按车型分流
    /// （PRO 导入本体在主线程、其余在闸队列）→ workQueue 上
    /// 建场/出图/写盘 → completionQueue 回图。旧同步版
    /// renderAndSave/buildScene 的 sync 导入链整体删除——任
    /// 何调用方都不再阻塞等导入（v200 的姿态预览主线程
    /// sync 等闸、闸里 PRO 导入楔死即全 App 永冻，就是那
    /// 条链）
    static func renderAndSave(params p: Params, workQueue: DispatchQueue,
                              completionQueue: DispatchQueue,
                              completion: @escaping (UIImage?) -> Void) {
        let kind = CarModelKind.from(url: p.modelURL)
        ModelImportGate.importScene(url: p.modelURL, kind: kind,
                                    completionQueue: workQueue) { carScene in
            guard let carScene,
                  let img = renderImage(imported: carScene, params: p)
            else {
                completionQueue.async { completion(nil) }
                return
            }
            saveImage(img)
            completionQueue.async { completion(img) }
        }
    }

    /// 写盘段（旧同步版 renderAndSave 的后半）：成品图写进
    /// App Group + 钥匙串兜底 + 重载组件时间线
    private static func saveImage(_ img: UIImage) {
        // 组容器写图（原通道，行为不变）：组在描述文件里才有容器；
        // 自签证书下取不到容器时不能整段放弃——下面的钥匙串兜底
        // 正是为那种情况准备的，故这里改为尽力写、不作守卫
        if let data = img.pngData(),
           let dir = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: WidgetBridge.groupID) {
            try? data.write(to: dir.appendingPathComponent("widget-car.png"),
                            options: Data.WritingOptions.atomic)
        }
        // v160 兜底车图：另存一份压缩副本进钥匙串，扩展读图时
        // 组文件 → 钥匙串 → 占位。渲染图是纯白不透明底（buildScene
        // 把 scene.background 钉成 UIColor.white、无 alpha），JPEG
        // 不存在透明变黑底的问题；下采样到宽 ≤768、质量 0.72 后
        // 约几十 KB。仅内容变化时才写，避免每次快照重写大条目
        if let jpeg = Self.keychainCarJPEG(img),
           SharedKeychain.loadData(account: SharedKeychain.carImageAccount) != jpeg {
            SharedKeychain.saveData(jpeg, account: SharedKeychain.carImageAccount)
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 钥匙串兜底车图的压缩：宽超过 768 等比下采样（画布 960×600
    /// → 768×480），再以 JPEG 0.72 编码。原图白底不透明，
    /// 重绘时 format.opaque 钉死，无 alpha 丢失问题
    private static func keychainCarJPEG(_ img: UIImage) -> Data? {
        var target = img
        let maxWidth: CGFloat = 768
        if img.size.width > maxWidth {
            let size = CGSize(width: maxWidth,
                              height: (img.size.height
                                * maxWidth / img.size.width).rounded())
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            target = UIGraphicsImageRenderer(size: size, format: format)
                .image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        }
        return target.jpegData(compressionQuality: 0.72)
    }
}

// MARK: - 组件车模姿态预览（v140，设置页「车模姿态」）

/// 姿态实时预览（v141 起与组件车图共用 WidgetCarRender 管线）：
/// 场景由 WidgetCarRender.buildScene 建（与离屏渲染同一份代码），
/// 相机由同一条 fittedCamera 公式按包围盒适配取景；设置页侧把
/// 显示框宽高比钉成画布的 1.6，预览的取景与成品图逐位一致。
/// 拖动中用本视图实时转相机，松手后设置页直接 renderAndSave
/// 并展示成品图——所见即所得。拖动在设置页侧用 SwiftUI 手势
/// 改 yaw/pitch，本视图只负责摆相机（按值去重，角度没变不重复落位）。
struct WidgetCarPosePreview: UIViewRepresentable {
    let modelURL: URL
    let paint: UIColor
    let plate: String
    let appearance: ModelAppearance
    let lightCount: Int
    /// 最新真实状态（v142）：与组件车图同一份状态落位进预览场景，
    /// 低趴 + 开合/灯光在预览里就是组件上的样子
    let state: CarModelState
    var yawDeg: Double
    var pitchDeg: Double

    final class PoseCoordinator {
        var camNode: SCNNode?
        var bounds: (min: SCNVector3, max: SCNVector3)?
        var appliedYaw: Double?
        var appliedPitch: Double?
    }

    func makeCoordinator() -> PoseCoordinator { PoseCoordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .white
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = false
        // v201：建场改异步——先给空视图上屏，场景经
        // ModelImportGate 按车型分流导入（PRO 本体在主线程、
        // 其余在闸队列）后回主线程建场赋值。旧版在这里同步
        // buildScene、经 gate 的 sync 入口等导入：PRO 导入在
        // 闸队列里楔死时，主线程在 sync 上跟着永冻——设置页
        // 一切到 PRO 展示、姿态卡一出现就整 App 砖（v200 实
        // 测死法的另一半）。导入/建场迟到时预览区先空白（白
        // 底与成品图同底，无违和），到了自动落位
        let kind = CarModelKind.from(url: modelURL)
        let coordinator = context.coordinator
        ModelImportGate.importScene(url: modelURL, kind: kind,
                                    completionQueue: .main) { [weak view] carScene in
            guard let view, let carScene,
                  let built = WidgetCarRender.buildScene(
                    imported: carScene, modelURL: modelURL, paint: paint,
                    plate: plate, appearance: appearance,
                    lightCount: lightCount, state: state) else { return }
            view.scene = built.scene
            coordinator.camNode = built.cam
            coordinator.bounds = built.bounds
            applyCamera(coordinator)
        }
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        applyCamera(context.coordinator)
    }

    private func applyCamera(_ c: PoseCoordinator) {
        guard let cam = c.camNode, let bounds = c.bounds else { return }
        guard c.appliedYaw != yawDeg || c.appliedPitch != pitchDeg else { return }
        c.appliedYaw = yawDeg
        c.appliedPitch = pitchDeg
        let wc = WidgetCarRender.fittedCamera(yawDeg: yawDeg, pitchDeg: pitchDeg,
                                              bounds: bounds)
        SceneCarView.Coordinator.setCamera(cam, position: wc.pos,
                                           target: wc.target, up: SCNVector3(0, 1, 0))
    }
}

struct InteriorSceneView: UIViewRepresentable {
    let bg: UIColor
    let paint: UIColor
    let appearance: ModelAppearance
    let airflowOn: Bool

    func makeCoordinator() -> InteriorCoordinator { InteriorCoordinator() }

    /// 内饰场景背景（v111 过曝修复）：与页面背景一致，但浅底兜底回
    /// 石墨——座舱外的露出区若是纯白/浅色，与压暗后的座舱一对比会
    /// 显得整片发白（Lu v110 实机截图：3D 区顶部未被座舱覆盖处纯白，
    /// 而页面本身是石墨底——那截白就是场景背景在跟随浅色环境图 /
    /// 高环境强度下被冲出来的观感源头之一）
    static func resolvedBg(_ bg: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard bg.getRed(&r, green: &g, blue: &b, alpha: &a) else { return bg }
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return lum > 0.6 ? UIColor(red: 0.208, green: 0.208, blue: 0.227, alpha: 1) : bg
    }

    /// 内饰场景专用环境强度（v111 过曝修复）：固定 0.30，不再跟首页
    /// 的 bg 提亮口径（深底 0.7）走——首页那套环境图带一条 0.80 亮带，
    /// 0.7 灌进座舱后浅色 PBR 内饰（漫反射贴图本身就亮）直接冲白，
    /// 纹理与明暗层次全灭（Lu v110 截图实证）。贴图链本身没问题：
    /// prepareInteriorPivot 与首页同一条管线，Interior_Map_1 的
    /// diffuse / 预染色贴图都真实生效，病根纯在光强账。
    static let interiorEnvIntensity: CGFloat = 0.30

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = false
        view.rendersContinuously = true
        view.preferredFramesPerSecond = 60
        view.delegate = context.coordinator

        let scene = SCNScene()
        scene.background.contents = Self.resolvedBg(bg)
        scene.lightingEnvironment.contents = Self.environmentImage()
        scene.lightingEnvironment.intensity = Self.interiorEnvIntensity
        view.scene = scene

        // 相机：车内定点（参数依据见类型头注）；v111 加曝光补偿 −0.25
        // 兜底压高光（渲染器若忽略该属性也无害），视角可一指拖动环视
        let camNode = SCNNode()
        camNode.camera = SCNCamera()
        camNode.camera?.fieldOfView = 75
        camNode.camera?.zNear = 0.05
        camNode.camera?.zFar = 30
        camNode.camera?.exposureOffset = -0.25
        SceneCarView.Coordinator.setCamera(camNode,
            position: SCNVector3(0, 1.17, -0.39),
            target: SCNVector3(0, 0.80, 1.00),
            up: SCNVector3(0, 1, 0))
        scene.rootNode.addChildNode(camNode)
        context.coordinator.cameraNode = camNode
        context.coordinator.lookAroundEnabled = true
        context.coordinator.setInteriorBasis(position: SCNVector3(0, 1.17, -0.39),
                                             target: SCNVector3(0, 0.80, 1.00))
        // 拖动环视只挂这块 3D 视图：ACView 是 VStack 非滚动容器、
        // 底部渐变 overlay 已 allowsHitTesting(false)，无手势冲突
        let pan = UIPanGestureRecognizer(target: context.coordinator,
                                         action: #selector(InteriorCoordinator.handleInteriorPan(_:)))
        view.addGestureRecognizer(pan)

        // 灯光（v111 过曝修复，内饰专用克制打光）：环境 140 → 60、
        // 主方向光 520 → 320（保留给仪表台/方向盘塑形）、座舱点光
        // 240 → 80（原值离浅色顶棚/台面只有约 1 m，衰减区内全是
        // 高光冲白）。目标：浅色内饰仍是浅色，但阴影层次读得出来
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 60
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 320
        key.position = SCNVector3(6, 10, 4)
        key.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(key)

        let cabin = SCNNode()
        cabin.light = SCNLight()
        cabin.light?.type = .omni
        cabin.light?.intensity = 80
        cabin.light?.attenuationStartDistance = 0.4
        cabin.light?.attenuationEndDistance = 3.4
        cabin.position = SCNVector3(0, 1.12, -0.15)
        scene.rootNode.addChildNode(cabin)

        // 模型：与首页同一文件、同一外观管线；玻璃再换内饰浅透口径
        // v153：座舱几何只有艾瑞泽8 模型有，内饰页恒用艾瑞泽8，
        // 与首页展示车型选择无关
        if let url = CarModelKind.arrizo8.modelURL(),
           let carScene = try? SCNScene(url: url, options: nil) {
            let pivot = SceneCarView.Coordinator.prepareInteriorPivot(
                from: carScene, paint: paint, appearance: appearance)
            Self.applyInteriorGlass(pivot)
            scene.rootNode.addChildNode(pivot)
        }
        context.coordinator.buildAirflow(into: scene.rootNode)
        context.coordinator.setAirflow(on: airflowOn, animated: false)
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        let resolved = Self.resolvedBg(bg)
        if let scene = uiView.scene,
           (scene.background.contents as? UIColor)?.isEqual(resolved) != true {
            scene.background.contents = resolved
            scene.lightingEnvironment.intensity = Self.interiorEnvIntensity
        }
        context.coordinator.setAirflow(on: airflowOn, animated: true)
    }

    /// 玻璃内饰化：把车窗玻璃几何（节点名带 glass 的 D_glass 系：风挡 /
    /// 侧窗 / 天窗）的材质整体换成一枚浅透玻璃；灯组玻璃（weideng /
    /// qiandadeng 节点）保持原样。
    private static func applyInteriorGlass(_ root: SCNNode) {
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = UIColor(red: 0.62, green: 0.70, blue: 0.76, alpha: 1)
        mat.metalness.contents = 0.1
        mat.roughness.contents = 0.05
        mat.transparency = 0.20
        mat.transparent.contents = nil
        mat.transparencyMode = .aOne
        mat.isDoubleSided = true
        func walk(_ node: SCNNode) {
            if node.geometry != nil {
                let name = (node.name ?? "").lowercased()
                if name.contains("glass"),
                   !name.contains("weideng"), !name.contains("qiandadeng") {
                    node.geometry?.materials = [mat]
                }
            }
            node.childNodes.forEach(walk)
        }
        walk(root)
    }

    /// 环境图（与 SceneCarView.environmentImage 同构的暗底亮带渐变，
    /// 那份是 private 无法跨类型调用，这里自带一份）
    private static func environmentImage() -> UIImage {
        let size = CGSize(width: 256, height: 128)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let stops: [(CGFloat, UIColor)] = [
                (0.0, UIColor(white: 0.05, alpha: 1)),
                (0.40, UIColor(red: 0.13, green: 0.16, blue: 0.20, alpha: 1)),
                (0.50, UIColor(red: 0.80, green: 0.85, blue: 0.92, alpha: 1)),
                (0.58, UIColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 1)),
                (1.0, UIColor(white: 0.02, alpha: 1)),
            ]
            let colors = stops.map { $0.1.cgColor } as CFArray
            let locations = stops.map { $0.0 }
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: colors, locations: locations) {
                ctx.cgContext.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0),
                                                 end: CGPoint(x: 0, y: size.height), options: [])
            }
        }
    }

}

/// 车内视角协调器（v109 气流；v111 追加拖动环视）：出风口流线粒子 +
/// 内饰相机原地环视。气流：空调开 → 整体约 0.8 秒淡入、粒子持续循环
/// 漂移；空调关 → 淡出后停更（渲染回调里直接跳过，零持续开销）。
/// 粒子克制：4 个出风口 × 12 条 = 48 条小流线。
/// 环视（v111，Lu 定：视角要可以拖动）：一指拖动改相机 yaw/pitch，
/// 相机位置钉死在基准位（只转头不挪窝，不会穿出座舱）；yaw 钳 ±1.0
/// rad、总 pitch 钳 [−0.60, +0.30] rad（基准 pitch 约 −0.273）；松手
/// 带轻微惯性（指数衰减 ≈2.8/s），停在当前角度不回弹。基准位/朝向经
/// setInteriorBasis 注入（空调页 = 归一化空间原值）。v114 起本类只
/// 服务空调页（控制页钻入已拆除）。
final class InteriorCoordinator: NSObject, SCNSceneRendererDelegate {
    private struct Particle {
        let node: SCNNode
        let origin: SCNVector3
        let dir: SCNVector3
        let phase: Float
        var progress: Float
        let speed: Float
    }
    private var particles: [Particle] = []
    private var level: Float = 0
    private var targetLevel: Float = 0
    private var lastTime: TimeInterval = 0

    // MARK: 环视（v111）

    /// 内饰相机节点（空调页 makeUIView 注入）
    weak var cameraNode: SCNNode?
    /// 环视开关：空调页恒开
    var lookAroundEnabled = false
    /// 基准机位与朝向（世界空间）：位置全程不动，朝向 = 基准向先绕
    /// 世界 Y 转 yaw、再绕（随 yaw 转过的）屏幕右轴转 pitchOff
    private var basePos = SCNVector3(0, 1.17, -0.39)
    private var baseDir = SCNVector3(0, -0.2572, 0.9664)   // (0,−0.37,1.39) 归一化（v113 机位后退）
    private var basePitch: Float = -0.260                   // atan2(−0.37, 1.39)
    private var yaw: Float = 0
    private var pitchOff: Float = 0
    private var velYaw: Float = 0
    private var velPitch: Float = 0
    private var dragStartYaw: Float = 0
    private var dragStartPitchOff: Float = 0
    private var lastAppliedYaw: Float = .nan
    private var lastAppliedPitchOff: Float = .nan

    /// 注入基准机位/朝向并复位环视角度（进入内饰视角时调）。
    /// apply = false：只记账不落相机（调用方稍后自行落位时用）
    func setInteriorBasis(position: SCNVector3, target: SCNVector3, apply: Bool = true) {
        basePos = position
        baseDir = Self.norm(SCNVector3(target.x - position.x,
                                       target.y - position.y,
                                       target.z - position.z))
        let horiz = sqrt(baseDir.x * baseDir.x + baseDir.z * baseDir.z)
        basePitch = atan2(baseDir.y, horiz)
        yaw = 0; pitchOff = 0; velYaw = 0; velPitch = 0
        lastAppliedYaw = .nan; lastAppliedPitchOff = .nan
        if apply { applyInteriorCamera() }
    }

    private static func norm(_ a: SCNVector3) -> SCNVector3 {
        let l = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
        return l > 0 ? SCNVector3(a.x / l, a.y / l, a.z / l) : a
    }

    private static func cross(_ a: SCNVector3, _ b: SCNVector3) -> SCNVector3 {
        SCNVector3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }

    /// Rodrigues 旋转（与 SceneCarView.Coordinator.vrotate 同式，本类独立一份）
    private static func rotate(_ v: SCNVector3, axis: SCNVector3, angle: Float) -> SCNVector3 {
        let c = cos(angle), s = sin(angle)
        let kxv = cross(axis, v)
        let kdv = axis.x * v.x + axis.y * v.y + axis.z * v.z
        return SCNVector3(v.x * c + kxv.x * s + axis.x * kdv * (1 - c),
                          v.y * c + kxv.y * s + axis.y * kdv * (1 - c),
                          v.z * c + kxv.z * s + axis.z * kdv * (1 - c))
    }

    /// pitchOff 钳制：总 pitch（basePitch + pitchOff）∈ [−0.60, +0.30]
    private func clampedPitchOff(_ v: Float) -> Float {
        min(max(v, -0.60 - basePitch), 0.30 - basePitch)
    }

    /// 按当前 yaw/pitchOff 落相机（位置恒基准位，只有朝向变）
    private func applyInteriorCamera() {
        guard let cam = cameraNode else { return }
        if yaw == lastAppliedYaw, pitchOff == lastAppliedPitchOff { return }
        lastAppliedYaw = yaw; lastAppliedPitchOff = pitchOff
        let up = SCNVector3(0, 1, 0)
        let dir1 = Self.rotate(baseDir, axis: up, angle: yaw)
        // 屏幕右轴（与 Coordinator.setCamera 的基向量口径一致：x = up × z，
        // z = −dir）：先按基准向算、再随 yaw 一起转，保证俯仰轴跟着视线走
        let baseRight = Self.norm(Self.cross(up, SCNVector3(-baseDir.x, -baseDir.y, -baseDir.z)))
        let right = Self.rotate(baseRight, axis: up, angle: yaw)
        let dir = Self.rotate(dir1, axis: right, angle: pitchOff)
        SceneCarView.Coordinator.setCamera(cam, position: basePos,
            target: SCNVector3(basePos.x + dir.x, basePos.y + dir.y, basePos.z + dir.z),
            up: up)
    }

    /// 一指拖动环视（挂在空调页内饰 SCNView 上，靠 lookAroundEnabled 把关）
    @objc func handleInteriorPan(_ g: UIPanGestureRecognizer) {
        guard lookAroundEnabled, let view = g.view else { return }
        switch g.state {
        case .began:
            dragStartYaw = yaw
            dragStartPitchOff = pitchOff
            velYaw = 0; velPitch = 0
        case .changed:
            let t = g.translation(in: view)
            // 方向口径以 Lu 实机反馈为准：pitch 于 v112 翻转（拖上 →
            // 视线下移），yaw 于 v113 同样翻转——手指拖向哪边、视线
            // 跟向哪边（实景环视），初版的轴向推导符号两轴都被实机推翻
            yaw = min(max(dragStartYaw + Float(t.x) * 0.0032, -1.0), 1.0)
            pitchOff = clampedPitchOff(dragStartPitchOff + Float(t.y) * 0.0032)
            applyInteriorCamera()
        case .ended, .cancelled, .failed:
            let v = g.velocity(in: view)
            velYaw = min(max(Float(v.x) * 0.0032, -2.2), 2.2)
            velPitch = min(max(Float(v.y) * 0.0032, -2.2), 2.2)
        default:
            break
        }
    }

    /// 出风口锚点（归一化 carRoot 空间，usd-core 实测仪表台朝舱面分区求得）：
    /// origin 贴出风口口沿、dir 朝座舱（−Z 为主，带轻微下沉与外扩）、
    /// angle 是流线在屏幕面内的倾角（气流朝观者下方散开的观感）。
    private static let vents: [(origin: SCNVector3, dir: SCNVector3, angle: Float)] = [
        (SCNVector3( 0.50, 0.90, 0.60), SCNVector3( 0.10, -0.10, -1), -0.42),
        (SCNVector3(-0.50, 0.90, 0.74), SCNVector3(-0.10, -0.10, -1),  0.42),
        (SCNVector3( 0.17, 0.80, 0.55), SCNVector3( 0.04, -0.13, -1), -0.14),
        (SCNVector3(-0.17, 0.80, 0.55), SCNVector3(-0.04, -0.13, -1),  0.14),
    ]
    /// 单条流线的漂移行程（归一化单位）
    private static let travel: Float = 0.52

    /// 气流粒子建在 container 下（粒子坐标 = 归一化 carRoot 空间）：
    /// 空调页 container = 场景根（恒等变换）。
    func buildAirflow(into container: SCNNode) {
        let texture = Self.streakTexture()
        for vent in Self.vents {
            let l = sqrt(vent.dir.x * vent.dir.x + vent.dir.y * vent.dir.y + vent.dir.z * vent.dir.z)
            let dir = SCNVector3(vent.dir.x / l, vent.dir.y / l, vent.dir.z / l)
            for i in 0..<12 {
                let mat = SCNMaterial()
                mat.lightingModel = .constant
                mat.diffuse.contents = texture
                mat.transparent.contents = texture
                mat.blendMode = .add
                mat.writesToDepthBuffer = false
                mat.isDoubleSided = true
                let geo = SCNPlane(width: 0.17, height: 0.030)
                geo.materials = [mat]
                let node = SCNNode(geometry: geo)
                node.eulerAngles.z = vent.angle
                node.opacity = 0
                container.addChildNode(node)
                particles.append(Particle(
                    node: node, origin: vent.origin, dir: dir,
                    phase: Float(i) * 1.7,
                    progress: Float(i) / 12.0,
                    speed: 0.30 + 0.13 * Float((i * 37) % 10) / 10.0))
            }
        }
    }

    func setAirflow(on: Bool, animated: Bool) {
        targetLevel = on ? 1 : 0
        if !animated { level = targetLevel }
    }

    func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene,
                  atTime time: TimeInterval) {
        let dt = lastTime == 0 ? 0.016 : min(time - lastTime, 0.05)
        lastTime = time
        // 环视惯性（v111）：松手后角速度指数衰减（≈2.8/s），撞钳制边界即停速
        if lookAroundEnabled, cameraNode != nil,
           velYaw != 0 || velPitch != 0 {
            let decay = exp(-2.8 * dt)
            velYaw = abs(velYaw * Float(decay)) < 0.02 ? 0 : velYaw * Float(decay)
            velPitch = abs(velPitch * Float(decay)) < 0.02 ? 0 : velPitch * Float(decay)
            let newYaw = min(max(yaw + velYaw * Float(dt), -1.0), 1.0)
            if newYaw == -1.0 || newYaw == 1.0 { velYaw = 0 }
            yaw = newYaw
            let newPitch = clampedPitchOff(pitchOff + velPitch * Float(dt))
            if newPitch != pitchOff + velPitch * Float(dt) { velPitch = 0 }
            pitchOff = newPitch
            applyInteriorCamera()
        }
        if level != targetLevel {
            let step = Float(dt) / 0.8
            level = targetLevel > level ? min(targetLevel, level + step)
                                        : max(targetLevel, level - step)
        }
        guard level > 0.002 else {
            for p in particles where p.node.opacity != 0 { p.node.opacity = 0 }
            return
        }
        for i in particles.indices {
            var p = particles[i]
            p.progress += Float(dt) * p.speed
            if p.progress >= 1 { p.progress -= 1 }
            let d = p.progress * Self.travel
            // 横向轻摆：越往后散得越开，幅度随行程放大，克制不飘
            let sway = sin(p.progress * 9 + p.phase) * 0.010 * p.progress
            p.node.position = SCNVector3(
                p.origin.x + p.dir.x * d + (p.dir.z) * sway,
                p.origin.y + p.dir.y * d,
                p.origin.z + p.dir.z * d - (p.dir.x) * sway)
            let env = powf(sin(.pi * p.progress), 0.9)
            p.node.opacity = CGFloat(level * 0.30 * env)
            let sf = 0.7 + 0.55 * p.progress
            p.node.scale = SCNVector3(sf, sf, 1)
            particles[i] = p
        }
    }

    /// 流线贴图：横向两端羽化、纵向收边的淡蓝白光条（程序生成，无素材文件）
    private static func streakTexture() -> UIImage {
        let size = CGSize(width: 96, height: 24)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cs = CGColorSpaceCreateDeviceRGB()
            if let g = CGGradient(colorsSpace: cs,
                                  colors: [UIColor(white: 1, alpha: 0).cgColor,
                                           UIColor(red: 0.78, green: 0.88, blue: 1.0, alpha: 0.85).cgColor,
                                           UIColor(white: 1, alpha: 0).cgColor] as CFArray,
                                  locations: [0, 0.5, 1]) {
                ctx.cgContext.drawLinearGradient(g, start: CGPoint(x: 0, y: 12),
                                                 end: CGPoint(x: 96, y: 12), options: [])
            }
            ctx.cgContext.setBlendMode(.destinationIn)
            if let g2 = CGGradient(colorsSpace: cs,
                                   colors: [UIColor(white: 0, alpha: 0).cgColor,
                                            UIColor(white: 0, alpha: 1).cgColor,
                                            UIColor(white: 0, alpha: 0).cgColor] as CFArray,
                                   locations: [0, 0.5, 1]) {
                ctx.cgContext.drawLinearGradient(g2, start: CGPoint(x: 0, y: 0),
                                                 end: CGPoint(x: 0, y: 24), options: [])
            }
        }
    }
}
