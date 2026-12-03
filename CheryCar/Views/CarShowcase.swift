import SwiftUI
import SceneKit
import WidgetKit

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
    @AppStorage("app.paintChoice") private var paintChoice = PaintChoice.silver.rawValue
    @AppStorage("app.plateNumber") private var plateSetting = ""
    /// 默认模型大小系数（设置页可调，0.85–1.25；乘在 normalize 归一化缩放之上）
    @AppStorage("app.modelScale") private var modelScale = 1.25
    // 车模外观参数（v70 车模设置页）：与车漆同路——任一变化，SceneCarView 整组重跑材质处理
    @AppStorage("app.interiorTint") private var interiorTint = InteriorTint.original.rawValue
    @AppStorage("app.ambientColor") private var ambientColor = AmbientColor.off.rawValue
    @AppStorage("app.rimColor") private var rimColor = RimColor.silver.rawValue
    @AppStorage("app.caliperColor") private var caliperColor = CaliperColor.original.rawValue
    /// 灯光设置（v138，设置页点按循环）：首页外观光照的灯数量 1/2/3，
    /// 默认 2 = 现状（环境光 + 主方向光）；经 SceneCarView 下发
    /// Coordinator.applyLightCount，即时生效；只管外观页，内饰页不走
    @AppStorage("app.lightCount") private var lightCount = 3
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
        ModelAppearance(
            interior: InteriorTint(rawValue: interiorTint) ?? .original,
            ambient: AmbientColor(rawValue: ambientColor) ?? .off,
            rim: RimColor(rawValue: rimColor) ?? .silver,
            caliper: CaliperColor(rawValue: caliperColor) ?? .original)
    }

    @EnvironmentObject private var store: AppStore
    /// v154：车模下载/缓存状态（订阅它，下载完成首页自动切到模型）
    @ObservedObject private var modelStore = ModelStore.shared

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

    /// 手动展示覆盖（设置页「展示车型」）：本视图声明同键
    /// @AppStorage 作 SwiftUI 依赖锚——设置页改值时首页随之
    /// 重算 modelKind（displayKind 内部读 UserDefaults 同一键）
    @AppStorage("app.displayModelOverride") private var displayModelOverride = ""

    /// v175：展示车型按登录会话自动识别（艾瑞泽8 PRO 车主自动
    /// 下 PRO 模型）+ 设置页手动覆盖；只决定下面加载哪个模型
    /// 文件，不影响车控
    private var modelKind: CarModelKind {
        _ = displayModelOverride
        return CarModelKind.displayKind(carName: store.session?.carName ?? "",
                                        modelLine: store.session?.modelLine ?? "")
    }

    var body: some View {
        // v154：按生效车型的缓存阶段分流——就绪才建 3D 场景；
        // 未就绪一律走下载卡（自动开下、进度、失败重试），
        // 不再有占位图分支
        let phase = modelStore.phase(for: modelKind)
        return ZStack {
            switch phase {
            case .ready(let url):
                SceneCarView(modelURL: url, bg: BgPalette.uiColor(choice: bgChoice, customHex: bgCustomHex),
                             paint: (PaintChoice(rawValue: paintChoice) ?? .silver).uiColor,
                             plate: effectivePlate, isActive: isActive, modelScale: modelScale,
                             appearance: appearance,
                             lightCount: lightCount,
                             widgetPoseYaw: widgetPoseYaw,
                             widgetPosePitch: widgetPosePitch,
                             demoState: demoState,
                             demoLights: demoLights,
                             onTwoFingerDoubleTap: onEnterDemo,
                             liftProgress: liftProgress,
                             onModelTap: onModelTap,
                             acPanelOpen: acPanelOpen,
                             onBlankTap: onBlankTap,
                             modelState: modelState)
                    // 场景视图按车型标识整体重建（makeUIView 重新
                    // 加载模型并设 rig 门控），不走 updateUIView
                    .id(modelKind.rawValue)
            case .missing, .downloading, .failed:
                ModelDownloadOverlay(kind: modelKind, phase: phase,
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
    /// 玻璃双面渲染开关（v188）：默认 true = v177 起的现行口径。
    /// rebuildAppearance 按车型注入——PRO / 虎八 = false（单面）：
    /// 渲染矩阵复盘（glass-verdict.md）判定这两款的玻璃是闭合
    /// 实体件，双面渲染时正反两层同材质叠加混合、合成读作死
    /// 黑；改只渲外表面消除内层叠加。艾瑞泽8 是单层薄面、真机
    /// 已验正常，恒 true 不碰
    var glassDoubleSided: Bool = true
    /// 内饰亮度下限补偿（v180）：PRO / 虎八的座舱在玻璃后读作
    /// 纯黑（Lu 验收标准 = 透过玻璃能看到内饰），单降玻璃
    /// transparency 不够时靠它把内饰「送」出玻璃——带贴图件走
    /// diffuse.intensity 放大、无贴图平色件按同倍数抬 0.07 基
    /// 色。只由 rebuildAppearance 按车型注入（首页 / 组件场景），
    /// 默认 1.0 = 不补偿；内饰页用默认外观 + 艾瑞泽8 口径，
    /// 永远 1.0、其管线不受影响
    var interiorLift: Double = 1.0
    var interior: InteriorTint = .original
    var ambient: AmbientColor = .off
    var rim: RimColor = .silver
    var caliper: CaliperColor = .original
}

/// 车模诊断收集器（v181）：rebuildAppearance 带它跑时逐 geometry
/// 节点记账——导入后节点名 / 祖先链分类键 / pristine 材质名 /
/// 命中的分类分支 / 重建后每个材质的关键参数摘要。用途见
/// ModelDiagnostics（设置页「导出车模诊断」）：PRO 玻璃与内饰
/// 镀铬在离线镜像里三轮验过、真机三轮落空，本版起改由 App 在
/// 真机上按首页同管线自查、把 SceneKit 导入后的真实名字与参数
/// 导出成 txt 回传。不带收集器时（全部现行调用）零行为差。
final class ModelDiagnosticCollector {
    struct Entry {
        var nodeName: String
        var classKey: String
        var pristineNames: [String]
        /// 与 finalSummary 一一对应（逐材质一条）
        var branches: [String]
        var finalSummary: [String]
    }
    private(set) var entries: [Entry] = []
    func add(_ e: Entry) { entries.append(e) }

    /// v188 诊断 v3：命中玻璃分支的材质与节点——由 rebuildAppearance
    /// 按 Coordinator 的分支出账直接收集（分支名以「玻璃」开头，
    /// 含 M094 后风挡拦截），不再靠 transparency / PBR 过滤猜集合
    /// （v182 矩阵的 C/D/E 三臂正是脱靶于过滤收集、零效应）。
    /// 渲染矩阵 v3 的变异直接作用于这批对象，导出 txt 附集合
    /// 清单自证落点
    private(set) var glassMaterials: [(nodeName: String, material: SCNMaterial)] = []
    private(set) var glassNodes: [SCNNode] = []
    func addGlass(node: SCNNode, classKey: String, material: SCNMaterial) {
        glassMaterials.append((classKey, material))
        if !glassNodes.contains(where: { $0 === node }) {
            glassNodes.append(node)
        }
    }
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
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = false
        view.rendersContinuously = true
        // ProMotion 120Hz（v48 流畅度）：默认上限 60，旋转/拖动在 15 Pro Max 上发涩
        view.preferredFramesPerSecond = 120

        let scene = SCNScene()
        // 场景背景跟随用户自选的 app 背景色，展示区与页面无缝一体
        scene.background.contents = bg
        view.scene = scene
        context.coordinator.attach(view: view)
        // v153：按实际所载模型给 Coordinator 定车型（rig 门控的依据）
        context.coordinator.modelKind = CarModelKind.from(url: modelURL)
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
        // v193：近平面显式压到 0.1——捏合缩放的新钳制保证相机距车体
        // 表面 ≥0.30（见 Coordinator.safePinchFactor），近平面必须比
        // 这更近才不会把车体表面切掉（此前未设、走系统默认，最大
        // 倍率时表面进入近平面即穿模，Lu v193 复报）；zFar/zNear =
        // 1000，本场景深度范围内精度足够
        camNode.camera?.zNear = 0.1
        // v180 画质：HDR + 曝光自适应 + 保守 bloom——阈值 1.0 只
        // 让超过亮度 1 的高光（车灯 / 漆面软箱高光点）溢出一点，
        // 强度 0.35、模糊半径 8 保持克制，避免整体发灰
        // v181 曝光收敛（虎八整车过曝，Lu 180 真机报）：自动曝光
        // 在深色页面底上按全帧均值测光、会把曝光大幅上调，与
        // v180 新环境图的峰值叠加后整车冲白。本版给自适应装上
        // 限：maximumExposure +0.3 / minimumExposure −0.5（EV），
        // 只许小幅补偿、不许整档顶亮；bloom 阈值 1.0 → 1.25、
        // 强度 0.35 → 0.30，只让点亮的车灯与最强高光泛光，
        // 关灯的灯带与漆面不再泛白。HDR 与自适应本身保留
        camNode.camera?.wantsHDR = true
        camNode.camera?.wantsExposureAdaptation = true
        camNode.camera?.minimumExposure = -0.5
        camNode.camera?.maximumExposure = 0.3
        camNode.camera?.bloomThreshold = 1.25
        camNode.camera?.bloomIntensity = 0.30
        camNode.camera?.bloomBlurRadius = 8.0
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

        // 模型：加载 → 归一化尺寸/中心 → 按件赋材质 → 交给手动拖动旋转
        if let carScene = try? SCNScene(url: modelURL, options: nil) {
            let pivot = SCNNode()
            for child in carScene.rootNode.childNodes {
                child.removeFromParentNode()
                pivot.addChildNode(child)
            }
            Self.normalize(pivot)
            // v72：任何材质处理（外观重建 / 牌照图集 / 状态骨架）之前，先把每个
            // geometry 的原始材质各 copy 一份存进 Coordinator——外观重建以它为底，
            // 保证每次重建都从未被改过的原材质出发（applyPlateTexture 会替换
            // chepai 材质，捕获必须赶在它前面；重建时 chepai 整组跳过）。
            context.coordinator.capturePristine(pivot)
            context.coordinator.paintMaterials = context.coordinator.rebuildAppearance(pivot, paint: paint, appearance: appearance)
            context.coordinator.appliedPaint = paint
            context.coordinator.appliedAppearance = appearance
            scene.rootNode.addChildNode(pivot)
            // v126：setModelScale 必须排在 setCarPivot 之前——setCarPivot
            // 内的 applyModelScale 是 pivot.scale 的首次写入，若此刻
            // userScale 还是 Coordinator 默认 1，scale 先被写成不带设置
            // 值的版本、随即再被 setModelScale 改写（两次写入，差值 =
            // 设置倍率本身，设置 ≠ 1.0 时即 Lu 报的落位大小跳变源）。
            // 先存设置值，首次写入即最终值；配合 playIntro 的起步钉固，
            // 入场第一帧到落位后 scale 恒为最终值、无二次改写路径。
            context.coordinator.setModelScale(Float(modelScale))
            context.coordinator.setCarPivot(pivot)
            // 车牌分发：艾瑞泽8 = 图集区块；PRO = 单纹理整图；
            // 瑞虎8 PRO 无独立牌照件（v177 转换时核过：只有牌照
            // 灯小件、无前后牌面几何与牌照贴图），不接车牌、跳过
            let plateKind = CarModelKind.from(url: modelURL)
            context.coordinator.plateMaterials = plateKind == .arrizo8pro
                ? Self.applyPlateTexturePro(to: pivot, text: plate)
                : plateKind == .tiggo8pro
                    ? []
                    : Self.applyPlateTexture(to: pivot, text: plate)
            context.coordinator.currentPlate = plate
            // v66：玻璃加深 / 车灯材质 / 车门·天窗·后备箱 pivot 骨架（状态动画的地基）
            context.coordinator.setupModelState(pivot)
            context.coordinator.setDemoState(demoState)
            context.coordinator.armIntro(pivot)
            // v172 接地阴影（Lu 看 CarPlus 入场视频后定）：首页地板
            // 是恒定色材质（v35 无缝口径）、不承接光影，车容易显
            // 飘——补一片与组件场景同制的柔边影斑（shadowBlobImage，
            // 尺寸同组件场景），挂 pivot 随车驶入与旋转，车底恒有
            // 压地感。装配顺序在 rig/材质管线之后，不进任何收集口径
            let shadowMat = SCNMaterial()
            shadowMat.diffuse.contents = Self.shadowBlobImage()
            shadowMat.lightingModel = .constant
            shadowMat.writesToDepthBuffer = false
            let groundShadow = SCNNode(geometry: SCNPlane(width: 3.4, height: 5.4))
            groundShadow.geometry?.materials = [shadowMat]
            groundShadow.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
            groundShadow.position = SCNVector3(0, 0.01, 0)
            groundShadow.name = "groundShadow"
            pivot.addChildNode(groundShadow)
        }
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.onModelTap = onModelTap
        // 首页被子页盖住时暂停渲染（v50）：首页常驻省掉重建开销，但不白烧 GPU；
        // 旋转等场景动画随 isPlaying 一起冻结，回到首页从原位继续
        uiView.isPlaying = isActive
        uiView.rendersContinuously = isActive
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
        // 车牌号被改动时，前后牌照图集同步重绘（瑞虎8 PRO 无
        // 牌照件，plateMaterials 恒空、图不生成，天然 no-op）
        if context.coordinator.currentPlate != plate {
            let plateKind = CarModelKind.from(url: modelURL)
            let img = plateKind == .arrizo8pro
                ? Self.plateImagePro(plate)
                : plateKind == .tiggo8pro
                    ? nil
                    : Self.plateAtlasImage(plate)
            if let img {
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
    /// 车漆材质参数（v163）：按所选漆色查表——珍珠白是特例
    /// （低金属 + 满清漆层，见 paint 分支注释），其余颜色用定版
    /// 金属度 / 粗糙度 + v180 补的清漆层（见函数尾注）。按颜色分量比对（paint 一路传的都是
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
        // v180 反射调校：非珍珠白补一层清漆（0.6 / 粗糙 0.12）——
        // 基色层金属度 / 粗糙度定版不动，清漆层负责把新环境图的
        // 影棚长条软箱在车身上拉出长反射带（珍珠白仍走上方特例
        // 的满清漆口径，互不影响）
        return (metalness: 0.85, roughness: 0.36, clearCoat: 0.6, clearCoatRoughness: 0.12)
    }

    /// 玻璃材质统一构造（v177）：三款车型（艾瑞泽8 / 艾瑞泽8 PRO /
    /// 瑞虎8 PRO）的全部玻璃件共用这一份参数——艾瑞泽8 的玻璃
    /// 口径（v68 定版：太阳膜质感，近黑带蓝、不透明度钳制
    /// [0.45, 0.98]（v180 下限 0.55 → 0.45，见函数内注）、透明
    /// 模式 .aOne）。双面与否 v188 起按车型经 appearance 下发
    /// （glassDoubleSided：艾瑞泽8 true、PRO / 虎八 false，理由
    /// 见 ModelAppearance 该字段注）。
    /// 此前 PRO 材质段与通用链各有一份数值相同的手抄副本，Lu
    /// 要求三车型玻璃逐项一致，抽共用构造从源头杜绝再分叉：
    /// 玻璃分支只许调它，不许再在别处写玻璃参数字面量。
    private static func applyGlassAppearance(to mat: SCNMaterial,
                                             appearance: ModelAppearance) {
        mat.diffuse.contents = UIColor(red: 0.03, green: 0.04, blue: 0.05, alpha: 1)
        mat.metalness.contents = 0.2
        mat.roughness.contents = 0.06
        // v180：钳制下限 0.55 → 0.45——PRO 的 glassTint 本版定
        // 0.45，下限不放行则被钳回、等于没降（艾瑞泽8 0.92 /
        // 虎八定值均在原区间内，不受影响）
        mat.transparency = CGFloat(min(max(appearance.glassTint, 0.45), 0.98))
        mat.transparent.contents = nil
        mat.transparencyMode = .aOne
        mat.isDoubleSided = appearance.glassDoubleSided
        // v180 玻璃反射质感（画质提升，三车型共用同一构造）：
        // 此前玻璃只有漫反射 + IBL，斜射角读不出反光、像黑塑
        // 料。reflective 挂与场景 lightingEnvironment 同一份影棚
        // 环境图、fresnelExponent 1.6 让反光随视角增强——掠射角
        // 映出软箱长带、读得出是玻璃。transparency 口径不动
        mat.reflective.contents = Self.environmentImage()
        mat.fresnelExponent = 1.6
    }

    /// 诊断导出用（v181）：把一个材质的关键参数压成一行文本——
    /// 材质名 / transparency / diffuse（颜色分量或贴图尺寸）/
    /// diffuse.intensity / multiply / metalness / roughness /
    /// reflective 有无 / clearCoat。真机导出的 txt 靠它逐材质
    /// 对照离线镜像，定位「离线验过、真机落空」的漂移点
    static func diagnosticMaterialSummary(_ mat: SCNMaterial) -> String {
        func fmt(_ v: CGFloat) -> String { String(format: "%.3f", v) }
        func propText(_ contents: Any?) -> String {
            guard let contents else { return "nil" }
            if let color = contents as? UIColor {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
                    return "color(\(fmt(r)),\(fmt(g)),\(fmt(b)),\(fmt(a)))"
                }
                return "color(不可解析)"
            }
            if let num = contents as? NSNumber { return fmt(num.doubleValue) }
            if let img = contents as? UIImage {
                return "贴图(\(Int(img.size.width))x\(Int(img.size.height)))"
            }
            return "其他(\(type(of: contents)))"
        }
        return "name=\(mat.name ?? "(无名)")"
            + " transparency=\(fmt(mat.transparency))"
            + " diffuse=\(propText(mat.diffuse.contents))"
            + " diffuse.intensity=\(fmt(mat.diffuse.intensity))"
            + " multiply=\(propText(mat.multiply.contents))"
            + " metalness=\(propText(mat.metalness.contents))"
            + " roughness=\(propText(mat.roughness.contents))"
            + " reflective=\(mat.reflective.contents == nil ? "无" : "有")"
            + " clearCoat=\(propText(mat.clearCoat.contents))"
            + " doubleSided=\(mat.isDoubleSided ? "双面" : "单面")"
    }

    private static func applyAppearance(to mat: SCNMaterial, nodeName: String, paint: UIColor,
                                        appearance: ModelAppearance,
                                        branch: inout String?) -> Bool {
        mat.lightingModel = .physicallyBased
        branch = "未命中-保留原样"
        let key = nodeName + "|" + (mat.name ?? "").lowercased()
        // —— v176 艾瑞泽8 PRO 官方模型材质段（包含匹配，排在
        // 通用子串链之前）：v175 用材质名全等匹配，SceneKit
        // 导入时材质名被加后缀就整片漏分类（漏掉的板件保留
        // 源文件深蓝灰、命中的染成选色 = 颜色断层）；且 PRO
        // 网格节点名是匿名编号、语义在祖先名上——rebuildAppearance
        // 对 PRO 传入的 nodeName 已是祖先链全路径。故本段材质名
        // 与路径键一律包含匹配，顺序经离线镜像全量核过（127
        // 网格：漆 28 / 玻璃 11 / 轮胎 4 / 卡钳 4 / 内饰 19 /
        // 灯贴图件 12 / 镀铬饰件 32 / 轮毂 6 / 牌照与灯组跳过
        // 11，零漏网）。艾瑞泽8 的材质名与节点名经全模型核过、
        // 不含本段任何特征子串（glass / tire 命中也与通用链
        // 同参数），一律落到下方通用链、行为不变。各分支体
        // 与通用链同口径复刻（paint 复用 paintSpec）——
        let matName = (mat.name ?? "").lowercased()
        if matName.contains("m_ext_plate") {
            // 牌照归 applyPlateTexturePro 整图替换，这里保持原样
            branch = "牌照材质-保持原样"
            return false
        }
        if nodeName.contains("chromeplastic") && nodeName.contains("internal") {
            branch = "内饰镀铬压暗(路径)"
            // v180 内饰镀铬压暗改判路径：v179 判「材质名含
            // internal」，真机零效果——SceneKit 导入后的 pristine
            // 材质名与 USD 侧不一致（与虎八 M087 同一种导入漂移
            // 病）。PRO 分类键本就是祖先链全路径，内饰镀铬件全在
            // *_ChromePlastic_Internal 组下：路径同含 chromeplastic
            // + internal 即压暗、不再依赖材质名，并抢在 steering
            // 等节点名分支之前（_______050 在方向盘组下、v179 被
            // steering 分支截走）。离线最坏情形模拟（材质名全部
            // 丢失）差分：仅那 8 个 Car_ChromePlastic_Internal 件
            // 翻暗，外饰镀铬（路径走 *_External 组）与其它分支零
            // 变化；虎八 / 艾瑞泽8 分类键不含 chromeplastic，本
            // 分支永不触发（同模拟核过）
            mat.diffuse.contents = UIColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
            mat.metalness.contents = 0.1
            mat.roughness.contents = 0.55
            mat.transparency = 1.0
            return false
        }
        if nodeName.contains("mirrorglass") || nodeName.contains("mirrorlens") {
            branch = "后视镜镜面"
            // 后视镜镜面：金属反光面（进玻璃分支会变半透、穿帮）。
            // mirrorglass = 艾瑞泽8 PRO 的镜面件名，mirrorlens =
            // 瑞虎8 PRO 的镜面件名（同为镜面、非窗玻璃，同口径）
            mat.diffuse.contents = appearance.rim.uiColor
            mat.metalness.contents = 1.0
            mat.roughness.contents = 0.30
            mat.transparency = 1.0
            return false
        }
        if matName.contains("m_ext_plastic") {
            branch = "黑塑料(M_Ext_Plastic)"
            // v177 瑞虎8 PRO 的黑塑料件（绑 M_Ext_Plastic）：必须
            // 在玻璃分支之前按材质截住——其部分件名含 glass
            //（M091_RearGlassTrimBits 是后窗饰条、实为塑料）或
            // trim（落到通用链会被 rim 子串抢走），参数与通用
            // 链 plastic 分支一致（深灰、弱金属、粗糙 0.55）。
            // 艾瑞泽8 PRO 无此材质名、艾瑞泽8 亦无，不受影响
            //（离线镜像自检三车型全量核过，见 v177 记录）
            if !hasTexture(mat) {
                mat.diffuse.contents = UIColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
            }
            mat.metalness.contents = 0.1
            mat.roughness.contents = 0.55
            mat.transparency = 1.0
            return false
        }
        if matName.contains("m_ext_glass") || nodeName.contains("glass") || nodeName.contains("windshield")
            || nodeName.contains("rearwindshield") || nodeName.contains("rearglass") || nodeName.contains("rear_glass") {
            branch = "玻璃"
            // 玻璃：与艾瑞泽8 共用同一构造（v177 抽共用，参数
            // 逐项一致——见 applyGlassAppearance）
            // v178 加固：虎八 M087_RearWindshield 的名字里没有
            // "glass"，此前它进玻璃分支全靠导入材质名
            // m_ext_glass 一条路——名字口径补上 "windshield"，
            // 让分类不单吊在 SceneKit 导入材质名上（v175 材质
            // 名漂移的教训）。三车型全量离线镜像核过：新增口径
            // 只多命中各车型的风挡件本身，分类计数其余不变
            // v179 双保险：虎八后风挡模型侧已改名 M087_RearGlass
            //（自带 "glass" 口径，与其余 11 件玻璃同口径）；代码
            // 侧再补 "rearwindshield"/"rearglass"/"rear_glass"
            // 三个显式兜底——最坏情形（导入后材质名丢失）下仅靠
            // 节点名也必须命中本分支
            applyGlassAppearance(to: mat, appearance: appearance)
            return false
        }
        if nodeName.contains("tire") {
            branch = "轮胎(路径)"
            if !hasTexture(mat) {
                mat.diffuse.contents = UIColor(white: 0.02, alpha: 1)
            }
            mat.metalness.contents = 0.0
            mat.roughness.contents = 0.95
            mat.transparency = 1.0
            return false
        }
        if nodeName.contains("steering") {
            branch = "内饰-方向盘(路径)"
            // v180 内饰提亮（interiorLift，默认 1.0 时与原口径逐值相同）
            if hasTexture(mat) {
                mat.multiply.contents = appearance.interior.uiColor
                mat.diffuse.intensity = CGFloat(appearance.interiorLift)
            } else {
                mat.diffuse.contents = UIColor(white: CGFloat(min(0.07 * appearance.interiorLift, 1.0)), alpha: 1)
            }
            mat.metalness.contents = 0.0
            mat.roughness.contents = 0.9
            mat.transparency = 1.0
            return false
        }
        if nodeName.contains("caliper") {
            branch = "卡钳(路径)"
            if hasTexture(mat) {
                mat.multiply.contents = appearance.caliper.uiColor
            } else if appearance.caliper != .original {
                mat.diffuse.contents = appearance.caliper.uiColor
            }
            mat.metalness.contents = 0.35
            mat.roughness.contents = 0.45
            mat.transparency = 1.0
            return false
        }
        if matName.contains("m_ext_paint") || nodeName.contains("_paint") {
            branch = "车漆"
            // M_Ext_Paint 本无漫反射贴图：diffuse 直接写用户选色；
            // 路径判漆是材质名被改时的兜底（*_Paint 组下的网格）
            if hasTexture(mat) {
                mat.multiply.contents = paint
            } else {
                mat.diffuse.contents = paint
            }
            let spec = paintSpec(for: paint)
            mat.metalness.contents = spec.metalness
            mat.roughness.contents = spec.roughness
            mat.clearCoat.contents = spec.clearCoat
            mat.clearCoatRoughness.contents = spec.clearCoatRoughness
            // v180 反射调校：reflective 挂共享影棚环境图（与玻璃
            // 同源），配合清漆层让软箱长带在车身上成形
            mat.reflective.contents = Self.environmentImage()
            mat.transparency = 1.0
            return true
        }
        if matName.contains("car_leather") || matName.contains("car_cloth") || matName.contains("car_int")
            || matName.contains("m_int") {
            branch = "内饰(材质名)"
            // m_int = 瑞虎8 PRO 的内饰材质名（v177 追加）：虎八
            // 全部内饰件统一绑 M_Int，按名截入内饰组；艾瑞泽8 /
            // PRO 的材质名均不含此子串（离线镜像核过）
            // v180 内饰提亮（interiorLift，口径同 steering 分支）
            if hasTexture(mat) {
                mat.multiply.contents = appearance.interior.uiColor
                mat.diffuse.intensity = CGFloat(appearance.interiorLift)
            } else {
                mat.diffuse.contents = UIColor(white: CGFloat(min(0.07 * appearance.interiorLift, 1.0)), alpha: 1)
            }
            mat.metalness.contents = 0.0
            mat.roughness.contents = 0.9
            mat.transparency = 1.0
            return false
        }
        if matName.contains("m_ext_wheel") || matName.contains("m_ext_rim") {
            branch = "轮毂(材质名)"
            // m_ext_rim = 瑞虎8 PRO 的轮毂材质名（v177 追加），
            // 与 PRO 的 m_ext_wheel 同分支同参数
            mat.diffuse.contents = appearance.rim.uiColor
            mat.metalness.contents = 1.0
            mat.roughness.contents = 0.30
            mat.transparency = 1.0
            return false
        }
        if matName.contains("chromeplastic") {
            branch = "镀铬塑料(材质名)"
            // v179：内饰镀铬塑料（Car_ChromePlastic_Internal —— PRO
            // 车顶控制台 / 内后视镜座 / 出风口饰件等）带浅色源贴图，
            // 此前「有贴图就原样保留」使它透过前挡风玻璃显成灰色
            // 碎片（Lu 实报「挡风玻璃上有杂物」，离线分类着色渲染
            // 已定位：碎片即该件在玻璃上缘的组件）。内饰件一律压
            // 暗到与无贴图同口径；外饰镀铬（M_Ext_ChromePlastic，
            // 不带 "internal"）口径不变
            if !hasTexture(mat) || matName.contains("internal") {
                mat.diffuse.contents = UIColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
            }
            mat.metalness.contents = 0.1
            mat.roughness.contents = 0.55
            mat.transparency = 1.0
            return false
        }
        if matName.contains("m_ext_image") || nodeName.contains("lamp") {
            branch = "灯贴图-保持"
            // 灯组发光件贴图：原样保留（发光由灯材质机制管）
            mat.metalness.contents = 0.1
            mat.roughness.contents = 0.4
            mat.transparency = 1.0
            return false
        }
        // —— v175 节点名护栏（通用链之前、PRO 材质段之后）：
        // 方向盘按内饰处理；刹车卡钳按卡钳（break）处理。艾瑞
        // 泽8 节点名经全模型核过、无 steering / caliper 子串
        //（其卡钳件名是 hub_Brake_Disc），不影响现有行为 ——
        if nodeName.contains("steering") {
            branch = "内饰-方向盘(节点名护栏)"
            // v180 内饰提亮（interiorLift，口径同 PRO 段 steering 分支）
            if hasTexture(mat) {
                mat.multiply.contents = appearance.interior.uiColor
                mat.diffuse.intensity = CGFloat(appearance.interiorLift)
            } else {
                mat.diffuse.contents = UIColor(white: CGFloat(min(0.07 * appearance.interiorLift, 1.0)), alpha: 1)
            }
            mat.metalness.contents = 0.0
            mat.roughness.contents = 0.9
            mat.transparency = 1.0
            return false
        }
        if nodeName.contains("caliper") {
            branch = "卡钳(节点名护栏)"
            if hasTexture(mat) {
                mat.multiply.contents = appearance.caliper.uiColor
            } else if appearance.caliper != .original {
                mat.diffuse.contents = appearance.caliper.uiColor
            }
            mat.metalness.contents = 0.35
            mat.roughness.contents = 0.45
            mat.transparency = 1.0
            return false
        }
        if key.contains("glass") || key.contains("window") {
            branch = "玻璃(通用)"
            // 太阳膜质感（Lu v68 定）：近黑、低金属——像贴了深色膜，
            // 不再是 0.25 的淡透光（实机看像没玻璃）。不透明度固定 0.92
            //（v89 删「玻璃膜深浅」设置项；appearance.glassTint 恒为默认值）。
            // 参数本体在三车型共用构造 applyGlassAppearance 里
            //（v177 抽共用，本分支与 PRO 材质段的玻璃分支调同一份，
            // 逐项一致，不再各抄一份字面量）。
            applyGlassAppearance(to: mat, appearance: appearance)
        } else if key.contains("break") {
            branch = "刹车卡钳(通用)"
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
            branch = "轮胎(通用)"
            if !hasTexture(mat) {
                mat.diffuse.contents = UIColor(white: 0.02, alpha: 1)
            }
            mat.metalness.contents = 0.0
            mat.roughness.contents = 0.95
            mat.transparency = 1.0
        } else if key.contains("rim") || key.contains("wheel") || key.contains("hub") {
            branch = "轮毂(通用)"
            // 轮毂金属件（hub_metal / hub_black_metal）：颜色 = 车模设置「轮毂颜色」
            mat.diffuse.contents = appearance.rim.uiColor
            mat.metalness.contents = 1.0
            mat.roughness.contents = 0.30
            mat.transparency = 1.0
        } else if key.contains("plastic") || key.contains("trim") || key.contains("black") {
            branch = "塑料饰件(通用)"
            if !hasTexture(mat) {
                mat.diffuse.contents = UIColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1)
            }
            mat.metalness.contents = 0.1
            mat.roughness.contents = 0.55
            mat.transparency = 1.0
        } else if key.contains("seat") || key.contains("interior") || key.contains("door_map") {
            branch = "内饰(通用)"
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
                // v180 内饰提亮（interiorLift）：上方的 Interior_Map_1
                // 预染色特殊路不叠加（那是艾瑞泽8 口径、lift 恒 1.0）
                mat.multiply.contents = appearance.interior.uiColor
                mat.diffuse.intensity = CGFloat(appearance.interiorLift)
            } else {
                mat.diffuse.contents = UIColor(white: CGFloat(min(0.07 * appearance.interiorLift, 1.0)), alpha: 1)
            }
            // 氛围灯不在此发光（v73）：v72 曾把 emission 写在 Interior_Map_1 整张
            // 座舱贴图上，实机整舱红彤彤一片——真实艾瑞泽8 是环绕细光带，
            // 改由独立光带几何呈现（见 Coordinator.setupAmbientStrips）。
            mat.metalness.contents = 0.0
            mat.roughness.contents = 0.9
            mat.transparency = 1.0
        } else if key.contains("light") || key.contains("lamp") || key.contains("led") {
            branch = "灯组-保留(通用)"
            // 灯组：原样保留贴图与颜色（发光分色由 rebuild 按节点名 token 另行写入，见 B）
            mat.metalness.contents = 0.1
            mat.roughness.contents = 0.4
            mat.transparency = 1.0
        } else if key.contains("paint") || key.contains("body") || key.contains("door") || key.contains("car") || key.contains("texture") {
            branch = "车漆(通用)"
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
            // 其余颜色的金属度 / 粗糙度仍是定版口径（钻石银 Lu
            // 定版）；v180 仅在 paintSpec 里给它们补了清漆层做
            // 反射调校，基色层参数不动。
            let spec = paintSpec(for: paint)
            mat.metalness.contents = spec.metalness
            mat.roughness.contents = spec.roughness
            mat.clearCoat.contents = spec.clearCoat
            mat.clearCoatRoughness.contents = spec.clearCoatRoughness
            // v180 反射调校：reflective 挂共享影棚环境图（与玻璃
            // 同源），配合清漆层让软箱长带在车身上成形
            mat.reflective.contents = Self.environmentImage()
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

    /// PRO 牌照图（v176）：512×512 黑底画布，在纹理实测的牌面带
    /// （x 4–507、y 180–329，图像坐标）用 drawPlateDesign 画标准
    /// 蓝牌 + 车主真实车牌号。原纹理整张是黄底广告牌，模型侧已
    /// 重绘成无字蓝牌兜底；App 侧这里整图替换为带号版本。
    /// 前后牌共用这一张纹理，UV 朝向未实测——先按图像坐标
    /// 正向绘制，若真机某端镜像再按端翻转（首测检查项）。
    private static func plateImagePro(_ text: String) -> UIImage? {
        let size = CGSize(width: 512, height: 512)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.black.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            drawPlateDesign(in: CGRect(x: 4, y: 180, width: 504, height: 150), text: text)
        }
    }

    /// PRO 牌照个性化（v176）：找到绑 M_Ext_Plate 材质的牌照网格
    /// （USD 实测只有前后牌两块、单材质无 subset），把材质整体
    /// 换成新建材质（diffuse = 画了真实车牌的 512 图）——新建
    /// 材质替换，不原地改。返回换好的材质，供车牌号变更时
    /// 重绘（与艾瑞泽8 的 applyPlateTexture 同口径）。
    static func applyPlateTexturePro(to pivot: SCNNode, text: String) -> [SCNMaterial] {
        guard let img = plateImagePro(text) else { return [] }
        var mats: [SCNMaterial] = []
        pivot.enumerateChildNodes { node, _ in
            guard let geo = node.geometry,
                  geo.materials.contains(where: { ($0.name ?? "").lowercased() == "m_ext_plate" }) else { return }
            let m = SCNMaterial()
            m.name = "M_Ext_Plate"
            m.lightingModel = .physicallyBased
            m.diffuse.contents = img
            m.multiply.contents = UIColor.white // 牌照不随车漆染色
            m.metalness.contents = 0.1
            m.roughness.contents = 0.6
            geo.materials = [m]
            mats.append(m)
        }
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

    /// 环境图缓存（v180）：2048×1024 绘制不便宜，且首页 /
    /// WidgetCarRender / 玻璃与漆面的 reflective 共用同一份，
    /// 生成一次后全程复用同一实例
    private static var environmentImageCache: UIImage?

    static func environmentImage() -> UIImage {
        if let cached = environmentImageCache { return cached }
        let img = makeEnvironmentImage()
        environmentImageCache = img
        return img
    }

    private static func makeEnvironmentImage() -> UIImage {
        // v180 影棚布光重做（Lu 点单的画质提升，最大杠杆；推翻
        // v173「只反射光线、不反射灯盏」的柔光团口径）：汽车影棚
        // 经典布光的等距圆柱图 2048×1024——深色影棚底 + 顶部一
        // 条全宽长条软箱（车顶 / 引擎盖 / 车身侧面拉出长反射带）
        // + 左右两条竖软箱（侧围与玻璃的掠射反光）+ 正前方宽柔
        // 光 + 地面反弹微光。软箱全部用 CTM 拉伸的径向渐变画：
        // 外层大羽化 + 内核亮带，边缘全软、没有灯具硬边形状。
        // 首页 lightingEnvironment 与 WidgetCarRender 建场共用
        // 本函数（同源同步）；玻璃 / 漆面的 reflective 亦挂它
        let size = CGSize(width: 2048, height: 1024)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let space = CGColorSpaceCreateDeviceRGB()
            // 深色影棚底：天顶略亮 → 地平线压暗 → 地面近黑
            let baseColors = [
                UIColor(red: 0.16, green: 0.17, blue: 0.20, alpha: 1).cgColor,
                UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1).cgColor,
                UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1).cgColor,
                UIColor(white: 0.015, alpha: 1).cgColor,
            ] as CFArray
            if let base = CGGradient(colorsSpace: space, colors: baseColors,
                                     locations: [0.0, 0.42, 0.62, 1.0]) {
                cg.drawLinearGradient(base, start: CGPoint(x: 0, y: 0),
                                      end: CGPoint(x: 0, y: size.height), options: [])
            }
            // 椭圆柔光：径向渐变经 CTM 拉成 (rx, ry) 半径的椭圆，
            // 中心 alpha 峰值、边缘全羽化到 0
            func softBox(center: CGPoint, rx: CGFloat, ry: CGFloat, alpha: CGFloat) {
                let colors = [
                    UIColor(red: 0.96, green: 0.98, blue: 1.0, alpha: alpha).cgColor,
                    UIColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 0).cgColor,
                ] as CFArray
                guard let grad = CGGradient(colorsSpace: space, colors: colors,
                                            locations: [0.0, 1.0]) else { return }
                cg.saveGState()
                cg.translateBy(x: center.x, y: center.y)
                cg.scaleBy(x: rx, y: ry)
                cg.drawRadialGradient(grad, startCenter: .zero, startRadius: 0,
                                      endCenter: .zero, endRadius: 1,
                                      options: [.drawsAfterEndLocation])
                cg.restoreGState()
            }
            // 横向按周期画三份，保证等距图接缝处连续
            func wrapped(cx: CGFloat, cy: CGFloat, rx: CGFloat, ry: CGFloat, alpha: CGFloat) {
                for dx in [-2048.0, 0.0, 2048.0] as [CGFloat] {
                    softBox(center: CGPoint(x: cx + dx, y: cy), rx: rx, ry: ry, alpha: alpha)
                }
            }
            // 顶部长条软箱：三段交叠成全宽一条（外层羽化 + 内核亮带）
            // v181 峰值收敛（虎八整车过曝，Lu 180 真机报）：v180 的
            // 软箱峰值（内核 0.75）+ 相机自动曝光上调叠加，把虎八
            // 这类无贴图平色材质整车顶亮发白（贯穿尾灯带 / 尾门 /
            // 车顶尤甚）。本版只压峰值与均值、布光结构不动：顶部
            // 内核 0.75 → 0.58、外层 0.55 → 0.46；侧箱内核
            // 0.70 → 0.56、外层 0.55 → 0.46；前方柔光 0.32 →
            // 0.25。影棚长反射带的形状保留，亮度回到不过曝区间
            //（离线三方对照渲染 v181_tiggo_* / v181_arrizo_* 为据）
            for cx in [341.0, 1024.0, 1707.0] as [CGFloat] {
                wrapped(cx: cx, cy: 175, rx: 760, ry: 150, alpha: 0.46)
                wrapped(cx: cx, cy: 175, rx: 700, ry: 62, alpha: 0.58)
            }
            // 两侧竖软箱（u = 0.25 / 0.75，方位相隔 180°，略高于地平线）
            for cx in [512.0, 1536.0] as [CGFloat] {
                wrapped(cx: cx, cy: 430, rx: 120, ry: 330, alpha: 0.46)
                wrapped(cx: cx, cy: 430, rx: 48, ry: 300, alpha: 0.56)
            }
            // 正前方宽柔光（引擎盖 / 前挡风的面光泽）
            wrapped(cx: 1024, cy: 400, rx: 560, ry: 210, alpha: 0.25)
            // 地面反弹微光（车底与轮拱下沿的回光）
            wrapped(cx: 1024, cy: 905, rx: 900, ry: 130, alpha: 0.10)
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
                // v193：放大上限改按车体真实包围盒解（safePinchFactor）。
                // v27 的朝向公式（半长 2.2 / 半宽 0.92 + 1.0 余量）量的是
                // 「相机到目标点的距离」，而目标点在车底下方 0.8 处、与车
                // 体表面距离是两回事——且 restDist/minDist 恒 ≥ 2.19，
                // fMax 从未低于 1.7 上限、公式实际从未生效：最大倍率时相
                // 机距车体表面只剩 0.10–0.26（离线按三款出货模型包围盒
                // 全域扫描，虎八最差），表面进入近平面即穿模（Lu 复报）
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

        /// v193 捏合缩放安全倍率：相机沿 C(λ) = restTarget + λ·(restPos −
        /// restTarget) 推进（λ = 1/f，λ=1 为 rest 位）。把射线变换到 pivot
        /// 局部空间（其 boundingBox 在此轴对齐、随所载模型自动适配三款
        /// 车型），包围盒按 δ = clearance / 最小世界缩放膨胀后做 slab
        /// 测试：射线进入膨胀盒的 λ 即放大下限，倍率上限 = 1/λ。膨胀按
        /// 最小缩放换算，保证世界空间里相机距包围盒表面 ≥ clearance；
        /// 包围盒是车体外接盒（角部含空域），实际车体表面只会更远。
        /// 射线不穿膨胀盒 → 无约束返回 1.7；rest 位已在膨胀盒内（不应
        /// 发生）→ 返回 1.0 只许缩小。离线同式模拟（三车型 × 模型大小
        /// 0.85/1.25 × 控制层展开 × 俯仰 30°–77° × 朝向全周）：表面间
        /// 隙全域 0.32–0.34，倍率上限中位 1.70、最低 1.53（虎八）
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

        /// v181 诊断导出：最近一次 rebuildAppearance 实际生效的
        /// 外观（按车型注入 glassTint / interiorLift 覆盖之后），
        /// 诊断 txt 的文件头从这里取——记录的是真机真跑的值，
        /// 不是离线推算
        private(set) var lastEffectiveAppearance: ModelAppearance?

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

        /// 灯组节点名 token（usd-core 逐 prim 核过）：大灯两件 / 尾灯四件；
        /// v175 追加艾瑞泽8 PRO 官方模型的灯组名（HeadLamp_* /
        /// TailLamp_* / Trunk_Lamp_*，小写后命中；与艾瑞泽8 的
        /// qiandadeng/weideng 名无交集，双车型互不影响）
        /// v177 追加瑞虎8 PRO 的灯组名（前灯带 / 日行灯 / 雾灯 /
        /// 灯眉；贯穿尾灯带分段 / 尾灯角 / 尾门上饰条 / 扰流板
        /// 刹车灯 / 扰流饰条——按 classification 全表核过，24 个
        /// 灯 prim 全覆盖；与前两款车型的路径无子串交集，离线
        /// 镜像自检三车型互验过）
        private static let headlightTokens = ["qiandadeng_headlight_glass", "qiandadeng_headlight_map_c",
                                              "headlamp_glass", "headlamp_image", "headlamp_picture",
                                              "frontlightband", "frontdrlstrip", "frontfoglamp",
                                              "frontlampbrow"]
        private static let taillightTokens = ["weideng_glass", "weideng_red_plastic",
                                              "weideng_map_c", "weideng_map_fanguangban",
                                              "taillamp_glass", "taillamp_image", "taillamp_picture",
                                              "trunk_lamp_glass", "trunk_lamp_image", "trunk_lamp_picture",
                                              "taillightbarseg", "taillampcorner", "tailtrimstrip",
                                              "tailgatetoptrim", "spoilerbrakelight", "spoilertrim"]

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

        /// 分类键（v176）：艾瑞泽8 用节点自身名（定版口径不动）；
        /// PRO 的网格节点名是匿名编号（_______074 之类）、语义全在
        /// 祖先 Xform 名上（Door_LF_Paint / Wheel_LF_Tire 等），故
        /// 拼祖先链全路径（自身名 → 逐级父节点名，直到 root 为止，
        /// 小写 "/" 拼接）作分类键。rebuildAppearance 的跳过判定与
        /// applyAppearance 分类、setupLampMaterials 的灯 token
        /// 判定共用这一把钥匙——v175 只按自身名判，PRO 的漆面 /
        /// 灯组大面积漏分类（颜色断层、车灯不亮的共同根因）。
        func classificationKey(for node: SCNNode, root: SCNNode) -> String {
            // v177：瑞虎8 PRO 的网格名同样是编号 + 语义后缀、且
            // 材质分类要靠祖先组名（Door_LF / Trunk_Body 等），
            // 与 PRO 一样拼祖先链全路径
            guard modelKind == .arrizo8pro || modelKind == .tiggo8pro
            else { return (node.name ?? "").lowercased() }
            var parts: [String] = []
            var cur: SCNNode? = node
            while let c = cur, c !== root {
                parts.append((c.name ?? "").lowercased())
                cur = c.parent
            }
            return parts.joined(separator: "/")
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
                               diagnostics: ModelDiagnosticCollector? = nil) -> [SCNMaterial] {
            var paintMats: [SCNMaterial] = []
            // v178 玻璃透光补偿（仅 PRO / 虎八）：三车型玻璃材质
            // 参数逐项同口径（applyGlassAppearance），但座舱内饰
            // 不同——艾瑞泽8 是浅色带纹理内饰，PRO / 虎八是深色
            // 平色件；同为 glassTint 0.92 时透过玻璃的内饰亮度差
            // 一截，真机上 PRO / 虎八呈「全黑不透」（Lu v178 反
            // 馈）。v180 起按 Lu 验收标准（透过玻璃能看到内饰）
            // 两条腿一起调：glassTint 往下调 + interiorLift 把
            // 内饰提亮（v178 0.80 → v179 0.65 → v180 定版见下方
            // 赋值处注），让内饰可见度对齐艾瑞泽8 的真机观感。
            // 艾瑞泽8 恒用原 appearance，不受影响
            var effectiveAppearance = appearance
            if modelKind == .arrizo8pro || modelKind == .tiggo8pro {
                // v188 玻璃单面化（glass-verdict.md §3.2 稳妥档）：
                // 这两款的玻璃是闭合实体件，双面渲染正反两层同
                // 材质叠加混合读作死黑；改单面只渲外表面。数值
                // 类参数（tint / lift）一律冻结、只动这一个开关；
                // 法线朝向已离线核过（glass_normals_check.py：
                // 虎八 11 件与车漆基准同号朝外；PRO 9 件朝外、
                // 右侧门玻璃负号源于镜像变换与同门车漆同号、
                // Body_Glass _______055 朝向可疑单独标注）
                effectiveAppearance.glassDoubleSided = false
            }
            if modelKind == .arrizo8pro {
                // v180 定版（Lu 验收标准 = 透过玻璃能看到内饰，
                // 离线渲染迭代定值）：transparency 0.45 + 内饰提亮
                // 1.8 两条腿一起上——0.65 真机纯黑、0.50 单腿在
                // 渲染里刚过线，叠提亮后座椅 / 中控轮廓清楚可读
                //（v180_pro_top_g45_lift / f34 两张离线图为据）。
                // 与虎八分开定值是内饰深浅的物理差异，沿用本补偿
                // 框架（钳制下限已同步放到 0.45）
                effectiveAppearance.glassTint = 0.45
                effectiveAppearance.interiorLift = 1.8
            } else if modelKind == .tiggo8pro {
                // v180 定版（同 Lu 验收标准，离线渲染迭代）：虎八
                // 内饰在 App 里是无贴图的平色 0.07（线性空间近黑），
                // 0.65 / 无提亮时渲染里座椅只剩 faint 轮廓——
                // transparency 0.55 + 内饰提亮 6.0 后俯视里两排
                // 座椅 / 方向盘清楚可读（v180_tiggo_top_t2 为据）
                effectiveAppearance.glassTint = 0.55
                effectiveAppearance.interiorLift = 6.0
            }
            lastEffectiveAppearance = effectiveAppearance
            // v181 诊断记账助手：被跳过的节点也入账（分支 = 跳过
            // 原因，重建后参数 = 几何上现存的导入材质摘要）——
            // 诊断要看的恰恰是「哪些件没被重建碰到」
            func diagSkip(_ node: SCNNode, _ geo: SCNGeometry, _ key: String,
                          _ pristine: [SCNMaterial], _ branch: String) {
                guard let diagnostics else { return }
                diagnostics.add(.init(
                    nodeName: node.name ?? "(无名)",
                    classKey: key,
                    pristineNames: pristine.map { $0.name ?? "(无名)" },
                    branches: geo.materials.map { _ in branch },
                    finalSummary: geo.materials.map {
                        SceneCarView.diagnosticMaterialSummary($0) }))
            }
            for node in geometryNodes(root) {
                guard let geo = node.geometry,
                      let pristine = pristineMats[ObjectIdentifier(geo)] else { continue }
                let ownName = (node.name ?? "").lowercased()
                // v176：PRO 传祖先链全路径作分类键（见 classificationKey）；
                // 艾瑞泽8 时 nodeName == ownName，下方全部判定口径不变
                let nodeName = classificationKey(for: node, root: root)
                if ownName.contains("chepai") {
                    diagSkip(node, geo, nodeName, pristine, "跳过-牌照框(chepai)")
                    continue
                }
                // PRO 牌照（v176）：绑 M_Ext_Plate 的网格归 applyPlateTexturePro
                // 管，与 chepai 同等跳过（节点名是无语义编号，靠 pristine 材质名判）
                if pristine.contains(where: { ($0.name ?? "").lowercased() == "m_ext_plate" }) {
                    diagSkip(node, geo, nodeName, pristine, "跳过-牌照(applyPlateTexturePro 接管)")
                    continue
                }
                // 氛围灯光带（v73）：独立几何 + 专用材质，不走外观重建
                //（光带建于 setupModelState，晚于 capturePristine，本就没有 pristine
                // 副本会被上面的 guard 挡下；这里按名显式跳过做双保险）
                if ownName.hasPrefix("ambientstrip") {
                    diagSkip(node, geo, nodeName, pristine, "跳过-氛围灯光带(自建几何)")
                    continue
                }
                // 发动机舱盖板（v85）：代码自建几何 + 自建材质（setupEngineBay，
                // 建于 setupModelState 的机盖 rig 之后、晚于 capturePristine，
                // 同样没有 pristine 副本会被 guard 挡下，这里按名跳过做双保险）
                if ownName.hasPrefix("enginebay") {
                    diagSkip(node, geo, nodeName, pristine, "跳过-发动机舱盖板(自建几何)")
                    continue
                }
                // ★ 虎八后风挡整片（v180 整链复核查实）：M094_SpoilerTrim
                // 名字叫扰流板饰件、绑的又是 M_Ext_Light，却是后风挡
                // 整片玻璃本体（离线隔离渲染验过：单件即整片曲面；
                // M087_RearGlass 只是它的框 + 雨刮）——它被
                // spoilertrim 尾灯 token 误收进灯组：setupLampMaterials
                // 给它套了灯材质（搬运 pristine 的浅灰漫反射、不透
                // 明），重建又按灯跳过，玻璃参数对它永远无效——这
                // 就是 179 改名修「后玻璃」真机无变化的真因（修到
                // 了框、没修到片）。在此按路径名截住、直接走共享
                // 玻璃口径；setupLampMaterials 侧有同名拦截防它再
                // 被收进灯组。判定挂节点名（在祖先链路径里），不
                // 依赖材质名，导入漂移不影响；此名仅虎八模型有，
                // 艾瑞泽8 / PRO 无此节点、零影响
                if nodeName.contains("m094_spoilertrim") {
                    geo.materials = pristine.map { src in
                        let m = src.copy() as! SCNMaterial
                        SceneCarView.applyGlassAppearance(to: m, appearance: effectiveAppearance)
                        diagnostics?.addGlass(node: node, classKey: nodeName, material: m)
                        return m
                    }
                    if let diagnostics {
                        diagnostics.add(.init(
                            nodeName: node.name ?? "(无名)",
                            classKey: nodeName,
                            pristineNames: pristine.map { $0.name ?? "(无名)" },
                            branches: geo.materials.map { _ in "玻璃(M094 后风挡拦截)" },
                            finalSummary: geo.materials.map {
                                SceneCarView.diagnosticMaterialSummary($0) }))
                    }
                    continue
                }
                // 车灯（v78）：灯几何挂的是自建材质（setupLampMaterials），与光带
                // 同等对待——按 token 跳过，重建永不碰（关灯外观由自建材质的
                // pristine 搬运保证，发光只归 applyLampState）
                if Self.headlightTokens.contains(where: { nodeName.contains($0) }) ||
                    Self.taillightTokens.contains(where: { nodeName.contains($0) }) {
                    diagSkip(node, geo, nodeName, pristine, "跳过-灯组(setupLampMaterials 接管)")
                    continue
                }
                var diagBranches: [String] = []
                let fresh = pristine.map { src -> SCNMaterial in
                    let m = src.copy() as! SCNMaterial
                    var b: String? = nil
                    if SceneCarView.applyAppearance(to: m, nodeName: nodeName,
                                                    paint: paint, appearance: effectiveAppearance,
                                                    branch: &b) {
                        paintMats.append(m)
                    }
                    diagBranches.append(b ?? "未命中-保留原样")
                    // v188 诊断 v3：玻璃材质按分支记录收集（渲染
                    // 矩阵变异的靶向来源，不再过滤猜）
                    if let b, b.hasPrefix("玻璃") {
                        diagnostics?.addGlass(node: node, classKey: nodeName, material: m)
                    }
                    return m
                }
                geo.materials = fresh
                if let diagnostics {
                    diagnostics.add(.init(
                        nodeName: node.name ?? "(无名)",
                        classKey: nodeName,
                        pristineNames: pristine.map { $0.name ?? "(无名)" },
                        branches: diagBranches,
                        finalSummary: fresh.map {
                            SceneCarView.diagnosticMaterialSummary($0) }))
                }
            }
            // 氛围灯光带跟随最新外观/覆盖状态收尾（光带未建时内部 no-op）
            updateAmbientStrips()
            return paintMats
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
                                       kind: CarModelKind,
                                       diagnostics: ModelDiagnosticCollector? = nil) -> SCNNode {
            let pivot = SCNNode()
            for child in carScene.rootNode.childNodes {
                child.removeFromParentNode()
                pivot.addChildNode(child)
            }
            SceneCarView.normalize(pivot)
            let c = Coordinator()
            c.modelKind = kind
            c.capturePristine(pivot)
            c.appliedAppearance = appearance
            c.rebuildAppearance(pivot, paint: paint, appearance: appearance,
                                diagnostics: diagnostics)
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
                // v176：灯 token 按分类键判（PRO = 祖先路径，语义在
                // HeadLamp_Glass 等祖先组名上；艾瑞泽8 = 自身名不变）
                let nodeName = classificationKey(for: node, root: root)
                // 虎八后风挡整片 M094_SpoilerTrim 不是灯（v180 查实，
                // 详见 rebuildAppearance 侧同名拦截）：不收进灯组，
                // 免得 applyLampState 把整片后玻璃当尾灯点亮 / 染色
                if nodeName.contains("m094_spoilertrim") { continue }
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
            guard let v else { return }
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.4
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            setLights(on: v)
            SCNTransaction.commit()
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
        /// + reflectivity 0.45、不透明（即 v86 的 flat 口径）；lightingModel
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
            floor?.reflectivity = 0.45
        }

        /// 车模外观参数（车漆 / 玻璃膜 / 内饰 / 氛围灯 / 轮毂 / 卡钳）变更时整组重建
        func reapplyAppearance(paint: UIColor, appearance: ModelAppearance) {
            guard let pivot = carPivot else { return }
            paintMaterials = rebuildAppearance(pivot, paint: paint, appearance: appearance)
            appliedPaint = paint
            appliedAppearance = appearance
        }

        /// 横向 360° 自动旋转（32 秒一圈，只转 yaw，永远看不到车底）
        func startAutoRotate(_ pivot: SCNNode) {
            let spin = SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 32)
            pivot.runAction(SCNAction.repeatForever(spin), forKey: "spin")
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
            let delay = waited >= 4 ? 0 : 0.9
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
            // rig 按艾瑞泽8 的分件前缀收集（灯组 token、门/窗/天窗/
            // 后备箱/机盖）；状态应用层（applyEffectiveState）对空
            // rig 全部 no-op，不会崩。v175：艾瑞泽8 PRO 走官方
            // 模型的语义分组建 rig（setupModelStatePro），产出
            // 同一套 rig 变量，状态应用层零改动
            guard modelKind == .arrizo8 else {
                if modelKind == .arrizo8pro { setupModelStatePro(carRoot) }
                if modelKind == .tiggo8pro { setupModelStateTiggoPro(carRoot) }
                return
            }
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

        /// 按确切名在子树里找节点（v175，PRO 官方模型用：其节点
        /// 名是语义名、与 USD prim 名一致；含 root 本身，全树
        /// 深度优先，找不到返回 nil）
        private func findNode(_ root: SCNNode, named name: String) -> SCNNode? {
            if root.name == name { return root }
            var found: SCNNode?
            root.enumerateChildNodes { node, stop in
                if node.name == name {
                    found = node
                    stop.pointee = true
                }
            }
            return found
        }

        /// 子树内第一个名字（小写）含 token 的节点（含 root 本身）
        private func firstNode(_ root: SCNNode, nameContains token: String) -> SCNNode? {
            if (root.name ?? "").lowercased().contains(token) { return root }
            var found: SCNNode?
            root.enumerateChildNodes { node, stop in
                if (node.name ?? "").lowercased().contains(token) {
                    found = node
                    stop.pointee = true
                }
            }
            return found
        }

        /// 艾瑞泽8 PRO 官方模型的 rig 建置（v175）：结构与艾瑞泽8
        /// 完全不同——官方模型是语义分组（Door_LF 组原点即铰链
        /// 点、Wheel 组下 Roll 组独立滚动），rig 按组名直接建，
        /// 不走艾瑞泽8 的前缀收集。产出同一套 rig 变量（doorRigs /
        /// mirrorRigs / wheelPivots / sunroof* / trunkPivot），状态
        /// 应用层零改动。引擎盖 / 发动机舱 / 氛围光带是艾瑞泽8
        /// 专属，PRO 不建（保持 nil / 空，应用层 no-op）。
        private func setupModelStatePro(_ carRoot: SCNNode) {
            // 车灯自建材质（与艾瑞泽8 同一步：装在 rig 之前；
            // token 表已含 PRO 灯组名）
            setupLampMaterials(carRoot)

            // —— 四门 pivot（组原点 = 铰链点，见 makeDoorRigPro）——
            doorRigs = ["Door_LF", "Door_RF", "Door_LB", "Door_RB"].map { name in
                makeDoorRigPro(carRoot, doorName: name)
            }

            // —— 后视镜 pivot（前门 pivot 内找 RearviewMirror）——
            mirrorRigs = []
            for (index, left) in [(0, true), (1, false)] {
                guard doorRigs.indices.contains(index),
                      let doorRig = doorRigs[index],
                      let mirrorRig = makeMirrorRigPro(doorPivot: doorRig.pivot, left: left)
                else { continue }
                mirrorRigs.append(mirrorRig)
            }

            // —— 四轮 pivot（Roll 组独立滚动；同级 Caliper 不转，
            // 留在 Wheel 组内）——顺序与 wheelCenters / doorRigs
            // 同口径：左前 / 右前 / 左后 / 右后（0、1 是 playIntro
            // 的前轮转向位）
            wheelPivots = []
            for wheelName in ["Wheel_LF", "Wheel_RF", "Wheel_LB", "Wheel_RB"] {
                guard let wheel = findNode(carRoot, named: wheelName),
                      let roll = firstNode(wheel, nameContains: "roll") else { continue }
                let hinge = wheel.convertPosition(SCNVector3(0, 0, 0), to: carRoot)
                wheelPivots.append(makePivot(parent: carRoot, at: hinge, nodes: [roll]))
            }

            // —— 天窗 pivot（Roof_Sunroof 组；铰链 / 滑程算法同
            // 艾瑞泽8 5a：bbox 中点 x/y、maxZ−0.02，滑程 = 板长
            // ×0.82）。注意：Roof_SkyGlass 是该组内唯一子网格，
            // 必然随 pivot 一起动；固定的 Roof_Glass 后玻璃在
            // 组外、不动 ——
            if let roof = findNode(carRoot, named: "Roof_Sunroof") {
                let geos = geometryNodes(roof)
                if !geos.isEmpty {
                    let bb = unionBBox(geos, in: carRoot)
                    let hinge = SCNVector3((bb.min.x + bb.max.x) / 2,
                                           (bb.min.y + bb.max.y) / 2,
                                           bb.max.z - 0.02)
                    let pivot = makePivot(parent: carRoot, at: hinge, nodes: [roof])
                    sunroofPivot = pivot
                    sunroofHome = pivot.position
                    sunroofSlide = (bb.max.z - bb.min.z) * 0.82
                }
            }

            // —— 后备箱 pivot（Trunk_Body 组；铰链按其 bbox 前
            // 上缘 (0, maxY−0.03, maxZ−0.02)，算法同艾瑞泽8 5b）——
            if let trunk = findNode(carRoot, named: "Trunk_Body") {
                let geos = geometryNodes(trunk)
                if !geos.isEmpty {
                    let bb = unionBBox(geos, in: carRoot)
                    let hinge = SCNVector3(0, bb.max.y - 0.03, bb.max.z - 0.02)
                    trunkPivot = makePivot(parent: carRoot, at: hinge, nodes: [trunk])
                }
            }
        }

        /// PRO 单门 rig：Door_XX 组原点就是铰链点（前门原点在前
        /// 缘），整组保世界变换挂到以组原点（carRoot 空间）为
        /// position 的 pivot 下即可，不需要艾瑞泽8 的 bbox 推
        /// 铰链。开角同口径（左 −55° / 右 +55°，绕 Y）。玻璃 =
        /// 组内 WindowGlass 节点，换挂到门 pivot（标准帧）下
        /// 后按其在 pivot 空间的 bbox 高度算 glassHeight（照
        /// makeDoorRig 算法）；找不到玻璃就 glass = nil，不崩。
        private func makeDoorRigPro(_ carRoot: SCNNode, doorName: String) -> DoorRig? {
            guard let door = findNode(carRoot, named: doorName) else { return nil }
            let left = doorName.contains("_L")   // Door_LF / Door_LB 为左
            let hinge = door.convertPosition(SCNVector3(0, 0, 0), to: carRoot)
            let pivot = makePivot(parent: carRoot, at: hinge, nodes: [door])
            let glass = firstNode(door, nameContains: "windowglass")
            var glassHeight: Float = 0
            var glassHomeY: Float = 0
            if let g = glass {
                // v187 帧修正（pxr 对出货 USDZ 离线实测 + Lu
                // 截图定论）：玻璃原先留在门组里，动画写它的
                // local y——其父帧（根 rotateX −90° 之下的源
                // 帧）+Y 在世界里是 −Z（朝车尾），+Z 才是竖直。
                // 所谓「升降」实际是把整块玻璃沿车纵向横滑约
                // 0.45 m 出框（四门同病，父帧 +Y 世界向均为
                // (0,0,−1)）；v177 的「方向反了」翻符号只是把
                // 横滑从朝车头改成朝车尾，轴一直是错的。改法
                // 对齐艾瑞泽8 makeDoorRig：玻璃保世界变换换挂
                // 到门 pivot（标准帧）下（与 makePivot 内部同
                // 一套 convertTransform 手续），local y 即竖
                // 直，升降回归纯平移；glassHeight 恢复正值，
                // v177 的取负一并撤销。玻璃分类靠祖先路径含
                // "glass"（WindowGlass 段仍在）与材质名双路，
                // 换挂不影响分类
                if let oldParent = g.parent {
                    let t = pivot.convertTransform(g.transform, from: oldParent)
                    g.removeFromParentNode()
                    pivot.addChildNode(g)
                    g.transform = t
                }
                let gb = unionBBox(geometryNodes(g), in: pivot)
                // v188 沉降标定（Lu 187 真机：方向对、没降到底）：
                // 「打开」终点比例只有 0.78（演示与真实车况映射
                // 共用，v66 定版），而本车玻璃藏入门内仅占跨度
                // 9–13%（离线实测出货 USDZ：腰线 LF/RF 1.068、
                // LB/RB 1.080；顶边没入腰线下 15mm 的需求行程
                // 前 0.354 / 后 0.345 m），0.78 × 跨度（0.391 /
                // 0.362）只到 0.305 / 0.282，终点顶边还高出腰
                // 线 34 / 48 mm——这就是没降到底的全量。艾瑞泽8
                // 藏入 51%、0.78 × 跨度有 144mm 余量，故同公式
                // 在它身上成立、PRO 不成立。glassHeight 是
                // 「比例→行程」的换算系数（DoorRig 字段定义），
                // 按本车标定 ×1.25：前 0.489 / 后 0.453，终点
                // 顶边没入腰线下 41 / 23 mm；ratio=1 底边距门
                // 底仍余 230 / 283 mm，不穿门底（v188 审计
                // audit_drop3 逐门验算）。艾瑞泽8 rig 不动
                glassHeight = (gb.max.y - gb.min.y) * 1.25
                glassHomeY = g.position.y
            }
            return DoorRig(pivot: pivot,
                           openAngle: (left ? Float(-55) : Float(55)) * .pi / 180,
                           glass: glass,
                           glassHomeY: glassHomeY,
                           glassHeight: glassHeight)
        }

        /// PRO 后视镜 rig：前门 pivot 内的 RearviewMirror 节点，
        /// 照 makeMirrorRig 的铰链算法（其几何并集 bbox 的内侧
        /// 下缘前点）建子 pivot，随门联动；折叠角左 +65° /
        /// 右 −65°（艾瑞泽8 标准帧口径）。
        /// v178 轴修正（真因，离线复刻实证）：v175–v177 的子
        /// pivot 挂在镜子自己的父节点 Door_XX_External 下——
        /// 那是官方 GLB 的门组局部帧（Z-up 源帧），它的本地
        /// Y 在车空间里是纵向轴，绕它转是「翻卷」不是「折
        /// 叠」：离线按 v177 构造复刻，左镜被卷进车门内、右
        /// 镜被甩出车外半米——真机两版翻符号都治不好正是轴
        /// 歪的指纹（同 v75 给艾瑞泽8 镜 pivot 纠轴的教训）。
        /// 改挂门 pivot（标准帧，与艾瑞泽8 的 makeMirrorRig
        /// 同构），铰链在门 pivot 空间求；符号随之回到标准
        /// 口径（左 +65° / 右 −65°，离线渲染验证两镜均向后
        /// 折平贴门、高度不变）
        private func makeMirrorRigPro(doorPivot: SCNNode, left: Bool) -> MirrorRig? {
            guard let mirror = firstNode(doorPivot, nameContains: "rearviewmirror")
            else { return nil }
            let geos = geometryNodes(mirror)
            guard !geos.isEmpty else { return nil }
            let bb = unionBBox(geos, in: doorPivot)
            let hinge = SCNVector3(left ? bb.min.x : bb.max.x,
                                   bb.min.y,
                                   bb.max.z - 0.05)
            let pivot = makePivot(parent: doorPivot, at: hinge, nodes: [mirror])
            return MirrorRig(pivot: pivot,
                             foldedAngle: (left ? Float(65) : Float(-65)) * .pi / 180)
        }

        /// 瑞虎8 PRO 语义 rig（v177）：USDZ 的分组与艾瑞泽8 PRO
        /// 同构（Door_LF·RF·LB·RB / Wheel_* + Roll_*_Group /
        /// Trunk_Body / Roof_Sunroof），且转换时各组原点已落在
        /// 铰链 / 轮心位（pxr 回读验过），故门 / 尾门 / 天窗都
        /// 走「组原点即铰链」的建法（PRO 的尾门 / 天窗是官方
        /// GLB 分组、原点不在铰链位，才用 bbox 公式——虎八不
        /// 套那个公式）。与 PRO 的结构差异只有三处：① 门玻璃
        /// 是门组内的独立网格件（名含 doorglass），不是
        /// WindowGlass 子组；② 后视镜没有 RearviewMirror 总成
        /// 组，由 MirrorLens + MirrorBase 两件拼 rig（v178：
        /// 镜壳已从混合件拆出为 MirrorHousing，折叠集改
        /// 为镜头两件、子 pivot 改挂门 pivot 标准帧、符号
        /// 回标准口径，详见 makeMirrorRigTiggoPro）；③ 车轮
        /// 无独立卡钳件（轮胎 / 轮毂 / 饰圈全在 Roll 组内，
        /// 随滚）。玻璃升降 v187 起与 PRO 同修：换挂门 pivot
        /// 标准帧（此前同为根 rotateX 烘焙的源帧 local y 横
        /// 滑，见 makeDoorRigPro 的 v187 注）。引擎盖 /
        /// 发动机舱 / 氛围光带是艾瑞泽8 专属，不建
        private func setupModelStateTiggoPro(_ carRoot: SCNNode) {
            // 车灯自建材质（同 PRO：装在 rig 之前；token 表已
            // 含虎八灯组名）
            setupLampMaterials(carRoot)

            // —— 四门 pivot（组原点 = 铰链点）——
            doorRigs = ["Door_LF", "Door_RF", "Door_LB", "Door_RB"].map { name in
                makeDoorRigTiggoPro(carRoot, doorName: name)
            }

            // —— 后视镜 pivot（前门 pivot 内拼 MirrorLens +
            // MirrorHousing 镜头两件，v178）——
            mirrorRigs = []
            for (index, left) in [(0, true), (1, false)] {
                guard doorRigs.indices.contains(index),
                      let doorRig = doorRigs[index],
                      let mirrorRig = makeMirrorRigTiggoPro(doorPivot: doorRig.pivot, left: left)
                else { continue }
                mirrorRigs.append(mirrorRig)
            }

            // —— 四轮 pivot（Roll 组独立滚动，口径同 PRO）——
            wheelPivots = []
            for wheelName in ["Wheel_LF", "Wheel_RF", "Wheel_LB", "Wheel_RB"] {
                guard let wheel = findNode(carRoot, named: wheelName),
                      let roll = firstNode(wheel, nameContains: "roll") else { continue }
                let hinge = wheel.convertPosition(SCNVector3(0, 0, 0), to: carRoot)
                wheelPivots.append(makePivot(parent: carRoot, at: hinge, nodes: [roll]))
            }

            // —— 天窗 pivot（Roof_Sunroof 组原点 = 面板后缘铰链，
            // 转换时已定；滑程 = 板长 ×0.82，同 PRO 口径）——
            if let roof = findNode(carRoot, named: "Roof_Sunroof") {
                let geos = geometryNodes(roof)
                if !geos.isEmpty {
                    let bb = unionBBox(geos, in: carRoot)
                    let hinge = roof.convertPosition(SCNVector3(0, 0, 0), to: carRoot)
                    let pivot = makePivot(parent: carRoot, at: hinge, nodes: [roof])
                    sunroofPivot = pivot
                    sunroofHome = pivot.position
                    sunroofSlide = (bb.max.z - bb.min.z) * 0.82
                }
            }

            // —— 尾门 pivot（Trunk_Body 组原点 = 尾门前上缘铰链，
            // 转换时已定）——
            if let trunk = findNode(carRoot, named: "Trunk_Body") {
                let hinge = trunk.convertPosition(SCNVector3(0, 0, 0), to: carRoot)
                trunkPivot = makePivot(parent: carRoot, at: hinge, nodes: [trunk])
            }
        }

        /// 虎八单门 rig：与 makeDoorRigPro 同构（组原点即铰链、
        /// 开角左 −55° / 右 +55°），差异只在玻璃：虎八的门玻璃
        /// 是门组内的独立网格（名含 doorglass）。玻璃同样换挂
        /// 门 pivot 标准帧（v187 帧修正，pxr 实测虎八四门玻璃
        /// 父帧 +Y 在世界里同为 (0,0,−1)——与 PRO 同一轴错，
        /// 修法一致，见 makeDoorRigPro 的 v187 注）
        private func makeDoorRigTiggoPro(_ carRoot: SCNNode, doorName: String) -> DoorRig? {
            guard let door = findNode(carRoot, named: doorName) else { return nil }
            let left = doorName.contains("_L")
            let hinge = door.convertPosition(SCNVector3(0, 0, 0), to: carRoot)
            let pivot = makePivot(parent: carRoot, at: hinge, nodes: [door])
            let glass = firstNode(door, nameContains: "doorglass")
            var glassHeight: Float = 0
            var glassHomeY: Float = 0
            if let g = glass {
                if let oldParent = g.parent {
                    let t = pivot.convertTransform(g.transform, from: oldParent)
                    g.removeFromParentNode()
                    pivot.addChildNode(g)
                    g.transform = t
                }
                let gb = unionBBox(geometryNodes(g), in: pivot)
                // v188 沉降标定（同 makeDoorRigPro 的 PRO 标定，
                // 虎八离线实测出货 USDZ：前门腰线 1.167 = 腰线
                // 饰条上沿、藏入 27%，需求行程 0.377 ≤ 现行
                // 0.78 × 0.499 = 0.389 本已够；后门腰线 1.19 =
                // 门皮上沿、藏入 16%，需求 0.360 > 现行
                // 0.78 × 0.409 = 0.319，终点顶边高出腰线约
                // 26 mm——后门同病）：glassHeight 统一标定
                // ×1.15（前 0.574 / 后 0.470，终点顶边没入腰
                // 线下 86 / 22 mm；ratio=1 底边距门底余
                // 207 / 397 mm，v188 审计 audit_drop3 验算）
                glassHeight = (gb.max.y - gb.min.y) * 1.15
                glassHomeY = g.position.y
            }
            return DoorRig(pivot: pivot,
                           openAngle: (left ? Float(-55) : Float(55)) * .pi / 180,
                           glass: glass,
                           glassHomeY: glassHomeY,
                           glassHeight: glassHeight)
        }

        /// 虎八后视镜 rig（v178 重做）：折叠集 = 镜头两件——
        /// 镜面（MirrorLens）+ 镜壳（MirrorHousing）。镜壳
        /// 原是混合件 DoorExteriorTrim 里与把手 / 下饰条同
        /// 网格的一块，v177 只折镜面 + 镜座、镜壳留原地，
        /// 真机呈「黑环外露」（Lu 反馈）；v178 转换管线按
        /// loose parts 把镜壳分量（LF 212 面 / RF 210 面，
        /// 空间独立）拆成独立 prim M070_MirrorHousingLF /
        /// M110_MirrorHousingRF，与镜面同挂一个子 pivot 整
        /// 体折。镜座（MirrorBase，951 面）不随折：它是含
        /// A 柱角窗三角板的固定安装结构（实车折叠也只有镜
        /// 头转、安装座不动）；离线试过三件同折——并集 bbox
        /// 的前铰链点离镜头太远，65° 摆幅把镜头整颗甩进车
        /// 门里（渲染实证），故折叠集只取镜头两件，铰链按
        /// 两件并集 bbox 求（镜头内侧根部）。
        /// 子 pivot 挂门 pivot（标准帧）而非门组节点——同
        /// makeMirrorRigPro 的 v178 轴修正：门组是 Z-up 源
        /// 帧，绕其本地 Y 是翻卷不是折叠。折叠角标准口径
        /// 左 +65° / 右 −65°（离线渲染验证：镜头整体向后折
        /// 平贴门、无黑环、高度不变）
        private func makeMirrorRigTiggoPro(doorPivot: SCNNode, left: Bool) -> MirrorRig? {
            // v179：折叠集加镜框（MirrorFrame）——镜座网格里与
            // 镜面同心的 5 层框环分量（LF/RF 各 ~257 面）原被当作
            // 固定镜座留在原位，折叠后在 A 柱旁形成空黑框（Lu
            // 实报）；v179 模型侧已把它们从 MirrorBase 拆成独立
            // prim M072_MirrorFrameLF / M111_MirrorFrameRF 并入
            // 折叠集。框环 bbox 落在镜头两件并集之内，铰链点不变
            let allParts = geometryNodes(doorPivot).filter {
                let n = ($0.name ?? "").lowercased()
                return n.contains("mirrorlens") || n.contains("mirrorhousing") || n.contains("mirrorframe")
            }
            guard !allParts.isEmpty else { return nil }
            // 铰链仍只按镜面 + 镜壳两件的并集求（v178 实证口径）：
            // 镜框 bbox 比镜壳更靠内 / 更低，全集求铰链会把转轴
            // 拽偏、改变已验证的折叠落点；镜框只随转、不参与求铰链
            let hingeParts = allParts.filter {
                let n = ($0.name ?? "").lowercased()
                return n.contains("mirrorlens") || n.contains("mirrorhousing")
            }
            let parts = allParts
            let bb = unionBBox(hingeParts.isEmpty ? parts : hingeParts, in: doorPivot)
            let hinge = SCNVector3(left ? bb.min.x : bb.max.x,
                                   bb.min.y,
                                   bb.max.z - 0.05)
            let pivot = makePivot(parent: doorPivot, at: hinge, nodes: parts)
            return MirrorRig(pivot: pivot,
                             foldedAngle: (left ? Float(65) : Float(-65)) * .pi / 180)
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
            guard let raw = lastRawState else { return }
            let s = demoOverride ?? raw
            guard s != lastEffectiveState else { return }
            let first = lastEffectiveState == nil
            let prev = lastEffectiveState
            lastEffectiveState = s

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
        while true {
            renderLock.lock()
            guard let p = renderQueued else {
                renderBusy = false
                renderLock.unlock()
                return
            }
            renderQueued = nil
            renderLock.unlock()
            renderAndSave(modelURL: p.modelURL, paint: p.paint, plate: p.plate,
                          appearance: p.appearance, lightCount: p.lightCount,
                          yawDeg: p.yawDeg, pitchDeg: p.pitchDeg, state: p.state)
        }
    }

    /// 建场：返回场景、相机节点与车身世界包围盒（取景适配用）。
    /// state = 最新一份真实车况打包（CarModelState.real），建场时
    /// 已按它落好门/窗/天窗/后备箱/后视镜/车灯的骨架状态
    static func buildScene(modelURL: URL, paint: UIColor, plate: String,
                           appearance: ModelAppearance, lightCount: Int,
                           state: CarModelState,
                           diagnostics: ModelDiagnosticCollector? = nil)
        -> (scene: SCNScene, cam: SCNNode, bounds: (min: SCNVector3, max: SCNVector3))? {
        guard let carScene = try? SCNScene(url: modelURL, options: nil) else { return nil }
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
            kind: kind, diagnostics: diagnostics)
        // v142 低趴：与首页 applyModelScale 同口径的 stance 非均匀缩放
        // （在 normalize 均匀系数之上叠 Y×0.93 / Z×1.04、X 不动）；
        // userScale 与 lift 是首页专属，不进组件渲染——v 取均匀系数本身
        // v153：stance 是艾瑞泽8 的实测姿态修正（v157 起恒叠加）
        let base = pivot.scale.x
        if kind == .arrizo8 {
            pivot.scale = SCNVector3(base, base * 0.93, base * 1.04)
        }
        // 牌照：艾瑞泽8 走图集逻辑；PRO 走单纹理整图替换（v176，
        // applyPlateTexturePro）。rig 落位已在 prepareWidgetPivot
        // → setupModelState 内按 kind 分流完成，PRO 走
        // setupModelStatePro 等价路径；stance 低趴同为艾瑞泽8
        // 实测修正，PRO 不套用
        if kind == .arrizo8 {
            _ = SceneCarView.applyPlateTexture(to: pivot, text: plate)
        } else if kind == .arrizo8pro {
            _ = SceneCarView.applyPlateTexturePro(to: pivot, text: plate)
        }
        scene.rootNode.addChildNode(pivot)
        let cam = SCNNode()
        cam.camera = SCNCamera()
        cam.camera?.fieldOfView = 38
        cam.camera?.zFar = 100
        // v180 画质：与首页相机同口径的 HDR / 曝光 / 保守 bloom
        // v181：曝光自适应限幅与 bloom 阈值同首页（见 makeUIView 注）
        cam.camera?.wantsHDR = true
        cam.camera?.wantsExposureAdaptation = true
        cam.camera?.minimumExposure = -0.5
        cam.camera?.maximumExposure = 0.3
        cam.camera?.bloomThreshold = 1.25
        cam.camera?.bloomIntensity = 0.30
        cam.camera?.bloomBlurRadius = 8.0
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
            if let geo = node.geometry {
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
        let tanV = tan(Float(19 * Double.pi / 180))
        let tanH = tanV * Float(canvasSize.width / canvasSize.height)
        var d: Float = 2.0
        for x in [bounds.min.x, bounds.max.x] {
            for y in [bounds.min.y, bounds.max.y] {
                for z in [bounds.min.z, bounds.max.z] {
                    let o = SCNVector3(x - c.x, y - c.y, z - c.z)
                    let t = dot(o, f)
                    d = max(d, abs(dot(o, r)) / tanH - t,
                            abs(dot(o, upv)) / tanV - t)
                }
            }
        }
        d *= 1.06
        return (SCNVector3(c.x + u.x * d, c.y + u.y * d, c.z + u.z * d), c)
    }

    /// 出图：建场 → 适配取景落相机 → 离屏渲染（先预热一帧丢弃再
    /// 正式截，v138 稳态口径：冷截首帧环境/纹理未就绪会更暗）
    static func renderImage(modelURL: URL, paint: UIColor, plate: String,
                            appearance: ModelAppearance, lightCount: Int,
                            yawDeg: Double, pitchDeg: Double,
                            state: CarModelState) -> UIImage? {
        guard let built = buildScene(modelURL: modelURL, paint: paint,
                                     plate: plate, appearance: appearance,
                                     lightCount: lightCount,
                                     state: state) else { return nil }
        let wc = fittedCamera(yawDeg: yawDeg, pitchDeg: pitchDeg, bounds: built.bounds)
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

    /// 出图并写进 App Group + 重载组件时间线；返回成品图（设置页
    /// 姿态卡松手后直接展示这张图，与组件上的是同一张）
    @discardableResult
    static func renderAndSave(modelURL: URL, paint: UIColor, plate: String,
                              appearance: ModelAppearance, lightCount: Int,
                              yawDeg: Double, pitchDeg: Double,
                              state: CarModelState) -> UIImage? {
        guard let img = renderImage(modelURL: modelURL, paint: paint,
                                    plate: plate, appearance: appearance,
                                    lightCount: lightCount,
                                    yawDeg: yawDeg, pitchDeg: pitchDeg,
                                    state: state)
        else { return nil }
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
        return img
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
        if let built = WidgetCarRender.buildScene(
            modelURL: modelURL, paint: paint, plate: plate,
            appearance: appearance, lightCount: lightCount, state: state) {
            view.scene = built.scene
            context.coordinator.camNode = built.cam
            context.coordinator.bounds = built.bounds
        }
        applyCamera(context.coordinator)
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

// MARK: - 车模诊断导出（v181）

/// 诊断加载失败（模型文件损坏 / SceneKit 拒绝加载时抛出，
/// ModelDiagnostics 捕获后把失败原因记进 txt、不中断其余车型）
struct ModelDiagnosticLoadError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension CarShowcase {
    /// 单个已下载车模的诊断文本：离屏加载模型文件，走与首页
    /// 完全相同的管线（normalize → capturePristine →
    /// rebuildAppearance；车型按文件名判定、外观用当前用户
    /// 设置），把 Coordinator 记账的逐节点结果拼成文本。
    /// 在后台队列调用（SCNScene 加载与材质重建都不碰 UI）。
    static func diagnosticReport(kind: CarModelKind, fileURL: URL,
                                 paint: UIColor,
                                 appearance: ModelAppearance) throws -> String {
        guard let carScene = try? SCNScene(url: fileURL, options: nil) else {
            throw ModelDiagnosticLoadError(message: "SceneKit 无法加载模型文件 \(fileURL.lastPathComponent)")
        }
        let pivot = SCNNode()
        for child in carScene.rootNode.childNodes {
            child.removeFromParentNode()
            pivot.addChildNode(child)
        }
        SceneCarView.normalize(pivot)
        let c = SceneCarView.Coordinator()
        c.modelKind = kind
        c.capturePristine(pivot)
        c.appliedAppearance = appearance
        let collector = ModelDiagnosticCollector()
        c.rebuildAppearance(pivot, paint: paint, appearance: appearance,
                            diagnostics: collector)
        let eff = c.lastEffectiveAppearance ?? appearance
        let fileBytes = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber
        var lines: [String] = []
        lines.append("")
        lines.append("============================================================")
        lines.append("模型：\(kind.displayName)（kind=\(kind.rawValue)）")
        lines.append("文件：\(fileURL.lastPathComponent) · \(fileBytes?.intValue ?? -1) 字节（期望 \(kind.expectedBytes) 字节）")
        lines.append(String(format: "本次重建 effective：glassTint=%.3f · interiorLift=%.2f · glassDoubleSided=%@（v188：PRO/虎八单面、艾瑞泽双面）",
                            eff.glassTint, eff.interiorLift,
                            eff.glassDoubleSided ? "双面" : "单面"))
        lines.append("几何节点数：\(collector.entries.count)")
        lines.append("------------------------------------------------------------")
        for (i, e) in collector.entries.enumerated() {
            lines.append(String(format: "[%03d] 节点名（导入后）: %@", i + 1, e.nodeName))
            lines.append("    分类键: \(e.classKey)")
            lines.append("    原始材质: \(e.pristineNames.joined(separator: ", "))")
            for (j, summary) in e.finalSummary.enumerated() {
                let branch = j < e.branches.count ? e.branches[j] : "?"
                lines.append("    材质[\(j)] 分支: \(branch)")
                lines.append("            重建后: \(summary)")
            }
        }
        lines.append("（注：分支为「跳过-灯组」的节点，首页最终由 setupLampMaterials 以原始材质副本新建灯材质、参数照原始抄；上表「重建后」为外观重建阶段结束时的材质，关灯外观与原始材质一致。）")
        return lines.joined(separator: "\n")
    }

    /// 渲染矩阵诊断 v3（v188；v182 建、glass-verdict.md 复盘后重构）：
    /// v182 的 B 臂已独立排除相机后期；C/D/E 三臂复盘判定为
    /// **靶向脱靶**——旧收集器靠「transparency<0.99 ∧ PBR」过滤
    /// 猜集合，在 buildScene 路径里没落到给玻璃着色的材质上，
    /// 三臂零效应、C/D 结论降级为未证。v3 两处根本改动：
    ///   1. 变异对象改由 Coordinator 在 rebuildAppearance 时按
    ///      分支记录收集（ModelDiagnosticCollector.glassMaterials
    ///      / glassNodes，分支名以「玻璃」开头、含 M094 拦截），
    ///      并把集合清单（节点键 / 变异前 transparency /
    ///      doubleSided）写进导出 txt 自证落点（见 note）。
    ///   2. 变体精简为决定性的三臂：
    ///      A 原样复刻（基线，保留）
    ///      F 玻璃换教材式最小材质（diffuse 近黑、transparency
    ///        0.5、PBR、无 reflective 无高光参数、单面）——F 透
    ///        则病在现行玻璃材质构造，F 不透则病在几何/合成
    ///      G 隐藏全部玻璃几何——直接看清每块玻璃背后是内饰、
    ///        背衬还是空腔，与 F 互为对照
    /// 每变体两角度：top（俯视）与 rear（后 3/4）。艾瑞泽8 只出
    /// A 作对照基线。建场仍走 WidgetCarRender.buildScene（与组
    /// 件车图同一份代码），首页活场景不因此改动。
    /// 在后台队列调用；返回 (图列表, txt 附注)。
    static func diagnosticRenderMatrix(kind: CarModelKind, fileURL: URL,
                                       paint: UIColor,
                                       appearance: ModelAppearance)
        -> (shots: [(name: String, image: UIImage)], note: String) {
        let closedState = CarModelState(
            doors: [false, false, false, false],
            windows: [0, 0, 0, 0], sunroof: 0, trunkOpen: false,
            lightsOn: false, mirrorsFolded: false)
        let collector = ModelDiagnosticCollector()
        guard let built = WidgetCarRender.buildScene(
            modelURL: fileURL, paint: paint, plate: "",
            appearance: appearance, lightCount: 3,
            state: closedState, diagnostics: collector) else {
            return ([], "渲染矩阵 v3（\(kind.displayName)）：建场失败，无图。")
        }
        let scene = built.scene
        // 背景换首页深底口径（buildScene 默认白底会冲淡玻璃对照）
        scene.background.contents = UIColor(red: 0.137, green: 0.137,
                                            blue: 0.153, alpha: 1)
        let glassMats = collector.glassMaterials
        let glassNodes = collector.glassNodes
        var noteLines: [String] = []
        noteLines.append("渲染矩阵 v3（\(kind.displayName)）：变异对象 = "
            + "rebuildAppearance 按分支记录收集的玻璃材质 "
            + "\(glassMats.count) 个 / 玻璃节点 \(glassNodes.count) 个")
        for (i, g) in glassMats.enumerated() {
            noteLines.append(String(
                format: "  收集[%02d] %@ · 变异前 transparency=%.3f · %@",
                i + 1, g.nodeName, g.material.transparency,
                g.material.isDoubleSided ? "双面" : "单面"))
        }
        noteLines.append("  变体：A 原样；F 玻璃换教材式最小材质"
            + "（diffuse 近黑 + transparency 0.5 + PBR、无 reflective、单面）；"
            + "G 隐藏全部玻璃几何。角度 top=俯视、rear=后 3/4。")
        let cam = built.cam
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = scene
        renderer.pointOfView = cam
        let size = CGSize(width: 640, height: 640)
        func snap() -> UIImage? {
            _ = renderer.snapshot(atTime: 0, with: size,
                                  antialiasingMode: .multisampling4X)
            return renderer.snapshot(atTime: CACurrentMediaTime(),
                                     with: size,
                                     antialiasingMode: .multisampling4X)
        }
        let angles: [(String, SCNVector3, SCNVector3, SCNVector3)] = [
            ("top", SCNVector3(1.2, 8.6, 1.6), SCNVector3(0, 0, 0),
             SCNVector3(0, 0, 1)),
            ("rear", SCNVector3(4.0, 2.4, -6.0), SCNVector3(0, 0.55, 0),
             SCNVector3(0, 1, 0)),
        ]
        // F 臂换材质的槽位表（按收集到的材质对象身份定位）
        let matIDs = Set(glassMats.map { ObjectIdentifier($0.material) })
        var slots: [(geo: SCNGeometry, idx: Int, orig: SCNMaterial)] = []
        for node in glassNodes {
            guard let geo = node.geometry else { continue }
            for (idx, m) in geo.materials.enumerated()
            where matIDs.contains(ObjectIdentifier(m)) {
                slots.append((geo, idx, m))
            }
        }
        if glassMats.isEmpty {
            noteLines.append("  ⚠ 玻璃收集为空——变异无对象，本车型仅出 A 基线图")
        } else if slots.count != glassMats.count {
            noteLines.append("  ⚠ 槽位定位 \(slots.count) 个 ≠ 收集材质 "
                + "\(glassMats.count) 个，F 臂覆盖以槽位为准")
        }
        let fMat = SCNMaterial()
        fMat.lightingModel = .physicallyBased
        fMat.diffuse.contents = UIColor(red: 0.03, green: 0.04,
                                        blue: 0.05, alpha: 1)
        fMat.transparency = 0.5
        fMat.transparencyMode = .aOne
        fMat.isDoubleSided = false
        let variants: [String] = (kind == .arrizo8 || glassMats.isEmpty)
            ? ["A"] : ["A", "F", "G"]
        var out: [(name: String, image: UIImage)] = []
        for v in variants {
            switch v {
            case "F":
                for (geo, idx, _) in slots {
                    var ms = geo.materials
                    ms[idx] = fMat
                    geo.materials = ms
                }
            case "G":
                for node in glassNodes { node.isHidden = true }
            default:
                break
            }
            for (angleName, pos, target, up) in angles {
                SceneCarView.Coordinator.setCamera(cam, position: pos,
                                                   target: target, up: up)
                if let img = snap() {
                    out.append(("diag-\(kind.rawValue)-\(v)-\(angleName)", img))
                }
            }
            // 还原基线，变体间互不污染
            switch v {
            case "F":
                for (geo, idx, orig) in slots {
                    var ms = geo.materials
                    ms[idx] = orig
                    geo.materials = ms
                }
            case "G":
                for node in glassNodes { node.isHidden = false }
            default:
                break
            }
        }
        return (out, noteLines.joined(separator: "\n"))
    }
}
