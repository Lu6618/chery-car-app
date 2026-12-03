import Foundation

// ============================================================================
// 奇瑞 QQ 通道（platform=4）——（v190，蓝图 §3 第二步）
//
// 缺口（蓝图 §4.2）：QqConfig{aesKeyBase64, aesIvBase64, signingKey,
// baseUrl} 与 STSP 凭据同源——只在他中转下发链路里，我方无来源
// （getBakedIn 三版本均空，diff §13 确证）。因此：
// - Client / Crypto / Plan / 充电预约 Plan 全部按 FULL-DIG §1.5/§3.5
// 落码并编译进包，引擎分发已接好（PCControlEngine 的 .qq
// 分支，绕过 ASD 票据）；
// - 工厂门 = PCChannel.isImplemented：凭据源有配置才为
// true——今天恒空，恒为 false，PCGuard 在入口即拒绝，引擎
// 分支不可达；PCQqClient 每次调用另有 requireConfig 把关；
// - 凭据注入点 = PCQqSecretSource.setRelayed(_:)（对应他的
// QqSecretSource.setRelayed，优先级 Manual > Relayed > BakedIn >
// None；BakedIn 恒 nil）。
// 将来拿到配置后开启只剩：① setRelayed 注入（门自动开、引擎
// 自动放行）；② Store 补 .qq 的车况路径（他的设计里 QQ 车
// 登录后派生 TSP 会话、车况走车辆自有通道 mapper，接入时
// 按此办理）；③ 经 Lu 批准后真车验证。另：QqSession 默认
// deviceId 在他的实现里是 "hajirui-android" 字面量（batchH
// 确证），iOS 侧标识取值须在开启时另定（见 PCQqSession 注记）。
// ============================================================================

/// QQ 通道配置（hajirui QqConfig）
struct PCQqConfig: Equatable {
var aesKeyBase64: String = ""
var aesIvBase64: String = ""
var signingKey: String = ""
var baseUrl: String = PCK.qqHost

var aesKey: Data? { Data(base64Encoded: aesKeyBase64)}
var aesIv: Data? { Data(base64Encoded: aesIvBase64)}

/// 配置校验（他的 QqConfig 口径）：baseUrl 须 https 且无
/// query/fragment；signingKey 非空且无控制字符；AES 密钥
/// 长度 ∈ {16,24,32}、IV 恰 16 字节
func validate() -> String? {
guard let url = URL(string: baseUrl), url.scheme == "https",
url.query == nil, url.fragment == nil else {
return "QQ 通道地址不合法"
}
if signingKey.isEmpty { return "QQ signingKey 不能为空"}
if PCQqCrypto.hasControl(signingKey) { return "QQ signingKey 不能含控制字符"}
guard let key = aesKey, [16, 24, 32].contains(key.count) else {
return "AES 密钥长度必须是 16 / 24 / 32 字节"
}
guard let iv = aesIv, iv.count == 16 else {
return "AES IV 必须是 16 字节"
}
return nil
}

var isComplete: Bool { validate() == nil}
}

/// QQ 密钥来源（hajirui QqSecretSource 的同构）：relayed 槽
/// 是唯一注入点；bakedIn 恒 nil
enum PCQqSecretSource {
private static var relayed: PCQqConfig?
private static var manual: PCQqConfig?

/// 中转下发注入点（我方当前无中转，恒无人调用）
static func setRelayed(_ config: PCQqConfig?) { relayed = config}
/// 手动注入点（将来 Lu 拿到配置时用）
static func setManual(_ config: PCQqConfig?) { manual = config}

static var bakedIn: PCQqConfig? { nil}

/// 当前生效配置：Manual > Relayed > BakedIn > None
static var current: PCQqConfig? {
if let manual, manual.isComplete { return manual}
if let relayed, relayed.isComplete { return relayed}
return nil
}

/// 他的 requireQqConfig 口径：无配置即此文案拒绝
static func requireConfig() throws -> PCQqConfig {
guard let config = current else {
throw PCError(message: "当前暂未获取到奇瑞 QQ 通道密钥，请稍后重启重试")
}
return config
}
}

