import SwiftUI
import SceneKit
import WidgetKit

/// 车辆展示区（首页中央，约屏幕 38% 高）。
///
/// 真实 3D 路线：若 bundle 内存在艾瑞泽 8 模型文件（arrizo8.usdz/.obj/.stl/.scn，
/// 放 CheryCar/Models/ 或资源根目录），用 SceneKit 呈现——真实光照/材质、
/// 缓慢自转（交互暂停、3 秒后恢复）、拖动 360°、捏合缩放、单击切换俯视图
/// （俯视时四角叠加真实胎压标签）、双指双击进入演示模式（v71 隐藏入口）。
///
/// 现状（本版）：三路公开来源均需账号登录才能下载模型（Sketchfab 401 /
/// Cults 需登录 / GitHub 无模型文件），模型未取得 → 回退现有羽化银车图占位，
/// 点图可展开四轮胎压面板（真实数据）。模型文件到位后放入包内即自动启用 3D。
struct CarShowcase: View {
    /// 俯视模式变化回调：首页据此在「图标行+信息行」与「车控面板」间原地切换（不跳页）
    var onTopModeChange: ((Bool) -> Void)? = nil
    /// 首页是否在最前（v50）：被子页盖住时暂停 3D 渲染，常驻不重建但不白烧 GPU
    var isActive: Bool = true
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.white.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    /// 展厅主题（v82）：设置页四档单选，舞台由 Coordinator.applyStage 按档重建
    @AppStorage("app.stageTheme") private var stageTheme = StageTheme.seamless.rawValue
    @AppStorage("app.paintChoice") private var paintChoice = PaintChoice.silver.rawValue
    @AppStorage("app.plateNumber") private var plateSetting = ""
    /// 默认模型大小系数（设置页可调，0.85–1.25；乘在 normalize 归一化缩放之上）
    @AppStorage("app.modelScale") private var modelScale = 1.0
    // 车模外观参数（v70 车模设置页）：与车漆同路——任一变化，SceneCarView 整组重跑材质处理
    @AppStorage("app.interiorTint") private var interiorTint = InteriorTint.original.rawValue
    @AppStorage("app.ambientColor") private var ambientColor = AmbientColor.off.rawValue
    @AppStorage("app.glassTint") private var glassTint = 0.92
    @AppStorage("app.rimColor") private var rimColor = RimColor.silver.rawValue
    @AppStorage("app.caliperColor") private var caliperColor = CaliperColor.original.rawValue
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

    /// 车模外观参数组（传给 SceneCarView；Equatable 供 updateUIView 按值检测变化）
    private var appearance: ModelAppearance {
        ModelAppearance(
            glassTint: glassTint,
            interior: InteriorTint(rawValue: interiorTint) ?? .original,
            ambient: AmbientColor(rawValue: ambientColor) ?? .off,
            rim: RimColor(rawValue: rimColor) ?? .silver,
            caliper: CaliperColor(rawValue: caliperColor) ?? .original)
    }

    @EnvironmentObject private var store: AppStore
    @State private var topView = false
    @State private var showTires = false

    /// 模型车牌：用户在「我的」自设优先，留空用账号车牌
    private var effectivePlate: String {
        plateSetting.isEmpty ? (store.session?.plate ?? "苏U·5WX81") : plateSetting
    }

    /// 模型状态快照（v66）：全部来自真实 condition，只驱动展示层动画——
    /// 车门/车窗/天窗/后备箱的开合与车灯亮灭都跟随车辆实际上报状态。
    /// v71 起另有首页演示模式（双指双击进入）：HomeView 把手动值打包成 demoState 下发，
    /// Coordinator 合并层里非 nil 即全量覆盖，nil 即回到这里的真实状态。
    /// 键与语义与 DetailView/Theme 现行口径一致（doorText / windowStateText / sunroofText）。
    private var modelState: CarModelState {
        func door(_ k: String) -> Bool { store.condStr(k) == "1" }
        func win(_ k: String) -> Float {
            switch store.condStr(k) {
            case "1": return 0.26   // 通风：下滑玻璃高 × 0.26
            case "3": return 0.78   // 打开：下滑玻璃高 × 0.78
            default: return 0       // "2" 关闭、"5"/"6" 运动中按关、缺失按关
            }
        }
        let sr: Int
        switch store.condStr("sunroofOperateState") {
        case "1", "8": sr = 1       // 翘起
        case "6": sr = 2            // 打开（后滑）
        default: sr = 0             // "2" 关闭 / 缺失按关
        }
        return CarModelState(
            doors: [door("frontLeftDoor"), door("frontRightDoor"),
                    door("backLeftDoor"), door("backRightDoor")],
            windows: [win("frontLeftWindowState"), win("frontRightWindowState"),
                      win("backLeftWindowState"), win("backRightWindowState")],
            sunroof: sr,
            trunkOpen: store.condStr("trunkDoor") == "1",
            hoodOpen: false,   // 引擎盖无状态上报（v80），真实快照恒关
            lightsOn: store.condStr("doorLock") == "1",
            // 后视镜「跟随车锁」：上锁（doorLock=0）折叠、解锁展开（真车锁车自动折叠）
            mirrorsFolded: store.condStr("doorLock") == "0")
    }

    var body: some View {
        ZStack {
            if let url = Self.modelURL {
                SceneCarView(modelURL: url, bg: BgPalette.uiColor(choice: bgChoice, customHex: bgCustomHex),
                             paint: (PaintChoice(rawValue: paintChoice) ?? .silver).uiColor,
                             plate: effectivePlate, isActive: isActive, modelScale: modelScale,
                             appearance: appearance,
                             stageTheme: StageTheme(rawValue: stageTheme) ?? .seamless,
                             demoState: demoState,
                             demoLights: demoLights,
                             onTwoFingerDoubleTap: onEnterDemo,
                             modelState: modelState) { top in
                    topView = top
                    showTires = top
                    onTopModeChange?(top)
                }
                if topView {
                    tireCorners
                }
            } else {
                Image("HeroCar")
                    .resizable()
                    .scaledToFit()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.3)) { showTires.toggle() }
                    }
                if showTires {
                    VStack {
                        Spacer()
                        tireGrid
                            .padding(.horizontal, 8)
                            .padding(.bottom, 2)
                    }
                    .transition(.opacity)
                }
            }
        }
    }

    // MARK: - 模型探测（bundle 内任意 arrizo8 模型文件）

    static var modelURL: URL? {
        for ext in ["usdz", "obj", "stl", "scn"] {
            guard let urls = Bundle.main.urls(forResourcesWithExtension: ext, subdirectory: nil)
            else { continue }
            if let hit = urls.first(where: { $0.lastPathComponent.lowercased().contains("arrizo") }) {
                return hit
            }
            if let first = urls.first { return first }
        }
        return nil
    }

    // MARK: - 胎压（真实数据：kPa → bar 两位小数；温度字段存在才显示）

    /// 胎压 + 胎温（真实字段：气压 leftFrontTyrekPa 等全称键；胎温 lFrontTyreTemp 等短前缀键，2026-11-27 抓包实证）
    private func tireParts(kpa key: String, tempKey: String) -> (pressure: String, temp: String?) {
        let raw = store.condStr(key)
        let pressure = Double(raw).map { String(format: "%.2f", $0 / 100.0) } ?? "-"
        let t = store.condStr(tempKey)
        return (pressure, t == "-" ? nil : t)
    }

    private var lf: (pressure: String, temp: String?) { tireParts(kpa: "leftFrontTyrekPa", tempKey: "lFrontTyreTemp") }
    private var rf: (pressure: String, temp: String?) { tireParts(kpa: "rightFrontTyrekPa", tempKey: "rFrontTyreTemp") }
    private var lr: (pressure: String, temp: String?) { tireParts(kpa: "leftRearTyrekPa", tempKey: "lRearTyreTemp") }
    private var rr: (pressure: String, temp: String?) { tireParts(kpa: "rightRearTyrekPa", tempKey: "rRearTyreTemp") }

    /// 四角胎压（位置小字 + 气压大字 + 温度小字；v54 起加圆角框：tile 底 + 发丝描边，
    /// 与状态卡/车控瓷砖同语言——Lu 要求。此前是仿参考图的无底衬裸排）
    private func tireLabel(_ title: String, _ part: (pressure: String, temp: String?),
                           alignment: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(Color.dimText)
            Text(part.pressure)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            if let temp = part.temp {
                Text("\(temp)°C")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: 1))
    }

    /// 俯视图四角标签（车头朝上：左前 / 右前 / 左后 / 右后）
    private var tireCorners: some View {
        VStack {
            HStack {
                tireLabel("左前", lf, alignment: .leading)
                Spacer()
                tireLabel("右前", rf, alignment: .trailing)
            }
            Spacer()
            HStack {
                tireLabel("左后", lr, alignment: .leading)
                Spacer()
                tireLabel("右后", rr, alignment: .trailing)
            }
        }
        // 全屏板块下：上排标签贴近车头，下排标签贴近车尾（避开底部车控面板），环绕俯视车身
        .padding(.horizontal, 14)
        .padding(.top, 128)
        .padding(.bottom, 420)
        .transition(.opacity)
    }

    /// 占位图模式的胎压面板（2×2）
    private var tireGrid: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                tireLabel("左前", lf, alignment: .leading)
                tireLabel("左后", lr, alignment: .leading)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                tireLabel("右前", rf, alignment: .trailing)
                tireLabel("右后", rr, alignment: .trailing)
            }
        }
    }
}

