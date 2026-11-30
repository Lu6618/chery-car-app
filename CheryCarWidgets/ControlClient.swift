import AppIntents
import CryptoKit
import Foundation
import Security
import UserNotifications
import WidgetKit

/// 控制中心按钮 / 桌面小组件交互按钮的扩展内车控客户端（v97，自包含）。
///
/// 为什么自包含：控制中心与小组件按钮跑在扩展进程里，用不了主 App 目标的
/// 代码。本文件把发命令所需的最小链路按主 App API.swift / Crypto.swift 的
/// 同算法、同参数、同字段顺序复刻一份：
///   凭据镜像（主 App SharedCreds 写进 App Group 的 shared.creds.v1）
///   → ASD 链（getPublicKey → RSA PKCS#1 v1.5 加密 PIN → password/valid）
///   → cloudrive 信封 + SHA-256 签名（WIDGET_THIRD_KEY，构建注入）发命令
///   → remoteResult/find 轮询确认（寻车不轮询，同官方 App 口径）
///   → 回读车况按 WidgetBridge 同格式回写快照，开关状态随之刷新。
/// 全程在扩展进程后台执行，绝不打开 App（Lu 定）。凭据缺失 / 过期 /
/// 车端拒绝时 Intent 直接抛错，系统显示失败态，不假报成功。
enum WidgetCarClient {

    struct Creds {
        var sdkToken: String
        var asdId: String
        var dtspId: String
        var vin: String
        var pin: String?
    }

    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let groupID = "group.8c6ed0795f944b89.5"
    static let credsKey = "shared.creds.v1"
    static let snapshotKey = "snapshot.v1"
    /// v111 小组件忙碌标记（App Group）：被点格子的动作标识 + 时间戳，
    /// Provider 渲染时据此把该格画成转圈「执行中」，>60 秒视为陈旧忽略
    /// （v137：30 秒短于最坏执行时长——ASD 链 + confirm 轮询上限 20 秒 +
    /// 回读轮询——执行中途会被当陈旧丢弃、转圈消失，故放宽到 60 秒）
    static let busyKey = "widgetBusy.v2"
    /// 最近一次小组件动作完成时刻（clearBusy 写）：getTimeline 在
    /// 30 秒内跳过自拉，让完成后的翻面重载不被网络拉取堵住
    static let lastActionKey = "widgetLastAction.v1"
    /// 设置页「执行结果通知」开关（App Group，主 App 写、扩展读，缺省 = 开）
    static let notifyEnabledKey = "notify.enabled.v1"
    private static let appId = "356309228802482809"
    private static let cloudriveBase = "https://cloudrivechery.mychery.com"
    private static let asdBase = "https://app-lioncloud.mychery.com/asd/v1"

    // MARK: - 凭据镜像（主 App SharedCreds 写入，本侧只读）

    static func loadCreds() -> Creds? {
        guard let defaults = UserDefaults(suiteName: groupID),
              let data = defaults.data(forKey: credsKey),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        func s(_ k: String) -> String { (obj[k] as? String) ?? "" }
        let sdk = s("sdkToken"), dtsp = s("dtspId"), vin = s("vin")
        guard !sdk.isEmpty, !dtsp.isEmpty, !vin.isEmpty else { return nil }
        let pin = s("pin")
        return Creds(sdkToken: sdk, asdId: s("asdId"), dtspId: dtsp,
                     vin: vin, pin: pin.isEmpty ? nil : pin)
    }

    private static func requireCreds() throws -> Creds {
        guard let creds = loadCreds() else {
            throw Failure(message: "未登录或凭据未同步，请先打开瑞云智行 App")
        }
        return creds
    }

    // MARK: - HTTP / JSON（与主 App API.swift 同实现口径）

    private struct HTTPResult {
        let status: Int
        let text: String
        let json: [String: Any]?
    }

