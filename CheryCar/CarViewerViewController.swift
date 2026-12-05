//
//  CarViewerViewController.swift
//  全效果控制器：把官网 3D 看车页面上「能点的每一样」都变成原生方法
//
//  页面：Web/index.html（纯展示） / Web/panel.html（自带控制台，方便对照）
//  渲染：本地 three.js + glb，完全离线
//

import UIKit
import WebKit

final class CarViewerViewController: UIViewController {

    // MARK: - 配置

    /// Web/models/<modelName>.glb
    let modelName: String
    /// 载入哪个页面：index.html 纯展示；panel.html 自带网页控制台
    let pageName: String
    private let webFolder = "Web"
    private let scheme = "carviewer"

    init(modelName: String = "model", page: String = "index.html") {
        self.modelName = modelName
        self.pageName = page
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 生命周期

    private(set) var webView: WKWebView!
    private var isReady = false
    private var pendingCalls: [(String, Any?)] = []

    /// 模型就绪回调：(车漆名, 动画名, 开关组名)
    var onReady: (([String], [String], [String]) -> Void)?
    var onError: ((String) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1)
        setupWebView()
        load()
    }

    private func setupWebView() {
        let conf = WKWebViewConfiguration()
        conf.setURLSchemeHandler(AssetSchemeHandler(folder: webFolder, scheme: scheme), forURLScheme: scheme)
        conf.allowsInlineMediaPlayback = true
        conf.mediaTypesRequiringUserActionForPlayback = []

        let ucc = WKUserContentController()
        ucc.add(WeakMessageProxy(handler: self), name: "carViewer")
        conf.userContentController = ucc

        webView = WKWebView(frame: .zero, configuration: conf)
        webView.navigationDelegate = self
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        if #available(iOS 16.4, *) { webView.isInspectable = true }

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
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "local"
        comps.path = "/\(pageName)"
        comps.queryItems = [URLQueryItem(name: "model", value: "./models/\(modelName).glb")]
        guard let url = comps.url else { return }
        webView.load(URLRequest(url: url))
    }

    // MARK: - 调用通道

    /// 通用调用。value 支持 Bool / Int / Double / String / nil
    @discardableResult
    func call(_ cmd: String, value: Any? = nil) -> Bool {
        guard isReady else { pendingCalls.append((cmd, value)); return false }
        var payload: [String: Any] = ["cmd": cmd]
        if let v = value { payload["value"] = v }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return false }
        // 用 JSON.stringify 包一层，避免手写转义出错
        webView.evaluateJavaScript("window.nativeCall(\(json.debugDescription))") { _, err in
            if let err = err { print("[CarViewer] eval error:", err) }
        }
        return true
    }

    /// 取 JS 返回值（同步不了，走回调）
    func evaluate<T>(_ expression: String, as type: T.Type, _ completion: @escaping (T?) -> Void) {
        webView.evaluateJavaScript(expression) { result, err in
            if let err = err { print("[CarViewer] eval error:", err); completion(nil); return }
            completion(result as? T)
        }
    }

    // MARK: - 车漆 / 动画

    func setPaint(_ index: Int)                 { call("setPaint", value: index) }
    func setPaint(named name: String, _ completion: ((Bool) -> Void)? = nil) {
        evaluate("JSON.stringify(window.api.listPaints())", as: String.self) { json in
            guard let json = json, let data = json.data(using: .utf8),
                  let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                completion?(false); return
            }
            if let hit = list.first(where: { ($0["name"] as? String) == name }),
               let idx = hit["index"] as? Int {
                self.call("setPaint", value: idx); completion?(true)
            } else { completion?(false) }
        }
    }

    /// 任意动画片段：playClip("open_lf_door")，reverse 倒放，loop 循环
    func playClip(_ name: String, reverse: Bool = false, loop: Bool = false) {
        let payload: [String: Any] = ["cmd": "playClip", "value": [name, reverse, loop]]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.nativeCall(\(json.debugDescription))")
    }

    // MARK: - 动作

    func setDoor(_ on: Bool)     { call("setDoor", value: on) }
    func setTrunk(_ on: Bool)    { call("setTrunk", value: on) }
    func setWindow(_ on: Bool)   { call("setWindow", value: on) }
    func setWheelSpin(_ on: Bool){ call("setWheel", value: on) }

    // MARK: - 灯光

    func setLight(_ on: Bool)    { call("setLight", value: on) }

    // MARK: - 官网那些配置类效果

    /// 内饰：brown / black / zise
    func setInterior(_ key: String) { call("setInterior", value: key) }
    /// 座椅：5 / 7
    func setSeats(_ count: Int)     { call("setSeats", value: count) }
    /// 车顶：black（黑车顶） / body（车漆色）
    func setRoof(_ key: String)     { call("setRoof", value: key) }
    /// 轮毂样式：1 / 2
    func setWheelStyle(_ index: Int){ call("setWheelStyle", value: index) }
    /// 驱动：4wd / 2wd
    func setDrive(_ key: String)    { call("setDrive", value: key) }
    /// 前后装饰：high / low
    func setTrim(_ key: String)     { call("setTrim", value: key) }
    /// 一键启动效果
    func setOneKeyStart(_ on: Bool) { call("setOneKeyStart", value: on) }
    /// 车身尺寸标注线
    func setSizeLine(_ on: Bool)    { call("setSizeLine", value: on) }
    /// 卖点热点标注
    func setHotspots(_ on: Bool)    { call("setHotspots", value: on) }

    // MARK: - 相机 / 展示

    /// front / front45 / side / rear / top / interior
    func setCameraPreset(_ name: String) { call("setCameraPreset", value: name) }
    func resetCamera()                   { call("resetCamera") }
    /// 首页控制层唤起/收起（v235）：页面双机位补间切换
    ///（收起 = 车居中偏上高俯角；唤起 = 车上移让位）
    func setHomePanel(_ expanded: Bool) { call("setHomePanel", value: expanded) }
    func setAutoRotate(_ on: Bool)       { call("setAutoRotate", value: on) }
    func setWireframe(_ on: Bool)        { call("setWireframe", value: on) }

    // MARK: - 原始开关组（ModelSwitching 全量）

    /// 直接操作官网的任意一组切换：applySwitch("neishi_brown", true)
    func applySwitch(_ name: String, _ on: Bool) { call("applySwitch", value: [name, on]) }

    /// 拿到全部开关组，用来动态生成原生按钮
    func fetchSwitches(_ completion: @escaping ([[String: Any]]) -> Void) {
        evaluate("JSON.stringify(window.api.listSwitches())", as: String.self) { json in
            guard let json = json, let data = json.data(using: .utf8),
                  let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
                completion([]); return
            }
            completion(arr)
        }
    }

    func fetchPaints(_ completion: @escaping ([[String: Any]]) -> Void) {
        evaluate("JSON.stringify(window.api.listPaints())", as: String.self) { json in
            guard let json = json, let data = json.data(using: .utf8),
                  let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
                completion([]); return
            }
            completion(arr)
        }
    }

    /// 调试用：打印所有节点名（USDZ/命名核对时有用）
    func dumpNodeNames(_ completion: @escaping ([String]) -> Void) {
        evaluate("JSON.stringify(window.api.dumpHierarchy())", as: String.self) { json in
            guard let json = json, let data = json.data(using: .utf8),
                  let arr = (try? JSONSerialization.jsonObject(with: data)) as? [String] else {
                completion([]); return
            }
            completion(arr)
        }
    }

    deinit {
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "carViewer")
        webView?.stopLoading()
    }
}

