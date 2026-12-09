import SwiftUI
import Security

/// 蓝牙钥匙设置卡（设置页 sheet 内容）。
///
/// 交互刻意做得很直白：粘配置 JSON → 保存 → 连接；
/// 配对码在连接前就算出来并挂在最上面，系统配对框弹出时抬手就能看到。
struct BleKeyKeyCard: View {
    @StateObject private var service = BleKeyService()
    @State private var json = ""
    @State private var saved = false
    @State private var loadedVIN = ""
    @State private var builderNotes: [String] = []
    @State private var building = false
    @State private var rootKeyHex = ""
    @State private var payloadHex = ""
    @State private var importNote = ""
    @State private var diagNote = ""
    @State private var showImporter = false
    @State private var sdkNote = ""
    @State private var sdkBusy = false
    @State private var sdkLog = ""

    private var bridge: BleKeyMaterialBridge { BleKeyMaterialBridge(rootKeyProvider: DkProbe.materialRootKey) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            statusLine
            if let code = service.pairCode {
                pairCodeBlock(code)
            }
            jsonEditor
            VStack(spacing: 8) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    Button(building ? "生成中…" : "自动生成（接口+扫5秒）") { autoGenerate() }
                        .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .disabled(building)
                    Button("保存配置") { saveConfig() }
                        .buttonStyle(.borderedProminent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Button("连接") { connect() }
                        .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Button("断开") { service.disconnect() }
                        .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Button("复制诊断") {
                        let ok = BleKeyDiagnostic.copy(session: service.session, config: current)
                        diagNote = ok ? "诊断已复制" : "复制失败"
                    }
                    .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Button("SDK 接口") {
                        if IngeekKit.isLoaded || IngeekKit.loadFrameworks().contains("dlopen(IngeekDK): 成功") {
                            sdkNote = "已复制 SDK 接口清单"
                            IngeekKit.copyDump()
                        } else {
                            sdkNote = "厂商框架没载入"
                        }
                    }
                    .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    Button("⓪ SDK 体检") {
                        guard let sess = CheryAPI.loadSession() else { sdkNote = "先登录"; return }
                        sdkLog = IngeekKit.stepHealth(appId: "cb54653a1e3d6f6e", usersig: sess.sdkToken)
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "⓪ 结果已复制"
                    }
                    .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Button(sdkBusy ? "初始化中…" : "① 初始化(配置)") {
                        guard let sess = CheryAPI.loadSession(), let cfg = current else { sdkNote = "先登录并填 VIN"; return }
                        sdkBusy = true
                        let conf: [String: Any] = [
                            "appId": "cb54653a1e3d6f6e",
                            "userId": sess.dtspId,
                            "mobile": sess.phone,
                            "usersig": sess.sdkToken,
                            "vin": cfg.vin,
                            "companyId": "",
                            "url": ""
                        ]
                        Task {
                            let log = await IngeekKit.stepInitConfig(conf as [AnyHashable: Any])
                            sdkLog = log
                            sdkBusy = false
                            UIPasteboard.general.string = log
                            sdkNote = "① 结果已复制"
                        }
                    }
                    .buttonStyle(.borderedProminent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    .disabled(sdkBusy)
                    Button("① 探令牌") {
                        guard let sess = CheryAPI.loadSession() else { sdkNote = "先登录"; return }
                        sdkLog = IngeekKit.stepToken(appId: "cb54653a1e3d6f6e",
                                                     mobile: sess.phone,
                                                     usersig: sess.sdkToken)
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "探令牌结果已复制"
                    }
                    .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Button("② 查本地钥匙") {
                        guard let cfg = current else { sdkNote = "先填 VIN"; return }
                        sdkLog = IngeekKit.stepQuery(vin: cfg.vin)
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "② 结果已复制"
                    }
                    .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    Button("⓪b 读内部字段") {
                        var out = ""
                        for cls in ["IngeekDigitalKeyKit", "IngeekConfiguration",
                                    "IngeekServerInfoManager", "IngeekServerInfoModel",
                                    "IngeekVersionInfo", "VCKVehicleInfo"] {
                            out += IngeekKit.dumpIVars(cls) + "\n"
                        }
                        sdkLog = out
                        UIPasteboard.general.string = out
                        sdkNote = "⓪b 结果已复制（\(out.count) 字符）"
                    }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Button("①b 正门初始化") {
                        guard let sess = CheryAPI.loadSession(), let cfg = current else { sdkNote = "先登录并填 VIN"; return }
                        let conf: [String: Any] = [
                            "appId": "cb54653a1e3d6f6e",
                            "userId": sess.dtspId,
                            "mobile": sess.phone,
                            "usersig": sess.sdkToken,
                            "vin": cfg.vin,
                            "companyId": "",
                            "url": ""
                        ]
                        sdkLog = IngeekKit.initConfig(conf as [AnyHashable: Any])
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "①b 结果已复制"
                    }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Button("③ 试 URL 拼法") {
                        guard let sess = CheryAPI.loadSession() else { sdkNote = "先登录"; return }
                        let pairs: [[String: String]] = [
                            ["baseUrl": "https://cloudrivechery.mychery.com", "path": "/cheryAppData/DKtrans"],
                            ["baseUrl": "https://cloudrivechery.mychery.com/cheryAppData/DKtrans", "path": ""],
                            ["baseUrl": "https://cloudrivechery.mychery.com/cheryAppData/DKtrans", "path": "/business"],
                            ["baseUrl": "https://cloudrivechery.mychery.com", "path": "/cheryAppData"],
                            ["baseUrl": "https://cloudrivechery.mychery.com/cheryAppData", "path": "/DKtrans"],
                            ["baseUrl": "https://cloudrivechery.mychery.com/cheryAppData/DKtrans/business", "path": ""]
                        ]
                        sdkLog = IngeekKit.probeURLs(pairs: pairs,
                                                     appId: "cb54653a1e3d6f6e",
                                                     userId: sess.dtspId,
                                                     mobile: sess.phone,
                                                     usersig: sess.sdkToken,
                                                     companyId: "",
                                                     deviceId: DkProbe.identity?.deviceId ?? "")
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "③ 结果已复制"
                    }
                    .buttonStyle(.borderedProminent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Button("①d 补大写键") {
                        guard let sess = CheryAPI.loadSession() else { sdkNote = "先登录"; return }
                        let fields: [String: Any] = [
                            "appId": "cb54653a1e3d6f6e",
                            "appToken": sess.sdkToken,
                            "userId": sess.dtspId,
                            "mobile": sess.phone,
                            "baseUrl": "https://cloudrivechery.mychery.com",
                            "path": "/cheryAppData/DKtrans",
                            "session": sess.dtspId,
                            "companyId": "",
                            "deviceId": DkProbe.identity?.deviceId ?? ""
                        ]
                        sdkLog = IngeekKit.patchCaps(fields as [AnyHashable: Any])
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "①d 结果已复制"
                    }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Button(sdkBusy ? "初始化中…" : "②s1 Secure 配置") {
                        guard let sess = CheryAPI.loadSession(), let cfg = current else { sdkNote = "先登录并填 VIN"; return }
                        sdkBusy = true
                        let conf: [String: Any] = [
                            "appId": "cb54653a1e3d6f6e",
                            "appToken": sess.sdkToken,
                            "userId": sess.dtspId,
                            "mobile": sess.phone,
                            "baseUrl": "https://cloudrivechery.mychery.com",
                            "path": "/cheryAppData/DKtrans",
                            "session": sess.dtspId,
                            "companyId": "",
                            "deviceId": DkProbe.identity?.deviceId ?? ""
                        ]
                        Task {
                            sdkLog = await IngeekKit.secureInit(conf as [AnyHashable: Any])
                            sdkBusy = false
                            UIPasteboard.general.string = sdkLog
                            sdkNote = "②s1 结果已复制"
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .disabled(sdkBusy)
                    Button(sdkBusy ? "初始化中…" : "②s2 Secure 正门") {
                        guard let sess = CheryAPI.loadSession() else { sdkNote = "先登录"; return }
                        sdkBusy = true
                        Task {
                            sdkLog = await IngeekKit.secureInitVirtualkey(
                                appId: "cb54653a1e3d6f6e",
                                mobile: sess.phone,
                                usersig: sess.sdkToken,
                                session: sess.dtspId,
                                companyId: "",
                                url: "https://cloudrivechery.mychery.com")
                            sdkBusy = false
                            UIPasteboard.general.string = sdkLog
                            sdkNote = "②s2 结果已复制"
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .disabled(sdkBusy)
                    Button("②a 装 TA") {
                        sdkLog = IngeekKit.installTA()
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "②a 结果已复制"
                    }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Button("②b1 第二步(nil)") {
                        sdkLog = IngeekKit.secondStepWith("nil", deviceId: DkProbe.identity?.deviceId ?? "")
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "②b1 结果已复制"
                    }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Button("②b2 第二步(deviceId)") {
                        sdkLog = IngeekKit.secondStepWith("deviceId", deviceId: DkProbe.identity?.deviceId ?? "")
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "②b2 结果已复制"
                    }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Button("②b3 第二步(配置)") {
                        sdkLog = IngeekKit.secondStepWith("config", deviceId: DkProbe.identity?.deviceId ?? "")
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "②b3 结果已复制"
                    }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Button("②c 取令牌") {
                        guard let sess = CheryAPI.loadSession() else { sdkNote = "先登录"; return }
                        sdkLog = IngeekKit.accessToken(appId: "cb54653a1e3d6f6e",
                                                       mobile: sess.phone,
                                                       usersig: sess.sdkToken,
                                                       companyId: "",
                                                       url: "https://cloudrivechery.mychery.com")
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "②c 结果已复制"
                    }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Button("①c 配置对象") {
                        guard let sess = CheryAPI.loadSession(), let cfg = current else { sdkNote = "先登录并填 VIN"; return }
                        let fields: [String: Any] = [
                            "appId": "cb54653a1e3d6f6e",
                            "appToken": sess.sdkToken,
                            "userId": sess.dtspId,
                            "mobile": sess.phone,
                            "baseUrl": "https://cloudrivechery.mychery.com",
                            "path": "/cheryAppData/DKtrans",
                            "session": sess.dtspId,
                            "companyId": "",
                            "deviceId": DkProbe.identity?.deviceId ?? ""
                        ]
                        sdkLog = IngeekKit.initConfigObject(fields as [AnyHashable: Any])
                        UIPasteboard.general.string = sdkLog
                        sdkNote = "①c 结果已复制"
                    }
                    .buttonStyle(.bordered)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Button(sdkBusy ? "初始化中…" : "③ 初始化(旧)") {
                        guard let sess = CheryAPI.loadSession() else { sdkNote = "先登录"; return }
                        sdkBusy = true
                        Task {
                            let log = await IngeekKit.stepInit(appId: "cb54653a1e3d6f6e",
                                                               userId: sess.dtspId,
                                                               mobile: sess.phone,
                                                               usersig: sess.sdkToken)
                            sdkLog = log
                            sdkBusy = false
                            UIPasteboard.general.string = log
                            sdkNote = "③ 结果已复制"
                        }
                    }
                    .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    .disabled(sdkBusy)
                }
            }
            if case .locked(let problems) = service.outcome, !problems.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(problems, id: \.self) { p in
                        Text("· \(p)").font(.system(size: 12)).foregroundStyle(.orange)
                    }
                }
            }
            manualImportSection
            Text("钥匙：" + service.keyStatusText)
                .font(.system(size: 11))
                .foregroundStyle(service.keyStatusText.hasPrefix("钥匙就绪") ? Color.secondary : Color.orange)
            if !builderNotes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(builderNotes, id: \.self) { line in
                        Text("· \(line)")
                            .font(.system(size: 11))
                            .foregroundStyle((line.contains("不一致") || line.contains("没有") || line.contains("只验证")) ? Color.orange : Color.secondary)
                    }
                }
            }
            if !sdkLog.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(sdkLog)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            }
            if !sdkNote.isEmpty {
                Text(sdkNote).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if !diagNote.isEmpty {
                Text(diagNote).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if !service.tailNote.isEmpty {
                Text(service.tailNote)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if !service.session.tailAnalysis.isEmpty {
                Text(service.session.tailAnalysis)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if !service.session.rxSummary.isEmpty {
                Text("本轮收到帧：" + service.session.rxSummary)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if !service.detail.isEmpty {
                Text(service.detail)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Text("说明：配对码必须连接前算出（车端连上就停广播）；写码只在会话建立后、车端要码时做；只有收到并通过校验的状态帧才算“已连接车辆”。")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            importFiles(result)
        }
        .onAppear {
            service.bind(material: bridge)
            // 打开就给出真实结论：先补配置（没粘过就从 Keychain 里按当前 VIN 取），再刷新钥匙状态
            if BleKeyConfig.decode(json) == nil,
               let vin = CheryAPI.loadSession()?.vin,
               let saved = BleKeyConfigStore.load(vin: vin) {
                json = saved.encoded()
            }
            service.refreshKeyStatus(for: BleKeyConfig.decode(json))
            let tr = IngeekKit.trace()
            if !tr.isEmpty && tr != "（没有记录）" { sdkLog = "上次崩溃前记录：\n" + tr }
        }
    }

    private var statusLine: some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 8, height: 8)
            Text(title).font(.system(size: 14, weight: .semibold))
            Spacer()
            if let src = Optional(service.pairCodeSource), !src.isEmpty {
                Text(src).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private var title: String {
        switch service.outcome {
        case .locked: return "配置不可用"
        case .ready(let s): return s
        case .working(let s): return s
        case .submitted(let s): return "\(s)已提交，等车辆回应"
        case .acknowledged(let s): return s
        case .verified(let n): return "已连接车辆（已验证 \(n) 帧）"
        case .failed(let s, _): return s
        }
    }

    private var tint: Color {
        switch service.outcome {
        case .verified: return .green
        case .acknowledged, .submitted: return .blue
        case .failed: return .red
        case .locked: return .orange
        default: return .gray
        }
    }

    private func pairCodeBlock(_ code: String) -> some View {
        HStack(spacing: 12) {
            Text(code)
                .font(.system(size: 34, weight: .bold, design: .monospaced))
                .textSelection(.enabled)
            Text("系统配对框弹出时输入这个")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private var jsonEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("本车配置 JSON").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            TextEditor(text: $json)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 110)
                .padding(6)
                .background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    /// 云端绑死（op 01 回 1020）时的旁路：直接粘材料，不经过领证
    private var manualImportSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("高级：手动导入材料（绕过云端领证）")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("rootKey hex（16 或 32 字节 = 32/64 位 hex）", text: $rootKeyHex)
                .font(.system(size: 11, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("payload hex（df ‖ info，info 恒 147B，合计 ≤508B）", text: $payloadHex)
                .font(.system(size: 11, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack(spacing: 10) {
                Button("保存材料") {
                    guard let config = current else { importNote = "先在上面的 JSON 里填好 VIN"; return }
                    guard let rk = BleKeyCore.bytes(rootKeyHex), let pl = BleKeyCore.bytes(payloadHex) else {
                        importNote = "hex 解析失败"; return
                    }
                    if let err = BleKeyMaterialStore.save(vin: config.vin, rootKey: rk, payload: pl, source: "手动导入") {
                        importNote = err
                    } else {
                        importNote = "已保存到 Keychain（仅本机）"
                        _ = service.prepare(config)
                    }
                }
                .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                Button("从文件导入…") { showImporter = true }
                    .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                Button("清除材料") {
                    if let config = current { BleKeyMaterialStore.delete(vin: config.vin) }
                    importNote = "已清除"
                }
                .buttonStyle(.bordered)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                Spacer()
            }
            if !importNote.isEmpty {
                Text(importNote).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private var current: BleKeyConfig? { BleKeyConfig.decode(json) }

    private func saveConfig() {
        guard let config = current else {
            saved = false
            service.prepare(BleKeyConfig())          // 触发 locked 文案
            return
        }
        let problems = service.prepare(config)
        guard problems.isEmpty else { saved = false; return }
        BleKeyConfigStore.save(config)
        loadedVIN = config.vin
        saved = true
    }

    /// 一键：读会话里的 VIN → 拉车辆列表 → 抽 bleMac/pairCodeType → 派生后缀 → 填进编辑器
    private func autoGenerate() {
        guard !building else { return }
        building = true
        builderNotes = []
        Task {
            let vin = CheryAPI.loadSession()?.vin ?? loadedVIN
            guard !vin.isEmpty else {
                await MainActor.run { building = false; builderNotes = ["还没有登录会话，先登录再试"] }
                return
            }
            let draft = await BleKeyConfigBuilder.autoScanned(vin: vin, prefix: "CHR", seconds: 5)
            await MainActor.run {
                building = false
                builderNotes = draft.notes + draft.problems
                json = draft.config.encoded()
                if !draft.problems.isEmpty {
                    _ = service.prepare(draft.config)
                }
            }
        }
    }

    /// 从文件系统导入官方 App 的 ta 三件套（_key / _edf / _info）。
    /// 按文件名后缀优先判断，判断不出再按大小兜底（32/16=key，147=info，71=edf）。
    private func importFiles(_ result: Result<[URL], Error>) {
        guard let config = current else { importNote = "先填好 VIN"; return }
        switch result {
        case .failure(let e):
            importNote = "选择文件失败：\(e.localizedDescription)"
        case .success(let urls):
            var key: Data?, edf: Data?, info: Data?
            for url in urls {
                let started = url.startAccessingSecurityScopedResource()
                defer { if started { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { continue }
                let name = url.lastPathComponent.lowercased()
                if name.contains("info") { info = data }
                else if name.contains("edf") || name.contains("df") { edf = data }
                else if name.contains("key") { key = data }
                else {
                    switch data.count {
                    case 147: info = data
                    case 71: edf = data
                    case 16, 32: key = data
                    default: break
                    }
                }
            }
            guard let k = key, let d = edf, let i = info else {
                importNote = "没凑齐三件套（key \(key?.count ?? 0)B / edf \(edf?.count ?? 0)B / info \(info?.count ?? 0)B）"
                return
            }
            if let err = BleKeyMaterialStore.importTa(key: k, edf: d, info: i,
                                                      vin: config.vin, source: "官方 ta 三件套") {
                importNote = err
            } else {
                importNote = "已导入（key \(k.count)B / edf \(d.count)B / info \(i.count)B）"
                _ = service.prepare(config)
            }
        }
    }

    private func connect() {
        guard let config = current else { return }
        let problems = service.prepare(config)
        guard problems.isEmpty else { return }
        service.connect(config)
    }
}