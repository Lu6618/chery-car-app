import Foundation
import CommonCrypto
import Security

/// STSP 线客户端（v248 全系扩展一期）——服务 platform=2 的车
/// （新一代混动 / 纯电平台）。协议移植自 chery-cloud-sdk
/// v0.15.2 的 Swift 端 STSP 适配层（2026-12-07 审计对照清单
/// §四采信；原生值体系与 NTSP 完全不同构，整套搬运、不逐条
/// 翻译 NTSP 编号）：
///
/// - 会话：复用主登录换得的 SDK 令牌 + stspUserId 走独立
///   SDKauth（sdkAuth 端点），响应体经服务端 RSA 公钥恢复
///   解码，得会话 userId 与 aesKey；业务请求体以 aesKey 经
///   MD5 派生的会话 AES 密钥（AES-128 ECB + PKCS7）加密。
///   会话密钥只存内存、按 (sdkToken, stspId, 设备 id) 绑定，
///   不落盘、不进会话导出；身份变更自动重新鉴权
/// - 签名：每请求的 sign 与 DTSP 同公式
///   UPPER(Base64(SHA-256(线字段升序 k=v&… + secretKey=…)))，
///   但用的是 STSP 专属固定密钥——按 v155 防散播规矩不进包，
///   经授权服务换签（CheryAPI.fetchStspSign）。签名服务未开
///   通时本线全部请求 fail-closed：不发一字、不回退本地签名
/// - 控制：remoteControl 提交 → 取 sendId → remote/result 按
///   sendId 轮询（CMD_SUCCEED / CMD_START_SUCCEED = 成功、
///   CMD_PROCESSING = 继续等、其余 = 失败且 failedReason 原
///   文呈现）；受理 ≠ 成功，网络不确定时不自动重发
/// - 状态：queryVehStatusEV 原始字段经规范层转成 A 线同形
///   （doorLock 1=锁→"0" / 2=解锁→"1"、trunkDoor 2=关→"0" /
///   1=开→"1"、latitude/longitude → lat/lon、soc 给
///   electricitySurplus 别名、电续航给 electricitymileage
///   别名、原码留 stspRaw* 字段），上层无感知
/// - 能力：getVehFuns 的 funs[].cmdCode 是本线能力唯一来源，
///   Store 按三态门控（列出才显示 / 才发送），见 Store
enum StspAPI {
    /// STSP 服务端 RSA 公钥（Base64 DER）。公钥按定义公开、
    /// 随官方 App 分发，此处明文存放无保密问题；与之配套的
    /// 签名密钥不在包内（见上）
    private static let serverPublicKeyB64 = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAup00Mu+ZQfjkDt44y6+MGvsbziyVOFF608hTSZtDRefLF35ghotxhZCqUfO39GBbmQtCUJt1qBAgsO8docZ2j1TV9o+3DmTcU0tetb5yDnuvBkDwbJ42UPfVA6F6Vn4I3k7QQoEl+PWJ+BhFYFckaqej2nD89ASOHKuT4EE6iSmpsSSTYpSQBp83SEgUJPoC2GhZ51YHm7Cv9AqwuIS6Af+L4tF8pKu9QvWjCpVxeG/nMzfGFXGVuV6odV1a1/CcJ9wG6M7e8W5AIoaWXa0Ua7i8ea/6u8G3S9sZ9PUBaMjkoZLtu52C6D1wSfzixJJYmHoLajG9A9nYel26RcttXwIDAQAB"

    // MARK: - 会话（内存 only）

    private struct AuthState {
        var binding: [String]
        var userId: String
        var aesKey: Data
    }

    private static var authState: AuthState?

    static func resetAuth() { authState = nil }

    // MARK: - 基础工具

    private static func stringify(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    /// 紧凑 JSON（键升序）：线 body 明文与签名口径与 SDK 的
    /// JSON.compact() 一致（sortedKeys、不转义斜杠）
    private static func compactJSON(_ obj: [String: Any]) throws -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else {
            throw APIError(message: "请求构造失败")
        }
        return s
    }

    private static func randomAlnum(_ n: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }

