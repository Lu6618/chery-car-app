import SwiftUI

/// 登录页 v5：近黑底极简 + 银色车图（显式宽度容器，底部渐隐）+ 白色主按钮（黑字）。
/// 与官方 App 同一账号（手机号 + 短信验证码），登录链与凭证初始化沿用现有实现。
struct LoginView: View {
    @EnvironmentObject private var store: AppStore
    @State private var phone = ""
    @State private var code = ""
    /// 登录方式（v189：他的第二档密码登录——secret 协商 +
    /// AES 加密换令牌，FULL-DIG §5.3）；缺省短信验证码档
    @State private var usePassword = false
    @State private var password = ""
    @State private var smsHint: String?
    @State private var smsError: String?
    @State private var countdown = 0
    @State private var sending = false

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
            // 登录方式切换（短信验证码 / 账号密码）
            HStack(spacing: 18) {
                modeTab("短信验证码", active: !usePassword) { usePassword = false }
                modeTab("账号密码", active: usePassword) { usePassword = true }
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
                        Task { await sendSms() }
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

    private func sendSms() async {
        guard phone.range(of: #"^1\d{10}$"#, options: .regularExpression) != nil else {
            smsError = "先填正确的手机号"
            smsHint = nil
            return
        }
        sending = true
        smsError = nil
        let result = await store.sendSms(phone: phone)
        sending = false
        if let result, result == "验证码已发送" {
            smsHint = result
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
