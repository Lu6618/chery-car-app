import Foundation

/// Zhiyun 通道会话（v190，hajirui ZhiyunSession）：deviceId
/// 我方生成并随凭据落盘；globalId 是 105 登录第二段换来的
/// 会话标识，业务服务码（911/970/972）靠它鉴权
struct PCZhiyunSession: Equatable {
    var deviceId: String = ""
    var globalId: String = ""

    init(creds: StoredCredentials) {
        deviceId = creds.zhiyunDeviceId
        globalId = creds.zhiyunGlobalId
    }

    init(deviceId: String, globalId: String) {
        self.deviceId = deviceId
        self.globalId = globalId
    }
}

/// Zhiyun 响应（v190，hajirui ZhiyunReply 口径）：ok 以
/// resultCode == "0200" 判定；失败带 kind 四分类
/// AUTH / NETWORK / PROTOCOL / INVALID 与 resultMsg 原文
struct PCZhiyunReply {
    enum Kind: Equatable {
        case ok, auth, network, protocolFailure, invalid
    }

    let kind: Kind
    let resultCode: String
    let message: String
    let data: Any?
    let json: [String: Any]

    var ok: Bool { kind == .ok }
    var dataObject: [String: Any]? { data as? [String: Any] }

    /// 用户可见文案（他的口径：网络失败固定「网络不可用」，
    /// 其余失败优先 resultMsg，缺失回退「智云请求失败」）
    var displayMessage: String {
        if kind == .network { return "网络不可用" }
        return message.isEmpty ? "智云请求失败" : message
    }

    static func failure(_ kind: Kind, message: String) -> PCZhiyunReply {
        PCZhiyunReply(kind: kind, resultCode: "", message: message, data: nil, json: [:])
    }
}

/// Zhiyun 通道客户端（v190，hajirui ZhiyunClient 的 Swift
/// 移植）：老款 T15 的 command.do 服务码协议——单一端点
/// POST，信封 {requestId, version:"0300", businessId:"100",
/// globalId, serviceType, data}，**无签名**；头只有
/// Content-Type / Accept / User-Agent("Android Device")。
/// 服务码：900 车辆 / 911 车况 / 920 发短信 / 921 短信登录 /
/// 105 登录第二段 / 107 设备码 / 108 设备校验 / 970 提交
/// 控制 / 972 权限。登录类服务（920/921/105/107）允许无会话
/// 调用；业务类（911/970/972）globalId 为空先行 AUTH 失败
final class PCZhiyunClient {
    let session: PCZhiyunSession

    init(session: PCZhiyunSession) {
        self.session = session
    }

    private static let phoneRegex = "^[0-9]{11}$"
    private static let codeRegex = "^[0-9]{4,8}$"
    private static let pinRegex = "^[0-9]+$"

    static func isValidPhone(_ s: String) -> Bool {
        s.range(of: phoneRegex, options: .regularExpression) != nil
    }

    static func isValidCode(_ s: String) -> Bool {
        s.range(of: codeRegex, options: .regularExpression) != nil
    }

    // MARK: - 基础调用

    func call(serviceType: String, data: [(String, Any)],
              allowWithoutSession: Bool = false) async -> PCZhiyunReply {
        if !allowWithoutSession, session.globalId.isEmpty {
            return .failure(.auth, message: "智云会话未登录")
        }
        let requestId = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let pairs: [(String, Any)] = [
            ("requestId", requestId),
            ("version", "0300"),
            ("businessId", "100"),
            ("globalId", session.globalId),
            ("serviceType", serviceType),
            ("data", PCJson.orderedObject(data)),
        ]
        do {
            let r = try await PCHttp.request(
                PCK.zhiyunEndpoint, method: "POST",
                headers: ["Content-Type": "application/json",
                          "Accept": "application/json",
                          "User-Agent": "Android Device"],
                body: PCJson.ordered(pairs))
            guard let json = r.json else {
                return .failure(.protocolFailure, message: "智云响应不是 JSON 对象")
            }
            return Self.parse(json)
        } catch {
            return .failure(.network, message: "网络不可用")
        }
    }

