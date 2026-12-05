import SwiftUI
import UIKit

/// 首页 WebView 展示位（v233）：展示车型选到「瑞虎9X · 官网
/// 渲染」（CarModelKind.tiggo9xWeb）时，首页展示区改用
/// WKWebView 官网同款渲染（CarViewerViewController + Web/
/// 整包），车辆实时状态经 JS
/// 桥驱动车门 / 后备箱 / 车窗 / 车灯 / 车漆 / 自转；其余车型
/// 仍走 SceneKit 原路（CarShowcase 分流，本文件不涉及）。
///
/// 状态下发纪律：页面 ready 前只显示占位，ready 后整包推
/// 一次；之后任一信号变化即整包重推（页面侧 setDoor 等均为
/// 幂等开关量，重推无副作用）。页面报错（onError）→ 回调
/// 上层，CarShowcase 据此回退 SceneKit 展示（按自动识别车
/// 型），不留黑洞。
///
/// v234（Lu 定）：首页背景换成官网舞台观感——本展示位在
/// CarShowcase 里本就是全屏铺底（HomeView 的 ZStack 底层 +
/// ignoresSafeArea），v234 把 WebView 后面的原生底从页面深
/// 色 #0d1016 换成官网舞台的竖向浅灰渐变（#787E86 →
/// #A9AEB3 → #D8DADB）：页面场景没画到的区域（环境球/地
/// 面盘之外）透出这层渐变，与舞台同色系连成一片，不再是
/// 「深色 App 里贴了一块网页」的生硬矩形。加载期同渐变整
/// 层盖住（配深色转圈/文案，浅底可读），ready 后撤下。其
/// 余车型首页一字不动（本文件只服务 web 车型）。
struct WebCarShowcase: View {
    /// 生效展示状态（CarShowcase 已合并演示覆盖：demoState ?? 真实状态）
    let state: CarModelState
    /// 生效车灯（演示直连通道优先，否则取状态快照的 lightsOn）
    let lights: Bool
    /// 车漆在本车型色表（CarPaintPalette.tiggo9xWeb）中的下标
    let paintIndex: Int
    /// 自动旋转（跟随 app.modelRotateSpeed：off = false，其余 = true）
    let autoRotate: Bool
    /// 首页控制层唤起态（v235）：变化即下发页面 setHomePanel
    /// 双机位（收起居中偏上 / 唤起上移让位）；不进 pushState
    /// 整包重推，免得状态轮询反复触发机位补间打断手动旋转
    var panelExpanded: Bool = false
    var onModelTap: (() -> Void)? = nil
    var onEnterDemo: (() -> Void)? = nil
    var acPanelOpen: Bool = false
    var onBlankTap: (() -> Void)? = nil
    /// 页面加载失败 → 上层回退 SceneKit
    var onError: (() -> Void)? = nil

    @StateObject private var bridge = CarViewerBridge()

