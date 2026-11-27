import SwiftUI
import SceneKit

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
    @EnvironmentObject private var store: AppStore
    @State private var topView = false
    @State private var showTires = false

    var body: some View {
        ZStack {
            if let url = Self.modelURL {
                SceneCarView(modelURL: url) { top in
                    topView = top
                    showTires = top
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

    private func tireText(kpa key: String, tempKeys: [String]) -> String {
        let raw = store.condStr(key)
        guard let v = Double(raw) else { return "-" }
        var s = String(format: "%.2f bar", v / 100.0)
        for tk in tempKeys {
            let t = store.condStr(tk)
            if t != "-" { s += " · \(t)℃"; break }
        }
        return s
    }

    private var lf: String { tireText(kpa: "leftFrontTyrekPa", tempKeys: ["leftFrontTyreTemp", "leftFrontTireTemp", "leftFrontTyreTemperature", "leftFrontTemperature"]) }
    private var rf: String { tireText(kpa: "rightFrontTyrekPa", tempKeys: ["rightFrontTyreTemp", "rightFrontTireTemp", "rightFrontTyreTemperature", "rightFrontTemperature"]) }
    private var lr: String { tireText(kpa: "leftRearTyrekPa", tempKeys: ["leftRearTyreTemp", "leftRearTireTemp", "leftRearTyreTemperature", "leftRearTemperature"]) }
    private var rr: String { tireText(kpa: "rightRearTyrekPa", tempKeys: ["rightRearTyreTemp", "rightRearTireTemp", "rightRearTyreTemperature", "rightRearTemperature"]) }

    private func tireLabel(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.65))
            Text(value)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// 俯视图四角标签（车头朝上：左前 / 右前 / 左后 / 右后）
    private var tireCorners: some View {
        VStack {
            HStack {
                tireLabel("左前", lf)
                Spacer()
                tireLabel("右前", rf)
            }
            Spacer()
            HStack {
                tireLabel("左后", lr)
                Spacer()
                tireLabel("右后", rr)
            }
        }
        .padding(6)
        .transition(.opacity)
    }

    /// 占位图模式的胎压面板（2×2）
    private var tireGrid: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                tireLabel("左前", lf)
                tireLabel("左后", lr)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                tireLabel("右前", rf)
                tireLabel("右后", rr)
            }
        }
    }
}

// MARK: - SceneKit 视图（仅当模型文件在包内时才会实例化）

private struct SceneCarView: UIViewRepresentable {
    let modelURL: URL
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

        let scene = SCNScene()
        // 场景背景与 app 背景同色（#B3AEA8），展示区与页面无缝一体
        scene.background.contents = UIColor(red: 0.702, green: 0.682, blue: 0.659, alpha: 1)
        view.scene = scene
        context.coordinator.attach(view: view)

        // 环境反射（PBR 金属漆面需要）：代码生成的暗色渐变环境图
        scene.lightingEnvironment.contents = Self.environmentImage()
        scene.lightingEnvironment.intensity = 0.38

        // 相机（默认前 3/4 视角）
        let camNode = SCNNode()
        camNode.camera = SCNCamera()
        camNode.camera?.zFar = 100
        Coordinator.setCamera(camNode, position: SCNVector3(3.35, 1.4, 3.35),
                              target: SCNVector3(0, 0.40, 0), up: SCNVector3(0, 1, 0))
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
        spot.light?.castsShadow = true
        spot.light?.shadowRadius = 6
        spot.light?.shadowMapSize = CGSize(width: 1024, height: 1024)
        spot.position = SCNVector3(0, 9, 2.5)
        spot.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(spot)

        // 地面：径向渐暗圆面，边缘淡出到全透明（与任意底色无缝衔接，不受灯光影响）
        let ground = SCNNode(geometry: SCNPlane(width: 30, height: 30))
        ground.geometry?.firstMaterial?.diffuse.contents = Self.groundImage()
        ground.geometry?.firstMaterial?.lightingModel = .constant
        ground.geometry?.firstMaterial?.isDoubleSided = false
        ground.eulerAngles.x = -.pi / 2
        ground.position.y = -0.01
        scene.rootNode.addChildNode(ground)

        let blob = SCNNode(geometry: SCNPlane(width: 5.8, height: 2.7))
        blob.geometry?.firstMaterial?.diffuse.contents = Self.shadowBlobImage()
        blob.geometry?.firstMaterial?.writesToDepthBuffer = false
        blob.eulerAngles.x = -.pi / 2
        blob.position.y = 0.005
        scene.rootNode.addChildNode(blob)

