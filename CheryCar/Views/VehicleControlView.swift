import SwiftUI

/// 本文件原含车辆控制页（VehicleControlView）：v118 起车辆控制
/// 并入首页控制层，独立控制页取消、该 struct 已删除；
/// 文件保留是因为 PIN 输入 sheet（PinSheet）住在这里。

/// PIN 输入（极简深色 sheet）：4–8 位数字，与 A 线协议校验一致；输完即弃，不落盘。
/// 由 MainShellView 在壳层呈现（首页/子页触发 A 线回退时均可弹出）。
struct PinSheet: View {
    @EnvironmentObject private var store: AppStore
    @State private var pin = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Color.titanium)
                Text("输入车控 PIN")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("与官方 App 相同的车控密码 · 只在本机内存中使用")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
            }
            .padding(.top, 10)

            SecureField("4–8 位数字", text: $pin)
                .keyboardType(.numberPad)
                .textContentType(.password)
                .font(.system(size: 22, weight: .semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.softWhite)
                .padding(.vertical, 14)
                .background(Color.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .focused($focused)
                .onAppear { focused = true }

            if let err = store.pinError {
                Text(err)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.redSoft)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 12) {
                Button("取消") { store.cancelPin() }
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.titanium)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.hairline, lineWidth: 1)
                    )
                    .buttonStyle(PressableButtonStyle())
                Button {
                    Task { await store.submitPin(pin); pin = "" }
                } label: {
                    HStack(spacing: 7) {
                        if store.pinVerifying { ProgressView().tint(Color.bg0) }
                        Text(store.pinVerifying ? "验证中…" : "验证并执行")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(Color.bg0)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.softWhite, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(store.pinVerifying || pin.isEmpty)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
    }
}