    private static func randomDigits(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { Character(String(Int($0) % 10)) })
    }

    private static func stripWhitespace(_ s: String) -> String {
        s.filter { ![UInt32(9), 10, 13, 32].contains($0.unicodeScalars.first?.value ?? 0) }
    }

    // MARK: - RSA（服务端公钥：加密请求体 / 恢复解码鉴权响应）

    private static func serverPublicKey() throws -> SecKey {
        guard let data = Data(base64Encoded: serverPublicKeyB64),
              let key = SecKeyCreateWithData(data as CFData,
                  [kSecAttrKeyType: kSecAttrKeyTypeRSA,
                   kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              SecKeyGetBlockSize(key) == 256 else {
            throw APIError(message: "STSP 服务端公钥不可用")
        }
        return key
    }

    private static func rsaEncrypt(_ text: String) throws -> String {
        let key = try serverPublicKey()
        guard let data = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1,
                                                   Data(text.utf8) as CFData, nil) else {
            throw APIError(message: "STSP 请求体加密失败")
        }
        return (data as Data).base64EncodedString()
    }

    /// 鉴权响应体的恢复解码（SDK 同法：公钥 raw 运算 + 按
    /// PKCS#1 v1.5 type-1 填充剥离；这是协议编码，不是签名验签）
    private static func rsaRecover(_ encoded: String) throws -> [String: Any] {
        guard let raw = Data(base64Encoded: stripWhitespace(encoded)),
              !raw.isEmpty, raw.count % 256 == 0 else {
            throw APIError(message: "STSP 鉴权响应形状异常")
        }
        let key = try serverPublicKey()
        var out = Data()
        for i in stride(from: 0, to: raw.count, by: 256) {
            guard let transformed = SecKeyCreateEncryptedData(
                    key, .rsaEncryptionRaw, raw.subdata(in: i..<i + 256) as CFData, nil) else {
                throw APIError(message: "STSP 鉴权响应解码失败")
            }
            let block = [UInt8](transformed as Data)
            guard block.count == 256, block[0] == 0, block[1] == 1,
                  let end = block[2...].firstIndex(of: 0), end >= 10,
                  block[2..<end].allSatisfy({ $0 == 255 }) else {
                throw APIError(message: "STSP 鉴权响应填充异常")
            }
            out.append(contentsOf: block[(end + 1)...])
        }
        guard let text = String(data: out, encoding: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            throw APIError(message: "STSP 鉴权响应解析失败")
        }
        return obj
    }

    // MARK: - 会话 AES（密钥由鉴权响应 aesKey 字段派生，非固定值）

    private static func deriveAesKey(_ value: String) -> Data {
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        let input = Data(value.utf8)
        _ = input.withUnsafeBytes { CC_MD5($0.baseAddress, CC_LONG(input.count), &digest) }
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return Data(String(hex.dropFirst(8).prefix(16)).utf8)
    }

    private static func aes(_ input: Data, key: Data, encrypt: Bool) throws -> Data {
        guard key.count == 16 else { throw APIError(message: "STSP 会话密钥异常") }
        var output = Data(count: input.count + kCCBlockSizeAES128)
        var count = 0
        let capacity = output.count
        let status = output.withUnsafeMutableBytes { o in
            input.withUnsafeBytes { i in
                key.withUnsafeBytes { k in
                    CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
                            k.baseAddress, key.count, nil,
                            i.baseAddress, input.count,
                            o.baseAddress, capacity, &count)
                }
            }
        }
        guard status == kCCSuccess else { throw APIError(message: "STSP 加解密失败") }
        output.count = count
        return output
    }

    // MARK: - 线协议（组字段 → 授权服务换签 → 加密 body → 发送 → 解码）

    private static func wire(_ sess: Session, path: String,
                             body: [String: Any], aesKey: Data?) async throws -> [String: Any] {
        let plain = try compactJSON(body)
        let appId = K.stspAppId
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMddHHmmss"
        let fields: [(String, String)] = [
            (K.stspApiCode, path),
            (K.appIdKey, appId),
            (K.body, plain),
            (K.randomstr, randomAlnum(32)),
            (K.stspTransationId, appId + fmt.string(from: Date()) + randomDigits(8)),
            (K.timestamp, String(Int64(Date().timeIntervalSince1970 * 1000))),
        ]
        // 签名不在本地算：字段集发授权服务换签（未开通即抛错，
        // 本线 fail-closed，见 CheryAPI.fetchStspSign）
        let sign = try await CheryAPI.fetchStspSign(sess, fields: fields)
        var wireObj: [String: Any] = [:]
        for (k, v) in fields { wireObj[k] = v }
        wireObj[K.signKey] = sign
        if let aesKey {
            wireObj[K.body] = try aes(Data(plain.utf8), key: aesKey, encrypt: true).base64EncodedString()
        } else {
            wireObj[K.body] = try rsaEncrypt(plain)
        }
        guard let url = URL(string: "\(K.stspBase)\(path)") else {
            throw APIError(message: "STSP 地址构造失败")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(sess.sdkToken, forHTTPHeaderField: K.stspAccessTokenHeader)
        req.setValue(K.chery, forHTTPHeaderField: K.channelCode)
        req.setValue(K.chery, forHTTPHeaderField: K.stspChannelCodeSnake)
        req.setValue(K.chery, forHTTPHeaderField: K.stspBizBrandHeader)
        req.httpBody = Data(try compactJSON(wireObj).utf8)
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw APIError(message: "STSP 响应解析失败")
        }
        guard stringify(json[K.status]) == "SUCCEED",
              stringify(json[K.stspErrorCode]) == "200" else {
            let msg = stringify(json[K.stspErrorMessage])
            let ext = stringify(json[K.stspExtMessage])
            let code = stringify(json[K.stspErrorCode])
            throw APIError(message: msg.isEmpty ? "STSP 服务端错误 code=\(code)"
                                                : (ext.isEmpty ? msg : "\(msg)（\(ext)）"))
        }
        guard let encoded = json[K.body] as? String else {
            throw APIError(message: "STSP 响应缺少 body")
        }
        if let aesKey {
            guard let bytes = Data(base64Encoded: stripWhitespace(encoded)) else {
                throw APIError(message: "STSP 响应体形状异常")
            }
            let out = try aes(bytes, key: aesKey, encrypt: false)
            guard let text = String(data: out, encoding: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
                throw APIError(message: "STSP 响应解密失败")
            }
            return obj
        }
        return try rsaRecover(encoded)
    }

    /// SDKauth：绑定身份未变且已有会话密钥时直接复用；任一
    /// 身份字段缺失即拒绝（不拿空标识去鉴权）
    private static func ensureAuth(_ sess: Session) async throws -> AuthState {
        let device = CheryAPI.deviceId
        let binding = [sess.sdkToken, sess.stspId, device]
        if let a = authState, a.binding == binding { return a }
        guard !sess.sdkToken.isEmpty, !sess.stspId.isEmpty, !device.isEmpty else {
            throw APIError(message: "STSP 会话缺少用户标识，请重新登录")
        }
        let body: [String: Any] = [K.userId: sess.stspId,
                                   K.stspPhoneSn: device,
                                   K.stspOsType: "ANDROID",
                                   K.stspOsVersion: "33",
                                   K.stspDeviceToken: ""]
        let auth = try await wire(sess, path: K.stspAuthPath, body: body, aesKey: nil)
        let uid = stringify(auth[K.userId])
        let keyStr = stringify(auth[K.stspAesKey])
        guard !uid.isEmpty, !keyStr.isEmpty,
              !stringify(auth[K.stspRsaPubKey]).isEmpty else {
            throw APIError(message: "STSP 鉴权响应不完整")
        }
        let a = AuthState(binding: binding, userId: uid, aesKey: deriveAesKey(keyStr))
        authState = a
        return a
    }

    /// 业务调用统一入口：补会话 userId 与 vin 后走 AES 线
    private static func call(_ sess: Session, path: String,
                             extra: [String: Any]) async throws -> [String: Any] {
        let a = try await ensureAuth(sess)
        var body = extra
        body[K.userId] = a.userId
        body[K.vin] = sess.vin
        return try await wire(sess, path: path, body: body, aesKey: a.aesKey)
    }

    // MARK: - 状态

    /// 实时状态：原始 STSP 字段经规范层转 A 线同形（见文件头）
    static func getCondition(_ sess: Session) async throws -> [String: Any] {
        let raw = try await call(sess, path: K.stspStatePath, extra: [:])
        guard stringify(raw[K.vin]) == sess.vin else {
            throw APIError(message: "STSP 车况与所选车辆不匹配")
        }
        var out = raw
        if let lat = raw[K.stspLatitude] {
            out[K.lat] = lat
            out.removeValue(forKey: K.stspLatitude)
        }
        if let lon = raw[K.stspLongitude] {
            out[K.lon] = lon
            out.removeValue(forKey: K.stspLongitude)
        }
        if let soc = raw[K.soc] { out[K.elecSurplus] = soc }
        if let m = raw[K.stspElectricEnduranceMileage] { out[K.elecMileage] = m }
        if raw[K.doorLock] != nil {
            out["stspRawDoorLock"] = raw[K.doorLock]
            let v = stringify(raw[K.doorLock])
            out[K.doorLock] = (v == "1") ? "0" : (v == "2" ? "1" : "0xFFFF")
        }
        if raw[K.trunkDoor] != nil {
            out["stspRawTrunkDoor"] = raw[K.trunkDoor]
            let v = stringify(raw[K.trunkDoor])
            out[K.trunkDoor] = (v == "2") ? "0" : (v == "1" ? "1" : "0xFFFF")
        }
        return out
    }

    // MARK: - 能力清单（funs）

    /// 功能清单 → cmdCode 集合（保留前导零原样；清单是本线
    /// 能力的唯一来源，Store 据此三态门控）
    static func getFuns(_ sess: Session) async throws -> [String] {
        let raw = try await call(sess, path: K.stspFunsPath, extra: [:])
        let funs = (raw[K.stspFuns] as? [[String: Any]]) ?? []
        return funs.map { stringify($0[K.stspCmdCode]) }.filter { !$0.isEmpty }
    }

    // MARK: - 控制（提交 + sendId 回执轮询）

    /// 提交一条原生命令并轮询回执：2 秒一轮、上限 10 轮；
    /// CMD_PROCESSING 继续等，终态失败带 failedReason 原文，
    /// 超限未出结果抛「执行结果未确认」——不假报、不重发
    private static func submitAndConfirm(_ sess: Session,
                                         command: [String: Any]) async throws {
        let body: [String: Any] = [K.stspModelCode: K.stspModelCodeValue,
                                   K.stspPcode: "",
                                   K.stspCommand: command]
        let ack = try await call(sess, path: K.stspControlPath, extra: body)
        let sendId = stringify(ack[K.stspSendId])
        guard !sendId.isEmpty, sendId != "0" else {
            throw APIError(message: "车辆未受理指令（无回执编号）")
        }
        for _ in 0..<10 {
            await CheryAPI.sleep(ms: 2000)
            let raw = try await call(sess, path: K.stspResultPath,
                                     extra: [K.stspSendId: sendId])
            guard stringify(raw[K.stspSendId]) == sendId else { continue }
            let status = stringify(raw[K.status])
            if status == "CMD_SUCCEED" || status == "CMD_START_SUCCEED" { return }
            if status == "CMD_PROCESSING" { continue }
            var msg = ""
            if let s = raw[K.stspFailedReason] as? String {
                msg = s
            } else if let d = raw[K.stspFailedReason] as? [String: Any],
                      let t = try? compactJSON(d) {
                msg = t
            }
            throw APIError(message: msg.isEmpty ? "车辆执行失败（\(status)）" : msg)
        }
        throw APIError(message: "执行结果未确认")
    }

    private static func cmd(_ code: String, _ value: Any,
                            ext: [[String: Any]]? = nil) -> [String: Any] {
        var c: [String: Any] = [K.code: code, K.stspValue: value]
        if let ext { c[K.stspExtCmd] = ext }
        return c
    }

    /// 锁车 / 解锁：Fortification 字符串 "0"=设防（锁）/
    /// "1"=解防（解锁）
    static func lock(_ sess: Session, lock: Bool) async throws {
        try await submitAndConfirm(sess, command: cmd(K.stspCmdFortification, lock ? "0" : "1"))
    }

    /// 发动机：StartVehicle 整数 1=启动 / 2=熄火
    static func engine(_ sess: Session, start: Bool) async throws {
        try await submitAndConfirm(sess, command: cmd(K.stspCmdStartVehicle, start ? 1 : 2))
    }

    enum WindowMode { case close, open, ventilate }

    /// 车窗：关闭 / 通风走 WINDOW_ALL（2=关 / 1=通风）；全开
    /// 走 WinSkylight + 四窗子码全 2（原目录无 WINDOW_ALL 的
    /// 全开值，不臆造）
    static func window(_ sess: Session, mode: WindowMode) async throws {
        switch mode {
        case .close:
            try await submitAndConfirm(sess, command: cmd(K.stspCmdWindowAll, 2))
        case .ventilate:
            try await submitAndConfirm(sess, command: cmd(K.stspCmdWindowAll, 1))
        case .open:
            let ext = [K.stspWinLeftBack, K.stspWinRightBack,
                       K.stspWinLeftFront, K.stspWinRightFront].map {
                [K.code: $0, K.stspValue: 2] as [String: Any]
            }
            var command: [String: Any] = [K.code: K.stspCmdWinSkylight]
            command[K.stspExtCmd] = ext
            try await submitAndConfirm(sess, command: command)
        }
    }

    /// 天窗：SkyWindow——入参 op 与 A 线 / NTSP 同值域
    /// （"0"=关 / "1"=开 / "2"=翘起），原生值映射 1 / 0 / 3
    static func sunroof(_ sess: Session, op: String) async throws {
        let map = ["0": 1, "1": 0, "2": 3]
        guard let v = map[op] else { throw APIError(message: "天窗参数不支持") }
        try await submitAndConfirm(sess, command: cmd(K.stspCmdSkyWindow, v))
    }

    /// 寻车：FindCar——本 App 的寻车是闪灯鸣笛组合（统一口
    /// 径 3），对应原生值 2（目录映射，不直套 NTSP 编号）
    static func findCar(_ sess: Session) async throws {
        try await submitAndConfirm(sess, command: cmd(K.stspCmdFindCar, 2))
    }

    /// 尾门：TRUNK_DOOR 整数 1=开 / 2=关
    static func tailgate(_ sess: Session, open: Bool) async throws {
        try await submitAndConfirm(sess, command: cmd(K.stspCmdTrunkDoor, open ? 1 : 2))
    }

    /// 空调：AutoAirConditioner 整数 1=开 / 0=关；开时主副驾
    /// 目标温度经 extCmd 同发（16–32 目录范围，越界本地拒绝）
    static func air(_ sess: Session, on: Bool, temperature: String) async throws {
        if on {
            guard let t = Double(temperature), t.isFinite, (16...32).contains(t) else {
                throw APIError(message: "空调温度超出范围")
            }
            let ext = [K.stspMainAcTemp, K.stspViceAcTemp].map {
                [K.code: $0, K.stspValue: t] as [String: Any]
            }
            try await submitAndConfirm(sess, command: cmd(K.stspCmdAir, 1, ext: ext))
        } else {
            try await submitAndConfirm(sess, command: cmd(K.stspCmdAir, 0))
        }
    }

    /// 前除霜（独立指令）：DEFROSTING 整数 1=开 / 2=关
    static func frontDefrost(_ sess: Session, on: Bool) async throws {
        try await submitAndConfirm(sess, command: cmd(K.stspCmdDefrosting, on ? 1 : 2))
    }

    /// 座椅加热 / 通风（单座单参数）：field 是 NTSP 座椅字段
    /// 名（与 Store 的 ascSeatField 映射共用），value 是分级
    /// 字符串（前排 0–3）。原生编码：命令码 SEAT_HEATING /
    /// SEAT_VEN + 子码（LEFTHEAT 等），档位 0 编码为扩展值 8
    /// （单座关闭）；整排全关的命令值 2 形态需全座参数齐备才
    /// 成立，单座调用不走该分支（与 SDK SeatControl 同口径）
    static func seat(_ sess: Session, field: String, value: String) async throws {
        let subCode: String
        let isHeat: Bool
        switch field {
        case K.mSeatHeating: subCode = K.stspSeatLeftHeat; isHeat = true
        case K.pSeatHeating: subCode = K.stspSeatRightHeat; isHeat = true
        case K.mSeatAiry: subCode = K.stspSeatLeftBlow; isHeat = false
        case K.pSeatAiry: subCode = K.stspSeatRightBlow; isHeat = false
        default: throw APIError(message: "座椅参数不支持")
        }
        guard let grade = Int(value), (0...3).contains(grade) else {
            throw APIError(message: "座椅档位超出目录范围")
        }
        let ext: [[String: Any]] = [[K.code: subCode,
                                     K.stspValue: grade == 0 ? 8 : grade]]
        try await submitAndConfirm(sess, command: cmd(isHeat ? K.stspCmdSeatHeating
                                                             : K.stspCmdSeatVen,
                                                      1, ext: ext))
    }
}
