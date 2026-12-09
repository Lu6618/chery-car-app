import Foundation
import UIKit

/// 一键诊断：把这次连接需要看的全部证据打成一个文本块，直接复制到剪贴板。
///
/// 设计原则：
/// - **只包含判断所需要的**：配置、钥匙材料、认证应答、见到的帧、尾巴分析；
/// - **不外传其他东西**：不带手机号、不带 sdk_token、不带 VCK 令牌、不带 Authorization；
/// - 复制到剪贴板后由你自己决定发给谁 —— 这段文本里有 rootKey 与 encKey 明文，
///   属于敏感材料，平时不要随手贴。
@MainActor
enum BleKeyDiagnostic {

    static func make(session: BleKeySession, config: BleKeyConfig?) -> String {
        var out = ""
        let stamp = ISO8601DateFormatter().string(from: Date())
        out += "==== 蓝牙钥匙诊断 \(stamp) ====\n"

        if let c = config {
            out += "[配置]\n"
            out += "vin: \(c.vin)\n"
            out += "rawBLEIdentifier: \(c.rawBLEIdentifier)\n"
            out += "blePrefix: \(c.blePrefix)  bleSuffix: \(c.bleSuffix)\n"
            out += "pairCodeType: \(c.pairCodeType)  rssiThreshold: \(c.rssiThreshold)\n"
        } else {
            out += "[配置] 解析失败（JSON 为空或不合格）\n"
        }

        out += "\n[连接状态]\n"
        out += "phase: \(session.phase.rawValue)\n"
        out += "detail: \(session.detail)\n"
        out += "pairCode: \(session.pairCode ?? "-")  来源: \(session.pairCodeSource)\n"
        out += "已验证帧: \(session.verifiedFrames)\n"

        out += "\n[握手证据]\n"
        out += "VIN 尾巴分析: \(session.tailAnalysis.isEmpty ? "-" : session.tailAnalysis)\n"
        out += "VIN 尾巴 hex: \(session.lastTailHex.isEmpty ? "-" : session.lastTailHex)\n"
        out += "认证密文 hex: \(session.lastCipherHex.isEmpty ? "-" : session.lastCipherHex)\n"
        let seen = session.observedSummary
        out += "见过的新帧: \(seen.isEmpty ? "-" : seen.joined(separator: " | "))\n"

        out += "\n[钥匙材料]\n"
        if let record = DkProbe.storedRecord {
            let d = DkProbe.diagnoseMaterial(for: record)
            out += "keyId: \(record.keyId)\n"
            out += "vckInfo 长度: \(record.vckInfo.count / 2)B  到期: \(DkProbe.fmtDate(record.vckExpiry))\n"
            out += "encKey 长度: \(record.encKey.count / 2)B  df 长度: \(record.df.count / 2)B\n"
            out += "解包结论: \(d.reason)\n"
            out += "填充: \(d.padding)  候选数: \(d.candidates)  封装尾: \(d.tailBytes)B\n"
            out += "rootKey: \(d.key.map { BleKeyCore.hex($0) } ?? "-")\n"
            out += "encKey 明文 hex: \(d.plaintext.map { BleKeyCore.hex($0) } ?? "-")\n"
            if let pt = d.plaintext {
                let cands = DkProbe.candidateKeys(from: pt)
                out += "派生候选（\(cands.count)）:\n"
                for c in cands { out += "  \(c.name): \(BleKeyCore.hex(c.key))\n" }
            }
        } else {
            out += "本机无 keyrecord\n"
        }
        return out
    }

    /// 复制到剪贴板，返回是否成功（始终返回 true，除非内容为空）。
    @discardableResult
    static func copy(session: BleKeySession, config: BleKeyConfig?) -> Bool {
        let text = make(session: session, config: config)
        UIPasteboard.general.string = text
        return !text.isEmpty
    }
}