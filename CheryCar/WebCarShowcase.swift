import SwiftUI
import UIKit

/// 首页 WebView 展示位（v233）：展示车型选到「瑞虎9X · 官网
/// 渲染」（CarModelKind.tiggo9xWeb）时，首页展示区改用
/// WKWebView 官网同款渲染（与设置页「3D 看车」同一个
/// CarViewerViewController + Web/ 整包），车辆实时状态经 JS
/// 桥驱动车门 / 后备箱 / 车窗 / 车灯 / 车漆 / 自转；其余车型
/// 仍走 SceneKit 原路（CarShowcase 分流，本文件不涉及）。
///
/// 状态下发纪律：页面 ready 前只显示占位（页面底色 + 转圈，
/// 与 CarViewerScreen 同式），ready 后整包推一次；之后任一
/// 信号变化即整包重推（页面侧 setDoor 等均为幂等开关量，
/// 重推无副作用）。页面报错（onError）→ 回调上层，CarShowcase
/// 据此回退 SceneKit 展示（按自动识别车型），不留黑洞。
struct WebCarShowcase: View {
    /// 生效展示状态（CarShowcase 已合并演示覆盖：demoState ?? 真实状态）
    let state: CarModelState
    /// 生效车灯（演示直连通道优先，否则取状态快照的 lightsOn）
    let lights: Bool
    /// 车漆在本车型色表（CarPaintPalette.tiggo9xWeb）中的下标
    let paintIndex: Int
    /// 自动旋转（跟随 app.modelRotateSpeed：off = false，其余 = true）
    let autoRotate: Bool
    var onModelTap: (() -> Void)? = nil
    var onEnterDemo: (() -> Void)? = nil
    var acPanelOpen: Bool = false
    var onBlankTap: (() -> Void)? = nil
    /// 页面加载失败 → 上层回退 SceneKit
    var onError: (() -> Void)? = nil

    @StateObject private var bridge = CarViewerBridge()

    var body: some View {
        ZStack {
            // 页面场景底色 #0d1016（Web/index.html 同值），加载期不露白
            Color(red: 13.0 / 255, green: 16.0 / 255, blue: 22.0 / 255)
            WebCarViewerContainer(bridge: bridge,
                                  onModelTap: onModelTap,
                                  onEnterDemo: onEnterDemo,
                                  acPanelOpen: acPanelOpen,
                                  onBlankTap: onBlankTap)
            if !bridge.ready {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(Color.softWhite)
                        .scaleEffect(1.2)
                    Text("正在加载模型…")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dimText)
                }
            }
        }
        .onChange(of: bridge.ready) { _, ready in
            if ready { pushState() }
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

/// 首页版 CarViewerViewController 包装：在 CarViewerScreen 的
/// 包装之外给 webView 叠两个不打断页面手势的点按识别器——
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