/// QQ 会话（hajirui QqSession）：{mobile, deviceId,
/// accessToken, expireAt}。deviceId 在他的实现里默认
/// "hajirui-android"——那是他的 Android 客户端标识，我方
/// 开启时须换成 iOS 侧标识（蓝图 §4.2 #4），此处保留其
/// 默认值以保持代码同构，开启前定版
struct PCQqSession: Equatable {
var mobile: String = ""
var deviceId: String = "hajirui-android"
var accessToken: String = ""
/// 毫秒 epoch；0 = 未知
var expireAt: Int64 = 0

var isLoggedIn: Bool {!accessToken.isEmpty}
}

/// QQ 响应（hajirui QqReply）：{code, msg, data}，ok 以
/// code == "0" 判定；code == "401" 标记会话过期；失败 kind
/// AUTH / NETWORK / PROTOCOL / INVALID
struct PCQqReply {
enum Kind: Equatable { case ok, auth, network, protocolFailure, invalid}

let kind: Kind
let code: String
let message: String
let data: Any?
let json: [String: Any]
let sessionExpired: Bool

var ok: Bool { kind == .ok}
var dataObject: [String: Any]? { data as? [String: Any]}

var displayMessage: String {
if kind == .network { return "网络不可用"}
return message.isEmpty ? "QQ 请求失败" : message
}

static func failure(_ kind: Kind, _ message: String) -> PCQqReply {
PCQqReply(kind: kind, code: "", message: message, data: nil,
json: [:], sessionExpired: false)
}
}

/// QQ 加密与签名（hajirui QqCrypto）：
/// - 字段加密 AES/CBC/PKCS5Padding（key/iv 来自配置 Base64）
/// - sign：body 须扁平标量（非标量直接拒绝），并入
/// {device-id, timestamp, nonce} 后按 key 排序 k=v 以 &
/// 连接、尾拼 &key=<signingKey>，UPPER_HEX(MD5(UTF-8))
/// - headers：业务头全集（app-brand QQ / TENANT-ID 100001 /
/// platform 7 / app-v 1.0.11 等为他的字节码常量）
enum PCQqCrypto {
static func hasControl(_ s: String) -> Bool {
s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F}
}

static func encrypt(_ value: String, config: PCQqConfig) -> String? {
guard let key = config.aesKey, let iv = config.aesIv else { return nil}
return PCCrypto.aesCBCEncryptBase64(value, key: key, iv: iv)
}

static func sign(body: [(String, Any)], deviceId: String, timestamp: String,
nonce: String, signingKey: String) throws -> String {
if signingKey.isEmpty { throw PCError(message: "QQ signingKey 不能为空")}
if deviceId.isEmpty || hasControl(deviceId) {
throw PCError(message: "QQ deviceId 不能为空且不能含控制字符")
}
if timestamp.isEmpty || hasControl(timestamp) {
throw PCError(message: "QQ timestamp 不能为空且不能含控制字符")
}
if nonce.isEmpty || hasControl(nonce) {
throw PCError(message: "QQ nonce 不能为空且不能含控制字符")
}
var merged: [(String, String)] = []
for (k, v) in body {
if let s = v as? String { merged.append((k, s))}
else if let n = v as? NSNumber { merged.append((k, n.stringValue))}
else if let b = v as? Bool { merged.append((k, b ? "true" : "false"))}
else { throw PCError(message: "QQ 签名只支持扁平标量：\(k)")}
}
merged.append(("device-id", deviceId))
merged.append(("timestamp", timestamp))
merged.append(("nonce", nonce))
let canonical = merged.sorted { $0.0 < $1.0}
.map { "\($0.0)=\($0.1)"}.joined(separator: "&")
+ "&key=\(signingKey)"
return PCCrypto.md5Hex(Data(canonical.utf8), upper: true)
}

static func defaultNonce() -> String {
UUID().uuidString.replacingOccurrences(of: "-", with: "")
}

static func defaultTraceId() -> String {
UUID().uuidString.replacingOccurrences(of: "-", with: "")
}

