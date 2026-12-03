import Foundation
import CommonCrypto

/// TSP 令牌交换结果（v189，hajirui TspData 口径）：ids 容忍
/// 字符串/数字两种形态
struct PCTspData {
    let userId: String
    let sdkToken: String
    let sdkTokenExpireMs: Int64
    let dtspUserId: String
    let stspUserId: String
}

/// UAA 会话层（v189，hajirui auth 链的移植）：短信登录 /
/// 密码登录二档 → getTspSdkToken → 车辆列表 → 组装凭据；
/// 续期 = refresh-token → 重跑 getTspSdkToken → 合并落盘
/// （他的 renewThenDerive）。会话检查时主动续期（SessionCache
/// 口径），取代 v183 的被动 999 接力
enum PCAuth {
    private static let uaaHeaders = ["Content-Type": "application/json",
                                     "accept-language": "zh-CN,zh"]

    // MARK: - 短信登录

    /// 发码（v194）：服务端已收紧为滑块硬门——无有效票据回
    /// status 400 / error slide.verify.failed。body 按官方抓包
    /// 形状：{mobile, template: register_verification_code,
    /// slideVerifyParam{platform:4, ticket, randstr, appkey,
    /// scene}, version}；票据由登录页 WKWebView 拉起腾讯云
    /// 验证码现拿现用（一次性），本函数只负责组装与发送
    static func sendSms(phone: String, ticket: String, randstr: String) async throws -> String {
        let slide = PCJson.orderedObject([(K.platform, 4),
                                          (K.ticket, ticket),
                                          (K.randstr, randstr),
                                          (K.appkey, K.slideAppkey),
                                          (K.scene, K.slideScene)])
        let r = try await PCHttp.request("\(PCK.uaa)\(K.smsPath)", method: "POST",
                                         headers: uaaHeaders,
                                         body: PCJson.ordered([(K.mobile, phone),
                                                               (K.template, K.smsTemplate),
                                                               (K.slideVerifyParam, slide),
                                                               (K.versionKey, appVersion)]))
        if let json = r.json, is200(json[K.status]) { return "验证码已发送" }
        throw PCError(message: serverMessage(r.json, fallback: "发送验证码失败"))
    }

    /// 登录 body 按官方抓包补全（v194）：{mobile,
    /// verificationCode, source:20, deviceModel:"iPhone",
    /// deviceType:"ios", deviceId:<32 位大写 hex>}——deviceId
    /// 由本机 identifierForVendor UUID 去横线大写派生（形状
    /// 与官方 App 的设备标识逐字同构），调用方传入原始 UUID
    static func loginWithSms(phone: String, code: String, deviceId: String) async throws -> StoredCredentials {
        let loginDeviceId = deviceId.replacingOccurrences(of: "-", with: "").uppercased()
        let r = try await PCHttp.request("\(PCK.uaa)\(K.loginPath)", method: "POST",
                                         headers: uaaHeaders,
                                         body: PCJson.ordered([(K.mobile, phone),
                                                               (K.verificationCode, code),
                                                               (K.source, 20),
                                                               (K.deviceModel, K.iphoneValue),
                                                               (K.deviceType, K.iosValue),
                                                               (K.deviceId, loginDeviceId)]))
        guard let json = r.json, is200(json[K.status]),
              let data = json[K.dataKey] as? [String: Any],
              !PCJson.stringify(data[K.accessToken]).isEmpty else {
            throw PCError(message: serverMessage(r.json, fallback: "登录失败"))
        }
        return try await bootstrap(phone: phone,
                                   accessToken: PCJson.stringify(data[K.accessToken]),
                                   refreshToken: PCJson.stringify(data[K.refreshToken]),
                                   accessTokenExpireMs: expireMs(from: data))
    }

    // MARK: - 密码登录（他的 §5.3 第二档）

