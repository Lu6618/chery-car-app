import Foundation

/// 凭据镜像（v97）：控制中心按钮与桌面小组件的交互按钮跑在扩展进程里，
/// 读不到主 App 的钥匙串（会话在 Keychain、预存 PIN 在 PinVault）。
/// 把发命令所需的会话字段与预存 PIN 同步一份到 App Group 的 UserDefaults
/// （group.8c6ed0795f944b89.5，键 shared.creds.v1），扩展凭镜像自己走
/// ASD 链 + cloudrive 签名发命令，全程不打开 App（Lu 定：点按钮不能跳 App）。
///
/// 主存储仍是钥匙串，镜像只是副本，同步点：
/// - 登录成功保存会话 → CheryAPI.saveSession 内顺手 syncSession
/// - 预存 / 清除 PIN → PinVault.save / delete 内顺手 syncPin
/// - 退出登录 → CheryAPI.clearSession 内 clearAll（整个镜像清空）
/// - v97 之前就已登录的用户 → AppStore.init 回填一次（会话 + 预存 PIN）
/// 扩展侧只读（CheryCarWidgets/ControlClient.swift 的 WidgetCarClient.loadCreds），
/// 字段名两边必须一致：sdkToken / asdId / dtspId / vin / pin。
enum SharedCreds {
    static let groupID = "group.8c6ed0795f944b89.5"
    static let key = "shared.creds.v1"

    private static func defaults() -> UserDefaults? {
        UserDefaults(suiteName: groupID)
    }

    private static func read() -> [String: Any] {
        guard let data = defaults()?.data(forKey: key),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [:] }
        return obj
    }

    private static func write(_ dict: [String: Any]) {
        guard let defaults = defaults() else { return }
        if dict.isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        if let data = try? JSONSerialization.data(withJSONObject: dict) {
            defaults.set(data, forKey: key)
        }
    }

    /// 同步会话字段（保留已镜像的 PIN）
    static func syncSession(_ sess: Session) {
        var d = read()
        d["sdkToken"] = sess.sdkToken
        d["asdId"] = sess.asdId
        d["dtspId"] = sess.dtspId
        d["vin"] = sess.vin
        write(d)
    }

    /// 同步预存 PIN（nil / 空 = 清除 PIN 字段，保留会话字段）
    static func syncPin(_ pin: String?) {
        var d = read()
        if let pin, !pin.isEmpty {
            d["pin"] = pin
        } else {
            d.removeValue(forKey: "pin")
        }
        write(d)
    }

    /// 清空整个镜像（退出登录时调用，绝不留残凭据给扩展）
    static func clearAll() {
        defaults()?.removeObject(forKey: key)
    }
}