    static func parse(_ json: [String: Any]) -> PCZhiyunReply {
        let code = PCJson.stringify(json["resultCode"])
        guard !code.isEmpty else {
            return PCZhiyunReply(kind: .protocolFailure, resultCode: "",
                                 message: "智云响应缺少 resultCode",
                                 data: json["data"], json: json)
        }
        return PCZhiyunReply(kind: code == "0200" ? .ok : .protocolFailure,
                             resultCode: code,
                             message: PCJson.stringify(json["resultMsg"]),
                             data: json["data"], json: json)
    }

    // MARK: - 车辆（900）

    /// 车辆列表：data.vehicleList[] → 车辆简表（platform 恒 3）
    func vehicles() async -> (vehicles: [StoredVehicle], reply: PCZhiyunReply) {
        let reply = await call(serviceType: "900", data: [])
        guard reply.ok else { return ([], reply) }
        guard let data = reply.dataObject,
              let list = data["vehicleList"] as? [[String: Any]] else {
            return ([], .failure(.protocolFailure, message: "智云车辆列表缺少 vehicleList"))
        }
        return (PCZhiyunVehicleParser.parse(list), reply)
    }

    // MARK: - 车况（911）

    /// 车况：data 必须存在且 data.vin 与目标 VIN 一致（他的
    /// 双重校验原文）；成功返回 data 对象
    func vehicleState(vin: String) async -> PCZhiyunReply {
        if vin.isEmpty { return .failure(.invalid, message: "VIN 不能为空") }
        let reply = await call(serviceType: "911", data: [("vin", vin)])
        guard reply.ok else { return reply }
        guard let data = reply.dataObject else {
            return .failure(.protocolFailure, message: "智云车况响应缺少 data")
        }
        if PCJson.stringify(data["vin"]) != vin {
            return .failure(.protocolFailure, message: "车况响应的 VIN 与目标车辆不一致")
        }
        return reply
    }

    // MARK: - 登录（920 / 921 / 105）

    /// 发送登录短信：{appName:"0", telephone, type:"7"}
    func sendLoginCode(phone: String) async -> PCZhiyunReply {
        guard Self.isValidPhone(phone) else {
            return .failure(.invalid, message: "手机号需为 11 位数字")
        }
        return await call(serviceType: "920",
                          data: [("appName", "0"), ("telephone", phone), ("type", "7")],
                          allowWithoutSession: true)
    }

    /// 短信登录两段：921 {telephone, type:"7", validateCode}
    /// 校验 → 105 {telephone, validateCode, appName:"0",
    /// appType:"0", deviceId, token=deviceId} 换 globalId
    /// （105 响应根上读 globalId，缺失即失败）
    func login(phone: String, code: String) async -> PCZhiyunReply {
        guard Self.isValidPhone(phone) else {
            return .failure(.invalid, message: "手机号需为 11 位数字")
        }
        guard Self.isValidCode(code) else {
            return .failure(.invalid, message: "验证码需为 4–8 位数字")
        }
        let first = await call(serviceType: "921",
                               data: [("telephone", phone), ("type", "7"),
                                      ("validateCode", code)],
                               allowWithoutSession: true)
        guard first.ok else { return first }
        let second = await call(serviceType: "105",
                                data: [("telephone", phone), ("validateCode", code),
                                       ("appName", "0"), ("appType", "0"),
                                       ("deviceId", session.deviceId),
                                       ("token", session.deviceId)],
                                allowWithoutSession: true)
        guard second.ok else { return second }
        let globalId = PCJson.stringify(second.json["globalId"])
        guard !globalId.isEmpty else {
            return .failure(.protocolFailure, message: "智云登录响应缺少 globalId")
        }
        return PCZhiyunReply(kind: .ok, resultCode: second.resultCode,
                             message: second.message,
                             data: ["globalId": globalId], json: second.json)
    }

    // MARK: - 设备校验（107 / 108）

    /// 请求设备验证码：{appName:"0", loginName, loginMethod:"2"}
    func sendDeviceCode(phone: String) async -> PCZhiyunReply {
        guard Self.isValidPhone(phone) else {
            return .failure(.invalid, message: "手机号需为 11 位数字")
        }
        return await call(serviceType: "107",
                          data: [("appName", "0"), ("loginName", phone),
                                 ("loginMethod", "2")],
                          allowWithoutSession: true)
    }