// MARK: - SceneKit 视图（仅当模型文件在包内时才会实例化）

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

/// 车模外观参数组（v70 车模设置页）：玻璃膜深浅 / 内饰染色 / 氛围灯 / 轮毂 / 卡钳。
/// 与车漆同路：任一变化，Coordinator 整组重建材质（v72 rebuildAppearance：
/// 以原始材质副本为底新建材质对象整体替换 geo.materials，不再原地改已渲染材质）。
struct ModelAppearance: Equatable {
    var glassTint: Double = 0.92     // 玻璃不透明度 0.55–0.98，默认与 v69 烘焙值一致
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
    var modelScale: Double = 1.0
    /// 车模外观参数组（app.glassTint / interiorTint / ambientColor / rimColor / caliperColor）
    var appearance: ModelAppearance = ModelAppearance()
    /// 展厅主题（app.stageTheme，v82）：updateUIView 转发 Coordinator.applyStage
    var stageTheme: StageTheme = .seamless
    /// 首页演示模式的手动覆盖快照（v71；nil = 零覆盖，模型跟随真实状态）
    var demoState: CarModelState? = nil
    /// 演示车灯直连通道（v79；非 nil = 演示手动模式的车灯值，updateUIView
    /// 直接送 Coordinator.applyDemoLights，不经快照/diff）
    var demoLights: Bool? = nil
    /// 双指双击车模 → 进入演示模式（Coordinator 手势回调）
    var onTwoFingerDoubleTap: (() -> Void)? = nil
    let modelState: CarModelState
    let onTopViewChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTopViewChange: onTopViewChange)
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
        context.coordinator.onDemoRequest = onTwoFingerDoubleTap

        // 环境反射（PBR 金属漆面需要）：代码生成的暗色渐变环境图
        scene.lightingEnvironment.contents = Self.environmentImage()
        scene.lightingEnvironment.intensity = Self.envIntensity(bg)
        context.coordinator.baseEnvIntensity = Self.envIntensity(bg)

        // 相机（默认前 3/4 视角）
        let camNode = SCNNode()
        camNode.camera = SCNCamera()
        camNode.camera?.zFar = 100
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

        // 灯光：环境 + 主方向光 + 顶部 spot（落影）
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 100
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 600
        key.position = SCNVector3(6, 10, 4)
        key.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(key)

        let spot = SCNNode()
        spot.light = SCNLight()
        spot.light?.type = .spot
        spot.light?.intensity = 400
        spot.light?.spotInnerAngle = 28
        spot.light?.spotOuterAngle = 62
        spot.light?.castsShadow = false   // 不投阴影：阴影图边界会在地面上拉出楔形色块，破坏一体化（车底柔影由 blob 代替）
        spot.light?.shadowRadius = 6
        spot.light?.shadowMapSize = CGSize(width: 1024, height: 1024)
        spot.position = SCNVector3(0, 9, 2.5)
        spot.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(spot)
        context.coordinator.spotNode = spot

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
            context.coordinator.setCarPivot(pivot)
            context.coordinator.setModelScale(Float(modelScale))
            context.coordinator.plateMaterials = Self.applyPlateTexture(to: pivot, text: plate)
            context.coordinator.currentPlate = plate
            // v66：玻璃加深 / 车灯材质 / 车门·天窗·后备箱 pivot 骨架（状态动画的地基）
            context.coordinator.setupModelState(pivot)
            context.coordinator.setDemoState(demoState)
            context.coordinator.armIntro(pivot)
        }
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        // 首页被子页盖住时暂停渲染（v50）：首页常驻省掉重建开销，但不白烧 GPU；
        // 旋转等场景动画随 isPlaying 一起冻结，回到首页从原位继续
        uiView.isPlaying = isActive
        uiView.rendersContinuously = isActive
        // 背景色被用户改动时，3D 场景同步换色（深底同步提环境光，银车不发暗）；
        // 俯视中保持压低的环境反射（车顶强反光抑制，见 Coordinator.setTop）
        context.coordinator.baseEnvIntensity = Self.envIntensity(bg)
        // v82：场景背景与反射地面改归展厅舞台统一管理——applyStage 按
        // stageTheme + 当前背景色重建（渐变背景 / 地面形态 / 光池 / 厅墙），
        // 内部按 (theme, bg) 去重；flat 档即此前的纯色背景 + 纯色地面行为
        context.coordinator.applyStage(theme: stageTheme, bg: bg, view: uiView)
        // 视角按板块宽高比校正：3/4 视图锁定水平视角 55°（全屏竖板块下车不被左右裁切、
        // 默认大小由相机距离决定），俯视保持 60°（大小与之前带状布局一致）
        if let cam = context.coordinator.cameraNode?.camera,
           uiView.bounds.width > 0, uiView.bounds.height > 0 {
            let aspect = Float(uiView.bounds.width / uiView.bounds.height)
            cam.fieldOfView = context.coordinator.isTopView ? 60
                : CGFloat(2 * atan(0.5206 / aspect) * 180 / .pi)
        }
        uiView.scene?.lightingEnvironment.intensity =
            Self.envIntensity(bg) * (context.coordinator.isTopView ? 0.35 : 1.0)
        // 车模外观参数（车漆 / 玻璃膜 / 内饰 / 氛围灯 / 轮毂 / 卡钳）任一变化：
        // 整组重建材质（v72：新建材质对象整体替换，不原地改已渲染材质）
        if context.coordinator.appliedAppearance != appearance
            || context.coordinator.appliedPaint?.isEqual(paint) != true {
            context.coordinator.reapplyAppearance(paint: paint, appearance: appearance)
        }
        // 车牌号被改动时，前后牌照图集同步重绘
        if context.coordinator.currentPlate != plate {
            if let img = Self.plateAtlasImage(plate) {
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
        // 小组件用的本车模型渲染图：车漆/车牌变了才重渲（Coordinator 内部去重）
        context.coordinator.renderWidgetCarIfNeeded(paint: paint, plate: plate)
    }

    /// 深色背景下提一点环境光强，保证银车在黑底上不发暗
    private static func envIntensity(_ bg: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard bg.getRed(&r, green: &g, blue: &b, alpha: &a) else { return 0.38 }
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return lum < 0.45 ? 0.7 : 0.38
    }

    // MARK: 模型处理

    /// 归一化：最长边 → 4.4 单位，x/z 居中，底部贴地
    private static func normalize(_ node: SCNNode) {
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
    private static func applyAppearance(to mat: SCNMaterial, nodeName: String, paint: UIColor,
                                        appearance: ModelAppearance) -> Bool {
        mat.lightingModel = .physicallyBased
        let key = nodeName + "|" + (mat.name ?? "").lowercased()
        if key.contains("glass") || key.contains("window") {
            // 太阳膜质感（Lu v68 定）：近黑、低金属——像贴了深色膜，
            // 不再是 0.25 的淡透光（实机看像没玻璃）。不透明度 = 车模设置「玻璃膜深浅」
            //（app.glassTint，默认 0.92 与 v69 烘焙值一致）。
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
            // 轮毂金属件（hub_metal / hub_black_metal）：颜色 = 车模设置「轮毂颜色」
            mat.diffuse.contents = appearance.rim.uiColor
            mat.metalness.contents = 1.0
            mat.roughness.contents = 0.30
            mat.transparency = 1.0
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
            mat.metalness.contents = 0.85
            mat.roughness.contents = 0.36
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
    private static func applyPlateTexture(to pivot: SCNNode, text: String) -> [SCNMaterial] {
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

    private static func environmentImage() -> UIImage {
        // 暗底 + 一条窄亮带：给车顶/引擎盖拉出影棚式高光，避免整车泛白
        gradientImage(size: CGSize(width: 256, height: 128), stops: [
            (0.0, UIColor(white: 0.05, alpha: 1)),
            (0.40, UIColor(red: 0.13, green: 0.16, blue: 0.20, alpha: 1)),
            (0.50, UIColor(red: 0.80, green: 0.85, blue: 0.92, alpha: 1)),
            (0.58, UIColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 1)),
            (1.0, UIColor(white: 0.02, alpha: 1)),
        ])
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

    private static func shadowBlobImage() -> UIImage {
        radialImage(size: CGSize(width: 256, height: 128),
                    center: UIColor(white: 0, alpha: 0.30),
                    edge: UIColor(white: 0, alpha: 0))
    }

    // MARK: Coordinator（横向自转 + 手动横向拖动 + 单击俯视）

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let onTopViewChange: (Bool) -> Void
        /// 双指双击车模（隐藏入口）→ 请 HomeView 进入演示模式（makeUIView 注入）
        var onDemoRequest: (() -> Void)?
        private var isTop = false
        /// 当前视角的默认相机位（捏合缩放以此为基准，松手弹回这里）
        private var restPos = SCNVector3(4.29, 2.70, 4.29)
        private var restTarget = SCNVector3(0, -0.8, 0)
        private var restUp = SCNVector3(0, 1, 0)
        weak var cameraNode: SCNNode?
        private weak var carPivot: SCNNode?
        weak var scnView: SCNView?
        weak var spotNode: SCNNode?
        /// 车漆材质（车身颜色变更时同步换色）与前后牌照材质（车牌号变更时同步重绘）
        var paintMaterials: [SCNMaterial] = []
        var plateMaterials: [SCNMaterial] = []
        var currentPlate: String = ""
        /// 当前背景色对应的环境光基准强度（俯视时在此基础上压低，减弱车顶反光）
        var baseEnvIntensity: CGFloat = 0.38
        var isTopView: Bool { isTop }
        private var yaw: Float = 0
        private var lastPanEnd: Date = .distantPast
        /// 开场驶入（Lu v40）：启动动画结束后车从右侧驶入，停稳才开始自转；只播一次
        private var introPlayed = false
        private var introObserver: NSObjectProtocol?
        /// 小组件模型渲染图：归一化后的模型原位（克隆渲染时复位用，避开自转/驶入的实时变换）
        private var homePosition = SCNVector3(0, 0, 0)
        private var lastRenderPaint: UIColor?
        private var lastRenderPlate: String?

        /// 俯视时车头朝上的目标 yaw（模型原始朝向车头 +Z，俯视相机屏幕上 = -Z，故转 π）
        static let topViewYawBase: Float = .pi

        init(onTopViewChange: @escaping (Bool) -> Void) {
            self.onTopViewChange = onTopViewChange
        }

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
            // 双指落点天然不触发它，单击切俯视的现有行为不动。
            let demoTap = UITapGestureRecognizer(target: self,
                                                 action: #selector(handleTwoFingerDoubleTap(_:)))
            demoTap.numberOfTouchesRequired = 2
            demoTap.numberOfTapsRequired = 2
            demoTap.cancelsTouchesInView = false
            demoTap.delegate = self
            view.addGestureRecognizer(demoTap)
        }

        /// 双指双击 → 进入演示模式（仅正视；俯视是车控面板的地盘，不进）
        @objc private func handleTwoFingerDoubleTap(_ g: UITapGestureRecognizer) {
            guard g.state == .recognized, !isTop else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onDemoRequest?()
        }

        /// 双指捏合缩放：相机沿视线推近/拉远（倍率钳制 0.6–1.7，Lu v39 定上限再收一点），松手平滑弹回默认距离
        @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
            guard let cam = cameraNode else { return }
            switch g.state {
            case .changed:
                let dx = restPos.x - restTarget.x, dy = restPos.y - restTarget.y, dz = restPos.z - restTarget.z
                let restDist = sqrt(dx * dx + dy * dy + dz * dz)
                // 放大下限距离随车身当前朝向算：正对车头/车尾时视线方向上是半长 2.2、
                // 侧面只有半宽 0.92，再留 1.0 余量。之前固定 3.0 只够侧面，正对时
                // 车头离相机只剩 0.8，近平面一切就穿模（Lu v27 实测）。
                var minDist: Float = 3.0
                if !isTopView, let pivot = carPivot {
                    let rel = pivot.presentation.eulerAngles.y - atan2(dx, dz)
                    minDist = 2.2 * abs(cos(rel)) + 0.92 * abs(sin(rel)) + 1.0
                }
                let fMax = max(Float(1.0), restDist / minDist)
                let f = min(max(Float(g.scale), 0.6), min(fMax, 1.7))
                let p = SCNVector3(restTarget.x + (restPos.x - restTarget.x) / f,
                                   restTarget.y + (restPos.y - restTarget.y) / f,
                                   restTarget.z + (restPos.z - restTarget.z) / f)
                Self.setCamera(cam, position: p, target: restTarget, up: restUp)
            case .ended, .cancelled, .failed:
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0.35
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeOut)
                Self.setCamera(cam, position: restPos, target: restTarget, up: restUp)
                SCNTransaction.commit()
            default:
                break
            }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func setCarPivot(_ pivot: SCNNode) {
            carPivot = pivot
            homePosition = pivot.position
            baseScale = pivot.scale.x   // normalize() 已把归一化系数写进 pivot.scale
            applyModelScale()
        }

        /// 模型大小：normalize 归一化系数（baseScale）× 有效系数。用户系数
        /// （userScale，设置页 app.modelScale，0.85–1.25）只作用于首页；
        /// 俯视（车控页）时有效系数恒为 1.0，模型恢复基准大小（Lu v69 要求）。
        /// 有效 scale 统一在 applyModelScale() 里按 isTop 计算，setCarPivot /
        /// setModelScale / setTop 三处都走它。只改 pivot.scale，与驶入动画动的
        /// position/eulerAngles、俯视与自转的旋转都互不冲突。
        private var baseScale: Float = 1
        private var userScale: Float = 1

        func setModelScale(_ s: Float) {
            let clamped = min(max(s, 0.85), 1.25)
            guard clamped != userScale else { return }
            userScale = clamped
            applyModelScale()
        }

        private func applyModelScale() {
            guard let pivot = carPivot else { return }
            let v = baseScale * (isTop ? 1 : userScale)
            pivot.scale = SCNVector3(v, v, v)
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

        /// 假体积光组节点（v81）：双光锥（+内锥）/ 地面光斑 / 尾灯光晕，
        /// setupLampBeams 在 setupModelState 末尾一次性建好（初始 opacity 0），
        /// 显隐只由 applyLampState 按 currentLightsOn 写 node.opacity——与灯
        /// 本体共用 setLights 唯一入口，演示与真实（解锁）两条路径自动跟随。
        private var lampBeamNodes: [SCNNode] = []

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
                               appearance: ModelAppearance) -> [SCNMaterial] {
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
                // 假体积光（v81）：代码自建几何 + 专用材质，与光带同等对待按名
                // 跳过（建于 setupModelState 末尾、晚于 capturePristine，本就没有
                // pristine 副本会被上面的 guard 挡下，这里显式跳过做双保险）
                if nodeName.hasPrefix("lampbeam") || nodeName.hasPrefix("lamppool")
                    || nodeName.hasPrefix("lampglow") { continue }
                // 发动机舱内件（v82）：代码自建几何 + 自建材质（setupEngineBay，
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
            // v81：假体积光组（光锥 / 光斑 / 光晕）跟随同一开关——本函数的
            // 调用点都在 0.4 秒事务语境里（setLights 的两条来路），node.opacity
            // 随事务淡入淡出；材质本身的渐变不碰（opacity 与之相乘）
            for n in lampBeamNodes { n.opacity = currentLightsOn ? 1 : 0 }
        }

        // MARK: 展厅舞台（v82：StageTheme 四档，Lu 定三个方向都做、设置里切换）

        /// 已应用的舞台档位与背景色（updateUIView 高频调用，按值去重，变了才重建）
        private var appliedStageTheme: StageTheme?
        private var appliedStageBg: UIColor?
        private var stagePoolNode: SCNNode?
        private var stageWallNode: SCNNode?
        /// 冰面纹理缓存（只在 ice 档首次用到时加载一次）
        private static var stageIceTexture: UIImage?

        /// 派生色一：RGB 等比缩放（超 1 钳制）。渐变/地板的压暗都走它。
        private static func stageShade(_ c: UIColor, _ f: CGFloat) -> UIColor {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard c.getRed(&r, green: &g, blue: &b, alpha: &a) else { return c }
            return UIColor(red: min(r * f, 1), green: min(g * f, 1),
                           blue: min(b * f, 1), alpha: 1)
        }

        /// 派生色二：向白色混合。地平线带/弧光带的提亮不用纯乘法——深色乘
        /// 1.5 仍是深色，混合才能在任何底色上都透出光感。
        private static func stageTint(_ c: UIColor, _ f: CGFloat) -> UIColor {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard c.getRed(&r, green: &g, blue: &b, alpha: &a) else { return c }
            return UIColor(red: r + (1 - r) * f, green: g + (1 - g) * f,
                           blue: b + (1 - b) * f, alpha: 1)
        }

        /// 场景背景纵向渐变图：顶部压暗 → 约 55% 处地平线提亮带 → 底部沉到
        /// 地面色（与地板罩染色同值，衔接无缝）。全部色值由所选背景色派生。
        /// 贴图顶部行 = 画面顶部（scene.background 整幅拉伸，与 beam 渐变同口径）。
        private static func stageGradientImage(base: UIColor) -> UIImage {
            SceneCarView.gradientImage(size: CGSize(width: 32, height: 512), stops: [
                (0.0, stageShade(base, 0.45)),
                (0.42, stageShade(base, 0.80)),
                (0.55, stageTint(base, 0.28)),
                (0.66, stageShade(base, 0.90)),
                (1.0, stageShade(base, 0.85)),
            ])
        }

        /// 摄影棚厅墙贴图（1024×512）：纯纵向渐变 + 一条明亮的水平弧光带，
        /// 横向无变化，绕圆柱一周天然无缝。贴图顶部行 = v=1 = 墙顶（圆柱 UV
        /// 与 beamGradientImage 同口径），光带要落在距地约 55% 高度 = 距顶 45%。
        private static func stageWallTexture(base: UIColor) -> UIImage {
            SceneCarView.gradientImage(size: CGSize(width: 1024, height: 512), stops: [
                (0.0, stageShade(base, 0.35)),
                (0.36, stageShade(base, 0.70)),
                (0.45, stageTint(base, 0.55)),
                (0.54, stageShade(base, 0.70)),
                (0.80, stageShade(base, 0.55)),
                (1.0, stageShade(base, 0.85)),
            ])
        }

        /// 车底光池（无缝展厅/摄影棚共用）：椭圆径向渐变（中心 alpha 0.30 向外
        /// 消），加色混合垫在车底——展厅射灯打在车上的光感。与车灯的 lamppool
        /// 是两回事（那个只在开灯时亮、位置在车头前），互不覆盖、互不删除。
        private func makeStagePool() -> SCNNode {
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = UIColor.black
            m.emission.contents = UIColor(red: 1, green: 0.98, blue: 0.94, alpha: 1)
            m.emission.intensity = 1.0
            m.transparent.contents = Self.radialGlowImage(peak: 0.30)
            m.blendMode = .add
            m.writesToDepthBuffer = false
            m.isDoubleSided = true
            let n = SCNNode(geometry: SCNPlane(width: 3.4, height: 5.6))
            n.geometry?.materials = [m]
            n.name = "stagePool"
            n.position = SCNVector3(0, 0.006, 0)
            n.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
            n.renderingOrder = 9
            return n
        }

        /// 摄影棚厅墙：半径 9、高 5.5 的圆柱内壁（相机在圆柱内，看内面 →
        /// 材质双面 + .constant 恒定色，贴图原样呈现不受场景光照影响）。
        /// 圆柱三 element（侧 / 顶盖 / 底盖）：盖材质关掉颜色写入 = 不渲染，
        /// 只留侧壁一圈。
        private func makeStageWall(base: UIColor) -> SCNNode {
            let wallMat = SCNMaterial()
            wallMat.lightingModel = .constant
            wallMat.diffuse.contents = Self.stageWallTexture(base: base)
            wallMat.isDoubleSided = true
            let capMat = SCNMaterial()
            capMat.colorBufferWriteMask = []
            capMat.writesToDepthBuffer = false
            let geo = SCNCylinder(radius: 9, height: 5.5)
            geo.materials = [wallMat, capMat, capMat]
            let n = SCNNode(geometry: geo)
            n.name = "stageWall"
            n.position = SCNVector3(0, 2.75, 0)
            return n
        }

        private static func loadStageIceTexture() -> UIImage? {
            if let cached = stageIceTexture { return cached }
            guard let url = Bundle.main.url(forResource: "StageIceTexture", withExtension: "png"),
                  let img = UIImage(contentsOfFile: url.path) else { return nil }
            stageIceTexture = img
            return img
        }

        /// 展厅舞台应用：按档位 + 当前背景色重建场景背景与地面形态。
        /// 舞台节点挂 scene.rootNode——车在台上自转，台不能跟着转（与挂
        /// carRoot 的光带/光束分工不同）；名字统一 stage 前缀。rebuildAppearance
        /// 只遍历 carPivot 子树，天然不碰舞台；capturePristine 同理。
        /// 档位语义：
        /// - flat：现行行为（纯色背景 + 纯色反射地面，reflectivity 0.45）
        /// - seamless：渐变背景 + 镜面感地面（0.35 + 同色系暗罩染）+ 车底光池
        /// - studio：seamless 全部 + 一圈带弧光带的圆柱厅墙
        /// - ice：冰纹地板（0.5）+ 深蓝灰固定色系渐变（不跟随背景色，Lu 参考图定）
        func applyStage(theme: StageTheme, bg: UIColor, view: SCNView) {
            guard theme != appliedStageTheme || appliedStageBg?.isEqual(bg) != true,
                  let scene = view.scene else { return }
            appliedStageTheme = theme
            appliedStageBg = bg
            let root = scene.rootNode
            let floorNode = root.childNode(withName: "reflectFloor", recursively: false)
            let floor = floorNode?.geometry as? SCNFloor
            let floorMat = floorNode?.geometry?.firstMaterial
            // 旧舞台件先撤（光池/厅墙按档重建；车灯的 lamppool 不在此列）
            stagePoolNode?.removeFromParentNode(); stagePoolNode = nil
            stageWallNode?.removeFromParentNode(); stageWallNode = nil
            // 地面贴图变换复位（ice 档会改 contentsTransform 与 wrap，其余档还原）
            floorMat?.diffuse.contentsTransform = SCNMatrix4Identity
            floorMat?.diffuse.wrapS = .clamp
            floorMat?.diffuse.wrapT = .clamp
            switch theme {
            case .flat:
                scene.background.contents = bg
                floorMat?.diffuse.contents = bg
                floor?.reflectivity = 0.45
            case .seamless, .studio:
                scene.background.contents = Self.stageGradientImage(base: bg)
                floorMat?.diffuse.contents = Self.stageShade(bg, 0.85)
                floor?.reflectivity = 0.35
                let pool = makeStagePool()
                root.addChildNode(pool)
                stagePoolNode = pool
                if theme == .studio {
                    let wall = makeStageWall(base: bg)
                    wall.opacity = isTop ? 0 : 1   // 俯视中途切档：厅墙保持淡出
                    root.addChildNode(wall)
                    stageWallNode = wall
                }
            case .ice:
                // 固定深蓝灰色系（参考图 1 的冰面展厅），不跟随背景色
                let fixedBase = UIColor(hex: 0x1B2838)
                scene.background.contents = Self.stageGradientImage(base: fixedBase)
                if let tex = Self.loadStageIceTexture() {
                    floorMat?.diffuse.contents = tex
                    // SCNFloor 的 UV 按世界坐标平铺（约 1 单位一格）：缩放
                    // 0.12 后约 8 单位一格，冰纹尺度与车身比例才合衬
                    floorMat?.diffuse.contentsTransform = SCNMatrix4MakeScale(0.12, 0.12, 1)
                    floorMat?.diffuse.wrapS = .repeat
                    floorMat?.diffuse.wrapT = .repeat
                } else {
                    floorMat?.diffuse.contents = Self.stageShade(fixedBase, 0.85)
                }
                floor?.reflectivity = 0.5
            }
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
                introObserver = NotificationCenter.default.addObserver(
                    forName: .cherySplashDone, object: nil, queue: .main) { [weak self] _ in
                    self?.playIntro(pivot)
                }
            }
        }

        /// 开场驶入（Lu v40）：车侧面朝向行驶方向停在画面右外，开进中心的同时回正到
        /// 展示角度（约 1.8 秒，减速停稳），随后开始自转。轮子不转：模型左右轮是合并
        /// 网格且节点轴心落在一侧轮心上，硬转另一侧轮会绕着它甩圈，只能整轮不动。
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
                if !isTop { startAutoRotate(pivot) }
                return
            }
            SplashState.introPlayedThisLaunch = true
            if let o = introObserver {
                NotificationCenter.default.removeObserver(o)
                introObserver = nil
            }
            pivot.position = SCNVector3(8.6, 0, 0.9)
            pivot.eulerAngles = SCNVector3(0, -Float.pi / 2, 0)
            let move = SCNAction.move(to: SCNVector3(0, 0, 0), duration: 1.7)
            move.timingMode = .easeOut
            let turn = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 1.45, usesShortestUnitArc: true)
            turn.timingMode = .easeInEaseOut
            let group = SCNAction.group([move,
                                         SCNAction.sequence([SCNAction.wait(duration: 0.35), turn])])
            pivot.runAction(group, forKey: "intro") { [weak self] in
                guard let self, !self.isTop else { return }
                self.startAutoRotate(pivot)
            }
        }

        /// 驶入途中被用户操作（拖动 / 切俯视）：取消驶入，车直接归位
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
            }
        }

        /// 小组件车图去重：车漆或车牌变了才重渲（updateUIView 高频调用，靠这里挡住）
        func renderWidgetCarIfNeeded(paint: UIColor, plate: String) {
            if let p = lastRenderPaint, p.isEqual(paint), lastRenderPlate == plate { return }
            lastRenderPaint = paint
            lastRenderPlate = plate
            renderWidgetCar()
        }

        /// 把 3D 模型离线渲成白底图写进 App Group，小组件读它显示「本车模型」，
        /// 不再用通用图标/别的车照片（Lu v42）。克隆模型节点（与原车共享材质，
        /// 车漆染色与牌照图集自动一致），独立场景：白底（与小组件白底一致）、
        /// 同款环境光 + 主光、车底一张径向柔影、首页同款前 3/4 机位。
        func renderWidgetCar() {
            guard let pivot = carPivot else { return }
            let clone = pivot.clone()
            clone.position = homePosition
            clone.eulerAngles = SCNVector3(0, 0, 0)
            let scene = SCNScene()
            scene.background.contents = UIColor.white
            scene.lightingEnvironment.contents = SceneCarView.environmentImage()
            scene.lightingEnvironment.intensity = 0.55
            scene.rootNode.addChildNode(clone)
            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 120
            scene.rootNode.addChildNode(ambient)
            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 700
            key.position = SCNVector3(6, 10, 4)
            key.look(at: SCNVector3(0, 0, 0))
            scene.rootNode.addChildNode(key)
            let shadowMat = SCNMaterial()
            shadowMat.diffuse.contents = SceneCarView.shadowBlobImage()
            shadowMat.lightingModel = .constant
            shadowMat.writesToDepthBuffer = false
            let shadow = SCNNode(geometry: SCNPlane(width: 3.4, height: 5.4))
            shadow.geometry?.materials = [shadowMat]
            shadow.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
            shadow.position = SCNVector3(0, 0.01, 0)
            scene.rootNode.addChildNode(shadow)
            let cam = SCNNode()
            cam.camera = SCNCamera()
            cam.camera?.fieldOfView = 38
            cam.camera?.zFar = 100
            Self.setCamera(cam, position: SCNVector3(3.78, 2.13, 3.78),
                           target: SCNVector3(0, 0.5, 0), up: SCNVector3(0, 1, 0))
            scene.rootNode.addChildNode(cam)
            let renderer = SCNRenderer(device: nil, options: nil)
            renderer.scene = scene
            renderer.pointOfView = cam
            let img = renderer.snapshot(atTime: 0, with: CGSize(width: 960, height: 600),
                                        antialiasingMode: .multisampling4X)
            guard let data = img.pngData(),
                  let dir = FileManager.default.containerURL(
                    forSecurityApplicationGroupIdentifier: WidgetBridge.groupID) else { return }
            try? data.write(to: dir.appendingPathComponent("widget-car.png"),
                            options: Data.WritingOptions.atomic)
            WidgetCenter.shared.reloadAllTimelines()
        }

        /// 拖动旋转：横向转 yaw（车身自转轴）；纵向调相机俯仰角，但只允许从初始角度向上抬
        /// （手指下滑看车顶），不允许压到初始角度以下（Lu v35 定：不能向上滑看车底，
        /// 取消 v32 的无限制 orbit）。俯仰方位固定在 3/4 平面内，up 恒为世界向上。
        /// 拖动时暂停自转；松手时相机平滑恢复到固定 3/4 视角并立即恢复自转（Lu v32 要求）。
        @objc private func handlePan(_ g: UIPanGestureRecognizer) {
            guard !isTop, let pivot = carPivot, let view = g.view else { return }
            switch g.state {
            case .began:
                pivot.removeAction(forKey: "spin")
                cancelIntro(pivot)
                yaw = pivot.eulerAngles.y
            case .ended, .cancelled, .failed:
                lastPanEnd = Date()
                startAutoRotate(pivot)
                // 松手恢复固定角度：飞回标准 3/4 视角（rest 基准同步复位，捏合以此为基准）
                if let cam = cameraNode {
                    restPos = SCNVector3(4.29, 2.70, 4.29)
                    restTarget = SCNVector3(0, -0.8, 0)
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

        /// 单击车辆：在俯视 / 3/4 视角间原地切换（首页下方内容随之换成车控面板 / 常规内容）。
        /// 刚拖动结束的那一下不触发（防误触）。
        @objc private func handleTap(_ g: UITapGestureRecognizer) {
            if Date().timeIntervalSince(lastPanEnd) < 0.25 { return }
            // 顶部顶栏带是浮层 UI（车名 / 设置按钮）：点在那一带落空时不触发视角切换，
            // 治「点击车辆名称有时会点进俯视图」（Lu v44）
            if !isTop, let v = scnView, g.location(in: v).y < 120 { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            setTop(!isTop)
        }

        /// 俯视 / 3/4 视角切换（0.5 秒过渡，v44 提速）：进俯视先同步真实 yaw 再就近对齐车头朝上，
        /// 相机飞到正上方；回 3/4 视角后恢复慢速自转。
        func setTop(_ top: Bool) {
            guard let cam = cameraNode, let pivot = carPivot else { return }
            isTop = top
            pivot.removeAction(forKey: "spin")
            cancelIntro(pivot)
            yaw = pivot.eulerAngles.y
            SCNTransaction.begin()
            // 模型大小只跟首页：进俯视恢复基准、回首页恢复用户系数，
            // 放在事务里与视角切换一起 0.5 秒过渡
            applyModelScale()
            SCNTransaction.animationDuration = 0.5
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            // 俯视时压低环境反射与顶部 spot：车顶正对环境亮条和头顶光源会拉出强反光，俯视下尤其明显
            if let scene = scnView?.scene {
                scene.lightingEnvironment.intensity = baseEnvIntensity * (top ? 0.35 : 1.0)
            }
            spotNode?.light?.intensity = top ? 120 : 400
            // v82：环形摄影棚的厅墙在俯视时随本事务（0.5 秒）淡出，只留地面
            // 与光池；回 3/4 视角恢复。背景渐变在俯视保留（俯视主要看地面）
            stageWallNode?.opacity = top ? 0 : 1
            // 视角同步切换：俯视保持 60°（大小与之前一致），3/4 按板块宽高比锁定水平视角 55°
            if let bounds = scnView?.bounds, bounds.width > 0, bounds.height > 0 {
                let aspect = Float(bounds.width / bounds.height)
                cam.camera?.fieldOfView = top ? 60
                    : CGFloat(2 * atan(0.5206 / aspect) * 180 / .pi)
            }
            if top {
                let twoPi: Float = .pi * 2
                let target = Self.topViewYawBase + twoPi * ((yaw - Self.topViewYawBase) / twoPi).rounded()
                yaw = target
                pivot.eulerAngles = SCNVector3(0, target, 0)
                restPos = SCNVector3(0, 7.9, 1.72)
                restTarget = SCNVector3(0, 0.3, 1.7)
                restUp = SCNVector3(0, 0, -1)
                Self.setCamera(cam, position: restPos,
                               target: restTarget, up: restUp)
            } else {
                restPos = SCNVector3(4.29, 2.70, 4.29)
                restTarget = SCNVector3(0, -0.8, 0)
                restUp = SCNVector3(0, 1, 0)
                Self.setCamera(cam, position: restPos,
                               target: restTarget, up: restUp)
            }
            SCNTransaction.commit()
            onTopViewChange(top)
            if !top { startAutoRotate(pivot) }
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
        private var sunroofPivot: SCNNode?
        private var sunroofHome = SCNVector3(0, 0, 0)
        private var sunroofSlide: Float = 0
        private var trunkPivot: SCNNode?
        private var hoodPivot: SCNNode?
        // 车灯自建材质 lampMats 声明在外观区（currentLightsOn 旁，v78）
        /// 氛围灯光带（v73）：五条光带共用的一个专用材质（发光只动它，
        /// 与外观重建完全隔离——重建按节点名 ambientStrip 前缀跳过光带节点）
        private var ambientStripMats: [SCNMaterial] = []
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

            // —— 5d. 发动机舱内件（v82：模型机舱是空腔，开盖露黑洞——Lu 发了
            // 真车 2.0T 机舱实拍要求补。代码自建一组风格化内件，静态挂 carRoot，
            // 盖合时藏在机盖下、开盖时露出；见 setupEngineBay 的实测注记）——
            setupEngineBay(carRoot)

            // —— 6. 氛围灯光带（v73：环绕式光带，替代 v72 的整面内饰发光）——
            setupAmbientStrips(carRoot)
            updateAmbientStrips()

            // —— 7. 车灯假体积光（v81：双光锥 / 地面光斑 / 尾灯光晕，自建几何，
            // 建在光带之后；显隐归 applyLampState，不在这里驱动）——
            setupLampBeams(carRoot)
        }

        /// 氛围灯光带几何（v73）：真实艾瑞泽8 的氛围灯是一条细光带从仪表台贯穿到
        /// 四门门板，柔和勾勒轮廓——所以用 5 条薄盒细带（截面 0.014×0.014）贴着
        /// 饰板走线，而不是给整张内饰贴图发光。坐标为模型原始单位（usd-core 实测
        /// 包围盒推导位，+Z 车头）：仪表台带沿 X 贯穿挂车身；四门带沿 Z 贴门板上沿，
        /// 先在 carRoot 空间建好，再保世界变换挂进对应门的 pivot——开门时光带随门走。
        /// 五带共用一个专用材质，发光由 updateAmbientStrips 统一驱动。
        private func setupAmbientStrips(_ carRoot: SCNNode) {
            let mat = SCNMaterial()
            mat.lightingModel = .physicallyBased
            mat.diffuse.contents = UIColor(white: 0.02, alpha: 1)
            mat.emission.contents = UIColor(hex: 0x7FD4FF)
            mat.emission.intensity = 0
            ambientStripMats = [mat]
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
            carRoot.addChildNode(strip("ambientStripDash",
                                       size: SCNVector3(1.24, 0.014, 0.014),
                                       pos: SCNVector3(0, 0.97, 0.735)))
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
        }

        /// 光束渐变贴图（v81）：竖向线性渐变，灯面端 alpha 高 → 远端 0，
        /// 让光束尾端自然消失而不是硬切。锥体 UV 口径：v=0 在 −Y 端
        ///（小半径端，本版转到灯面侧）、v=1 在 +Y 端（远端）；UIImage 顶部
        /// 行对应 v=1。故贴图内顶部 alpha 0、底部 alpha = peak——绘图坐标
        /// y 向下：从顶（y=0，alpha 0）渐到底（y=H，alpha peak）。
        private static func beamGradientImage(peak: CGFloat) -> UIImage {
            let size = CGSize(width: 16, height: 256)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let colors = [UIColor(white: 1, alpha: 0).cgColor,
                              UIColor(white: 1, alpha: peak).cgColor] as CFArray
                let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: colors, locations: [0, 1])!
                ctx.cgContext.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0),
                                                 end: CGPoint(x: 0, y: size.height),
                                                 options: [])
            }
        }

        /// 径向光晕贴图（v81）：中心 alpha = peak → 边缘 0（地面光斑 / 尾灯光晕共用）。
        private static func radialGlowImage(peak: CGFloat) -> UIImage {
            let size = CGSize(width: 256, height: 256)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let colors = [UIColor(white: 1, alpha: peak).cgColor,
                              UIColor(white: 1, alpha: 0).cgColor] as CFArray
                let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: colors, locations: [0, 1])!
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                ctx.cgContext.drawRadialGradient(grad, startCenter: c, startRadius: 0,
                                                 endCenter: c, endRadius: size.width / 2,
                                                 options: [])
            }
        }

        /// 假体积光（v81）：Lu 实测 v79/v80 大灯本体亮了，但没有光投射出去的
        /// 效果——补三组代码自建几何（与氛围光带同一套路：自建几何 + 自建
        /// 材质，本 App 已实证这条渲染通道有效）：左右双光锥（各叠一层内锥
        /// 提亮核心）、车头前地面光斑、尾灯红色光晕。全部挂 carRoot（模型
        /// 原始单位，与光带同一坐标空间），setupModelState 末尾一次性建好、
        /// 初始 opacity 0；显隐只由 applyLampState 驱动（见 lampBeamNodes）。
        /// 材质一律加色混合 + 不写深度，透明度靠代码生成的渐变贴图沿程衰减。
        /// 坐标（usd-core 实测，measure_v81.py）：大灯玻璃左右簇中心
        /// (±0.674, 0.731, 2.025)、前面 z 最大 2.295；尾灯玻璃并集中心
        /// (0, 0.914, −2.020)、后面 z 最小 −2.301；地面 = 模型 min y ≈ −0.006。
        /// 名字避开 setupLampMaterials 的灯 token 表（qiandadeng/weideng），且
        /// 建在其运行之后（它只在 setup 时跑一次），不会被误收成灯材质。
        private func setupLampBeams(_ carRoot: SCNNode) {
            let warm = UIColor(red: 1, green: 0.95, blue: 0.85, alpha: 1)
            func beamMaterial(peak: CGFloat) -> SCNMaterial {
                let m = SCNMaterial()
                m.lightingModel = .physicallyBased
                m.diffuse.contents = UIColor.black
                m.emission.contents = warm
                m.emission.intensity = 1.0
                m.transparent.contents = Self.beamGradientImage(peak: peak)
                m.blendMode = .add
                m.writesToDepthBuffer = false
                m.isDoubleSided = true
                return m
            }
            func glowMaterial(peak: CGFloat, tint: UIColor) -> SCNMaterial {
                let m = SCNMaterial()
                m.lightingModel = .physicallyBased
                m.diffuse.contents = UIColor.black
                m.emission.contents = tint
                m.emission.intensity = 1.0
                m.transparent.contents = Self.radialGlowImage(peak: peak)
                m.blendMode = .add
                m.writesToDepthBuffer = false
                m.isDoubleSided = true
                return m
            }
            var nodes: [SCNNode] = []
            // —— 双光锥：圆柱小半径端（−Y）朝灯、大半径端（+Y）朝远，绕 X
            // 转 π/2 把 +Y 对到 +Z，再加 0.07 rad 下倾让光束微微压向地面；
            // 近端落在灯面前方 (±0.674, 0.73, 2.10)，节点位按方向向量推半长 ——
            let tilt: Float = 0.07
            let dirY = -sin(tilt), dirZ = cos(tilt)
            for side: Float in [1, -1] {
                let name = side > 0 ? "lampbeamL" : "lampbeamR"
                let nearX = 0.674 * side
                // 外锥：长 2.4、近 0.10 / 远 0.55，峰值 alpha 0.5
                //（截锥用 SCNCone：topRadius/bottomRadius/height 即其初始化参数；
                // SCNCylinder 只有等径 radius，没有两端半径）
                let outer = SCNNode(geometry: SCNCone(topRadius: 0.55, bottomRadius: 0.10, height: 2.4))
                outer.geometry?.materials = [beamMaterial(peak: 0.5)]
                outer.name = name
                outer.position = SCNVector3(nearX, 0.73 + dirY * 1.2, 2.10 + dirZ * 1.2)
                outer.eulerAngles = SCNVector3(Float.pi / 2 + tilt, 0, 0)
                outer.renderingOrder = 11
                nodes.append(outer)
                // 内锥：半径 0.7 倍、长 2.1、峰值 alpha 0.75，提亮光束核心
                let inner = SCNNode(geometry: SCNCone(topRadius: 0.385, bottomRadius: 0.07, height: 2.1))
                inner.geometry?.materials = [beamMaterial(peak: 0.75)]
                inner.name = name + "Inner"
                inner.position = SCNVector3(nearX, 0.73 + dirY * 1.05, 2.10 + dirZ * 1.05)
                inner.eulerAngles = SCNVector3(Float.pi / 2 + tilt, 0, 0)
                inner.renderingOrder = 12
                nodes.append(inner)
            }
            // —— 地面光斑：车头前方 1.6（鼻尖 z 2.41 → 中心 z 4.0），椭圆
            // 2.2（宽）× 3.0（沿 Z 长轴），y 贴地面（min y −0.006 + 0.005）——
            let pool = SCNNode(geometry: SCNPlane(width: 2.2, height: 3.0))
            pool.geometry?.materials = [glowMaterial(peak: 0.35, tint: warm)]
            pool.name = "lamppool"
            pool.position = SCNVector3(0, -0.001, 4.0)
            pool.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
            pool.renderingOrder = 10
            nodes.append(pool)
            // —— 尾灯光晕：尾灯条后方（z −2.35，灯玻璃后面 −2.301 之后）一张
            // 红色径向渐变片，朝后，克制（峰值 alpha 0.3）——
            let glow = SCNNode(geometry: SCNPlane(width: 1.7, height: 0.36))
            glow.geometry?.materials = [glowMaterial(peak: 0.3,
                                                    tint: UIColor(red: 1, green: 0.10, blue: 0.06, alpha: 1))]
            glow.name = "lampglow"
            glow.position = SCNVector3(0, 0.914, -2.35)
            glow.eulerAngles = SCNVector3(0, Float.pi, 0)
            glow.renderingOrder = 10
            nodes.append(glow)
            for n in nodes {
                n.opacity = 0
                carRoot.addChildNode(n)
            }
            lampBeamNodes = nodes
            applyLampState()
        }

        /// 发动机舱内件（v82）：模型的机舱是空腔——离线高度图实测（网格射线
        /// 采样，脚本 bay-measure/heightmap.py）：z 1.26–2.04 中央 83% 采样点
        /// 在机盖下方无任何表面（直透地面，就是 Lu v81 截图里开盖的黑洞）；
        /// 后部 z ≤ 1.20 是前围/雨刮结构（顶 0.47–0.64，在托盘后缘之外保留
        /// 原样）；前部 z ≥ 2.26 是格栅/锁扣结构（顶 0.77–0.81，托盘前缘止于
        /// 2.24 避开）；大灯壳体底 ≥ 0.63，不与托盘相交。机盖下表面最低点
        /// 0.82（前缘），故内件最高点钳在 0.78 以下（实作最高 0.735）。
        /// 布局照真车 2.0T 机舱（Lu 实拍）：托盘当舱底（顶面 y 0.46，z 1.25–
        /// 2.24、x ±0.79，盖住空洞）；发动机罩盖正中偏后（压在当作机体的
        /// 矮台上、顶上叠一层薄盒造台阶）；空滤盒在罩盖前方 −X、进气管斜连
        /// 罩盖前缘；电瓶在 −X 后部（顶上红色正极盖）、保险丝盒贴其后；
        /// 冷却液壶 +X 后角（半透明粉白 + 黑盖）；雨刮水壶只露 +X 前角的
        /// 蓝盖（壶身藏舱内不做）。全部自建哑光材质、深灰阶分层（托盘最深、
        /// 罩盖中灰、盒体近黑），静态挂 carRoot 不进任何 rig；点火线圈等
        /// 细碎不做，保持整洁的风格化机舱。节点名统一 enginebay 前缀，
        /// rebuildAppearance 按名跳过（且建于 capturePristine 之后、无副本）。
        private func setupEngineBay(_ carRoot: SCNNode) {
            func bayMat(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, rough: CGFloat,
                        metal: CGFloat = 0) -> SCNMaterial {
                let m = SCNMaterial()
                m.lightingModel = .physicallyBased
                m.diffuse.contents = UIColor(red: r, green: g, blue: b, alpha: 1)
                m.roughness.contents = rough
                m.metalness.contents = metal
                return m
            }
            let trayMat = bayMat(0.045, 0.045, 0.05, rough: 0.95)          // 托盘：最深
            let blockMat = bayMat(0.06, 0.06, 0.065, rough: 0.85)          // 机体矮台
            let coverMat = bayMat(0.13, 0.135, 0.145, rough: 0.55, metal: 0.15)  // 罩盖：中灰
            let stepMat = bayMat(0.17, 0.175, 0.185, rough: 0.5, metal: 0.15)    // 罩盖台阶
            let boxMat = bayMat(0.075, 0.075, 0.08, rough: 0.7)            // 盒体：近黑
            let tubeMat = bayMat(0.09, 0.09, 0.095, rough: 0.5)            // 进气管
            let redMat = bayMat(0.5, 0.07, 0.07, rough: 0.45)              // 电瓶正极盖
            let capMat = bayMat(0.05, 0.05, 0.05, rough: 0.6)              // 壶盖（黑）
            let blueMat = bayMat(0.10, 0.26, 0.66, rough: 0.4)             // 雨刮水壶盖
            let coolantMat = SCNMaterial()                                  // 冷却液壶：半透明粉白
            coolantMat.lightingModel = .physicallyBased
            coolantMat.diffuse.contents = UIColor(red: 0.93, green: 0.78, blue: 0.80, alpha: 1)
            coolantMat.transparency = 0.55
            coolantMat.roughness.contents = 0.25

            let trayTop: Float = 0.46
            var nodes: [SCNNode] = []
            func box(_ name: String, _ sx: Float, _ sy: Float, _ sz: Float,
                     _ px: Float, _ py: Float, _ pz: Float, _ mat: SCNMaterial,
                     chamfer: Float = 0.015) {
                let g = SCNBox(width: CGFloat(sx), height: CGFloat(sy),
                               length: CGFloat(sz), chamferRadius: CGFloat(chamfer))
                g.materials = [mat]
                let n = SCNNode(geometry: g)
                n.name = name
                n.position = SCNVector3(px, py, pz)
                nodes.append(n)
            }
            func cyl(_ name: String, _ r: Float, _ h: Float,
                     _ px: Float, _ py: Float, _ pz: Float, _ mat: SCNMaterial) {
                let g = SCNCylinder(radius: CGFloat(r), height: CGFloat(h))
                g.materials = [mat]
                let n = SCNNode(geometry: g)
                n.name = name
                n.position = SCNVector3(px, py, pz)
                nodes.append(n)
            }
            /// 两点间圆柱（进气管）：圆柱默认沿 Y，用轴角旋转对到 from→to 方向
            func tube(_ name: String, from a: SCNVector3, to b: SCNVector3,
                      radius: Float, _ mat: SCNMaterial) {
                let d = SCNVector3(b.x - a.x, b.y - a.y, b.z - a.z)
                let len = sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
                let g = SCNCylinder(radius: CGFloat(radius), height: CGFloat(len))
                g.materials = [mat]
                let n = SCNNode(geometry: g)
                n.name = name
                n.position = SCNVector3((a.x + b.x) / 2, (a.y + b.y) / 2, (a.z + b.z) / 2)
                let dn = Self.vnorm(d)
                let axis = Self.vcross(SCNVector3(0, 1, 0), dn)
                let la = sqrt(axis.x * axis.x + axis.y * axis.y + axis.z * axis.z)
                if la > 1e-6 {
                    let ang = acos(min(max(dn.y, -1), 1))
                    n.rotation = SCNVector4(axis.x / la, axis.y / la, axis.z / la, ang)
                }
                nodes.append(n)
            }

            // 舱底托盘（厚 0.04，顶面 = trayTop；后缘 1.25 避前围结构、
            // 前缘 2.24 避格栅/锁扣结构）
            box("enginebayTrayPanel", 1.58, 0.04, 0.99, 0, trayTop - 0.02, 1.745, trayMat, chamfer: 0.01)
            // 发动机：机体矮台 + 罩盖 + 台阶（正中偏后，整体顶 0.735）
            box("enginebayBlockPlinth", 0.54, 0.14, 0.84, 0, trayTop + 0.07, 1.72, blockMat)
            box("enginebayCoverMain", 0.62, 0.10, 0.95, 0, trayTop + 0.19, 1.72, coverMat, chamfer: 0.03)
            box("enginebayCoverStep", 0.46, 0.035, 0.72, 0, trayTop + 0.2575, 1.72, stepMat, chamfer: 0.015)
            // 空滤盒（罩盖前方 −X）+ 进气管（盒顶短竖管 + 斜管连罩盖前缘）
            box("enginebayAirboxBody", 0.34, 0.15, 0.26, -0.53, trayTop + 0.075, 2.04, boxMat, chamfer: 0.02)
            cyl("enginebayIntakeStub", 0.042, 0.05, -0.44, trayTop + 0.175, 1.96, tubeMat)
            tube("enginebayIntakeTube",
                 from: SCNVector3(-0.44, trayTop + 0.19, 1.96),
                 to: SCNVector3(-0.26, trayTop + 0.225, 2.14), radius: 0.042, tubeMat)
            // 电瓶（−X 后部）+ 红色正极盖 + 保险丝盒（贴电瓶后侧）
            box("enginebayBatteryBody", 0.28, 0.16, 0.20, -0.55, trayTop + 0.08, 1.50, boxMat, chamfer: 0.015)
            box("enginebayBattPlusCap", 0.10, 0.025, 0.08, -0.61, trayTop + 0.1725, 1.45, redMat, chamfer: 0.008)
            box("enginebayFuseboxBody", 0.24, 0.07, 0.13, -0.56, trayTop + 0.035, 1.32, boxMat, chamfer: 0.012)
            // 冷却液壶（+X 后角）：半透明胶囊壶身 + 黑盖
            let tank = SCNNode(geometry: SCNCapsule(capRadius: 0.075, height: 0.19))
            tank.geometry?.materials = [coolantMat]
            tank.name = "enginebayCoolantTank"
            tank.position = SCNVector3(0.58, trayTop + 0.095, 1.34)
            nodes.append(tank)
            cyl("enginebayCoolantCap", 0.032, 0.03, 0.58, trayTop + 0.205, 1.34, capMat)
            // 雨刮水壶（+X 前角）：只露壶颈 + 蓝盖，壶身藏舱内不做
            cyl("enginebayWasherNeck", 0.05, 0.05, 0.60, trayTop + 0.025, 2.08, boxMat)
            cyl("enginebayWasherCap", 0.058, 0.028, 0.60, trayTop + 0.064, 2.08, blueMat)

            for n in nodes { carRoot.addChildNode(n) }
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

            // 后视镜折叠：有效值在合并层已定（真实态 = 跟随车锁，doorLock 变化经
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
