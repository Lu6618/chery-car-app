import SwiftUI

/// v230：离线 3D 看车（瑞虎9X）——官网同款渲染整包塞进
/// WKWebView（Web/ 文件夹引用 + carviewer:// scheme，全离线），
/// 本屏只做原生外壳：关闭键、加载/错误态、底部控制面板
/// （大灯 / 车门 / 后备箱 / 车窗 / 车轮转 / 自动旋转 / 复位
/// 视角 / 车漆），按钮经 CarViewerViewController 的 JS 桥落地。
/// 入口在设置页通用行末「3D 看车 · 瑞虎9X」。
struct CarViewerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var bridge = CarViewerBridge()

    @State private var lightOn = false
    @State private var doorOn = false
    @State private var trunkOn = false
    @State private var windowOn = false
    @State private var wheelOn = false
    @State private var rotateOn = false
    @State private var paintIndex = 0

    /// onReady 前的占位车漆（与 meta.json 同序，就绪后以页面回传为准）
    private static let fallbackPaints = ["钛金灰", "珍珠白", "墨玉黑", "冰川银"]

    private var paints: [String] {
        bridge.paints.isEmpty ? Self.fallbackPaints : bridge.paints
    }

    var body: some View {
        ZStack {
            // 页面场景底色 #0d1016（Web/index.html 同值），加载期不露白
            Color(red: 13.0 / 255, green: 16.0 / 255, blue: 22.0 / 255)
                .ignoresSafeArea()
            CarViewerContainer(bridge: bridge)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer()
                controlPanel
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 10)
            .padding(.bottom, 14)

            if !bridge.ready {
                loadingOverlay
            }
        }
    }

    // MARK: 顶栏（标题 + 关闭）

    private var topBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("瑞虎9X · 3D 看车")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("官网同款渲染 · 离线")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.tile))
                    .overlay(Circle().strokeBorder(Color.hairline, lineWidth: 1))
            }
            .buttonStyle(PressableButtonStyle())
        }
    }

    // MARK: 加载 / 错误

    private var loadingOverlay: some View {
        VStack(spacing: 12) {
            if let message = bridge.error {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Color.mint)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.softWhite)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            } else {
                ProgressView()
                    .tint(Color.softWhite)
                    .scaleEffect(1.2)
                Text("正在加载模型…")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.dimText)
            }
        }
    }

    // MARK: 底部控制面板（与设置页 moduleTile 同一视觉语言）

    private var controlPanel: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                toggleTile("lightbulb.fill", "大灯", on: lightOn) {
                    lightOn.toggle(); bridge.vc?.setLight(lightOn)
                }
                toggleTile("door.left.hand.open", "车门", on: doorOn) {
                    doorOn.toggle(); bridge.vc?.setDoor(doorOn)
                }
                toggleTile("car.side.rear.open.fill", "后备箱", on: trunkOn) {
                    trunkOn.toggle(); bridge.vc?.setTrunk(trunkOn)
                }
            }
            HStack(spacing: 10) {
                toggleTile("rectangle.topthird.inset.filled", "车窗", on: windowOn) {
                    windowOn.toggle(); bridge.vc?.setWindow(windowOn)
                }
                toggleTile("fanblades.fill", "车轮转", on: wheelOn) {
                    wheelOn.toggle(); bridge.vc?.setWheelSpin(wheelOn)
                }
                toggleTile("rotate.3d", "自动旋转", on: rotateOn) {
                    rotateOn.toggle(); bridge.vc?.setAutoRotate(rotateOn)
                }
            }
            HStack(spacing: 10) {
                paintSelector
                resetTile
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 22).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 22)
            .strokeBorder(Color.hairline, lineWidth: 1))
    }

    /// 开关格：与设置页 moduleTile 同式（图标在上、名在下；
    /// 开启时薄荷色描边高亮）
    private func toggleTile(_ icon: String, _ title: String, on: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(on ? Color.mint : Color.titanium)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 16)
                .fill(Color.white.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(on ? Color.mint : Color.hairline,
                              lineWidth: on ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 车漆选择：onReady 回传的车漆名横排胶囊，点选即换漆
    private var paintSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(paints.enumerated()), id: \.offset) { idx, name in
                    Button {
                        paintIndex = idx
                        bridge.vc?.setPaint(idx)
                    } label: {
                        Text(name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(paintIndex == idx
                                             ? Color.mint : Color.softWhite)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Capsule()
                                .fill(Color.white.opacity(0.04)))
                            .overlay(Capsule()
                                .strokeBorder(paintIndex == idx
                                              ? Color.mint : Color.hairline,
                                              lineWidth: paintIndex == idx ? 1.5 : 1))
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var resetTile: some View {
        Button { bridge.vc?.resetCamera() } label: {
            HStack(spacing: 6) {
                Image(systemName: "scope")
                    .font(.system(size: 14, weight: .light))
                Text("复位视角")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Color.titanium)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Capsule().fill(Color.white.opacity(0.04)))
            .overlay(Capsule().strokeBorder(Color.hairline, lineWidth: 1))
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// VC 桥：持有 CarViewerViewController 实例并把 onReady /
/// onError 回调转成 SwiftUI 可观察状态（回调在主线程触发）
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

/// CarViewerViewController 的 SwiftUI 包装（VC 自带全屏呈现
/// 样式与 scheme handler，本层只负责创建与回调接线）
struct CarViewerContainer: UIViewControllerRepresentable {
    let bridge: CarViewerBridge

    func makeUIViewController(context: Context) -> CarViewerViewController {
        let vc = CarViewerViewController(modelName: "model")
        bridge.attach(vc)
        return vc
    }

    func updateUIViewController(_ uiViewController: CarViewerViewController,
                                context: Context) {}
}