    /// 密码登录：POST common/secret {algorithm:"aes", username}
    /// → {random, iv} → AES/CBC/PKCS5 加密密码 → POST
    /// mobile/token/secret/app {username, password, client_id:
    /// "bigapp"}。失败文案按他的口径：「获取登录密钥失败」/
    /// 「登录密钥格式异常：…」/「密码登录失败」
    static func loginWithPassword(phone: String, password: String) async throws -> StoredCredentials {
        let sr = try await PCHttp.request("\(PCK.uaa)\(PCK.passwordSecretPath)", method: "POST",
                                          headers: uaaHeaders,
                                          body: PCJson.ordered([(PCK.algorithm, PCK.aesAlg),
                                                                (PCK.username, phone)]))
        guard let sjson = sr.json, is200(sjson[K.status]) else {
            throw PCError(message: serverMessage(sr.json, fallback: "获取登录密钥失败"))
        }
        // 密钥材料读取（v194 按 1.0.4 字节码）：先 data.random /
        // data.iv，任一为空回落信封层同名字段（他的
        // SecretEnvelope 双层建模）
        let sdata = sjson[K.dataKey] as? [String: Any]
        var random = PCJson.stringify(sdata?[PCK.randomField])
        var iv = PCJson.stringify(sdata?[PCK.ivField])
        if random.isEmpty { random = PCJson.stringify(sjson[PCK.randomField]) }
        if iv.isEmpty { iv = PCJson.stringify(sjson[PCK.ivField]) }
        guard let cipher = PasswordCrypto.encrypt(password: password, random: random, iv: iv) else {
            throw PCError(message: "登录密钥格式异常：\(PasswordCrypto.failureReason(random: random, iv: iv))")
        }
        let r = try await PCHttp.request("\(PCK.uaa)\(PCK.passwordLoginPath)", method: "POST",
                                         headers: uaaHeaders,
                                         body: PCJson.ordered([(PCK.username, phone),
                                                               (K.password, cipher),
                                                               (PCK.clientIdField, PCK.bigapp)]))
        guard let json = r.json, is200(json[K.status]),
              let data = json[K.dataKey] as? [String: Any],
              !PCJson.stringify(data[K.accessToken]).isEmpty else {
            let msg = PCJson.stringify(r.json?[K.message] ?? nil)
            throw PCError(message: msg.isEmpty ? "密码登录失败" : msg)
        }
        return try await bootstrap(phone: phone,
                                   accessToken: PCJson.stringify(data[K.accessToken]),
                                   refreshToken: PCJson.stringify(data[K.refreshToken]),
                                   accessTokenExpireMs: expireMs(from: data))
    }

    // MARK: - 组装

    /// 登录后组装：换 SDK 令牌 → 拉车辆列表 → 选默认车 →
    /// 落盘；Lion 车再补车库合并 + uaas 核验（失败不阻塞）
    static func bootstrap(phone: String, accessToken: String, refreshToken: String,
                          accessTokenExpireMs: Int64) async throws -> StoredCredentials {
        let tsp = try await fetchTsp(accessToken: accessToken)
        let vehicles = try await fetchVehicles(accessToken: accessToken)
        guard let chosen = vehicles.first(where: { $0.isDefault }) ?? vehicles.first else {
            throw PCError(message: "车辆列表里没拿到 VIN")
        }
        var creds = StoredCredentials()
        creds.phone = phone
        creds.accessToken = accessToken
        creds.refreshToken = refreshToken
        creds.accessTokenExpire = accessTokenExpireMs
        creds.sdkToken = tsp.sdkToken
        creds.sdkTokenExpire = tsp.sdkTokenExpireMs
        creds.userId = tsp.userId
        creds.dtspUserId = tsp.dtspUserId
        creds.stspUserId = tsp.stspUserId
        creds.vin = chosen.vin
        creds.platform = chosen.platform
        creds.vehicles = vehicles
        creds.vehiclesFetchedAt = Int64(Date().timeIntervalSince1970 * 1000)
        if creds.dtspUserId.isEmpty {
            throw PCError(message: "SDK 令牌响应缺车控用户标识")
        }
        PCSessionStore.save(creds)
        if creds.channel == .lion {
            let client = PCLionClient(session: PCLionSession(creds: creds))
            await client.verifyToken()
            creds = await enrichFromGarage(creds, client: client)
        }
        return creds
    }

