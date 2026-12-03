import Foundation

/// 车控票据（v189）：PIN 校验通过换得的 jtwToken + 到期时刻
/// （毫秒 epoch）。Lion 请求带它作 x-Rc-Pwd 头
struct PCTicket {
    let token: String
    let expiresAtMs: Int64

    var isValid: Bool {
        !token.isEmpty && Int64(Date().timeIntervalSince1970 * 1000) < expiresAtMs
    }
}

/// 车控密码链（v189，hajirui protocol/lion/ControlPassword +
/// ControlPasswordRepository 的移植；v192 按抓包修正）：
/// 三件套接口都在 ASD（/asd/v1/password/*）。请求体字段以
/// 抓包为准（官方 App 实测形状，我方旧链真机实证过）：
/// - check：{tid, channelCode, platform, vin} → {status, count}
/// - getPublicKey：{channelCode} → {publicKey, expiresIn}；
///   下发的 publicKey 是裸 Base64 DER（无 PEM 头）。采信
///   谓词按他的字节码原文：含 "BEGIN PUBLIC KEY" **或**
///   长度 > 300 即采信（v189 误植为「且」——裸 Base64 永远
///   过不了关、恒走兜底 PEM，而兜底 PEM 与服务端现行下发
///   不一致，正确密码被误判为错，v192 根因）；缓存 TTL =
///   expiresIn（秒）×1000，缺失用默认 3600000；取不到/
///   不合格 → 按 platform 选内置兜底 PEM
/// - valid：{tid, channelCode, password(RSA 密文), type: 0,
///   platform, vin} → Ticket{jtwToken, expiresIn}
/// PIN 格式：**恰好 6 位数字**（他的 isPinFormat；错误文案
/// 「车控密码必须是 6 位数字」）——取代我方旧 4–8 位口径。
/// 加密：RSA/ECB/PKCS1Padding 对 PIN 原文（抓包实证口径不变）。
enum PCControlPassword {
    static let defaultKeyTTLMs: Int64 = 3_600_000
    static let defaultExpiresMs: Int64 = 600_000
    /// 密码错误码（他的 CODE_PIN_ERROR；旧链抓包实证 A00285
    /// = 密码错，body.count 为剩余次数、从 5 起递减）
    static let pinErrorCode = "A00285"

    /// platform==1（Vck）兜底 PEM
    static let pemVck = """
        -----BEGIN PUBLIC KEY-----
        MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAgV0YPZi09s+OF6gmR5vm
        jCDI4lHwJt2x50Q22lemsiSiIpi0MroItSTBvDQijB0e6Tm1hR2mL5rMQVhBi7cM
        TehCegmONe+n09MBI2StQ1O9NObNIyDNzGm6ipTaqzTKmbyKAYKG6PLW8i6NLUSA
        7xH+7EJQMracpNICz4VsJ5QrDpXED3qzbLthRnZz2fxp+RI7UqVyipIkf4EE/XZI
        2UlKxwzcxVUpxNasvsl/H3N5XCg6Gys28KKfwxoeqRhpWJ3kZJqnqxG0AfUYeSmZ
        wSuyyfDGcOBhz0G1pZP8lVSyiDhSe7ICcFokA5shplJWUiL+Yj9wJFCRs2Imw6OI
        9wIDAQAB
        -----END PUBLIC KEY-----
        """

    /// platform!=1（Lion 等）兜底 PEM
    static let pemLion = """
        -----BEGIN PUBLIC KEY-----
        MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAzznbIroMgq4yJQjv2Nqi
        xQr0JJdWomJCUKYpe1x+AQPeH82z/7NSHqVQxtSuL/2mV9tKc/VYO6tbL0rlCFVI
        6mT43bPuF/hAWgQD1nhpsF3t9qWydO/DWQDBxo8tO+D4yYyIiarbMXhYczL0jTMR
        5srv/Nn/unr78uE4V4/S2OyELiofrNoO2VsNSJC3sO0xTRcZXG0vPoE7MT07Wq2o
        R+raVVSbfJHkQhZdM1i826Oe70WuqIrgMZnM+IkOy94kYL34c7/DRm7zmPfJxQ/z
        txT0MyvXfu7mNYbqb2dZIH0ChPVYNSgV732lZx6PugX0gkJqhY7pjjCYGExdfIcW
        kwIDAQAB
        -----END PUBLIC KEY-----
        """

    static func fallbackPem(platform: Int) -> String {
        platform == 1 ? pemVck : pemLion
    }

    /// PIN 格式：恰好 6 位数字
    static func isPinFormat(_ pin: String) -> Bool {
        pin.count == 6 && pin.allSatisfy { $0.isNumber }
    }

    // MARK: - 公钥缓存（按 platform，进程内）

    private static var keyCache: [Int: (key: String, expiresAtMs: Int64)] = [:]
    private static let cacheLock = NSLock()