    /// 校验设备验证码：107 体 + {deviceId, validateCode}
    func verifyDevice(phone: String, code: String) async -> PCZhiyunReply {
        guard Self.isValidPhone(phone) else {
            return .failure(.invalid, message: "手机号需为 11 位数字")
        }
        guard Self.isValidCode(code) else {
            return .failure(.invalid, message: "验证码需为 4–8 位数字")
        }
        return await call(serviceType: "108",
                          data: [("appName", "0"), ("loginName", phone),
                                 ("loginMethod", "2"),
                                 ("deviceId", session.deviceId),
                                 ("validateCode", code)],
                          allowWithoutSession: true)
    }

    // MARK: - 控制提交（970）

    /// 提交控制：{vin, instruction, paras, passwordType:"2",
    /// safePasswd: SHA-256 小写 hex(PIN)}。PIN 必须纯数字
    /// （他的 hashZhiyunPin 口径）。注：passwordType 在字节码
    /// 骨架里出现 "2"/"0" 两值先后写入，按 FULL-DIG 定版 "2"
    func submit(vin: String, instruction: String, paras: [(String, Any)],
                pin: String) async -> PCZhiyunReply {
        if vin.isEmpty { return .failure(.invalid, message: "VIN 不能为空") }
        if instruction.isEmpty { return .failure(.invalid, message: "指令不能为空") }
        guard pin.range(of: Self.pinRegex, options: .regularExpression) != nil else {
            return .failure(.invalid, message: "车控密码需为数字")
        }
        return await call(serviceType: "970",
                          data: [("vin", vin), ("instruction", instruction),
                                 ("paras", PCJson.orderedObject(paras)),
                                 ("passwordType", "2"),
                                 ("safePasswd", PCCrypto.sha256HexLower(pin))])
    }

    // MARK: - 权限（972）

    /// 权限等价物：{vin, isBluetoothAuth: "0"/"1"}；响应交
    /// PCCapabilities 的递归收集 + 矩阵派生（他的 derive 分发
    /// 里 platform=3 落 LionPermissions 分支，与 Lion 同表）
    func permissions(vin: String, isBluetoothAuth: Bool = false) async -> PCZhiyunReply {
        if vin.isEmpty { return .failure(.invalid, message: "VIN 不能为空") }
        return await call(serviceType: "972",
                          data: [("vin", vin),
                                 ("isBluetoothAuth", isBluetoothAuth ? "1" : "0")])
    }
}

/// Zhiyun 车辆解析（v190，hajirui ZhiyunVehicleParser）：
/// 名称键序 vehicleName → carName → modelName → typeDesc，
/// 全空回退「我的智云车辆」；VIN 须合 17 位正则（不合跳过）；
/// engineType → powerType；airType / sunroofType 整数；
/// 温度域缺省 16.0 / 30.0 / 1.0；platform 恒 3
enum PCZhiyunVehicleParser {
    private static let nameKeys = ["vehicleName", "carName", "modelName", "typeDesc"]
    private static let vinRegex = "^[A-HJ-NPR-Z0-9]{17}$"

    static func parse(_ list: [[String: Any]]) -> [StoredVehicle] {
        list.compactMap { item in
            let vin = PCJson.stringify(item["vin"])
            guard vin.range(of: vinRegex, options: .regularExpression) != nil else { return nil }
            var v = StoredVehicle()
            v.vin = vin
            let name = nameKeys.lazy.map { PCJson.stringify(item[$0]) }.first { !$0.isEmpty }
            v.standardName = name ?? "我的智云车辆"
            v.vehicleName = v.standardName
            v.powerType = PCJson.intOf(item["engineType"])
            if let a = PCJson.intOf(item["airType"]) { v.airType = String(a) }
            if let s = PCJson.intOf(item["sunroofType"]) { v.sunroofType = String(s) }
            v.tempMin = PCJson.number(item["tempMin"]) ?? 16.0
            v.tempMax = PCJson.number(item["tempMax"]) ?? 30.0
            v.tempStep = PCJson.number(item["tempStep"]) ?? 1.0
            v.platform = 3
            v.modelLine = PCAuth.composeModelLine(vehicleName: v.vehicleName,
                                                  standardName: v.standardName)
            return v
        }
    }
}

