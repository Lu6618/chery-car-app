import SwiftUI
import UIKit
import Photos

/// 未授权门页（v156 进门硬门，v157 按状态分流，v158 统一自助
/// 布局，v195 回退版自 v182 移植关闭分支）：有会话但未过授权
/// 核对时停在这里，主界面（MainShellView）不实例化。品牌页
/// 口径：固定深石墨径向底，不随 BgChoice 主题变。按 Store 的
/// unauthorizedReason（服务端 error 码）分三支呈现：
/// - 已停止对外开放（仅 unauthorized = 不在名单）：关闭告知
///   布局——标题「已停止对外开放」+ 一行说明，不展示收款码、
///   不展示保存二维码按钮，服务端 message 不在此显眼透传
///   （以关闭文案为准）；保留「重新检查」与「退出登录」——管
///   理员后台手动加号后，用户点重新检查即可进入（链路必须通）
/// - 被拒（expired / disabled / device_mismatch 及无码兜底）：
///   统一自助授权布局——收款二维码卡 + 保存/复检双钮，标题下
///   方一行服务端 message 原文说明具体状态；其中 disabled /
///   device_mismatch 光付钱解决不了，按钮区下方再保留管理员
///   微信复制胶囊（还要管理员解封/解绑）
/// - 核对中（尚无结论：首检中，或服务不可达且无 24 小时宽限
///   记录）：灰色徽章 + 自绘细环旋转，不冒充未授权
/// 三支都有「重新检查」（走 Store.recheckAuthorization，通过后
/// RootView 自动换主界面）与「退出登录」
struct UnauthorizedGateView: View {
    @EnvironmentObject private var store: AppStore
    @State private var checking = false
    @State private var copied = false
    @State private var copyTick = 0
    @State private var qrSaved = false
    @State private var qrSaveTick = 0

    private enum Branch { case selfService, closed, pending }

    private var branch: Branch {
        guard store.unauthorizedMessage != nil else { return .pending }
        // v195（自 v182）：仅 unauthorized（不在名单）走关闭告知
        // 布局；expired / disabled / device_mismatch 维持自助布局
        return store.unauthorizedReason == "unauthorized" ? .closed : .selfService
    }

    /// 停用 / 设备不一致：自助开通之外还要管理员解封 / 解绑，
    /// 按钮区下方保留微信复制胶囊
    private var showsWechatCapsule: Bool {
        store.unauthorizedReason == "disabled" || store.unauthorizedReason == "device_mismatch"
    }