    /// Lion 车库合并：vehicleList 按 VIN 把 vehicleId /
    /// standardName / licensenum / platform 合并进简表
    static func enrichFromGarage(_ creds: StoredCredentials,
                                 client: PCLionClient) async -> StoredCredentials {
        guard let body = try? await client.vehicleList() else { return creds }
        let list = (body[K.dataList] as? [[String: Any]])
            ?? (body[K.dataKey] as? [[String: Any]]) ?? []
        guard let mine = list.first(where: { PCJson.stringify($0[K.vin]) == creds.vin }) else {
            return creds
        }
        var out = creds
        for i in out.vehicles.indices where out.vehicles[i].vin == creds.vin {
            let vid = PCJson.stringify(mine[PCK.vehicleId])
            if !vid.isEmpty { out.vehicles[i].vehicleId = vid }
            let sn = PCJson.stringify(mine[K.standardName])
            if !sn.isEmpty { out.vehicles[i].standardName = sn }
            let plate = PCJson.stringify(mine[K.licensenum])
            if !plate.isEmpty { out.vehicles[i].licensenum = plate }
            if let p = PCJson.intOf(mine[K.platform]) { out.vehicles[i].platform = p }
        }
        if let p = PCJson.intOf(mine[K.platform]) { out.platform = p }
        PCSessionStore.save(out)
        return out
    }

    // MARK: - 令牌交换与车辆列表

    static func fetchTsp(accessToken: String) async throws -> PCTspData {
        let r = try await PCHttp.request(
            "\(PCK.consumer)\(K.tspPath)\(accessToken.urlEncoded)",
            method: "POST",
            headers: ["Content-Type": "application/json; charset=UTF-8",
                      "User-Agent": "Dart/3.10 (dart:io)"],
            body: Data("{}".utf8))
        guard let json = r.json, is200(json[K.status]),
              let td = json[K.dataKey] as? [String: Any],
              !PCJson.stringify(td[K.sdkTokenField]).isEmpty else {
            throw PCError(message: "SDK 令牌获取失败 HTTP \(r.status): \(PCJson.short(r.text))")
        }
        return PCTspData(
            userId: PCJson.stringify(td[K.userId]),
            sdkToken: PCJson.stringify(td[K.sdkTokenField]),
            sdkTokenExpireMs: PCSessionStore.parseEpochMs(PCJson.stringify(td[K.sdkTokenExpire])),
            dtspUserId: PCJson.stringify(td[K.dtspUserId]),
            stspUserId: PCJson.stringify(td[PCK.stspUserId]))
    }

    static func fetchVehicles(accessToken: String) async throws -> [StoredVehicle] {
        let r = try await PCHttp.request(
            "\(PCK.consumer)\(K.carListPath)\(accessToken.urlEncoded)\(K.terminalSuffix)",
            method: "GET", headers: ["User-Agent": "Dart/3.10 (dart:io)"])
        guard let json = r.json, let arr = json[K.dataKey] as? [[String: Any]] else {
            throw PCError(message: "车辆列表获取失败 HTTP \(r.status): \(PCJson.short(r.text))")
        }
        return arr.compactMap { parseVehicle($0) }
    }

    /// 车辆列表项 → 简表（字段集 = 他的 VehicleBrief；platform
    /// 数字/字符串都认——v168 教训：字符串型 platform 误判
    /// 通道会在 A 线吃 620）
    static func parseVehicle(_ v: [String: Any]) -> StoredVehicle? {
        var out = StoredVehicle()
        out.vin = PCJson.stringify(v[K.vin])
        guard !out.vin.isEmpty else { return nil }
        out.sn = PCJson.stringify(v[PCK.sn])
        out.iccid = PCJson.stringify(v[PCK.iccid])
        out.standardName = PCJson.stringify(v[K.standardName])
        out.vehicleName = PCJson.stringify(v[K.vehicleName])
        out.isDefault = (PCJson.intOf(v[K.isDefault]) ?? 0) == 1
        out.vehicleId = PCJson.stringify(v[PCK.vehicleId])
        out.licensenum = PCJson.stringify(v[K.licensenum])
        if let p = PCJson.intOf(v[K.platform]) { out.platform = p }
        out.vehicleCode = PCJson.stringify(v[PCK.vehicleCode])
        out.powerType = PCJson.intOf(v[PCK.powerType])
        out.airType = PCJson.stringify(v[K.airType])
        out.sunroofType = PCJson.stringify(v[K.sunroofType])
        out.autMethod = PCJson.stringify(v[PCK.autMethod])
        out.tempMin = PCJson.number(v[PCK.tempMin])
        out.tempMax = PCJson.number(v[PCK.tempMax])
        out.tempStep = PCJson.number(v[PCK.tempStep])
        out.imageUrl = PCJson.stringify(v[PCK.imageUrl])
        out.modelLine = composeModelLine(vehicleName: out.vehicleName,
                                         standardName: out.standardName)
        return out
    }

