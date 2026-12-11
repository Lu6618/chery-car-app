import SwiftUI
import Contacts

/// 登录页 v5：近黑底极简 + 银色车图（显式宽度容器，底部渐隐）+ 白色主按钮（黑字）。
/// 与官方 App 同一账号（手机号 + 短信验证码），登录链与凭证初始化沿用现有实现。
struct LoginView: View {
    @EnvironmentObject private var store: AppStore
    @State private var phone = ""
    @State private var code = ""
    /// 登录方式（v195 回退版自 v194 移植）：缺省短信验证码档，
    /// 第二档账号密码（secret 协商 + AES 加密换令牌）
    @State private var usePassword = false
    @State private var password = ""
    @State private var smsHint: String?
    @State private var smsError: String?
    @State private var countdown = 0
    @State private var sending = false
    /// 发码滑块（v195）：发码前先浮起腾讯云验证码取票据
    @State private var showCaptcha = false
    @State private var captchaHandled = false
    /// 本机号码填入提示（「使用本机号码登录」的结果文案）
    @State private var localNumberHint: String?

    var body: some View {
        ZStack {
            // 全屏底色 + 点空白收键盘（空白处点按落到底色，不与
            // 输入框/按钮冲突；输入框点按仍由输入框自己接管）
            Color.bg0
                .ignoresSafeArea()
                .onTapGesture { hideKeyboard() }
            ScrollView {
                VStack(spacing: 0) {
                    hero
                        .onTapGesture { hideKeyboard() }
                    titleBlock
                        .padding(.horizontal, Space.pagePad)
                        .padding(.top, 24)
                    formBlock
                        .padding(.horizontal, Space.pagePad)
                        .padding(.top, 26)
                    loginButton
                        .padding(.horizontal, Space.pagePad)
                        .padding(.top, 22)
                    localNumberButton
                        .padding(.horizontal, Space.pagePad)
                        .padding(.top, 14)
                    Text("使用奇瑞汽车 App 同一手机号登录 · 登录后自动初始化车控凭证")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 44)
                        .padding(.top, 18)
                }
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
            // 全屏：主视觉顶到屏幕顶边（状态栏下方不再露底色带）
            .ignoresSafeArea(edges: .top)
        }
        .onAppear { prefillSavedPhone() }
        // 滑块浮层（v195）：背景压暗，只浮出验证码卡片本体，
        // 不弹整页——与官方 App 的 popup 观感一致
        .overlay {
            if showCaptcha {
                ZStack {
                    Color.black.opacity(0.55)
                        .ignoresSafeArea()
                    SlideCaptchaView(onOutcome: handleCaptcha)
                }
                .transition(.opacity)
            }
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

    /// 标题：只有「瑞云智行」四个字（用户 2026-12-11 要求删掉
    /// 下面的「雄狮智云 · 远程车控」8 个小字）
    private var titleBlock: some View {
        Text("瑞云智行")
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(Color.softWhite)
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
            // 登录方式切换（短信验证码 / 账号密码，v195）
            HStack(spacing: 18) {
                modeTab("短信验证码", active: !usePassword) {
                    usePassword = false
                }
                modeTab("账号密码", active: usePassword) {
                    usePassword = true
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
        }
        .padding(14)
        .frostedPanel(radius: 18)
    }

    private var loginButton: some View {
        Button {
            if usePassword {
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

    /// 「使用本机号码登录」：点一下自动填入手机号（先取上次登录
    /// 保存的号码，没有则读通讯录「我的名片」）
    private var localNumberButton: some View {
        VStack(spacing: 8) {
            Button {
                fillLocalNumber()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "iphone")
                        .font(.system(size: 14, weight: .medium))
                    Text("使用本机号码登录")
                        .font(.system(size: 15, weight: .medium))
                }
                .foregroundStyle(Color.softWhite)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8)
                }
            }
            .buttonStyle(PressableButtonStyle())
            if let localNumberHint {
                Text(localNumberHint)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.mint)
            }
        }
    }

    /// 点空白收键盘
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// 进登录页时若有上次登录保存的号码，直接预填
    private func prefillSavedPhone() {
        guard phone.isEmpty,
              let saved = UserDefaults.standard.string(forKey: "app.lastLoginPhone"),
              !saved.isEmpty else { return }
        phone = saved
    }

    /// 「使用本机号码登录」：先取上次登录保存的号码；没有则读通讯录
    /// 「我的名片」里的电话（需通讯录权限，用户点按钮时才弹授权）；
    /// 再没有就提示手动输入。iOS 不开放直接读本机号码的接口，运营商
    /// 一键登录要接第三方 SDK（极光/秒验等），这里用本机可取的两路。
    private func fillLocalNumber() {
        if let saved = UserDefaults.standard.string(forKey: "app.lastLoginPhone"),
           !saved.isEmpty {
            phone = saved
            localNumberHint = "已填入上次登录的手机号"
            return
        }
        let store = CNContactStore()
        store.requestAccess(for: .contacts) { granted, _ in
            DispatchQueue.main.async {
                guard granted else {
                    self.localNumberHint = "未允许读取通讯录，请手动输入手机号"
                    return
                }
                let keys = [CNContactPhoneNumbersKey] as [CNKeyDescriptor]
                guard let me = try? store.unifiedMeContact(withKeysToFetch: keys),
                      let raw = me.phoneNumbers.first?.value.stringValue else {
                    self.localNumberHint = "通讯录里没有本机号码，请手动输入手机号"
                    return
                }
                let digits = raw.filter(\.isNumber)
                let tail = String(digits.suffix(11))
                guard tail.count == 11 else {
                    self.localNumberHint = "通讯录里的号码不是 11 位手机号，请手动输入"
                    return
                }
                self.phone = tail
                self.localNumberHint = "已填入本机号码"
            }
        }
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

    /// 点「获取验证码」：先验手机号，再浮起滑块（v195 服务端
    /// 硬门），拿到票据才真正发码
    private func requestSms() {
        guard phone.range(of: #"^1\d{10}$"#, options: .regularExpression) != nil else {
            smsError = "先填正确的手机号"
            smsHint = nil
            return
        }
        captchaHandled = false
        withAnimation(.easeInOut(duration: 0.2)) { showCaptcha = true }
    }

    private func handleCaptcha(_ outcome: SlideCaptchaView.Outcome) {
        captchaHandled = true
        withAnimation(.easeInOut(duration: 0.2)) { showCaptcha = false }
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

    /// 发码：票据现拿现用，发送结果处理与 v174 原流程一致
    private func sendSmsWithTicket(ticket: String, randstr: String) async {
        sending = true
        smsError = nil
        let result = await store.sendSms(phone: phone, ticket: ticket, randstr: randstr)
        sending = false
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
