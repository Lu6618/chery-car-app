import SwiftUI
import SceneKit
import WidgetKit

/// 车辆展示区（首页中央，约屏幕 38% 高）。
///
/// 真实 3D 路线：若 bundle 内存在艾瑞泽 8 模型文件（arrizo8.usdz/.obj/.stl/.scn，
/// 放 CheryCar/Models/ 或资源根目录），用 SceneKit 呈现——真实光照/材质、
/// 缓慢自转（交互暂停、3 秒后恢复）、拖动 360°、捏合缩放、双击切换俯视图
/// （俯视时四角叠加真实胎压标签）。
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
    // 模型演示开关（v70）：纯展示层手动演示，Coordinator 合并层里优先于真实状态；关 = 跟随真实
    @AppStorage("app.playDoors") private var playDoors = false
    @AppStorage("app.playWindows") private var playWindows = false
    @AppStorage("app.playTrunk") private var playTrunk = false
    @AppStorage("app.playSunroof") private var playSunroof = false
    @AppStorage("app.mirrorMode") private var mirrorMode = MirrorMode.follow.rawValue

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
    /// v70 起另有手动演示开关（车模设置页）：Coordinator 合并层里演示值优先，关掉即回到这里的真实状态。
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
            lightsOn: store.condStr("doorLock") == "1",
            // 后视镜「跟随车锁」的原始值：上锁（doorLock=0）折叠、解锁展开（真车锁车自动折叠）；
            // 保持展开/保持折叠两档在 Coordinator 合并层里覆盖它
            mirrorsFolded: store.condStr("doorLock") == "0")
    }

    var body: some View {
        ZStack {
            if let url = Self.modelURL {
                SceneCarView(modelURL: url, bg: BgPalette.uiColor(choice: bgChoice, customHex: bgCustomHex),
                             paint: (PaintChoice(rawValue: paintChoice) ?? .silver).uiColor,
                             plate: effectivePlate, isActive: isActive, modelScale: modelScale,
                             appearance: appearance,
                             playDoors: playDoors, playWindows: playWindows,
                             playTrunk: playTrunk, playSunroof: playSunroof,
                             mirrorMode: MirrorMode(rawValue: mirrorMode) ?? .follow,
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
    var lightsOn: Bool      // 未锁 = 点亮
    var mirrorsFolded: Bool // 跟随车锁的原始值：已锁 = 折叠（保持展开/折叠在 Coordinator 合并层覆盖）
}

/// 车模外观参数组（v70 车模设置页）：玻璃膜深浅 / 内饰染色 / 氛围灯 / 轮毂 / 卡钳。
/// 与车漆同路：任一变化，SceneCarView 整组重跑 applyMaterials（原地改共享材质）。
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
    /// 模型演示开关（纯展示层；Coordinator 合并层里优先于真实状态，false = 跟随真实）
    var playDoors: Bool = false
    var playWindows: Bool = false
    var playTrunk: Bool = false
    var playSunroof: Bool = false
    /// 后视镜模式（跟随车锁 / 保持展开 / 保持折叠）
    var mirrorMode: MirrorMode = .follow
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
            context.coordinator.paintMaterials = Self.applyMaterials(pivot, paint: paint, appearance: appearance)
            context.coordinator.appliedPaint = paint
            context.coordinator.appliedAppearance = appearance
            scene.rootNode.addChildNode(pivot)
            context.coordinator.setCarPivot(pivot)
            context.coordinator.setModelScale(Float(modelScale))
            context.coordinator.plateMaterials = Self.applyPlateTexture(to: pivot, text: plate)
            context.coordinator.currentPlate = plate
            // v66：玻璃加深 / 车灯材质 / 车门·天窗·后备箱 pivot 骨架（状态动画的地基）
            context.coordinator.setupModelState(pivot)
            context.coordinator.setPlayOverrides(doors: playDoors, windows: playWindows,
                                                 trunk: playTrunk, sunroof: playSunroof,
                                                 mirror: mirrorMode)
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
        uiView.scene?.background.contents = bg
        // 反射地面与背景同色同步（换背景色时地板不留色差）
        if let floor = uiView.scene?.rootNode.childNode(withName: "reflectFloor", recursively: false) {
            floor.geometry?.firstMaterial?.diffuse.contents = bg
        }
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
        // 整组重跑材质处理——原地改共享材质（车漆一直生效的老路子），不 clone 重赋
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
        // 模型演示开关 / 后视镜模式变更时转发给 Coordinator 合并层（内部按值去重，变了才重算有效状态）
        context.coordinator.setPlayOverrides(doors: playDoors, windows: playWindows,
                                             trunk: playTrunk, sunroof: playSunroof,
                                             mirror: mirrorMode)
        // v66：车辆真实状态 → 模型动画（Coordinator 合并演示开关后按有效值去重，同值 no-op）
        context.coordinator.applyModelState(modelState)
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

    /// 按件赋材质：分类键 = 节点名 + 材质名（USDZ 的部件名在材质上，如 CarPaint / D_glass / tire / Rim）。
    /// 带贴图的材质不覆盖 diffuse（贴图里有灯组、徽标、轮胎纹理），车漆改用 multiply 染色保留细节。
    /// 返回收集到的车漆材质，供车身颜色变更时同步换色。
    /// v70：外观参数组（玻璃膜/内饰/氛围灯/轮毂/卡钳）一并在此落地；全部原地改共享材质，
    /// 参数变化时由 Coordinator.reapplyAppearance 整组重跑本函数（不 clone 重赋）。
    private static func applyMaterials(_ root: SCNNode, paint: UIColor,
                                       appearance: ModelAppearance) -> [SCNMaterial] {
        var paintMats: [SCNMaterial] = []
        root.enumerateChildNodes { node, _ in
            guard let geo = node.geometry else { return }
            let nodeName = (node.name ?? "").lowercased()
            // 牌照框节点单独走 applyPlateTexture（图集重绘 + multiply 恒白）：
            // 整组重跑时跳过它，免得车漆分支把牌照 multiply 染回漆色
            if nodeName.contains("chepai") { return }
            for mat in geo.materials {
                mat.lightingModel = .physicallyBased
                let key = nodeName + "|" + (mat.name ?? "").lowercased()
                if key.contains("glass") || key.contains("window") {
                    // 太阳膜质感（Lu v68 定）：近黑、低金属——像贴了深色膜，
                    // 不再是 0.25 的淡透光（实机看像没玻璃）。不透明度 = 车模设置「玻璃膜深浅」
                    //（app.glassTint，默认 0.92 与 v69 烘焙值一致）；原地改，与 setupModelState 口径一致。
                    mat.diffuse.contents = UIColor(red: 0.03, green: 0.04, blue: 0.05, alpha: 1)
                    mat.metalness.contents = 0.2
                    mat.roughness.contents = 0.06
                    mat.transparency = CGFloat(min(max(appearance.glassTint, 0.55), 0.98))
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
                } else if key.contains("seat") || key.contains("interior") {
                    if hasTexture(mat) {
                        // 内饰染色（v70）：座椅（seats_map）与内饰贴图（Interior_Map_1）multiply 染色，
                        // 原色 = 白（不变）；multiply 只能压暗/染色，深色内饰效果更明显
                        mat.multiply.contents = appearance.interior.uiColor
                    } else {
                        mat.diffuse.contents = UIColor(white: 0.07, alpha: 1)
                    }
                    // 氛围灯（v70）：只给内饰硬饰板材质（材质名含 interior 且不含 seat，
                    // 实测即 Interior_Map_1：仪表台/门板/中控整张内饰贴图）发光，座椅不发光
                    let matName = (mat.name ?? "").lowercased()
                    if matName.contains("interior") && !matName.contains("seat") {
                        if let amb = appearance.ambient.emissionColor {
                            mat.emission.contents = amb
                            mat.emission.intensity = 0.35
                        } else {
                            mat.emission.intensity = 0
                        }
                    }
                    mat.metalness.contents = 0.0
                    mat.roughness.contents = 0.9
                    mat.transparency = 1.0
                } else if key.contains("light") || key.contains("lamp") || key.contains("led") {
                    // 灯组：原样保留贴图与颜色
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
                    paintMats.append(mat)
                }
                // 未知材质：保留 USD 原样（diffuse/金属度/粗糙度都不动）
            }
        }
        return paintMats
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

        /// 已应用到场景的外观参数（updateUIView 按值对比，变了才整组重跑材质处理）
        var appliedPaint: UIColor?
        var appliedAppearance: ModelAppearance?

        /// 车模外观参数（车漆 / 玻璃膜 / 内饰 / 氛围灯 / 轮毂 / 卡钳）变更时整组重应用：
        /// 原地改共享材质（车漆一直生效的老路子），不 clone 重赋
        func reapplyAppearance(paint: UIColor, appearance: ModelAppearance) {
            guard let pivot = carPivot else { return }
            paintMaterials = SceneCarView.applyMaterials(pivot, paint: paint, appearance: appearance)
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

        /// 一面后视镜的动画骨架：内侧下缘子 pivot + 折叠目标 yaw（符号验算见 makeMirrorRig）
        private struct MirrorRig {
            let pivot: SCNNode
            let foldedAngle: Float        // 左 +75° / 右 −75°
        }

        private var doorRigs: [DoorRig?] = []   // 顺序：左前 / 右前 / 左后 / 右后
        private var mirrorRigs: [MirrorRig] = []  // 左 / 右（在门 pivot 内，随门走）
        private var sunroofPivot: SCNNode?
        private var sunroofHome = SCNVector3(0, 0, 0)
        private var sunroofSlide: Float = 0
        private var trunkPivot: SCNNode?
        private var headlightMats: [SCNMaterial] = []
        private var taillightMats: [SCNMaterial] = []
        /// 真实状态（applyModelState 收到的原样）与合并演示开关后的有效状态（实际驱动动画的）
        private var lastRawState: CarModelState?
        private var lastEffectiveState: CarModelState?
        // 模型演示开关（v70，纯展示层）：true = 手动打开演示；false = 跟随真实状态
        private var playDoors = false
        private var playWindows = false
        private var playTrunk = false
        private var playSunroof = false
        private var mirrorMode: MirrorMode = .follow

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

        /// 建 pivot 并把 nodes 保世界变换地挂到它下面（铰链旋转的地基）
        private func makePivot(parent: SCNNode, at hinge: SCNVector3, nodes: [SCNNode]) -> SCNNode {
            let pivot = SCNNode()
            pivot.position = hinge
            parent.addChildNode(pivot)
            for node in nodes {
                let world = node.worldTransform
                pivot.addChildNode(node)
                node.transform = pivot.convertTransform(world, from: nil)
            }
            return pivot
        }

        /// 模型状态动画地基（模型加载完成后调一次）：玻璃加深、车灯材质克隆、
        /// 车门 / 天窗 / 后备箱 pivot 化。只动展示层；凡要改的材质先 clone 再改，
        /// 不污染共享材质（车漆 atlas、light_glass 都是多处共享的）。
        func setupModelState(_ carRoot: SCNNode) {
            // —— 1. 玻璃太阳膜（Lu：要像贴了一层太阳膜；v66 的 0.62+高金属实机仍透）——
            // 车身玻璃 + 天窗前后片 + 四门玻璃：clone 后换近黑带蓝、近不透、低金属
            // （膜不是镜子）、留一点光泽高光；清掉透明度贴图防它把不透明度乘下去。
            // 灯玻璃不在此列（只走车灯那条，见 lampMaterials）。
            let tintTokens = ["car_body_top_glass_1", "car_body_top_glass", "car_body_glass",
                              "lf_door_glass", "rf_door_glass", "lr_door_glass", "rr_door_glass"]
            // 不透明度与 applyMaterials 同口径：读车模设置「玻璃膜深浅」（app.glassTint，未设 = 0.92）
            let tintRaw = UserDefaults.standard.object(forKey: "app.glassTint") != nil
                ? UserDefaults.standard.double(forKey: "app.glassTint") : 0.92
            let tintValue = CGFloat(min(max(tintRaw, 0.55), 0.98))
            for node in geometryNodes(carRoot) {
                let name = (node.name ?? "").lowercased()
                guard tintTokens.contains(where: { name.contains($0) }),
                      let geo = node.geometry else { continue }
                geo.materials = geo.materials.map { src in
                    let m = src.copy() as! SCNMaterial
                    m.diffuse.contents = UIColor(red: 0.02, green: 0.025, blue: 0.035, alpha: 1)
                    m.transparency = tintValue
                    m.roughness.contents = 0.08
                    m.metalness.contents = 0.2
                    m.transparent.contents = nil
                    m.isDoubleSided = true
                    return m
                }
            }

            // —— 2. 车灯材质（emission 强度由 applyModelState 按锁状态驱动）——
            headlightMats = lampMaterials(carRoot,
                tokens: ["qiandadeng_headlight_glass", "qiandadeng_headlight_map_c"],
                emission: UIColor(red: 1.0, green: 0.93, blue: 0.78, alpha: 1))
            taillightMats = lampMaterials(carRoot,
                tokens: ["weideng_glass", "weideng_red_plastic", "weideng_map_c"],
                emission: UIColor(red: 1.0, green: 0.08, blue: 0.05, alpha: 1))

            // —— 3. 四门 pivot（铰链按门组 bbox 运行时求）——
            doorRigs = ["lf_door_", "rf_door_", "lr_door_", "rr_door_"].map { prefix in
                makeDoorRig(carRoot, prefix: prefix)
            }

            // —— 3b. 后视镜 pivot（v70 新 rig：镜子已随门组进了门 pivot，这里再给它
            // 套一层自己的子 pivot 供折叠旋转；门开合与镜折是父子两层，互不干扰）——
            mirrorRigs = ["lf_door_daochejing", "rf_door_daochejing"].compactMap { token in
                makeMirrorRig(carRoot, token: token)
            }

            // —— 5a. 天窗 pivot（前片 car_body_top_glass；后片 _1 是全景玻璃，不动）——
            let panelNodes = topmostNodes(carRoot) { name in
                name.contains("car_body_top_glass") && !name.contains("car_body_top_glass_1")
            }
            if let first = panelNodes.first, let parent = first.parent {
                let bb = unionBBox(panelNodes.flatMap { geometryNodes($0) }, in: parent)
                let hinge = SCNVector3((bb.min.x + bb.max.x) / 2, (bb.min.y + bb.max.y) / 2, bb.max.z - 0.02)
                let pivot = makePivot(parent: parent, at: hinge, nodes: panelNodes)
                sunroofPivot = pivot
                sunroofHome = pivot.position
                sunroofSlide = (bb.max.z - bb.min.z) * 0.82
            }

            // —— 5b. 后备箱 pivot（houbeixiang_* 与 trunk_* 整组跟盖走：盖面、内衬、撑杆、后牌照板）——
            let trunkNodes = topmostNodes(carRoot) { name in
                name.contains("houbeixiang_") || name.contains("trunk_")
            }
            if let first = trunkNodes.first, let parent = first.parent {
                let bb = unionBBox(trunkNodes.flatMap { geometryNodes($0) }, in: parent)
                let hinge = SCNVector3(0, bb.max.y - 0.05, bb.max.z - 0.03)
                trunkPivot = makePivot(parent: parent, at: hinge, nodes: trunkNodes)
            }
        }

        /// 车灯材质克隆收集：命中节点的材质 clone 后设 emission 色、强度归零待驱动
        private func lampMaterials(_ root: SCNNode, tokens: [String], emission: UIColor) -> [SCNMaterial] {
            var mats: [SCNMaterial] = []
            for node in geometryNodes(root) {
                let name = (node.name ?? "").lowercased()
                guard tokens.contains(where: { name.contains($0) }),
                      let geo = node.geometry else { continue }
                let cloned = geo.materials.map { src -> SCNMaterial in
                    let m = src.copy() as! SCNMaterial
                    m.emission.contents = emission
                    m.emission.intensity = 0
                    return m
                }
                geo.materials = cloned
                mats.append(contentsOf: cloned)
            }
            return mats
        }

        /// 一扇门的 pivot 骨架：该门全部前缀节点保位姿挂到铰链 pivot 下；
        /// 玻璃顶层节点单独留引用供升降（在 pivot 内，下滑改 local y，与开门互不冲突）
        private func makeDoorRig(_ carRoot: SCNNode, prefix: String) -> DoorRig? {
            let tops = topmostNodes(carRoot) { $0.contains(prefix) }
            guard let first = tops.first, let parent = first.parent else { return nil }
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

        /// 一面后视镜的折叠骨架（v70）：镜子顶层节点（lf/rf_door_daochejing，此时已在门 pivot 内）
        /// 保世界变换挂到一个子 pivot 下，折叠 = 子 pivot 绕竖轴（Y）旋转。
        /// 铰链点取镜子 bbox 的内侧下缘：x = 靠车身中线的一侧（左镜 min.x / 右镜 max.x）、
        /// y = min.y、z = 前后中点——贴着镜座根部转，收拢轨迹最像真车电动折叠。
        /// 折叠符号验算（模型车头 +Z、右手系绕 +Y 旋转 (x,z) → (x·cosθ + z·sinθ, −x·sinθ + z·cosθ)）：
        /// 左镜（+x 侧）外端相对铰链位移 (+d, 0)，θ = +75° 时外端 z 分量 = −d·sin75° < 0，
        /// 即向车尾（−Z）收拢贴向车门 → 左镜 +75°；右镜镜像对称 → −75°。
        private func makeMirrorRig(_ carRoot: SCNNode, token: String) -> MirrorRig? {
            guard let node = topmostNodes(carRoot, matching: { $0.contains(token) }).first,
                  let parent = node.parent else { return nil }
            let geos = geometryNodes(node)
            guard !geos.isEmpty else { return nil }
            let bb = unionBBox(geos, in: parent)
            let left = (bb.min.x + bb.max.x) / 2 > 0   // 与门 rig 同口径：+x = 左
            let hinge = SCNVector3(left ? bb.min.x : bb.max.x,
                                   bb.min.y,
                                   (bb.min.z + bb.max.z) / 2)
            let pivot = makePivot(parent: parent, at: hinge, nodes: [node])
            return MirrorRig(pivot: pivot,
                             foldedAngle: (left ? Float(75) : Float(-75)) * .pi / 180)
        }

        /// 演示开关 / 后视镜模式转发入口（照 setModelScale 的模式）：值变了才重算有效状态
        func setPlayOverrides(doors: Bool, windows: Bool, trunk: Bool, sunroof: Bool,
                              mirror: MirrorMode) {
            guard doors != playDoors || windows != playWindows || trunk != playTrunk
                || sunroof != playSunroof || mirror != mirrorMode else { return }
            playDoors = doors
            playWindows = windows
            playTrunk = trunk
            playSunroof = sunroof
            mirrorMode = mirror
            applyEffectiveState()
        }

        /// 状态同步入口：CarShowcase 在 condition 变化时经 updateUIView 转发调用。
        /// 只存原始真实状态，实际动画走合并层 applyEffectiveState。
        func applyModelState(_ s: CarModelState) {
            lastRawState = s
            applyEffectiveState()
        }

        /// 合并层：有效状态 = 真实状态，被演示开关覆盖（开 = 手动打开演示，关 = 跟随真实）；
        /// 后视镜按 mirrorMode 算（follow 用真实的跟随车锁值，open 恒展开，folded 恒折叠）。
        /// 与上次有效值同值直接 no-op（condition 周期刷新，不能反复重启动画）；
        /// 首次应用（lastEffectiveState == nil）无动画直接到位。
        private func applyEffectiveState() {
            guard let raw = lastRawState else { return }
            var s = raw
            if playDoors { s.doors = [true, true, true, true] }
            if playWindows { s.windows = [0.78, 0.78, 0.78, 0.78] }
            if playTrunk { s.trunkOpen = true }
            if playSunroof { s.sunroof = 2 }
            switch mirrorMode {
            case .folded: s.mirrorsFolded = true
            case .open: s.mirrorsFolded = false
            case .follow: break   // raw.mirrorsFolded 已是跟随车锁值（doorLock=0 折叠）
            }
            guard s != lastEffectiveState else { return }
            let first = lastEffectiveState == nil
            let prev = lastEffectiveState
            lastEffectiveState = s

            // 车灯：未锁点亮 / 已锁熄灭，0.4 秒淡变
            if first || prev?.lightsOn != s.lightsOn {
                SCNTransaction.begin()
                SCNTransaction.animationDuration = first ? 0 : 0.4
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                let v: CGFloat = s.lightsOn ? 1.0 : 0
                for m in headlightMats { m.emission.intensity = v }
                for m in taillightMats { m.emission.intensity = v }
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

            // 后备箱：前上缘 pivot 绕 X +48° 掀盖
            if let pivot = trunkPivot, first || prev?.trunkOpen != s.trunkOpen {
                SCNTransaction.begin()
                SCNTransaction.animationDuration = first ? 0 : 0.7
                SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                pivot.eulerAngles = SCNVector3(s.trunkOpen ? Float(48) * .pi / 180 : 0, 0, 0)
                SCNTransaction.commit()
            }

            // 后视镜折叠（v70）：有效值已在合并层按 mirrorMode 算好
            //（follow = 跟随车锁：doorLock 变化经 raw.mirrorsFolded 触发，与车灯联动同路）；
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
