import SwiftUI
import UIKit

/// 蓝牙钥匙领证探针页（v211，实验）：验证 DKtrans 领证是否按请求
/// appId 查 CA 配置——星粉（M36T 项目 appId）能领到艾瑞泽8 的钥匙、
/// 官方 appId（M1E）此前实测 op 62 回 3003。本页用当前账号会话 +
/// 一把全新设备身份（进程内生成、与官方 App 的既有钥匙互不影响），
/// 两个 appId 各跑一遍 op 00 → 01 → 62，服务端原始响应完整回显，
/// 截图即可判读。本页只验领证一步，不做蓝牙连接/开锁。
struct BleKeyProbeView: View {
    @EnvironmentObject private var store: AppStore
    @State private var running: String?
    @State private var resultA: String?
    @State private var resultB: String?
    @State private var copiedTag: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                introCard
                identityCard
                probeButtons
                if let resultA {
                    resultCard(tag: "A", title: "探针 A：星粉 appId（\(DkProbe.appIdXingfen)）", text: resultA)
                }
                if let resultB {
                    resultCard(tag: "B", title: "探针 B：官方 appId（\(DkProbe.appIdOfficial)）", text: resultB)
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
            Text("本页生成一把全新的设备身份（与奇瑞官方 App 里的钥匙互不影响），先向 STSP 网关 sdkAuth 用当前会话现场铸造一份会话，再分别用两个 appId 向奇瑞 DKtrans 服务申请数字钥匙证书，只验证「领证」这一步能不能过；不做蓝牙连接、不开锁。每次调用的服务端原始响应会完整显示在下方，截图发回即可判读。")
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
            StatusRow(label: "app-token", value: store.session.map { "sdkToken · 长 \($0.sdkToken.count) · 到期 \($0.sdkExpire)" } ?? "-")
            rowDivider
            StatusRow(label: "authorization", value: "sdkAuth 现铸（v213）· 点探针后见自检段")
        }
    }

    // MARK: - 探针按钮

    private var probeButtons: some View {
        VStack(spacing: 12) {
            probeButton(tag: "A", title: "探针 A：星粉 appId", appId: DkProbe.appIdXingfen, accent: true)
            probeButton(tag: "B", title: "探针 B：官方 appId（对照组）", appId: DkProbe.appIdOfficial, accent: false)
            Text("每个探针先调 sdkAuth 现铸会话，再依次发 op 00（取令牌）→ op 01（建钥匙记录）→ op 62（申请签发）；两个探针共用同一把设备身份，唯一变量是 DKtrans 的 appId。")
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 22)
    }

    private func probeButton(tag: String, title: String, appId: String, accent: Bool) -> some View {
        Button {
            runProbe(tag: tag, appId: appId)
        } label: {
            HStack(spacing: 10) {
                if running == tag {
                    ProgressView().scaleEffect(0.85)
                } else {
                    Image(systemName: "key.fill")
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(running == tag ? "正在请求 DKtrans…" : title)
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(appId)
                    .font(.system(size: 11, design: .monospaced))
                    .opacity(0.75)
            }
            .foregroundStyle(accent ? .white : Color.softWhite)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(accent
                        ? LinearGradient(colors: [Color(hex: 0x25B465), Color(hex: 0x1D9D57)],
                                         startPoint: .top, endPoint: .bottom)
                        : LinearGradient(colors: [Color.tile, Color.tile],
                                         startPoint: .top, endPoint: .bottom))
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(running != nil || missingPrecondition != nil)
        .opacity(missingPrecondition != nil ? 0.45 : 1)
    }

    private func runProbe(tag: String, appId: String) {
        guard let session = store.session else { return }
        running = tag
        Task {
            let text = await DkProbe.runProbe(appId: appId,
                                              label: tag == "A" ? "A（星粉 appId）" : "B（官方 appId）",
                                              session: session)
            if tag == "A" { resultA = text } else { resultB = text }
            running = nil
        }
    }

    // MARK: - 结果卡

    private func resultCard(tag: String, title: String, text: String) -> some View {
        groupCard(title) {
            VStack(alignment: .leading, spacing: 10) {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.softWhite.opacity(0.9))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    UIPasteboard.general.string = text
                    copiedTag = tag
                    Task {
                        try? await Task.sleep(nanoseconds: 1_600_000_000)
                        if copiedTag == tag { copiedTag = nil }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: copiedTag == tag ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .semibold))
                        Text(copiedTag == tag ? "已复制" : "复制全部")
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
