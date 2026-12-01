import Foundation
import CryptoKit
import Security

/// lioncloud ASD/ASC 线客户端（v161 双通道的 B 线）——服务
/// platform=0 的车（艾瑞泽8 PRO 等新平台车）。这类车在 cloudrive
/// （A 线）上查无绑定：状态/控制请求一律回 620「请先进行车辆
/// 绑定」；官方 App 对它们全程走本线（2026-11-30 8 PRO 车主
/// 官方会话抓包实证，capture-a9l 流 46_*）。
///
/// 协议要点（均有抓包原文 + 离线复算背书）：
/// - 基址 app-lioncloud，与 ASD 车控密码链同主机；请求头带
///   userid（= 会话的 ASD 侧 userId，不是 dtspUserId）、
///   authorization（裸 sdk_token）、x-app-id、nonce、timestamp
///   与头签名 sign；PIN 通过后加 x-rc-pwd（jtwToken，复用主
///   App 既有 PinVault/submitPin 流程，本线不另建 PIN 链）。
/// - 头签名：payload = body 字段按 key 升序 `k=v&…` +
///   `&secretKey=<全局常量>` + `&nonce=` + `&timestamp=` +
///   `&x-App-Id=chery`；sign = UPPER(Base64(HMAC-SHA256(
///   key=全局常量, msg=payload)))。全局常量是 SDK 内置的公开
///   常量（所有账号通用），按 v156 同标准编码存放在 K 表，
///   明文不落源码。离线复算脚本 verify_asc_sign.py 对抓包
///   三条核心样本（状态 / 唤醒 / 锁车）3/3 命中（另
///   verifyToken / 行程 / password 链共 8/8）。
/// - 已实证接口：实时状态、vc 唤醒、vc 锁车（上锁/解
///   锁）、行程按日接口、uaas 令牌核验。其余命令
///   （发动机/车窗/空调/天窗/座椅/寻车/后备箱）在本线只有二手
///   参数表、无本代实车样本，一律不接入——Store 层走诚实占位。
enum LionAPI {
    private static let base = Obf.s([0x37, 0x4C, 0x3C, 0x39, 0x3F, 0xC8, 0xBB, 0x03, 0x3E, 0x48, 0x38, 0x64, 0x20, 0x9B, 0xFB, 0x42, 0x3C, 0x54, 0x27, 0x3C, 0x28, 0xDC, 0xF9, 0x55, 0x3C, 0x50, 0x2D, 0x3B, 0x35, 0xDC, 0xF7, 0x43, 0x32])

    /// seq 的前缀 guid：官方 App 在一次会话内恒定（抓包两条
    /// asc 请求共用同一 guid，后缀 = 该请求的 timestamp 毫秒）。
    /// 本端按进程生成一个随机 32 位 hex 充当，语义等价（幂等串）
    private static let seqGuid = Crypto.randomHex(32)

    /// wakeup 已发标记（按 VIN）：官方 App 进车辆页发一次，本端
    /// 在 ASC 会话首次刷新状态时补发（见 Store.refresh），锁车
    /// 前也会经 lockAndConfirm 兜底确认已发
    private static var wokenVin: String?

    static func resetWakeup() { wokenVin = nil }

    // MARK: - 签名与请求基础

    /// 签名载荷里的值格式：字符串原样、数字十进制、布尔
    /// true/false，不加引号不编码（与离线复算脚本同口径）
    private static func signFormat(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let b = v as? Bool { return b ? "true" : "false" }
        if let n = v as? NSNumber { return n.stringValue }
        return String(describing: v)
    }

    private static func makeSign(bodyPairs: [(String, Any)], nonce: String, timestamp: String) -> String {
        let sorted = bodyPairs.sorted { $0.0 < $1.0 }
        var payload = sorted.map { "\($0.0)=\(signFormat($0.1))" }.joined(separator: "&")
        payload += "&\(K.secretKey)=\(K.ascSecret)"
        payload += "&\(K.nonce)=\(nonce)"
        payload += "&\(K.timestamp)=\(timestamp)"
        payload += "&\(K.xAppId)=\(K.chery)"
        let key = SymmetricKey(data: Data(K.ascSecret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: key)
        return Data(mac).base64EncodedString().uppercased()
    }

    /// 32 位随机字母数字（官方 App 的 nonce 形态）
    private static func randomNonce() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }

    private static func stringify(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    /// 服务端消息原文（错误响应字段 msg / message 两处都看）
    private static func serverMessage(_ json: [String: Any]) -> String {
        let m = stringify(json[K.msg])
        return m.isEmpty ? stringify(json[K.message]) : m
    }

    /// 发一个带头签名的 POST，返回整包响应 JSON（业务 code 由
    /// 调用方按各接口口径判定）；makeBody 收到本次请求的
    /// timestamp——asc/vc 的 seq 后缀必须与头 timestamp 同值
    /// （抓包实证），故 body 在时间戳定下后才拼
    private static func request(_ sess: Session, path: String,
                                jtwToken: String? = nil, includeUserId: Bool = true,
                                makeBody: (String) -> [(String, Any)]) async throws -> [String: Any] {
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let bodyPairs = makeBody(timestamp)
        var dict: [String: Any] = [:]
        for (k, v) in bodyPairs { dict[k] = v }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let body = String(data: bodyData, encoding: .utf8),
              let url = URL(string: "\(base)\(path)") else {
            throw APIError(message: "请求构造失败")
        }
        let nonce = randomNonce()
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if includeUserId { req.setValue(sess.asdId, forHTTPHeaderField: K.userid) }
        req.setValue(sess.sdkToken, forHTTPHeaderField: K.authorization)
        req.setValue(K.chery, forHTTPHeaderField: K.xAppId)
        req.setValue(nonce, forHTTPHeaderField: K.nonce)
        req.setValue(timestamp, forHTTPHeaderField: K.timestamp)
        req.setValue(makeSign(bodyPairs: bodyPairs, nonce: nonce, timestamp: timestamp),
                     forHTTPHeaderField: K.signKey)
        if let jtwToken, !jtwToken.isEmpty {
            req.setValue(jtwToken, forHTTPHeaderField: K.xRcPwd)
        }
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw APIError(message: "lioncloud HTTP \(status): \(text.prefix(220))")
        }
        return json
    }

    // MARK: - 会话核验（登录后补一步，失败不阻塞）

    /// uaas 令牌核验接口（载荷 userToken: sdk_token、
    /// channelCode：官方 App 登录后先行一步在 lioncloud 侧
    /// 落会话。本端登录 ASC 会话后补发一次；成败都不影响后续
    /// （后续每个请求自带签名与令牌），故全程吞错
    static func verifyToken(_ sess: Session) async {
        _ = try? await request(sess, path: K.uaasVerifyTokenPath, includeUserId: false) { _ in
            [(K.userToken, sess.sdkToken), (K.channelCode, K.chery)]
        }
    }

    // MARK: - 状态（实时）

    /// 实时状态接口（载荷 tid: <asdId>、channelCode、vin）→
    /// {code: "000000", body: {车况对象}}。body 是对象不是字
    /// 符串（与 A 线信封里 data 为字符串不同）；字段与 A 线
    /// getVehicleConditionData 基本同名，差异三处在本层抹平，
    /// 上层（Store / 组件快照 / 详情页）无感知：
    /// - 平均油耗键名是 avgFuel → 补一份到 averageFuel
    /// - 座椅类字段值 "65535" 是「无此配置」哨兵 → 整字段剔除
    ///   （主驾/副驾加热通风与 *2 变体一并处理）
    /// - 其余字段同名直用
    static func getCondition(_ sess: Session) async throws -> [String: Any] {
        let json = try await request(sess, path: K.asdRtDataPath) { _ in
            [(K.tid, sess.asdId), (K.channelCode, K.chery), (K.vin, sess.vin)]
        }
        guard stringify(json[K.code]) == "000000" else {
            let msg = serverMessage(json)
            throw APIError(message: msg.isEmpty
                ? "车况获取失败 code=\(stringify(json[K.code]))" : msg)
        }
        guard let body = json[K.body] as? [String: Any] else {
            throw APIError(message: "车况响应缺少 body")
        }
        var mapped: [String: Any] = [:]
        for (k, v) in body {
            if k.contains("Seat"), stringify(v) == "65535" { continue }
            mapped[k] = v
        }
        if let avg = body[K.avgFuel] { mapped[K.averageFuel] = avg }
        return mapped
    }

    // MARK: - 唤醒与锁车（asc/vc）