/// 请求头全集：签名头 + 业务头（manufacturer 在他的实现
/// 里取设备厂商，iOS 侧填 "Apple"）
static func headers(path: String, body: [(String, Any)], deviceId: String,
config: PCQqConfig, timestamp: String, nonce: String,
traceId: String) throws -> [String: String] {
let sign = try sign(body: body, deviceId: deviceId, timestamp: timestamp,
nonce: nonce, signingKey: config.signingKey)
return [
"timestamp": timestamp,
"nonce": nonce,
"traceId": traceId,
"device-id": deviceId,
"sign": sign,
"url": path,
"app-brand": "QQ",
"TENANT-ID": "100001",
"platform": "7",
"app-v": "1.0.11",
"firstRegisterPlatform": "APP",
"Accept-Language": "zh_CN",
"channel": "",
"dev-model": "CheryVehicleSDK",
"brand": "generic",
"manufacturer": "Apple",
"Time-Zone": "Asia/Shanghai",
"tlogTraceId": traceId,
"Content-Type": "application/json",
]
}
}

/// QQ 通道客户端（hajirui QqClient 的移植）：登录链
/// 图形验证码 → 短信 → loginWithBody2 → myCarList；已登录
/// 请求带 Authorization2 头（他的头名原文）
final class PCQqClient {
let session: PCQqSession
let config: PCQqConfig

init(session: PCQqSession, config: PCQqConfig) {
self.session = session
self.config = config
}

// MARK: - 基础调用

func call(method: String, path: String, body: [(String, Any)],
includeAuth: Bool = false) async -> PCQqReply {
if PCQqCrypto.hasControl(session.deviceId) || session.deviceId.isEmpty {
return .failure(.invalid, "QQ 设备标识无效")
}
let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
var headers: [String: String]
do {
headers = try PCQqCrypto.headers(
path: path, body: body, deviceId: session.deviceId, config: config,
timestamp: timestamp, nonce: PCQqCrypto.defaultNonce(),
traceId: PCQqCrypto.defaultTraceId())
} catch let e as PCError {
return .failure(.invalid, e.message)
} catch {
return .failure(.invalid, "QQ 请求参数不合法")
}
if includeAuth,!session.accessToken.isEmpty {
headers["Authorization2"] = session.accessToken
}
do {
let r = try await PCHttp.request(config.baseUrl + path, method: method,
headers: headers,
body: method == "GET" ? nil : PCJson.ordered(body))
guard let json = r.json else {
return .failure(.protocolFailure, "QQ 响应不是 JSON 对象")
}
return Self.parse(json)
} catch {
return .failure(.network, "网络不可用")
}
}

static func parse(_ json: [String: Any]) -> PCQqReply {
let code = PCJson.stringify(json["code"])
guard !code.isEmpty else {
return PCQqReply(kind: .protocolFailure, code: "", message: "QQ 响应缺少 code",
data: json["data"], json: json, sessionExpired: false)
}
return PCQqReply(kind: code == "0" ? .ok : .protocolFailure,
code: code,
message: PCJson.stringify(json["msg"]),
data: json["data"], json: json,
sessionExpired: code == "401")
}

// MARK: - 登录链

/// 图形验证码：body {phone: 加密, smsType: 3} →
/// data.imageBase64
func imageChallenge(phone: String) async -> (imageBase64: String?, reply: PCQqReply) {
guard PCZhiyunClient.isValidPhone(phone) else {
return (nil,.failure(.invalid, "手机号需为 11 位数字"))
}
guard let encrypted = PCQqCrypto.encrypt(phone, config: config) else {
return (nil,.failure(.invalid, "QQ 请求参数不合法"))
}
let reply = await call(method: "POST", path: PCK.qqImageCodePath,
body: [("phone", encrypted), ("smsType", 3)])
guard reply.ok else { return (nil, reply)}
guard let data = reply.dataObject else {
return (nil,.failure(.protocolFailure, "QQ 验证码响应缺少 data"))
}
let image = PCJson.stringify(data["imageBase64"])
guard !image.isEmpty else {
return (nil,.failure(.protocolFailure, "QQ 验证码响应缺少 imageBase64"))
}
return (image, reply)
}

/// 发送短信：body {phone: 加密, type: 3, imageCode}
func sendSms(phone: String, imageCode: String) async -> PCQqReply {
guard PCZhiyunClient.isValidPhone(phone) else {
return .failure(.invalid, "手机号需为 11 位数字")
}
guard !imageCode.isEmpty, imageCode.count <= 32,
!PCQqCrypto.hasControl(imageCode) else {
return .failure(.invalid, "图片验证码需为 1–32 个可见字符")
}
guard let encrypted = PCQqCrypto.encrypt(phone, config: config) else {
return .failure(.invalid, "QQ 请求参数不合法")
}
return await call(method: "POST", path: PCK.qqSmsPath,
body: [("phone", encrypted), ("type", 3),
("imageCode", imageCode)])
}

/// 登录：body {account: 加密手机号, code: 加密验证码,
/// loginType: "1"} → data.token / data.tokenExpireTime
func login(phone: String, code: String) async -> (session: PCQqSession?, reply: PCQqReply) {
guard PCZhiyunClient.isValidPhone(phone) else {
return (nil,.failure(.invalid, "手机号需为 11 位数字"))
}
guard PCZhiyunClient.isValidCode(code) else {
return (nil,.failure(.invalid, "验证码需为 4–8 位数字"))
}
guard let encPhone = PCQqCrypto.encrypt(phone, config: config),
let encCode = PCQqCrypto.encrypt(code, config: config) else {
return (nil,.failure(.invalid, "QQ 请求参数不合法"))
}
let reply = await call(method: "POST", path: PCK.qqLoginPath,
body: [("account", encPhone), ("code", encCode),
("loginType", "1")])
guard reply.ok else { return (nil, reply)}
guard let data = reply.dataObject else {
return (nil,.failure(.protocolFailure, "QQ 登录响应缺少 data"))
}
let token = PCJson.stringify(data["token"])
guard !token.isEmpty else {
return (nil,.failure(.protocolFailure, "QQ 登录响应缺少 token"))
}
guard !PCQqCrypto.hasControl(token) else {
return (nil,.failure(.protocolFailure, "QQ 登录响应的 token 含非法字符"))
}
var out = session
out.mobile = phone
out.accessToken = token
out.expireAt = PCSessionStore.parseEpochMs(PCJson.stringify(data["tokenExpireTime"]))
return (out, reply)
}

/// 车辆列表：GET myCarList（须已登录）；data 形态兼容
/// 数组 / {list|data: 数组}，条目按消费端车辆 DTO 解析
func vehicles() async -> (vehicles: [StoredVehicle], reply: PCQqReply) {
guard session.isLoggedIn else {
return ([],.failure(.auth, "QQ 会话未登录"))
}
let reply = await call(method: "GET", path: PCK.qqCarListPath,
body: [], includeAuth: true)
guard reply.ok else { return ([], reply)}
let items: [[String: Any]]
if let arr = reply.data as? [[String: Any]] {
items = arr
} else if let dict = reply.dataObject,
let arr = (dict["list"] as? [[String: Any]]) ?? (dict["data"] as? [[String: Any]]) {
items = arr
} else {
return ([],.failure(.protocolFailure, "QQ 车辆列表缺少 data"))
}
return (items.compactMap { PCAuth.parseVehicle($0)}, reply)
}
}