    /// 车型行拼装（v171 口径平移，展示组装非协议）：平台不
    /// 下发结构化年款/排量，全在 vehicleName 串里——下划线式
    /// 与横杠式两格式按段清洗后拼「2023 款 风云A9L 1.5 尊贵型」
    static func composeModelLine(vehicleName: String, standardName: String) -> String {
        let series = standardName.trimmingCharacters(in: .whitespaces)
        guard !vehicleName.isEmpty else { return series }
        let segs = vehicleName.contains("_")
            ? vehicleName.split(separator: "_").map(String.init)
            : vehicleName.split(separator: "-").map(String.init)
        var year = ""
        var kept: [String] = []
        for (i, raw) in segs.enumerated() {
            let s = raw.trimmingCharacters(in: .whitespaces)
            if s.isEmpty { continue }
            if s.hasSuffix("车型年"), s.count == 7, s.prefix(4).allSatisfy({ $0.isNumber }) {
                year = String(s.prefix(4)); continue
            }
            if i == 0, s.range(of: #"^[A-Za-z0-9 ]+$"#, options: .regularExpression) != nil { continue }
            if s == "普通" || s == "中国" { continue }
            if s.contains("动力") || s.contains("变速箱") { continue }
            if s.count >= 5,
               s.range(of: #"^[A-Za-z0-9]+$"#, options: .regularExpression) != nil,
               s.range(of: #"[0-9]"#, options: .regularExpression) != nil { continue }
            kept.append(s)
        }
        var line = year.isEmpty ? "" : "\(year) 款 "
        line += series
        if !kept.isEmpty {
            line += (line.isEmpty ? "" : " ") + kept.joined(separator: " ")
        }
        return line.isEmpty ? series : line
    }

    // MARK: - 续期（renewThenDerive）

    private static let expiredHints = [
        "invalid_grant", "invalid_token", "refresh_token_expired", "refresh_token_invalid",
        "访问令牌查询失败", "刷新令牌已失效", "刷新令牌已过期", "刷新令牌不存在",
    ]

    /// 主动续期：refresh-token 换新 accessToken（响应带新
    /// refreshToken 则轮换、不带沿用）→ 重跑 getTspSdkToken
    /// → 合并落盘。命中 EXPIRED_HINTS / HTTP 401 →
    /// PCSessionExpired；其余失败返回 nil（软失败，上层按
    /// 原会话继续、真失效时由请求层报错回登录）
    static func renewThenDerive(_ creds: StoredCredentials) async throws -> StoredCredentials? {
        guard !creds.refreshToken.isEmpty else { return nil }
        let r = try await PCHttp.request("\(PCK.uaa)\(PCK.refreshPath)", method: "POST",
                                         headers: uaaHeaders,
                                         body: PCJson.ordered([(PCK.grantType, PCK.grantTypeValue),
                                                               (K.refreshToken, creds.refreshToken)]))
        let lowered = r.text.lowercased()
        if r.status == 401 || expiredHints.contains(where: { lowered.contains($0) }) {
            throw PCSessionExpired(message: "登录已过期，请重新登录")
        }
        guard let json = r.json, is200(json[K.status]) else { return nil }
        let data = (json[K.dataKey] as? [String: Any]) ?? json
        let newAccess = PCJson.stringify(data[K.accessToken])
        guard !newAccess.isEmpty,
              let tsp = try? await fetchTsp(accessToken: newAccess) else { return nil }
        var out = creds
        out.accessToken = newAccess
        let rotated = PCJson.stringify(data[K.refreshToken])
        if !rotated.isEmpty { out.refreshToken = rotated }
        let expire = expireMs(from: data)
        if expire > 0 { out.accessTokenExpire = expire }
        out.sdkToken = tsp.sdkToken
        if tsp.sdkTokenExpireMs > 0 { out.sdkTokenExpire = tsp.sdkTokenExpireMs }
        if !tsp.userId.isEmpty { out.userId = tsp.userId }
        if !tsp.dtspUserId.isEmpty { out.dtspUserId = tsp.dtspUserId }
        if !tsp.stspUserId.isEmpty { out.stspUserId = tsp.stspUserId }
        PCSessionStore.save(out)
        return out
    }

    /// 会话检查点的主动续期（他的 SessionCache 口径）：凭据
    /// 已知到期已过才续；续期软失败时返回原凭据继续（请求层
    /// 会兜底报错）；硬失效（SessionExpired）向上抛
    static func ensureFresh(_ creds: StoredCredentials) async throws -> StoredCredentials {
        guard creds.needsRenewal else { return creds }
        if let renewed = try await renewThenDerive(creds) { return renewed }
        return creds
    }

    // MARK: - 工具

    static func is200(_ v: Any?) -> Bool {
        if let n = v as? NSNumber { return n.intValue == 200 }
        if let s = v as? String { return s == "200" }
        return false
    }

    /// 服务端拒绝的人话出口（v194）：error 码 slide.verify.failed
    /// 映射「滑块验证失败，请重试」；其余取服务端 message 原文；
    /// 无 message 才用调用方兜底——不把原始 JSON 甩给用户
    static func serverMessage(_ json: [String: Any]?, fallback: String) -> String {
        guard let json else { return fallback }
        if PCJson.stringify(json[K.error]) == K.slideVerifyFailed {
            return "滑块验证失败，请重试"
        }
        let msg = PCJson.stringify(json[K.message])
        return msg.isEmpty ? fallback : msg
    }

    /// 发码 body 的 version 字段（抓包形状：官方填其自身版号，
    /// 我方填我方营销版号）
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    /// 登录/续期响应里的到期时刻：expireIn/expiresIn（秒）
    /// 或 accessTokenExpire（毫秒）任一命中
    private static func expireMs(from data: [String: Any]) -> Int64 {
        if let sec = PCJson.intOf(data[K.expiresIn]) ?? PCJson.intOf(data["expireIn"]) {
            return Int64(Date().timeIntervalSince1970 * 1000) + Int64(sec) * 1000
        }
        if let ms = PCJson.intOf(data["accessTokenExpire"]), ms > 0 { return Int64(ms) }
        return 0
    }
}

/// 密码登录的 AES/CBC/PKCS5 加密（v194 按 1.0.4 字节码
/// 逐指令定版，取代 v189 的未确证移植）：
/// key = random 字符串的 UTF-8 原文字节（须 16/24/32 B，
/// 服务端下发 16 字符 → AES-128）、IV = iv 字符串的 UTF-8
/// 原文字节（须 16 B）；明文 = password + "|" + random
/// （"|" 在明文内、不是段分隔）；AES/CBC/PKCS5（=PKCS7）
/// 加密后输出单段标准 Base64。
/// v189 的爆点：旧实现把 random/iv 先做 Base64 解码——16
/// 字符的 Base64 字母表串解出 12 字节被长度校验拒，正确
/// 协商材料被误判「格式异常」；且明文漏了 "|" + random 段
enum PasswordCrypto {
    static func encrypt(password: String, random: String, iv: String) -> String? {
        let key = Data(random.utf8)
        let ivData = Data(iv.utf8)
        guard [16, 24, 32].contains(key.count), ivData.count == 16 else { return nil }
        let src = Data("\(password)|\(random)".utf8)
        var out = Data(count: src.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var outLen = 0
        let status = key.withUnsafeBytes { keyPtr in
            ivData.withUnsafeBytes { ivPtr in
                src.withUnsafeBytes { srcPtr in
                    out.withUnsafeMutableBytes { outPtr in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                                srcPtr.baseAddress, src.count,
                                outPtr.baseAddress, outCapacity, &outLen)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.removeSubrange(outLen..<out.count)
        return out.base64EncodedString()
    }

    /// 校验失败原因（他的 IllegalArgumentException 原文口径，
    /// 字节数为 UTF-8 字节数）
    static func failureReason(random: String, iv: String) -> String {
        let keyCount = Data(random.utf8).count
        if ![16, 24, 32].contains(keyCount) {
            return "random 必须是 16/24/32 字节，实际 \(keyCount)"
        }
        let ivCount = Data(iv.utf8).count
        return "iv 必须是 16 字节，实际 \(ivCount)"
    }
}

private extension String {
    /// 对应 TS encodeURIComponent
    var urlEncoded: String {
        addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? self
    }
}
