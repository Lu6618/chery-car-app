import SwiftUI
import UIKit

/// 蓝牙钥匙领证探针页（v211 起的实验页；v217 头组改 iOS 抓包
/// 定版）：验证 DKtrans 领证——本页生成一把全新设备身份
/// （与奇瑞官方 App 里的钥匙互不影响），依次发 op 102（版本
/// 协商）→ op 00（App-Token 带当前会话 sdk_token 引导、
/// Authorization 首次空串、从响应头铸 VCK 令牌）→ op 01
/// （建钥匙记录）→ op 62（申请签发），只验证「领证」这一步
/// 能不能过；不做蓝牙连接、不开锁。每次调用的服务端原始
/// 响应完整回显，截图即可判读。
struct BleKeyProbeView: View {
    @EnvironmentObject private var store: AppStore
    @State private var running = false
    @State private var result: String?
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                introCard
                identityCard
                probeButton
                if let result {
                    resultCard(text: result)
                }
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 8)
            .padding(.bottom, 34)
        }
    }

    // MARK: - 说明

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("实验探针：验证领证通道")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            Text("本页生成一把全新的设备身份（与奇瑞官方 App 里的钥匙互不影响），按官方 iOS SDK 的抓包定版头组向奇瑞 DKtrans 服务申请数字钥匙证书：先 op 102 版本协商，op 00 由 App-Token 携带当前会话 sdk_token 引导（Authorization 首次为空）、从响应头铸出 VCK 令牌，然后建钥匙记录、申请签发。只验证「领证」这一步能不能过；不做蓝牙连接、不开锁。每次调用的服务端原始响应会完整显示在下方，截图发回即可判读。")
                .font(.system(size: 13))
                .foregroundStyle(Color.dimText)
                .lineSpacing(4)
            if let miss = missingPrecondition {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.redSoft)
                    Text(miss)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.redSoft)
                        .lineSpacing(3)
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
        .padding(.top, 12)
    }

    private var missingPrecondition: String? {
        guard let s = store.session else { return "未登录：请先在 App 内登录奇瑞账号（探针要用当前账号会话），再回到本页。" }
        if s.sdkToken.isEmpty { return "当前会话缺少 sdk_token：请退出登录后重新登录，再回到本页。" }
        if s.vin.isEmpty { return "当前会话没有车辆 VIN：请重新登录拉取车辆信息后再试。" }
        if s.dtspId.isEmpty { return "当前会话缺少账号 userid：请退出登录后重新登录，再回到本页。" }
        return nil
    }

    // MARK: - 身份卡

    private var identityCard: some View {
        groupCard("本次设备身份（全新生成）") {
            StatusRow(label: "deviceId", value: DkProbe.identity?.deviceId ?? "生成失败")
            rowDivider
            StatusRow(label: "VIN", value: store.session?.vin ?? "-")
            rowDivider
            StatusRow(label: "userid", value: store.session?.dtspId ?? "-")
            rowDivider
            StatusRow(label: "sdk_token", value: store.session.map { "长 \($0.sdkToken.count) · 到期 \($0.sdkExpire)" } ?? "-")
            rowDivider
            StatusRow(label: "authorization", value: "首次空串 · App-Token 带 sdk_token · op 00 响应头现铸")
        }
    }

    // MARK: - 探针按钮（单配置：iOS 抓包定版头组）

    private var probeButton: some View {
        VStack(spacing: 12) {
            Button {
                runProbe()
            } label: {
                HStack(spacing: 10) {
                    if running {
                        ProgressView().scaleEffect(0.85)
                    } else {
                        Image(systemName: "key.fill")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    Text(running ? "正在请求 DKtrans…" : "开始探针")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(DkProbe.ingeekAppId)
                        .font(.system(size: 11, design: .monospaced))
                        .opacity(0.75)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(colors: [Color(hex: 0x25B465), Color(hex: 0x1D9D57)],
                                             startPoint: .top, endPoint: .bottom))
                )
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(running || missingPrecondition != nil)
            .opacity(missingPrecondition != nil ? 0.45 : 1)
            Text("探针链依次发 op 102（版本协商）→ op 00（取令牌）→ op 01（建钥匙记录）→ op 62（申请签发）；头组为 iOS 抓包定版：App-Token 全链带当前会话 sdk_token，Authorization 首次为空、VCK 令牌从 op 00 响应头铸出后逐字回放、滚动换用。")
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 22)
    }

    private func runProbe() {
        guard let session = store.session else { return }
        running = true
        Task {
            result = await DkProbe.runProbe(session: session)
            running = false
        }
    }

    // MARK: - 结果卡

    private func resultCard(text: String) -> some View {
        groupCard("探针结果（iOS 抓包定版头组）") {
            VStack(alignment: .leading, spacing: 10) {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.softWhite.opacity(0.9))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    UIPasteboard.general.string = text
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_600_000_000)
                        copied = false
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .semibold))
                        Text(copied ? "已复制" : "复制全部")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Color.mint)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
            }
            .padding(.vertical, 12)
        }
    }

    // MARK: - 分组卡片（与个人中心同款）

    private func groupCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.dimText)
                .tracking(1.2)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                content()
            }
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
        }
        .padding(.top, 20)
    }

    private var rowDivider: some View {
        Divider().overlay(Color.hairline)
    }
}
