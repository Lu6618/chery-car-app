import Foundation
import UIKit
import CommonCrypto

/// v189 协议全换拆分：原 CheryAPI 里与车控协议无关的账号侧服务
/// （授权预检 / 版本公告 / 每日签到）独立成此文件——授权体系是
/// 我方自有服务（蓝图 §0 不在换入范围），行为与 v188 逐项一致；
/// 车控协议部分全部走 ProtocolCore

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 授权服务明确拒绝（HTTP 403）：message 是授权服务端原文，UI 原样呈现。
/// 与普通 APIError 分开，是为了让上层能识别它、落到安静的未授权态，
/// 而不是当成一次普通网络 / 车端失败反复弹窗（v155）。
struct UnauthorizedError: LocalizedError {
    let message: String
    /// 服务端 error 码（v157）：unauthorized / disabled / expired /
    /// device_mismatch，门页按它分流呈现；旧服务端或无码时为 nil
    var reason: String? = nil
    var errorDescription: String? { message }
}

/// 授权预检三态（v156）：服务不可达与明确拒绝必须分开——前者走
/// 离线宽限，后者落未授权态，两者混同会把服务抖动误判成未授权
/// v177：passed 携带服务端下发的到期时间（nil = 长期授权），
/// 供到期自动提醒排期（AuthExpiryReminder）
enum AuthCheckResult {
    case passed(expiresAt: Date?)
    case denied(message: String, reason: String?)
    case unreachable
}

enum AccountServices {
    /// 本机设备 id（v156 设备绑定）：identifierForVendor——同一
    /// vendor（同一签名证书）下主 App 与 appex 取值一致
    static var deviceId: String {
        UIDevice.current.identifierForVendor?.uuidString ?? ""
    }

    // MARK: - 授权服务（v155：签名搬服务器，包内不再含签名密钥）

    /// 预检：三态分明（v156）——放行（200）= .passed；明确拒绝
    /// （403，含设备不一致 device_mismatch）= .denied(message 原文)；
    /// 网络失败 / 其他状态码 = .unreachable，不下结论：上层据此走
    /// 离线宽限，不拿服务抖动冒充未授权、也不冒充已授权
    static func checkAuthorization(_ creds: StoredCredentials) async -> AuthCheckResult {
        let body = PCJson.ordered([(K.phone, creds.phone), (K.sdkToken, creds.sdkToken),
                                   (K.deviceId, deviceId)])
        guard let r = try? await PCHttp.request(PCK.authService + K.authCheckPath, method: "POST",
                                                headers: ["Content-Type": "application/json"], body: body)
        else { return .unreachable }
        if r.status == 200 {
            // 到期时间：服务端回 epoch 毫秒（数值或数字字符串），
            // null / 缺失 = 长期授权（v177 到期提醒的排期输入）
            let ms = Double(PCJson.stringify(r.json?[K.expiresAt]))
            return .passed(expiresAt: ms.map { Date(timeIntervalSince1970: $0 / 1000) })
        }
        if r.status == 403 {
            let msg = PCJson.stringify(r.json?[K.message])
            let reason = PCJson.stringify(r.json?[K.error])
            return .denied(message: msg.isEmpty ? "该手机号未获得授权，请联系管理员" : msg,
                           reason: reason.isEmpty ? nil : reason)
        }
        return .unreachable
    }

