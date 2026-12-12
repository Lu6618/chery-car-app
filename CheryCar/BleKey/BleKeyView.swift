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
    @State private var fillingCloud = false
    @State private var fetchingInterop = false
    @State private var scanning = false
    @State private var scanResults: [NamedBroadcast] = []
    @State private var scanNote = ""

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
            HStack(spacing: 10) {
                Button(fillingCloud ? "正在拉取…" : "从云端车辆资料填入") { fillFromCloud() }
                    .buttonStyle(.bordered)
                    .disabled(fillingCloud || vin.isEmpty)
                Button(fetchingInterop ? "正在拉取…" : "从服务端拉取互操作配置") { fetchInteropConfig() }
                    .buttonStyle(.bordered)
                    .disabled(fetchingInterop)
                Button(scanning ? "正在扫描…" : "扫描附近车机") { scanNearbyCars() }
                    .buttonStyle(.bordered)
                    .disabled(scanning)
                Spacer()
            }
            if !scanNote.isEmpty {
                Text(scanNote).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if !scanResults.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(scanResults) { item in
                        Button {
                            pickScanned(item)
                        } label: {
                            HStack {
                                Text(item.name).font(.system(size: 12, design: .monospaced))
                                Spacer()
                                Text("\(item.rssi) dBm").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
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

    /// 模板里的六项是奇瑞/Ingeek 的固定互操作常量（2026-12-10 抓包+二进制三重证实，
    /// 不是个人凭据——钥匙材料仍按账号+设备+车辆现取）：
    /// appId = 官方 iOS appId（op 110 明文 publicData、App 二进制字面量、旧代码三重证实）；
    /// companyId = 001014006（IngeekDK 二进制字面量 + zhilian fallback 双证实）；
    /// apiBase/apiPath = 官方 App 实调的 DKtrans 通道；
    /// dkParamKey = 16 位 ASCII 传输密钥的 base64（旧代码 DkProbe 的 aesKey，
    /// AES-128-CBC 零 IV，已用两份抓包验证可解密全部 DKtrans 报文）；
    /// dkFingerprint = 官方 App 叶签名证书 SHA-1（候选值；iOS 抓包参数里本无 sign 字段，
    /// 服务端在 iOS 上可能不校验它，若 op 00 因此被拒，下一步是按旧代码的 8 字段形态去掉 sign）。
    /// 模板是可见的默认值，用户仍可在草稿里改；云端填入只补车辆字段，不动这六项。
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
          "appId": "cb54653a1e3d6f6e",
          "companyId": "001014006",
          "apiBase": "https://cloudrivechery.mychery.com",
          "apiPath": "/cheryAppData/DKtrans/business",
          "model": null,
          "keyId": null,
          "rawBLEIdentifier": "请填已核实的原始6字节BLE ID",
          "pairCodeType": 2,
          "bleNameType": 2,
          "dkFingerprint": "11be9804df01ae44c02bf434ce9278e26728945d",
          "dkParamKey": "MTIzNDU2Nzg4NzY1NDMyMQ==",
          "exp": \(exp)
        }
        """
    }

    private func expiryText(_ exp: TimeInterval) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: exp))
    }

    private func keyExpiryText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: date)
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

    // MARK: - ①a 自动填入（只改草稿，不保存）

    /// 当前草稿解成 DKProfile；解不开就从模板起一份，保证自动填总有地方写。
    private func draftProfile() -> DKProfile? {
        if let data = json.data(using: .utf8),
           let profile = try? JSONDecoder().decode(DKProfile.self, from: data) {
            return profile
        }
        guard let data = templateJSON().data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(DKProfile.self, from: data)
    }

    private func applyDraft(_ profile: DKProfile, note: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(profile),
              let text = String(data: data, encoding: .utf8) else { return }
        json = text
        configNote = note
    }

    /// 从云端车辆资料填入：拉一次车辆列表原始条目，用本地
    /// VehicleBLEMetadata 解析本车行的蓝牙字段，写进草稿。
    /// 车辆列表里没有服务地址、AppId、应用指纹、请求密钥，那几项
    /// 永远填不出来，仍需手填；云端没返回原始 ID 时后缀也填不了。
    private func fillFromCloud() {
        guard let session = CheryAPI.loadSession() else {
            configNote = "本机没有登录态，先回主界面登录。"
            return
        }
        guard !vin.isEmpty else {
            configNote = "没有当前车辆 VIN，先回主界面刷新一次车辆列表。"
            return
        }
        fillingCloud = true
        Task { @MainActor in
            defer { fillingCloud = false }
            do {
                let rows = try await CheryAPI.vehicleListRaw(session)
                guard var profile = draftProfile() else {
                    configNote = "草稿解析失败，先点「填入模板」再试。"
                    return
                }
                guard let meta = VehicleBLEMetadata(rows: rows, expectedVIN: vin) else {
                    configNote = "云端车辆资料里没有本车的蓝牙字段（原始 BLE ID、配对类型、名称类型、车型都没返回），仍需手填。"
                    return
                }
                var filled: [String] = []
                var still: [String] = []
                profile.vin = meta.vin
                if let model = meta.modelCode {
                    profile.model = model
                    filled.append("车型")
                }
                if let raw = meta.rawIdentifier {
                    profile.rawBLEIdentifier = raw
                    filled.append("原始 BLE ID")
                    if meta.bleNameType == 2 {
                        profile.blePrefix = "CHR"
                        profile.bleSuffix = SelfKeyTarget.derivedSuffix(forRaw: raw)
                        filled.append("广播名后缀")
                    } else {
                        still.append("广播名后缀（名称类型不是 2，无法从原始 ID 派生）")
                    }
                } else {
                    still.append("原始 BLE ID（云端没有返回）")
                    still.append("广播名后缀")
                }
                if let type = meta.pairCodeType {
                    profile.pairCodeType = type
                    filled.append("配对码类型")
                }
                if let type = meta.bleNameType {
                    profile.bleNameType = type
                    filled.append("名称类型")
                }
                still.append(contentsOf: ["应用指纹", "请求密钥", "服务地址/AppId"])
                let filledText = filled.isEmpty ? "无" : filled.joined(separator: "、")
                applyDraft(profile, note: "已自动填：\(filledText)。仍需手填：\(still.joined(separator: "、"))。检查无误后点「保存配置」。")
            } catch {
                configNote = "车辆资料拉取失败：\(error.localizedDescription)"
            }
        }
    }

    /// 从服务端拉取互操作配置（实验性实测）：用本机登录态调
    /// getAuthorizedRecordStatus（蓝牙授权记录状态），在返回字典里
    /// 找六项（多键名拼写），找到的填进草稿，不自动保存。没命中时，只
    /// 显示返回的顶层 key 名（不显示值），并提示下一步是手机抓包。
    /// 六项的值、accessToken、sdkToken 任何情况下不输出到界面或日志。
    private func fetchInteropConfig() {
        guard let session = CheryAPI.loadSession() else {
            configNote = "本机没有登录态，先回主界面登录。"
            return
        }
        guard let draftVIN = draftProfile()?.vin, !draftVIN.isEmpty else {
            configNote = "没有当前车辆 VIN：先在草稿里填 VIN，或回主界面刷新一次车辆列表。"
            return
        }
        guard draftVIN == session.vin else {
            configNote = "草稿 VIN 与登录态车辆不一致，先回主界面刷新一次车辆列表。"
            return
        }
        fetchingInterop = true
        Task { @MainActor in
            defer { fetchingInterop = false }
            guard var profile = draftProfile() else {
                configNote = "草稿解析失败，先点「填入模板」再试。"
                return
            }
            var found: [String] = []
            var keyReports: [String] = []
            var lastError: Error?
            func absorb(_ dict: [String: Any], label: String) {
                for f in applyInteropDict(dict, to: &profile) where !found.contains(f) {
                    found.append(f)
                }
                if found.isEmpty {
                    let keys = dict.keys.sorted().joined(separator: "、")
                    keyReports.append("\(label)顶层 key：\(keys.isEmpty ? "无" : keys)")
                }
            }
            // 蓝牙授权记录状态
            do {
                absorb(try await CheryAPI.fetchBleAuthorizedRecordStatus(session), label: "授权记录接口")
            } catch let e { lastError = e }
            if !found.isEmpty {
                let filledText = found.joined(separator: "、")
                let missing = ["appId", "companyId", "apiBase", "apiPath", "dkFingerprint", "dkParamKey"].filter { !found.contains($0) }
                let missingText = missing.isEmpty ? "无" : missing.joined(separator: "、")
                applyDraft(profile, note: "已填：\(filledText)。未填：\(missingText)。检查无误后点「保存配置」。")
            } else if !keyReports.isEmpty {
                applyDraft(profile, note: "授权记录接口返回里没有六项。\(keyReports.joined(separator: "；"))。下一步是手机抓包官方 App 打开数字钥匙页时的流量。")
            } else {
                configNote = "互操作配置拉取失败：\(lastError?.localizedDescription ?? "未知错误")"
            }
        }
    }

    /// 在响应字典里找六项（接受多种键名拼写；顶层找不到时再往
    /// 下一层字典里找一层）。只返回命中的字段名，不输出值。
    private func applyInteropDict(_ dict: [String: Any], to profile: inout DKProfile) -> [String] {
        var found: [String] = []
        let candidates: [(field: String, keys: [String])] = [
            ("appId", ["appId", "appID"]),
            ("companyId", ["companyId", "companyID"]),
            ("apiBase", ["apiBase", "baseUrl", "url"]),
            ("apiPath", ["apiPath", "path"]),
            ("dkFingerprint", ["dkFingerprint", "fingerprint"]),
            ("dkParamKey", ["dkParamKey", "paramKey", "secretKey"]),
        ]
        func pick(_ d: [String: Any], keys: [String]) -> String? {
            for key in keys {
                if let v = d[key] as? String, !v.isEmpty { return v }
            }
            return nil
        }
        var layers: [[String: Any]] = [dict]
        for value in dict.values {
            if let nested = value as? [String: Any] { layers.append(nested) }
        }
        for item in candidates {
            for layer in layers {
                if let v = pick(layer, keys: item.keys) {
                    switch item.field {
                    case "appId": profile.appId = v
                    case "companyId": profile.companyId = v
                    case "apiBase": profile.apiBase = v
                    case "apiPath": profile.apiPath = v
                    case "dkFingerprint": profile.dkFingerprint = v
                    case "dkParamKey": profile.dkParamKey = v
                    default: break
                    }
                    found.append(item.field)
                    break
                }
            }
        }
        return found
    }

    /// 扫描附近车机：约 10 秒，列出 CHR + 12 位十六进制的广播名。
    /// 扫不到不假装扫到；点选只填广播名，不推导原始 ID。
    private func scanNearbyCars() {
        scanning = true
        scanResults = []
        scanNote = ""
        BroadcastSniffer.shared.scanNames(seconds: 10) { results, note in
            scanning = false
            if let note {
                scanNote = note
                scanResults = []
                return
            }
            if results.isEmpty {
                scanNote = "附近没扫到车机广播，靠近车再试。"
                return
            }
            scanResults = results
            scanNote = "扫到 \(results.count) 台，点一个把广播名填进草稿（只填名字，不推导原始 ID）。"
        }
    }

    private func pickScanned(_ item: NamedBroadcast) {
        guard var profile = draftProfile() else {
            configNote = "草稿解析失败，先点「填入模板」再试。"
            return
        }
        profile.blePrefix = "CHR"
        profile.bleSuffix = String(item.name.dropFirst(3))
        scanResults = []
        scanNote = ""
        applyDraft(profile, note: "已填入广播名 \(item.name)（\(item.rssi) dBm）。原始 BLE ID 不能从广播名反推，仍以互操作配置为准。")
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
            if true {
                if keyService.hasMaterial, let exp = keyService.materialExpiresAt {
                    Text("临时钥匙有效期至 \(keyExpiryText(exp))（24 小时）\(keyService.materialExpired ? "——已过期，连接前请先重新领取" : "")")
                        .font(.system(size: 11)).foregroundStyle(keyService.materialExpired ? .orange : .secondary)
                }
                Button("重新领取临时钥匙") { Task { await keyService.refreshKey(vin: vin) } }
                    .buttonStyle(.bordered).disabled(keyService.busy || vin.isEmpty)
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
                Button("SDK通道连接（点我）") {
                    channel.stop()
                    Task { await IngeekVendorBridge.shared.connectVehicle(vin: vin.isEmpty ? (savedProfile?.vin ?? DKProfileStore.active?.vin ?? "") : vin) }
                }.buttonStyle(.borderedProminent)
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
