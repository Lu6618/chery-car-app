import Foundation

/// ProtocolCore 通用错误（v189）：message 即用户可见文案，服务端拒绝
/// 原因原样透传（与现行 APIError 同口径）。App 侧 AccountServices 的
/// APIError 与此互转。
struct PCError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 会话失效（v189，hajirui SessionExpired 口径）：refresh 链判定
/// access/refresh token 已死时抛，UI 层据此回登录页。
struct PCSessionExpired: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// JSON 基础工具（v189，ProtocolCore 自带一份，双 target 共用）：
/// 保序序列化（命令体字段顺序照协议构造顺序）、宽松取值（他的
/// text()/number() 同口径：字符串/数字互认）。
enum PCJson {
    /// 保序对象包装：作为 ordered()/serialize() 的值嵌入时按
    /// pairs 顺序输出（字典本身无序，Zhiyun 信封的 data 与
    /// 970 的 paras 需要保序嵌套）
    struct OrderedObject {
        let pairs: [(String, Any)]
    }

    static func orderedObject(_ pairs: [(String, Any)]) -> OrderedObject {
        OrderedObject(pairs: pairs)
    }

    /// 保序 JSON：pairs 顺序即输出顺序；值支持 String / NSNumber /
    /// Bool / [String: Any] / [Any] / NSNull
    static func ordered(_ pairs: [(String, Any)]) -> Data {
        var parts: [String] = []
        for (k, v) in pairs {
            parts.append("\(quote(k)):\(serialize(v))")
        }
        return Data("{\(parts.joined(separator: ","))}".utf8)
    }

    static func serialize(_ v: Any) -> String {
        switch v {
        case let s as String:
            return quote(s)
        case let b as Bool:
            return b ? "true" : "false"
        case let n as NSNumber:
            return n.stringValue
        case let d as [String: Any]:
            let parts = d.map { "\(quote($0.key)):\(serialize($0.value))" }
            return "{\(parts.joined(separator: ","))}"
        case let o as OrderedObject:
            let parts = o.pairs.map { "\(quote($0.0)):\(serialize($0.1))" }
            return "{\(parts.joined(separator: ","))}"
        case let a as [Any]:
            return "[\(a.map { serialize($0) }.joined(separator: ","))]"
        case is NSNull:
            return "null"
        default:
            return quote(String(describing: v))
        }
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if ch.value < 0x20 {
                    out += String(format: "\\u%04x", ch.value)
                } else {
                    out.unicodeScalars.append(ch)
                }
            }
        }
        return out + "\""
    }

    /// 任意值 → 字符串（数字取 stringValue，字符串原样，其余空串）
    static func stringify(_ v: Any?) -> String {
        guard let v else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        if let b = v as? Bool { return b ? "true" : "false" }
        return ""
    }

    /// 他的 number()：字符串/数字都认，转不出为 nil
    static func number(_ v: Any?) -> Double? {
        guard let v else { return nil }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    static func intOf(_ v: Any?) -> Int? {
        guard let d = number(v) else { return nil }
        return Int(d)
    }

    /// 他的 text()：只有字符串才算有值（空串照收，由调用方判）
    static func text(_ v: Any?) -> String? {
        v as? String
    }

    static func parseObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func parseObject(_ text: String) -> [String: Any]? {
        parseObject(Data(text.utf8))
    }

    static func short(_ s: String, _ limit: Int = 300) -> String {
        s.count > limit ? String(s.prefix(limit)) + "…" : s
    }
}
