import SwiftUI
import UIKit

/// 蓝牙钥匙领证探针页（v211 起的实验页；v217 头组改 iOS 抓包
/// 定版；v218 身份落盘续用 + op 64）：验证 DKtrans 领证——
/// 本页用一把探针自有的设备身份（与奇瑞官方 App 里的钥匙
/// 互不影响；v218 起存本机钥匙串，再次打开本页自动复用，
/// 也可点「重置身份」换新），依次发 op 102（版本协商）→
/// op 00（App-Token 带当前会话 sdk_token 引导、Authorization
/// 首次空串、从响应头铸 VCK 令牌；落盘令牌未过期则跳过）→
/// op 01（建钥匙记录；有落盘记录则跳过）→ op 62（申请签发）
/// → op 64（下载证书），只验证「领证」这一步能不能过；不做
/// 蓝牙连接、不开锁。每次调用的服务端原始响应完整回显，
/// 截图即可判读。
struct BleKeyProbeView: View {
    @EnvironmentObject private var store: AppStore
    @State private var running = false
    @State private var result: String?
    @State private var copied = false
    @State private var identityTick = 0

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
            Text("本页使用一把探针自有的设备身份（与奇瑞官方 App 里的钥匙互不影响；身份、VCK 令牌与钥匙记录存本机钥匙串，再次打开自动复用），按官方 iOS SDK 的抓包定版头组向奇瑞 DKtrans 服务申请数字钥匙证书：先 op 102 版本协商，op 00 由 App-Token 携带当前会话 sdk_token 引导（Authorization 首次为空）、从响应头铸出 VCK 令牌（落盘令牌未过期可跳过），然后建钥匙记录、申请签发、下载证书。只验证「领证」这一步能不能过；不做蓝牙连接、不开锁。每次调用的服务端原始响应会完整显示在下方，截图发回即可判读。")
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
        let _ = identityTick // 重置身份后强制本卡重算
        let id = DkProbe.identity
        let rec = DkProbe.storedRecord
        let restored = DkProbe.identityRestored
        return groupCard("设备身份（探针自有 · 落盘续用）") {
            StatusRow(label: "状态", value: restored ? "已复用落盘身份" : "全新生成 · 已落盘")
            rowDivider
            StatusRow(label: "deviceId", value: id?.deviceId ?? "生成失败")
            rowDivider
            StatusRow(label: "keyId", value: rec?.keyId ?? "暂无（待 op 01 建记录）")
            rowDivider
            StatusRow(label: "vckInfo 到期", value: DkProbe.fmtDate(rec?.vckExpiry))
            rowDivider
            StatusRow(label: "VIN", value: store.session?.vin ?? "-")
            rowDivider
            StatusRow(label: "userid", value: store.session?.dtspId ?? "-")
            rowDivider
            StatusRow(label: "sdk_token", value: store.session.map { "长 \($0.sdkToken.count) · 到期 \($0.sdkExpire)" } ?? "-")
            rowDivider
            StatusRow(label: "authorization", value: "首次空串 · App-Token 带 sdk_token · op 00 响应头现铸（落盘令牌可复用）")
            rowDivider
            Button {
                resetIdentity()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .semibold))
                    Text("重置身份（清落盘，下一链用全新身份）")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(Color.redSoft)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(running)
            .opacity(running ? 0.45 : 1)
        }
    }

    private func resetIdentity() {
        DkProbe.resetIdentity()
        result = nil
        identityTick += 1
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
            Text("探针链依次发 op 102（版本协商）→ op 00（取令牌，落盘令牌未过期则跳过）→ op 01（建钥匙记录，有落盘记录则跳过）→ op 62（申请签发）→ op 64（下载证书）；头组为 iOS 抓包定版：App-Token 全链带当前会话 sdk_token，Authorization 首次为空、VCK 令牌从 op 00 响应头铸出后逐字回放、滚动换用，任一步回 999 会自动重铸令牌重试一次。")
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
        groupCard("探针结果（iOS 抓包定版头组 · 落盘续用）") {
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
