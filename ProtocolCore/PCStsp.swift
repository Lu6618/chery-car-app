import Foundation
import Security

// ============================================================================
// STSP 通道（platform=2）——（v190，蓝图 §3 第二步）
//
// 缺口（蓝图 §4.2）：凭据集 StspCredentials{appId, appSecret, publicKey}
// 只存在于 hajirui 的中转下发链路里（/key 按答题 + 设备指纹 + 配额发放），
// 三个版本的 getBakedIn() 均返回空串（1.0.1 根本没有该通道；1.0.4/1.0.5
// 同样为空——diff §13 已确证），我方没有合法来源。因此：
// - Client / Signer / Plan / Mapper / 确认机全部按 FULL-DIG §1.4/§3.7
// 落码并编译进包，引擎分发已接好（PCControlEngine 的 .stsp
// 分支，绕过 ASD 票据）；
// - 工厂门 = PCChannel.isImplemented：它查凭据源，有完整凭据
// 才为 true——今天凭据源恒空，恒为 false，PCGuard 在入口
// 即拒绝，引擎分支不可达；执行器入口另有凭据二次把关；
// - 凭据注入点 = PCStspSecretSource.setRelayed(_:)（对应他的
// StspSecretSource.setRelayed，优先级 Manual > Relayed > BakedIn >
// None；我方 BakedIn 恒 nil）。
// 将来拿到凭据后开启只剩：① setRelayed 注入凭据（门自动开、
// 引擎自动放行）；② Store.refresh/ensureCapabilities 补 .stsp
// 车况/权限分支（本文件的 PCStspClient/PCStspMapper 已备好）；
// ③ 经 Lu 批准后真车验证。
// ============================================================================

/// STSP 凭据集（hajirui StspCredentials / StspConfig）：不是握手
/// 下发的，sdkAuth 只是拿它做鉴权调用
struct PCStspCredentials: Equatable {
var appId: String = ""
var appSecret: String = ""
var publicKeyBase64: String = ""
var baseUrl: String = PCK.stspHost

var isComplete: Bool {
!appId.isEmpty && !appSecret.isEmpty && !publicKeyBase64.isEmpty
}
}

/// STSP 密钥来源（hajirui StspSecretSource 的同构）：relayed 槽
/// 是唯一注入点；bakedIn 恒 nil（他的三版本均为空）
enum PCStspSecretSource {
private static var relayed: PCStspCredentials?
private static var manual: PCStspCredentials?

/// 中转下发注入点（我方当前无中转，恒无人调用）
static func setRelayed(_ creds: PCStspCredentials?) { relayed = creds}
/// 手动注入点（将来 Lu 拿到凭据时用）
static func setManual(_ creds: PCStspCredentials?) { manual = creds}

static var bakedIn: PCStspCredentials? { nil}

/// 当前生效凭据：Manual > Relayed > BakedIn > None
static var current: PCStspCredentials? {
if let manual, manual.isComplete { return manual}
if let relayed, relayed.isComplete { return relayed}
return nil
}
}

