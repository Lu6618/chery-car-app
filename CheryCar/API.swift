import Foundation
import CommonCrypto

/// 奇瑞车控（雄狮智云 Lion Cloud）协议层 —— 与 Scripting 原型 api.ts 逐行对照移植。
/// 链路：短信登录 → getTspSdkToken 换 sdk_token → cloudrive 状态/控制（SHA-256 签名）
///       → ASD 领公钥 → RSA PKCS#1 v1.5 加密 PIN → password/valid 换 jtwToken（约 10 分钟）
/// 接口、参数、字段顺序与原型保持一致，不做任何改动。

struct Session: Codable, Equatable {
    var phone: String
    var accessToken: String
    var refreshToken: String
    var sdkToken: String
    var sdkExpire: String
    var asdId: String
    var dtspId: String
    var vin: String
    var carName: String
    var plate: String
}

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum CheryAPI {
    static let appId = "356309228802482809"
    private static let uaa = "https://uaa2c.chery.cn"
    private static let consumer = "https://mobile-consumer-sapp.chery.cn"
    private static let cloudrive = "https://cloudrivechery.mychery.com"
    private static let asd = "https://app-lioncloud.mychery.com/asd/v1"
    private static let sessionAccount = "chery.session.v1"

    // MARK: - 会话持久化（Keychain；PIN 永不落盘）

    static func loadSession() -> Session? {
        guard let data = Keychain.load(account: sessionAccount),
              let sess = try? JSONDecoder().decode(Session.self, from: data),
              !sess.sdkToken.isEmpty else { return nil }
        return sess
    }

    static func saveSession(_ sess: Session) {
        if let data = try? JSONEncoder().encode(sess) {
            Keychain.save(data, account: sessionAccount)
        }
        // v97：顺手同步凭据镜像，供控制中心 / 小组件按钮在扩展进程里发命令
        SharedCreds.syncSession(sess)
    }

    static func clearSession() {
        Keychain.delete(account: sessionAccount)
        // v97：退出登录必须清镜像，扩展侧不再持有任何凭据
        SharedCreds.clearAll()
    }

    // MARK: - HTTP 基础

    private struct HTTPResult {
        let status: Int
        let text: String
        let json: [String: Any]?
    }

    private static func http(_ url: String, method: String,
                             headers: [String: String], body: String?) async throws -> HTTPResult {
        guard let u = URL(string: url) else { throw APIError(message: "URL 无效") }
        var req = URLRequest(url: u)
        req.httpMethod = method
        req.timeoutInterval = 20
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body { req.httpBody = Data(body.utf8) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let text = String(data: data, encoding: .utf8) ?? ""
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return HTTPResult(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, text: text, json: json)
    }

    private static func short(_ t: String, _ n: Int = 220) -> String {
        t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 与 JSON.stringify 同语义的有序 JSON 拼装（字段顺序与原型一致）
    private static func orderedJSON(_ pairs: [(String, Any)]) -> String {
        let parts = pairs.map { (k, v) -> String in
            if let s = v as? String { return "\(escape(k)):\(escape(s))" }
            if let i = v as? Int { return "\(escape(k)):\(i)" }
            return "\(escape(k)):null"
        }
        return "{" + parts.joined(separator: ",") + "}"
    }

    private static func escape(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]),
              let text = String(data: data, encoding: .utf8),
              text.count >= 2 else { return "\"\"" }
        return String(text.dropFirst().dropLast())
    }

    /// JSON 值 → 字符串（NSNumber / String 统一），对应 TS 的 String(x || "")
    private static func stringify(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    private static func is200(_ v: Any?) -> Bool {
        if let n = v as? NSNumber { return n.intValue == 200 }
        if let s = v as? String { return s == "200" }
        return false
    }

    // MARK: - 登录链

    static func sendSms(phone: String) async throws -> String {
        let r = try await http("\(uaa)/api/v1/common/mobile/sms?client_id=cherygf",
                               method: "POST",
                               headers: ["Content-Type": "application/json",
                                         "accept-language": "zh-CN,zh"],
                               body: orderedJSON([("mobile", phone), ("template", "login")]))
        if let json = r.json, is200(json["status"]) { return "验证码已发送" }
        throw APIError(message: "发短信失败 HTTP \(r.status): \(short(r.text))")
    }

    static func loginAndBootstrap(phone: String, code: String) async throws -> Session {
        let r = try await http("\(uaa)/api/v1/uaa/mobile/mobile-code-login",
                               method: "POST",
                               headers: ["Content-Type": "application/json",
                                         "accept-language": "zh-CN,zh"],
                               body: orderedJSON([("mobile", phone), ("verificationCode", code)]))
        guard let json = r.json, is200(json["status"]),
              let data = json["data"] as? [String: Any],
              !stringify(data["accessToken"]).isEmpty else {
            throw APIError(message: "登录失败 HTTP \(r.status): \(short(r.text))")
        }
        let accessToken = stringify(data["accessToken"])
        let refreshToken = stringify(data["refreshToken"])

        // 换车控 SDK token（明文通道，与官方 App 请求一致）
        let t = try await http(
            "\(consumer)/web/chery/car-service/v2/car-appsdk/getTspSdkToken?access_token=\(accessToken.urlEncoded)",
            method: "POST",
            headers: ["Content-Type": "application/json; charset=UTF-8",
                      "User-Agent": "Dart/3.10 (dart:io)"],
            body: "{}")
        guard let tjson = t.json, is200(tjson["status"]),
              let td = tjson["data"] as? [String: Any],
              !stringify(td["sdk_token"]).isEmpty else {
            throw APIError(message: "getTspSdkToken 失败 HTTP \(t.status): \(short(t.text))")
        }

        // 车辆列表（取 VIN / 车型 / 车牌）
        var vin = "", carName = "", plate = ""
        let l = try await http(
            "\(consumer)/web/chery/car-service/v2/car-manage/list?mergeAuthFlag=1&ntspUrlFlag=1&access_token=\(accessToken.urlEncoded)&terminal=3",
            method: "GET",
            headers: ["User-Agent": "Dart/3.10 (dart:io)"],
            body: nil)
        if let ljson = l.json, let arr = ljson["data"] as? [[String: Any]], !arr.isEmpty {
            let v = arr.first(where: { ($0["isDefault"] as? NSNumber)?.intValue == 1 }) ?? arr[0]
            vin = stringify(v["vin"])
            carName = stringify(v["standardName"]).isEmpty ? stringify(v["vehicleName"]) : stringify(v["standardName"])
            plate = stringify(v["licensenum"])
        }

        let sess = Session(phone: phone,
                           accessToken: accessToken,
                           refreshToken: refreshToken,
                           sdkToken: stringify(td["sdk_token"]),
                           sdkExpire: stringify(td["sdk_token_expire"]),
                           asdId: stringify(td["userId"]),
                           dtspId: stringify(td["dtspUserId"]),
                           vin: vin, carName: carName, plate: plate)
        if sess.vin.isEmpty { throw APIError(message: "车辆列表里没拿到 VIN") }
        if sess.dtspId.isEmpty { throw APIError(message: "getTspSdkToken 没返回 dtspUserId") }
        saveSession(sess)
        return sess
    }

    // MARK: - 每日签到（消费端任务中心，v149）

    /// 签到状态查询结果（只读三件套，任一失败只缺对应字段；
    /// reachable = 至少一件成功——全失败多半是 token 失效/无网）
    struct CheckinStatus {
        var points: Int?
        var streak: Int?
        var signedToday: Bool?
        var reachable = false
    }

    /// 消费端加密通道的 AES-256 密钥：官方消费端 App 内置的同
    /// 一枚（与 Lu 的积分自动化仓库 Lu6618/chery-auto-task 的
    /// src/daily.py 里 AES_KEY 逐字一致）——encryptParam 通道
    /// 靠它构造，没有第二把
    private static let consumerAESKey = Data(base64Encoded: "vVfnp9ozfDQyonMKuqgZUWjtdV+7PtBqtMCwJqz2HKQ=")!

    /// 消费端 App 请求头（与 daily.py APP_HEADERS 同口径；host
    /// 由 URLSession 按 URL 自动带，不手写）
    private static let consumerAppHeaders: [String: String] = [
        "user-agent": "Dart/2.19 (dart:io)",
        "appversioncode": "26030901",
        "accept": "application/json, text/plain, */*",
        "appversion": "3.6.9",
        "accept-language": "zh-CN,zh;q=0.9",
        "content-type": "application/json; charset=UTF-8",
        "agent": "android",
        "encryptflag": "true",
        "request-channel": "app",
    ]

    /// AES-256-CBC + PKCS7 加密 → base64(IV ‖ 密文)，再把 "+"
    /// 换成 "-"（与 daily.py aes_encrypt 逐项一致：随机 16B IV
    /// 前置、PKCS7 填充）
    private static func consumerAESEncrypt(_ plaintext: String) -> String? {
        let key = consumerAESKey
        // 随机 IV（系统加密级随机源，与 daily.py 的 secrets 同级）
        var rng = SystemRandomNumberGenerator()
        let iv = Data((0..<kCCBlockSizeAES128).map { _ in
            UInt8.random(in: UInt8.min...UInt8.max, using: &rng)
        })
        let src = Data(plaintext.utf8)
        var out = Data(count: src.count + kCCBlockSizeAES128)
        // 容量先存局部量：闭包内正以可变方式借用 out，再读
        // out.count 会触发独占访问冲突（v149 首建实锤）
        let outCapacity = out.count
        var outLen = 0
        let status = key.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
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
        out.count = outLen
        return (iv + out).base64EncodedString().replacingOccurrences(of: "+", with: "-")
    }

    /// 与 Python urllib.parse.quote(s, safe="") 同口径的百分号
    /// 编码：只放行字母数字与 -._~，其余全编码
    private static func consumerQuote(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// encryptParam 参数（daily.py enc_token）：把
    /// "access_token=<token>" 整串加密后 quote
    private static func consumerEncParam(token: String) -> String? {
        consumerAESEncrypt("access_token=" + token).map(consumerQuote)
    }

    /// 加密 POST（daily.py enc_post 同构）：URL 带 encryptParam，
    /// 体是加密后的紧凑 JSON；响应为明文 JSON
    private static func consumerEncPost(_ path: String, token: String,
                                        payload: [(String, Any)]) async throws -> [String: Any] {
        guard let param = consumerEncParam(token: token),
              let body = consumerAESEncrypt(orderedJSON(payload)) else {
            throw APIError(message: "签到请求加密失败")
        }
        let r = try await http("\(consumer)\(path)?encryptParam=\(param)",
                               method: "POST", headers: consumerAppHeaders, body: body)
        guard let json = r.json else {
            throw APIError(message: "签到接口无有效响应 HTTP \(r.status)")
        }
        return json
    }

    /// 加密 GET（daily.py enc_get 同构）
    private static func consumerEncGet(_ path: String, token: String) async throws -> [String: Any] {
        guard let param = consumerEncParam(token: token) else {
            throw APIError(message: "签到请求加密失败")
        }
        let r = try await http("\(consumer)\(path)?encryptParam=\(param)",
                               method: "GET", headers: consumerAppHeaders, body: nil)
        guard let json = r.json else {
            throw APIError(message: "签到状态接口无有效响应 HTTP \(r.status)")
        }
        return json
    }

    /// 加密 GET（整串查询加密版，daily.py sign_box_status 的
    /// enc_get_full 同构）：把 "access_token=…&k=v…" 整串加密
    /// 后作 encryptParam
    private static func consumerEncGetFullQuery(_ path: String, token: String,
                                                extra: [(String, String)]) async throws -> [String: Any] {
        var q = "access_token=" + token
        for (k, v) in extra { q += "&\(k)=\(v)" }
        guard let param = consumerAESEncrypt(q).map(consumerQuote) else {
            throw APIError(message: "签到请求加密失败")
        }
        let r = try await http("\(consumer)\(path)?encryptParam=\(param)",
                               method: "GET", headers: consumerAppHeaders, body: nil)
        guard let json = r.json else {
            throw APIError(message: "签到状态接口无有效响应 HTTP \(r.status)")
        }
        return json
    }

    /// taskDoneFlag 的真值判定（类型未定：Bool / NSNumber /
    /// 字符串都收）
    private static func doneFlag(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.intValue != 0 }
        if let s = v as? String { return s == "true" || s == "1" }
        return false
    }

    /// 查签到状态（只读，与 daily.py 同接口）：
    /// 积分 = GET /web/user/current/details（明文 access_token，
    /// data.pointAccount.payableBalance）；连续天数 = 加密 GET
    /// /web/task/record/sign-in/lottery?taskCode=SignUpLottery03
    /// （data.continualDays）；今日已签 = 加密 GET
    /// /web/task/list/equity-point 里「日常任务」组中名字含
    /// 「签到」的任务的 taskDoneFlag
    static func fetchCheckinStatus(token: String) async -> CheckinStatus {
        var out = CheckinStatus()
        if let r = try? await http("\(consumer)/web/user/current/details?access_token=\(token)&terminal=3",
                                   method: "GET",
                                   headers: ["User-Agent": "Dart/2.19 (dart:io)",
                                             "Accept": "application/json, text/plain, */*"],
                                   body: nil),
           let data = r.json?["data"] as? [String: Any] {
            out.reachable = true
            if let pa = data["pointAccount"] as? [String: Any],
               let bal = pa["payableBalance"] as? NSNumber {
                out.points = bal.intValue
            }
        }
        if let j = try? await consumerEncGetFullQuery("/web/task/record/sign-in/lottery",
                                                      token: token,
                                                      extra: [("taskCode", "SignUpLottery03")]),
           let data = j["data"] as? [String: Any],
           let d = data["continualDays"] as? NSNumber {
            out.reachable = true
            out.streak = d.intValue
        }
        if let j = try? await consumerEncGet("/web/task/list/equity-point", token: token),
           let groups = j["data"] as? [[String: Any]] {
            out.reachable = true
            for g in groups where stringify(g["taskTypeName"]) == "日常任务" {
                for t in (g["taskList"] as? [[String: Any]] ?? [])
                where stringify(t["taskName"]).contains("签到") {
                    out.signedToday = doneFlag(t["taskDoneFlag"])
                }
            }
        }
        return out
    }

    /// 执行签到（daily.py trigger("SJ10002")）：POST
    /// /web/event/trigger，体 {"eventCode":"SJ10002"}；成功 =
    /// 响应 status 200，message 为服务端原文（失败原样上抛，
    /// 不伪装成功）
    static func performCheckin(token: String) async throws -> (ok: Bool, message: String) {
        let j = try await consumerEncPost("/web/event/trigger", token: token,
                                          payload: [("eventCode", "SJ10002")])
        return (is200(j["status"]), stringify(j["message"]))
    }

    // MARK: - cloudrive（状态 / 控制）

    private static func signOf(appId: String, data: String, requestId: String, version: String) -> String {
        let entries = [("appId", appId), ("data", data), ("requestId", requestId), ("version", version)]
            .sorted { $0.0 < $1.0 }
        let msg = entries.map { "\($0.0)=\($0.1)&" }.joined() + "secretKey=" + THIRD_KEY
        return Crypto.sha256Base64Upper(msg)
    }

    /// cloudrive 原始信封请求：拼信封 / 签名 / 发请求 / 解析 JSON 信封为止，
    /// resultCode 校验与 data 解析留给调用方（cloudrive 与 findCarCommand 共用）。
    private static func cloudriveEnvelope(_ sess: Session, path: String,
                                          dataPairs: [(String, Any)]) async throws -> [String: Any] {
        let data = orderedJSON(dataPairs)
        let requestId = Crypto.randomHex(32)
        let sign = signOf(appId: appId, data: data, requestId: requestId, version: "0100")
        let env = orderedJSON([("appId", appId), ("data", data), ("requestId", requestId),
                               ("version", "0100"), ("sign", sign)])
        let headers: [String: String] = [
            "Content-Type": "application/json",
            "userId": sess.dtspId,
            "timestamp": String(Int(Date().timeIntervalSince1970 * 1000)),
            "access_token": sess.sdkToken,
        ]
        let r = try await http("\(cloudrive)\(path)", method: "POST", headers: headers, body: env)
        guard let json = r.json else {
            throw APIError(message: "cloudrive HTTP \(r.status): \(short(r.text))")
        }
        return json
    }

    private static func cloudrive(_ sess: Session, path: String,
                                  dataPairs: [(String, Any)]) async throws -> [String: Any] {
        let json = try await cloudriveEnvelope(sess, path: path, dataPairs: dataPairs)
        guard is200(json["resultCode"]) else {
            throw APIError(message: "cloudrive 拒绝 resultCode=\(stringify(json["resultCode"])) \(stringify(json["resultMessage"]))")
        }
        if let s = json["data"] as? String,
           let parsed = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] {
            return parsed
        }
        return (json["data"] as? [String: Any]) ?? [:]
    }

    static func getCondition(_ sess: Session) async throws -> [String: Any] {
        try await cloudrive(sess,
                            path: "/cheryAppData/vehicleRealtimeData/getVehicleConditionData",
                            dataPairs: [("userId", sess.dtspId), ("vin", sess.vin)])
    }

    /// 行程记录（按天）：返回 dataList 原始数组，字段解析在 Store 层。
    /// 接口与字段经 Lu 2026-11-28 抓包实证（vehicleTripRecord/oneDay）。
    static func getTrips(_ sess: Session, date: String) async throws -> [[String: Any]] {
        let d = try await cloudrive(sess,
                                    path: "/cheryAppData/vehicleTripRecord/oneDay",
                                    dataPairs: [("searchDate", date), ("userId", sess.dtspId), ("vin", sess.vin)])
        return (d["dataList"] as? [[String: Any]]) ?? []
    }

    /// 门锁命令。注意：命令枚举与状态枚举方向相反（2026-11-28 抓包时间线实锤：
    /// 官方 App 发 doorState "1" 后状态 doorLock 变 1=未锁，发 "0" 后回 0=已锁），
    /// 即命令 "1"=解锁、"0"=上锁；而状态 doorLock 是 0=已锁、1=未锁（doorLockText 等
    /// 状态解读不要跟着改）。此前按同构发反了，Lu 实车确认。
    static func doorCommand(_ sess: Session, lock: Bool) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/doorState",
                                    dataPairs: [("doorState", lock ? "0" : "1"),
                                                ("userId", sess.dtspId), ("vin", sess.vin)])
        let seq = stringify(d["seq"])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 远程启动 / 熄火（启动参数经 Lu 2026-11-28 19:08 抓包实证：engineState="1" + engineTime="15"）。
    /// 熄火未抓到：按 doorState 同构推断——engineState="0"、engineTime 同样带 "15"，待实测。
    static func engineCommand(_ sess: Session, start: Bool) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/engineState",
                                    dataPairs: [("engineState", start ? "1" : "0"),
                                                ("engineTime", "15"),
                                                ("userId", sess.dtspId), ("vin", sess.vin)])
        let seq = stringify(d["seq"])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 车窗通风 / 关闭 / 全开（参数经 Lu 2026-11-29 两次抓包时间线实证：08:34 包——
    /// 命令前四窗状态全 2（关闭）→ 发 "1" → 四窗全变 1（通风）→ 发 "0" → 全回 2；
    /// 09:06 包——发 "3" 后四窗全开）。state = 命令 windowState 值："1"=通风、
    /// "0"=关闭、"3"=全开。注意命令枚举与状态枚举不同：状态 LdkWindowState 是
    /// 1=通风 / 2=关闭 / 3=打开，而命令关闭是 "0"，别混。data 顺序照抓包。
    static func windowCommand(_ sess: Session, state: String) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/windowState",
                                    dataPairs: [("userId", sess.dtspId), ("vin", sess.vin),
                                                ("windowState", state)])
        let seq = stringify(d["seq"])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 寻车（闪灯鸣笛）（参数经 Lu 2026-11-29 09:06 抓包实证：data 只有 {userId, vin}，
    /// 无其他字段；官方 App 即发即走、不轮询 remoteResult/find，命令被接受
    /// （resultCode 200 + seq）即算下发成功）。连发会被车端拒：1.4 秒后第二单回
    /// resultCode 628「远控正在执行，请稍后重试」——非 200 时把 resultMessage
    /// 原样抛出供上层展示，不套 cloudrive 的「拒绝 resultCode=」前缀（原样呈现
    /// 只加在寻车这条路径上，其他命令的既有错误口径不动）。
    static func findCarCommand(_ sess: Session) async throws -> String {
        let json = try await cloudriveEnvelope(sess,
                                               path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/findCar",
                                               dataPairs: [("userId", sess.dtspId), ("vin", sess.vin)])
        guard is200(json["resultCode"]) else {
            let msg = stringify(json["resultMessage"])
            throw APIError(message: msg.isEmpty
                ? "寻车失败 resultCode=\(stringify(json["resultCode"]))" : msg)
        }
        var dataDict: [String: Any]?
        if let s = json["data"] as? String {
            dataDict = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
        } else {
            dataDict = json["data"] as? [String: Any]
        }
        let seq = stringify(dataDict?["seq"])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: json["data"] ?? "")))") }
        return seq
    }

    /// 后备箱解锁（参数经 Lu 2026-11-29 10:13 抓包实证：data 只有 {userId, vin}，
    /// 与 findCar 相同；官方 App 不轮询 remoteResult/find，命令被接受
    /// （resultCode 200 + seq）即下发成功，后续靠刷车况看 trunkDoor 变化确认）。
    /// 与寻车同口径：非 200 时把 resultMessage 原样抛出供上层展示。
    /// 注意命令只有「解锁」一向（无关闭命令）；状态 trunkDoor 实测 0=关闭、1=已解锁/打开
    /// （抓包时间线 0→1；SDK 旧记 1=开 / 2=关 与实测不符，以实测为准）。
    static func trunkCommand(_ sess: Session) async throws -> String {
        let json = try await cloudriveEnvelope(sess,
                                               path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/trunkLock",
                                               dataPairs: [("userId", sess.dtspId), ("vin", sess.vin)])
        guard is200(json["resultCode"]) else {
            let msg = stringify(json["resultMessage"])
            throw APIError(message: msg.isEmpty
                ? "后备箱解锁失败 resultCode=\(stringify(json["resultCode"]))" : msg)
        }
        var dataDict: [String: Any]?
        if let s = json["data"] as? String {
            dataDict = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
        } else {
            dataDict = json["data"] as? [String: Any]
        }
        let seq = stringify(dataDict?["seq"])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: json["data"] ?? "")))") }
        return seq
    }

    /// 空调 / 座椅命令族（参数经 Lu 2026-11-29 08:39 抓包时间线实证，统一端点 airState）。
    /// data 顺序照抓包：{airState, airTemperature, airTime, airType, [座椅字段], userId, vin}，
    /// 其中 airTime="15"、airType="1" 全程未变，照抄。注意命令枚举与状态枚举相反：
    /// 命令 airState "1"=开 / "0"=关，而状态 airState 是 0=开 / 1=关（同门/窗的老坑）。
    /// 关空调时温度位传 "0"（抓包原样）；开 / 调温传目标温度（"18.0" 式一位小数）。
    /// 座椅字段每单最多带一个（dSeatHeatingState / pSeatHeatingState / dSeatVentilateState /
    /// pSeatVentilateState），开="2"、关="0"；注意加热命令值 "2" 与状态档位不同（发 "2" 后
    /// 状态回 3=最高档），只做开关两档、不做多档。其中副驾通风 pSeatVentilateState 本次
    /// 未抓到命令，按与主驾通风同字段名同格式同构接入（待实测，非抓包实证）。
    static func airCommand(_ sess: Session, on: Bool, temperature: String,
                           seat: (key: String, value: String)? = nil) async throws -> String {
        var pairs: [(String, Any)] = [("airState", on ? "1" : "0"),
                                      ("airTemperature", temperature),
                                      ("airTime", "15"),
                                      ("airType", "1")]
        if let seat { pairs.append((seat.key, seat.value)) }
        pairs.append(("userId", sess.dtspId))
        pairs.append(("vin", sess.vin))
        let d = try await cloudrive(sess,
                                    path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/airState",
                                    dataPairs: pairs)
        let seq = stringify(d["seq"])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 天窗命令（参数经 Lu 2026-11-29 08:59 抓包时间线实证）。端点路径与命令字段同名
    /// sunroofOperateState，但命令枚举与状态枚举不同，别混：命令 "2"=翘起、"1"=打开、
    /// "0"=关闭；状态实测 2=关闭、1=翘起、7=已打开、3/5=动作中。data 顺序照抓包：
    /// {sunroofOperateState, sunroofState, sunroofType, userId, vin}，其中
    /// sunroofState="11"、sunroofType="0" 全程恒定，照抄。
    static func sunroofCommand(_ sess: Session, op: String) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/sunroofOperateState",
                                    dataPairs: [("sunroofOperateState", op),
                                                ("sunroofState", "11"),
                                                ("sunroofType", "0"),
                                                ("userId", sess.dtspId), ("vin", sess.vin)])
        let seq = stringify(d["seq"])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 轮询指令结果，同时带回失败原因 codeMsg（抓包实证：result=1 且 codeMsg 非空 = 终局失败，
    /// 如「车内有钥匙，无法远控」，须原样展示）。resultCode=1008（无数据）= 结果还没出，
    /// cloudrive 会把它当拒绝抛出，这里转成 (-1, nil)，由调用方继续轮询。
    static func findResultDetail(_ sess: Session, seq: String) async throws -> (result: Int, codeMsg: String?) {
        do {
            let d = try await cloudrive(sess,
                                        path: "/cheryAppControl/remoteResult/find",
                                        dataPairs: [("seq", seq), ("userId", sess.dtspId), ("vin", sess.vin)])
            let result: Int
            if let n = d["result"] as? NSNumber { result = n.intValue } else { result = -1 }
            let msg = d["codeMsg"] as? String
            return (result, (msg?.isEmpty == false) ? msg : nil)
        } catch let e as APIError where e.message.contains("resultCode=1008") {
            return (-1, nil)
        }
    }

    static func findResult(_ sess: Session, seq: String) async throws -> Int {
        try await findResultDetail(sess, seq: seq).result
    }

    // MARK: - ASD（车控密码）

    private static func asdHeaders(_ sess: Session, jtwToken: String?) -> [String: String] {
        var h: [String: String] = [
            "Content-Type": "application/json",
            "Authorization": sess.sdkToken,
            "userId": sess.asdId,
            "nonce": Crypto.randomHex(32),
            "timestamp": String(Int(Date().timeIntervalSince1970 * 1000)),
            "x-App-Id": "chery",
        ]
        if let jtwToken { h["x-Rc-Pwd"] = jtwToken }
        return h
    }

    private static func asdPost(_ sess: Session, path: String,
                                bodyPairs: [(String, Any)], jtwToken: String? = nil) async throws -> Any? {
        let r = try await http("\(asd)\(path)", method: "POST",
                               headers: asdHeaders(sess, jtwToken: jtwToken),
                               body: orderedJSON(bodyPairs))
        guard let json = r.json else {
            throw APIError(message: "ASD \(path) HTTP \(r.status): \(short(r.text))")
        }
        guard stringify(json["code"]) == "000000" else {
            throw APIError(message: "ASD \(path) code=\(stringify(json["code"])): \(short(r.text))")
        }
        return json["body"]
    }

    static func getPublicKey(_ sess: Session) async throws -> String {
        let body = try await asdPost(sess, path: "/password/getPublicKey",
                                     bodyPairs: [("channelCode", "chery")])
        let dict = body as? [String: Any]
        let key = [dict?["publicKey"], dict?["publickey"], dict?["key"]]
            .compactMap { $0 as? String }.first ?? ""
        if key.isEmpty {
            throw APIError(message: "getPublicKey 响应里没找到 publicKey: \(short(String(describing: body ?? ""), 200))")
        }
        return key
    }

    static func pinValid(_ sess: Session, pin: String, publicKeyB64: String) async throws
        -> (jtwToken: String, expiresIn: Int) {
        guard let password = Crypto.rsaPkcs1EncryptBase64(publicKeyB64: publicKeyB64, plaintext: pin) else {
            throw APIError(message: "PIN 加密失败")
        }
        let body = try await asdPost(sess, path: "/password/valid",
                                     bodyPairs: [("platform", 1), ("vin", sess.vin), ("type", 0),
                                                 ("password", password), ("channelCode", "chery"),
                                                 ("tid", sess.asdId)])
        let dict = body as? [String: Any]
        let token = dict?["jtwToken"] as? String ?? ""
        if token.isEmpty {
            throw APIError(message: "password/valid 没返回 jtwToken: \(short(String(describing: body ?? ""), 200))")
        }
        let expires = (dict?["expiresIn"] as? NSNumber)?.intValue ?? 600000
        return (token, expires)
    }

    static func sleep(ms: Int) async {
        try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
    }
}

private extension String {
    /// 对应 TS encodeURIComponent
    var urlEncoded: String {
        addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? self
    }
}