// MARK: - JS -> 原生

extension CarViewerViewController: WKScriptMessageHandler {
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any],
              let event = payload["event"] as? String else { return }
        switch event {
        case "ready":
            isReady = true
            let paints = payload["paints"] as? [String] ?? []
            let anims = payload["animations"] as? [String] ?? []
            let switches = payload["switches"] as? [String] ?? []
            print("[CarViewer] ready paints=\(paints.count) anims=\(anims.count) switches=\(switches.count)")
            pendingCalls.forEach { call($0.0, value: $0.1) }
            pendingCalls.removeAll()
            onReady?(paints, anims, switches)
        case "error":
            let msg = payload["message"] as? String ?? "unknown"
            print("[CarViewer] js error:", msg)
            onError?(msg)
        default:
            break
        }
    }
}

// MARK: - 本地资源 handler

final class AssetSchemeHandler: NSObject, WKURLSchemeHandler {
    private let rootFolder: String
    private let schemeName: String
    private let mime: [String: String] = [
        "html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8",
        "mjs": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8",
        "json": "application/json; charset=utf-8",
        "glb": "model/gltf-binary", "gltf": "model/gltf+json",
        "bin": "application/octet-stream", "wasm": "application/wasm",
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "webp": "image/webp", "hdr": "application/octet-stream", "ktx2": "image/ktx2",
    ]

    init(folder: String, scheme: String) { rootFolder = folder; schemeName = scheme; super.init() }

    private func fileURL(for url: URL) -> URL? {
        var path = url.path
        if path.isEmpty || path == "/" { path = "/index.html" }
        let base = Bundle.main.bundleURL.appendingPathComponent(rootFolder, isDirectory: true)
        let target = base.appendingPathComponent(String(path.dropFirst())).standardizedFileURL
        guard target.path.hasPrefix(base.standardizedFileURL.path) else { return nil }
        return target
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = fileURL(for: url),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            task.didFailWithError(NSError(domain: "CarViewer", code: 404,
                userInfo: [NSLocalizedDescriptionKey: "not found \(task.request.url?.path ?? "")"]))
            return
        }
        let headers = [
            "Content-Type": mime[file.pathExtension.lowercased()] ?? "application/octet-stream",
            "Content-Length": String(data.count),
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-cache",
        ]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response); task.didReceive(data); task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { }
}

extension CarViewerViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        print("[CarViewer] provisional fail:", e); onError?(e.localizedDescription)
    }
    func webView(_ webView: WKWebView, didFail n: WKNavigation!, withError e: Error) {
        print("[CarViewer] nav fail:", e); onError?(e.localizedDescription)
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        decisionHandler(url.scheme == scheme ? .allow : .cancel)
    }
}

final class WeakMessageProxy: NSObject, WKScriptMessageHandler {
    weak var handler: WKScriptMessageHandler?
    init(handler: WKScriptMessageHandler) { self.handler = handler }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        handler?.userContentController(c, didReceive: m)
    }
}