    private static func http(_ url: String, method: String,
                             headers: [String: String], body: String?) async throws -> HTTPResult {
        guard let u = URL(string: url) else { throw Failure(message: "URL 无效") }
        var req = URLRequest(url: u)
        req.httpMethod = method
        req.timeoutInterval = 20
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body { req.httpBody = Data(body.utf8) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let text = String(data: data, encoding: .utf8) ?? ""
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return HTTPResult(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, text: text, json: json)
    }

    private static func orderedJSON(_ pairs: [(String, Any)]) -> String {
        let parts = pairs.map { (k, v) -> String in
            if let s = v as? String { return "\(escape(k)):\(escape(s))" }
            if let i = v as? Int { return "\(escape(k)):\(i)" }
            return "\(escape(k)):null"
        }
        return "{" + parts.joined(separator: ",") + "}"
    }

    private static func escape(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]),
              let text = String(data: data, encoding: .utf8),
              text.count >= 2 else { return "\"\"" }
        return String(text.dropFirst().dropLast())
    }

    private static func stringify(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    private static func is200(_ v: Any?) -> Bool {
        if let n = v as? NSNumber { return n.intValue == 200 }
        if let s = v as? String { return s == "200" }
        return false
    }

    private static func short(_ t: String, _ n: Int = 220) -> String {
        t.count > n ? String(t.prefix(n)) + "…" : t
    }

    // MARK: - 加密（与主 App Crypto.swift 同算法）

    private static func sha256Base64Upper(_ message: String) -> String {
        let digest = SHA256.hash(data: Data(message.utf8))
        return Data(digest).base64EncodedString().uppercased()
    }

    private static func randomHex(_ n: Int) -> String {
        let count = (n + 1) / 2
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(n))
    }

    /// RSA/ECB/PKCS1Padding 加密，输入 Base64 的 X.509 SPKI 公钥，输出 Base64 密文
    private static func rsaPkcs1EncryptBase64(publicKeyB64: String, plaintext: String) -> String? {
        guard let spki = Data(base64Encoded: publicKeyB64),
              let pkcs1 = pkcs1FromSPKI(spki) else { return nil }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        ]
        var cfError: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &cfError) else {
            return nil
        }
        guard let cipher = SecKeyCreateEncryptedData(
            key, .rsaEncryptionPKCS1, Data(plaintext.utf8) as CFData, &cfError
        ) else { return nil }
        return (cipher as Data).base64EncodedString()
    }

    private struct TLV {
        let tag: UInt8
        let contentStart: Int
        let contentEnd: Int
        let next: Int
    }

    private static func readTLV(_ bytes: [UInt8], at offset: Int) -> TLV? {
        guard offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        var idx = offset + 1
        let first = bytes[idx]
        idx += 1
        var len = 0
        if first < 0x80 {
            len = Int(first)
        } else {
            let n = Int(first & 0x7F)
            guard n >= 1, n <= 4, idx + n <= bytes.count else { return nil }
            for j in 0..<n { len = (len << 8) | Int(bytes[idx + j]) }
            idx += n
        }
        guard idx + len <= bytes.count else { return nil }
        return TLV(tag: tag, contentStart: idx, contentEnd: idx + len, next: idx + len)
    }

    private static func pkcs1FromSPKI(_ der: Data) -> Data? {
        let bytes = [UInt8](der)
        guard let outer = readTLV(bytes, at: 0), outer.tag == 0x30,
              let alg = readTLV(bytes, at: outer.contentStart), alg.tag == 0x30,
              let bits = readTLV(bytes, at: alg.next), bits.tag == 0x03,
              bits.contentEnd - bits.contentStart >= 2 else { return nil }
        return Data(bytes[(bits.contentStart + 1)..<bits.contentEnd])
    }

    // MARK: - ASD 链（车控密码）

    private static func asdPost(_ c: Creds, path: String,
                                bodyPairs: [(String, Any)]) async throws -> Any? {
        let headers: [String: String] = [
            "Content-Type": "application/json",
            "Authorization": c.sdkToken,
            "userId": c.asdId,
            "nonce": randomHex(32),
            "timestamp": String(Int(Date().timeIntervalSince1970 * 1000)),
            "x-App-Id": "chery",
        ]
        let r = try await http("\(asdBase)\(path)", method: "POST",
                               headers: headers, body: orderedJSON(bodyPairs))
        guard let json = r.json else {
            throw Failure(message: "ASD \(path) HTTP \(r.status): \(short(r.text))")
        }
        guard stringify(json["code"]) == "000000" else {
            throw Failure(message: "ASD \(path) code=\(stringify(json["code"])): \(short(r.text))")
        }
        return json["body"]
    }

    /// 静默验证：镜像里没预存 PIN 直接失败（控件不弹任何输入框）；
    /// 服务端拒绝后如实抛错——扩展侧不清镜像（清预存是主 App 的事，
    /// 下次打开 App 时主链会处理并同步清掉镜像）。
    private static func authorize(_ c: Creds) async throws {
        guard let pin = c.pin, !pin.isEmpty else {
            throw Failure(message: "未预存车控密码，请先打开瑞云智行 App 在设置里预存")
        }
        let body = try await asdPost(c, path: "/password/getPublicKey",
                                     bodyPairs: [("channelCode", "chery")])
        let dict = body as? [String: Any]
        let key = [dict?["publicKey"], dict?["publickey"], dict?["key"]]
            .compactMap { $0 as? String }.first ?? ""
        guard !key.isEmpty else { throw Failure(message: "获取车控公钥失败") }
        guard let password = rsaPkcs1EncryptBase64(publicKeyB64: key, plaintext: pin) else {
            throw Failure(message: "车控密码加密失败")
        }
        _ = try await asdPost(c, path: "/password/valid",
                              bodyPairs: [("platform", 1), ("vin", c.vin), ("type", 0),
                                          ("password", password), ("channelCode", "chery"),
                                          ("tid", c.asdId)])
    }

    // MARK: - cloudrive（状态 / 控制）

    private static func signOf(data: String, requestId: String) -> String {
        let entries = [("appId", appId), ("data", data), ("requestId", requestId), ("version", "0100")]
            .sorted { $0.0 < $1.0 }
        let msg = entries.map { "\($0.0)=\($0.1)&" }.joined() + "secretKey=" + WIDGET_THIRD_KEY
        return sha256Base64Upper(msg)
    }

    private static func cloudriveEnvelope(_ c: Creds, path: String,
                                          dataPairs: [(String, Any)]) async throws -> [String: Any] {
        let data = orderedJSON(dataPairs)
        let requestId = randomHex(32)
        let sign = signOf(data: data, requestId: requestId)
        let env = orderedJSON([("appId", appId), ("data", data), ("requestId", requestId),
                               ("version", "0100"), ("sign", sign)])
        let headers: [String: String] = [
            "Content-Type": "application/json",
            "userId": c.dtspId,
            "timestamp": String(Int(Date().timeIntervalSince1970 * 1000)),
            "access_token": c.sdkToken,
        ]
        let r = try await http("\(cloudriveBase)\(path)", method: "POST", headers: headers, body: env)
        guard let json = r.json else {
            throw Failure(message: "cloudrive HTTP \(r.status): \(short(r.text))")
        }
        return json
    }

    private static func cloudrive(_ c: Creds, path: String,
                                  dataPairs: [(String, Any)]) async throws -> [String: Any] {
        let json = try await cloudriveEnvelope(c, path: path, dataPairs: dataPairs)
        guard is200(json["resultCode"]) else {
            throw Failure(message: "cloudrive 拒绝 resultCode=\(stringify(json["resultCode"])) \(stringify(json["resultMessage"]))")
        }
        if let s = json["data"] as? String,
           let parsed = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] {
            return parsed
        }
        return (json["data"] as? [String: Any]) ?? [:]
    }

    static func getCondition(_ c: Creds) async throws -> [String: Any] {
        try await cloudrive(c,
                            path: "/cheryAppData/vehicleRealtimeData/getVehicleConditionData",
                            dataPairs: [("userId", c.dtspId), ("vin", c.vin)])
    }

    /// 门锁命令（命令枚举与状态相反：命令 "0"=上锁、"1"=解锁，抓包实证，见主 App API.swift）
    private static func doorCommand(_ c: Creds, lock: Bool) async throws -> String {
        let d = try await cloudrive(c,
                                    path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/doorState",
                                    dataPairs: [("doorState", lock ? "0" : "1"),
                                                ("userId", c.dtspId), ("vin", c.vin)])
        let seq = stringify(d["seq"])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    private static func engineCommand(_ c: Creds, start: Bool) async throws -> String {
        let d = try await cloudrive(c,
                                    path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/engineState",
                                    dataPairs: [("engineState", start ? "1" : "0"),
                                                ("engineTime", "15"),
                                                ("userId", c.dtspId), ("vin", c.vin)])
        let seq = stringify(d["seq"])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    /// 寻车：data 只有 {userId, vin}；非 200 时 resultMessage 原样抛出
    /// （如连发时的 628「远控正在执行，请稍后重试」），与主 App 同口径
    private static func findCarCommand(_ c: Creds) async throws {
        let json = try await cloudriveEnvelope(c,
                                               path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/findCar",
                                               dataPairs: [("userId", c.dtspId), ("vin", c.vin)])
        guard is200(json["resultCode"]) else {
            let msg = stringify(json["resultMessage"])
            throw Failure(message: msg.isEmpty
                ? "寻车失败 resultCode=\(stringify(json["resultCode"]))" : msg)
        }
    }

    /// 空调 / 座椅命令族（统一端点 airState）：开空调时带目标温度、关时温度位
    /// 传 "0"；座椅字段至多一个，插在 airType 与 userId 之间（data 顺序与
    /// 主 App API.swift 逐字一致，抓包实证）
    private static func airCommand(_ c: Creds, on: Bool, temperature: String,
                                   seat: (key: String, value: String)? = nil) async throws -> String {
        var pairs: [(String, Any)] = [("airState", on ? "1" : "0"),
                                      ("airTemperature", temperature),
                                      ("airTime", "15"),
                                      ("airType", "1")]
        if let seat { pairs.append((seat.key, seat.value)) }
        pairs.append(("userId", c.dtspId))
        pairs.append(("vin", c.vin))
        let d = try await cloudrive(c,
                                    path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/airState",
                                    dataPairs: pairs)
        let seq = stringify(d["seq"])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    /// 车窗命令（与主 App API.swift 逐字一致）：data 顺序 {userId, vin, windowState}；
    /// 命令枚举 "1"=通风、"0"=关闭、"3"=全开（与状态枚举不同，状态关闭是 "2"）
    private static func windowCommand(_ c: Creds, state: String) async throws -> String {
        let d = try await cloudrive(c,
                                    path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/windowState",
                                    dataPairs: [("userId", c.dtspId), ("vin", c.vin),
                                                ("windowState", state)])
        let seq = stringify(d["seq"])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    /// 天窗命令（与主 App API.swift 逐字一致）：data 顺序 {sunroofOperateState,
    /// sunroofState="11", sunroofType="0", userId, vin}；命令枚举 "1"=打开、
    /// "2"=翘起、"0"=关闭（状态枚举是 2=关闭、1=翘起、7=已打开，别混）
    private static func sunroofCommand(_ c: Creds, op: String) async throws -> String {
        let d = try await cloudrive(c,
                                    path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/sunroofOperateState",
                                    dataPairs: [("sunroofOperateState", op),
                                                ("sunroofState", "11"),
                                                ("sunroofType", "0"),
                                                ("userId", c.dtspId), ("vin", c.vin)])
        let seq = stringify(d["seq"])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    /// 后备箱解锁（与主 App API.swift 同口径）：data 只有 {userId, vin}；
    /// 官方不轮询 remoteResult/find，resultCode 200 + seq 即下发成功；
    /// 非 200 时 resultMessage 原样抛出（如 628 远控正在执行）
    private static func trunkCommand(_ c: Creds) async throws {
        let json = try await cloudriveEnvelope(c,
                                               path: "/cheryAppControl/vehicleRemoteControl/vehicleCommand/trunkLock",
                                               dataPairs: [("userId", c.dtspId), ("vin", c.vin)])
        guard is200(json["resultCode"]) else {
            let msg = stringify(json["resultMessage"])
            throw Failure(message: msg.isEmpty
                ? "后备箱解锁失败 resultCode=\(stringify(json["resultCode"]))" : msg)
        }
        var dataDict: [String: Any]?
        if let s = json["data"] as? String {
            dataDict = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
        } else {
            dataDict = json["data"] as? [String: Any]
        }
        if stringify(dataDict?["seq"]).isEmpty {
            throw Failure(message: "指令没返回 seq")
        }
    }

    private static func findResultDetail(_ c: Creds, seq: String) async throws -> (result: Int, codeMsg: String?) {
        do {
            let d = try await cloudrive(c,
                                        path: "/cheryAppControl/remoteResult/find",
                                        dataPairs: [("seq", seq), ("userId", c.dtspId), ("vin", c.vin)])
            let result: Int
            if let n = d["result"] as? NSNumber { result = n.intValue } else { result = -1 }
            let msg = d["codeMsg"] as? String
            return (result, (msg?.isEmpty == false) ? msg : nil)
        } catch let e as Failure where e.message.contains("resultCode=1008") {
            return (-1, nil)
        }
    }

    /// 轮询确认：result=0 成功；result=1 带 codeMsg 是终局失败、原样抛出；
    /// 轮询到底未确认如实失败（控件显示失败态，绝不假报成功）
    private static func confirm(_ c: Creds, seq: String) async throws {
        for _ in 0..<10 {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let detail = try await findResultDetail(c, seq: seq)
            if detail.result == 0 { return }
            if detail.result == 1, let msg = detail.codeMsg {
                throw Failure(message: msg)
            }
        }
        throw Failure(message: "执行结果未确认")
    }

    // MARK: - 执行入口（控制中心控件与小组件按钮共用同一套）

    /// v110 执行反馈：扩展内 Intent 没有任何系统提示面（Lu 实测点完毫无
    /// 反应）——成功 / 失败都发一条本地通知送达（App 已获通知授权为前提，
    /// 未授权时系统静默丢弃、不报错）；同时刷新控制中心各控件的开关态。
    /// 失败仍旧原样抛错（控件失败态行为不变），通知只是补上「看得见」这层。
    /// optimistic = 本次动作在车况里的目标状态（字段 → 目标值）：动作已经
    /// remoteResult 确认执行，但车况回读（T-BOX 上报）滞后、常还带着动作前
    /// 的旧值——refreshSnapshot 据此轮询等上报跟上，跟不上就以动作结果为准
    /// 覆盖，避免把旧状态写回快照让组件「执行成功却纹丝不动」（v137）。
    private static func run(_ successMessage: String,
                            optimistic: [String: String] = [:],
                            _ body: (Creds) async throws -> Void) async throws {
        do {
            let creds = try requireCreds()
            try await authorize(creds)
            try await body(creds)
            await refreshSnapshot(creds, optimistic: optimistic)
        } catch let f as Failure {
            notify(f.message)
            reloadControls()
            throw f
        } catch {
            notify("执行失败：\(error.localizedDescription)")
            reloadControls()
            throw error
        }
        notify(successMessage)
        reloadControls()
    }

    /// 本地通知（立即投递）：标题恒为 App 名，正文是结果文案 / 失败原文。
    /// v111：发送前先读设置页「执行结果通知」开关（App Group，主 App 写，
    /// 缺省 = 开）；关了只跳过通知，执行 / 控件刷新 / 忙碌态都不受影响。
    private static func notify(_ text: String) {
        if let defaults = UserDefaults(suiteName: groupID),
           defaults.object(forKey: notifyEnabledKey) as? Bool == false { return }
        let content = UNMutableNotificationContent()
        content.title = "瑞云智行"
        content.body = text
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString,
                                        content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - v111 小组件忙碌标记（点下立刻转圈，只走小组件按钮路径）

    /// 桌面小组件的 kind（CheryCarWidgets.swift 里 CarWidget 的
    /// StaticConfiguration kind）：忙碌标记只影响这一个 kind，v137 起
    /// mark/clear 改走 reloadTimelines(ofKind:) 定向重载，不再用
    /// reloadAllTimelines 把其它重载一起裹进来挤占重载预算。
    static let widgetKind = "CheryCarWidget"

    /// 写忙碌标记并立刻重载小组件时间线：被点格子随即重渲染成转圈
    /// 「执行中」。只由小组件按钮的 Intent 在任何网络请求之前调用；
    /// 控制中心控件用的 Intent 不调这里，行为不受影响。
    /// v149 改按动作分键（widgetBusy.v2 存 [动作: 时间戳] 字典）：
    /// v111 的单槽标记有两个实锤毛病——后点的动作覆盖先点的标记、
    /// 先完成动作的 clearBusy 把还在执行的标记一并清掉。分键后各
    /// 按钮的执行态互不干扰；60 秒陈旧阈值在 Provider 读侧保留。
    static func markBusy(_ action: String) {
        guard let defaults = UserDefaults(suiteName: groupID) else { return }
        var map = defaults.dictionary(forKey: busyKey) as? [String: Double] ?? [:]
        map[action] = Date().timeIntervalSince1970
        defaults.set(map, forKey: busyKey)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    /// 清自己这个动作的忙碌标记并重载（其余动作的标记不动）。各小
    /// 组件 Intent 用 defer 收口——成功（快照已由 run 内
    /// refreshSnapshot 回写，这里再重载一次让按钮随乐观写回翻成新
    /// 状态面）/ 失败抛错 / 任务取消都必经此地，不残留。同时记一笔
    /// 完成时刻 lastActionKey：Provider 的 getTimeline 据此在动作
    /// 刚结束的窗口内跳过自拉，保证这次「翻面」重载立刻出图（见
    /// CheryCarWidgets.swift getTimeline 的 v149 根因注释）。
    static func clearBusy(_ action: String) {
        guard let defaults = UserDefaults(suiteName: groupID) else { return }
        var map = defaults.dictionary(forKey: busyKey) as? [String: Double] ?? [:]
        map.removeValue(forKey: action)
        defaults.set(map, forKey: busyKey)
        defaults.set(Date().timeIntervalSince1970, forKey: lastActionKey)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    /// 控制中心控件刷新：开关态读快照，动作后逐 kind 通知系统重读
    /// （reloadAllTimelines 只管小组件时间线，控件要走这个专用口）；
    /// v141 控件随成对动作合并成开关收敛到 10 个，kind 列表同步
    /// （Button 控件无状态，重读一遍无副作用，一并刷）
    private static func reloadControls() {
        for kind in ["com.lu6618.cherycar.controls.lock",
                     "com.lu6618.cherycar.controls.air",
                     "com.lu6618.cherycar.controls.engine",
                     "com.lu6618.cherycar.controls.find",
                     "com.lu6618.cherycar.controls.windows",
                     "com.lu6618.cherycar.controls.windowVentilate",
                     "com.lu6618.cherycar.controls.sunroof",
                     "com.lu6618.cherycar.controls.sunroofTilt",
                     "com.lu6618.cherycar.controls.trunk",
                     "com.lu6618.cherycar.controls.seatHeat"] {
            ControlCenter.shared.reloadControls(ofKind: kind)
        }
    }

    static func performLock() async throws {
        try await run("已锁车", optimistic: ["doorLock": "0"]) { c in
            let seq = try await doorCommand(c, lock: true)
            try await confirm(c, seq: seq)
        }
    }

    static func performUnlock() async throws {
        try await run("已解锁", optimistic: ["doorLock": "1"]) { c in
            let seq = try await doorCommand(c, lock: false)
            try await confirm(c, seq: seq)
        }
    }

    static func performEngineStart() async throws {
        try await run("已远程启动", optimistic: ["engineState": "1"]) { c in
            let seq = try await engineCommand(c, start: true)
            try await confirm(c, seq: seq)
        }
    }

    /// 熄火（v137 新增控件）：engineCommand(start:false)，同启动走轮询确认
    static func performEngineStop() async throws {
        try await run("已熄火", optimistic: ["engineState": "0"]) { c in
            let seq = try await engineCommand(c, start: false)
            try await confirm(c, seq: seq)
        }
    }

    /// 寻车不轮询（官方 App 即发即走）：命令被接受即完成
    static func performFindCar() async throws {
        try await run("寻车成功") { c in
            try await findCarCommand(c)
        }
    }

    /// 车窗三态（v137 新增控件）：state 是命令值，statusValue 是执行后
    /// 四窗状态的目标值（快照 windowsClosed 据四窗状态推导，乐观覆盖到
    /// 状态层）：通风 命令"1"→状态"1"；全开 命令"3"→状态"3"；关闭 命令"0"→状态"2"
    private static func performWindow(state: String, message: String, statusValue: String) async throws {
        let optimistic = Dictionary(uniqueKeysWithValues:
            ["frontLeftWindowState", "frontRightWindowState",
             "backLeftWindowState", "backRightWindowState"].map { ($0, statusValue) })
        try await run(message, optimistic: optimistic) { c in
            let seq = try await windowCommand(c, state: state)
            try await confirm(c, seq: seq)
        }
    }

    static func performWindowVentilate() async throws {
        try await performWindow(state: "1", message: "车窗已通风", statusValue: "1")
    }

    static func performWindowOpen() async throws {
        try await performWindow(state: "3", message: "车窗已打开", statusValue: "3")
    }

    static func performWindowClose() async throws {
        try await performWindow(state: "0", message: "车窗已关闭", statusValue: "2")
    }

    /// 天窗打开（v137 新增控件）：带官方本地拦截——当前翘起（状态
    /// sunroofOperateState == "1"）时不发命令，直接以「请先关闭天窗」
    /// 失败反馈收口（与主 App notifySunroofTiltedBlock 同口径）。车况
    /// 读不到时无从判定翘起，照常下发（扩展侧没有主 App 的缓存车况）
    static func performSunroofOpen() async throws {
        try await run("天窗已打开", optimistic: ["sunroofOperateState": "7"]) { c in
            if let cond = try? await getCondition(c),
               stringify(cond["sunroofOperateState"]) == "1" {
                throw Failure(message: "请先关闭天窗")
            }
            let seq = try await sunroofCommand(c, op: "1")
            try await confirm(c, seq: seq)
        }
    }

    static func performSunroofTilt() async throws {
        try await run("天窗已翘起", optimistic: ["sunroofOperateState": "1"]) { c in
            let seq = try await sunroofCommand(c, op: "2")
            try await confirm(c, seq: seq)
        }
    }

    static func performSunroofClose() async throws {
        try await run("天窗已关闭", optimistic: ["sunroofOperateState": "2"]) { c in
            let seq = try await sunroofCommand(c, op: "0")
            try await confirm(c, seq: seq)
        }
    }

    /// 后备箱解锁（v137 新增控件）：官方不轮询，命令被接受即完成；
    /// 状态 trunkDoor 实测 0=关闭、1=已解锁/打开
    static func performTrunkUnlock() async throws {
        try await run("后备箱已解锁", optimistic: ["trunkDoor": "1"]) { c in
            try await trunkCommand(c)
        }
    }

    /// 主驾座椅加热开/关（v137 新增控件）：基础块照主 App seatOrder 口径
    /// 按当下空调语境带全——空调开着 → airState "1" + 当前目标温度
    /// （lAreaTemp 一位小数，读不到兜底 20.0）；关着 → "0" + 温度 "0"，
    /// 避免只切座椅顺带把空调打开。加热发 "2" 后状态回 3（最高档），
    /// 乐观目标值按状态口径写 "3"；关的目标值 "0"
    static func performDriverSeatHeat(on: Bool) async throws {
        try await run(on ? "主驾座椅加热已开" : "主驾座椅加热已关",
                      optimistic: ["dSeatHeatingState": on ? "3" : "0"]) { c in
            var baseOn = false
            var temperature = "0"
            if let cond = try? await getCondition(c),
               stringify(cond["airState"]) == "0" {
                baseOn = true
                let t = Double(stringify(cond["lAreaTemp"])) ?? 20.0
                temperature = String(format: "%.1f", t)
            }
            let seq = try await airCommand(c, on: baseOn, temperature: temperature,
                                           seat: ("dSeatHeatingState", on ? "2" : "0"))
            try await confirm(c, seq: seq)
        }
    }

    static func performAir(on: Bool) async throws {
        try await run(on ? "空调已开" : "空调已关",
                      optimistic: ["airState": on ? "0" : "1"]) { c in
            var temperature = "0"
            if on {
                // 开空调带当前目标温度：读一次车况取 lAreaTemp，读不到兜底 20.0（同主 App 口径）
                temperature = "20.0"
                if let cond = try? await getCondition(c) {
                    let t = stringify(cond["lAreaTemp"])
                    if !t.isEmpty { temperature = t }
                }
            }
            let seq = try await airCommand(c, on: on, temperature: temperature)
            try await confirm(c, seq: seq)
        }
    }

    /// 空调翻转（小组件按钮用）：现读车况定当前开关，再发反向命令
    /// （状态枚举 LdkAirState：0=开 / 1=关，与命令枚举相反）
    static func performAirToggle() async throws {
        // 前置读车况不在 run 的通知范围内，失败在这里补发（与 run 同口径）；
        // performAir 内部的成败由 run 负责，不会重复发
        let isOn: Bool
        do {
            let creds = try requireCreds()
            let cond = try await getCondition(creds)
            isOn = stringify(cond["airState"]) == "0"
        } catch let f as Failure {
            notify(f.message)
            reloadControls()
            throw f
        }
        try await performAir(on: !isOn)
    }

    // MARK: - v141 开关合并（成对动作 → 一个开关，方向执行时现判）

    /// 快照里的状态值（本地读 App Group 快照 JSON）：新鲜车况拉不到时
    /// 退回它判开关方向；字段不存在（旧版快照）返回 ""
    private static func snapshotField(_ key: String) -> String {
        guard let defaults = UserDefaults(suiteName: groupID),
              let data = defaults.data(forKey: snapshotKey),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return "" }
        return stringify(obj[key])
    }

    /// 开关方向判定的前置读（与 performAirToggle 同构）：凭据缺失在这里
    /// 补发通知后原样抛出；车况现拉优先、拉不到退快照，由各开关的
    /// decide 闭包据 (新鲜车况?, 快照读值) 定方向——绝不拿可能过期的
    /// 单一来源判反
    private static func toggleDirection<T>(_ decide: ([String: Any]?, (String) -> String) -> T) async throws -> T {
        do {
            let creds = try requireCreds()
            let fresh = try? await getCondition(creds)
            return decide(fresh, { snapshotField($0) })
        } catch let f as Failure {
            notify(f.message)
            reloadControls()
            throw f
        }
    }

    /// 发动机开关（合并远程启动 / 熄火）：运行中 → 熄火，否则启动。
    /// 状态口径与首页大按钮一致：engineState 有值且非 "0" = 运行中，
    /// "0" / 无数据 = 未启动
    static func performEngineToggle() async throws {
        let running: Bool = try await toggleDirection { fresh, snap in
            let es = fresh != nil ? stringify(fresh?["engineState"]) : snap("engineState")
            return !es.isEmpty && es != "0" && es != "-"
        }
        if running {
            try await performEngineStop()
        } else {
            try await performEngineStart()
        }
    }

    /// 车窗开关（合并打开 / 关闭车窗；通风不并入）：四窗全关 → 全开，
    /// 任一未关 → 全关。新鲜车况看四窗状态，退快照看 windowsClosed
    static func performWindowToggle() async throws {
        let closed: Bool = try await toggleDirection { fresh, snap in
            if let fresh {
                let keys = ["frontLeftWindowState", "frontRightWindowState",
                            "backLeftWindowState", "backRightWindowState"]
                return keys.allSatisfy { stringify(fresh[$0]) == "2" }
            }
            return snap("windowsClosed") == "1"
        }
        if closed {
            try await performWindowOpen()
        } else {
            try await performWindowClose()
        }
    }

    /// 天窗开关（合并打开 / 关闭天窗；翘起不并入）：关着（状态 "2"）
    /// → 开；开着（"7"）/ 翘起（"1"）/ 动作中 → 关。两边都读不到时
    /// 走打开（performSunroofOpen 自带翘起本地拦截兜底）
    static func performSunroofToggle() async throws {
        let state: String = try await toggleDirection { fresh, snap in
            fresh != nil ? stringify(fresh?["sunroofOperateState"]) : snap("sunroofOperateState")
        }
        if state == "2" || state.isEmpty || state == "-" {
            try await performSunroofOpen()
        } else {
            try await performSunroofClose()
        }
    }

    /// 主驾座椅加热开关（合并开 / 关）：状态 > 0 = 开着 → 关，
    /// 否则开（与主 App driverSeatHeatingOn 同口径）
    static func performSeatHeatToggle() async throws {
        let on: Bool = try await toggleDirection { fresh, snap in
            let raw = fresh != nil ? stringify(fresh?["dSeatHeatingState"]) : snap("dSeatHeatingState")
            return (Int(raw) ?? 0) > 0
        }
        try await performDriverSeatHeat(on: !on)
    }

    // MARK: - 快照回写（与主 App WidgetBridge.write 同字段同口径）

    /// 动作完成后回读车况并回写快照：控制中心开关与桌面小组件的
    /// 状态都读这份快照，回写后系统重读，开关态/数值随之刷新。
    /// 车名/车牌不在车况里，沿用旧快照的值；回读失败静默跳过（动作本身已成）。
    ///
    /// v137 修复「执行成功但组件状态纹丝不动」：车况是 T-BOX 上报通道，
    /// 滞后于命令执行——动作刚经 remoteResult 确认，回读却常还是动作前
    /// 的旧值，旧版读一次就原样回写，等于把旧状态又钉回快照。现在：
    /// 带 optimistic 目标时最多回读 3 次（间隔 1.5 秒）等上报跟上；
    /// 仍跟不上就以动作结果为准覆盖对应字段（动作已确认执行，上报
    /// 滞后不是没执行）。无目标（寻车）维持单次回读。
    static func refreshSnapshot(_ c: Creds, optimistic: [String: String] = [:]) async {
        guard let defaults = UserDefaults(suiteName: groupID) else { return }
        var fetched: [String: Any]?
        for attempt in 0..<3 {
            if let got = try? await getCondition(c) {
                fetched = got
                let caughtUp = optimistic.allSatisfy { stringify(got[$0.key]) == $0.value }
                if caughtUp { break }
            }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        guard var cond = fetched else { return }
        for (k, v) in optimistic { cond[k] = v }
        storeSnapshot(cond: cond, defaults: defaults)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 快照落盘（refreshSnapshot 与 v148 组件自拉共用）：字段口径与
    /// 主 App WidgetBridge.write 一致（含 v141 的 engineState /
    /// sunroofOperateState / dSeatHeatingState）；车名 / 车牌不在车况
    /// 里，沿用旧快照的值（无旧快照时留空）。
    private static func storeSnapshot(cond: [String: Any], defaults: UserDefaults) {
        func s(_ key: String) -> String { stringify(cond[key]) }
        var carName = "", plate = ""
        if let oldData = defaults.data(forKey: snapshotKey),
           let old = (try? JSONSerialization.jsonObject(with: oldData)) as? [String: Any] {
            carName = stringify(old["carName"])
            plate = stringify(old["plate"])
        }
        let windowKeys = ["frontLeftWindowState", "frontRightWindowState",
                          "backLeftWindowState", "backRightWindowState"]
        let windowsClosed = windowKeys.allSatisfy { s($0) == "2" }
        let snap: [String: Any] = [
            "carName": carName,
            "plate": plate,
            "oilSurplus": s("oilSurplus"),
            "averageFuel": s("averageFuel"),
            "mileageSurplus": s("mileageSurplus"),
            "odometer": s("odometer"),
            "airState": s("airState"),
            "doorLock": s("doorLock"),
            // v141：与主 App WidgetBridge.write 同字段集（开关面判定用）
            "engineState": s("engineState"),
            "sunroofOperateState": s("sunroofOperateState"),
            "dSeatHeatingState": s("dSeatHeatingState"),
            "windowsClosed": windowsClosed,
            "online": s("online") == "1",
            "updatedAt": Date().timeIntervalSince1970,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: snap) else { return }
        defaults.set(data, forKey: snapshotKey)
    }

    /// v148 组件自拉（Provider.getTimeline 专用）：单次只读拉取最新
    /// 车况合并写回快照。失败（无网 / 会话过期 / 解析失败）静默返回，
    /// 调用方回退现有快照出 entry。不做 optimistic 轮询（无动作上下
    /// 文）、不调 reloadAllTimelines（调用方正在构建 timeline，自触
    /// 发重载会成环）。只更新数字快照；车图仍由主 App 渲染。
    static func refreshSnapshotForTimeline(_ c: Creds) async {
        guard let defaults = UserDefaults(suiteName: groupID),
              let cond = try? await getCondition(c) else { return }
        storeSnapshot(cond: cond, defaults: defaults)
    }
}

// MARK: - 扩展内动作 Intent（控制中心控件与小组件按钮共用，绝不打开 App）

/// 锁车开关的 SetValueIntent（控制中心 Toggle 用）：value = 目标锁止状态
struct SetLockStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "锁车开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "上锁")
    var value: Bool

    func perform() async throws -> some IntentResult {
        if value {
            try await WidgetCarClient.performLock()
        } else {
            try await WidgetCarClient.performUnlock()
        }
        return .result()
    }
}

/// 空调开关的 SetValueIntent（控制中心 Toggle 用）：value = 目标开启状态
struct SetAirStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "空调开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "开启")
    var value: Bool

    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performAir(on: value)
        return .result()
    }
}

struct LockCarWidgetIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "上锁"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        // v111：进门先落忙碌标记（锁格与解锁共用同一格，标识同为 "lock"），
        // defer 保证成功 / 失败 / 取消都清
        WidgetCarClient.markBusy("lock")
        defer { WidgetCarClient.clearBusy("lock") }
        try await WidgetCarClient.performLock()
        return .result()
    }
}

struct UnlockCarWidgetIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "解锁"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("lock")
        defer { WidgetCarClient.clearBusy("lock") }
        try await WidgetCarClient.performUnlock()
        return .result()
    }
}

struct FindCarWidgetIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "寻车"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performFindCar()
        return .result()
    }
}

