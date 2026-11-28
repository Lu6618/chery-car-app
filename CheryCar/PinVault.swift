import Foundation
import Security

/// 车控 PIN 预存（Lu v44）：用户在设置页主动预填后，PIN 只存本机钥匙串
/// （加密、ThisDeviceOnly、不同步、不出设备），执行车控时自动验证、免每次输入。
/// 未预存时仍走原 sheet 临时输入、用完即弃。
/// 预存 PIN 验证失败（密码已在官方 App 改过）会被自动清除并回退手动输入，绝不盲重试。
enum PinVault {
    private static let service = "com.lu6618.cherycar.pin"
    private static let account = "control-pin"

    static func save(_ pin: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = Data(pin.utf8)
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let pin = String(data: data, encoding: .utf8), !pin.isEmpty
        else { return nil }
        return pin
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