    var body: some View {
        ZStack {
            // 固定深石墨径向底（中心 #2E2E33 → 边 #1B1B1E）
            RadialGradient(
                gradient: Gradient(stops: [
                    .init(color: Color(hex: 0x2E2E33), location: 0),
                    .init(color: Color(hex: 0x232327), location: 0.55),
                    .init(color: Color(hex: 0x1B1B1E), location: 1),
                ]),
                center: UnitPoint(x: 0.5, y: 0),
                startRadius: 0,
                endRadius: 640
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                Text("瑞云智行")
                    .font(.system(size: 10))
                    .tracking(5)
                    .foregroundStyle(.white.opacity(0.34))
                    .padding(.top, 30)

                switch branch {
                case .selfService: selfServiceContent
                case .closed: closedContent
                case .pending: pendingContent
                }

                Spacer(minLength: 24)

                if branch == .selfService {
                    dualBottomBar
                } else {
                    fullBottomBar
                }
            }
            .padding(.horizontal, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 分支 A · 自助授权（全部被拒状态）

    private var selfServiceContent: some View {
        VStack(spacing: 0) {
            Text("授权开通")
                .font(.system(size: 10.5))
                .tracking(3)
                .foregroundStyle(.white.opacity(0.38))
                .padding(.top, 34)

            Text("微信扫描二维码\n自助授权")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .multilineTextAlignment(.center)
                .lineSpacing(6)
                .padding(.top, 12)

            // 状态说明：服务端 message 原文（停用 / 过期 / 设备
            // 不符的人先看清自己的具体状态，再扫码自助开通）
            if let message = store.unauthorizedMessage, !message.isEmpty {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                    .padding(.top, 10)
                    .padding(.horizontal, 12)
            }

            // 白色码卡：纯二维码图（图内不带任何文字/绿色）+ 码下
            // 由 App 渲染的名称（只写名称，不带真实姓名）
            VStack(spacing: 0) {
                Image("PayQR")
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 148, height: 148)
                Text("清风+烈酒")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(hex: 0x333333))
                    .padding(.top, 8)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 11)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.white)
            )
            .shadow(color: .black.opacity(0.4), radius: 17, x: 0, y: 7)
            .padding(.top, 22)

            Text("保存二维码后，用微信扫一扫\n扫描后请备注你的手机号")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .lineSpacing(5)
                .padding(.top, 16)
        }
    }

    // MARK: 分支 A2 · 已停止对外开放（v195 自 v182 移植，仅 unauthorized）

    /// 关闭告知布局：无收款码、无保存按钮；底部走 fullBottomBar
    /// （重新检查 + 退出登录）——管理员后台加号后复检即放行
    private var closedContent: some View {
        VStack(spacing: 0) {
            Text("授权状态")
                .font(.system(size: 10.5))
                .tracking(3)
                .foregroundStyle(.white.opacity(0.38))
                .padding(.top, 34)

            Text("已停止对外开放")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .multilineTextAlignment(.center)
                .lineSpacing(6)
                .padding(.top, 12)

            Text("本应用已停止对外开放，暂不接受新用户。")
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .lineSpacing(5)
                .padding(.top, 10)
                .padding(.horizontal, 12)
        }
    }

    // MARK: 分支 B · 核对中 / 不可达

    private var pendingContent: some View {
        VStack(spacing: 0) {
            badge(denied: false)
                .padding(.top, 40)

            Text("授权验证")
                .font(.system(size: 10.5))
                .tracking(3)
                .foregroundStyle(.white.opacity(0.38))
                .padding(.top, 30)

            Text("正在核对授权…")
                .font(.system(size: 17.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .multilineTextAlignment(.center)
                .padding(.top, 12)
            Text("授权服务暂时联系不上，核对通过后自动进入")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.38))
                .multilineTextAlignment(.center)
                .padding(.top, 8)
        }
    }

    // MARK: 勋章徽章（金属锥形环 + 内盘渐变 + 光晕 + 盾锁字形）

    private func badge(denied: Bool) -> some View {
        let tint: Color = denied ? Color(hex: 0xE5534B) : .white.opacity(0.45)
        return ZStack {
            Circle()
                .fill(denied ? Color(hex: 0xE5534B).opacity(0.32) : .white.opacity(0.10))
                .frame(width: 86, height: 86)
                .blur(radius: 24)
            Circle()
                .fill(AngularGradient(
                    gradient: Gradient(stops: [
                        .init(color: .white.opacity(0.20), location: 0),
                        .init(color: .white.opacity(0.03), location: 0.40),
                        .init(color: .white.opacity(0.14), location: 0.75),
                        .init(color: .white.opacity(0.20), location: 1),
                    ]),
                    center: .center,
                    startAngle: .degrees(120),
                    endAngle: .degrees(480)
                ))
                .frame(width: 118, height: 118)
            Circle()
                .fill(LinearGradient(colors: [Color(hex: 0x3A3A40), Color(hex: 0x2A2A2F)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 115, height: 115)
            ShieldLockGlyph(tint: tint)
            if !denied {
                FineRing(diameter: 118, lineWidth: 2, color: .white.opacity(0.55))
            }
        }
        .frame(width: 118, height: 118)
    }

    // MARK: 管理员微信复制胶囊（仅停用 / 设备不一致两态）

    private var wechatCapsule: some View {
        Button {
            UIPasteboard.general.string = K.adminWeChat
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            copyTick += 1
            copied = true
            let tick = copyTick
            Task {
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                if copyTick == tick { copied = false }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: 0x25B465))
                Text("管理员微信")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.60))
                Text(K.adminWeChat)
                    .font(.system(size: 13.5, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(.white)
                if copied {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x25B465))
                    Text("已复制")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(hex: 0x25B465))
                } else {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                    Text("点击复制")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(hex: 0x25B465))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Capsule().fill(Color(hex: 0x25B465, alpha: 0.10)))
            .overlay(Capsule().strokeBorder(Color(hex: 0x25B465, alpha: 0.28), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 底部（被拒分支 = 保存/复检双钮；核对中 = 全宽复检）

    private var dualBottomBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    saveQRCode()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: qrSaved ? "checkmark" : "square.and.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                        Text(qrSaved ? "已保存" : "保存二维码")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .fill(.white.opacity(0.07))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(.white.opacity(0.10), lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(PressableButtonStyle())

                recheckButton(height: 50, corner: 15, fontSize: 15)
            }

            // 停用 / 设备不一致：扫码之外还要管理员解封 / 解绑，
            // 按钮区下方保留微信复制胶囊
            if showsWechatCapsule {
                wechatCapsule
                    .padding(.top, 16)
            }

            logoutButton
            microcopy
        }
        .padding(.bottom, 18)
    }

    private var fullBottomBar: some View {
        VStack(spacing: 0) {
            recheckButton(height: 52, corner: 16, fontSize: 16)
            logoutButton
            microcopy
        }
        .padding(.bottom, 18)
    }

    private func recheckButton(height: CGFloat, corner: CGFloat, fontSize: CGFloat) -> some View {
        Button {
            checking = true
            Task {
                await store.recheckAuthorization()
                checking = false
            }
        } label: {
            HStack(spacing: 8) {
                if checking {
                    FineRing(diameter: 16, lineWidth: 2, color: .white)
                }
                Text(checking ? "核对中…" : "重新检查")
                    .font(.system(size: fontSize, weight: .semibold))
                    .tracking(2)
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x25B465), Color(hex: 0x1D9D57)],
                                         startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.04)],
                                                 startPoint: .top, endPoint: .bottom),
                                  lineWidth: 1)
            )
            .shadow(color: Color(hex: 0x1E9E5A).opacity(0.35), radius: 12, x: 0, y: 6)
            .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(checking)
    }

    private var logoutButton: some View {
        Button {
            store.logout()
        } label: {
            Text("退出登录")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.52))
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .padding(.top, 12)
    }

    private var microcopy: some View {
        Text("RUIYUN ZHIXING")
            .font(.system(size: 9))
            .tracking(3.5)
            .foregroundStyle(.white.opacity(0.22))
            .padding(.top, 20)
    }

    // MARK: 保存二维码到相册（自助分支）

    private func saveQRCode() {
        guard let img = UIImage(named: "PayQR") else { return }
        PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAsset(from: img)
        } completionHandler: { ok, _ in
            guard ok else { return }
            DispatchQueue.main.async {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                qrSaveTick += 1
                qrSaved = true
                let tick = qrSaveTick
                Task {
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                    if qrSaveTick == tick { qrSaved = false }
                }
            }
        }
    }
}

