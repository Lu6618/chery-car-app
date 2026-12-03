import Foundation

/// Vck 通道会话（v189）：信封请求要的 dtsp userId + sdkToken + VIN
struct PCVckSession {
    let dtspUserId: String
    let sdkToken: String
    let vin: String

    init(creds: StoredCredentials) {
        self.dtspUserId = creds.dtspUserId
        self.sdkToken = creds.sdkToken
        self.vin = creds.vin
    }
}

/// Vck 信封响应（v189，hajirui VckReply 口径）：{resultCode,
/// resultMessage, data}；data 常为字符串化 JSON
struct PCVckReply {
    let resultCode: String
    let resultMessage: String
    let data: Any?
    let json: [String: Any]

    var isOk: Bool { resultCode == "200" }

    /// data 解包：字符串 → 解析为对象；对象直用
    var dataObject: [String: Any]? {
        if let d = data as? [String: Any] { return d }
        if let s = data as? String { return PCJson.parseObject(s) }
        return nil
    }
}

/// Vck 结果轮询三态（v189，hajirui Polled 口径）：Ok=终局
/// 成功；Pending=结果未出（外层 resultCode 1008）继续轮询；
/// Rejected=终局失败（result=1 且带 codeMsg，原文呈现）
enum PCVckPollState {
    case ok
    case pending
    case rejected(String)
}

/// Vck 通道客户端（v189，hajirui VckClient 的 Swift 移植）：
/// cloudrive 信封 {appId, data(字符串化), requestId(32 位随机
/// 字母数字), version "0100", sign}；头带 userId / timestamp /
/// access_token。签名经授权服务 /v1/sign（见 PCServerSign）。
final class PCVckClient {
    let creds: StoredCredentials
    let session: PCVckSession

    init(creds: StoredCredentials) {
        self.creds = creds
        self.session = PCVckSession(creds: creds)
    }

    // MARK: - 信封基础

    /// 原始信封请求：拼信封 / 换签名 / 发送 / 解析整包为止，
    /// resultCode 判定留给调用方
    func envelope(path: String, pairs: [(String, Any)],
                  timeout: PCHttpTimeout = .standard) async throws -> PCVckReply {
        let data = String(data: PCJson.ordered(pairs), encoding: .utf8) ?? "{}"
        let requestId = PCCrypto.randomId(32)
        let sign = try await PCServerSign.fetchSign(creds: creds, data: data, requestId: requestId)
        let env = PCJson.ordered([(K.appIdKey, PCAppId.value), (K.dataKey, data),
                                  (K.requestIdKey, requestId), (K.versionKey, K.versionValue),
                                  (K.signKey, sign)])
        let headers: [String: String] = [
            "Content-Type": "application/json",
            K.userId: session.dtspUserId,
            K.timestamp: String(Int(Date().timeIntervalSince1970 * 1000)),
            K.accessTokenParam: session.sdkToken,
        ]
        let r = try await PCHttp.request("\(PCK.cloudrive)\(path)", method: "POST",
                                         headers: headers, body: env, timeout: timeout)
        guard let json = r.json else {
            throw PCError(message: "cloudrive HTTP \(r.status): \(PCJson.short(r.text))")
        }
        return PCVckReply(resultCode: PCJson.stringify(json[K.resultCode]),
                          resultMessage: PCJson.stringify(json[K.resultMessage]),
                          data: json[K.dataKey], json: json)
    }

    /// 命令型请求：要求 resultCode 200，返回解包后的 data 对象
    func command(path: String, pairs: [(String, Any)],
                 timeout: PCHttpTimeout = .standard) async throws -> [String: Any] {
        let reply = try await envelope(path: path, pairs: pairs, timeout: timeout)
        guard reply.isOk else {
            throw PCError(message: "cloudrive 拒绝 resultCode=\(reply.resultCode) \(reply.resultMessage)")
        }
        return reply.dataObject ?? [:]
    }

    /// 命令发送并取 seq（vehicleCommand 族共用）
    func sendCommand(path: String, pairs: [(String, Any)]) async throws -> String {
        let d = try await command(path: path, pairs: pairs)
        let seq = PCJson.stringify(d[K.seq])
        if seq.isEmpty {
            throw PCError(message: "指令没返回 seq: \(PCJson.short(String(describing: d)))")
        }
        return seq
    }

    // MARK: - 状态

