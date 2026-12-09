import Foundation
import SwiftUI

/// 一台车的蓝牙钥匙配置。字段来源：车辆接口 customerData + 实车广播名。
///
/// 只描述"去哪辆车、用哪个原始 ID、有效期到什么时候"，**不含任何密钥**。
struct BleKeyConfig: Codable, Equatable {
    var vin: String = ""
    var blePrefix: String = "CHR"
    var bleSuffix: String = ""
    var rawBLEIdentifier: String = ""
    var pairCodeType: Int = 2
    var rssiThreshold: Int = -90
    var exp: TimeInterval = 4_102_444_800

    var fullName: String { blePrefix + bleSuffix }
    var isExpired: Bool { Date().timeIntervalSince1970 > exp }

    /// 人话问题清单；空数组 = 可以进入连接流程。任何一项都**不自动补默认值**。
    func problems() -> [String] {
        var out: [String] = []
        if vin.range(of: "^[A-HJ-NPR-Z0-9]{17}$", options: .regularExpression) == nil {
            out.append("VIN 不是 17 位（不含 I/O/Q）")
        }
        if blePrefix.isEmpty { out.append("广播名前缀为空，正常是 CHR") }
        if bleSuffix.count != 12 || !bleSuffix.allSatisfy(\.isHexDigit) {
            out.append("广播名后缀不是 12 位十六进制")
        }
        if BleKeyCore.normalizeId(rawBLEIdentifier) == nil {
            out.append("原始蓝牙 ID 不是十二位十六进制")
        }
        if pairCodeType != 2 { out.append("pairCodeType 为 \(pairCodeType)，当前只验证了类型 2") }
        if let derived = BleKeyCore.derivedSuffix(forRaw: rawBLEIdentifier),
           !derived.elementsEqual(bleSuffix.uppercased()) {
            out.append("原始 ID 派生后缀是 \(derived)，与配置的 \(bleSuffix) 不一致")
        }
        if isExpired { out.append("本地配置已过期") }
        return out
    }