struct AirToggleWidgetIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "空调开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        // 前置读车况阶段也在标记覆盖内（它失败同样要清，defer 一并收口）
        WidgetCarClient.markBusy("air")
        defer { WidgetCarClient.clearBusy("air") }
        try await WidgetCarClient.performAirToggle()
        return .result()
    }
}

/// 发动机开关的 SetValueIntent（v141，控制中心 Toggle 用）：
/// value = 目标运行状态（true 启动 / false 熄火），与锁车/空调开关同构
struct SetEngineStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "发动机开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "启动")
    var value: Bool

    func perform() async throws -> some IntentResult {
        if value {
            try await WidgetCarClient.performEngineStart()
        } else {
            try await WidgetCarClient.performEngineStop()
        }
        return .result()
    }
}

/// 车窗开关的 SetValueIntent（v141，控制中心 Toggle 用）：
/// value = 目标开启状态（true 全开 / false 关闭）
struct SetWindowStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "车窗开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "打开")
    var value: Bool

    func perform() async throws -> some IntentResult {
        if value {
            try await WidgetCarClient.performWindowOpen()
        } else {
            try await WidgetCarClient.performWindowClose()
        }
        return .result()
    }
}

/// 天窗开关的 SetValueIntent（v141，控制中心 Toggle 用）：
/// value = 目标开启状态（true 打开——自带翘起拦截 / false 关闭）
struct SetSunroofStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "天窗开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "打开")
    var value: Bool

    func perform() async throws -> some IntentResult {
        if value {
            try await WidgetCarClient.performSunroofOpen()
        } else {
            try await WidgetCarClient.performSunroofClose()
        }
        return .result()
    }
}