/// STSP 加密与签名（hajirui StspCrypto）：
/// - sign：条目按 key 排序渲染 k=v、以空串连接、直拼
/// secretKey=<appSecret>，UPPER(Base64(SHA-256))
/// - deriveAesKey(raw)：MD5(raw) 十六进制取 substring(8,24)
/// 共 16 字符作 AES 密钥；raw 来自 sdkAuth 响应 data.aesKey
/// （diff §13 确证：不是凭据集里的字段）
/// - AES/ECB/PKCS5Padding；RSA X.509 公钥分块（块长 256）
enum PCStspCrypto {
static func sign(fields: [(String, String)], appSecret: String) -> String {
let canonical = fields.sorted { $0.0 < $1.0}
.map { "\($0.0)=\($0.1)"}.joined()
+ "secretKey=\(appSecret)"
return PCCrypto.sha256Base64Upper(canonical)
}

static func deriveAesKey(rawAesKey: String) -> Data {
let hex = PCCrypto.md5Hex(Data(rawAesKey.utf8))
let slice = String(hex.dropFirst(8).prefix(16))
return Data(slice.utf8)
}

/// 32 位随机串（字母表 A-Za-z0-9，他的 randomstr）
static func randomStr(_ n: Int = 32) -> String { PCCrypto.randomId(n)}

/// transationid（协议原文拼写）：appId + 时间戳 + 8 位
/// 随机数（%08d）——拼接细部未从字节码孤立，属实现选择
static func transactionId(appId: String, timestamp: String) -> String {
let rand = String(format: "%08d", Int.random(in: 0..<100_000_000))
return appId + timestamp + rand
}

static func timestampString(_ date: Date = Date()) -> String {
let f = DateFormatter()
f.locale = Locale(identifier: "en_US_POSIX")
f.dateFormat = "yyyyMMddHHmmss"
return f.string(from: date)
}

/// RSA/ECB/PKCS1Padding 公钥加密（Base64 进出）
static func rsaEncryptBase64(_ plaintext: String, publicKeyBase64: String) -> String? {
PCCrypto.rsaPkcs1EncryptBase64(publicKey: publicKeyBase64, plaintext: plaintext)
}

/// RSA 分块解密（公钥）：密文须为 256 的整数倍，逐块做
/// 公钥运算后拼接。注：iOS 的 SecKeyCreateDecryptedData
/// 面向私钥，公钥解密在系统层不保证可用——本通道未开启，
/// 此处按他的算法落码，开启前须实测（见交付报告）
static func rsaDecryptChunked(cipherBase64: String, publicKeyBase64: String) -> String? {
guard let cipher = Data(base64Encoded: cipherBase64),!cipher.isEmpty else {
return nil
}
guard cipher.count % 256 == 0 else { return nil}
let b64 = publicKeyBase64
.components(separatedBy: .whitespacesAndNewlines).joined()
guard let spki = Data(base64Encoded: b64) else { return nil}
let attrs: [String: Any] = [
kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
]
var cfError: Unmanaged<CFError>?
guard let key = SecKeyCreateWithData(spki as CFData, attrs as CFDictionary, &cfError) else {
return nil
}
var out = Data()
var offset = 0
while offset < cipher.count {
let block = cipher.subdata(in: offset..<(offset + 256))
guard let plain = SecKeyCreateDecryptedData(
key,.rsaEncryptionPKCS1, block as CFData, &cfError) else { return nil}
out.append(plain as Data)
offset += 256
}
return String(data: out, encoding: .utf8)
}
}

/// STSP 会话（hajirui StspSession 的等价物）：userId 取凭据
/// 的 stspUserId，deviceId 作 sdkAuth 的 phoneSn
struct PCStspSession {
let userId: String
let deviceId: String
let config: PCStspCredentials
}

/// STSP 设备标识（sdkAuth 的 phoneSn）：账号级持久 UUID
/// （与 Zhiyun deviceId 同策：UserDefaults 按手机号落盘
/// 复用，保证服务端设备绑定稳定）
enum PCStspSessionSupport {
static func phoneSn(for phone: String) -> String {
let key = "stsp.phoneSn.\(phone)"
if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
return existing
}
let fresh = UUID().uuidString
UserDefaults.standard.set(fresh, forKey: key)
return fresh
}
}

/// STSP 响应（hajirui StspReply）：ok 以 status/errorCode ∈
/// {"SUCCEED","200"} 判定；失败 kind 只有 NETWORK / PROTOCOL
struct PCStspReply {
enum Kind: Equatable { case ok, network, protocolFailure}

let kind: Kind
let message: String
/// 解密后的 body（对象/数组/标量，形态随接口）
let body: Any?
let json: [String: Any]

var ok: Bool { kind == .ok}
var bodyObject: [String: Any]? { body as? [String: Any]}

static func failure(_ kind: Kind, _ message: String) -> PCStspReply {
PCStspReply(kind: kind, message: message, body: nil, json: [:])
}
}