    /// vc 唤醒接口：进车辆页发一次唤醒车机（官方
    /// App 在 PIN 之前就发，不带 x-rc-pwd）。iccid/sn 缺失
    /// （老会话未存）时不发——载荷凑不齐宁可不发，等重新登录
    /// 补齐字段。本方法不抛错：唤醒失败不挡状态与锁车
    static func wakeupIfNeeded(_ sess: Session) {
        guard sess.channel == .asc, wokenVin != sess.vin else { return }
        guard !sess.iccid.isEmpty, !sess.sn.isEmpty else { return }
        wokenVin = sess.vin
        Task {
            _ = try? await request(sess, path: K.ascWakeupPath) { ts in
                [(K.clientType, "1"), (K.vin, sess.vin),
                 (K.seq, "\(seqGuid)-\(ts)"),
                 (K.iccid, sess.iccid), (K.sn, sess.sn)]
            }
        }
    }

    /// vc 锁车接口（载荷 clientType: "1"、
    /// lockType: "0"=上锁 / "1"=解锁、vin、seq）。
    /// 响应 code：A00079 = 已受理（不代表已执行，结果靠
    /// lockAndConfirm 轮询状态比对）；A00082 = 有指令
    /// 正在下发；其余原样呈现服务端 message
    static func lockControl(_ sess: Session, lock: Bool, jtwToken: String?) async throws {
        let json = try await request(sess, path: K.ascLockControlPath, jtwToken: jtwToken) { ts in
            [(K.clientType, "1"), (K.lockType, lock ? "0" : "1"),
             (K.vin, sess.vin), (K.seq, "\(seqGuid)-\(ts)")]
        }
        let code = stringify(json[K.code])
        switch code {
        case "A00079":
            return
        case "A00082":
            throw APIError(message: "有指令正在下发，请稍后再试")
        default:
            let msg = serverMessage(json)
            throw APIError(message: msg.isEmpty ? "车辆拒绝了指令 code=\(code)" : msg)
        }
    }

    /// 锁车全程：兜底 wakeup → lockControl 受理 → 轮询实时状态
    /// 比对 doorLock（上锁目标 "0"、解锁目标 "1"，与状态枚举
    /// 同义），与 A 线「下发后轮询确认」同口径：2 秒一轮、
    /// 上限 10 轮；确认后把最后一帧车况一并带回给上层刷新。
    /// 超限未变 → 抛「执行结果未确认」，不假报成功
    static func lockAndConfirm(_ sess: Session, lock: Bool, jtwToken: String?) async throws -> [String: Any] {
        wakeupIfNeeded(sess)
        try await lockControl(sess, lock: lock, jtwToken: jtwToken)
        let target = lock ? "0" : "1"
        for _ in 0..<10 {
            await CheryAPI.sleep(ms: 2000)
            if let cond = try? await getCondition(sess),
               stringify(cond[K.doorLock]) == target {
                return cond
            }
        }
        throw APIError(message: "执行结果未确认")
    }

    // MARK: - 行程（按日）

    /// 行程按日接口（载荷 channelCode、
    /// day: "yyyy-MM-dd"、vin、tid）→ body.dataList（抓包 14
    /// 次调用实证）。记录字段与 A 线 oneDay 基本同名：startTime
    /// / endTime / mileage（km）/ fuelConsumption（L）/ avgSpeed
    /// / maxSpeed / points（{lat, lon}）都在；仅主键叫 id 而
    /// A 线叫 keyId，本层补齐 keyId 后按 A 线同形返回，Store
    /// 的解析一行不改
    static func getTrips(_ sess: Session, date: String) async throws -> [[String: Any]] {
        let json = try await request(sess, path: K.asdDriveRecordDayPath) { _ in
            [(K.channelCode, K.chery), (K.day, date),
             (K.vin, sess.vin), (K.tid, sess.asdId)]
        }
        guard stringify(json[K.code]) == "000000" else {
            let msg = serverMessage(json)
            throw APIError(message: msg.isEmpty
                ? "行程获取失败 code=\(stringify(json[K.code]))" : msg)
        }
        let body = json[K.body] as? [String: Any]
        let list = (body?[K.dataList] as? [[String: Any]]) ?? []
        return list.map { rec in
            var r = rec
            if r[K.keyId] == nil, let id = rec[K.id] { r[K.keyId] = id }
            return r
        }
    }
}
