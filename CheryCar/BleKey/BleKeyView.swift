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

    private var bridge: BleKeyMaterialBridge { BleKeyMaterialBridge(rootKeyProvider: DkProbe.materialRootKey) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            statusLine
            if let code = service.pairCode {
                pairCodeBlock(code)
            }
            jsonEditor
            HStack(spacing: 10) {
                Button("保存配置") { saveConfig() }
                    .buttonStyle(.borderedProminent)
                Button("连接") { connect() }
                    .buttonStyle(.bordered)
                Button("断开") { service.disconnect() }
                    .buttonStyle(.bordered)
                Spacer()
            }
            if case .locked(let problems) = service.outcome, !problems.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(problems, id: \.self) { p in
                        Text("· \(p)").font(.system(size: 12)).foregroundStyle(.orange)
                    }
                }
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
        .onAppear { service.bind(material: bridge) }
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

    private func connect() {
        guard let config = current else { return }
        let problems = service.prepare(config)
        guard problems.isEmpty else { return }
        service.connect(config)
    }
}