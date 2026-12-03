import Foundation

/// HTTP 超时档（v189，hajirui HttpTimeout 口径的本地映射）：
/// 默认档 20s；行程/轨迹等慢接口走 long 档。
enum PCHttpTimeout {
    case standard
    case long

    var seconds: TimeInterval {
        switch self {
        case .standard: return 20
        case .long: return 35
        }
    }
}

/// ProtocolCore 的 HTTP 出口（v189）：ephemeral 会话（与现行 appex
/// 口径一致，不落 cookie/缓存），双 target 共用一份实现。
enum PCHttp {
    struct Response {
        let status: Int
        let json: [String: Any]?
        let text: String
    }

    static func request(_ urlString: String, method: String = "POST",
                        headers: [String: String] = [:], body: Data? = nil,
                        timeout: PCHttpTimeout = .standard) async throws -> Response {
        guard let url = URL(string: urlString) else {
            throw PCError(message: "请求地址无效")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout.seconds
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = body
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout.seconds
        config.timeoutIntervalForResource = timeout.seconds + 10
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        return Response(status: status, json: PCJson.parseObject(data), text: text)
    }

    static func postJSON(_ urlString: String, headers: [String: String],
                         pairs: [(String, Any)], timeout: PCHttpTimeout = .standard) async throws -> Response {
        var h = headers
        if h["Content-Type"] == nil { h["Content-Type"] = "application/json" }
        return try await request(urlString, method: "POST", headers: h,
                                 body: PCJson.ordered(pairs), timeout: timeout)
    }
}
