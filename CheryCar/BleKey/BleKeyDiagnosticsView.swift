import SwiftUI

/// 蓝牙诊断页（设置页 sheet 内容，严格按 zhilian 文档的诊断工具重建）。
///
/// 只做观察，不发任何控车指令：信号探测、广播观察、GATT 导出、配对观察、
/// 连接触发观察、GATT 抓包开关。诊断日志可能含 VIN 与广播原文，对外分享前脱敏。
struct BleKeyDiagnosticsView: View {
    @StateObject private var attempt = PairingAttempt.shared

    @State private var vin = CheryAPI.loadSession()?.vin ?? ""
    @State private var probeOutput = ""
    @State private var snifferOutput = ""
    @State private var gattOutput = ""
    @State private var watcherOutput = ""
    @State private var tapNote = ""
    @State private var busy = ""

    @State private var bleProbe = BleProbe()
    @State private var sniffer = BroadcastSniffer()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                signalSection
                snifferSection
                gattSection
                attemptSection
                watcherSection
                tapSection
            }
            .padding(.horizontal, 4)
        }
    }

    private var expectedName: String {
        DKProfileStore.authorizedProfile(vin: vin)?.bleFullName ?? ""
    }

    // MARK: - 信号探测

    private var signalSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("信号探测（只扫描，不连接）")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Button(busy == "probe" ? "扫描中…" : "扫 6 秒，看附近 CHR 信号") {
                busy = "probe"
                probeOutput = ""
                bleProbe.scan(seconds: 6) { list in
                    probeOutput = list.isEmpty
                        ? "6 秒内没扫到 CHR 设备：先确认离车够近、蓝牙已开"
                        : list.map { "  \($0.0)　\($0.1) dBm" }.joined(separator: "\n")
                    busy = ""
                }
            }
            .buttonStyle(.bordered).disabled(!busy.isEmpty)
            if !probeOutput.isEmpty {
                Text(probeOutput).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 广播观察

    private var snifferSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("广播观察（配对窗口期的新鲜数）")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("扫广播 6 秒") {
                    busy = "sniff"
                    sniffer.sniff(seconds: 6) { snifferOutput = $0; busy = "" }
                }
                .buttonStyle(.bordered).disabled(!busy.isEmpty)
                Button("探配对码 4 秒") {
                    busy = "sniff"
                    let config = try? SelfPairingConfigurationStore.resolve(vin: vin, expectedName: expectedName)
                    sniffer.probe(seconds: 4, configuration: config) { list, nonce, _, _ in
                        snifferOutput = list.isEmpty
                            ? "没算出候选码（新鲜数 \(nonce)）"
                            : "候选码：" + list.map { $0.text }.joined(separator: " / ") + "（新鲜数 \(nonce)）"
                        busy = ""
                    }
                }
                .buttonStyle(.bordered).disabled(!busy.isEmpty || vin.isEmpty)
            }
            if !snifferOutput.isEmpty {
                Text(snifferOutput).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - GATT 导出

    private var gattSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("GATT 导出（连一台，枚举服务与特征）")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Button(busy == "gatt" ? "导出中…" : "导出 GATT 结构") {
                busy = "gatt"
                GATTDump.shared.dump(preferred: expectedName, seconds: 10) { gattOutput = $0; busy = "" }
            }
            .buttonStyle(.bordered).disabled(!busy.isEmpty)
            if !gattOutput.isEmpty {
                Text(gattOutput).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 配对观察

    private var attemptSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("配对观察（连上后写 FFF1 触发配对，盯车端是否换发新数）")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button(attempt.running ? "观察中…" : "开始配对观察") {
                    attempt.begin(expectedName: expectedName, vin: vin)
                }
                .buttonStyle(.borderedProminent).disabled(attempt.running || vin.isEmpty)
                Button("结束（保留连接）") { attempt.cancel() }
                    .buttonStyle(.bordered).disabled(!attempt.running)
                Button("断开") { attempt.disconnectNow() }
                    .buttonStyle(.bordered)
            }
            if let code = attempt.code {
                HStack(spacing: 12) {
                    Text(code).font(.system(size: 28, weight: .bold, design: .monospaced))
                    Text("系统配对框弹出时输入这个").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            if !attempt.status.isEmpty {
                Text(attempt.status).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let report = attempt.report {
                Text(report).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 连接触发观察

    private var watcherSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("连接触发观察（连上前后广播对比，16 秒）")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Button(busy == "watch" ? "观察中…" : "开始观察") {
                busy = "watch"
                watcherOutput = ""
                let config = try? SelfPairingConfigurationStore.resolve(vin: vin, expectedName: expectedName)
                PairingWatcher.shared.watch(seconds: 16, configuration: config, onCode: { _, _ in }, completion: { text in
                    watcherOutput = text
                    busy = ""
                })
            }
            .buttonStyle(.bordered).disabled(!busy.isEmpty || vin.isEmpty)
            if !watcherOutput.isEmpty {
                Text(watcherOutput).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 抓包

    private var tapSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("GATT 抓包（只读旁路，记录官方 SDK 与车端的收发原文）")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("挂钩抓包") {
                    BLETrafficTap.install()
                    tapNote = "已挂钩（仅本次运行有效，发行版不带抓包钩子）"
                }
                .buttonStyle(.bordered)
                Button("看厂商 trace") {
                    tapNote = IngeekVendorBridge.traceTail(1800)
                }
                .buttonStyle(.bordered)
            }
            if !tapNote.isEmpty {
                Text(tapNote).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }
}
