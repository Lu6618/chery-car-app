import Foundation

/// Lion 通道会话（v189）：头签名请求要的四件套 + 可选的
/// 车控票据（PIN 通过后注入，作 x-Rc-Pwd 头）
struct PCLionSession {
    let userId: String
    let sdkToken: String
    let vin: String
    let platform: Int
    var jtwToken: String?

    init(creds: StoredCredentials, jtwToken: String? = nil) {
        self.userId = creds.userId
        self.sdkToken = creds.sdkToken
        self.vin = creds.vin
        self.platform = creds.platform
        self.jtwToken = jtwToken
    }
}

/// Lion 响应（v189，hajirui LionReply 口径）：{code, body, msg}
/// 的整包；body 可能是对象/数组/字符串化 JSON，调用方按接口取
struct PCLionReply {
    let code: String
    let body: Any?
    let json: [String: Any]
    let bodyText: String

    var bodyObject: [String: Any]? { body as? [String: Any] }

    /// 服务端消息原文（msg 优先，其次 message）
    var serverMessage: String {
        let m = PCJson.stringify(json[K.msg])
        return m.isEmpty ? PCJson.stringify(json[K.message]) : m
    }

    func describe() -> String {
        serverMessage.isEmpty ? "code=\(code)" : "\(serverMessage)（code=\(code)）"
    }
}

/// Lion 通道客户端（v189，hajirui LionClient 的 Swift 移植）：
/// 基址 app-lioncloud；每请求带头签名——载荷 = body 字段按 key
/// 升序 `k=v&…` + `&secretKey=<常量>` + `&nonce=` + `&timestamp=`
/// + `&x-App-Id=chery`，sign = UPPER(Base64(HMAC-SHA256))；
/// 常量与我方既有 K.ascSecret 同值（SDK 内置公开常量）。
/// 头集按 FULL-DIG §1.1：userId / Authorization(=sdkToken) /
/// x-sermant-group:"" / x-App-Id: chery / x-App-Sys: Android /
/// timestamp / nonce / sign / 可选 x-Rc-Pwd。设备相关的
/// x-App-Sys-Version / x-Mobile-Model 无 iOS 对应值，不发
/// （现行实现同样不发、已实车验证）。
final class PCLionClient {
    let session: PCLionSession
    /// wakeup 进程级按 VIN 去重（客户端实例每次调用新建，
    /// 实例标记会失效——v188 的 LionAPI 是单例语义，这里对齐）
    private static var wokenVINs = Set<String>()
    private static let wokenLock = NSLock()
    private var woken: Bool {
        get {
            Self.wokenLock.lock(); defer { Self.wokenLock.unlock() }
            return Self.wokenVINs.contains(session.vin)
        }
        set {
            Self.wokenLock.lock(); defer { Self.wokenLock.unlock() }
            if newValue { Self.wokenVINs.insert(session.vin) }
            else { Self.wokenVINs.remove(session.vin) }
        }
    }
    /// 退出登录时清（换账号/换车按新 VIN 再发一次）
    static func resetWakeup() {
        wokenLock.lock(); defer { wokenLock.unlock() }
        wokenVINs.removeAll()
    }

    init(session: PCLionSession) {
        self.session = session
    }

    // MARK: - 签名

    /// 签名载荷里的值格式：字符串原样、数字十进制、布尔
    /// true/false；数组递归展平以 & 拼接（CherySign 字节码
    /// 口径，与 v185 修正后的现行实现一致）
    static func signFormat(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let b = v as? Bool { return b ? "true" : "false" }
        if let n = v as? NSNumber { return n.stringValue }
        if let a = v as? [Any] { return a.map { signFormat($0) }.joined(separator: "&") }
        if let d = v as? [String: Any] {
            return d.keys.sorted().map { "\($0)=\(signFormat(d[$0]!))" }.joined(separator: "&")
        }
        return String(describing: v)
    }

    static func makeSign(pairs: [(String, Any)], nonce: String, timestamp: String) -> String {
        let sorted = pairs.sorted { $0.0 < $1.0 }
        var payload = sorted.map { "\($0.0)=\(signFormat($0.1))" }.joined(separator: "&")
        payload += "&\(K.secretKey)=\(K.ascSecret)"
        payload += "&\(K.nonce)=\(nonce)"
        payload += "&\(K.timestamp)=\(timestamp)"
        payload += "&\(K.xAppId)=\(K.chery)"
        return PCCrypto.hmacSHA256Base64Upper(key: K.ascSecret, message: payload)
    }

    // MARK: - 基础请求

    /// 带头签名的 POST；makePairs 收到本次 timestamp（vc 的
    /// seq 后缀须与头 timestamp 同值）。返回整包 reply，业务
    /// code 由调用方判定
    func data(_ path: String, timeout: PCHttpTimeout = .standard,
              makePairs: (String) -> [(String, Any)]) async throws -> PCLionReply {
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let pairs = makePairs(timestamp)
        return try await dataWithNonce(path, timeout: timeout, timestamp: timestamp, pairs: pairs)
    }

