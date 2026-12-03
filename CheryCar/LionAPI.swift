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
///   锁）、行程按日接口、uaas 令牌核验。
/// - v165 起接入其余 vc 控制（发动机/车窗/空调/座椅/天窗/
///   寻车/尾门/方向盘加热）：路径与字段名源自 CheryControl
///   包内控制目录——其自述来源是官方安卓 App 3.7.4 序列化器
///   的反编译还原，与本线已实证的信封/签名/通用字段
///   （clientType/vin/seq）完全同构；但目录逐条标注未实测，
///   各 controlType 的方向语义按本线已实证的 lockType 与
///   A 线命令枚举类推，属「结构确证、方向待实车验证」一级，
///   与锁车的方向（抓包时间线实证）不是同一证据等级。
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
    /// true/false，不加引号不编码（与离线复算脚本同口径）。
    /// v185 补数组：官方签名器（hajirui CherySign 字节码确证）
    /// 是递归展平——数组元素各自展平后以 & 拼接、挂在同一个
    /// key= 之后（单元素 [0] 即 "0"）；此前无调用方传数组、
    /// 落 String(describing:) 兜底（"[0]" 是错的），权限请求
    /// 的 authType 是第一个数组载荷。标量口径一字未动
    private static func signFormat(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let b = v as? Bool { return b ? "true" : "false" }
        if let n = v as? NSNumber { return n.stringValue }
        if let a = v as? [Any] { return a.map { signFormat($0) }.joined(separator: "&") }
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

    // MARK: - 权限表（v185 按车能力集）

    /// 拉本车权限表（ASC 线）：POST /asd/v1/baseData/vehicle
    /// /permissions，载荷逐字对齐**官方 App 抓包原文**
    /// （capture-a9l-owner 8605_9134/9135）：{channelCode:
    /// "chery", authType: [1], vin, vehicleTypeId: <列表项
    /// vehicleId>, tid: <asdId>}。响应 {code: "000000",
    /// body: "<字符串化的叶子条目数组>"}，id 为字符串。
    /// v185 的教训：载荷曾按 hajirui 的派生口径发
    /// authType=[autMethod 拆出的 0] 且漏了 channelCode 与
    /// tid。v186 按抓包真值修正，并返回脱敏诊断摘要（见
    /// PermissionFetchResult）。走既有头签名请求（authType
    /// 数组的签名展平见 signFormat）。成功（code 000000）
    /// 且条目非空才带回 id 集；其余一律 ids=nil（上层按
    /// 「没表」fail-closed 处理）
    static func fetchPermissionIds(_ sess: Session) async -> PermissionFetchResult {
        guard !sess.vehicleId.isEmpty else {
            return PermissionFetchResult(ids: nil, summary: "ASC 未请求：vehicleId 缺失")
        }
        do {
            let json = try await request(sess, path: K.ascPermissionsPath) { _ in
                [(K.channelCode, K.chery),
                 (K.tid, sess.asdId),
                 (K.vin, sess.vin),
                 (K.vehicleTypeId, sess.vehicleId),
                 (K.authType, Capabilities.roleTypeList)]
            }
            let code = stringify(json[K.code])
            let shape = Capabilities.shapeSummary(json[K.body])
            guard code == "000000" else {
                return PermissionFetchResult(
                    ids: nil, summary: "ASC 失败：code=\(code)，body=\(shape)")
            }
            let ids = Capabilities.collectPermissionIds(from: json)
            guard !ids.isEmpty else {
                return PermissionFetchResult(
                    ids: nil, summary: "ASC 失败：code=\(code)，body=\(shape)，条目 0")
            }
            return PermissionFetchResult(
                ids: ids, summary: "ASC 成功：code=\(code)，body=\(shape)，条目 \(ids.count)")
        } catch {
            let msg = (error as? APIError)?.message ?? error.localizedDescription
            return PermissionFetchResult(
                ids: nil, summary: "ASC 异常：\(String(msg.prefix(80)))")
        }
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

    /// vc 控制通用发送（v165）：所有 /asc/v1/vc/* 接口共用同一
    /// 信封——{clientType: "1", vin, seq} + 各自动作字段（锁车
    /// 抓包实证的形状）。响应 code 口径全线一致：A00079 = 已
    /// 受理（不代表已执行，需状态比对确认的走 vcAndConfirm）；
    /// A00082 = 有指令正在下发；其余原样呈现服务端 message
    static func vc(_ sess: Session, path: String, jtwToken: String?,
                   fields: [(String, Any)]) async throws {
        let json = try await request(sess, path: path, jtwToken: jtwToken) { ts in
            [(K.clientType, "1"), (K.vin, sess.vin),
             (K.seq, "\(seqGuid)-\(ts)")] + fields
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

    /// vc 发送 + 状态轮询确认：受理后 2 秒一轮拉实时状态，
    /// check 命中即返回该帧车况（与 lockAndConfirm 同口径，
    /// 上限 10 轮）；超限未命中 → 抛「执行结果未确认」，不假报
    static func vcAndConfirm(_ sess: Session, path: String, jtwToken: String?,
                             fields: [(String, Any)],
                             check: ([String: Any]) -> Bool) async throws -> [String: Any] {
        wakeupIfNeeded(sess)
        try await vc(sess, path: path, jtwToken: jtwToken, fields: fields)
        for _ in 0..<10 {
            await CheryAPI.sleep(ms: 2000)
            if let cond = try? await getCondition(sess), check(cond) {
                return cond
            }
        }
        throw APIError(message: "执行结果未确认")
    }

    /// vc 锁车接口（载荷 clientType: "1"、
    /// lockType: "0"=上锁 / "1"=解锁、vin、seq；抓包实证）
    static func lockControl(_ sess: Session, lock: Bool, jtwToken: String?) async throws {
        try await vc(sess, path: K.ascLockControlPath, jtwToken: jtwToken,
                     fields: [(K.lockType, lock ? "0" : "1")])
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

    // MARK: - vc 其余控制（v165，目录参数 + 类推方向，待实车验证）

    /// 发动机：engineControl {controlType: "1"=启动 / "0"=熄火
    /// （按 lockType 与 A 线 engineState 的 1=启动类推），
    /// times = 15 分钟（整数，与 A 线 engineTime 同义）。
    /// 确认看 engineState：启动 = 非空且非 "0"，熄火 = "0"
    static func engine(_ sess: Session, start: Bool, jtwToken: String?) async throws -> [String: Any] {
        try await vcAndConfirm(sess, path: K.ascEngineControlPath, jtwToken: jtwToken,
                               fields: [(K.controlType, start ? "1" : "0"),
                                        (K.times, 15)]) { cond in
            let es = stringify(cond[K.engineState])
            return start ? (!es.isEmpty && es != "0") : (es == "0")
        }
    }

    /// 车窗：windowControl {controlType}——目录观测值 0/1/2，
    /// 其中 2=通风 有二手参数表背书；0=关闭、1=全开按枚举序
    /// 类推。确认看四窗齐达目标四态（v171 跨车型统一判定
    /// AppStore.windowPose：statusTarget 仍传 A 线基准值
    /// "1"通风/"3"全开/"2"关闭，在此映射为目标态——报开度码
    /// 10…15 的车型旧实现永远确认不到）
    static func window(_ sess: Session, controlType: String, statusTarget: String,
                       jtwToken: String?) async throws -> [String: Any] {
        let keys = [K.frontLeftWindowState, K.frontRightWindowState,
                    K.backLeftWindowState, K.backRightWindowState]
        let goal: AppStore.WindowPose = statusTarget == "1" ? .ventilating
            : (statusTarget == "3" ? .opened : .closed)
        return try await vcAndConfirm(sess, path: K.ascWindowControlPath, jtwToken: jtwToken,
                                      fields: [(K.controlType, controlType)]) { cond in
            keys.allSatisfy { AppStore.windowPose(stringify(cond[$0])) == goal }
        }
    }

    /// 天窗：skylightControl {skylightType: "0"（天窗本体，
    /// 遮阳帘是独立接口）, controlType}——controlType 与 A 线
    /// 天窗命令同值域类推（"1"=打开 / "2"=翘起 / "0"=关闭）。
    /// 确认改走跨车型统一三态判定（v171，AppStore.sunroofPose）：
    /// 旧实现只认 operate 打开 ="7"，停在 3/6 或只报 state 字段
    /// 的车型永远确认不到、按钮也不切换
    static func sunroof(_ sess: Session, op: String, jtwToken: String?) async throws -> [String: Any] {
        let goal: AppStore.SunroofPose = op == "1" ? .opened : (op == "2" ? .tilted : .closed)
        return try await vcAndConfirm(sess, path: K.ascSkylightControlPath, jtwToken: jtwToken,
                                      fields: [(K.skylightType, "0"),
                                               (K.controlType, op)]) { cond in
            AppStore.sunroofPose(op: stringify(cond[K.sunroofOperateState]),
                                 st: stringify(cond[K.sunroofState])) == goal
        }
    }

    /// 空调：airControl——airType 与 airControlType 目录观测值
    /// 都是 0/1，本端两字段同值发送（开 "1" / 关 "0"），温度
    /// 随开命令带目标温度、关命令传 "0"（与 A 线口径一致）；
    /// extra 承载前除霜 / 空气净化 / 快速加热等联动字段。
    /// 空调状态在 NTSP 车况里的表示未实证 → 受理即成功口径，
    /// 不做状态比对（与寻车同级）
    static func air(_ sess: Session, on: Bool, temperature: String,
                    extra: [(String, Any)] = [], jtwToken: String?) async throws {
        var fields: [(String, Any)] = [(K.airType, on ? "1" : "0"),
                                       (K.airControlType, on ? "1" : "0"),
                                       (K.temperature, temperature)]
        fields.append(contentsOf: extra)
        try await vc(sess, path: K.ascAirControlPath, jtwToken: jtwToken, fields: fields)
    }

    /// 座椅（加热/通风）：seatControl 独立接口，字段与 airControl
    /// 内的座椅字段同名（mSeatHeating 等）；取值按 A 线类推
    /// 开 "2" / 关 "0"。受理即成功口径
    static func seat(_ sess: Session, fields: [(String, Any)], jtwToken: String?) async throws {
        try await vc(sess, path: K.ascSeatControlPath, jtwToken: jtwToken, fields: fields)
    }

    /// 寻车：findCar {controlType: 1（整数，目录标必填）}。
    /// 受理即成功（与 A 线同口径，不轮询）
    static func findCar(_ sess: Session, jtwToken: String?) async throws {
        try await vc(sess, path: K.ascFindCarPath, jtwToken: jtwToken,
                     fields: [(K.controlType, 1)])
    }

    /// 电动尾门：tailgateControl {controlType: "1"=开 / "0"=关
    /// （按 lockType 的 1=打开动作类推）}。受理即成功口径
    static func tailgate(_ sess: Session, open: Bool, jtwToken: String?) async throws {
        try await vc(sess, path: K.ascTailgateControlPath, jtwToken: jtwToken,
                     fields: [(K.controlType, open ? "1" : "0")])
    }

    /// 方向盘加热：steeringWheelControl {controlType:
    /// "1"=开 / "0"=关}。受理即成功口径
    static func steeringWheel(_ sess: Session, on: Bool, jtwToken: String?) async throws {
        try await vc(sess, path: K.ascSteeringWheelControlPath, jtwToken: jtwToken,
                     fields: [(K.controlType, on ? "1" : "0")])
    }

    /// 哨兵模式（v184）：sentinel/mode {controlType: 1 / 0 整数}
    /// ——路径与参数型别由 hajirui FULL-DIG §3 的 Lion CommandPlan
    /// 确证（其期望回读谓词同为「哨兵已开/已关」）；确认走状态
    /// 轮询比对 rt/data 的 sentinelMode（"1"=开，FULL-DIG §4.1
    /// Lion 映射器同口径），与本线 vcAndConfirm 同口径。防盗提醒
    /// 在 Lion 侧只有 theftAlarm/setSwitch 路径字符串、参数未确证
    /// （FULL-DIG §2.2 载荷栏为空），本线不接（见 Store 注释）
    static func sentinel(_ sess: Session, on: Bool, jtwToken: String?) async throws -> [String: Any] {
        try await vcAndConfirm(sess, path: K.ascSentinelModePath, jtwToken: jtwToken,
                               fields: [(K.controlType, on ? 1 : 0)]) { cond in
            stringify(cond[K.sentinelMode]) == (on ? "1" : "0")
        }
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
            // v171：NTSP 行程速度是真实 km/h 的十分之一（2026-12-01
            // A9L 抓包 56 条记录全验：avgSpeed/maxSpeed 原样显示只有
            // 真实值 1/10）。以同条 avgSpeed 的量级定标：avg 原始值
            // ≤15 判定为十分之一量级——avg ×10；max 同量级 ×10，
            // max 原始值异常大（>30）反向 ÷10。
            // v173 哨兵守卫（8 PRO 抓包复核）：maxSpeed 原始值
            // 468.3 在多趟行程里一字不差地重复、且其中一趟 ÷10
            // 后（46.8）比该趟均速（61.1）还低——是平台常量占位、
            // 不是速度，按缺失处理；归一化后 >300 或低于均速的
            // 同理（TripsView 对空值自动不显示最高速）
            if let avg = Double(stringify(rec[K.avgSpeed])), avg <= 15 {
                let avgN = avg * 10
                r[K.avgSpeed] = Self.fmtSpeed(avgN)
                if let mx = Double(stringify(rec[K.maxSpeed])) {
                    let mxN = mx <= 30 ? mx * 10 : mx / 10
                    if mx == 468.3 || mxN > 300 || mxN < avgN {
                        r.removeValue(forKey: K.maxSpeed)
                    } else {
                        r[K.maxSpeed] = Self.fmtSpeed(mxN)
                    }
                }
            }
            return r
        }
    }

    /// 最近一趟行程详情（v183）：载荷只有 vin（hajirui 1.0.4 未混淆
    /// 版反编译确证，其 LionClient.driveRecordLastDetail 的请求体
    /// 即 vinOnly）。响应 body 里其映射器实际读取的字段只有
    /// mileage 与 points（轨迹点），另以 distance / consumeTime
    /// 兜底时长与里程——**不读任何车速字段**，故本接口补不了
    /// 最高车速，只用于给按日记录补轨迹点（见 Store.loadTrips
    /// 的里程同一性合并）。补数性质：任何失败返回 nil，不挡
    /// 按日行程主流程
    static func fetchLastTripDetail(_ sess: Session) async -> [String: Any]? {
        guard let json = try? await request(sess, path: K.asdDriveRecordLastDetailPath) { _ in
            [(K.vin, sess.vin)]
        }, stringify(json[K.code]) == "000000",
        let body = json[K.body] as? [String: Any] else { return nil }
        return body
    }

    /// 速度归一化后的显示串（一位小数，整数去掉 .0，与 A 线原始
    /// 串风格一致，如 "24" / "35.5"）
    private static func fmtSpeed(_ v: Double) -> String {
        let s = String(format: "%.1f", v)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }
}