/// Zhiyun 车况映射（v190，hajirui ZhiyunConditionMapper）：
/// flag() 把真值归一成 "1"/"0" 串再判；int() 经哨兵过滤；
/// 只填 {DoorLock, Climate, Odometer, FuelPercent,
/// RangeTotal, BatteryPercent, RangeEv, Location} 八组，
/// 其余 Snapshot 字段留空（他的映射子集）。油量键 oilSurplus
/// 在他的映射里恒以常量 101 判无效（百分比域外）→ 恒 nil
enum PCZhiyunMapper {
    static func snapshot(from data: [String: Any], vehicleId: String) -> PCSnapshot {
        var s = PCSnapshot()
        s.channel = .zhiyun
        s.vehicleId = vehicleId

        var raw: [String: String] = [:]
        for (k, v) in data { raw[k] = PCJson.stringify(v) }
        s.rawFields = raw

        func flag(_ key: String) -> String? {
            guard let v = data[key] else { return nil }
            if let b = v as? Bool { return b ? "1" : "0" }
            let t = PCJson.stringify(v)
            if t.isEmpty { return nil }
            if t == "1" || t.lowercased() == "true" { return "1" }
            if t == "0" || t.lowercased() == "false" { return "0" }
            return t
        }
        /// 哨兵过滤后的整数读数（与他的 WireNumber 口径对齐：
        /// 65535 / 异常大值视为无读数）
        func intValue(_ key: String) -> Double? {
            guard let d = PCJson.number(data[key]), d != 65535, abs(d) < 3.4e38 else { return nil }
            return d
        }

        if let dl = flag("doorLock") { s.doorsLocked = (dl == "0") }
        if let e = flag("engineState") { s.engineOn = (e == "1") }
        // 空调：与 Lion/Vck 同方言（airState "0" = 开）
        if let a = flag("airState") { s.climateOn = (a == "0") }

        s.odometerKm = intValue("odometer")
        // oilSurplus 在他的映射里恒判无效（常量 101 占位），
        // 油量不填——照他的口径，不另读
        s.fuelPercent = nil
        s.rangeTotal = intValue("mileageSurplus")
        s.batteryPercent = intValue("electricitySurplus") ?? intValue("soc")
        s.rangeEv = intValue("electricitymileage") ?? intValue("electricEnduranceMileage")

        if let la = coordinate(data, keys: ["latitude", "lat"]),
           let lo = coordinate(data, keys: ["longitude", "lon"]),
           !(la == 0 && lo == 0) {
            s.latitude = la
            s.longitude = lo
        }
        s.updatedAt = PCMapper.parseTime(PCJson.stringify(data["time"]))

        var present = Set<String>()
        if s.doorsLocked != nil { present.insert("doorsLocked") }
        if s.climateOn != nil { present.insert("climateOn") }
        if s.odometerKm != nil { present.insert("odometerKm") }
        if s.fuelPercent != nil { present.insert("fuelPercent") }
        if s.rangeTotal != nil { present.insert("rangeTotal") }
        if s.batteryPercent != nil { present.insert("batteryPercent") }
        if s.rangeEv != nil { present.insert("rangeEv") }
        if s.hasLocation { present.insert("location") }
        s.fields = present
        return s
    }

    private static func coordinate(_ data: [String: Any], keys: [String]) -> Double? {
        for k in keys {
            if let d = PCJson.number(data[k]), d != 65535, abs(d) < 3.4e38 { return d }
        }
        return nil
    }
}

