//
//  CarViewerViewController.swift
//  离线 3D 看车：WKWebView + 本地资源 scheme + 原生 JS 桥
//
//  用法（Storyboard / 代码都行）：
//      let vc = CarViewerViewController(modelName: "model")   // Web/models/model.glb
//      present(vc, animated: true)
//
//  Xcode 配置要点见同目录 README.md（关键是 Web 目录要用「文件夹引用」而不是「分组」）
//

import UIKit
import WebKit

final class CarViewerViewController: UIViewController {

    // MARK: - 公开接口

    /// Web/models/<modelName>.glb
    private let modelName: String
    /// 资源目录名（必须是 bundle 里的文件夹引用，例如 "Web"）
    private let webFolder = "Web"

    init(modelName: String = "model") {
        self.modelName = modelName
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 组件

    private var webView: WKWebView!
    private let scheme = "carviewer"          // 自定义 scheme：避开 file:// 的 CSP / fetch 限制

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1)
        setupWebView()
        load()
    }

    private func setupWebView() {
        let conf = WKWebViewConfiguration()
        conf.setURLSchemeHandler(AssetSchemeHandler(folder: webFolder, scheme: scheme), forURLScheme: scheme)

        // 允许内联媒体、允许 JS 直接执行（默认就允许，这里只是显式声明）
        conf.allowsInlineMediaPlayback = true
        conf.mediaTypesRequiringUserActionForPlayback = []
        // iOS 17+ 建议置 false 以启用完整的 WebGL/Canvas 性能路径（自定义 scheme 下依旧生效）
        if #available(iOS 17.0, *) { conf.preferences.isElementFullscreenEnabled = true }

        let ucc = WKUserContentController()
        ucc.add(WeakMessageProxy(handler: self), name: "carViewer")   // JS -> 原生
        conf.userContentController = ucc

        webView = WKWebView(frame: .zero, configuration: conf)
        webView.navigationDelegate = self
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.allowsBackForwardNavigationGestures = false
        if #available(iOS 16.4, *) { webView.isInspectable = true }   // Safari 远程调试

        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func load() {
        // ?model=./models/model.glb  资源都在 Web/ 里，所以这里用相对路径
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "local"
        comps.path = "/index.html"
        comps.queryItems = [URLQueryItem(name: "model", value: "./models/\(modelName).glb")]
        guard let url = comps.url else { return }
        webView.load(URLRequest(url: url))
    }

    // MARK: - 原生 -> JS

    /// 通用调用：对应 Web/app.js 里的 window.api
    func call(_ cmd: String, value: Any? = nil) {
        let json: String
        if let v = value {
            let data = try? JSONSerialization.data(withJSONObject: ["cmd": cmd, "value": v], options: [])
            json = String(data: data ?? Data(), encoding: .utf8) ?? "{}"
        } else {
            json = "{\"cmd\":\"\(cmd)\"}"
        }
        webView.evaluateJavaScript("window.nativeCall(\(json.debugDescription))") { _, err in
            if let err = err { print("[CarViewer] eval error:", err) }
        }
    }

    // 便捷方法（可以直接接到你的按钮上）
    func setLight(_ on: Bool)      { call("setLight", value: on) }
    func setDoor(_ on: Bool)       { call("setDoor", value: on) }
    func setTrunk(_ on: Bool)      { call("setTrunk", value: on) }
    func setWindow(_ on: Bool)     { call("setWindow", value: on) }
    func setWheelSpin(_ on: Bool)  { call("setWheel", value: on) }
    func setPaint(_ index: Int)    { call("setPaint", value: index) }
    func setAutoRotate(_ on: Bool) { call("setAutoRotate", value: on) }
    func resetCamera()             { call("resetCamera") }

    deinit {
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "carViewer")
        webView?.stopLoading()
    }
}

// MARK: - JS -> 原生

extension CarViewerViewController: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController,
                              didReceive message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any],
              let event = payload["event"] as? String else { return }
        switch event {
        case "ready":
            // 模型与配置就绪：这里可以关掉原生 loading、拉取车漆列表等
            let paints = payload["paints"] as? [String] ?? []
            let anims = payload["animations"] as? [String] ?? []
            print("[CarViewer] ready paints=\(paints) animations=\(anims)")
            onReady?(paints, anims)
        case "error":
            print("[CarViewer] js error:", payload["message"] ?? "")
            onError?(payload["message"] as? String ?? "unknown")
        default:
            break
        }
    }
}

// MARK: - 回调

extension CarViewerViewController {
    /// 就绪回调（车漆名数组 / 动画名数组）
    var onReady: (([String], [String]) -> Void)? {
        get { _onReady }
        set { _onReady = newValue }
    }
    var onError: ((String) -> Void)? {
        get { _onError }
        set { _onError = newValue }
    }
}

private var _onReady: (([String], [String]) -> Void)?
private var _onError: ((String) -> Void)?

// MARK: - 本地资源 scheme handler

/// 把 bundle 里的文件夹映射成 carviewer://local/... ，正确返回 MIME（wasm / glb 都认）
final class AssetSchemeHandler: NSObject, WKURLSchemeHandler {

    private let rootFolder: String
    private let schemeName: String
    private let mime: [String: String] = [
        "html": "text/html; charset=utf-8",
        "js":  "text/javascript; charset=utf-8",
        "mjs": "text/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "json": "application/json; charset=utf-8",
        "glb": "model/gltf-binary",
        "gltf": "model/gltf+json",
        "bin": "application/octet-stream",
        "wasm": "application/wasm",
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "webp": "image/webp",
        "hdr": "application/octet-stream",
        "ktx2": "image/ktx2",
        "mp3": "audio/mpeg",
        "svg": "image/svg+xml",
    ]

    init(folder: String, scheme: String) {
        self.rootFolder = folder
        self.schemeName = scheme
        super.init()
    }

    private func fileURL(for url: URL) -> URL? {
        var path = url.path
        if path.isEmpty || path == "/" { path = "/index.html" }
        let base = Bundle.main.bundleURL.appendingPathComponent(rootFolder, isDirectory: true)
        let target = base.appendingPathComponent(String(path.dropFirst()))
        // 防目录穿越
        let standardized = target.standardizedFileURL
        guard standardized.path.hasPrefix(base.standardizedFileURL.path) else { return nil }
        return standardized
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = fileURL(for: url),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            task.didFailWithError(NSError(domain: "CarViewer", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "not found: \(task.request.url?.path ?? "")"
            ]))
            return
        }
        let ext = file.pathExtension.lowercased()
        let headers = [
            "Content-Type": mime[ext] ?? "application/octet-stream",
            "Content-Length": String(data.count),
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-cache",
        ]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { }
}

// MARK: - 导航

extension CarViewerViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        print("[CarViewer] navigation fail:", error)
        onError?(error.localizedDescription)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        print("[CarViewer] provisional fail:", error)
        onError?(error.localizedDescription)
    }
    // 不让页面乱跳外部链接
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        decisionHandler(url.scheme == scheme ? .allow : .cancel)
    }
}

// MARK: - 避免 WKUserContentController 强引用 VC

final class WeakMessageProxy: NSObject, WKScriptMessageHandler {
    weak var handler: WKScriptMessageHandler?
    init(handler: WKScriptMessageHandler) { self.handler = handler }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        handler?.userContentController(c, didReceive: m)
    }
}