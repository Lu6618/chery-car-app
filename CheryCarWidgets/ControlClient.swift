import AppIntents
import CryptoKit
import Foundation
import Security
import UIKit
import UserNotifications
import WidgetKit

/// 小组件交互按钮的车控客户端（v97 自包含；控制中心 Intent 在
/// ControlCenterIntents.swift）。
///
/// 为什么自包含：控制中心与小组件按钮跑在扩展进程里，用不了主 App 目标的
/// 代码。本文件把发命令所需的最小链路按主 App API.swift / Crypto.swift 的
/// 同算法、同参数、同字段顺序复刻一份：
///   凭据镜像（主 App SharedCreds 写进 App Group 的 shared.creds.v1）
///   → ASD 链（公钥接口 → RSA PKCS#1 v1.5 加密 PIN → 车控密码校验路径）
///   → cloudrive 信封（签名经授权服务 授权签名接口 换取，v155：密钥只在
///     服务器、包内不再持有本地签名密钥）发命令
///   → 结果查询接口 轮询确认（寻车不轮询，同官方 App 口径）
///   → 回读车况按 WidgetBridge 同格式回写快照，开关状态随之刷新。
/// 全程在扩展进程后台执行，绝不打开 App（Lu 定）。凭据缺失 / 过期 /
/// 车端拒绝时 Intent 直接抛错，系统显示失败态，不假报成功。
///
/// v150 宿主变更：本文件加入主 App
/// target 成为双 target 成员——下方 11 个小组件按钮 Intent 遵循
/// LiveActivityIntent，按苹果文档其 perform 改在 App 进程（后台
/// 拉起、无界面）执行，于是 perform 内能合法起灵动岛（Activity
/// .request 的「仅前台可启动」豁免正是给 LiveActivityIntent）；
/// 凭据仍读 App Group 镜像、执行链与口径和扩展进程时代逐字
/// 一致。扩展侧保留编译副本只为组件视图能引用 Button(intent:)。
/// 控制中心控件的 Intent 在 ControlCenterIntents.swift（扩展
/// 独占、宿主与呈现都不变）。
enum WidgetCarClient {

    struct Creds {
        var sdkToken: String
        var asdId: String
        var dtspId: String
        var vin: String
        var pin: String?
        /// v155：授权服务按手机号验名单换签名，镜像必须带手机号
        /// （主 App SharedCreds.syncSession 同步；旧版镜像没有此字段，
        /// loadCreds 直接判凭据未同步、提示先打开 App，与缺凭据同口径）
        var phone: String
        /// 通道标记（镜像里的 channel 原始值；空 = 旧镜像
        /// 未同步，视同 A 线）。v165 起 ASC 会话在扩展侧按
        /// NTSP 分发（各命令函数内按 channel 分支）
        var channel: String = ""
        /// v161：PIN 链车控密码校验的 platform 参数（镜像
        /// 缺失时默认 1，与主 App 老会话默认同口径）
        var platform: Int = 1
        /// 按车能力集（v185）：主 App 拉到权限表派生后随会话
        /// 镜像同步的能力键数组；镜像里键缺失 = 还没表 →
        /// nil（与空数组不区分：扩展侧一律按 fail-closed
        /// 「未知 = 不支持」处理，见 requireCapability）
        var capabilities: [String]? = nil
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
    /// v150 灵动岛终态文案的登记处：run() 是成败文案的唯一汇聚点
    /// （成功记成功文案、失败记失败原文），前置读车况阶段的失败
    /// （performAirToggle / toggleDirection 的 catch）在抛错前也
    /// 在此登记——CarActivityRunner 收尾时读它更新活动终态，与
    /// 结果通知同一串文案、不另造口径。每次动作开始由
    /// resetOutcome 清空，防读到上一次的残留。
    private(set) static var lastOutcome: (success: Bool, message: String)?