/// 自绘细线旋转环（参考灵动岛 SpinnerRing：轨道白 13% + 285°
/// 圆头弧，TimelineView 匀速旋转；不用 ProgressView）
private struct FineRing: View {
    let diameter: CGFloat
    let lineWidth: CGFloat
    var color: Color = .white
    var sweep: Double = 285

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let rotation = (t.truncatingRemainder(dividingBy: 1.2) / 1.2) * 360
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.13), lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: sweep / 360)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .rotationEffect(.degrees(rotation))
            .frame(width: diameter, height: diameter)
        }
        .frame(width: diameter, height: diameter)
    }
}

/// 盾 + 锁字形（按定稿 46×52 画布绘制：盾形描边 + 半透明填充，
/// 锁体实心、锁梁描边、锁孔留暗）
private struct ShieldLockGlyph: View {
    let tint: Color

    var body: some View {
        ZStack {
            ShieldOutline()
                .fill(tint.opacity(0.10))
            ShieldOutline()
                .stroke(tint, lineWidth: 2.4)
            ShackleOutline()
                .stroke(tint, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                .fill(tint)
                .frame(width: 15, height: 11)
                .offset(y: 2.5)
            Circle()
                .fill(Color(hex: 0x232327))
                .frame(width: 3.8, height: 3.8)
                .offset(y: 2.4)
        }
        .frame(width: 46, height: 52)
    }
}

/// 盾形轮廓（46×52 画布坐标等比映射到实际 rect）
private struct ShieldOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 46, sy = rect.height / 52
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var path = Path()
        path.move(to: p(23, 2))
        path.addLine(to: p(41, 9))
        path.addLine(to: p(41, 24))
        path.addCurve(to: p(23, 50), control1: p(41, 36), control2: p(34.5, 44.5))
        path.addCurve(to: p(5, 24), control1: p(11.5, 44.5), control2: p(5, 36))
        path.addLine(to: p(5, 9))
        path.closeSubpath()
        return path
    }
}

/// 锁梁（46×52 画布坐标：两腿 + 半圆弧）
private struct ShackleOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 46, sy = rect.height / 52
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var path = Path()
        path.move(to: p(18.5, 23))
        path.addLine(to: p(18.5, 19.6))
        path.addArc(center: p(23, 19.6), radius: 4.5 * sx,
                    startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: p(27.5, 23))
        return path
    }
}