/// 主驾座椅加热开关的 SetValueIntent（v141，控制中心 Toggle 用）：
/// value = 目标开启状态
struct SetSeatHeatStateIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "主驾座椅加热开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false

    @Parameter(title: "开启")
    var value: Bool

    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performDriverSeatHeat(on: value)
        return .result()
    }
}

/// 小组件专用发动机开关 Intent（v141）：点按按最新状态翻转，
/// 进门先写忙碌标记 + defer 清理（与 v111 起的小组件分工一致）
struct WidgetEngineToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "发动机开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("engine")
        defer { WidgetCarClient.clearBusy("engine") }
        try await WidgetCarClient.performEngineToggle()
        return .result()
    }
}

/// 小组件专用车窗开关 Intent（v141）：点按按最新状态翻转
struct WidgetWindowToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "车窗开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("windows")
        defer { WidgetCarClient.clearBusy("windows") }
        try await WidgetCarClient.performWindowToggle()
        return .result()
    }
}

/// 小组件专用天窗开关 Intent（v141）：点按按最新状态翻转
struct WidgetSunroofToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "天窗开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("sunroof")
        defer { WidgetCarClient.clearBusy("sunroof") }
        try await WidgetCarClient.performSunroofToggle()
        return .result()
    }
}

/// 小组件专用主驾座椅加热开关 Intent（v141）：点按按最新状态翻转
struct WidgetSeatHeatToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "主驾座椅加热开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("seatHeat")
        defer { WidgetCarClient.clearBusy("seatHeat") }
        try await WidgetCarClient.performSeatHeatToggle()
        return .result()
    }
}