/// STSP 客户端（hajirui StspClient 的移植）：请求信封
/// {apiCode, appId, body, randomstr, transationid, timestamp,
/// sign}；body 是业务参数 JSON 经会话 AES 密钥加密（sdkAuth
/// 本身无密钥、明文）；头 {Content-Type, Access_token,
/// channelCode, channel_code, X-BIZ-BRAND}（后三者的取值未
/// 从字节码孤立，此处以 appId 填充，开启前须复核）
final class PCStspClient {
let session: PCStspSession
private var authCache: [String: Data] = [:]
private let authLock = NSLock()

init(session: PCStspSession) {
self.session = session
}

private var config: PCStspCredentials { session.config}

// MARK: - 基础请求

func request(path: String, params: [(String, Any)], aesKey: Data?,
timeout: PCHttpTimeout = .standard) async -> PCStspReply {
let paramsJSON = String(data: PCJson.ordered(params), encoding: .utf8) ?? "{}"
let bodyField: String
if let aesKey {
guard let encrypted = PCCrypto.aesECBEncryptBase64(paramsJSON, key: aesKey) else {
return .failure(.protocolFailure, "STSP 请求加密失败：密钥配置不正确")
}
bodyField = encrypted
} else {
bodyField = paramsJSON
}
let timestamp = PCStspCrypto.timestampString()
var fields: [(String, String)] = [
("apiCode", path),
("appId", config.appId),
("body", bodyField),
("randomstr", PCStspCrypto.randomStr()),
("transationid", PCStspCrypto.transactionId(appId: config.appId, timestamp: timestamp)),
("timestamp", timestamp),
]
let sign = PCStspCrypto.sign(fields: fields, appSecret: config.appSecret)
fields.append(("sign", sign))
let envelope: [(String, Any)] = fields.map { ($0.0, $0.1 as Any)}
let headers = [
"Content-Type": "application/json",
"Access_token": "",
"channelCode": config.appId,
"channel_code": config.appId,
"X-BIZ-BRAND": config.appId,
]
do {
let r = try await PCHttp.request(config.baseUrl + path, method: "POST",
headers: headers,
body: PCJson.ordered(envelope), timeout: timeout)
guard let json = r.json else {
return .failure(.protocolFailure, "STSP 响应不是 JSON 对象")
}
return parse(json, aesKey: aesKey)
} catch {
return .failure(.network, "网络不可用")
}
}

private func parse(_ json: [String: Any], aesKey: Data?) -> PCStspReply {
let status = PCJson.stringify(json["status"])
let errorCode = PCJson.stringify(json["errorCode"])
guard status == "SUCCEED" || status == "200" || errorCode == "SUCCEED" || errorCode == "200" else {
let msg = PCJson.stringify(json["errorMessage"])
let ext = PCJson.stringify(json["extMessage"])
return PCStspReply(kind: .protocolFailure,
message: !msg.isEmpty ? msg : (!ext.isEmpty ? ext : "STSP 请求失败"),
body: nil, json: json)
}
guard let rawBody = json["body"] else {
return .failure(.protocolFailure, "STSP 响应没有 body")
}
if let obj = rawBody as? [String: Any] {
return PCStspReply(kind: .ok, message: "", body: obj, json: json)
}
if let arr = rawBody as? [Any] {
return PCStspReply(kind: .ok, message: "", body: arr, json: json)
}
// 字符串 body：先 RSA 分块解密，再 AES 解密，最后直解
if let text = rawBody as? String {
if let decrypted = decryptBody(text, aesKey: aesKey),
let obj = PCJson.parseObject(decrypted) {
return PCStspReply(kind: .ok, message: "", body: obj, json: json)
}
if let obj = PCJson.parseObject(text) {
return PCStspReply(kind: .ok, message: "", body: obj, json: json)
}
return .failure(.protocolFailure, "STSP 回包解密失败：未知原因")
}
return PCStspReply(kind: .ok, message: "", body: rawBody, json: json)
}

/// 回包解密链（他的 rsaDecryptChunked + aesDecrypt 组合，
/// 先后细部未逐行确证，此为组合实现）
private func decryptBody(_ text: String, aesKey: Data?) -> String? {
if let rsa = PCStspCrypto.rsaDecryptChunked(cipherBase64: text,
publicKeyBase64: config.publicKeyBase64) {
return rsa
}
if let aesKey, let aes = PCCrypto.aesECBDecryptBase64(text, key: aesKey) {
return aes
}
return nil
}

// MARK: - 握手（sdkAuth）

/// sdkAuth：{userId, phoneSn: deviceId, osType: "ANDROID",
/// osVersion: "33", deviceToken: ""} → data.aesKey（原始
/// 串）→ deriveAesKey 派生会话 AES 密钥，按 authKey 缓存
func ensureAesKey() async -> Data? {
let cacheKey = "\(session.userId)|\(session.deviceId)|\(config.appId)"
authLock.lock()
if let cached = authCache[cacheKey] {
authLock.unlock()
return cached
}
authLock.unlock()
let reply = await request(path: PCK.stspSdkAuthPath, params: [
("userId", session.userId),
("phoneSn", session.deviceId),
("osType", "ANDROID"),
("osVersion", "33"),
("deviceToken", ""),
], aesKey: nil)
guard reply.ok, let data = reply.bodyObject,
let rawKey = data["aesKey"] as? String,!rawKey.isEmpty else {
return nil
}
let key = PCStspCrypto.deriveAesKey(rawAesKey: rawKey)
authLock.lock()
authCache[cacheKey] = key
authLock.unlock()
return key
}

// MARK: - 业务

private func business(path: String, vin: String,
payload: [(String, Any)]) async -> PCStspReply {
guard let aesKey = await ensureAesKey() else {
return .failure(.protocolFailure, "STSP 握手响应缺少 aesKey")
}
let params: [(String, Any)] = [
("userId", session.userId),
("vin", vin),
("payload", PCJson.orderedObject(payload)),
]
return await request(path: path, params: params, aesKey: aesKey)
}

func remoteControl(vin: String, payload: [(String, Any)]) async -> PCStspReply {
await business(path: PCK.stspRemoteControlPath, vin: vin, payload: payload)
}

func remoteResult(sendId: String, vin: String) async -> PCStspReply {
await business(path: PCK.stspRemoteResultPath, vin: vin,
payload: [("sendId", sendId)])
}

func vehicleFunctions(vin: String) async -> PCStspReply {
await business(path: PCK.stspFunctionsPath, vin: vin, payload: [])
}

/// 车况：成功后校验 body.vin 与目标 VIN 一致
func vehicleStatus(vin: String) async -> PCStspReply {
let reply = await business(path: PCK.stspStatusPath, vin: vin, payload: [])
guard reply.ok, let body = reply.bodyObject else { return reply}
if PCJson.stringify(body["vin"]) != vin {
return .failure(.protocolFailure, "车况响应的 VIN 与目标车辆不一致")
}
return reply
}
}