    static func cachedKey(platform: Int) -> String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let entry = keyCache[platform],
              Int64(Date().timeIntervalSince1970 * 1000) < entry.expiresAtMs else { return nil }
        return entry.key
    }

    static func storeKey(_ key: String, platform: Int, ttlMs: Int64) {
        cacheLock.lock()
        keyCache[platform] = (key, Int64(Date().timeIntervalSince1970 * 1000) + ttlMs)
        cacheLock.unlock()
    }

    // MARK: - 三件套（经 LionClient 的签名通道发 ASD 主机）

    private static func client(_ creds: StoredCredentials) -> PCLionClient {
        PCLionClient(session: PCLionSession(creds: creds))
    }

    /// 密码状态查询：(是否已设置且有效 status=="1", 剩余次数)
    /// 体带 vin（抓包形状：官方 App check/valid 均带 vin）
    static func check(_ creds: StoredCredentials) async throws -> (valid: Bool, count: Int?) {
        let body = try await client(creds).object(PCK.passwordCheckPath) { _ in
            [(K.tid, creds.userId), (K.channelCode, K.chery),
             (K.platform, creds.platform), (K.vin, creds.vin)]
        }
        return (PCJson.stringify(body[K.status]) == "1",
                PCJson.intOf(body[PCK.countField]))
    }

    /// 领公钥：缓存 → 现领（校验形状）→ 兜底 PEM。请求体只
    /// 带 channelCode（抓包形状，官方 App 实测）；采信谓词
    /// 按他的字节码原文是「或」：含 PEM 头 **或** 长度 > 300
    /// ——下发的裸 Base64 DER（392 字符、无头）靠长度过关
    static func publicKey(_ creds: StoredCredentials) async -> String {
        if let cached = cachedKey(platform: creds.platform) { return cached }
        if let body = try? await client(creds).object("/asd/v1\(K.asdPublicKeyPath)") { _ in
            [(K.channelCode, K.chery)]
        } {
            let key = [body[K.publicKey], body[K.publickey], body[K.key]]
                .compactMap { $0 as? String }.first ?? ""
            if key.contains("BEGIN PUBLIC KEY") || key.count > 300 {
                let ttl = (PCJson.intOf(body[K.expiresIn]).map { Int64($0) * 1000 }) ?? defaultKeyTTLMs
                storeKey(key, platform: creds.platform, ttlMs: ttl)
                return key
            }
        }
        return fallbackPem(platform: creds.platform)
    }

    /// PIN 校验 → 票据。格式不对先本地拒（他的口径）；服务端
    /// 拒绝时抛带剩余次数的错误（count 在响应里时拼进文案，
    /// 供 UI 呈现，不盲重试）
    static func valid(_ creds: StoredCredentials, pin: String) async throws -> PCTicket {
        guard isPinFormat(pin) else {
            throw PCError(message: "车控密码必须是 6 位数字")
        }
        let key = await publicKey(creds)
        guard let encrypted = PCCrypto.rsaPkcs1EncryptBase64(publicKey: key, plaintext: pin) else {
            throw PCError(message: "PIN 加密失败")
        }
        let reply = try await client(creds).data("/asd/v1\(K.asdValidPath)") { _ in
            [(K.tid, creds.userId), (K.channelCode, K.chery),
             (K.password, encrypted), (PCK.type, 0), (K.platform, creds.platform),
             (K.vin, creds.vin)]
        }
        guard reply.code == "000000", let body = reply.bodyObject else {
            // 拒绝分流（v192）：只有密码错本码（A00285）或服务
            // 端文案明示密码问题才判 PCWrongPinError 并带剩余
            // 次数；其余失败（会话/解密/服务端异常）按原文抛
            // PCError，不冒充密码错——v189 时代任何带 count 的
            // 拒绝都被改写成「密码不正确」，会把链路故障伪装
            // 成用户输错
            let count = reply.bodyObject.flatMap { PCJson.intOf($0[PCK.countField]) }
            let serverMsg = reply.serverMessage
            if reply.code == pinErrorCode || serverMsg.contains("密码") {
                throw PCWrongPinError(
                    count: count,
                    message: serverMsg.isEmpty ? "车控密码不正确" : serverMsg)
            }
            throw PCError(message: serverMsg.isEmpty
                ? "车控密码校验失败 code=\(reply.code)" : serverMsg)
        }
        let token = PCJson.stringify(body[K.jtwToken])
        guard !token.isEmpty else {
            // code 是 000000 却没令牌：带 count 时按密码错处理
            // （旧 ASD 口径），否则原文呈现响应摘要
            if let count = PCJson.intOf(body[PCK.countField]) {
                throw PCWrongPinError(count: count, message: "车控密码不正确")
            }
            throw PCError(message: "车控密码校验没返回令牌：\(PCJson.short(reply.bodyText, 200))")
        }
        let expiresMs = (PCJson.intOf(body[K.expiresIn]).map { Int64($0) }) ?? defaultExpiresMs
        return PCTicket(token: token,
                        expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + expiresMs)
    }
}
