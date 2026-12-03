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
/// ControlPasswordRepository 的移植）：三件套接口都在 ASD
/// （/asd/v1/password/*），请求体按他的字节码形状：
/// - check：{tid, channelCode, platform} → {status, count}
/// - getPublicKey：{tid, channelCode, platform} → {publicKey,
///   expiresIn}；公钥须含 "BEGIN PUBLIC KEY" 且长度 ≥ 300 才
///   采信，缓存 TTL = expiresIn（秒）×1000，缺失用默认；
///   取不到/不合格 → 按 platform 选内置兜底 PEM
/// - valid：{tid, channelCode, password(RSA 密文), type: 0,
///   platform} → Ticket{jtwToken, expiresIn}
/// PIN 格式：**恰好 6 位数字**（他的 isPinFormat；错误文案
/// 「车控密码必须是 6 位数字」）——取代我方旧 4–8 位口径。
/// 加密：RSA/ECB/PKCS1Padding 对 PIN 原文（抓包实证口径不变）。
enum PCControlPassword {
    static let defaultKeyTTLMs: Int64 = 600_000
    static let defaultExpiresMs: Int64 = 600_000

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
    static func check(_ creds: StoredCredentials) async throws -> (valid: Bool, count: Int?) {
        let body = try await client(creds).object(PCK.passwordCheckPath) { _ in
            [(K.tid, creds.userId), (K.channelCode, K.chery), (K.platform, creds.platform)]
        }
        return (PCJson.stringify(body[K.status]) == "1",
                PCJson.intOf(body[PCK.countField]))
    }

    /// 领公钥：缓存 → 现领（校验形状）→ 兜底 PEM
    static func publicKey(_ creds: StoredCredentials) async -> String {
        if let cached = cachedKey(platform: creds.platform) { return cached }
        if let body = try? await client(creds).object("/asd/v1\(K.asdPublicKeyPath)") { _ in
            [(K.tid, creds.userId), (K.channelCode, K.chery), (K.platform, creds.platform)]
        } {
            let key = [body[K.publicKey], body[K.publickey], body[K.key]]
                .compactMap { $0 as? String }.first ?? ""
            if key.contains("BEGIN PUBLIC KEY"), key.count >= 300 {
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
             (K.password, encrypted), (PCK.type, 0), (K.platform, creds.platform)]
        }
        guard reply.code == "000000", let body = reply.bodyObject else {
            // 拒绝路径也带剩余次数（响应体里有 count 时拼进文案，
            // 与旧 ASD 口径一致：A00285 的 count 从 5 起递减）
            let count = reply.bodyObject.flatMap { PCJson.intOf($0[PCK.countField]) }
            var msg = reply.serverMessage.isEmpty
                ? "车控密码校验失败 code=\(reply.code)" : reply.serverMessage
            if let count, !msg.contains("还可尝试") {
                msg = "车控密码不正确，还可尝试 \(count) 次"
            }
            throw PCError(message: msg)
        }
        let token = PCJson.stringify(body[K.jtwToken])
        guard !token.isEmpty else {
            let count = PCJson.intOf(body[PCK.countField])
            throw PCError(message: count != nil
                ? "车控密码不正确，还可尝试 \(count!) 次"
                : "车控密码校验没返回令牌：\(PCJson.short(reply.bodyText, 200))")
        }
        let expiresMs = (PCJson.intOf(body[K.expiresIn]).map { Int64($0) }) ?? defaultExpiresMs
        return PCTicket(token: token,
                        expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + expiresMs)
    }
}
