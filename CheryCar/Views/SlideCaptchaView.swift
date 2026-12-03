import SwiftUI
import WebKit

/// 发码滑块验证（v194）：服务端已把短信发码收紧为腾讯云
/// 验证码硬门——点「获取验证码」先在此页用 WKWebView 拉起
/// TJCaptcha（popup 形态，与官方 H5 同一 aid），用户滑动
/// 完成后从 JS 回调取 ticket + randstr，登录页拿票据现拿
/// 现用去发码（票据一次性，不缓存）。取消/失败均不出票、
/// 不发码，由登录页给人话提示。
struct SlideCaptchaView: View {
    enum Outcome {
        case success(ticket: String, randstr: String)
        case cancelled
        case failed(String)
    }

    var onOutcome: (Outcome) -> Void

    @State private var loading = true
    @State private var settled = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.bg0.ignoresSafeArea()
                CaptchaWebView { outcome in
                    guard !settled else { return }
                    settled = true
                    loading = false
                    onOutcome(outcome)
                } onLoaded: {
                    loading = false
                }
                if loading {
                    ProgressView()
                        .tint(Color.softWhite)
                }
            }
            .navigationTitle("滑块验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        guard !settled else { return }
                        settled = true
                        onOutcome(.cancelled)
                    }
                    .foregroundStyle(Color.softWhite)
                }
            }
        }
    }
}

/// WKWebView 承载：本地宿主页只做一件事——装载腾讯
/// TJCaptcha.js 并以官方 aid 拉起 popup 校验，结果经
/// slideCaptcha 消息通道回传。baseURL 指向官方入口页，
/// 使验证码侧采集的 entry_url 与官方流程一致（ANALYSIS §2）
private struct CaptchaWebView: UIViewRepresentable {
    var onOutcome: (SlideCaptchaView.Outcome) -> Void
    var onLoaded: () -> Void

    private static let aid = "191544327"
    private static let entryURL = URL(
        string: "https://hybrid-sapp.chery.cn/pages/switch/indexTX?appkey=FFFF0000000001824788&scene=nc_register_h5")

    func makeCoordinator() -> Coordinator {
        Coordinator(onOutcome: onOutcome, onLoaded: onLoaded)
    }

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "slideCaptcha")
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.loadHTMLString(Self.hostHTML, baseURL: Self.entryURL)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "slideCaptcha")
        webView.navigationDelegate = nil
    }

    private static var hostHTML: String {
        """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <style>html,body{margin:0;padding:0;background:#111111;height:100%;}</style>
        <script src="https://turing.captcha.qcloud.com/TJCaptcha.js"></script>
        </head>
        <body>
        <script>
        function post(o) {
            try { window.webkit.messageHandlers.slideCaptcha.postMessage(o); } catch (e) {}
        }
        try {
            var captcha = new TencentCaptcha('\(aid)', function (res) {
                if (res && res.ret === 0 && res.ticket && res.randstr) {
                    post({type: 'success', ticket: res.ticket, randstr: res.randstr});
                } else if (res && res.ret === 2) {
                    post({type: 'cancel'});
                } else {
                    post({type: 'error', message: (res && res.errorMessage) || 'verify failed'});
                }
            }, {});
            if (captcha && typeof captcha.show === 'function') { captcha.show(); }
        } catch (e) {
            post({type: 'error', message: 'captcha init failed'});
        }
        </script>
        </body>
        </html>
        """
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private let onOutcome: (SlideCaptchaView.Outcome) -> Void
        private let onLoaded: () -> Void
        private var fired = false

        init(onOutcome: @escaping (SlideCaptchaView.Outcome) -> Void,
             onLoaded: @escaping () -> Void) {
            self.onOutcome = onOutcome
            self.onLoaded = onLoaded
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == "slideCaptcha",
                  let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            switch type {
            case "success":
                guard let ticket = body["ticket"] as? String, !ticket.isEmpty,
                      let randstr = body["randstr"] as? String, !randstr.isEmpty else {
                    fire(.failed("滑块验证失败，请重试"))
                    return
                }
                fire(.success(ticket: ticket, randstr: randstr))
            case "cancel":
                fire(.cancelled)
            default:
                fire(.failed("滑块验证加载失败，请检查网络后重试"))
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoaded()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!,
                     withError error: Error) {
            fire(.failed("滑块验证加载失败，请检查网络后重试"))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            fire(.failed("滑块验证加载失败，请检查网络后重试"))
        }

        private func fire(_ outcome: SlideCaptchaView.Outcome) {
            guard !fired else { return }
            fired = true
            onOutcome(outcome)
        }
    }
}
