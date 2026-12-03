import SwiftUI

/// 登录页 v5：近黑底极简 + 银色车图（显式宽度容器，底部渐隐）+ 白色主按钮（黑字）。
/// 与官方 App 同一账号（手机号 + 短信验证码），登录链与凭证初始化沿用现有实现。
struct LoginView: View {
    @EnvironmentObject private var store: AppStore
    @State private var phone = ""
    @State private var code = ""
    /// 登录方式（v189：他的第二档密码登录——secret 协商 +
    /// AES 加密换令牌，FULL-DIG §5.3）；缺省短信验证码档。
    /// v190 第二步补第三档：智云（T15 老款车）独立登录分支
    @State private var usePassword = false
    @State private var useZhiyun = false
    @State private var password = ""
    /// 智云设备验证子流程（107/108）的展开态与设备验证码
    @State private var deviceMode = false
    @State private var deviceCode = ""
    @State private var smsHint: String?
    @State private var smsError: String?
    @State private var countdown = 0
    @State private var sending = false
    /// 发码滑块（v194）：主档发码前先拉起腾讯云验证码取票据
    @State private var showCaptcha = false
    @State private var captchaHandled = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                hero
                titleBlock
                    .padding(.horizontal, Space.pagePad)
                    .padding(.top, 24)
                formBlock
                    .padding(.horizontal, Space.pagePad)
                    .padding(.top, 26)
                loginButton
                    .padding(.horizontal, Space.pagePad)
                    .padding(.top, 22)
                Text(useZhiyun
                     ? "智云（T15）老款车型专用通道 · 与智云互联同一账号登录"
                     : "使用奇瑞汽车 App 同一手机号登录 · 登录后自动初始化车控凭证")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 44)
                    .padding(.top, 18)
            }
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showCaptcha, onDismiss: {
            // 手势划掉 sheet 且没有走完滑块 = 取消，不发码
            if !captchaHandled {
                smsError = "已取消滑块验证，未发送验证码"
                smsHint = nil
            }
        }) {
            SlideCaptchaView(onOutcome: handleCaptcha)
        }
    }

    // MARK: 主视觉（显式宽度容器：宽度由父级提议决定，图片在容器内填充并裁切，绝不反撑布局）

    private var hero: some View {
        Color.clear
            .frame(height: 290)
            .overlay {
                Image("HeroCar")
                    .resizable()
                    .scaledToFill()
            }
            .overlay {
                LinearGradient(
                    colors: [Color.bg0.opacity(0.30), Color.clear, Color.bg0],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .clipped()
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("瑞云智行")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            Text("雄狮智云 · 远程车控")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.titanium)
                .tracking(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 表单（无盒子：发丝线分隔的输入行）

    private var formBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            field(label: "手机号") {
                TextField("请输入手机号", text: $phone)
                    .keyboardType(.numberPad)
                    .textContentType(.telephoneNumber)
                    .font(.system(size: 17))
                    .foregroundStyle(Color.softWhite)
            }
            Divider().overlay(Color.hairline)
                .padding(.vertical, 8)
            // 登录方式切换（短信验证码 / 账号密码 / 智云 T15）
            HStack(spacing: 18) {
                modeTab("短信验证码", active: !usePassword && !useZhiyun) {
                    usePassword = false; useZhiyun = false
                }
                modeTab("账号密码", active: usePassword) {
                    usePassword = true; useZhiyun = false
                }
                modeTab("智云 T15", active: useZhiyun) {
                    usePassword = false; useZhiyun = true
                }
                Spacer()
            }
            .padding(.bottom, 2)
            if usePassword {
                field(label: "账号密码") {
                    SecureField("请输入密码", text: $password)
                        .textContentType(.password)
                        .font(.system(size: 17))
                        .foregroundStyle(Color.softWhite)
                }
            } else {
            field(label: "短信验证码") {
                HStack(spacing: 12) {
                    TextField("请输入验证码", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.system(size: 17))
                        .foregroundStyle(Color.softWhite)
                    Button {
                        requestSms()
                    } label: {
                        Text(countdown > 0 ? "\(countdown)s" : (sending ? "发送中" : "获取验证码"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(countdown > 0 || sending ? Color.dimText : Color.softWhite)
                    }
                    .disabled(countdown > 0 || sending)
                    .buttonStyle(PressableButtonStyle())
                }
            }
            }
            Divider().overlay(Color.hairline)
                .padding(.vertical, 8)
            if let smsHint {
                Text(smsHint)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.mint)
            }
            if let smsError {
                Text(smsError)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.redSoft)
            }
            if let loginError = store.loginError {
                Text(loginError)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.redSoft)
            }
            if useZhiyun {
                deviceVerifyBlock
            }
        }
    }

    /// 智云设备验证子流程（v190，107 请求码 + 108 校验）：
    /// 新设备首次登录被服务端要求设备校验时展开；验证通过
    /// 后仍走上面的短信验证码登录主链
    private var deviceVerifyBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("新设备登录被要求设备校验时")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                Spacer()
                Button(deviceMode ? "收起" : "设备验证") {
                    withAnimation { deviceMode.toggle() }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.mint)
            }
            if deviceMode {
                field(label: "设备验证码") {
                    HStack(spacing: 10) {
                        TextField("4–8 位数字", text: $deviceCode)
                            .keyboardType(.numberPad)
                            .font(.system(size: 16))
                            .foregroundStyle(Color.softWhite)
                        Button("发送") { sendDeviceCode() }
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.mint)
                        Button("验证") { verifyDevice() }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.mint)
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private func sendDeviceCode() {
        guard phone.range(of: #"^1\d{10}$"#, options: .regularExpression) != nil else {
            smsError = "先填正确的手机号"
            smsHint = nil
            return
        }
        Task {
            let result = await store.sendZhiyunDeviceCode(phone: phone)
            if result == "设备验证码已发送" {
                smsHint = result
                smsError = nil
            } else {
                smsError = result ?? "发送失败"
                smsHint = nil
            }
        }
    }

    private func verifyDevice() {
        Task {
            let result = await store.verifyZhiyunDevice(phone: phone, code: deviceCode)
            if result == "设备已验证" {
                smsHint = "设备已验证，请继续短信登录"
                smsError = nil
                deviceMode = false
            } else {
                smsError = result ?? "验证失败"
                smsHint = nil
            }
        }
    }

    private var loginButton: some View {
        Button {
            // v175：登录路径补与发码路径同款的本地手机号校验——
            // 此前漏检，号码在发码后被改动时请求直达服务端、
            // 报「手机号格式错误」混在登录失败里（2026-12-01
            // 实证）；不过校验只弹本地提示、不发请求
            guard phone.range(of: #"^1\d{10}$"#, options: .regularExpression) != nil else {
                smsError = "先填正确的手机号"
                smsHint = nil
                return
            }
            if useZhiyun {
                Task { await store.loginZhiyun(phone: phone, code: code) }
            } else if usePassword {
                Task { await store.loginWithPassword(phone: phone, password: password) }
            } else {
                Task { await store.login(phone: phone, code: code) }
            }
        } label: {
            HStack(spacing: 8) {
                if store.isLoggingIn { ProgressView().tint(Color.bg0) }
                Text(store.isLoggingIn ? "登录中…" : "登录")
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(Color.bg0)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Color.softWhite, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(store.isLoggingIn)
    }

    private func modeTab(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.softWhite : Color.dimText)
                .padding(.vertical, 4)
                .overlay(alignment: .bottom) {
                    if active {
                        Capsule().fill(Color.softWhite).frame(height: 2)
                    }
                }
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func field<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.dimText)
                .tracking(1.2)
            content()
        }
    }

    /// 点「获取验证码」：智云档走自有发码（920 服务码，不变）；
    /// 主档先拉滑块（v194 服务端硬门），拿到票据才真正发码
    private func requestSms() {
        guard phone.range(of: #"^1\d{10}$"#, options: .regularExpression) != nil else {
            smsError = "先填正确的手机号"
            smsHint = nil
            return
        }
        if useZhiyun {
            Task { await sendSms() }
        } else {
            captchaHandled = false
            showCaptcha = true
        }
    }

    private func handleCaptcha(_ outcome: SlideCaptchaView.Outcome) {
        captchaHandled = true
        showCaptcha = false
        switch outcome {
        case .success(let ticket, let randstr):
            Task { await sendSmsWithTicket(ticket: ticket, randstr: randstr) }
        case .cancelled:
            smsError = "已取消滑块验证，未发送验证码"
            smsHint = nil
        case .failed(let msg):
            smsError = msg
            smsHint = nil
        }
    }

    /// 智云档发码（保持 v193 行为）
    private func sendSms() async {
        sending = true
        smsError = nil
        let result = await store.sendZhiyunSms(phone: phone)
        sending = false
        await handleSmsResult(result)
    }

    /// 主档发码：票据现拿现用，发送后走与智云档共用的结果处理
    private func sendSmsWithTicket(ticket: String, randstr: String) async {
        sending = true
        smsError = nil
        let result = await store.sendSms(phone: phone, ticket: ticket, randstr: randstr)
        sending = false
        await handleSmsResult(result)
    }

    private func handleSmsResult(_ result: String?) async {
        if let result, result == "验证码已发送" {
            smsHint = result
            smsError = nil
            countdown = 60
            while countdown > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                countdown -= 1
            }
        } else {
            smsError = result ?? "发送失败"
        }
    }
}