/// QQ Plan 项（hajirui Plan$Send 的同构）：ASC 端点子集经
/// QQ 网关下发，体 = {clientType: 1, seq, vin} + 动作字段
struct PCQqPlanItem {
let path: String
let fields: [(String, Any)]
let expectation: PCExpectation?
}

/// QQ Plan（hajirui QqCommandPlanKt）：lockControl 的
/// lockType、windowControl 的 controlType 均为**字符串**；
/// 空调固定 25℃ / 5 分钟（airControlType 取值未从字节码
/// 孤立，此处与 airType 同值，开启前须复核）；ClimateTemp
/// 直接 Unsupported；其余未收录动作 Unsupported
enum PCQqPlan {
static func plan(_ action: HjAction, vin: String, seq: String) throws -> PCQqPlanItem {
let exp = PCExpectations.make(action)
func item(path: String, fields: [(String, Any)]) -> PCQqPlanItem {
PCQqPlanItem(path: path,
fields: [(K.clientType, 1), (K.seq, seq), (K.vin, vin)] + fields,
expectation: exp)
}
switch action {
case .lock:
return item(path: K.ascLockControlPath, fields: [(K.lockType, "0")])
case .unlock:
return item(path: K.ascLockControlPath, fields: [(K.lockType, "1")])
case .windowsClose:
return item(path: K.ascWindowControlPath, fields: [(K.controlType, "0")])
case .windowsOpen:
return item(path: K.ascWindowControlPath, fields: [(K.controlType, "1")])
case .windowsVent:
return item(path: K.ascWindowControlPath, fields: [(K.controlType, "2")])
case .climateOn:
return item(path: K.ascAirControlPath,
fields: [(K.airType, "1"), (K.airControlType, "1"),
(K.temperature, "25"), (K.times, "5")])
case .climateOff:
return item(path: K.ascAirControlPath,
fields: [(K.airType, "0"), (K.airControlType, "0"),
(K.temperature, "25"), (K.times, "5")])
case .climateTemp:
throw PCError(message: "奇瑞 QQ 空调固定为 25℃ / 5 分钟，暂不支持调温")
default:
throw PCError(message: "当前车型（奇瑞 QQ 通道）暂未接入这项车控")
}
}
}