/// STSP Plan（hajirui StspCommandPlanKt）：全部动作走
/// remoteControl，体 {modelCode（默认 "KX65EV"）, pcode,
/// command: {code, value[, extCmd]}}。方向注记：
/// WINDOW_ALL 的 1/2 与开关的对应按 lambda 出现序推断
/// （Close=2 / Open=1），未实车验证——本通道未开启
struct PCStspPlanItem {
let payload: [(String, Any)]
let expectation: PCExpectation?
}

enum PCStspPlan {
static func plan(_ action: HjAction, modelCode: String = "KX65EV",
pcode: String = "") throws -> PCStspPlanItem {
let exp = PCExpectations.make(action)
func item(code: String, value: Any, extCmd: [[(String, Any)]]? = nil) -> PCStspPlanItem {
var command: [(String, Any)] = [("code", code), ("value", value)]
if let extCmd {
command.append(("extCmd", extCmd.map { PCJson.orderedObject($0)}))
}
return PCStspPlanItem(payload: [("modelCode", modelCode),
("pcode", pcode),
("command", PCJson.orderedObject(command))],
expectation: exp)
}
switch action {
case .lock:
return item(code: "Fortification", value: "0")
case .unlock:
return item(code: "Fortification", value: "1")
case .engineStart:
return item(code: "StartVehicle", value: 1)
case .engineStop:
return item(code: "StartVehicle", value: 2)
case .trunkOpen:
return item(code: "TRUNK_DOOR", value: 1)
case .trunkClose:
return item(code: "TRUNK_DOOR", value: 2)
case .windowsClose:
return item(code: "WINDOW_ALL", value: 2)
case .windowsOpen:
return item(code: "WINDOW_ALL", value: 1)
case .sunroofOpen:
let nodes = ["leftFrontWindow", "rightFrontWindow",
"leftBackWindow", "rightBackWindow"].map {
[("code", $0 as Any), ("value", 2 as Any)]
}
return item(code: "WinSkylight", value: 2, extCmd: nodes)
case .climateOn(let t),.climateTemp(let t):
guard t >= 16, t <= 32 else {
throw PCError(message: "空调温度需在 16℃–32℃ 之间")
}
return item(code: "AutoAirConditioner", value: 1, extCmd: [
[("code", "mainAcTemperature" as Any), ("value", t as Any)],
[("code", "viceAcTemperature" as Any), ("value", t as Any)],
])
case .climateOff:
return item(code: "AutoAirConditioner", value: 0)
default:
throw PCError(message: "当前车型（STSP 通道）暂未接入这项车控")
}
}
}