        // 模型：加载 → 归一化尺寸/中心 → 按件赋材质 → 交给手动拖动旋转
        if let carScene = try? SCNScene(url: modelURL, options: nil) {
            let pivot = SCNNode()
            for child in carScene.rootNode.childNodes {
                child.removeFromParentNode()
                pivot.addChildNode(child)
            }
            Self.normalize(pivot)
            Self.applyMaterials(pivot)
            scene.rootNode.addChildNode(pivot)
            context.coordinator.setCarPivot(pivot)
            context.coordinator.startAutoRotate(pivot)
        }
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {}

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
    private static func applyMaterials(_ root: SCNNode) {
        let silver = UIColor(red: 0.70, green: 0.73, blue: 0.77, alpha: 1)
        root.enumerateChildNodes { node, _ in
            guard let geo = node.geometry else { return }
            let nodeName = (node.name ?? "").lowercased()
            for mat in geo.materials {
                mat.lightingModel = .physicallyBased
                let key = nodeName + "|" + (mat.name ?? "").lowercased()
                if key.contains("glass") || key.contains("window") {
                    // 深色玻璃：近黑、低粗糙、轻微透光
                    mat.diffuse.contents = UIColor(red: 0.03, green: 0.04, blue: 0.05, alpha: 1)
                    mat.metalness.contents = 0.15
                    mat.roughness.contents = 0.06
                    mat.transparency = 0.25
                } else if key.contains("tire") || key.contains("tyre") {
                    if !hasTexture(mat) {
                        mat.diffuse.contents = UIColor(white: 0.02, alpha: 1)
                    }
                    mat.metalness.contents = 0.0
                    mat.roughness.contents = 0.95
                    mat.transparency = 1.0
                } else if key.contains("rim") || key.contains("wheel") || key.contains("hub") {
                    mat.diffuse.contents = UIColor(red: 0.80, green: 0.82, blue: 0.86, alpha: 1)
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
                    if !hasTexture(mat) {
                        mat.diffuse.contents = UIColor(white: 0.07, alpha: 1)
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
                    // 车漆（钻石银）：有贴图用 multiply 染色保细节，无贴图直接给银色
                    if hasTexture(mat) {
                        mat.multiply.contents = silver
                    } else {
                        mat.diffuse.contents = silver
                    }
                    mat.metalness.contents = 0.85
                    mat.roughness.contents = 0.36
                    mat.transparency = 1.0
                }
                // 未知材质：保留 USD 原样（diffuse/金属度/粗糙度都不动）
            }
        }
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
                    center: UIColor(white: 0, alpha: 0.55),
                    edge: UIColor(white: 0, alpha: 0))
    }

    // MARK: Coordinator（横向自转 + 手动横向拖动 + 单击俯视）

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let onTopViewChange: (Bool) -> Void
        weak var cameraNode: SCNNode?
        private weak var carPivot: SCNNode?
        private var topView = false
        private var yaw: Float = 0
        private var lastPanEnd: Date = .distantPast
        private var resumeWork: DispatchWorkItem?

        /// 俯视时车头朝上的目标 yaw（模型原始朝向车头 +Z，俯视相机屏幕上 = -Z，故转 π）
        private let topViewYawBase: Float = .pi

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
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.delegate = self
            view.addGestureRecognizer(pan)
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.numberOfTapsRequired = 1
            view.addGestureRecognizer(tap)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func setCarPivot(_ pivot: SCNNode) {
            carPivot = pivot
        }

        /// 横向 360° 自动旋转（慢速，40 秒一圈，只转 yaw，永远看不到车底）
        func startAutoRotate(_ pivot: SCNNode) {
            let spin = SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 40)
            pivot.runAction(SCNAction.repeatForever(spin), forKey: "spin")
        }

        /// 拖动旋转：只允许与自转同轴的横向旋转（yaw），约 0.32°/pt，从构造上杜绝翻出车底。
        /// 拖动时暂停自转，松手 3 秒后恢复。
        @objc private func handlePan(_ g: UIPanGestureRecognizer) {
            guard !topView, let pivot = carPivot, let view = g.view else { return }
            switch g.state {
            case .began:
                resumeWork?.cancel()
                pivot.removeAction(forKey: "spin")
                yaw = pivot.eulerAngles.y
            case .ended, .cancelled, .failed:
                lastPanEnd = Date()
                resumeWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, let pivot = self.carPivot else { return }
                    self.startAutoRotate(pivot)
                }
                resumeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
            default:
                break
            }
            guard g.state == .changed else { return }
            let t = g.translation(in: view)
            g.setTranslation(.zero, in: view)
            yaw += Float(t.x) * 0.0055
            pivot.eulerAngles = SCNVector3(0, yaw, 0)
        }

        /// 单击车辆：切换俯视。俯视时车头固定朝上、相机更低（模型更大）、自转暂停；
        /// 再单击回到 3/4 视角并恢复自转。刚拖动结束的那一下不触发（防误触）。
        @objc private func handleTap(_ g: UITapGestureRecognizer) {
            guard let cam = cameraNode, let pivot = carPivot else { return }
            if Date().timeIntervalSince(lastPanEnd) < 0.25 { return }
            topView.toggle()
            resumeWork?.cancel()
            pivot.removeAction(forKey: "spin")
            // 先同步真实角度：自转一直在改 pivot，本地 yaw 变量会过期，必须以节点当前值为准
            yaw = pivot.eulerAngles.y
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.8
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            if topView {
                // yaw 就近对齐到车头朝上；相机朝向用显式 up 锁定，杜绝俯视正上方 lookAt 的滚转歧义
                let twoPi: Float = .pi * 2
                let target = topViewYawBase + twoPi * ((yaw - topViewYawBase) / twoPi).rounded()
                yaw = target
                pivot.eulerAngles = SCNVector3(0, target, 0)
                Coordinator.setCamera(cam, position: SCNVector3(0, 6.0, 0.02),
                                      target: SCNVector3(0, 0.3, 0), up: SCNVector3(0, 0, -1))
            } else {
                Coordinator.setCamera(cam, position: SCNVector3(3.35, 1.4, 3.35),
                                      target: SCNVector3(0, 0.40, 0), up: SCNVector3(0, 1, 0))
            }
            SCNTransaction.commit()
            if !topView {
                startAutoRotate(pivot)
            }
            onTopViewChange(topView)
        }
    }
}