    static func resetOutcome() { lastOutcome = nil }
    /// 设置页「执行结果通知」开关（App Group，主 App 写、扩展读，缺省 = 开）
    static let notifyEnabledKey = "notify.enabled.v1"
    private static let appId = Obf.s([0x6C, 0x0D, 0x7E, 0x7A, 0x7C, 0xCB, 0xA6, 0x1E, 0x67, 0x00, 0x78, 0x7B, 0x78, 0xCA, 0xA6, 0x14, 0x6F, 0x01])
    private static let cloudriveBase = Obf.s([0x37, 0x4C, 0x3C, 0x39, 0x3F, 0xC8, 0xBB, 0x03, 0x3C, 0x54, 0x27, 0x3C, 0x28, 0x80, 0xFD, 0x5A, 0x3A, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xBA, 0x41, 0x26, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xBA, 0x4F, 0x30, 0x55])
    private static let authBase = Obf.s([0x37, 0x4C, 0x3C, 0x39, 0x3F, 0xC8, 0xBB, 0x03, 0x3E, 0x4D, 0x3C, 0x21, 0x62, 0xC4, 0xAD, 0x14, 0x69, 0x0E, 0x70, 0x67, 0x34, 0x8B, 0xEE])
    private static let asdBase = Obf.s([0x37, 0x4C, 0x3C, 0x39, 0x3F, 0xC8, 0xBB, 0x03, 0x3E, 0x48, 0x38, 0x64, 0x20, 0x9B, 0xFB, 0x42, 0x3C, 0x54, 0x27, 0x3C, 0x28, 0xDC, 0xF9, 0x55, 0x3C, 0x50, 0x2D, 0x3B, 0x35, 0xDC, 0xF7, 0x43, 0x32, 0x17, 0x29, 0x3A, 0x28, 0xDD, 0xE2, 0x1D])
    // cloudrive 关键路径（v156 起与基址同口径编码存储）
    private static let pCondition = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7C, 0x29, 0x3D, 0x2D, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xA0, 0xF1, 0x4D, 0x33, 0x4C, 0x21, 0x24, 0x29, 0xB6, 0xF5, 0x58, 0x3E, 0x17, 0x2F, 0x2C, 0x38, 0xA4, 0xF1, 0x44, 0x36, 0x5B, 0x24, 0x2C, 0x0F, 0x9D, 0xFA, 0x48, 0x36, 0x4C, 0x21, 0x26, 0x22, 0xB6, 0xF5, 0x58, 0x3E])
    private static let pDoor = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x96, 0xFB, 0x43, 0x2D, 0x6B, 0x3C, 0x28, 0x38, 0x97])
    private static let pEngine = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x97, 0xFA, 0x4B, 0x36, 0x56, 0x2D, 0x1A, 0x38, 0x93, 0xE0, 0x49])
    private static let pFind = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x94, 0xFD, 0x42, 0x3B, 0x7B, 0x29, 0x3B])
    private static let pAir = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x93, 0xFD, 0x5E, 0x0C, 0x4C, 0x29, 0x3D, 0x29])
    private static let pWindow = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x85, 0xFD, 0x42, 0x3B, 0x57, 0x3F, 0x1A, 0x38, 0x93, 0xE0, 0x49])
    private static let pSunroof = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x81, 0xE1, 0x42, 0x2D, 0x57, 0x27, 0x2F, 0x03, 0x82, 0xF1, 0x5E, 0x3E, 0x4C, 0x2D, 0x1A, 0x38, 0x93, 0xE0, 0x49])
    private static let pTrunk = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x86, 0xE6, 0x59, 0x31, 0x53, 0x04, 0x26, 0x2F, 0x99])
    private static let pResult = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4A, 0x2D, 0x24, 0x23, 0x86, 0xF1, 0x7E, 0x3A, 0x4B, 0x3D, 0x25, 0x38, 0xDD, 0xF2, 0x45, 0x31, 0x5C])
    // v184 哨兵模式命令路径（与主 App API.swift 的 pSentinel 同一份编码）
    private static let pSentinel = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x81, 0xF1, 0x42, 0x2B, 0x51, 0x26, 0x2C, 0x20, 0xA1, 0xE3, 0x45, 0x2B, 0x5B, 0x20])

    // MARK: - 凭据镜像（主 App SharedCreds 写入，本侧只读）

    static func loadCreds() -> Creds? {
        var obj: [String: Any]?
        if let defaults = UserDefaults(suiteName: groupID),
           let data = defaults.data(forKey: credsKey) {
            obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        // v160 兜底：组读不到（自签证书无此组）→ 钥匙串副本
        // （主 App SharedCreds 双写，默认访问组跨签名互通）
        if obj == nil,
           let json = SharedKeychain.load(account: SharedKeychain.credsAccount),
           let data = json.data(using: .utf8) {
            obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        guard let obj else { return nil }
        func s(_ k: String) -> String { (obj[k] as? String) ?? "" }
        let sdk = s(K.sdkToken), dtsp = s(K.dtspId), vin = s(K.vin)
        let phone = s(K.phone)
        guard !sdk.isEmpty, !dtsp.isEmpty, !vin.isEmpty, !phone.isEmpty else { return nil }
        let pin = s(K.pin)
        let platform = (obj[K.platform] as? NSNumber)?.intValue ?? 1
        let caps = obj[K.capabilities] as? [String]
        return Creds(sdkToken: sdk, asdId: s(K.asdId), dtspId: dtsp,
                     vin: vin, pin: pin.isEmpty ? nil : pin, phone: phone,
                     channel: s(K.channel), platform: platform,
                     capabilities: caps)
    }

    private static func requireCreds() throws -> Creds {
        guard let creds = loadCreds() else {
            throw Failure(message: "未登录或凭据未同步，请先打开瑞云智行 App")
        }
        // v165：ASC 车已接入 NTSP（见下方 NTSP 段）——A 线与
        // ASC 在各命令函数内按 creds.channel 分发，不再拦截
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

    // MARK: - 加密（与主 App Crypto.swift 同算法；信封签名 v155 起
    // 改走授权服务，本地 SHA-256 签名助手已随之删除）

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
            K.authorization: c.sdkToken,
            K.userId: c.asdId,
            K.nonce: randomHex(32),
            K.timestamp: String(Int(Date().timeIntervalSince1970 * 1000)),
            K.xAppId: K.chery,
        ]
        let r = try await http("\(asdBase)\(path)", method: "POST",
                               headers: headers, body: orderedJSON(bodyPairs))
        guard let json = r.json else {
            throw Failure(message: "ASD \(path) HTTP \(r.status): \(short(r.text))")
        }
        guard stringify(json[K.code]) == "000000" else {
            throw Failure(message: "ASD \(path) code=\(stringify(json[K.code])): \(short(r.text))")
        }
        return json[K.body]
    }

    /// 静默验证：镜像里没预存 PIN 直接失败（控件不弹任何输入框）；
    /// 服务端拒绝后如实抛错——扩展侧不清镜像（清预存是主 App 的事，
    /// 下次打开 App 时主链会处理并同步清掉镜像）。
    /// v165：返回校验产物 jtwToken——A 线命令不用它（照旧丢弃），
    /// ASC 线的 vc 请求要带 x-rc-pwd，故 run() 把它透传给命令体
    @discardableResult
    private static func authorize(_ c: Creds) async throws -> String {
        guard let pin = c.pin, !pin.isEmpty else {
            throw Failure(message: "未预存车控密码，请先打开瑞云智行 App 在设置里预存")
        }
        let body = try await asdPost(c, path: K.asdPublicKeyPath,
                                     bodyPairs: [(K.channelCode, K.chery)])
        let dict = body as? [String: Any]
        let key = [dict?[K.publicKey], dict?[K.publickey], dict?[K.key]]
            .compactMap { $0 as? String }.first ?? ""
        guard !key.isEmpty else { throw Failure(message: "获取车控公钥失败") }
        guard let password = rsaPkcs1EncryptBase64(publicKeyB64: key, plaintext: pin) else {
            throw Failure(message: "车控密码加密失败")
        }
        let validBody = try await asdPost(c, path: K.asdValidPath,
                              bodyPairs: [(K.platform, c.platform), (K.vin, c.vin), (K.type, 0),
                                          (K.password, password), (K.channelCode, K.chery),
                                          (K.tid, c.asdId)])
        return stringify((validBody as? [String: Any])?[K.jtwToken])
    }

    // MARK: - cloudrive（状态 / 控制）

    /// 向授权服务换一个信封签名（v155，与主 App CheryAPI.fetchSign
    /// 同契约）：服务端按手机号名单校验后才签，签名密钥只在服务
    /// 器、包内不再持有。403 时服务端消息原样作 Failure 抛出
    /// ——run() 会按既有口径把它发成结果通知；网络失败明说授权
    /// 服务连接问题，不冒充车端错误
    /// 本机设备 id（v156 设备绑定，与主 App CheryAPI.设备标识 同
    /// 口径）：identifierForVendor——同一 vendor 下主 App 与 appex
    /// 取值一致，appex 在扩展进程内自取，不经 SharedCreds 镜像
    private static var deviceId: String {
        UIDevice.current.identifierForVendor?.uuidString ?? ""
    }

    private static func fetchSign(_ c: Creds, data: String, requestId: String) async throws -> String {
        // v156：运行时状态异常时按普通连接失败收口（与主 App 同口径同文案）
        guard RuntimeState.ok() else {
            throw Failure(message: "授权服务连接失败，请检查网络后重试")
        }
        // v157：与主 App 同步——请求体改用 JSONSerialization 拼字典，
        // 信封为真实嵌套对象；data 仍是 orderedJSON 有序字符串，
        // 签名对象一字不变
        let envelope: [String: Any] = [K.appIdKey: appId, K.dataKey: data,
                                       K.requestIdKey: requestId, K.versionKey: K.versionValue]
        let payload: [String: Any] = [K.phone: c.phone, K.sdkToken: c.sdkToken,
                                      K.userId: c.dtspId, K.vin: c.vin,
                                      K.deviceId: deviceId,
                                      K.envelope: envelope]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload),
              let body = String(data: bodyData, encoding: .utf8) else {
            throw Failure(message: "授权服务连接失败，请检查网络后重试")
        }
        // v171：与主 App 同步——网络失败自动重试两轮（1s / 2.5s）
        // 再报连接失败（一次性执行场景没有用户补点，见 API.swift）
        var signed: HTTPResult? = nil
        var attempt = 0
        while signed == nil {
            do {
                signed = try await http("\(authBase)\(K.authSignPath)", method: "POST",
                                        headers: ["Content-Type": "application/json"], body: body)
            } catch {
                attempt += 1
                if attempt > 2 {
                    throw Failure(message: "授权服务连接失败，请检查网络后重试")
                }
                try? await Task.sleep(nanoseconds: attempt == 1 ? 1_000_000_000 : 2_500_000_000)
            }
        }
        let r = signed!
        if r.status == 403 {
            let msg = stringify(r.json?[K.message])
            throw Failure(message: msg.isEmpty ? "该手机号未获得授权，请联系管理员" : msg)
        }
        guard r.status == 200, let sign = r.json?[K.signKey] as? String, !sign.isEmpty else {
            throw Failure(message: "授权服务异常 HTTP \(r.status): \(short(r.text))")
        }
        return sign
    }

    private static func cloudriveEnvelope(_ c: Creds, path: String,
                                          dataPairs: [(String, Any)]) async throws -> [String: Any] {
        let data = orderedJSON(dataPairs)
        let requestId = randomHex(32)
        let sign = try await fetchSign(c, data: data, requestId: requestId)
        let env = orderedJSON([(K.appIdKey, appId), (K.dataKey, data), (K.requestIdKey, requestId),
                               (K.versionKey, K.versionValue), (K.signKey, sign)])
        let headers: [String: String] = [
            "Content-Type": "application/json",
            K.userId: c.dtspId,
            K.timestamp: String(Int(Date().timeIntervalSince1970 * 1000)),
            K.accessTokenParam: c.sdkToken,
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
        guard is200(json[K.resultCode]) else {
            throw Failure(message: "cloudrive 拒绝 resultCode=\(stringify(json[K.resultCode])) \(stringify(json[K.resultMessage]))")
        }
        if let s = json[K.dataKey] as? String,
           let parsed = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] {
            return parsed
        }
        return (json[K.dataKey] as? [String: Any]) ?? [:]
    }

    static func getCondition(_ c: Creds) async throws -> [String: Any] {
        // v165：按通道分发——ASC 走 NTSP 实时状态（映射后与
        // A 线同形，storeSnapshot / 开关判定无感知）
        if c.channel == "asc" { return try await ntspCondition(c) }
        return try await cloudrive(c,
                            path: pCondition,
                            dataPairs: [(K.userId, c.dtspId), (K.vin, c.vin)])
    }

    // MARK: - NTSP（lioncloud，v165；与主 App LionAPI 同协议同口径）

    /// NTSP 主机 = asdBase 去掉 /asd/v1 后缀（vc 与 rt 路径都是
    /// 全路径，基址只能是主机——v162 的双拼教训）
    private static var lionBase: String { String(asdBase.dropLast(7)) }

    /// vc 的 seq 前缀（进程内恒定，与主 App 同语义）
    private static let ntspSeqGuid = randomHex(32)

    private static func ntspSignFormat(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let b = v as? Bool { return b ? "true" : "false" }
        if let n = v as? NSNumber { return n.stringValue }
        return String(describing: v)
    }

    private static func ntspSign(bodyPairs: [(String, Any)], nonce: String, timestamp: String) -> String {
        let sorted = bodyPairs.sorted { $0.0 < $1.0 }
        var payload = sorted.map { "\($0.0)=\(ntspSignFormat($0.1))" }.joined(separator: "&")
        payload += "&\(K.secretKey)=\(K.ascSecret)"
        payload += "&\(K.nonce)=\(nonce)"
        payload += "&\(K.timestamp)=\(timestamp)"
        payload += "&\(K.xAppId)=\(K.chery)"
        let key = SymmetricKey(data: Data(K.ascSecret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: key)
        return Data(mac).base64EncodedString().uppercased()
    }

    /// 带头签名的 NTSP POST（userid = ASD 侧 id、authorization
    /// 裸 sdkToken、x-rc-pwd 仅控制请求带）；返回整包 JSON
    private static func ntspPost(_ c: Creds, path: String, jtwToken: String?,
                                 makeBody: (String) -> [(String, Any)]) async throws -> [String: Any] {
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let bodyPairs = makeBody(timestamp)
        var dict: [String: Any] = [:]
        for (k, v) in bodyPairs { dict[k] = v }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let body = String(data: bodyData, encoding: .utf8) else {
            throw Failure(message: "请求构造失败")
        }
        let nonce = randomHex(32)
        var headers: [String: String] = [
            "Content-Type": "application/json",
            K.userid: c.asdId,
            K.authorization: c.sdkToken,
            K.xAppId: K.chery,
            K.nonce: nonce,
            K.timestamp: timestamp,
            K.signKey: ntspSign(bodyPairs: bodyPairs, nonce: nonce, timestamp: timestamp),
        ]
        if let jtwToken, !jtwToken.isEmpty { headers[K.xRcPwd] = jtwToken }
        let r = try await http("\(lionBase)\(path)", method: "POST", headers: headers, body: body)
        guard let json = r.json else {
            throw Failure(message: "lioncloud HTTP \(r.status): \(short(r.text))")
        }
        return json
    }

    /// NTSP 实时状态（tid/channelCode/vin）→ 映射成 A 线同形：
    /// avgFuel 补到 averageFuel、座椅 65535 哨兵剔除（与主
    /// App LionAPI.getCondition 逐项一致）
    private static func ntspCondition(_ c: Creds) async throws -> [String: Any] {
        let json = try await ntspPost(c, path: K.asdRtDataPath, jtwToken: nil) { _ in
            [(K.tid, c.asdId), (K.channelCode, K.chery), (K.vin, c.vin)]
        }
        guard stringify(json[K.code]) == "000000" else {
            let msg = stringify(json[K.msg])
            throw Failure(message: msg.isEmpty ? "车况获取失败 code=\(stringify(json[K.code]))" : msg)
        }
        guard let body = json[K.body] as? [String: Any] else {
            throw Failure(message: "车况响应缺少 body")
        }
        var mapped: [String: Any] = [:]
        for (k, v) in body {
            if k.contains("Seat"), stringify(v) == "65535" { continue }
            mapped[k] = v
        }
        if let avg = body[K.avgFuel] { mapped[K.averageFuel] = avg }
        return mapped
    }

    /// vc 通用发送：{clientType, vin, seq} + 动作字段；
    /// A00079 受理 / A00082 忙 / 其余服务端消息原样抛
    private static func ntspVC(_ c: Creds, path: String, jtwToken: String,
                               fields: [(String, Any)]) async throws {
        let json = try await ntspPost(c, path: path, jtwToken: jtwToken) { ts in
            [(K.clientType, "1"), (K.vin, c.vin),
             (K.seq, "\(ntspSeqGuid)-\(ts)")] + fields
        }
        let code = stringify(json[K.code])
        switch code {
        case "A00079":
            return
        case "A00082":
            throw Failure(message: "有指令正在下发，请稍后再试")
        default:
            let msg = stringify(json[K.msg])
            throw Failure(message: msg.isEmpty ? "车辆拒绝了指令 code=\(code)" : msg)
        }
    }

    /// vc 发送 + 状态轮询确认（与主 App vcAndConfirm 同口径：
    /// 2 秒一轮、上限 10 轮，超限如实失败）
    private static func ntspVCAndConfirm(_ c: Creds, path: String, jtwToken: String,
                                         fields: [(String, Any)],
                                         check: ([String: Any]) -> Bool) async throws {
        try await ntspVC(c, path: path, jtwToken: jtwToken, fields: fields)
        for _ in 0..<10 {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            if let cond = try? await ntspCondition(c), check(cond) { return }
        }
        throw Failure(message: "执行结果未确认")
    }

    /// 门锁命令（命令枚举与状态相反：命令 "0"=上锁、"1"=解锁，抓包实证，见主 App API.swift）
    private static func doorCommand(_ c: Creds, lock: Bool) async throws -> String {
        let d = try await cloudrive(c,
                                    path: pDoor,
                                    dataPairs: [(K.doorState, lock ? "0" : "1"),
                                                (K.userId, c.dtspId), (K.vin, c.vin)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    private static func engineCommand(_ c: Creds, start: Bool) async throws -> String {
        let d = try await cloudrive(c,
                                    path: pEngine,
                                    dataPairs: [(K.engineState, start ? "1" : "0"),
                                                (K.engineTime, "15"),
                                                (K.userId, c.dtspId), (K.vin, c.vin)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    /// 寻车：载荷只有 {用户标识, 车辆标识}；非 200 时 结果消息字段 原样抛出
    /// （如连发时的 628「远控正在执行，请稍后重试」），与主 App 同口径
    private static func findCarCommand(_ c: Creds) async throws {
        let json = try await cloudriveEnvelope(c,
                                               path: pFind,
                                               dataPairs: [(K.userId, c.dtspId), (K.vin, c.vin)])
        guard is200(json[K.resultCode]) else {
            let msg = stringify(json[K.resultMessage])
            throw Failure(message: msg.isEmpty
                ? "寻车失败 resultCode=\(stringify(json[K.resultCode]))" : msg)
        }
    }

    /// 空调 / 座椅命令族（统一端点 空调字段）：开空调时带目标温度、关时温度位
    /// 传 "0"；座椅字段至多一个，插在 空调类型字段 与用户标识之间（载荷顺序与
    /// 主 App API.swift 逐字一致，抓包实证）
    private static func airCommand(_ c: Creds, on: Bool, temperature: String,
                                   seat: (key: String, value: String)? = nil) async throws -> String {
        var pairs: [(String, Any)] = [(K.airState, on ? "1" : "0"),
                                      (K.airTemperature, temperature),
                                      (K.airTime, "15"),
                                      (K.airType, "1")]
        if let seat { pairs.append((seat.key, seat.value)) }
        pairs.append((K.userId, c.dtspId))
        pairs.append((K.vin, c.vin))
        let d = try await cloudrive(c,
                                    path: pAir,
                                    dataPairs: pairs)
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    /// 车窗命令（与主 App API.swift 逐字一致）：载荷顺序 {userId, vin, 车窗命令字段}；
    /// 命令枚举 "1"=通风、"0"=关闭、"3"=全开（与状态枚举不同，状态关闭是 "2"）
    private static func windowCommand(_ c: Creds, state: String) async throws -> String {
        let d = try await cloudrive(c,
                                    path: pWindow,
                                    dataPairs: [(K.userId, c.dtspId), (K.vin, c.vin),
                                                (K.windowState, state)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    /// 天窗命令（与主 App API.swift 逐字一致）：载荷顺序 {天窗字段,
    /// 天窗状态字段="11", 天窗类型字段="0", userId, vin}；命令枚举 "1"=打开、
    /// "2"=翘起、"0"=关闭（状态枚举是 2=关闭、1=翘起、7=已打开，别混）
    private static func sunroofCommand(_ c: Creds, op: String) async throws -> String {
        let d = try await cloudrive(c,
                                    path: pSunroof,
                                    dataPairs: [(K.sunroofOperateState, op),
                                                (K.sunroofState, "11"),
                                                (K.sunroofType, "0"),
                                                (K.userId, c.dtspId), (K.vin, c.vin)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    /// 后备箱解锁（与主 App API.swift 同口径）：载荷只有 {用户标识, 车辆标识}；
    /// 官方不轮询 结果查询接口，结果码 200 + 序号 即下发成功；
    /// 非 200 时 结果消息字段 原样抛出（如 628 远控正在执行）
    private static func trunkCommand(_ c: Creds) async throws {
        let json = try await cloudriveEnvelope(c,
                                               path: pTrunk,
                                               dataPairs: [(K.userId, c.dtspId), (K.vin, c.vin)])
        guard is200(json[K.resultCode]) else {
            let msg = stringify(json[K.resultMessage])
            throw Failure(message: msg.isEmpty
                ? "后备箱解锁失败 resultCode=\(stringify(json[K.resultCode]))" : msg)
        }
        var dataDict: [String: Any]?
        if let s = json[K.dataKey] as? String {
            dataDict = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
        } else {
            dataDict = json[K.dataKey] as? [String: Any]
        }
        if stringify(dataDict?[K.seq]).isEmpty {
            throw Failure(message: "指令没返回 seq")
        }
    }

    /// 哨兵模式命令（v184，与主 App API.swift 同口径）：载荷
    /// {userId, vin, 开关字段: 整数 1/0}，端点尾段 sentinelSwitch；
    /// 状态回读键 sentinelMode（"1"=开）
    private static func sentinelCommand(_ c: Creds, on: Bool) async throws -> String {
        let d = try await cloudrive(c,
                                    path: pSentinel,
                                    dataPairs: [(K.userId, c.dtspId), (K.vin, c.vin),
                                                (K.switchState, on ? 1 : 0)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw Failure(message: "指令没返回 seq") }
        return seq
    }

    private static func findResultDetail(_ c: Creds, seq: String) async throws -> (result: Int, codeMsg: String?) {
        do {
            let d = try await cloudrive(c,
                                        path: pResult,
                                        dataPairs: [(K.seq, seq), (K.userId, c.dtspId), (K.vin, c.vin)])
            let result: Int
            if let n = d[K.result] as? NSNumber { result = n.intValue } else { result = -1 }
            let msg = d[K.codeMsg] as? String
            return (result, (msg?.isEmpty == false) ? msg : nil)
        } catch let e as Failure where e.message.contains("\(K.resultCode)=1008") {
            return (-1, nil)
        }
    }

    /// 轮询确认：result=0 成功；result=1 带 失败原因字段 是终局失败、原样抛出；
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
    /// 按车能力预检（v185，fail-closed）：镜像能力集里查任一
    /// 键命中才放行；没表（主 App 还没拉到权限表 / 镜像没
    /// 同步到）与明确不支持都拦下、诚实报错，不发命令——与
    /// 主 App 快捷指令执行器同口径同文案
    private static func requireCapability(_ creds: Creds, _ keys: [String]) throws {
        guard let caps = creds.capabilities else {
            throw Failure(message: "未获取到本车功能权限，暂不能执行")
        }
        guard keys.contains(where: { caps.contains($0) }) else {
            throw Failure(message: "本车不支持此功能")
        }
    }

    private static func run(_ successMessage: String,
                            optimistic: [String: String] = [:],
                            capability: [String]? = nil,
                            _ body: (Creds, String) async throws -> Void) async throws {
        do {
            let creds = try requireCreds()
            // v185：能力预检在 PIN 验证之前——不支持就直接
            // 报错，不白走一趟 ASD 验证、不发任何命令
            if let capability { try requireCapability(creds, capability) }
            let jtwToken = try await authorize(creds)
            try await body(creds, jtwToken)
            await refreshSnapshot(creds, optimistic: optimistic)
        } catch let f as Failure {
            lastOutcome = (success: false, message: f.message)
            notify(f.message)
            reloadControls()
            throw f
        } catch {
            lastOutcome = (success: false, message: "执行失败：\(error.localizedDescription)")
            notify("执行失败：\(error.localizedDescription)")
            reloadControls()
            throw error
        }
        lastOutcome = (success: true, message: successMessage)
        notify(successMessage)
        reloadControls()
    }

    /// 本地通知（立即投递）：标题恒为 App 名，正文是结果文案 / 失败原文。
    /// v111：发送前先读设置页「执行结果通知」开关（App Group，主 App 写，
    /// 缺省 = 开）；关了只跳过通知，执行 / 控件刷新 / 忙碌态都不受影响。
    private static func notify(_ text: String) {
        // 开关读序（v160）：组里有 Bool 以组为准；组读不到（自签）
        // 看钥匙串副本，"0" = 关。两处都没有 = 缺省开（原口径）
        if let defaults = UserDefaults(suiteName: groupID),
           let flag = defaults.object(forKey: notifyEnabledKey) as? Bool {
            if !flag { return }
        } else if SharedKeychain.load(account: SharedKeychain.notifyAccount) == "0" {
            return
        }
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
    /// v160：忙碌字典的读写收口——组与钥匙串双写、读时组优先
    /// 兜底次之（标记只在扩展内自产自读，自签下组不通时靠兜底
    /// 保持转圈呈现，Provider.busyActions 同口径读）
    private static func busyMap() -> [String: Double] {
        if let defaults = UserDefaults(suiteName: groupID),
           let map = defaults.dictionary(forKey: busyKey) as? [String: Double] {
            return map
        }
        if let json = SharedKeychain.load(account: SharedKeychain.busyAccount),
           let data = json.data(using: .utf8),
           let map = (try? JSONSerialization.jsonObject(with: data)) as? [String: Double] {
            return map
        }
        return [:]
    }

    private static func saveBusyMap(_ map: [String: Double]) {
        UserDefaults(suiteName: groupID)?.set(map, forKey: busyKey)
        if let data = try? JSONSerialization.data(withJSONObject: map) {
            SharedKeychain.save(String(decoding: data, as: UTF8.self),
                                account: SharedKeychain.busyAccount)
        }
    }

    static func markBusy(_ action: String) {
        var map = busyMap()
        map[action] = Date().timeIntervalSince1970
        saveBusyMap(map)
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
        var map = busyMap()
        map.removeValue(forKey: action)
        saveBusyMap(map)
        let now = Date().timeIntervalSince1970
        UserDefaults(suiteName: groupID)?.set(now, forKey: lastActionKey)
        // v160 双写：完成时刻同步进钥匙串兜底（Provider.lastActionAt 同口径读）
        SharedKeychain.save(String(now), account: SharedKeychain.lastActionAccount)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    /// 控制中心控件刷新：开关态读快照，动作后逐 kind 通知系统重读
    /// （reloadAllTimelines 只管小组件时间线，控件要走这个专用口）；
    /// v141 控件随成对动作合并成开关收敛到 10 个，kind 列表同步
    /// （Button 控件无状态，重读一遍无副作用，一并刷）；
    /// v184 补哨兵模式 kind，共 11 个
    private static func reloadControls() {
        // v167 降版适配：控制中心控件是 iOS 18+ API，低系统
        // 无控件可刷，整段跳过
        guard #available(iOS 18.0, *) else { return }
        for kind in ["com.lu6618.cherycar.controls.lock",
                     "com.lu6618.cherycar.controls.air",
                     "com.lu6618.cherycar.controls.engine",
                     "com.lu6618.cherycar.controls.find",
                     "com.lu6618.cherycar.controls.windows",
                     "com.lu6618.cherycar.controls.windowVentilate",
                     "com.lu6618.cherycar.controls.sunroof",
                     "com.lu6618.cherycar.controls.sunroofTilt",
                     "com.lu6618.cherycar.controls.trunk",
                     "com.lu6618.cherycar.controls.seatHeat",
                     "com.lu6618.cherycar.controls.sentinel"] {
            ControlCenter.shared.reloadControls(ofKind: kind)
        }
    }

    static func performLock() async throws {
        try await run("已锁车", optimistic: [K.doorLock: "0"],
                      capability: ["lock"]) { c, token in
            // v165：ASC 走 NTSP lockControl + 状态轮询确认
            if c.channel == "asc" {
                try await ntspVCAndConfirm(c, path: K.ascLockControlPath, jtwToken: token,
                                           fields: [(K.lockType, "0")]) {
                    stringify($0[K.doorLock]) == "0"
                }
                return
            }
            let seq = try await doorCommand(c, lock: true)
            try await confirm(c, seq: seq)
        }
    }

    static func performUnlock() async throws {
        try await run("已解锁", optimistic: [K.doorLock: "1"],
                      capability: ["unlock"]) { c, token in
            if c.channel == "asc" {
                try await ntspVCAndConfirm(c, path: K.ascLockControlPath, jtwToken: token,
                                           fields: [(K.lockType, "1")]) {
                    stringify($0[K.doorLock]) == "1"
                }
                return
            }
            let seq = try await doorCommand(c, lock: false)
            try await confirm(c, seq: seq)
        }
    }

    static func performEngineStart() async throws {
        try await run("已远程启动", optimistic: [K.engineState: "1"],
                      capability: ["engineStart"]) { c, token in
            if c.channel == "asc" {
                try await ntspVCAndConfirm(c, path: K.ascEngineControlPath, jtwToken: token,
                                           fields: [(K.controlType, "1"), (K.times, 15)]) {
                    let es = stringify($0[K.engineState])
                    return !es.isEmpty && es != "0"
                }
                return
            }
            let seq = try await engineCommand(c, start: true)
            try await confirm(c, seq: seq)
        }
    }

    /// 熄火（v137 新增控件）：engineCommand(start:false)，同启动走轮询确认
    static func performEngineStop() async throws {
        try await run("已熄火", optimistic: [K.engineState: "0"],
                      capability: ["engineStop"]) { c, token in
            if c.channel == "asc" {
                try await ntspVCAndConfirm(c, path: K.ascEngineControlPath, jtwToken: token,
                                           fields: [(K.controlType, "0"), (K.times, 15)]) {
                    stringify($0[K.engineState]) == "0"
                }
                return
            }
            let seq = try await engineCommand(c, start: false)
            try await confirm(c, seq: seq)
        }
    }

    /// 寻车不轮询（官方 App 即发即走）：命令被接受即完成
    static func performFindCar() async throws {
        try await run("寻车成功", capability: ["findCar"]) { c, token in
            if c.channel == "asc" {
                try await ntspVC(c, path: K.ascFindCarPath, jtwToken: token,
                                  fields: [(K.controlType, 1)])
                return
            }
            try await findCarCommand(c)
        }
    }

    // MARK: 跨车型状态判定（v171 镜像：与主 App AppStore.sunroofPose /
    // windowPose 同口径——扩展进程引不到主 App 类型，在此同步一份；
    // 改口径时两处一起改）

    /// 天窗三态：0=关 1=翘 2=开 3=未知（operate 优先、state 兜底）
    private static func sunroofPose(op: String, st: String) -> Int {
        switch op {
        case "2": return 0
        case "1", "8": return 1
        case "3", "6", "7": return 2
        default: break
        }
        switch st {
        case "0", "1", "255", "0xFF": return 0
        case "12": return 1
        case "-", "": return 3
        default: return 2
        }
    }

    /// 车窗四态：0=关 1=通风 2=全开 3=动作中 4=未知
    private static func windowPose(_ v: String) -> Int {
        switch v {
        case "0", "2", "8", "255", "0xFF": return 0
        case "1", "9": return 1
        case "3", "10", "11", "12", "13", "14", "15": return 2
        case "5", "6": return 3
        default: return 4
        }
    }

    /// 车窗三态（v137 新增控件）：state 是命令值，statusValue 是执行后
    /// 四窗状态的目标值（快照 windowsClosed 据四窗状态推导，乐观覆盖到
    /// 状态层）：通风 命令"1"→状态"1"；全开 命令"3"→状态"3"；关闭 命令"0"→状态"2"
    private static func performWindow(state: String, message: String, statusValue: String) async throws {
        let optimistic = Dictionary(uniqueKeysWithValues:
            [K.frontLeftWindowState, K.frontRightWindowState,
             K.backLeftWindowState, K.backRightWindowState].map { ($0, statusValue) })
        // v185：通风 / 全开 / 关闭各有确证能力键，按命令值分开查
        let capKey = state == "1" ? "windowVent" : (state == "3" ? "windowOpen" : "windowClose")
        try await run(message, optimistic: optimistic, capability: [capKey]) { c, token in
            // v165：ASC 走 NTSP windowControl（controlType 按目标
            // 状态值映射：通风 "2" / 全开 "1" / 关闭 "0"），四窗
            // 状态轮询确认
            if c.channel == "asc" {
                let ct = statusValue == "1" ? "2" : (statusValue == "3" ? "1" : "0")
                // v171：确认改跨车型四态（开度码 10…15 等异值旧
                // 实现永远确认不到），goal 与 windowPose 同编码
                let goal = statusValue == "1" ? 1 : (statusValue == "3" ? 2 : 0)
                let keys = [K.frontLeftWindowState, K.frontRightWindowState,
                            K.backLeftWindowState, K.backRightWindowState]
                try await ntspVCAndConfirm(c, path: K.ascWindowControlPath, jtwToken: token,
                                           fields: [(K.controlType, ct)]) { cond in
                    keys.allSatisfy { Self.windowPose(stringify(cond[$0])) == goal }
                }
                return
            }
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
    /// 天窗字段 == "1"）时不发命令，直接以「请先关闭天窗」
    /// 失败反馈收口（与主 App notifySunroofTiltedBlock 同口径）。车况
    /// 读不到时无从判定翘起，照常下发（扩展侧没有主 App 的缓存车况）
    static func performSunroofOpen() async throws {
        try await run("天窗已打开", optimistic: [K.sunroofOperateState: "7"],
                      capability: ["sunroofOpen"]) { c, token in
            // v171：翘起拦截改跨车型三态（翘取值 1/8、state 12 旧
            // 实现都漏判）
            if let cond = try? await getCondition(c),
               Self.sunroofPose(op: stringify(cond[K.sunroofOperateState]),
                                st: stringify(cond[K.sunroofState])) == 1 {
                throw Failure(message: "请先关闭天窗")
            }
            // v165：ASC 走 NTSP skylightControl（状态轮询确认）
            if c.channel == "asc" {
                try await ntspVCAndConfirm(c, path: K.ascSkylightControlPath, jtwToken: token,
                                           fields: [(K.skylightType, "0"), (K.controlType, "1")]) {
                    Self.sunroofPose(op: stringify($0[K.sunroofOperateState]),
                                     st: stringify($0[K.sunroofState])) == 2
                }
                return
            }
            let seq = try await sunroofCommand(c, op: "1")
            try await confirm(c, seq: seq)
        }
    }

    static func performSunroofTilt() async throws {
        try await run("天窗已翘起", optimistic: [K.sunroofOperateState: "1"],
                      capability: ["sunroofTilt"]) { c, token in
            if c.channel == "asc" {
                try await ntspVCAndConfirm(c, path: K.ascSkylightControlPath, jtwToken: token,
                                           fields: [(K.skylightType, "0"), (K.controlType, "2")]) {
                    Self.sunroofPose(op: stringify($0[K.sunroofOperateState]),
                                     st: stringify($0[K.sunroofState])) == 1
                }
                return
            }
            let seq = try await sunroofCommand(c, op: "2")
            try await confirm(c, seq: seq)
        }
    }

    static func performSunroofClose() async throws {
        try await run("天窗已关闭", optimistic: [K.sunroofOperateState: "2"],
                      capability: ["sunroofClose"]) { c, token in
            if c.channel == "asc" {
                try await ntspVCAndConfirm(c, path: K.ascSkylightControlPath, jtwToken: token,
                                           fields: [(K.skylightType, "0"), (K.controlType, "0")]) {
                    Self.sunroofPose(op: stringify($0[K.sunroofOperateState]),
                                     st: stringify($0[K.sunroofState])) == 0
                }
                return
            }
            let seq = try await sunroofCommand(c, op: "0")
            try await confirm(c, seq: seq)
        }
    }

    /// 后备箱解锁（v137 新增控件）：官方不轮询，命令被接受即完成；
    /// 状态 后备箱状态字段 实测 0=关闭、1=已解锁/打开
    static func performTrunkUnlock() async throws {
        try await run("后备箱已解锁", optimistic: [K.trunkDoor: "1"],
                      capability: ["trunkOpen"]) { c, token in
            // v165：ASC 走 NTSP tailgateControl 开尾门（受理即完成）
            if c.channel == "asc" {
                try await ntspVC(c, path: K.ascTailgateControlPath, jtwToken: token,
                                  fields: [(K.controlType, "1")])
                return
            }
            try await trunkCommand(c)
        }
    }

    /// 主驾座椅加热开/关（v137 新增控件）：基础块照主 App seatOrder 口径
    /// 按当下空调语境带全——空调开着 → 空调字段 "1" + 当前目标温度
    /// （驾驶位温度读数 一位小数，读不到兜底 20.0）；关着 → "0" + 温度 "0"，
    /// 避免只切座椅顺带把空调打开。加热发 "2" 后状态回 3（最高档），
    /// 乐观目标值按状态口径写 "3"；关的目标值 "0"
    static func performDriverSeatHeat(on: Bool) async throws {
        try await run(on ? "主驾座椅加热已开" : "主驾座椅加热已关",
                      optimistic: [K.dSeatHeatingState: on ? "3" : "0"],
                      capability: ["seatHeatDriver"]) { c, token in
            // v165：ASC 走 NTSP seatControl 独立接口（受理即完成，
            // 不带 A 线的空调语境）
            if c.channel == "asc" {
                try await ntspVC(c, path: K.ascSeatControlPath, jtwToken: token,
                                  fields: [(K.mSeatHeating, on ? "2" : "0")])
                return
            }
            var baseOn = false
            var temperature = "0"
            if let cond = try? await getCondition(c),
               stringify(cond[K.airState]) == "0" {
                baseOn = true
                let t = Double(stringify(cond[K.lAreaTemp])) ?? 20.0
                temperature = String(format: "%.1f", t)
            }
            let seq = try await airCommand(c, on: baseOn, temperature: temperature,
                                           seat: (K.dSeatHeatingState, on ? "2" : "0"))
            try await confirm(c, seq: seq)
        }
    }

    static func performAir(on: Bool) async throws {
        try await run(on ? "空调已开" : "空调已关",
                      optimistic: [K.airState: on ? "0" : "1"],
                      capability: [on ? "climateOn" : "climateOff"]) { c, token in
            var temperature = "0"
            if on {
                // 开空调带当前目标温度：读一次车况取 驾驶位温度读数，读不到兜底 20.0（同主 App 口径）
                temperature = "20.0"
                if let cond = try? await getCondition(c) {
                    let t = stringify(cond[K.lAreaTemp])
                    if !t.isEmpty { temperature = t }
                }
            }
            // v165：ASC 走 NTSP airControl（受理即完成；温度沿用
            // 上面按 A 线同口径算出的目标温度）
            if c.channel == "asc" {
                try await ntspVC(c, path: K.ascAirControlPath, jtwToken: token,
                                  fields: [(K.airType, on ? "1" : "0"),
                                           (K.airControlType, on ? "1" : "0"),
                                           (K.temperature, temperature)])
                return
            }
            let seq = try await airCommand(c, on: on, temperature: temperature)
            try await confirm(c, seq: seq)
        }
    }

    /// 空调翻转（小组件按钮用）：现读车况定当前开关，再发反向命令
    /// （状态枚举 官方空调状态枚举：0=开 / 1=关，与命令枚举相反）
    static func performAirToggle() async throws {
        // 前置读车况不在 run 的通知范围内，失败在这里补发（与 run 同口径）；
        // performAir 内部的成败由 run 负责，不会重复发
        let isOn: Bool
        do {
            let creds = try requireCreds()
            let cond = try await getCondition(creds)
            isOn = stringify(cond[K.airState]) == "0"
        } catch let f as Failure {
            lastOutcome = (success: false, message: f.message)
            notify(f.message)
            reloadControls()
            throw f
        }
        try await performAir(on: !isOn)
    }

    // MARK: - v141 开关合并（成对动作 → 一个开关，方向执行时现判）

    /// 快照里的状态值（本地读快照 JSON）：新鲜车况拉不到时
    /// 退回它判开关方向；字段不存在（旧版快照）返回 ""。
    /// v160：读序 = 组优先、钥匙串兜底（与 Provider.load 同口径）
    private static func snapshotField(_ key: String) -> String {
        if let defaults = UserDefaults(suiteName: groupID),
           let data = defaults.data(forKey: snapshotKey),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return stringify(obj[key])
        }
        if let json = SharedKeychain.load(account: SharedKeychain.snapshotAccount),
           let data = json.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return stringify(obj[key])
        }
        return ""
    }

    /// v150 开关类小组件 Intent 的灵动岛动作面（标题 + 图标）：按
    /// App Group 快照现值定方向，与组件格的 actionLabel /
    /// actionIcon 同口径同源（同一批快照字段）。单向动作的面是
    /// 常量，由各 Intent 起活动时直接传，不走这里。活动只是
    /// 反馈面，终态文案以 run() 的实际结果（lastOutcome）为准。
    static func toggleFace(_ action: String) -> (title: String, icon: String) {
        switch action {
        case "air":
            // 状态枚举 0 = 开：开着，这一按就是关
            return snapshotField(K.airState) == "0"
                ? ("关空调", "snowflake") : ("开空调", "snowflake")
        case "engine":
            let es = snapshotField(K.engineState)
            let running = !es.isEmpty && es != "0" && es != "-"
            return running ? ("熄火", "power") : ("启动", "power")
        case "windows":
            return snapshotField("windowsClosed") == "1"
                ? ("开窗", "arrow.down.to.line") : ("关窗", "arrow.up.to.line")
        case "sunroof":
            let st = snapshotField(K.sunroofOperateState)
            return (st == "7" || st == "1")
                ? ("关天窗", "sun.min") : ("开天窗", "sun.max")
        case "seatHeat":
            return (Int(snapshotField(K.dSeatHeatingState)) ?? 0) > 0
                ? ("加热关", "flame") : ("加热开", "flame.fill")
        case "sentinel":
            // v184：状态口径 sentinelMode == "1" = 开着（与主 App 一致）
            return snapshotField(K.sentinelMode) == "1"
                ? ("关哨兵", "eye") : ("开哨兵", "eye.fill")
        default:
            return (action, "circle")
        }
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
            lastOutcome = (success: false, message: f.message)
            notify(f.message)
            reloadControls()
            throw f
        }
    }

    /// 发动机开关（合并远程启动 / 熄火）：运行中 → 熄火，否则启动。
    /// 状态口径与首页大按钮一致：发动机字段 有值且非 "0" = 运行中，
    /// "0" / 无数据 = 未启动
    static func performEngineToggle() async throws {
        let running: Bool = try await toggleDirection { fresh, snap in
            let es = fresh != nil ? stringify(fresh?[K.engineState]) : snap(K.engineState)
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
                let keys = [K.frontLeftWindowState, K.frontRightWindowState,
                            K.backLeftWindowState, K.backRightWindowState]
                // v171：全关判定改跨车型四态（关值 {0,2,8,255}）
                return keys.allSatisfy { Self.windowPose(stringify(fresh[$0])) == 0 }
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
        // v171：方向判定改跨车型三态（关/未知 → 开；开/翘/动作
        // 中 → 关），operate 与 state 两字段合判
        let pose: Int = try await toggleDirection { fresh, snap in
            if let fresh {
                return Self.sunroofPose(op: stringify(fresh[K.sunroofOperateState]),
                                        st: stringify(fresh[K.sunroofState]))
            }
            return Self.sunroofPose(op: snap(K.sunroofOperateState),
                                    st: snap(K.sunroofState))
        }
        if pose == 0 || pose == 3 {
            try await performSunroofOpen()
        } else {
            try await performSunroofClose()
        }
    }

    /// 主驾座椅加热开关（合并开 / 关）：状态 > 0 = 开着 → 关，
    /// 否则开（与主 App driverSeatHeatingOn 同口径）
    static func performSeatHeatToggle() async throws {
        let on: Bool = try await toggleDirection { fresh, snap in
            let raw = fresh != nil ? stringify(fresh?[K.dSeatHeatingState]) : snap(K.dSeatHeatingState)
            return (Int(raw) ?? 0) > 0
        }
        try await performDriverSeatHeat(on: !on)
    }

    /// 哨兵模式开/关（v184，控制中心 Toggle 与小组件开关共用）：
    /// 双线确证——A 线 sentinelSwitch + 结果轮询；ASC 线
    /// sentinel/mode + rt/data 回读 sentinelMode 确认（与主 App
    /// LionAPI.sentinel 同口径）。乐观目标值按状态口径写
    /// sentinelMode 本身，等 T-BOX 上报跟上（refreshSnapshot）
    static func performSentinel(on: Bool) async throws {
        try await run(on ? "哨兵模式已打开" : "哨兵模式已关闭",
                      optimistic: [K.sentinelMode: on ? "1" : "0"],
                      capability: [on ? "sentinelOn" : "sentinelOff"]) { c, token in
            if c.channel == "asc" {
                try await ntspVCAndConfirm(c, path: K.ascSentinelModePath, jtwToken: token,
                                           fields: [(K.controlType, on ? 1 : 0)]) {
                    stringify($0[K.sentinelMode]) == (on ? "1" : "0")
                }
                return
            }
            let seq = try await sentinelCommand(c, on: on)
            try await confirm(c, seq: seq)
        }
    }

    /// 哨兵模式开关（小组件按钮用）：现读车况定当前开关，再发
    /// 反向命令（sentinelMode == "1" = 开着，与主 App 同口径）
    static func performSentinelToggle() async throws {
        let on: Bool = try await toggleDirection { fresh, snap in
            let raw = fresh != nil ? stringify(fresh?[K.sentinelMode]) : snap(K.sentinelMode)
            return raw == "1"
        }
        try await performSentinel(on: !on)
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
        // v160：组拿不到不再整体放弃——storeSnapshot 双写，
        // 钥匙串兜底保证自签下回写仍能被 Provider 读到
        let defaults = UserDefaults(suiteName: groupID)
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
    /// 主 App WidgetBridge.write 一致（含 v141 的 发动机字段 /
    /// 天窗字段 / 主驾加热字段）；车名 / 车牌不在车况
    /// 里，沿用旧快照的值（无旧快照时留空）。
    private static func storeSnapshot(cond: [String: Any], defaults: UserDefaults?) {
        func s(_ key: String) -> String { stringify(cond[key]) }
        var carName = "", plate = ""
        var oldObj: [String: Any]?
        if let oldData = defaults?.data(forKey: snapshotKey) {
            oldObj = (try? JSONSerialization.jsonObject(with: oldData)) as? [String: Any]
        }
        // v160 兜底：组里没旧快照时从钥匙串副本续车名 / 车牌
        if oldObj == nil,
           let json = SharedKeychain.load(account: SharedKeychain.snapshotAccount),
           let data = json.data(using: .utf8) {
            oldObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        if let old = oldObj {
            carName = stringify(old["carName"])
            plate = stringify(old["plate"])
        }
        let windowKeys = [K.frontLeftWindowState, K.frontRightWindowState,
                          K.backLeftWindowState, K.backRightWindowState]
        // v171：全关判定改跨车型四态（与主 App 同口径）
        let windowsClosed = windowKeys.allSatisfy { Self.windowPose(s($0)) == 0 }
        let snap: [String: Any] = [
            "carName": carName,
            "plate": plate,
            K.oilSurplus: s(K.oilSurplus),
            K.averageFuel: s(K.averageFuel),
            K.mileageSurplus: s(K.mileageSurplus),
            K.odometer: s(K.odometer),
            K.airState: s(K.airState),
            K.doorLock: s(K.doorLock),
            // v141：与主 App WidgetBridge.write 同字段集（开关面判定用）
            K.engineState: s(K.engineState),
            K.sunroofOperateState: s(K.sunroofOperateState),
            K.sunroofState: s(K.sunroofState),
            K.dSeatHeatingState: s(K.dSeatHeatingState),
            // v184：哨兵开关面判定字段（与主 App WidgetBridge.write 同字段集）
            K.sentinelMode: s(K.sentinelMode),
            "windowsClosed": windowsClosed,
            K.online: s(K.online) == "1",
            "updatedAt": Date().timeIntervalSince1970,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: snap) else { return }
        defaults?.set(data, forKey: snapshotKey)
        // v160 双写：与主 App WidgetBridge 同口径，扩展回写的快照
        // 同步进钥匙串兜底，Provider 读时组优先、兜底次之
        SharedKeychain.save(String(decoding: data, as: UTF8.self),
                            account: SharedKeychain.snapshotAccount)
    }

    /// v148 组件自拉（Provider.getTimeline 专用）：单次只读拉取最新
    /// 车况合并写回快照。失败（无网 / 会话过期 / 解析失败）静默返回，
    /// 调用方回退现有快照出 entry。不做 optimistic 轮询（无动作上下
    /// 文）、不调 reloadAllTimelines（调用方正在构建 timeline，自触
    /// 发重载会成环）。只更新数字快照；车图仍由主 App 渲染。
    static func refreshSnapshotForTimeline(_ c: Creds) async {
        // v165：getCondition 已按通道分发（ASC 走 NTSP 实时
        // 状态），组件自拉对 ASC 同样开放
        // v160：组拿不到也照常自拉——storeSnapshot 双写兜底
        guard let cond = try? await getCondition(c) else { return }
        storeSnapshot(cond: cond, defaults: UserDefaults(suiteName: groupID))
    }
}

// MARK: - 小组件按钮 Intent（绝不打开 App）
//
// v150：这 11 个 Intent 的 perform 在 App 进程执行（本文件已是
// 双 target 成员、Intent 遵循 LiveActivityIntent，见文件头注），
// 每个 perform 的骨架不变——markBusy → 灵动岛包装里跑原来的
// performX → defer clearBusy；变的只有宿主与多了一层活动呈现，
// 命令链语义一字未动。


struct LockCarWidgetIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "上锁"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        // v111：进门先落忙碌标记（锁格与解锁共用同一格，标识同为 "lock"），
        // defer 保证成功 / 失败 / 取消都清
        WidgetCarClient.markBusy("lock")
        defer { WidgetCarClient.clearBusy("lock") }
        try await CarActivityRunner.run(title: "上锁", icon: "lock.fill") {
            try await WidgetCarClient.performLock()
        }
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
        try await CarActivityRunner.run(title: "解锁", icon: "lock.open.fill") {
            try await WidgetCarClient.performUnlock()
        }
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
        let face = WidgetCarClient.toggleFace("air")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await WidgetCarClient.performAirToggle()
        }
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
        let face = WidgetCarClient.toggleFace("engine")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await WidgetCarClient.performEngineToggle()
        }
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
        let face = WidgetCarClient.toggleFace("windows")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await WidgetCarClient.performWindowToggle()
        }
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
        let face = WidgetCarClient.toggleFace("sunroof")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await WidgetCarClient.performSunroofToggle()
        }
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
        let face = WidgetCarClient.toggleFace("seatHeat")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await WidgetCarClient.performSeatHeatToggle()
        }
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
        try await CarActivityRunner.run(title: "寻车", icon: "megaphone.fill") {
            try await WidgetCarClient.performFindCar()
        }
        return .result()
    }
}

// MARK: - v137 新增动作的小组件 Intent（带忙碌标记版；控制
// 中心用的无标记版已随 v150 拆到 ControlCenterIntents.swift；
// 全部 isDiscoverable = false，不进快捷指令目录——v136 规矩。
// v141：成对的开/关 Intent 已随开关合并删除，这里只剩无对偶
// 的三个动作：车窗通风 / 天窗翘起 / 解锁后备箱）


struct WidgetWindowVentilateIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "车窗通风"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("winVent")
        defer { WidgetCarClient.clearBusy("winVent") }
        try await CarActivityRunner.run(title: "通风", icon: "wind") {
            try await WidgetCarClient.performWindowVentilate()
        }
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
        try await CarActivityRunner.run(title: "翘起", icon: "sun.haze") {
            try await WidgetCarClient.performSunroofTilt()
        }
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
        try await CarActivityRunner.run(title: "后备箱", icon: "car.rear.fill") {
            try await WidgetCarClient.performTrunkUnlock()
        }
        return .result()
    }
}

/// 小组件专用哨兵模式开关 Intent（v184）：点按按最新状态翻转，
/// 忙碌标记 "sentinel"（与组件侧 busyID 表一致）
struct WidgetSentinelToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "哨兵模式开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        WidgetCarClient.markBusy("sentinel")
        defer { WidgetCarClient.clearBusy("sentinel") }
        let face = WidgetCarClient.toggleFace("sentinel")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await WidgetCarClient.performSentinelToggle()
        }
        return .result()
    }
}