/// QQ 充电预约（hajirui QqChargePlan）：本地校验后拼
/// chargeAppointControl 体。注：该专用端点在 1.0.5 已被删
/// 除、改由 catalog battery_appointment_control 承载
/// （verify-105 确证）；此处按 1.0.4 基线落码，开启时按
/// 第三步 catalog 口径复核
struct PCQqChargePlan {
var enabled: Bool
var startTime: String
var endTime: String
/// 星期 1–7，不重复，至少一天
var cycleDays: [Int]
}

enum PCQqChargePlanBuilder {
private static let vinRegex = "^[A-HJ-NPR-Z0-9]{17}$"
private static let timeRegex = "^(?:[01][0-9]|2[0-3]):[0-5][0-9]$"

static func request(vin: String, seq: String, plan: PCQqChargePlan) throws -> PCQqPlanItem {
guard vin.range(of: vinRegex, options: .regularExpression) != nil else {
throw PCError(message: "VIN 需为 17 位车架号")
}
guard plan.startTime.range(of: timeRegex, options: .regularExpression) != nil else {
throw PCError(message: "预约开始时间需为 HH:mm")
}
guard plan.endTime.range(of: timeRegex, options: .regularExpression) != nil else {
throw PCError(message: "预约结束时间需为 HH:mm")
}
guard plan.startTime != plan.endTime else {
throw PCError(message: "预约起止时间不能相同")
}
guard !plan.cycleDays.isEmpty else {
throw PCError(message: "预约周期至少要选一天")
}
guard plan.cycleDays.allSatisfy({ (1...7).contains($0)}) else {
throw PCError(message: "预约周期的星期只能是 1–7")
}
guard Set(plan.cycleDays).count == plan.cycleDays.count else {
throw PCError(message: "预约周期不能有重复的星期")
}
let consuming = minutesBetween(plan.startTime, plan.endTime)
let appoint: [(String, Any)] = [
("startTime", plan.startTime),
("timeConsuming", consuming),
("cycleData", plan.cycleDays.map { String($0)}.joined(separator: ",")),
]
let fields: [(String, Any)] = [
(K.clientType, 1),
(K.seq, seq),
("mainSwitch", PCJson.orderedObject([("switchStatus", plan.enabled ? 1 : 0)])),
("chargeAppointPlans", [PCJson.orderedObject(appoint)]),
(K.vin, vin),
]
return PCQqPlanItem(path: "/asc/v1/vc/chargeAppointControl",
fields: fields, expectation: nil)
}

private static func minutesBetween(_ start: String, _ end: String) -> Int {
func minuteOf(_ s: String) -> Int {
let parts = s.split(separator: ":")
guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return 0}
return h * 60 + m
}
var diff = minuteOf(end) - minuteOf(start)
if diff < 0 { diff += 24 * 60}
return diff
}
}

/// QQ 执行器（hajirui 的 Qq 通道复用 Lion 形制；此处落
/// 发送 + 受理判定，终局轮询端点未从材料孤立，开启时补）：
/// 随通道一并落码、未接线
final class PCQqChannel {
let client: PCQqClient
let vin: String

init(client: PCQqClient, vin: String) {
self.client = client
self.vin = vin
}

func execute(_ action: HjAction) async throws {
let seq = "\(vin)-\(Int(Date().timeIntervalSince1970 * 1000))"
let plan = try PCQqPlan.plan(action, vin: vin, seq: seq)
let reply = await client.call(method: "POST", path: plan.path,
body: plan.fields, includeAuth: true)
guard reply.ok else {
if reply.kind == .network { throw PCError(message: "网络不通，指令没有发出")}
throw PCError(message: reply.displayMessage)
}
}
}