    /// 官网舞台竖向渐变（v234）：上深下浅的浅灰展厅底，
    /// 与页面环境球/地面盘同色系；既是加载期占位底，也是
    /// WebView 透明区的透出底
    private var stageGradient: some View {
        LinearGradient(stops: [
            .init(color: Color(red: 0x78 / 255.0, green: 0x7E / 255.0, blue: 0x86 / 255.0),
                  location: 0),
            .init(color: Color(red: 0xA9 / 255.0, green: 0xAE / 255.0, blue: 0xB3 / 255.0),
                  location: 0.5),
            .init(color: Color(red: 0xD8 / 255.0, green: 0xDA / 255.0, blue: 0xDB / 255.0),
                  location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        ZStack {
            // v234：原生底 = 官网舞台渐变（原 #0d1016 页面深色已去）
            stageGradient
            WebCarViewerContainer(bridge: bridge,
                                  onModelTap: onModelTap,
                                  onEnterDemo: onEnterDemo,
                                  acPanelOpen: acPanelOpen,
                                  onBlankTap: onBlankTap)
            if !bridge.ready {
                // 加载期整层同渐变盖住页面自身的深色载入幕：
                // 从第一帧起就是舞台色，不闪深底；转圈/文案用
                // 深色调（浅底上可读，与舞台上的深色玻璃卡同理）
                ZStack {
                    stageGradient
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(Color(white: 0.28))
                            .scaleEffect(1.2)
                        Text("正在加载模型…")
                            .font(.system(size: 13))
                            .foregroundStyle(Color(white: 0.28))
                    }
                }
            }
        }
        .onChange(of: bridge.ready) { _, ready in
            if ready {
                pushState()
                // 页面默认收起机位；若就绪时控制层已唤起，
                // 补推一次当前机位（常态收起时为无害同值补间）
                bridge.vc?.setHomePanel(panelExpanded)
            }
        }
        .onChange(of: panelExpanded) { _, expanded in
            // VC 未就绪时自动排队、ready 后 flush
            bridge.vc?.setHomePanel(expanded)
        }
        .onChange(of: state) { _, _ in pushState() }
        .onChange(of: lights) { _, _ in pushState() }
        .onChange(of: paintIndex) { _, _ in pushState() }
        .onChange(of: autoRotate) { _, _ in pushState() }
        .onChange(of: bridge.error) { _, message in
            if message != nil { onError?() }
        }
    }

    /// 整包下发当前全部信号（ready 前调用自动跳过——VC 自身
    /// 也有未就绪队列，这里再挡一层，保证只在 ready 后发）
    private func pushState() {
        guard bridge.ready, let vc = bridge.vc else { return }
        vc.setDoor(state.doors.contains(true))
        vc.setTrunk(state.trunkOpen)
        vc.setWindow(state.windows.contains { $0 > 0 })
        vc.setLight(lights)
        vc.setPaint(paintIndex)
        vc.setAutoRotate(autoRotate)
    }
}

/// 首页版 CarViewerViewController 包装：给 webView 叠两个
/// 不打断页面手势的点按识别器——
/// 单击 = 与 SceneKit 展示位同语义（切换首页控制层；空调面
/// 板打开时先收面板）、双指双击 = 进演示模式。
/// cancelsTouchesInView = false + 同时识别放行：页面的拖动
/// 旋转 / 捏合缩放照常工作，点按只是旁路观察。
private struct WebCarViewerContainer: UIViewControllerRepresentable {
    let bridge: CarViewerBridge
    var onModelTap: (() -> Void)?
    var onEnterDemo: (() -> Void)?
    var acPanelOpen: Bool
    var onBlankTap: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> CarViewerViewController {
        let vc = CarViewerViewController(modelName: "model")
        // v234：VC 在 viewDidLoad 里给自己刷了深底（0.05/0.06/
        // 0.09），会挡在透明 WebView 后面把舞台渐变盖死——首页
        // 路径清掉它，让页面没画到的区域直接透出 SwiftUI 的舞
        // 台渐变。访问 .view 先触发 viewDidLoad，再覆写为透明，
        // 顺序即如此
        vc.view.backgroundColor = .clear
        bridge.attach(vc)
        let coord = context.coordinator
        coord.refresh(onModelTap: onModelTap, onEnterDemo: onEnterDemo,
                      acPanelOpen: acPanelOpen, onBlankTap: onBlankTap)

        let tap = UITapGestureRecognizer(target: coord,
                                         action: #selector(Coordinator.handleTap))
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        tap.delegate = coord
        vc.view.addGestureRecognizer(tap)

        let demoTap = UITapGestureRecognizer(target: coord,
                                             action: #selector(Coordinator.handleDemoTap))
        demoTap.numberOfTapsRequired = 2
        demoTap.numberOfTouchesRequired = 2
        demoTap.cancelsTouchesInView = false
        demoTap.delegate = coord
        vc.view.addGestureRecognizer(demoTap)
        return vc
    }

    func updateUIViewController(_ uiViewController: CarViewerViewController,
                                context: Context) {
        context.coordinator.refresh(onModelTap: onModelTap,
                                    onEnterDemo: onEnterDemo,
                                    acPanelOpen: acPanelOpen,
                                    onBlankTap: onBlankTap)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var onModelTap: (() -> Void)?
        private var onEnterDemo: (() -> Void)?
        private var acPanelOpen = false
        private var onBlankTap: (() -> Void)?

        func refresh(onModelTap: (() -> Void)?, onEnterDemo: (() -> Void)?,
                     acPanelOpen: Bool, onBlankTap: (() -> Void)?) {
            self.onModelTap = onModelTap
            self.onEnterDemo = onEnterDemo
            self.acPanelOpen = acPanelOpen
            self.onBlankTap = onBlankTap
        }

        @objc func handleTap() {
            if acPanelOpen { onBlankTap?() } else { onModelTap?() }
        }

        @objc func handleDemoTap() { onEnterDemo?() }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

/// VC 桥（v230 建、v235 随设置页全屏看车屏删除迁入本文件）：
/// 持有 CarViewerViewController 实例并把 onReady / onError
/// 回调转成 SwiftUI 可观察状态（回调在主线程触发）
final class CarViewerBridge: ObservableObject {
    @Published var ready = false
    @Published var error: String?
    @Published var paints: [String] = []
    weak var vc: CarViewerViewController?

    func attach(_ vc: CarViewerViewController) {
        self.vc = vc
        vc.onReady = { [weak self] paints, _, _ in
            self?.paints = paints
            self?.error = nil
            self?.ready = true
        }
        vc.onError = { [weak self] message in
            self?.error = message
        }
    }
}
