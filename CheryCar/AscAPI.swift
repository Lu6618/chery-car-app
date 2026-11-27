import Foundation
import CryptoKit

/// B 线（lioncloud ASD/ASC）客户端 —— 独立文件，不改动 A 线 API.swift。
/// 协议依据 refs-control-spec.md §1.1 / §2.1 / §4 / §5（ASD 头 sign 已用抓包验算 4/4）。
///
/// 头：Authorization = sdk_token（裸放）、timestamp（毫秒）、nonce（32 位随机）、
///     x-App-Id: chery、sign。
/// sign = UPPER( Base64( HMAC-SHA256( key = 全局密钥, payload ) ) )
/// payload = body 全部字段按 key 升序逐项 "k=v" 以 "&" 连接（字符串原样、数字十进制、
///           布尔 true/false，不加引号、不 URL 编码）
///         + "&secretKey=" + 全局密钥 + "&nonce=" + nonce
///         + "&timestamp=" + timestamp + "&x-App-Id=chery"
/// URL 统一带 ?terminal=3（不参与签名）。

struct AscFailure: Error {
    let code: String
    let message: String
    let httpStatus: Int

    /// 签名 / 鉴权类失败（上锁/解锁据此回退 A 线 doorState + PIN 流程）
    var isAuthLike: Bool {
        if httpStatus == 401 { return true }
        if code == "A00877" { return true } // 签名验证失败（规范实测码）
        return message.contains("签名") || message.contains("token") || message.contains("登录")
    }
}

enum AscAPI {
    private static let base = "https://app-lioncloud.mychery.com"

    /// 字段值：签名拼接与 JSON 序列化共用同一份字段表，保证两处取值严格一致
    enum FieldValue {
        case string(String)
        case int(Int)
        case bool(Bool)

        var signText: String {
            switch self {
            case .string(let s): return s
            case .int(let n): return String(n)
            case .bool(let b): return b ? "true" : "false"
            }
        }

        var jsonText: String {
            switch self {
            case .string(let s): return "\"" + AscAPI.escapeJSON(s) + "\""
            case .int(let n): return String(n)
            case .bool(let b): return b ? "true" : "false"
            }
        }
    }

    static func escapeJSON(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        return out
    }

    private static func makeNonce() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<32).map { _ in chars.randomElement()! })
    }

    /// 带签名的 POST；返回 (响应 JSON, HTTP 状态码)。响应非 JSON 时抛 AscFailure。
    private static func signedPost(_ sess: Session, path: String,
                                   fields: [(String, FieldValue)]) async throws -> ([String: Any], Int) {
        let ts = String(Int(Date().timeIntervalSince1970 * 1000))
        let nonce = makeNonce()
        let payload = fields.sorted { $0.0 < $1.0 }
            .map { "\($0.0)=\($0.1.signText)" }
            .joined(separator: "&")
            + "&secretKey=\(ASC_KEY)&nonce=\(nonce)&timestamp=\(ts)&x-App-Id=chery"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8),
                                                  using: SymmetricKey(data: Data(ASC_KEY.utf8)))
        let sign = Data(mac).base64EncodedString().uppercased()
        let bodyJSON = "{" + fields.map { "\"\($0.0)\":\($0.1.jsonText)" }.joined(separator: ",") + "}"

        guard let url = URL(string: base + path + "?terminal=3") else {
            throw AscFailure(code: "", message: "B 线地址无效", httpStatus: 0)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue(sess.sdkToken, forHTTPHeaderField: "Authorization")
        req.setValue(ts, forHTTPHeaderField: "timestamp")
        req.setValue(nonce, forHTTPHeaderField: "nonce")
        req.setValue("chery", forHTTPHeaderField: "x-App-Id")
        req.setValue(sign, forHTTPHeaderField: "sign")
        req.httpBody = Data(bodyJSON.utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw AscFailure(code: "", message: "B 线响应异常（HTTP \(status)）", httpStatus: status)
        }
        return (obj, status)
    }

    private static func serverMessage(_ json: [String: Any]) -> String {
        (json["msg"] as? String) ?? (json["message"] as? String) ?? ""
    }

    /// 下发控制指令（POST /asc/v1/vc/<feature>）。
    /// 成功返回服务端 code："A00079" = 指令已下发（受理）；"A00082" = 已有指令正在下发。
    /// 其余情况抛 AscFailure（带服务端 code / msg）。
    static func sendControl(_ sess: Session, feature: String,
                            fields: [(String, FieldValue)]) async throws -> String {
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        var all: [(String, FieldValue)] = [
            ("clientType", .int(1)),
            ("seq", .string("\(sess.vin)-\(ms)")),
            ("vin", .string(sess.vin)),
        ]
        all.append(contentsOf: fields)
        let (json, status) = try await signedPost(sess, path: "/asc/v1/vc/\(feature)", fields: all)
        let code = json["code"] as? String ?? ""
        if code == "A00079" || code == "A00082" { return code }
        let msg = serverMessage(json)
        throw AscFailure(code: code,
                         message: msg.isEmpty ? "B 线下发失败（\(code.isEmpty ? "无返回码" : code)）" : msg,
                         httpStatus: status)
    }

    /// 状态接口（POST /asd/v1/rt/data，体只有 vin）：成功返回 body 车况字典（与 A 线同字段名）。
    static func rtData(_ sess: Session) async throws -> [String: Any] {
        let (json, status) = try await signedPost(sess, path: "/asd/v1/rt/data",
                                                  fields: [("vin", .string(sess.vin))])
        let code = json["code"] as? String ?? ""
        guard code == "000000", let body = json["body"] as? [String: Any] else {
            let msg = serverMessage(json)
            throw AscFailure(code: code,
                             message: msg.isEmpty ? "rt/data 失败（\(code)）" : msg,
                             httpStatus: status)
        }
        return body
    }
}
