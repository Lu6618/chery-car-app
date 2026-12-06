import Foundation
import Security

/// 钥匙串共享兜底（v160）：App Group `group.8c6ed0795f944b89.5` 只存在于
/// GIZ59 的描述文件里——别人拿未签包用自己的证书自签后，描述文件里
/// 没有这个组，扩展（小组件 / 控制中心）读不到主 App 写的任何组数据，
/// 组件空白、按钮无凭据。钥匙串不一样：查询**不指定**
/// kSecAttrAccessGroup 时落进默认访问组，而默认组由 AppIdentifierPrefix
/// 决定——主 App 与自己的 appex 被同一张证书重签后前缀必然一致，
/// 条目天然互通，与描述文件里有没有组无关。
/// 故所有组通道小值（快照 / 凭据镜像 / 组件配置 / 忙碌标记）一律
/// 双写一份到这里、读时组优先钥匙串兜底；组通道行为与键名一概不动。
/// 以小体积 JSON 文本为主；唯一例外是组件车图（组容器里的
/// widget-car.png 文件）——另存一份下采样 JPEG 副本（见 WidgetCarRender
/// 的兜底写图），让兜底通道下组件也有车图。与主 App Keychain.swift
/// 的会话存储（service com.lu6618.cherycar）分开 service，互不干扰。
/// 本文件在 App 与扩展两个 target 各有一份相同实现，改须两处同步。
enum SharedKeychain {
    private static let service = "com.lu6618.cherycar.shared"

    /// 各组键在钥匙串里的 account 名（与组键同名，唯快照按惯例加前缀）
    static let snapshotAccount = "widget.snapshot.v1"
    static let credsAccount = "shared.creds.v1"
    static let buttonsAccount = "widgetButtons.v1"
    static let dataAccount = "widgetData.v1"
    static let notifyAccount = "notify.enabled.v1"
    static let busyAccount = "widgetBusy.v2"
    static let lastActionAccount = "widgetLastAction.v1"
    /// 组件透明车图的 PNG 副本（共享容器不可用时的兜底）。
    static let transparentCarImageAccount = "widget.carImage.transparent.v2"

    static func save(_ string: String, account: String) {
        guard let data = string.data(using: .utf8) else { return }
        saveData(data, account: account)
    }

    static func load(account: String) -> String? {
        loadData(account: account).map { String(decoding: $0, as: UTF8.self) }
    }

    static func saveData(_ data: Data, account: String) {
        // 注意：query 里刻意不放 kSecAttrAccessGroup——指定了就绑死
        // 某个具名组，自签证书下同样会不通；默认组才是跨签名可行的路
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(attrs) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func loadData(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return data
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
