import Foundation

/// 凭据镜像 v2（v189，蓝图 §2/§5）：扩展进程（小组件 / 控制
/// 中心）读不到主 App 钥匙串，会话字段 + 预存 PIN 同步一份到
/// App Group 的 UserDefaults（group.8c6ed0795f944b89.5，键
/// shared.creds.v2），扩展凭镜像自己走同一份 Core 发命令，
/// 全程不打开 App（Lu 定：点按钮不能跳 App）。
/// v160 的双写口径保留：组 + 钥匙串兜底各一份，读时组优先——
/// 自签用户的描述文件里没有这个 App Group，组通道整条不通，
/// 靠钥匙串兜底拿凭据。字段形态 = 蓝图 §5 的新会话镜像形态。
struct PCSharedMirror: Codable, Equatable {
    var phone: String = ""
    var vin: String = ""
    var platform: Int = 1
    var provider: String = ""
    var sdkToken: String = ""
    var userId: String = ""
    var dtspUserId: String = ""
    var stspUserId: String = ""
    var zhiyunGlobalId: String = ""
    var zhiyunDeviceId: String = ""
    var qqDeviceId: String = ""
    /// 当前车空调/天窗类型（v190 补：Zhiyun Plan 在扩展侧拼
    /// 970 paras 时要读，旧镜像缺这两键时按空串解码兼容）
    var airType: String = ""
    var sunroofType: String = ""
    var pin: String? = nil
    /// 能力集（nil = 没拉到表，键整体缺失；扩展执行前据它做
    /// fail-closed 预检，读不到即按「未知 = 不支持」处理）
    var capabilities: [String]? = nil

    init() {}

    init(creds: StoredCredentials, pin: String?) {
        phone = creds.phone
        vin = creds.vin
        platform = creds.platform
        provider = creds.provider
        sdkToken = creds.sdkToken
        userId = creds.userId
        dtspUserId = creds.dtspUserId
        stspUserId = creds.stspUserId
        zhiyunGlobalId = creds.zhiyunGlobalId
        zhiyunDeviceId = creds.zhiyunDeviceId
        qqDeviceId = creds.qqDeviceId
        airType = creds.currentVehicle?.airType ?? ""
        sunroofType = creds.currentVehicle?.sunroofType ?? ""
        self.pin = pin
        capabilities = creds.capabilities
    }

    /// 还原成可供 Core 客户端使用的凭据：扩展侧只需要发命令
    /// 的字段（sdkToken / 双 userId / vin / platform）；会话
    /// 令牌类字段镜像不带，到期时刻全 0 = 不触发主动续期
    /// （续期归主 App；扩展侧票据失效会以失败原文反馈）
    func makeCreds() -> StoredCredentials {
        var c = StoredCredentials()
        c.phone = phone
        c.sdkToken = sdkToken
        c.userId = userId
        c.dtspUserId = dtspUserId
        c.stspUserId = stspUserId
        c.vin = vin
        c.platform = platform
        c.provider = provider
        c.zhiyunGlobalId = zhiyunGlobalId
        c.zhiyunDeviceId = zhiyunDeviceId
        c.qqDeviceId = qqDeviceId
        c.capabilities = capabilities
        var v = StoredVehicle()
        v.vin = vin
        v.platform = platform
        v.airType = airType
        v.sunroofType = sunroofType
        c.vehicles = [v]
        return c
    }
}

enum PCMirrorStore {
    static let groupID = "group.8c6ed0795f944b89.5"
    static let defaultsKey = "shared.creds.v2"
    static let keychainAccount = "shared.creds.v2"

    private static func defaults() -> UserDefaults? {
        UserDefaults(suiteName: groupID)
    }

    static func read() -> PCSharedMirror? {
        if let data = defaults()?.data(forKey: defaultsKey),
           let m = try? JSONDecoder().decode(PCSharedMirror.self, from: data) {
            return m
        }
        if let json = SharedKeychain.load(account: keychainAccount),
           let data = json.data(using: .utf8),
           let m = try? JSONDecoder().decode(PCSharedMirror.self, from: data) {
            return m
        }
        return nil
    }

    static func write(_ mirror: PCSharedMirror) {
        guard let data = try? JSONEncoder().encode(mirror) else { return }
        defaults()?.set(data, forKey: defaultsKey)
        SharedKeychain.save(String(decoding: data, as: UTF8.self),
                            account: keychainAccount)
    }

    /// 同步会话（保留已镜像的 PIN）
    static func sync(creds: StoredCredentials) {
        let pin = read()?.pin
        write(PCSharedMirror(creds: creds, pin: pin))
    }

    /// 同步预存 PIN（nil / 空 = 清除 PIN 字段，保留会话字段；
    /// 尚无镜像时无会话可依附，不单独落 PIN）
    static func syncPin(_ pin: String?) {
        guard var m = read() else { return }
        m.pin = (pin?.isEmpty == false) ? pin : nil
        write(m)
    }

    /// 清空整个镜像（退出登录，组与钥匙串兜底两边都清）
    static func clear() {
        defaults()?.removeObject(forKey: defaultsKey)
        SharedKeychain.delete(account: keychainAccount)
    }
}