/// Zhiyun 登录组装（v190，hajirui ZhiyunSessionSupport 的
/// 登录侧等价物）：deviceId 我方生成并落盘复用（同手机号
/// 重登沿用旧值，保证服务端设备绑定稳定）；921+105 登录 →
/// 900 拉车 → 选默认车组装凭据（provider = "Zhiyun"，
/// platform = 3）。智云会话没有消费端令牌，sdkToken 槽以
/// globalId 充当授权门会话凭证（见 login() 内注记）
enum PCZhiyunAuth {
    private static let pendingDeviceKey = "zhiyun.pendingDeviceId"

    /// 本次登录要用的 deviceId：已有同号凭据的落盘值优先，
    /// 其次待登记槽，最后新生成（UUID 串）。生成口径未从
    /// 他的字节码确证，属实现选择（见交付报告偏差项）
    static func deviceId(for phone: String) -> String {
        if let creds = PCSessionStore.load(), creds.phone == phone,
           !creds.zhiyunDeviceId.isEmpty {
            return creds.zhiyunDeviceId
        }
        if let pending = UserDefaults.standard.string(forKey: pendingDeviceKey),
           !pending.isEmpty {
            return pending
        }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: pendingDeviceKey)
        return fresh
    }

    static func sendSms(phone: String) async throws -> String {
        let client = PCZhiyunClient(session: PCZhiyunSession(
            deviceId: deviceId(for: phone), globalId: ""))
        let reply = await client.sendLoginCode(phone: phone)
        guard reply.ok else { throw PCError(message: reply.displayMessage) }
        return "验证码已发送"
    }

    static func login(phone: String, code: String) async throws -> StoredCredentials {
        let deviceId = deviceId(for: phone)
        let client = PCZhiyunClient(session: PCZhiyunSession(deviceId: deviceId, globalId: ""))
        let reply = await client.login(phone: phone, code: code)
        guard reply.ok, let globalId = reply.dataObject?["globalId"] as? String,
              !globalId.isEmpty else {
            throw PCError(message: reply.displayMessage)
        }
        let authed = PCZhiyunClient(session: PCZhiyunSession(deviceId: deviceId, globalId: globalId))
        let (vehicles, vReply) = await authed.vehicles()
        guard vReply.ok else { throw PCError(message: vReply.displayMessage) }
        guard let chosen = vehicles.first else {
            throw PCError(message: "车辆列表里没拿到 VIN")
        }
        var creds = StoredCredentials()
        creds.phone = phone
        creds.provider = "Zhiyun"
        creds.platform = 3
        creds.vin = chosen.vin
        creds.vehicles = vehicles
        creds.vehiclesFetchedAt = Int64(Date().timeIntervalSince1970 * 1000)
        creds.zhiyunGlobalId = globalId
        creds.zhiyunDeviceId = deviceId
        // 授权门凭证（我方集成决定）：智云会话没有消费端
        // sdkToken，而 ruiyun-auth /v1/check 要求 sdkToken
        // 非空（其信任假设 = 持有短信登录换得的账号会话令牌
        // 即视为控制了该手机号的奇瑞账号）。globalId 同为
        // 短信登录（921+105）换得的账号会话令牌，语义等价，
        // 以它充当 check 的会话凭证；智云通道不调 /v1/sign
        // （无信封签名），无副作用
        creds.sdkToken = globalId
        UserDefaults.standard.removeObject(forKey: pendingDeviceKey)
        PCSessionStore.save(creds)
        return creds
    }

    /// 设备验证码：107 请求 / 108 校验（新设备首次登录被
    /// 服务端要求设备校验时的独立分支，校验过后仍走短信
    /// 登录主链）
    static func sendDeviceCode(phone: String) async throws -> String {
        let client = PCZhiyunClient(session: PCZhiyunSession(
            deviceId: deviceId(for: phone), globalId: ""))
        let reply = await client.sendDeviceCode(phone: phone)
        guard reply.ok else { throw PCError(message: reply.displayMessage) }
        return "设备验证码已发送"
    }

    static func verifyDevice(phone: String, code: String) async throws -> String {
        let client = PCZhiyunClient(session: PCZhiyunSession(
            deviceId: deviceId(for: phone), globalId: ""))
        let reply = await client.verifyDevice(phone: phone, code: code)
        guard reply.ok else { throw PCError(message: reply.displayMessage) }
        return "设备已验证"
    }
}