/// STSP 车况映射（hajirui StspConditionMapper 子集）：只填
/// 续航/电池温度/电量/油量/平均油耗/里程/门锁/尾门/坐标；
/// 电量 soc 先于 electricitySurplus；门锁以 "1" 为已锁
/// （与 Lion 的 "0" 相反，他的口径）
enum PCStspMapper {
static func snapshot(from body: [String: Any], vehicleId: String) -> PCSnapshot {
var s = PCSnapshot()
s.channel = .stsp
s.vehicleId = vehicleId
var raw: [String: String] = [:]
for (k, v) in body { raw[k] = PCJson.stringify(v)}
s.rawFields = raw

func num(_ key: String) -> Double? { PCJson.number(body[key])}
func firstNum(_ keys: [String]) -> Double? {
for k in keys { if let v = num(k) { return v}}
return nil
}
s.rangeEv = firstNum(["electricitymileage", K.elecMileageWltc,
K.elecMileageCltc, K.pureElecRange])
s.batteryTemp = num(PCK.batteryTemperature)
s.batteryPercent = num(K.soc) ?? num(K.elecSurplus)
s.fuelPercent = num(K.oilSurplus)
if let avg = num(K.averageFuel) ?? num(K.avgFuel), avg > 0 { s.averageFuel = avg}
s.odometerKm = num(K.odometer)
if let dl = body[K.doorLock] { s.doorsLocked = (PCJson.stringify(dl) == "1")}
if let td = body[K.trunkDoor] { s.trunkOpen = (PCJson.stringify(td) == "1")}
if let la = num(K.lat) ?? num("latitude"), let lo = num(K.lon) ?? num("longitude"),
!(la == 0 && lo == 0) {
s.latitude = la
s.longitude = lo
}
var present = Set<String>()
if s.rangeEv != nil { present.insert("electricEnduranceMileage")}
if s.batteryTemp != nil { present.insert("batteryTemperature")}
if body[K.soc] != nil { present.insert("soc")}
if body[K.elecSurplus] != nil { present.insert("electricitySurplus")}
if body[K.oilSurplus] != nil { present.insert("oilSurplus")}
if s.odometerKm != nil { present.insert("odometer")}
if s.doorsLocked != nil { present.insert("doorLock")}
if s.trunkOpen != nil { present.insert("trunkDoor")}
s.fields = present
return s
}
}