    private func dataWithNonce(_ path: String, timeout: PCHttpTimeout,
                               timestamp: String, pairs: [(String, Any)]) async throws -> PCLionReply {
        let nonce = PCCrypto.randomId(32)
        var headers: [String: String] = [
            "Content-Type": "application/json; charset=UTF8",
            "User-Agent": PCK.okhttpUA,
            K.userid: session.userId,
            K.authorization: session.sdkToken,
            PCK.sermantGroup: "",
            K.xAppId: K.chery,
            PCK.xAppSys: PCK.androidValue,
            K.timestamp: timestamp,
            K.nonce: nonce,
            K.signKey: Self.makeSign(pairs: pairs, nonce: nonce, timestamp: timestamp),
        ]
        if let jtw = session.jtwToken, !jtw.isEmpty {
            headers[K.xRcPwd] = jtw
        }
        let r = try await PCHttp.request("\(PCK.lionHost)\(path)", method: "POST",
                                         headers: headers, body: PCJson.ordered(pairs),
                                         timeout: timeout)
        guard let json = r.json else {
            throw PCError(message: "lioncloud HTTP \(r.status): \(PCJson.short(r.text, 220))")
        }
        return PCLionReply(code: PCJson.stringify(json[K.code]),
                           body: json[K.body], json: json, bodyText: r.text)
    }

    /// 要求 code == "000000" 并返回 body 对象；否则抛服务端消息
    func object(_ path: String, timeout: PCHttpTimeout = .standard,
                makePairs: (String) -> [(String, Any)]) async throws -> [String: Any] {
        let reply = try await data(path, timeout: timeout, makePairs: makePairs)
        guard reply.code == "000000" else {
            throw PCError(message: reply.serverMessage.isEmpty
                ? "请求失败 code=\(reply.code)" : reply.serverMessage)
        }
        guard let obj = reply.bodyObject else {
            throw PCError(message: "响应缺少 body")
        }
        return obj
    }

    // MARK: - 会话核验

    /// uaas 令牌核验（官方 App 登录后在 lioncloud 侧先行一步；
    /// 成败不阻塞，吞错）
    func verifyToken() async {
        _ = try? await data(PCK.uaasVerifyTokenPath) { _ in
            [(PCK.userToken, session.sdkToken), (K.channelCode, K.chery)]
        }
    }

    // MARK: - 状态

    /// 实时状态：他的请求体只有 {vin}（FULL-DIG §2.2 字节码
    /// 确证）。响应 body 即车况对象；归一化两处（与现行实现
    /// 一致）：座椅类字段值 "65535" 是无此配置哨兵、剔除；
    /// avgFuel 与 averageFuel 双键并存、mapper 双读
    func realtimeData() async throws -> [String: Any] {
        let body = try await object(K.asdRtDataPath) { _ in
            [(K.vin, session.vin)]
        }
        var mapped: [String: Any] = [:]
        for (k, v) in body {
            if k.contains("Seat"), PCJson.stringify(v) == "65535" { continue }
            mapped[k] = v
        }
        return mapped
    }

    /// 车库车辆列表（/asd/vehicleManage/v1/x3/vehicleList）：
    /// 按 VIN 合并 vehicleId/standardName/licensenum/platform
    /// 进车辆简表（他的 Garage 口径）。返回 body 原始对象，
    /// 合并动作在 PCAuth 侧做
    func vehicleList() async throws -> [String: Any] {
        try await object(PCK.lionVehicleListPath) { _ in
            [(K.vin, session.vin)]
        }
    }

    // MARK: - 权限表

    /// 拉本车权限表（Lion 线）：他的构造——POST permissions，
    /// 体由 permissionsBody(vin, vehicleId, roleTypes) 拼：
    /// {vin, vehicleId, roleTypes}（FULL-DIG §2.2）。成功
    /// （code 000000）且条目数 ≥ 可信下限才带回 id 集；其余
    /// 一律 ids=nil（上层 fail-closed）
    func permissions(vehicleId: String, roleTypes: [Int]) async -> PCPermissionFetchResult {
        guard !vehicleId.isEmpty else {
            return PCPermissionFetchResult(ids: nil, summary: "Lion 未请求：vehicleId 缺失")
        }
        do {
            let reply = try await data(PCK.ascPermissionsPath) { _ in
                [(K.vin, session.vin),
                 (PCK.vehicleId, vehicleId),
                 (PCK.roleTypes, roleTypes)]
            }
            let shape = PCCapabilities.shapeSummary(reply.body)
            guard reply.code == "000000" else {
                return PCPermissionFetchResult(
                    ids: nil, summary: "Lion 失败：code=\(reply.code)，body=\(shape)")
            }
            let ids = PCCapabilities.collectPermissionIds(from: reply.json)
            guard ids.count >= PCCapabilities.minPlausibleEntries else {
                return PCPermissionFetchResult(
                    ids: nil, summary: "Lion 失败：code=\(reply.code)，body=\(shape)，条目 \(ids.count) 不足可信下限")
            }
            return PCPermissionFetchResult(
                ids: ids, summary: "Lion 成功：code=\(reply.code)，body=\(shape)，条目 \(ids.count)")
        } catch {
            let msg = (error as? PCError)?.message ?? error.localizedDescription
            return PCPermissionFetchResult(
                ids: nil, summary: "Lion 异常：\(String(msg.prefix(80)))")
        }
    }