    func getCondition() async throws -> [String: Any] {
        try await command(path: PCK.pCondition,
                          pairs: [(K.userId, session.dtspUserId), (K.vin, session.vin)])
    }

    // MARK: - 唤醒

    /// T-BOX 唤醒（udpAndSms）：控制前发一次，失败不抛
    func wakeup() async {
        _ = try? await envelope(path: PCK.vckWakeupPath,
                                pairs: [(K.userId, session.dtspUserId), (K.vin, session.vin)])
    }

    // MARK: - 权限表

    /// 拉本车权限表（Vck 线）：他的构造——POST permissionList，
    /// 体 {vin, vehicleId, roleTypes}（FULL-DIG §2.3，走同一
    /// 信封）。成功（resultCode 200）且条目数 ≥ 可信下限才
    /// 带回 id 集；其余一律 ids=nil（上层 fail-closed）
    func permissions(vehicleId: String, roleTypes: [Int]) async -> PCPermissionFetchResult {
        guard !vehicleId.isEmpty else {
            return PCPermissionFetchResult(ids: nil, summary: "Vck 未请求：vehicleId 缺失")
        }
        do {
            let reply = try await envelope(
                path: PCK.pPermissions,
                pairs: [(K.userId, session.dtspUserId),
                        (K.vin, session.vin),
                        (PCK.vehicleId, vehicleId),
                        (PCK.roleTypes, roleTypes)])
            let shape = PCCapabilities.shapeSummary(reply.data)
            guard reply.isOk else {
                return PCPermissionFetchResult(
                    ids: nil, summary: "Vck 失败：resultCode=\(reply.resultCode)，data=\(shape)")
            }
            let ids = PCCapabilities.collectPermissionIds(from: reply.data ?? "")
            guard ids.count >= PCCapabilities.minPlausibleEntries else {
                return PCPermissionFetchResult(
                    ids: nil, summary: "Vck 失败：resultCode=\(reply.resultCode)，data=\(shape)，条目 \(ids.count) 不足可信下限")
            }
            return PCPermissionFetchResult(
                ids: ids, summary: "Vck 成功：resultCode=\(reply.resultCode)，data=\(shape)，条目 \(ids.count)")
        } catch {
            let msg = (error as? PCError)?.message ?? error.localizedDescription
            return PCPermissionFetchResult(
                ids: nil, summary: "Vck 异常：\(String(msg.prefix(80)))")
        }
    }

    // MARK: - 结果轮询

    /// 轮询单次：remoteResult/find 三态判定——result=0 成功；
    /// result≥1 且 codeMsg 非空 = 终局失败（原文）；外层
    /// resultCode=1008（无数据）= 还没出结果
    func pollResult(seq: String) async throws -> PCVckPollState {
        let reply = try await envelope(
            path: PCK.pResult,
            pairs: [(K.seq, seq), (K.userId, session.dtspUserId), (K.vin, session.vin)])
        if reply.resultCode == "1008" { return .pending }
        guard reply.isOk else {
            throw PCError(message: "结果查询失败 resultCode=\(reply.resultCode) \(reply.resultMessage)")
        }
        let d = reply.dataObject ?? [:]
        let result = PCJson.intOf(d[K.result]) ?? -1
        if result == 0 { return .ok }
        if result >= 1 {
            let msg = PCJson.stringify(d[K.codeMsg])
            if !msg.isEmpty { return .rejected(msg) }
        }
        return .pending
    }

    // MARK: - 行程（端点面，解析在 PCTrips）

    func tripsOneDay(date: String) async throws -> [[String: Any]] {
        let d = try await command(path: PCK.pTrips,
                                  pairs: [(K.searchDate, date),
                                          (K.userId, session.dtspUserId),
                                          (K.vin, session.vin)],
                                  timeout: .long)
        return (d[K.dataList] as? [[String: Any]]) ?? []
    }

    func tripSwitchData() async throws -> [String: Any] {
        try await command(path: PCK.tripSwitchDataPath,
                          pairs: [(K.userId, session.dtspUserId), (K.vin, session.vin)])
    }

    func tripSwitchOperate(on: Bool) async throws -> [String: Any] {
        try await command(path: PCK.tripSwitchOperatePath,
                          pairs: [(K.userId, session.dtspUserId), (K.vin, session.vin),
                                  (K.switchState, on ? 1 : 0)])
    }
}