    static func decode(_ json: String) -> BleKeyConfig? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(BleKeyConfig.self, from: data)
    }

    func encoded() -> String {
        guard let data = try? JSONEncoder().encode(self) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

/// 配置的持久化：Keychain 里按 VIN 存一条，`WhenUnlockedThisDeviceOnly`。
enum BleKeyConfigStore {
    private static let service = "com.lu6618.cherycar.blekey.config"

    static func save(_ config: BleKeyConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: config.vin,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var add = query
            add.merge(attrs) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func load(vin: String) -> BleKeyConfig? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: vin,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(BleKeyConfig.self, from: data)
    }

    static func delete(vin: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: vin,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 钥匙材料来源。这里给出接口，实现由 App 侧接（领料结果已在 Keychain 里的那条链路）。
///
/// rootKey 必须 16 或 32 字节；payload = df ‖ vckInfo(147B)，合计 ≤ 508B。
protocol BleKeyMaterialProvider {
    func material(for config: BleKeyConfig) -> BleKeySession.Material?
}

/// 对外唯一门面：把「配置校验 → 算码 → 连接 → 三态」收在一处。
@MainActor
final class BleKeyService: ObservableObject {

    enum Outcome: Equatable {
        case locked([String])
        case ready(String)                 // 配置就绪，还没连
        case working(String)               // 扫描/连接/握手
        case submitted(String)             // 帧已发出，无回执
        case acknowledged(String)          // 车端回执
        case verified(Int)                 // CMAC 通过的状态帧
        case failed(String, Bool)          // (原因, 可否重试)

        var canClaimConnected: Bool { if case .verified = self { return true }; return false }
    }

    @Published private(set) var outcome: Outcome = .locked([])
    @Published private(set) var pairCode: String?
    @Published private(set) var pairCodeSource = ""
    @Published private(set) var detail = ""
    /// 钥匙材料的真实状态（没有记录 / 属于别的车 / 解不开 / 就绪），UI 直接显示
    @Published private(set) var keyStatusText = "钥匙状态未知"
    /// VIN 回显尾巴的分析（握手失败时最有用的线索）
    @Published private(set) var tailNote = ""

    let session = BleKeySession()
    private var materialProvider: BleKeyMaterialProvider?
    private var pollTask: Task<Void, Never>?

    func bind(material provider: BleKeyMaterialProvider) { materialProvider = provider }

    /// 只读校验：不发网络、不发帧。返回 problems 供 UI 逐条显示。
    func prepare(_ config: BleKeyConfig) -> [String] {
        let problems = config.problems()
        if !problems.isEmpty {
            outcome = .locked(problems)
            return problems
        }
        let bridge = materialProvider as? BleKeyMaterialBridge
        let statusText = bridge.map { BleKeyMaterialBridge.status(for: config, unwrap: $0.rootKeyProvider).text }
            ?? "未注入材料来源"
        keyStatusText = statusText

        if let m = materialProvider?.material(for: config) {
            session.setMaterialPayload(m.payload)
            outcome = .ready("配置就绪，可以连接")
        } else {
            outcome = .ready("配置就绪（\(statusText)）")
        }
        return []
    }

    /// 只读刷新「钥匙状态」，用于页面刚打开时给出真实结论（不连接、不改 outcome）。
    func refreshKeyStatus(for config: BleKeyConfig?) {
        guard let config else { keyStatusText = "还没有可用的本车配置"; return }
        if let bridge = materialProvider as? BleKeyMaterialBridge {
            keyStatusText = BleKeyMaterialBridge.status(for: config, unwrap: bridge.rootKeyProvider).text
        } else if materialProvider != nil {
            keyStatusText = materialProvider?.material(for: config) == nil ? "未取到材料" : "钥匙就绪"
        } else {
            keyStatusText = "未注入材料来源"
        }
    }

    /// 连接前先算码：车端一连上就停广播，配对框弹出时来不及再扫。
    func previewPairCode(_ config: BleKeyConfig, advertisement: Data) {
        if let r = try? BleKeyCore.pairCode(rawId: config.rawBLEIdentifier,
                                            advertisement: advertisement,
                                            pairCodeType: config.pairCodeType) {
            pairCode = r.text
            pairCodeSource = "新鲜数 \(BleKeyCore.hex(advertisement.prefix(4)))"
        } else {
            pairCode = nil
            pairCodeSource = "这条广播算不出确定码"
        }
    }

    func connect(_ config: BleKeyConfig) {
        let problems = prepare(config)
        guard problems.isEmpty else { return }
        guard let material = materialProvider?.material(for: config) else {
            if let bridge = materialProvider as? BleKeyMaterialBridge {
                let st = BleKeyMaterialBridge.status(for: config, unwrap: bridge.rootKeyProvider)
                keyStatusText = st.text
                outcome = .failed(st.text, false)
            } else {
                outcome = .failed("本机还没有这把钥匙，先去领钥匙", false)
            }
            return
        }
        session.pendingRawId = config.rawBLEIdentifier
        session.pendingPairType = config.pairCodeType
        session.start(expectedName: config.fullName.uppercased(), vin: config.vin, pairCode: pairCode, material: material)
        outcome = .working("正在查找 \(config.fullName)")
        startPolling(config)
    }

    func disconnect() {
        pollTask?.cancel()
        pollTask = nil
        session.stop()
        outcome = .ready("已断开")
    }

    private func startPolling(_ config: BleKeyConfig) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.reflect()
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }

    private func reflect() {
        detail = session.detail
        tailNote = session.tailAnalysis
        if let code = session.pairCode, code != pairCode {
            pairCode = code
            if !session.pairCodeSource.isEmpty { pairCodeSource = session.pairCodeSource }
        }
        switch session.phase {
        case .idle, .finished:
            if case .verified = outcome { return }
            outcome = .ready("未连接")
        case .scanning, .connecting, .discovering, .handshaking:
            outcome = .working(session.detail)
        case .session:
            outcome = session.verifiedFrames > 0 ? .verified(session.verifiedFrames)
                                                 : .acknowledged("会话已建立，等待车辆状态")
        case .failed:
            outcome = .failed(session.detail, true)
        }
    }

    /// 写码时把 6 位数挂到屏幕最上层（系统配对框弹出时用户来不及切页）。
    var codeForSystemPrompt: String? { session.phase == .handshaking ? pairCode : pairCode }
}