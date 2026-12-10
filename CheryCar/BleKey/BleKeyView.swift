import SwiftUI

/// 蓝牙钥匙页（设置页 sheet 内容，严格按 zhilian 文档重建）。
///
/// 三段分开，不互相冒充结果：
///   ① 本地配置：粘 JSON → 校验 VIN / 12 位后缀 / 有效期 → Keychain 保存；
///   ② 领料：DigitalKeyService 三步（读账号 → 00 初始化 → 35 查询 → 31 领取），
///      领到材料不等于能开车；
///   ③ 自研通道：SelfKeyChannel 扫描 → 连接 → 握手 → 会话，只有收到并通过
///      校验的状态帧才算「已验证」。
struct BleKeyView: View {
    @StateObject private var channel = SelfKeyChannel.shared
    @StateObject private var keyService = DigitalKeyService()

    @State private var vin = CheryAPI.loadSession()?.vin ?? ""
    @State private var json = ""
    @State private var configNote = ""
    @State private var savedProfile: DKProfile?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                statusLine
                if let code = channel.pairingCode {
                    pairCodeBlock(code)
                }
                configSection
                provisionSection
                channelSection
                Text("状态只分三档：已提交（发了，等回执）、已回执（车端收到，未验证）、已验证（收到并通过校验的状态帧）。领到钥匙材料不等于认证通过；配对码只在车机上显示，输进系统配对框。")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 4)
        }
        .onAppear {
            refreshProfile()
            keyService.loadLocalState()
        }
    }

    // MARK: - 状态

    private var statusLine: some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 8, height: 8)
            Text(channel.phase.title).font(.system(size: 14, weight: .semibold))
            Spacer()
            Text(channel.sessionEstablished ? "已验证 \(channel.verifiedFrameCount) 帧" : channel.detail)
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var tint: Color {
        switch channel.phase {
        case .session: return .green
        case .handshaking, .scanning, .connecting, .discovering, .preparing: return .blue
        case .failed: return .red
        case .pairing: return .orange
        default: return .gray
        }
    }

    private func pairCodeBlock(_ code: String) -> some View {
        HStack(spacing: 12) {
            Text(code)
                .font(.system(size: 34, weight: .bold, design: .monospaced))
                .textSelection(.enabled)
            VStack(alignment: .leading, spacing: 2) {
                Text("系统配对框弹出时输入这个")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                if !channel.pairingNonce.isEmpty {
                    Text("新鲜数 \(channel.pairingNonce)")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - ① 本地配置

    private var configSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("本车配置 JSON").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            TextEditor(text: $json)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 110)
                .padding(6)
                .background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 10) {
                Button("填入模板") { json = templateJSON() }
                    .buttonStyle(.bordered)
                Button("保存配置") { saveConfig() }
                    .buttonStyle(.borderedProminent)
                Spacer()
            }
            if let p = savedProfile {
                Text("已保存：\(p.bleFullName)　有效期至 \(expiryText(p.exp))\(p.needsRenew ? "（快过期）" : "")")
                    .font(.system(size: 11)).foregroundStyle(p.needsRenew ? .orange : .secondary)
            }
            if !configNote.isEmpty {
                Text(configNote).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private func templateJSON() -> String {
        let exp = Int(Date().addingTimeInterval(365 * 24 * 3600).timeIntervalSince1970)
        return """
        {
          "v": 1,
          "vin": "\(vin)",
          "blePrefix": "CHR",
          "bleSuffix": "请填12位十六进制后缀",
          "rssiThreshold": -78,
          "statusOffset": 8,
          "statusLength": 4,
          "appId": "",
          "companyId": "",
          "apiBase": "",
          "apiPath": "",
          "model": null,
          "keyId": null,
          "rawBLEIdentifier": "请填已核实的原始6字节BLE ID",
          "pairCodeType": 2,
          "bleNameType": 2,
          "dkFingerprint": null,
          "dkParamKey": null,
          "exp": \(exp)
        }
        """
    }

    private func expiryText(_ exp: TimeInterval) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: exp))
    }

    private func saveConfig() {
        guard let data = json.data(using: .utf8),
              let profile = try? JSONDecoder().decode(DKProfile.self, from: data) else {
            configNote = "JSON 解析失败：检查格式"
            return
        }
        do {
            try DKProfileStore.saveLocal(profile, expectedVIN: profile.vin)
            savedProfile = profile
            vin = profile.vin
            configNote = "已保存到本机钥匙串（仅本机，不上传）"
        } catch {
            configNote = error.localizedDescription
        }
    }

    private func refreshProfile() {
        guard !vin.isEmpty else { return }
        savedProfile = DKProfileStore.authorizedProfile(vin: vin)
        if savedProfile == nil, let data = json.data(using: .utf8) {
            savedProfile = try? JSONDecoder().decode(DKProfile.self, from: data)
        }
    }

    // MARK: - ② 领料

    private var provisionSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("领料（官方账号 → 本机身份 → 钥匙材料）")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(keyService.step.title).font(.system(size: 12, weight: .semibold))
                if !keyService.accountTail.isEmpty {
                    Text("尾号 \(keyService.accountTail)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                if keyService.hasMaterial {
                    Text("本机已有材料").font(.system(size: 11)).foregroundStyle(.green)
                }
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                Button("读账号") { Task { await keyService.syncAccount(vin: vin) } }
                    .buttonStyle(.bordered).disabled(keyService.busy || vin.isEmpty)
                Button("00 初始化") { Task { await keyService.initializeIdentity(vin: vin) } }
                    .buttonStyle(.bordered).disabled(keyService.busy || vin.isEmpty)
                Button("35 查状态") { Task { await keyService.queryKeyStatus(vin: vin) } }
                    .buttonStyle(.bordered).disabled(keyService.busy || vin.isEmpty)
                Button("31 领取") { Task { await keyService.claimKey(vin: vin) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(keyService.busy || vin.isEmpty || !keyService.allowsDownload)
            }
            if let ks = keyService.keyStatus {
                Text("钥匙状态：\(ks)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if !keyService.fingerprint.isEmpty {
                Text("本机身份指纹：\(keyService.fingerprint)")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
            if !keyService.message.isEmpty {
                Text(keyService.message).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Button("清理开通会话（不动私钥与已领材料）") { keyService.resetProvisioningSession() }
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    // MARK: - ③ 自研通道

    private var channelSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("自研通道（扫描 → 连接 → 握手 → 会话）")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("连接（单次）") { startChannel(daemon: false) }
                    .buttonStyle(.borderedProminent).disabled(channel.running || vin.isEmpty)
                Button(channel.daemonRunning ? "常驻运行中" : "常驻") { startChannel(daemon: true) }
                    .buttonStyle(.bordered).disabled(channel.daemonRunning || vin.isEmpty)
                Button("停止") { channel.stop() }
                    .buttonStyle(.bordered).disabled(!channel.running && !channel.daemonRunning)
                Spacer()
            }
            if !channel.detail.isEmpty {
                Text(channel.detail).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
            }
            if !channel.lines.isEmpty {
                ScrollView {
                    Text(channel.lines.suffix(120).joined(separator: "\n"))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }
        }
    }

    private func startChannel(daemon: Bool) {
        guard !vin.isEmpty else { return }
        let name = DKProfileStore.authorizedProfile(vin: vin)?.bleFullName ?? ""
        if daemon {
            channel.startDaemon(expectedName: name, vin: vin)
        } else {
            channel.start(expectedName: name, vin: vin)
        }
    }
}