    /// 检测更新（v157）：拉授权服务上的版本公告。成功返回
    /// (最新构建号, 更新说明, 下载地址)；网络失败 / 非 200 /
    /// 字段缺失一律 nil（上层按检查失败处理，不冒充已是最新）
    static func fetchVersionInfo() async -> (latest: Int, notes: String, url: String)? {
        guard let r = try? await PCHttp.request(PCK.authService + K.authVersionPath, method: "GET",
                                                headers: [:], body: nil),
              r.status == 200, let json = r.json else { return nil }
        let latestText = PCJson.stringify(json[K.latest])
        guard let latest = Int(latestText) else { return nil }
        return (latest, PCJson.stringify(json[K.notes]), PCJson.stringify(json[K.url]))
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
    /// src/daily.py 里 AES_KEY 逐字一致）——加密参数 通道
    /// 靠它构造，没有第二把
    private static let consumerAESKey = Data(base64Encoded: K.consumerKeyB64)!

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
        var rng = SystemRandomNumberGenerator()
        let iv = Data((0..<kCCBlockSizeAES128).map { _ in
            UInt8.random(in: UInt8.min...UInt8.max, using: &rng)
        })
        let src = Data(plaintext.utf8)
        var out = Data(count: src.count + kCCBlockSizeAES128)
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

    /// 加密参数 参数（daily.py enc_token）：把
    /// "访问令牌参数=<token>" 整串加密后 quote
    private static func consumerEncParam(token: String) -> String? {
        consumerAESEncrypt(K.accessTokenEq + token).map(consumerQuote)
    }

    /// 加密 POST（daily.py enc_post 同构）：URL 带 加密参数，
    /// 体是加密后的紧凑 JSON；响应为明文 JSON
    private static func consumerEncPost(_ path: String, token: String,
                                        payload: [(String, Any)]) async throws -> [String: Any] {
        guard let param = consumerEncParam(token: token),
              let body = consumerAESEncrypt(String(data: PCJson.ordered(payload), encoding: .utf8) ?? "") else {
            throw APIError(message: "签到请求加密失败")
        }
        let r = try await PCHttp.request("\(PCK.consumer)\(path)?\(K.encryptParam)=\(param)",
                                         method: "POST", headers: consumerAppHeaders, body: Data(body.utf8))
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
        let r = try await PCHttp.request("\(PCK.consumer)\(path)?\(K.encryptParam)=\(param)",
                                         method: "GET", headers: consumerAppHeaders, body: nil)
        guard let json = r.json else {
            throw APIError(message: "签到状态接口无有效响应 HTTP \(r.status)")
        }
        return json
    }

    /// 加密 GET（整串查询加密版，daily.py sign_box_status 的
    /// enc_get_full 同构）：把 "访问令牌参数=…&k=v…" 整串加密
    /// 后作 加密参数
    private static func consumerEncGetFullQuery(_ path: String, token: String,
                                                extra: [(String, String)]) async throws -> [String: Any] {
        var q = K.accessTokenEq + token
        for (k, v) in extra { q += "&\(k)=\(v)" }
        guard let param = consumerAESEncrypt(q).map(consumerQuote) else {
            throw APIError(message: "签到请求加密失败")
        }
        let r = try await PCHttp.request("\(PCK.consumer)\(path)?\(K.encryptParam)=\(param)",
                                         method: "GET", headers: consumerAppHeaders, body: nil)
        guard let json = r.json else {
            throw APIError(message: "签到状态接口无有效响应 HTTP \(r.status)")
        }
        return json
    }

    /// 任务完成标记 的真值判定（类型未定：Bool / NSNumber /
    /// 字符串都收）
    private static func doneFlag(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.intValue != 0 }
        if let s = v as? String { return s == "true" || s == "1" }
        return false
    }

    /// 查签到状态（只读，与 daily.py 同接口）：积分 / 连续天数 /
    /// 今日已签三件套，口径与 v188 逐项一致
    static func fetchCheckinStatus(token: String) async -> CheckinStatus {
        var out = CheckinStatus()
        if let r = try? await PCHttp.request("\(PCK.consumer)\(K.detailsPath)?\(K.accessTokenEq)\(token)\(K.terminalSuffix)",
                                             method: "GET",
                                             headers: ["User-Agent": "Dart/2.19 (dart:io)",
                                                       "Accept": "application/json, text/plain, */*"],
                                             body: nil),
           let data = r.json?[K.dataKey] as? [String: Any] {
            out.reachable = true
            if let pa = data[K.pointAccount] as? [String: Any],
               let bal = pa[K.payableBalance] as? NSNumber {
                out.points = bal.intValue
            }
        }
        if let j = try? await consumerEncGetFullQuery(K.lotteryPath,
                                                      token: token,
                                                      extra: [(K.taskCode, K.taskCodeValue)]),
           let data = j[K.dataKey] as? [String: Any],
           let d = data[K.continualDays] as? NSNumber {
            out.reachable = true
            out.streak = d.intValue
        }
        if let j = try? await consumerEncGet(K.equityPath, token: token),
           let groups = j[K.dataKey] as? [[String: Any]] {
            out.reachable = true
            for g in groups where PCJson.stringify(g[K.taskTypeName]) == "日常任务" {
                for t in (g[K.taskList] as? [[String: Any]] ?? [])
                where PCJson.stringify(t[K.taskName]).contains("签到") {
                    out.signedToday = doneFlag(t[K.taskDoneFlag])
                }
            }
        }
        return out
    }

    /// 执行签到（daily.py trigger）：POST /web/event/trigger；
    /// 成功 = 响应 status 200，message 为服务端原文
    static func performCheckin(token: String) async throws -> (ok: Bool, message: String) {
        let j = try await consumerEncPost(K.triggerPath, token: token,
                                          payload: [(K.eventCode, K.eventCodeValue)])
        let statusOk = PCJson.stringify(j[K.status]) == "200"
        return (statusOk, PCJson.stringify(j[K.message]))
    }
}
