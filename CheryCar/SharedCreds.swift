import Foundation

/// 凭据镜像（v97）：控制中心按钮与桌面小组件的交互按钮跑在扩展进程里，
/// 读不到主 App 的钥匙串（会话在 Keychain、预存 PIN 在 PinVault）。
/// 把发命令所需的会话字段与预存 PIN 同步一份到 App Group 的 UserDefaults
/// （group.8c6ed0795f944b89.5，键 shared.creds.v1），扩展凭镜像自己走
/// ASD 链 + cloudrive 发命令（信封签名经授权服务换取，v155），全程不打开 App（Lu 定：点按钮不能跳 App）。
///
/// 主存储仍是钥匙串，镜像只是副本，同步点：
/// - 登录成功保存会话 → CheryAPI.saveSession 内顺手 syncSession
/// - 预存 / 清除 PIN → PinVault.save / delete 内顺手 syncPin
/// - 退出登录 → CheryAPI.clearSession 内 clearAll（整个镜像清空）
/// - v97 之前就已登录的用户 → AppStore.init 回填一次（会话 + 预存 PIN）
/// 扩展侧只读（CheryCarWidgets/ControlClient.swift 的 WidgetCarClient.loadCreds），
/// 字段名两边必须一致：SDK 令牌 / ASD 用户标识 / 车控用户标识 / 车辆标识 / PIN / 手机号
/// （phone v155 追加：扩展发 cloudrive 前要拿它去授权服务换签名）。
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
        d[K.sdkToken] = sess.sdkToken
        d[K.asdId] = sess.asdId
        d[K.dtspId] = sess.dtspId
        d[K.vin] = sess.vin
        d[K.phone] = sess.phone
        write(d)
    }

    /// 同步预存 PIN（nil / 空 = 清除 PIN 字段，保留会话字段）
    static func syncPin(_ pin: String?) {
        var d = read()
        if let pin, !pin.isEmpty {
            d[K.pin] = pin
        } else {
            d.removeValue(forKey: K.pin)
        }
        write(d)
    }

    /// 清空整个镜像（退出登录时调用，绝不留残凭据给扩展）
    static func clearAll() {
        defaults()?.removeObject(forKey: key)
    }
}