/// 小组件专用寻车 Intent（v111）：同上，只差忙碌标记
struct WidgetFindCarIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "寻车"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("find")
        defer { WidgetCarClient.clearBusy("find") }
        try await WidgetCarClient.performFindCar()
        return .result()
    }
}

// MARK: - v137 新增动作的 Intent（控制中心控件用无忙碌标记版 +
// 小组件按钮用带忙碌标记版，成对出现，与寻车的既有分工一致；
// 全部 isDiscoverable = false，不进快捷指令目录——v136 规矩。
// v141：成对的开/关 Intent 已随开关合并删除（发动机/车窗/天窗/
// 座椅加热走上方的 SetValueIntent + Widget*ToggleIntent），
// 这里只剩无对偶的三个动作：车窗通风 / 天窗翘起 / 解锁后备箱）

struct WindowVentilateIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "车窗通风"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performWindowVentilate()
        return .result()
    }
}

struct WidgetWindowVentilateIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "车窗通风"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("winVent")
        defer { WidgetCarClient.clearBusy("winVent") }
        try await WidgetCarClient.performWindowVentilate()
        return .result()
    }
}







struct SunroofTiltIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "天窗翘起"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performSunroofTilt()
        return .result()
    }
}

struct WidgetSunroofTiltIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "天窗翘起"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("roofTilt")
        defer { WidgetCarClient.clearBusy("roofTilt") }
        try await WidgetCarClient.performSunroofTilt()
        return .result()
    }
}



struct TrunkUnlockIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "解锁后备箱"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        try await WidgetCarClient.performTrunkUnlock()
        return .result()
    }
}

struct WidgetTrunkUnlockIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "解锁后备箱"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("trunk")
        defer { WidgetCarClient.clearBusy("trunk") }
        try await WidgetCarClient.performTrunkUnlock()
        return .result()
    }
}
