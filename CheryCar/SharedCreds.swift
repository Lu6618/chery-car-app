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
/// v160：镜像同步双写一份到钥匙串（SharedKeychain，不指定访问组、
/// 默认组跨自签可通），扩展读时组优先、钥匙串兜底——自签用户的
/// 描述文件里没有这个 App Group，组通道整条不通，靠兜底拿凭据。
enum SharedCreds {
    static let groupID = "group.8c6ed0795f944b89.5"
    static let key = "shared.creds.v1"

    private static func defaults() -> UserDefaults? {
        UserDefaults(suiteName: groupID)
    }

    private static func read() -> [String: Any] {
        if let data = defaults()?.data(forKey: key),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return obj
        }
        // v160 兜底：组读不到时从钥匙串副本续上——自签设备组一直
        // 不通，只读组会让 syncPin 读到空字典、写回时把会话字段冲掉
        if let json = SharedKeychain.load(account: SharedKeychain.credsAccount),
           let data = json.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return obj
        }
        return [:]
    }

    private static func write(_ dict: [String: Any]) {
        if dict.isEmpty {
            defaults()?.removeObject(forKey: key)
            // v160：兜底副本同步清，不留残凭据
            SharedKeychain.delete(account: SharedKeychain.credsAccount)
            return
        }
        if let data = try? JSONSerialization.data(withJSONObject: dict) {
            defaults()?.set(data, forKey: key)
            // v160 双写：镜像 JSON 同步进钥匙串兜底（组不通时扩展
            // 靠这份拿凭据，读侧组优先，见 ControlClient.loadCreds）
            SharedKeychain.save(String(decoding: data, as: UTF8.self),
                                account: SharedKeychain.credsAccount)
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
        // v161：通道与 platform 一并镜像——扩展侧据 channel
        // 分发 A 线 / NTSP（v165 起 ASC 在扩展侧走 NTSP）、
        // 据 platform 组车控密码校验的 platform 参数
        d[K.channel] = sess.channel.rawValue
        d[K.platform] = sess.platform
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

    /// 同步验证方式（v210 三模式）：扩展侧 authorize 据此分流——
    /// "manual"（密码验证）时后台不许静默用镜像 PIN、改走诚实
    /// 失败；其余方式（含字段缺失的旧镜像）维持静默验证原样。
    /// 键名 "verifyMode" 与 ControlClient.loadCreds 对齐（非敏感
    /// 字段，不走 K 混淆键）；同步点在设置页（迁移回填 + 每次
    /// 切换），与 PIN 镜像同为读-改-写、保留其余字段
    static func syncVerifyMode(_ mode: String) {
        var d = read()
        d["verifyMode"] = mode
        write(d)
    }

    /// 清空整个镜像（退出登录时调用，绝不留残凭据给扩展；
    /// v160：组与钥匙串兜底两边都清）
    static func clearAll() {
        defaults()?.removeObject(forKey: key)
        SharedKeychain.delete(account: SharedKeychain.credsAccount)
    }
}