    // MARK: - 唤醒

    /// vc 唤醒：每个客户端实例首次控制/刷新前发一次（官方
    /// App 进车辆页发一次）。iccid/sn 缺失时不发（载荷凑不齐
    /// 宁可不发）；失败不抛
    func wakeupIfNeeded(iccid: String, sn: String) async {
        guard !woken, !iccid.isEmpty, !sn.isEmpty else { return }
        woken = true
        _ = try? await data(K.ascWakeupPath) { ts in
            [(K.clientType, 1), (K.vin, session.vin),
             (K.seq, "\(session.vin)-\(ts)"),
             (PCK.iccid, iccid), (PCK.sn, sn)]
        }
    }

    // MARK: - 控制

    /// vc 控制通用发送：{clientType: 1(Int), vin, seq} + 动作
    /// 字段（FULL-DIG §3.2 的 common 形状）。受理码 A00079；
    /// 其余抛服务端消息原文。返回本次 seq 供结果轮询
    @discardableResult
    func control(path: String, fields: [(String, Any)]) async throws -> String {
        var sentSeq = ""
        let reply = try await data(path) { ts in
            let seq = "\(session.vin)-\(ts)"
            sentSeq = seq
            return [(K.clientType, 1), (K.vin, session.vin), (K.seq, seq)] + fields
        }
        guard reply.code == "A00079" || reply.code == "000000" else {
            throw PCError(message: reply.serverMessage.isEmpty
                ? "车辆拒绝了指令 code=\(reply.code)" : reply.serverMessage)
        }
        return sentSeq
    }

    /// 控制结果查询：POST /asd/v1/vehicle/control/result
    /// {vin, seq}（他的 terminalOf 在此响应上判定）
    func controlResult(seq: String) async throws -> PCLionReply {
        try await data(PCK.lionControlResultPath) { _ in
            [(K.vin, session.vin), (K.seq, seq)]
        }
    }

    // MARK: - 行程（端点面，解析在 PCTrips）

    func driveDates() async throws -> PCLionReply {
        try await data(PCK.lionDriveDatesPath) { _ in [(K.vin, session.vin)] }
    }

    func driveDay(date: String) async throws -> PCLionReply {
        try await data(PCK.asdDriveRecordDayPath) { _ in
            [(K.vin, session.vin), (PCK.dateField, date)]
        }
    }

    func driveLast() async throws -> PCLionReply {
        try await data(PCK.lionDriveLastPath) { _ in [(K.vin, session.vin)] }
    }

    func driveLastDetail() async throws -> PCLionReply {
        try await data(PCK.asdDriveRecordLastDetailPath) { _ in [(K.vin, session.vin)] }
    }

    func driveState() async throws -> PCLionReply {
        try await data(PCK.lionDriveStatePath) { _ in [(K.vin, session.vin)] }
    }

    func driveSet(on: Bool) async throws -> PCLionReply {
        try await data(PCK.lionDriveSetPath) { _ in
            [(K.vin, session.vin), (K.switchState, on ? 1 : 0)]
        }
    }

    // MARK: - 定位 / 检测 / 防盗（端点面，第一步供定位页与状态读）

    /// 请求定位：/asc/v1/vc/vehicleLocation {clientType: 1,
    /// seq, vin, timeout}（他的 requestLocation 字节码形状）
    func requestLocation(timeoutSec: Int = 10) async throws -> [String: Any] {
        try await object(PCK.ascVehicleLocationPath) { ts in
            [(K.clientType, 1), (K.seq, "\(session.vin)-\(ts)"),
             (K.vin, session.vin), (PCK.timeoutField, timeoutSec)]
        }
    }

    /// 车辆定位（静态）：/asd/v1/vehicle/location {vin, timeout}
    func vehicleLocation(timeoutSec: Int = 10) async throws -> PCLionReply {
        try await data(PCK.lionLocationPath) { _ in
            [(K.vin, session.vin), (PCK.timeoutField, timeoutSec)]
        }
    }
}