/// STSP 权限（hajirui StspPermissions）：getVehFuns 条目
/// {id: 整数, name/text/code}，unwrap 键序 {data, list,
/// functions, vehFuns, result}；整数 id 转字符串后走同一
/// 27 键矩阵派生（他的 capabilities 映射体未从字节码孤立，
/// 此为与 Lion/Vck 同表的实现选择）
enum PCStspPermissions {
struct Entry {
let id: Int
let name: String
}

static func entries(from body: Any?) -> [Entry] {
unwrap(body).compactMap { item in
guard let dict = item as? [String: Any],
let id = PCJson.intOf(dict["id"]) else { return nil}
let name = PCJson.stringify(dict["name"])
let text = PCJson.stringify(dict["text"])
let code = PCJson.stringify(dict["code"])
return Entry(id: id, name: !name.isEmpty ? name : (!text.isEmpty ? text : code))
}
}

static func capabilities(from body: Any?) -> Set<String> {
let ids = Set(entries(from: body).map { String($0.id)})
return PCCapabilities.derive(grantedIds: ids)
}

private static func unwrap(_ body: Any?) -> [Any] {
guard let body else { return []}
if let arr = body as? [Any] { return arr}
if let dict = body as? [String: Any] {
for key in ["data", "list", "functions", "vehFuns", "result"] {
if let v = dict[key] {
let unwrapped = unwrap(v)
if !unwrapped.isEmpty { return unwrapped}
}
}
}
if let s = body as? String, let parsed = PCJson.parseObject(s) {
return unwrap(parsed)
}
return []
}
}

/// STSP 确认（三态 {Ok, Pending, Rejected}，hajirui
/// StspControlChannel）：remote/result 轮询，响应 sendId 与
/// VIN 必须对得上（对不上丢弃）；CMD_SUCCEED→Ok、
/// CMD_START_SUCCEED/CMD_PROCESSING→Pending、其余带
/// failedReason→Rejected。本类随通道一并落码、未接线
final class PCStspChannel {
let client: PCStspClient
let vin: String

init(client: PCStspClient, vin: String) {
self.client = client
self.vin = vin
}

func execute(_ action: HjAction) async throws -> PCSnapshot? {
// 凭据二次把关：工厂门（PCChannel.isImplemented 查凭据
// 源）之外，执行器入口再验一次——凭据不齐直接按未接入
// 拒绝，绝不带着空 appId 发握手
guard let config = PCStspSecretSource.current, config.isComplete else {
throw PCError(message: "暂不支持该平台车型，车控尚未接入")
}
_ = config
let plan = try PCStspPlan.plan(action)
let reply = await client.remoteControl(vin: vin, payload: plan.payload)
guard reply.ok else {
if reply.kind == .network { throw PCError(message: "网络不通，指令没有发出")}
throw PCError(message: reply.message.isEmpty
? "指令可能已下发，请到车边确认。": reply.message)
}
let sendId = PCJson.stringify(reply.bodyObject?["sendId"])
let polled = await awaitResult(sendId: sendId)
switch polled {
case .ok:
guard let expectation = plan.expectation else { return nil}
for i in 0..<3 {
if i > 0 { try? await Task.sleep(nanoseconds: 1_500_000_000)}
let status = await client.vehicleStatus(vin: vin)
if let body = status.bodyObject {
let snap = PCStspMapper.snapshot(from: body, vehicleId: "")
if expectation.check(snap) { return snap}
}
}
throw PCError(message: "指令已执行，但未确认\(expectation.label)，请稍后查看车辆状态")
case .rejected(let reason):
throw PCError(message: reason)
case .pending:
throw PCError(message: "执行结果未确认，请稍后查看车辆状态")
}
}

private enum Polled {
case ok, pending, rejected(String)
}

private func awaitResult(sendId: String) async -> Polled {
for attempt in 0..<18 {
try? await Task.sleep(nanoseconds: attempt == 0 ? 2_000_000_000 : 1_000_000_000)
let reply = await client.remoteResult(sendId: sendId, vin: vin)
guard reply.ok, let body = reply.bodyObject else { continue}
let replySendId = PCJson.stringify(body["sendId"])
if !sendId.isEmpty, !replySendId.isEmpty, replySendId != sendId { continue}
let replyVin = PCJson.stringify(body["vin"])
if !replyVin.isEmpty, replyVin != vin { continue}
switch PCJson.stringify(body["status"]) {
case "CMD_SUCCEED":
return .ok
case "CMD_START_SUCCEED", "CMD_PROCESSING":
continue
default:
let reason = PCJson.stringify(body["failedReason"])
if !reason.isEmpty { return .rejected(reason)}
continue
}
}
return .pending
}
}
