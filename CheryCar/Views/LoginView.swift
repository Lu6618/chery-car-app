import SwiftUI

/// 登录页：深空黑 + 主视觉 + 玻璃登录卡（手机号 + 短信验证码，与官方 App 同一账号）
struct LoginView: View {
    @EnvironmentObject private var store: AppStore
    @State private var phone = ""
    @State private var code = ""
    @State private var smsHint: String?
    @State private var smsError: String?
    @State private var countdown = 0
    @State private var sending = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                hero
                card
                    .padding(.horizontal, 20)
                    .padding(.top, -34)
                Text("使用奇瑞汽车 App 同一手机号登录 · 登录后自动初始化车控凭证")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                    .padding(.top, 18)
            }
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            Image("HeroCar")
                .resizable()
                .scaledToFill()
                .frame(height: 330)
                .clipped()
                .overlay(
                    LinearGradient(
                        colors: [Color.bg0.opacity(0.25), Color.clear, Color.bg0],
                        startPoint: .top, endPoint: .bottom
                    )
                )
            VStack(alignment: .leading, spacing: 6) {
                Text("奇瑞车控")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(Color.softWhite)
                Text("雄狮智云 · 远程车控")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.titanium)
                    .tracking(2)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 52)
        }
    }

    private var card: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 18) {
                field(label: "手机号") {
                    TextField("请输入手机号", text: $phone)
                        .keyboardType(.numberPad)
                        .textContentType(.telephoneNumber)
                        .font(.system(size: 17))
                        .foregroundStyle(Color.softWhite)
                }
                Divider().overlay(Color.white.opacity(0.07))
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
                                .foregroundStyle(countdown > 0 || sending ? Color.dimText : Color.glacier)
                        }
                        .disabled(countdown > 0 || sending)
                        .buttonStyle(PressableButtonStyle())
                    }
                }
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
                Button {
                    Task { await store.login(phone: phone, code: code) }
                } label: {
                    HStack(spacing: 8) {
                        if store.isLoggingIn { ProgressView().tint(Color.bg0) }
                        Text(store.isLoggingIn ? "登录中…" : "登录")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    .foregroundStyle(Color.bg0)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Color.glacier, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(store.isLoggingIn)
                .padding(.top, 4)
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
