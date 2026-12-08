import Foundation
import Security

/// 手动导入的钥匙材料（绕过云端领证）。
///
/// 用途：当云端已经绑了别的身份、`op 01` 永远回 1020 时，直接从**已领到钥匙的
/// 那一侧**把材料取出来用——比如官方 App 的 `Documents/ta/` 三件套，或者你自己
/// 备份里解密出来的 rootKey / payload。
///
/// 存哪里：Keychain，按 VIN 一条，`WhenUnlockedThisDeviceOnly`。
/// 绝不写文件、不进日志、不进 UserDefaults。
enum BleKeyMaterialStore {

    struct Stored: Codable {
        var rootKeyHex: String
        var payloadHex: String
        var savedAt: TimeInterval
        var source: String
    }

    static func account(_ vin: String) -> String { "blekey.material.\(vin.uppercased())" }

    @discardableResult
    static func save(vin: String, rootKey: Data, payload: Data, source: String) -> String? {
        guard rootKey.count == 16 || rootKey.count == 32 else {
            return "rootKey 应为 16 或 32 字节，实际 \(rootKey.count)B"
        }
        guard payload.count >= 147, payload.count <= 508 else {
            return "payload 应为 147…508 字节（df+info，info 恒 147B），实际 \(payload.count)B"
        }
        // 与车端一致的硬约束：最后 147 字节是 info
        let info = payload.suffix(147)
        guard info.count == 147 else { return "取不到 147B 的 info 段" }

        let stored = Stored(rootKeyHex: BleKeyCore.hex(rootKey),
                            payloadHex: BleKeyCore.hex(payload),
                            savedAt: Date().timeIntervalSince1970,
                            source: source)
        guard let data = try? JSONEncoder().encode(stored) else { return "编码失败" }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.lu6618.cherycar.blekey.material",
            kSecAttrAccount as String: account(vin),
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var add = query
            add.merge(attrs) { _, new in new }
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return "写入 Keychain 失败" }
        }
        return nil
    }

    static func load(vin: String) -> (rootKey: Data, payload: Data, source: String, savedAt: TimeInterval)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.lu6618.cherycar.blekey.material",
            kSecAttrAccount as String: account(vin),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              let rootKey = BleKeyCore.bytes(stored.rootKeyHex),
              let payload = BleKeyCore.bytes(stored.payloadHex),
              rootKey.count == 16 || rootKey.count == 32,
              payload.count >= 147, payload.count <= 508 else { return nil }
        return (rootKey, payload, stored.source, stored.savedAt)
    }

    static func delete(vin: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.lu6618.cherycar.blekey.material",
            kSecAttrAccount as String: account(vin),
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// 从「官方 App 的 ta 三件套」拼材料：`_key`（rootKey，可能是 hex 或原始字节）、
    /// `_edf`（df）、`_info`（vckInfo 147B）。三份都可能是 binary 也可能是 hex 文本。
    static func importTa(key: Data, edf: Data, info: Data, vin: String, source: String) -> String? {
        func normalize(_ d: Data) -> Data? {
            // 文本 hex 形态
            if let s = String(data: d, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !s.isEmpty, s.count % 2 == 0, s.allSatisfy(\.isHexDigit),
               let hex = BleKeyCore.bytes(s) {
                return hex
            }
            return d.isEmpty ? nil : d
        }
        guard let rootKey = normalize(key) else { return "_key 读不出内容" }
        guard let df = normalize(edf) else { return "_edf 读不出内容" }
        guard let vck = normalize(info) else { return "_info 读不出内容" }
        guard vck.count == 147 else { return "_info 应为 147B，实际 \(vck.count)B" }
        return save(vin: vin, rootKey: rootKey, payload: df + vck, source: source)
    }
}