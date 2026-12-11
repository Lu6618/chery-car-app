import Foundation
import CommonCrypto
import UIKit

/// 奇瑞车控（雄狮智云 Lion Cloud）协议层 —— 与 Scripting 原型 api.ts 逐行对照移植。
/// 链路：短信登录 → SDK 令牌接口 换 SDK 令牌字段 → cloudrive 状态/控制（信封签名经授权服务，v155）
///       → ASD 领公钥 → RSA PKCS#1 v1.5 加密 PIN → 车控密码校验路径 换 车控令牌（约 10 分钟）
/// 接口、参数、字段顺序与原型保持一致，不做任何改动。

/// 车控通道（v161 双通道）：奇瑞把车辆分置在两套 TSP 上——
/// cloudrive（A 线，信封 + 授权服务签名）与 lioncloud ASD/ASC
/// （B 线，头签名，见 LionAPI）。判定看车辆列表项的 platform
/// 字段：0 = ASC 线，其余（含缺失）= A 线。2026-11-30 8 PRO
/// 车主抓包实证：platform=0 的车在 A 线查无绑定（620），官方
/// App 对它全程走 lioncloud。老会话 JSON 没有这批新字段，
/// Codable 按默认值解码（channel 默认 A 线、platform 默认 1），
/// 存量用户无感。
/// v248 全系扩展一期：platform=2 = STSP 线（新一代混动 / 纯电
/// 平台，独立 RSA SDKauth + AES 业务请求，见 StspAPI），与上
/// 两线同口径在登录时按 platform 判定、一条统一分发路径
enum ControlChannel: String, Codable {
    case cloudrive
    case asc
    case stsp
}

struct Session: Codable, Equatable {
    var phone: String
    var accessToken: String
    var refreshToken: String
    /// 登录令牌到期（登录响应 expireAt 原始串，格式服务端未
    /// 定死，解析见 CheryAPI.expiryDate；v198 前的老会话为空
    /// = 未知，主动续期不据此误判、靠 999 反应式兜底）
    var accessExpireAt: String = ""
    /// refreshToken 到期（登录响应 refreshExpireAt 原始串，同上）
    var refreshExpireAt: String = ""
    var sdkToken: String
    var sdkExpire: String
    var asdId: String
    var dtspId: String
    var vin: String
    var carName: String
    var plate: String
    /// 详情页车型行（登录时按车辆列表原始串拼装，见 composeModelLine；
    /// v171 前的旧会话为 nil，详情页回退显示 carName，下次登录补齐）
    var modelLine: String? = nil
    /// 本车走的通道（登录时按车辆列表判定，见上）
    var channel: ControlChannel = .cloudrive
    /// 车辆列表项的 platform 原值：PIN 链（车控密码校验）要
    /// 按车回传（官方 App 抓包实证，旧实现写死 1 对 platform=0
    /// 的车是错的）
    var platform: Int = 1
    /// wakeup 载荷要用（车辆列表项同名字段）
    var iccid: String = ""
    var sn: String = ""
    /// STSP SDKauth 用的用户标识（getTspSdkToken 响应同名字段，
    /// v248；老会话为空，STSP 会话重新登录 / 续期派生后补齐）
    var stspId: String = ""
    /// NTSP 权限列表接口的入参（车辆列表项同名字段，v248）：
    /// vehicleTypeId 与 autMethod（逗号分隔的角色码串）
    var vehicleTypeId: String = ""
    var autMethod: String = ""
}

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 授权服务明确拒绝（HTTP 403）：message 是授权服务端原文，UI 原样呈现。
/// 与普通 APIError 分开，是为了让上层能识别它、落到安静的未授权态，
/// 而不是当成一次普通网络 / 车端失败反复弹窗（v155）。
struct UnauthorizedError: LocalizedError {
    let message: String
    /// 服务端 error 码（v157）：unauthorized / disabled / expired /
    /// device_mismatch，门页按它分流呈现；旧服务端或无码时为 nil
    var reason: String? = nil
    var errorDescription: String? { message }
}

/// 会话已被服务端判死（v198）：续期时 refreshToken 被拒
/// （HTTP 401 / 信封 status 401 / 过期关键词族，FULL-DIG
/// §5.4）才抛——与普通网络失败严格分开，上层据此落重登
/// UX，不盲重试、不当普通失败反复呈现
struct SessionExpiredError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 授权预检三态（v156）：服务不可达与明确拒绝必须分开——前者走
/// 离线宽限，后者落未授权态，两者混同会把服务抖动误判成未授权
enum AuthCheckResult {
    case passed
    case denied(message: String, reason: String?)
    case unreachable
}

enum CheryAPI {
    static let appId = Obf.s([0x6C, 0x0D, 0x7E, 0x7A, 0x7C, 0xCB, 0xA6, 0x1E, 0x67, 0x00, 0x78, 0x7B, 0x78, 0xCA, 0xA6, 0x14, 0x6F, 0x01])
    private static let uaa = Obf.s([0x37, 0x4C, 0x3C, 0x39, 0x3F, 0xC8, 0xBB, 0x03, 0x2A, 0x59, 0x29, 0x7B, 0x2F, 0xDC, 0xF7, 0x44, 0x3A, 0x4A, 0x31, 0x67, 0x2F, 0x9C])
    private static let consumer = Obf.s([0x37, 0x4C, 0x3C, 0x39, 0x3F, 0xC8, 0xBB, 0x03, 0x32, 0x57, 0x2A, 0x20, 0x20, 0x97, 0xB9, 0x4F, 0x30, 0x56, 0x3B, 0x3C, 0x21, 0x97, 0xE6, 0x01, 0x2C, 0x59, 0x38, 0x39, 0x62, 0x91, 0xFC, 0x49, 0x2D, 0x41, 0x66, 0x2A, 0x22])
    private static let cloudrive = Obf.s([0x37, 0x4C, 0x3C, 0x39, 0x3F, 0xC8, 0xBB, 0x03, 0x3C, 0x54, 0x27, 0x3C, 0x28, 0x80, 0xFD, 0x5A, 0x3A, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xBA, 0x41, 0x26, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xBA, 0x4F, 0x30, 0x55])
    private static let authService = Obf.s([0x37, 0x4C, 0x3C, 0x39, 0x3F, 0xC8, 0xBB, 0x03, 0x3E, 0x4D, 0x3C, 0x21, 0x62, 0xC4, 0xAD, 0x14, 0x69, 0x0E, 0x70, 0x67, 0x34, 0x8B, 0xEE])
    private static let asd = Obf.s([0x37, 0x4C, 0x3C, 0x39, 0x3F, 0xC8, 0xBB, 0x03, 0x3E, 0x48, 0x38, 0x64, 0x20, 0x9B, 0xFB, 0x42, 0x3C, 0x54, 0x27, 0x3C, 0x28, 0xDC, 0xF9, 0x55, 0x3C, 0x50, 0x2D, 0x3B, 0x35, 0xDC, 0xF7, 0x43, 0x32, 0x17, 0x29, 0x3A, 0x28, 0xDD, 0xE2, 0x1D])
    // cloudrive 关键路径（v156 起与基址同口径编码存储）
    private static let pCondition = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7C, 0x29, 0x3D, 0x2D, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xA0, 0xF1, 0x4D, 0x33, 0x4C, 0x21, 0x24, 0x29, 0xB6, 0xF5, 0x58, 0x3E, 0x17, 0x2F, 0x2C, 0x38, 0xA4, 0xF1, 0x44, 0x36, 0x5B, 0x24, 0x2C, 0x0F, 0x9D, 0xFA, 0x48, 0x36, 0x4C, 0x21, 0x26, 0x22, 0xB6, 0xF5, 0x58, 0x3E])
    private static let pTrips = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7C, 0x29, 0x3D, 0x2D, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xA6, 0xE6, 0x45, 0x2F, 0x6A, 0x2D, 0x2A, 0x23, 0x80, 0xF0, 0x03, 0x30, 0x56, 0x2D, 0x0D, 0x2D, 0x8B])
    private static let pDoor = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x96, 0xFB, 0x43, 0x2D, 0x6B, 0x3C, 0x28, 0x38, 0x97])
    private static let pEngine = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x97, 0xFA, 0x4B, 0x36, 0x56, 0x2D, 0x1A, 0x38, 0x93, 0xE0, 0x49])
    private static let pWindow = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x85, 0xFD, 0x42, 0x3B, 0x57, 0x3F, 0x1A, 0x38, 0x93, 0xE0, 0x49])
    private static let pFind = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x94, 0xFD, 0x42, 0x3B, 0x7B, 0x29, 0x3B])
    private static let pTrunk = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x86, 0xE6, 0x59, 0x31, 0x53, 0x04, 0x26, 0x2F, 0x99])
    private static let pAir = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x93, 0xFD, 0x5E, 0x0C, 0x4C, 0x29, 0x3D, 0x29])
    private static let pSunroof = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x81, 0xE1, 0x42, 0x2D, 0x57, 0x27, 0x2F, 0x03, 0x82, 0xF1, 0x5E, 0x3E, 0x4C, 0x2D, 0x1A, 0x38, 0x93, 0xE0, 0x49])
    private static let pResult = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4A, 0x2D, 0x24, 0x23, 0x86, 0xF1, 0x7E, 0x3A, 0x4B, 0x3D, 0x25, 0x38, 0xDD, 0xF2, 0x45, 0x31, 0x5C])
    // v252：CheryLinker-iOS 独有而我方此前缺失的两个 A 线端点
    // （权限树 / MQTT 凭据），路径同口径编码存储
    private static let pPermission = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7C, 0x29, 0x3D, 0x2D, 0xDD, 0xF6, 0x4D, 0x2C, 0x5D, 0x0C, 0x28, 0x38, 0x93, 0xBB, 0x5A, 0x3A, 0x50, 0x21, 0x2A, 0x20, 0x97, 0xBB, 0x5C, 0x3A, 0x4A, 0x25, 0x20, 0x3F, 0x81, 0xFD, 0x43, 0x31, 0x74, 0x21, 0x3A, 0x38])
    private static let pMqtt = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7C, 0x29, 0x3D, 0x2D, 0xDD, 0xF6, 0x4D, 0x2C, 0x5D, 0x0C, 0x28, 0x38, 0x93, 0xBB, 0x41, 0x2E, 0x4C, 0x3C, 0x0D, 0x2D, 0x86, 0xF5])
    private static let sessionAccount = "chery.session.v1"

    // MARK: - CheryLinker-iOS 口径（v252 采用其 A 线实现；保留）

    /// v252 的会话头：仅密码登录链继续使用（其构造今天仍可
    /// 完成登录本体，失败点只在换票段，已在 v253 换掉）
    private static let linkerHeaders: [String: String] = [
        "Content-Type": "application/json;charset=UTF-8",
        "User-Agent": "okhttp/4.9.0",
        "Accept": "application/json",
    ]

    // MARK: - Xigua SDK 口径（v253：登录链全面换用西瓜 SDK 实现）

    /// v253 定版：v252 的 CheryLinker Bearer 头换票仍被回
    /// 401——Lu 抓包（官方 App 2026-12-07）与西瓜 SDK 1.6.0
    /// 字节码双证：能通的换票是「加密通道优先、明文 + Bearer
    /// 兜底」的两段式，且 UAA 三步（发码/登录/续期）与 BFF
    /// 调用各有专属头组。此处逐项移植西瓜 NtspProtocol 的
    /// 构造（agent 在 iOS 上按抓包取 ios；appVersion/Code 取
    /// 抓包中官方 iOS 现行值 3.8.7 / 26112601；UA 随其传输层
    /// okhttp/4.12.0）。授权体系与滑块两条例外不变。

    /// UAA 明文三步（发码 / 短信登录）的头组（西瓜
    /// NtspProtocol.sendSms / loginSms 逐字口径）
    private static let uaaHeaders: [String: String] = [
        "Content-Type": "application/json; charset=UTF-8",
        "Accept-Language": "zh-CN,zh",
        "User-Agent": "okhttp/4.12.0",
    ]

    /// 续期（oauth/refresh-token）的头组（西瓜 refreshAppToken
    /// 口径：多 Accept / agent / request-channel / appVersion）
    private static let uaaRefreshHeaders: [String: String] = [
        "Accept": "application/json, text/plain, */*",
        "Content-Type": "application/json; charset=UTF-8",
        "agent": "ios",
        "request-channel": "app",
        "appVersion": "3.8.7",
        "appVersionCode": "26112601",
        "User-Agent": "okhttp/4.12.0",
    ]

    /// BFF 加密通道（bffEncrypted）的头组（西瓜逐字口径 +
    /// agent 按 iOS 抓包取 ios）
    private static let bffEncHeaders: [String: String] = [
        "Accept": "application/json, text/plain, */*",
        "Content-Type": "application/json; charset=UTF-8",
        "Accept-Language": "zh-CN,zh;q=0.9",
        "agent": "ios",
        "request-channel": "app",
        "appVersion": "3.8.7",
        "appVersionCode": "26112601",
        "encryptFlag": "true",
        "User-Agent": "okhttp/4.12.0",
    ]

    /// BFF 明文兜底（换票第二段）的头组（西瓜 exchangeSdkToken
    /// 后备段逐字口径 + agent 取 ios）
    private static func bffPlainHeaders(_ accessToken: String) -> [String: String] {
        [
            "Content-Type": "application/json; charset=UTF-8",
            "Authorization": "Bearer \(accessToken)",
            "agent": "ios",
            "request-channel": "app",
            "appVersion": "3.8.7",
            "appVersionCode": "26112601",
            "User-Agent": "okhttp/4.12.0",
        ]
    }

    /// BFF 加密通道（西瓜 NtspProtocol.bffEncrypted 的等价
    /// 移植）：明文查询串 = access_token（非空才带）+
    /// terminal=3 + params 依次拼接，整体经消费端 AES 加密
    /// 作 encryptParam；POST 时体 = params 紧凑 JSON 同法
    /// 加密，GET 无体。加密原语与消费端签到通道同一套
    /// （consumerAESEncrypt：AES-256-CBC、随机 IV 前置、
    /// base64 后 '+' 换 '-'——与西瓜 CheryCrypto.appEncrypt
    /// 逐项一致，且已实测可解开官方 App 抓包密文）。返回
    /// 响应信封的 data 原始形态（字典或数组由调用方取）
    private static func bffEncrypted(path: String, accessToken: String,
                                     params: [(String, Any)],
                                     method: String = "POST") async throws -> Any? {
        var q = ""
        if !accessToken.isEmpty { q += K.accessTokenEq + accessToken }
        q += q.isEmpty ? "terminal=3" : K.terminalSuffix
        for (k, v) in params { q += "&\(k)=\(stringify(v))" }
        guard let encParam = consumerAESEncrypt(q).map(consumerQuote) else {
            throw APIError(message: "请求加密失败")
        }
        var body: String? = nil
        if method == "POST" {
            guard let encBody = consumerAESEncrypt(orderedJSON(params)) else {
                throw APIError(message: "请求加密失败")
            }
            body = encBody
        }
        let r = try await http("\(consumer)\(path)?\(K.encryptParam)=\(encParam)",
                               method: method, headers: bffEncHeaders, body: body)
        guard let json = r.json, is200(json[K.status]) else {
            throw APIError(message: serverMessage(r.json,
                                                  fallback: "请求失败 HTTP \(r.status)"))
        }
        return json[K.dataKey]
    }

    /// 从 sdkToken（"NTSP"+JWT）解析 user_name 里的
    /// dtspUserId（CheryLinker-iOS dtspUserId(from:) 的等价
    /// 移植）：cloudrive 的 userId 头与业务 data 里的 userId
    /// 一律以令牌内解析值为准——官方口径头与令牌不匹配回
    /// resultCode 999；解析不出回落会话里存的 dtspId
    private static func jwtDtspUserId(_ token: String) -> String? {
        var jwt = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if jwt.hasPrefix("NTSP") { jwt.removeFirst(4) }
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let payloadData = Data(base64Encoded: b64),
              let payload = (try? JSONSerialization.jsonObject(with: payloadData)) as? [String: Any]
        else { return nil }
        if let userName = payload["user_name"] as? String,
           let inner = (try? JSONSerialization.jsonObject(with: Data(userName.utf8))) as? [String: Any] {
            let a = stringify(inner["dtspUserId"])
            if !a.isEmpty { return a }
            let b = stringify(inner[K.userId])
            if !b.isEmpty { return b }
        }
        for key in ["dtspUserId", K.userId, "sub"] {
            let v = stringify(payload[key])
            if !v.isEmpty { return v }
        }
        return nil
    }

    private static func cloudriveUserId(_ sess: Session) -> String {
        jwtDtspUserId(sess.sdkToken) ?? sess.dtspId
    }

    /// cloudrive 业务 data 序列化（CheryLinker-iOS jsonString
    /// 口径）：字典化后 .sortedKeys + .withoutEscapingSlashes
    /// 紧凑输出，保证签名覆盖的 data 与实际发送逐字节一致；
    /// 其中 userId 一律替换为令牌解析值（见 jwtDtspUserId）
    private static func sortedDataJSON(_ pairs: [(String, Any)], userId: String) -> String {
        var dict: [String: Any] = [:]
        for (k, v) in pairs { dict[k] = (k == K.userId) ? userId : v }
        if let d = try? JSONSerialization.data(withJSONObject: dict,
                                               options: [.sortedKeys, .withoutEscapingSlashes]),
           let s = String(data: d, encoding: .utf8) {
            return s
        }
        return orderedJSON(pairs)
    }

    // MARK: - 会话持久化（Keychain；PIN 永不落盘）

    static func loadSession() -> Session? {
        guard let data = Keychain.load(account: sessionAccount),
              let sess = try? JSONDecoder().decode(Session.self, from: data),
              !sess.sdkToken.isEmpty else { return nil }
        return sess
    }

    /// 登录页「使用本机号码登录」用：读钥匙串里残留会话的手机号。
    /// 会话过期也会留着（登出才清），token 为空也不影响取手机号。
    static func storedSessionPhone() -> String? {
        guard let data = Keychain.load(account: sessionAccount),
              let sess = try? JSONDecoder().decode(Session.self, from: data),
              !sess.phone.isEmpty else { return nil }
        return sess.phone
    }

    static func saveSession(_ sess: Session) {
        if let data = try? JSONEncoder().encode(sess) {
            Keychain.save(data, account: sessionAccount)
        }
        // v97：顺手同步凭据镜像，供控制中心 / 小组件按钮在扩展进程里发命令
        SharedCreds.syncSession(sess)
    }

    static func clearSession() {
        Keychain.delete(account: sessionAccount)
        // v97：退出登录必须清镜像，扩展侧不再持有任何凭据
        SharedCreds.clearAll()
    }

    // MARK: - HTTP 基础

    private struct HTTPResult {
        let status: Int
        let text: String
        let json: [String: Any]?
    }

    private static func http(_ url: String, method: String,
                             headers: [String: String], body: String?,
                             timeout: TimeInterval = 20) async throws -> HTTPResult {
        guard let u = URL(string: url) else { throw APIError(message: "URL 无效") }
        var req = URLRequest(url: u)
        req.httpMethod = method
        req.timeoutInterval = timeout
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body { req.httpBody = Data(body.utf8) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let text = String(data: data, encoding: .utf8) ?? ""
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return HTTPResult(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, text: text, json: json)
    }

    private static func short(_ t: String, _ n: Int = 220) -> String {
        t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 与 JSON.stringify 同语义的有序 JSON 拼装（字段顺序与原型一致）
    /// v195：值类型扩 [(String, Any)] 嵌套有序对象（发码的
    /// slideVerifyParam 用），String/Int 两类原行为一字不动
    private static func orderedJSON(_ pairs: [(String, Any)]) -> String {
        let parts = pairs.map { (k, v) -> String in
            if let s = v as? String { return "\(escape(k)):\(escape(s))" }
            if let i = v as? Int { return "\(escape(k)):\(i)" }
            if let o = v as? [(String, Any)] { return "\(escape(k)):\(orderedJSON(o))" }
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

    /// JSON 值 → 字符串（NSNumber / String 统一），对应 TS 的 String(x || "")
    private static func stringify(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    /// 令牌字段多候选读取（v253 西瓜口径）：驼峰名优先、
    /// 蛇形名兜底（accessToken|access_token、
    /// refreshToken|refresh_token——UAA 不同端点两种都出）
    private static func tokenField(_ data: [String: Any], _ camel: String) -> String {
        let v = stringify(data[camel])
        if !v.isEmpty { return v }
        let snake = camel == K.accessToken ? "access_token" : "refresh_token"
        return stringify(data[snake])
    }

    private static func is200(_ v: Any?) -> Bool {
        if let n = v as? NSNumber { return n.intValue == 200 }
        if let s = v as? String { return s == "200" }
        return false
    }

    /// 车辆列表项的 customerData：服务端下发的是 JSON 字符串
    /// （个别版本可能直接是对象），两种都收；解析不出返回 nil
    /// 详情页车型行拼装（v171）：平台不下发结构化的年份/排量/配置
    /// 字段，全在 vehicleName 内部串里，且有两种格式——下划线式
    /// 「E01_普通_2023车型年_插电式混合动力_1.5_混动变速箱（1DHT）
    /// _尊贵型_中国」与横杠式「M1E FL1-SQRF4J16C-730DHB-豪华型」。
    /// 按段清洗：提取年份（…车型年），丢弃平台代号（首段纯 ASCII）、
    /// 「普通/中国」、动力与变速箱说明段、纯代码段（≥5 位字母数字
    /// 含数字，如 SQRF4J16C），保留排量/版本/配置段，拼成
    /// 「2023 款 风云A9L 1.5 尊贵型」式样。颜色名平台不下发，不拼
    /// （此前详情页写死 Lu 本人车的「…·钻石银」，所有用户都显示它）
    static func composeModelLine(vehicleName: String, standardName: String) -> String {
        let series = standardName.trimmingCharacters(in: .whitespaces)
        guard !vehicleName.isEmpty else { return series }
        let segs = vehicleName.contains("_")
            ? vehicleName.split(separator: "_").map(String.init)
            : vehicleName.split(separator: "-").map(String.init)
        var year = ""
        var kept: [String] = []
        for (i, raw) in segs.enumerated() {
            let s = raw.trimmingCharacters(in: .whitespaces)
            if s.isEmpty { continue }
            if s.hasSuffix("车型年"), s.count == 7, s.prefix(4).allSatisfy({ $0.isNumber }) {
                year = String(s.prefix(4)); continue
            }
            if i == 0, s.range(of: #"^[A-Za-z0-9 ]+$"#, options: .regularExpression) != nil { continue }
            if s == "普通" || s == "中国" { continue }
            if s.contains("动力") || s.contains("变速箱") { continue }
            if s.count >= 5,
               s.range(of: #"^[A-Za-z0-9]+$"#, options: .regularExpression) != nil,
               s.range(of: #"[0-9]"#, options: .regularExpression) != nil { continue }
            kept.append(s)
        }
        var line = year.isEmpty ? "" : "\(year) 款 "
        line += series
        if !kept.isEmpty {
            line += (line.isEmpty ? "" : " ") + kept.joined(separator: " ")
        }
        return line.isEmpty ? series : line
    }

    private static func parseCustomerData(_ v: Any?) -> [String: Any]? {
        if let d = v as? [String: Any] { return d }
        if let s = v as? String, let data = s.data(using: .utf8) {
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        return nil
    }

    // MARK: - 登录链

    /// 服务端拒绝的人话出口（v195 自 v194 移植）：error 码
    /// slide.verify.failed 映射「滑块验证失败，请重试」；其余
    /// 取服务端 message 原文；无 message 才用调用方兜底——不把
    /// 原始 JSON 甩给用户
    private static func serverMessage(_ json: [String: Any]?, fallback: String) -> String {
        guard let json else { return fallback }
        if stringify(json[K.error]) == K.slideVerifyFailed {
            return "滑块验证失败，请重试"
        }
        let msg = stringify(json[K.message])
        return msg.isEmpty ? fallback : msg
    }

    // MARK: - 官方登录序列复刻（v254）

    /// 官方 App 现行版本标识（2026-12-07 抓包，官方 3.8.7 /
    /// 26112601）：v250–v253 四代换票构造（明文 query、加密
    /// 通道、Bearer 头、西瓜两段式）全部在 getTspSdkToken 吃
    /// 401，而官方同日同账号全链 200——差异只剩换票周边的
    /// 整个登录序列：验证码登录是 encryptParam 加密形态
    /// （带 source/deviceModel/deviceType/deviceId 四字段，
    /// 明文签发的令牌疑似 scope 不同）、登录与换票之间还有
    /// 当前用户详情、getTSPUserinfoV2（car-service 域前置）、
    /// refresh-token 三组中间步。故 v254 起登录组装按抓包
    /// 逐步复刻：顺序、形态、头组、查询串明文一律照抓包，
    /// 不再自选构造。任一步失败按步名报错，真机测试能直接
    /// 定位序列断点
    private static let officialVersion = "3.8.7"
    private static let officialVersionCode = "26112601"

    /// 官方加密段头组（抓包逐字，带 encryptflag；UA 为官方
    /// Flutter 的 Dart/3.10，accept-encoding 由 URLSession
    /// 自动带，不手写）
    private static let officialEncHeaders: [String: String] = [
        "user-agent": "Dart/3.10 (dart:io)",
        "appversion": officialVersion,
        "content-type": "application/json; charset=UTF-8",
        "encryptflag": "true",
        "appversioncode": officialVersionCode,
        "accept": "application/json, text/plain, */*",
        "accept-language": "zh-CN,zh;q=0.9",
        "agent": "ios",
        "x-sermant-group": "",
        "request-channel": "app",
    ]

    /// 官方明文段头组（抓包逐字）：与加密段同族但无
    /// encryptflag（换票明文段、车辆列表明文段用）
    private static let officialPlainHeaders: [String: String] = [
        "user-agent": "Dart/3.10 (dart:io)",
        "appversion": officialVersion,
        "content-type": "application/json; charset=UTF-8",
        "appversioncode": officialVersionCode,
        "accept": "application/json, text/plain, */*",
        "accept-language": "zh-CN,zh;q=0.9",
        "agent": "ios",
        "x-sermant-group": "",
        "request-channel": "app",
    ]

    /// 官方 encryptParam 通道（v254 抓包复刻）：查询串明文
    /// 整体经消费端 AES 加密作 encryptParam（consumerQuote
    /// 编码）；POST 体 = bodyPairs 紧凑 JSON 同法加密，GET
    /// 无体。返回响应信封 JSON。失败按 step 命名抛出：
    /// HTTP 非 200 → 「<步骤>失败 HTTP …：<响应原文>」；
    /// 信封 status 非 200 → 服务端 message 原文（滑块失败
    /// 等既有映射照走 serverMessage）
    private static func officialEncCall(_ base: String, _ path: String,
                                        method: String = "POST",
                                        queryPlain: String,
                                        bodyPairs: [(String, Any)]?,
                                        step: String) async throws -> [String: Any] {
        guard let encParam = consumerAESEncrypt(queryPlain).map(consumerQuote) else {
            throw APIError(message: "\(step)失败：请求加密失败")
        }
        var body: String? = nil
        if let bodyPairs {
            guard let encBody = consumerAESEncrypt(orderedJSON(bodyPairs)) else {
                throw APIError(message: "\(step)失败：请求加密失败")
            }
            body = encBody
        }
        let r = try await http("\(base)\(path)?\(K.encryptParam)=\(encParam)",
                               method: method, headers: officialEncHeaders, body: body)
        guard r.status == 200, let json = r.json else {
            throw APIError(message: "\(step)失败 HTTP \(r.status): \(short(r.text))")
        }
        guard is200(json[K.status]) else {
            throw APIError(message: serverMessage(json, fallback: "\(step)失败"))
        }
        return json
    }

    /// 加密段 GET（查询串明文恒为 access_token=<令牌>&terminal=3，
    /// 抓包 75 个样本解密实证：凡带令牌的加密查询必带 terminal）：
    /// 当前用户详情与 getTSPUserinfoV2 共用
    private static func officialEncGet(_ path: String, accessToken: String,
                                       step: String) async throws -> [String: Any] {
        try await officialEncCall(consumer, path, method: "GET",
                                  queryPlain: K.accessTokenEq + accessToken + K.terminalSuffix,
                                  bodyPairs: nil, step: step)
    }

    /// 换票明文段（抓包序列第 6 步）：POST getTspSdkToken?
    /// access_token=…&terminal=3，体 "{}"，明文头组、无
    /// Authorization 头——与 v250 的差别只在头组补全（官方
    /// 全套 appversion/agent/request-channel/x-sermant-group）
    /// 与它在序列中的位置（登录加密形态 + 三组中间步之后）
    private static func fetchSdkTokenOfficialPlain(_ accessToken: String) async throws -> SdkDerive {
        let tspPlainPath = K.tspPath.components(separatedBy: "?").first ?? ""
        let t = try await http(
            "\(consumer)\(tspPlainPath)?\(K.accessTokenEq)\(consumerQuote(accessToken))\(K.terminalSuffix)",
            method: "POST", headers: officialPlainHeaders, body: "{}")
        guard let tjson = t.json, is200(tjson[K.status]),
              let td = tjson[K.dataKey] as? [String: Any],
              let d = derive(from: td) else {
            throw APIError(message: "SDK 令牌获取失败 HTTP \(t.status): \(short(t.text))")
        }
        return d
    }

    /// 换票加密段（抓包序列第 8 步）：POST getTspSdkToken?
    /// encryptParam=AES("access_token=…&terminal=3")——查询串
    /// 明文带 terminal（抓包样本解密实证；明文 URL 里则只有
    /// access_token 一项），体 = AES({"phone": …})
    /// （抓包原文是美化排版 JSON，解密后语义与紧凑拼装一致）
    private static func fetchSdkTokenOfficialEnc(_ accessToken: String,
                                                   phone: String) async throws -> SdkDerive {
        let tspPlainPath = K.tspPath.components(separatedBy: "?").first ?? ""
        let json = try await officialEncCall(consumer, tspPlainPath,
                                             queryPlain: K.accessTokenEq + accessToken + K.terminalSuffix,
                                             bodyPairs: [(K.phone, phone)],
                                             step: "SDK 令牌获取（加密段）")
        guard let td = json[K.dataKey] as? [String: Any],
              let d = derive(from: td) else {
            throw APIError(message: "SDK 令牌获取失败（加密段）：响应无 sdk_token")
        }
        return d
    }

    /// 车辆列表响应 data → 车辆数组（直出数组 / 包裹键两形态，
    /// 与 v253 fetchVehicles 的多候选口径一致）
    private static func vehicleArray(from data: Any?) -> [[String: Any]] {
        if let a = data as? [[String: Any]] { return a }
        if let d = data as? [String: Any] {
            for key in ["vehicles", "vehicleList", "carList", "list", "rows", "records"] {
                if let a = d[key] as? [[String: Any]] { return a }
            }
        }
        return []
    }

    /// 车辆列表明文段（抓包序列第 7 步）：GET list?
    /// mergeAuthFlag=1&ntspUrlFlag=1&access_token=…&
    /// terminal=3（K.carListPath 已含前三段），明文头组
    private static func fetchVehicleListOfficialPlain(_ accessToken: String) async throws -> [[String: Any]] {
        let r = try await http("\(consumer)\(K.carListPath)\(consumerQuote(accessToken))\(K.terminalSuffix)",
                               method: "GET", headers: officialPlainHeaders, body: nil)
        guard r.status == 200, let json = r.json, is200(json[K.status]) else {
            throw APIError(message: "车辆列表获取失败 HTTP \(r.status): \(short(r.text))")
        }
        return vehicleArray(from: json[K.dataKey])
    }

    /// 车辆列表加密段（抓包序列第 9 步）：查询串明文与明文
    /// 段逐字相同，整体加密作 encryptParam，加密头组
    private static func fetchVehicleListOfficialEnc(_ accessToken: String) async throws -> [[String: Any]] {
        let carListPlainPath = K.carListPath.components(separatedBy: "?").first ?? ""
        let q = "mergeAuthFlag=1&ntspUrlFlag=1&\(K.accessTokenEq)\(accessToken)\(K.terminalSuffix)"
        let json = try await officialEncCall(consumer, carListPlainPath, method: "GET",
                                             queryPlain: q, bodyPairs: nil,
                                             step: "车辆列表获取（加密段）")
        return vehicleArray(from: json[K.dataKey])
    }

    /// 蓝牙钥匙用：取一次车辆列表原始条目（含 customerData 原文）。
    ///
    /// 复用上面两段已与抓包对齐的实现（明文段优先，空则落加密段），
    /// 不改动任何既有逻辑；只多开一个 internal 入口，免得把私有方法复制一遍。
    static func vehicleListRaw(_ sess: Session) async throws -> [[String: Any]] {
        if let list = try? await fetchVehicleListOfficialPlain(sess.accessToken), !list.isEmpty {
            return list
        }
        return try await fetchVehicleListOfficialEnc(sess.accessToken)
    }

    /// 蓝牙钥匙用（实验性实测，2026-12-10）：查蓝牙授权记录状态。
    ///
    /// 端点是官方 App Dart 侧的相对路径
    /// /web/car-service/ble-authorized/getAuthorizedRecordStatus，
    /// 挂在 consumer 域名下；官方 App 里这四个接口是授权记录管理，
    /// 返回体里是否含互操作配置字段未实测——本次就是实测它。
    /// 走三段兜底：明文段（vin）→ 加密段（vin）→ 加密段（phone，
    /// 换参数重试，一次只带一种身份参数）。返回 data 字典原文；
    /// data 不是字典时返回整个顶层信封。失败抛最后一段带服务端
    /// 原文的 APIError。
    static func fetchBleAuthorizedRecordStatus(_ sess: Session) async throws -> [String: Any] {
        var lastError: Error?
        do {
            return try await bleAuthorizedRecordStatusPlain(vin: sess.vin, accessToken: sess.accessToken)
        } catch let e { lastError = e }
        do {
            return try await bleAuthorizedRecordStatusEnc(identity: (K.vin, sess.vin), accessToken: sess.accessToken)
        } catch let e { lastError = e }
        if !sess.phone.isEmpty {
            do {
                return try await bleAuthorizedRecordStatusEnc(identity: (K.phone, sess.phone), accessToken: sess.accessToken)
            } catch let e { lastError = e }
        }
        throw lastError ?? APIError(message: "蓝牙授权记录状态获取失败")
    }

    /// 配置类接口响应 data → 字典原文；data 不是字典时返回整个
    /// 顶层信封（让调用方自己看顶层 key）。
    private static func configResponseData(from json: [String: Any]) -> [String: Any] {
        if let d = json[K.dataKey] as? [String: Any] { return d }
        return json
    }

    /// getAuthorizedRecordStatus 响应 data → 字典原文；data 不是
    /// 字典时返回整个顶层信封（让调用方自己看顶层 key）。
    private static func bleAuthorizedRecordStatusData(from json: [String: Any]) -> [String: Any] {
        configResponseData(from: json)
    }

    /// getAuthorizedRecordStatus 明文段：GET <path>?vin=…&
    /// access_token=…&terminal=3，明文头组（与车辆列表明文段同口径）。
    private static func bleAuthorizedRecordStatusPlain(vin: String, accessToken: String) async throws -> [String: Any] {
        let r = try await http("\(consumer)\(K.bleAuthorizedRecordStatusPath)?\(K.vin)=\(consumerQuote(vin))&\(K.accessTokenEq)\(consumerQuote(accessToken))\(K.terminalSuffix)",
                               method: "GET", headers: officialPlainHeaders, body: nil)
        guard r.status == 200, let json = r.json, is200(json[K.status]) else {
            throw APIError(message: "蓝牙授权记录状态获取失败 HTTP \(r.status): \(short(r.text))")
        }
        return bleAuthorizedRecordStatusData(from: json)
    }

    /// getAuthorizedRecordStatus 加密段：查询串明文整体加密作
    /// encryptParam（与车辆列表加密段同口径）；identity 一次只带
    /// 一种身份参数（vin 或 phone），不一次发两种。
    private static func bleAuthorizedRecordStatusEnc(identity: (String, String), accessToken: String) async throws -> [String: Any] {
        let q = "\(identity.0)=\(identity.1)&\(K.accessTokenEq)\(accessToken)\(K.terminalSuffix)"
        let json = try await officialEncCall(consumer, K.bleAuthorizedRecordStatusPath, method: "GET",
                                             queryPlain: q, bodyPairs: nil,
                                             step: "蓝牙授权记录状态获取（加密段）")
        return bleAuthorizedRecordStatusData(from: json)
    }

    /// 发码（v195 自 v194 移植；v254 传输形态按官方抓包
    /// 复刻）：服务端已收紧为滑块硬门——无有效票据回
    /// status 400 / error slide.verify.failed。body 明文与
    /// 此前一致：{mobile, template:
    /// register_verification_code, slideVerifyParam{platform:4,
    /// ticket, randstr, appkey, scene}, version:"3.8.7"}（版号
    /// 按抓包取官方值）；票据由登录页 WKWebView 拉起腾讯云
    /// 验证码现拿现用（一次性）。传输改走官方 encryptParam
    /// 形态：POST sms?encryptParam=AES("terminal=3")、体 =
    /// AES(body 明文)、官方加密头组——2026-12-07 抓包解密
    /// 实证官方发码体与我方明文逐字段同构
    static func sendSms(phone: String, ticket: String, randstr: String) async throws -> String {
        let slide: [(String, Any)] = [(K.platform, 4),
                                      (K.ticket, ticket),
                                      (K.randstr, randstr),
                                      (K.appkey, K.slideAppkey),
                                      (K.scene, K.slideScene)]
        let smsPlainPath = K.smsPath.components(separatedBy: "?").first ?? ""
        _ = try await officialEncCall(uaa, smsPlainPath,
                                      queryPlain: K.terminal3,
                                      bodyPairs: [(K.mobile, phone),
                                                  (K.template, K.smsTemplate),
                                                  (K.slideVerifyParam, slide),
                                                  (K.versionKey, officialVersion)],
                                      step: "发送验证码")
        return "验证码已发送"
    }

    static func loginAndBootstrap(phone: String, code: String) async throws -> Session {
        // 验证码登录（v254 改走官方抓包的 encryptParam 加密
        // 形态，序列第 2 步）：POST mobile-code-login?
        // encryptParam=AES("terminal=3")，体 = AES({mobile,
        // verificationCode, source:20, deviceModel:"iPhone",
        // deviceType:"ios", deviceId})。v252/v253 的明文 JSON
        // 登录本体虽能过，但其签发的令牌在后续换票段四代
        // 构造全吃 401——疑似明文通道签发的令牌 scope 与
        // 加密通道不同，故登录本体也按抓包复刻；deviceId 用
        // 本机既有值（identifierForVendor）。响应为驼峰形态
        // （accessToken / expireAt / refreshToken /
        // refreshExpireAt），解析沿用既有多候选口径
        let json = try await officialEncCall(uaa, K.loginPath,
                                             queryPlain: K.terminal3,
                                             bodyPairs: [(K.mobile, phone),
                                                         (K.verificationCode, code),
                                                         (K.source, 20),
                                                         (K.deviceModel, K.iphoneValue),
                                                         (K.deviceType, K.iosValue),
                                                         (K.deviceId, deviceId)],
                                             step: "验证码登录")
        guard let data = json[K.dataKey] as? [String: Any],
              !tokenField(data, K.accessToken).isEmpty else {
            throw APIError(message: "验证码登录失败：响应形状异常")
        }
        return try await bootstrapSession(phone: phone,
                                          accessToken: tokenField(data, K.accessToken),
                                          refreshToken: tokenField(data, K.refreshToken),
                                          accessExpireAt: resolveAccessExpiry(data),
                                          refreshExpireAt: stringify(data[K.refreshExpireAt]))
    }

    /// 登录/续期响应里的登录令牌到期（v198）：优先服务端
    /// expireAt 原始串；缺失时用 expireIn（秒）换算成毫秒时
    /// 间戳串——两种形态 expiryDate 都能解析
    private static func resolveAccessExpiry(_ data: [String: Any]) -> String {
        let raw = stringify(data[K.expireAt])
        if !raw.isEmpty { return raw }
        // v253：续期响应（抓包实证）用蛇形 expire_in，一并认
        for key in [K.expireIn, "expire_in"] {
            if let secs = (data[key] as? NSNumber)?.doubleValue, secs > 0 {
                return String(Int((Date().timeIntervalSince1970 + secs) * 1000))
            }
        }
        return ""
    }

    /// 密码登录（v195 自 v194 移植，登录页第二档）：POST
    /// common/secret {algorithm:"aes", username} → {random, iv}
    /// → AES/CBC/PKCS5 加密密码（PasswordCrypto，1.0.4 字节码
    /// 定版）→ POST mobile/token/secret/app {username,
    /// password, client_id:"bigapp"} → 与短信登录共用
    /// bootstrapSession 组装会话
    static func loginWithPassword(phone: String, password: String) async throws -> Session {
        let sr = try await http("\(uaa)\(K.passwordSecretPath)",
                                method: "POST",
                                headers: linkerHeaders,
                                body: orderedJSON([(K.algorithm, K.aesAlg),
                                                   (K.username, phone)]))
        guard let sjson = sr.json, is200(sjson[K.status]) else {
            throw APIError(message: serverMessage(sr.json, fallback: "获取登录密钥失败"))
        }
        // 密钥材料读取（v194 按 1.0.4 字节码）：先 data.random /
        // data.iv，任一为空回落信封层同名字段（SecretEnvelope
        // 双层建模）
        let sdata = sjson[K.dataKey] as? [String: Any]
        var random = stringify(sdata?[K.randomField])
        var iv = stringify(sdata?[K.ivField])
        if random.isEmpty { random = stringify(sjson[K.randomField]) }
        if iv.isEmpty { iv = stringify(sjson[K.ivField]) }
        guard let cipher = PasswordCrypto.encrypt(password: password, random: random, iv: iv) else {
            throw APIError(message: "登录密钥格式异常：\(PasswordCrypto.failureReason(random: random, iv: iv))")
        }
        let r = try await http("\(uaa)\(K.passwordLoginPath)",
                               method: "POST",
                               headers: linkerHeaders,
                               body: orderedJSON([(K.username, phone),
                                                  (K.password, cipher),
                                                  (K.clientIdField, K.bigapp)]))
        guard let json = r.json, is200(json[K.status]),
              let data = json[K.dataKey] as? [String: Any],
              !stringify(data[K.accessToken]).isEmpty else {
            let msg = stringify(r.json?[K.message])
            throw APIError(message: msg.isEmpty ? "密码登录失败" : msg)
        }
        return try await bootstrapSession(phone: phone,
                                          accessToken: stringify(data[K.accessToken]),
                                          refreshToken: stringify(data[K.refreshToken]),
                                          accessExpireAt: resolveAccessExpiry(data),
                                          refreshExpireAt: stringify(data[K.refreshExpireAt]))
    }

    /// getTspSdkToken 派生段（v198 抽出，登录组装与会话续期
    /// 共用同一实现，避免两份漂移）：消费端 accessToken →
    /// 车控 sdkToken 全套（令牌 / 到期 / 双 id）
    private struct SdkDerive {
        let sdkToken: String
        let sdkExpire: String
        let asdId: String
        let dtspId: String
        /// STSP 用户标识（响应无此字段的老车型为空，不挡登录）
        let stspId: String
    }

    /// 换票响应 → SdkDerive（两段共用同一解析：sdk_token
    /// 多候选 + 到期 + 三侧 id）
    private static func derive(from td: [String: Any]) -> SdkDerive? {
        var token = stringify(td[K.sdkTokenField])
        if token.isEmpty { token = stringify(td["tspSdkToken"]) }
        if token.isEmpty { token = stringify(td["tspToken"]) }
        guard !token.isEmpty else { return nil }
        return SdkDerive(sdkToken: token,
                         sdkExpire: stringify(td[K.sdkTokenExpire]),
                         asdId: stringify(td[K.userId]),
                         dtspId: stringify(td[K.dtspUserId]),
                         stspId: stringify(td[K.stspUserId]))
    }

    private static func fetchSdkToken(accessToken: String, phone: String) async throws -> SdkDerive {
        // 换车控 SDK token（v253 改用西瓜 SDK 的两段式构造，
        // 其 NtspProtocol.exchangeSdkToken 字节码定版）：
        // 我方此前三代构造全吃 401 未认证——v250 明文 query
        // （只带 CT + UA 两头）、v251 加密通道（查询串只有
        // access_token&terminal、头组是签到口径）、v252
        // CheryLinker 的 Bearer 头纯路径。Lu 抓包（官方 App）
        // 实证能通的两种形状与西瓜的两段一一对应：
        // 【一段·加密】POST getTspSdkToken?encryptParam=
        // AES("access_token=…&terminal=3&phone=…")，体 =
        // AES({"phone": …})，头 = bffEncHeaders（含 agent /
        // request-channel / appVersion / encryptFlag）；
        // 【二段·明文兜底】POST …?access_token=…&terminal=3，
        // 头带 Authorization: Bearer + agent / request-channel
        // / appVersion，体 "{}"。一段响应无 sdk_token 或抛错
        // 都落二段（西瓜同款 try-catch 回落）。
        let tspPlainPath = K.tspPath.components(separatedBy: "?").first ?? ""
        if !phone.isEmpty,
           let raw = try? await bffEncrypted(path: tspPlainPath,
                                             accessToken: accessToken,
                                             params: [(K.phone, phone)]),
           let td = raw as? [String: Any],
           let d = derive(from: td) {
            return d
        }
        let t = try await http(
            "\(consumer)\(tspPlainPath)?\(K.accessTokenEq)\(consumerQuote(accessToken))\(K.terminalSuffix)",
            method: "POST",
            headers: bffPlainHeaders(accessToken),
            body: "{}")
        guard let tjson = t.json, is200(tjson[K.status]),
              let td = tjson[K.dataKey] as? [String: Any],
              let d = derive(from: td) else {
            throw APIError(message: "SDK 令牌获取失败 HTTP \(t.status): \(short(t.text))")
        }
        return d
    }

    /// 令牌到手后的组装（短信/密码两档共用，v195 自
    /// loginAndBootstrap 拆出；v198 起会话补存双到期字段；
    /// v254 起内部序列按官方抓包复刻，见下）
    static func bootstrapSession(phone: String, accessToken: String, refreshToken: String,
                                 accessExpireAt: String = "",
                                 refreshExpireAt: String = "") async throws -> Session {
        // v254：登录后序列按 2026-12-07 官方 App 抓包逐步
        // 复刻（官方同账号全链 200 的实测顺序，解密定版）：
        // ③ 当前用户详情（encryptParam GET，查询串明文
        //    access_token=…&terminal=3；结果不入会话，只走完这一步）
        // ④ getTSPUserinfoV2 ×2（encryptParam GET，同上；
        //    car-service 域在换票之前的前置调用，响应 data
        //    是 cloudrive 基址，疑似换票前置条件——抓包里
        //    连发两次，照发两次）
        // ⑤ refresh-token（encryptParam POST：查询串明文
        //    access_token=…&terminal=3，体 {client_id:"bigapp",
        //    grant_type:"refresh_token", refresh_token}；
        //    抓包返回与登录同一 access_token（蛇形字段），
        //    以刷新后令牌对继续后续步骤并入会话）
        // ⑥ 换票明文段 → ⑦ 车辆列表明文段
        // ⑧ 换票加密段 → ⑨ 车辆列表加密段（以末次结果组装）
        // 任一步失败按步名报错、不静默跳过（失败透明性）；
        // 抓包同点位还有 BLE 侧 updateAccountIdByPhone 调用，
        // 其在官方侧本身回 401、属数字钥匙域，不在登录链内，
        // 未复刻；owner/list、消息未读数等首页数据调用同理
        _ = try await officialEncGet(K.detailsPath, accessToken: accessToken,
                                     step: "当前用户信息获取")
        _ = try await officialEncGet(K.tspUserinfoPath, accessToken: accessToken,
                                     step: "TSP 用户信息获取")
        _ = try await officialEncGet(K.tspUserinfoPath, accessToken: accessToken,
                                     step: "TSP 用户信息获取")
        var liveToken = accessToken
        var liveRefresh = refreshToken
        var liveAccessExpireAt = accessExpireAt
        var liveRefreshExpireAt = refreshExpireAt
        if !refreshToken.isEmpty {
            let rjson = try await officialEncCall(uaa, K.refreshPath,
                                                  queryPlain: K.accessTokenEq + accessToken + K.terminalSuffix,
                                                  bodyPairs: [(K.clientIdField, K.bigapp),
                                                              (K.grantType, K.refreshTokenSnake),
                                                              (K.refreshTokenSnake, refreshToken)],
                                                  step: "令牌刷新")
            guard let rdata = rjson[K.dataKey] as? [String: Any] else {
                throw APIError(message: "令牌刷新失败：响应形状异常")
            }
            let nt = tokenField(rdata, K.accessToken)
            if !nt.isEmpty { liveToken = nt }
            let nrt = tokenField(rdata, K.refreshToken)
            if !nrt.isEmpty { liveRefresh = nrt }
            let nexp = resolveAccessExpiry(rdata)
            if !nexp.isEmpty { liveAccessExpireAt = nexp }
            let nrexp = stringify(rdata[K.refreshExpireAt])
            if !nrexp.isEmpty { liveRefreshExpireAt = nrexp }
        }
        _ = try await fetchSdkTokenOfficialPlain(liveToken)
        let arrPlain = try await fetchVehicleListOfficialPlain(liveToken)
        let derived = try await fetchSdkTokenOfficialEnc(liveToken, phone: phone)
        let arrEnc = try await fetchVehicleListOfficialEnc(liveToken)
        let arr = arrEnc.isEmpty ? arrPlain : arrEnc
        // 车辆字段解析（取 VIN / 车型 / 车牌 + 通道判定字段）
        var vin = "", carName = "", plate = "", modelLine = ""
        var platform = 1, iccid = "", sn = ""
        var vehicleTypeId = "", autMethod = ""
        var channel: ControlChannel = .cloudrive
        if !arr.isEmpty {
            let v = arr.first(where: { ($0[K.isDefault] as? NSNumber)?.intValue == 1 }) ?? arr[0]
            vin = stringify(v[K.vin])
            carName = stringify(v[K.standardName]).isEmpty ? stringify(v[K.vehicleName]) : stringify(v[K.standardName])
            modelLine = Self.composeModelLine(vehicleName: stringify(v[K.vehicleName]),
                                              standardName: stringify(v[K.standardName]))
            plate = stringify(v[K.licensenum])
            // 通道判定（v161）：以 platform 为主——0 = ASC 线。
            // customerData（JSON 字符串）里的 frameworkPlatform /
            // isNewControl 在抓包样本里与 platform 同向（platform=0
            // 的车 frameworkPlatform=2、isNewControl="1"），只作交叉
            // 校验：platform 字段在场时一律以它为准；仅当 platform
            // 整个缺失时，才用这两个同向信号兜底判定
            var platformSeen = false
            if let p = v[K.platform] as? NSNumber {
                platform = p.intValue
                platformSeen = true
            } else if let ps = v[K.platform] as? String, let pv = Int(ps) {
                // v168：个别车型列表项的 platform 是字符串型
                // （"0"/"1"），强转 NSNumber 失败会误判通道、
                // 在 A 线吃 620——字符串一并认
                platform = pv
                platformSeen = true
            }
            iccid = stringify(v[K.iccid])
            sn = stringify(v[K.sn])
            // v248：能力解析入参（NTSP 权限列表要用；缺失留空，
            // 能力层按未知态处理，不挡登录）
            vehicleTypeId = stringify(v[K.vehicleTypeId])
            autMethod = stringify(v[K.autMethod])
            if platformSeen {
                // v248：platform=2 → STSP 线（统一按 platform 分发，
                // 不按车型名特判）
                channel = (platform == 0) ? .asc : (platform == 2 ? .stsp : .cloudrive)
            } else if let cd = Self.parseCustomerData(v[K.customerData]),
                      (cd[K.frameworkPlatform] as? NSNumber)?.intValue == 2,
                      stringify(cd[K.isNewControl]) == "1" {
                channel = .asc
            }
        }

        let sess = Session(phone: phone,
                           accessToken: liveToken,
                           refreshToken: liveRefresh,
                           accessExpireAt: liveAccessExpireAt,
                           refreshExpireAt: liveRefreshExpireAt,
                           sdkToken: derived.sdkToken,
                           sdkExpire: derived.sdkExpire,
                           asdId: derived.asdId,
                           dtspId: derived.dtspId,
                           vin: vin, carName: carName, plate: plate,
                           modelLine: modelLine.isEmpty ? nil : modelLine,
                           channel: channel, platform: platform,
                           iccid: iccid, sn: sn,
                           stspId: derived.stspId,
                           vehicleTypeId: vehicleTypeId, autMethod: autMethod)
        if sess.vin.isEmpty { throw APIError(message: "车辆列表里没拿到 VIN") }
        if sess.dtspId.isEmpty { throw APIError(message: "SDK 令牌响应缺车控用户标识") }
        saveSession(sess)
        // ASC 会话补一次 lioncloud 侧的令牌核验（官方 App 登录后
        // 同样先行一步）：失败不阻塞登录，状态/控制请求各自还会
        // 带签名重试，见 LionAPI.verifyToken
        if sess.channel == .asc {
            await LionAPI.verifyToken(sess)
        }
        return sess
    }

    // MARK: - 会话续期（v198）

    /// 到期串宽容解析（与 CarIntents.isExpired 同口径）：毫秒
    /// 时间戳 / 秒时间戳 / 日期串都试；解析不出返回 nil =
    /// 未知，不据此判过期
    static func expiryDate(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return nil }
        if let v = Double(s) {
            if v > 1_000_000_000_000 { return Date(timeIntervalSince1970: v / 1000) }
            if v > 1_000_000_000 { return Date(timeIntervalSince1970: v) }
            return nil
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss",
                    "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ssXXXXX",
                    "yyyy-MM-dd"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    /// 主动续期判据：sdkToken 或登录令牌任一已过期或距到期
    /// < 48 小时。两个到期都未知（v198 前老会话）→ false，
    /// 不误判，靠 999 反应式兜底
    static func sessionNearExpiry(_ sess: Session) -> Bool {
        let horizon = Date().addingTimeInterval(48 * 3600)
        if let d = expiryDate(sess.sdkExpire), d <= horizon { return true }
        if let d = expiryDate(sess.accessExpireAt), d <= horizon { return true }
        return false
    }

    enum RenewOutcome {
        case notNeeded
        case renewed(Session)
        case transientFailure
        case expired
    }

    /// 主动续期入口（Store 刷新链调用）：临期才动网络；失败
    /// 不抛——瞬时失败静默降级（当次照常用旧会话、由服务端
    /// 结果说话），只有服务端判死才回 .expired 让上层落重登
    static func renewIfNeeded(_ sess: Session) async -> RenewOutcome {
        guard sessionNearExpiry(sess) else { return .notNeeded }
        do {
            return .renewed(try await renewSession(sess))
        } catch is SessionExpiredError {
            return .expired
        } catch {
            return .transientFailure
        }
    }

    /// 续期被节流（上次瞬时失败 < 1 小时）：内部信号，不外显
    private struct RenewDeferredError: Error {}

    /// 单飞闸：同一时刻只允许一条续期在飞，后到者搭同一班
    /// 车（前台轮询的主动续期与 999 反应式可能同时触发）。
    /// 在飞任务的清理挂在任务自身的 defer 上——发起方被取消
    /// 也不会把还在飞的续期误清掉、放出第二条并行续期
    private final class RenewFlight: @unchecked Sendable {
        let lock = NSLock()
        var task: Task<Session, Error>?
        var serial = 0
    }
    private static let renewFlight = RenewFlight()
    private static let renewFailKey = "session.renewFailAt"

    /// 续期主入口（单飞 + 瞬时失败 1 小时节流）：成功清节流
    /// 戳；判死抛 SessionExpiredError；其余失败记戳后原样抛
    static func renewSession(_ sess: Session) async throws -> Session {
        renewFlight.lock.lock()
        if let t = renewFlight.task {
            renewFlight.lock.unlock()
            return try await t.value
        }
        if let last = UserDefaults.standard.object(forKey: renewFailKey) as? Double,
           Date().timeIntervalSince1970 - last < 3600 {
            renewFlight.lock.unlock()
            throw RenewDeferredError()
        }
        renewFlight.serial += 1
        let serial = renewFlight.serial
        let t = Task {
            defer { finishFlight(serial: serial) }
            return try await performRenewal(sess)
        }
        renewFlight.task = t
        renewFlight.lock.unlock()
        do {
            let s = try await t.value
            UserDefaults.standard.removeObject(forKey: renewFailKey)
            return s
        } catch {
            let cancelled = error is CancellationError
                || (error as? URLError)?.code == .cancelled
            if !(error is SessionExpiredError), !cancelled {
                UserDefaults.standard.set(Date().timeIntervalSince1970,
                                          forKey: renewFailKey)
            }
            throw error
        }
    }

    private static func finishFlight(serial: Int) {
        renewFlight.lock.lock()
        if renewFlight.serial == serial { renewFlight.task = nil }
        renewFlight.lock.unlock()
    }

    /// refreshToken 被服务端判死的关键词族（FULL-DIG §5.4
    /// EXPIRED_HINTS 定版 8 条，小写包含匹配）
    private static let expiredHints = ["invalid_grant", "invalid_token",
                                       "refresh_token_expired", "refresh_token_invalid",
                                       "访问令牌查询失败", "刷新令牌已失效",
                                       "刷新令牌已过期", "刷新令牌不存在"]

    /// 续期本体（hajirui renewThenDerive 同链，FULL-DIG
    /// §5.4）：refresh-token 换新登录令牌 → 重跑
    /// getTspSdkToken 派生 → 合并落盘。车辆与通道字段不重
    /// 拉、不覆盖；derive 响应自带的 id 更新照收
    private static func performRenewal(_ sess: Session) async throws -> Session {
        guard !sess.refreshToken.isEmpty else {
            throw SessionExpiredError(message: "登录已过期，请重新登录")
        }
        // v253：续期请求改走西瓜 refreshAppToken 口径——头组
        // 换 uaaRefreshHeaders（Accept / agent / request-
        // channel / appVersion 齐全），体补 client_id=bigapp
        // （此前缺此字段）；响应令牌解析改多候选（抓包实证
        // 续期响应是蛇形 access_token / refresh_token /
        // expire_in，此前只认驼峰名会把成功续期误判失败）
        let r = try await http("\(uaa)\(K.refreshPath)",
                               method: "POST",
                               headers: uaaRefreshHeaders,
                               body: orderedJSON([(K.clientIdField, K.bigapp),
                                                  (K.grantType, K.refreshTokenSnake),
                                                  (K.refreshTokenSnake, sess.refreshToken)]))
        // 判死分类（FULL-DIG §5.4）：HTTP 401 / 信封 status
        // 401 / 消息命中过期关键词族 → 会话判死；其余失败
        // （网络、5xx、形状异常）一律按瞬时失败，不判死
        if r.status == 401 {
            throw SessionExpiredError(message: "登录已过期（HTTP 401）")
        }
        let statusRaw = r.json?[K.status]
        if (statusRaw as? NSNumber)?.intValue == 401
            || (statusRaw as? String) == "401" {
            throw SessionExpiredError(message: "登录已过期（服务端判定）")
        }
        let prose = (stringify(r.json?[K.message]) + " "
            + stringify(r.json?[K.error])).lowercased()
        if expiredHints.contains(where: { prose.contains($0) }) {
            throw SessionExpiredError(message: "登录已过期（服务端判定）")
        }
        guard let json = r.json, is200(json[K.status]),
              let data = json[K.dataKey] as? [String: Any],
              !tokenField(data, K.accessToken).isEmpty else {
            throw APIError(message: serverMessage(r.json, fallback: "会话续期失败"))
        }
        var merged = sess
        merged.accessToken = tokenField(data, K.accessToken)
        // 新 RT 非空才换（服务端轮换口径，FULL-DIG §5.4）
        let newRT = tokenField(data, K.refreshToken)
        if !newRT.isEmpty { merged.refreshToken = newRT }
        let exp = resolveAccessExpiry(data)
        if !exp.isEmpty { merged.accessExpireAt = exp }
        let rexp = stringify(data[K.refreshExpireAt])
        if !rexp.isEmpty { merged.refreshExpireAt = rexp }
        // 先把已轮换的令牌对落盘再派生：派生段网络失败时新
        // RT 不至于丢（旧 RT 可能已被服务端作废），下轮主动
        // 续期直接补派生；成功路径的最终落盘与单次合并一致
        saveSession(merged)
        let derived = try await fetchSdkToken(accessToken: merged.accessToken,
                                              phone: merged.phone)
        merged.sdkToken = derived.sdkToken
        merged.sdkExpire = derived.sdkExpire
        if !derived.asdId.isEmpty { merged.asdId = derived.asdId }
        if !derived.dtspId.isEmpty { merged.dtspId = derived.dtspId }
        if !derived.stspId.isEmpty { merged.stspId = derived.stspId }
        saveSession(merged)
        return merged
    }

    // MARK: - 每日签到（消费端任务中心，v149）

    /// 签到状态查询结果（只读三件套，任一失败只缺对应字段；
    /// reachable = 至少一件成功——全失败多半是 token 失效/无网）
    struct CheckinStatus {
        var points: Int?
        var streak: Int?
        var signedToday: Bool?
        var reachable = false
    }

    /// 消费端加密通道的 AES-256 密钥：官方消费端 App 内置的同
    /// 一枚（与 Lu 的积分自动化仓库 Lu6618/chery-auto-task 的
    /// src/daily.py 里 AES_KEY 逐字一致）——加密参数 通道
    /// 靠它构造，没有第二把
    private static let consumerAESKey = Data(base64Encoded: K.consumerKeyB64)!

    /// 消费端 App 请求头（与 daily.py APP_HEADERS 同口径；host
    /// 由 URLSession 按 URL 自动带，不手写）
    private static let consumerAppHeaders: [String: String] = [
        "user-agent": "Dart/2.19 (dart:io)",
        "appversioncode": "26030901",
        "accept": "application/json, text/plain, */*",
        "appversion": "3.6.9",
        "accept-language": "zh-CN,zh;q=0.9",
        "content-type": "application/json; charset=UTF-8",
        "agent": "android",
        "encryptflag": "true",
        "request-channel": "app",
    ]

    /// AES-256-CBC + PKCS7 加密 → base64(IV ‖ 密文)，再把 "+"
    /// 换成 "-"（与 daily.py aes_encrypt 逐项一致：随机 16B IV
    /// 前置、PKCS7 填充）
    private static func consumerAESEncrypt(_ plaintext: String) -> String? {
        let key = consumerAESKey
        // 随机 IV（系统加密级随机源，与 daily.py 的 secrets 同级）
        var rng = SystemRandomNumberGenerator()
        let iv = Data((0..<kCCBlockSizeAES128).map { _ in
            UInt8.random(in: UInt8.min...UInt8.max, using: &rng)
        })
        let src = Data(plaintext.utf8)
        var out = Data(count: src.count + kCCBlockSizeAES128)
        // 容量先存局部量：闭包内正以可变方式借用 out，再读
        // out.count 会触发独占访问冲突（v149 首建实锤）
        let outCapacity = out.count
        var outLen = 0
        let status = key.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                src.withUnsafeBytes { srcPtr in
                    out.withUnsafeMutableBytes { outPtr in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                                srcPtr.baseAddress, src.count,
                                outPtr.baseAddress, outCapacity, &outLen)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.count = outLen
        return (iv + out).base64EncodedString().replacingOccurrences(of: "+", with: "-")
    }

    /// 与 Python urllib.parse.quote(s, safe="") 同口径的百分号
    /// 编码：只放行字母数字与 -._~，其余全编码
    private static func consumerQuote(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// 加密参数 参数（daily.py enc_token）：把
    /// "访问令牌参数=<token>" 整串加密后 quote
    private static func consumerEncParam(token: String) -> String? {
        consumerAESEncrypt(K.accessTokenEq + token).map(consumerQuote)
    }

    /// 加密 POST（daily.py enc_post 同构）：URL 带 加密参数，
    /// 体是加密后的紧凑 JSON；响应为明文 JSON
    private static func consumerEncPost(_ path: String, token: String,
                                        payload: [(String, Any)]) async throws -> [String: Any] {
        guard let param = consumerEncParam(token: token),
              let body = consumerAESEncrypt(orderedJSON(payload)) else {
            throw APIError(message: "签到请求加密失败")
        }
        let r = try await http("\(consumer)\(path)?\(K.encryptParam)=\(param)",
                               method: "POST", headers: consumerAppHeaders, body: body)
        guard let json = r.json else {
            throw APIError(message: "签到接口无有效响应 HTTP \(r.status)")
        }
        return json
    }

    /// 加密 GET（daily.py enc_get 同构）
    private static func consumerEncGet(_ path: String, token: String) async throws -> [String: Any] {
        guard let param = consumerEncParam(token: token) else {
            throw APIError(message: "签到请求加密失败")
        }
        let r = try await http("\(consumer)\(path)?\(K.encryptParam)=\(param)",
                               method: "GET", headers: consumerAppHeaders, body: nil)
        guard let json = r.json else {
            throw APIError(message: "签到状态接口无有效响应 HTTP \(r.status)")
        }
        return json
    }

    /// 加密 GET（整串查询加密版，daily.py sign_box_status 的
    /// enc_get_full 同构）：把 "访问令牌参数=…&k=v…" 整串加密
    /// 后作 加密参数
    private static func consumerEncGetFullQuery(_ path: String, token: String,
                                                extra: [(String, String)]) async throws -> [String: Any] {
        var q = K.accessTokenEq + token
        for (k, v) in extra { q += "&\(k)=\(v)" }
        guard let param = consumerAESEncrypt(q).map(consumerQuote) else {
            throw APIError(message: "签到请求加密失败")
        }
        let r = try await http("\(consumer)\(path)?\(K.encryptParam)=\(param)",
                               method: "GET", headers: consumerAppHeaders, body: nil)
        guard let json = r.json else {
            throw APIError(message: "签到状态接口无有效响应 HTTP \(r.status)")
        }
        return json
    }

    /// 任务完成标记 的真值判定（类型未定：Bool / NSNumber /
    /// 字符串都收）
    private static func doneFlag(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.intValue != 0 }
        if let s = v as? String { return s == "true" || s == "1" }
        return false
    }

    /// 查签到状态（只读，与 daily.py 同接口）：
    /// 积分 = GET /web/user/current/details（明文 访问令牌参数，
    /// data.积分账户字段.积分余额字段）；连续天数 = 加密 GET
    /// /web/task/record/sign-in/lottery?任务码字段=抽奖任务码
    /// （data.连续天数）；今日已签 = 加密 GET
    /// /web/task/list/equity-point 里「日常任务」组中名字含
    /// 「签到」的任务的 任务完成标记
    static func fetchCheckinStatus(token: String) async -> CheckinStatus {
        var out = CheckinStatus()
        if let r = try? await http("\(consumer)\(K.detailsPath)?\(K.accessTokenEq)\(token)\(K.terminalSuffix)",
                                   method: "GET",
                                   headers: ["User-Agent": "Dart/2.19 (dart:io)",
                                             "Accept": "application/json, text/plain, */*"],
                                   body: nil),
           let data = r.json?[K.dataKey] as? [String: Any] {
            out.reachable = true
            if let pa = data[K.pointAccount] as? [String: Any],
               let bal = pa[K.payableBalance] as? NSNumber {
                out.points = bal.intValue
            }
        }
        if let j = try? await consumerEncGetFullQuery(K.lotteryPath,
                                                      token: token,
                                                      extra: [(K.taskCode, K.taskCodeValue)]),
           let data = j[K.dataKey] as? [String: Any],
           let d = data[K.continualDays] as? NSNumber {
            out.reachable = true
            out.streak = d.intValue
        }
        if let j = try? await consumerEncGet(K.equityPath, token: token),
           let groups = j[K.dataKey] as? [[String: Any]] {
            out.reachable = true
            for g in groups where stringify(g[K.taskTypeName]) == "日常任务" {
                for t in (g[K.taskList] as? [[String: Any]] ?? [])
                where stringify(t[K.taskName]).contains("签到") {
                    out.signedToday = doneFlag(t[K.taskDoneFlag])
                }
            }
        }
        return out
    }

    /// 执行签到（daily.py trigger(K.签到事件字段Value)）：POST
    /// /web/event/trigger，体 {K.签到事件字段:K.签到事件字段Value}；成功 =
    /// 响应 status 200，message 为服务端原文（失败原样上抛，
    /// 不伪装成功）
    static func performCheckin(token: String) async throws -> (ok: Bool, message: String) {
        let j = try await consumerEncPost(K.triggerPath, token: token,
                                          payload: [(K.eventCode, K.eventCodeValue)])
        return (is200(j[K.status]), stringify(j[K.message]))
    }

    // MARK: - 授权服务（v155：签名搬服务器，包内不再含签名密钥）

    /// 防散播方案（Lu 2026-11-30 定）：cloudrive 信封签名不再本地算——
    /// 签名密钥（原 THIRD_KEY）只存授权服务的 Worker secret，App 每次
    /// 发 cloudrive 请求前把信封四字段发去 授权签名接口 换签名；服务端按
    /// 手机号名单（Lu 手动加）+ enabled + 未过期 + SDK 令牌 非空才签。
    /// 包被散播出去也只是空壳：没授权的手机号服务器不给签，车控发
    /// 不出去；名单删人立即断供。授权预检接口 只作登录后 / 启动预检，
    /// 不替代逐请求校验。

    /// 本机设备 id（v156 设备绑定）：identifierForVendor——同一
    /// vendor（同一签名证书）下主 App 与 appex 取值一致，appex 侧
    /// 在 ControlClient 里用同一口径自取，不经 SharedCreds 镜像
    static var deviceId: String {
        UIDevice.current.identifierForVendor?.uuidString ?? ""
    }

    /// 预检：三态分明（v156）——放行（200）= .passed；明确拒绝
    /// （403，含设备不一致 device_mismatch）= .denied(message 原文)；
    /// 网络失败 / 其他状态码 = .unreachable，不下结论：上层据此走
    /// 离线宽限，不拿服务抖动冒充未授权、也不冒充已授权
    static func checkAuthorization(_ sess: Session) async -> AuthCheckResult {
        let body = orderedJSON([(K.phone, sess.phone), (K.sdkToken, sess.sdkToken),
                                (K.deviceId, deviceId)])
        // v200：预检单次超时 20s → 8s。本机到授权服务域名的
        // QX 路径有间歇传输故障（12-03 诊断实证），连接挂起
        // 时旧口径要等满 20s 才落 .unreachable 走离线宽限，
        // 冷启动表象就是「启动几十秒」的一半。收紧后超时即
        // 按不可达收口（语义不变：放行与否仍只认服务端明确
        // 回复——200 放行、403 照旧拦截，只有连不上/超时走
        // 宽限），进门后回前台/横幅按钮的复检会再落账
        guard let r = try? await http("\(authService)\(K.authCheckPath)", method: "POST",
                                      headers: ["Content-Type": "application/json"], body: body,
                                      timeout: 8)
        else { return .unreachable }
        if r.status == 200 { return .passed }
        if r.status == 403 {
            let msg = stringify(r.json?[K.message])
            let reason = stringify(r.json?[K.error])
            return .denied(message: msg.isEmpty ? "该手机号未获得授权，请联系管理员" : msg,
                           reason: reason.isEmpty ? nil : reason)
        }
        return .unreachable
    }

    /// 检测更新（v157）：拉授权服务上的版本公告。成功返回
    /// (最新构建号, 更新说明, 下载地址)；网络失败 / 非 200 /
    /// 字段缺失一律 nil（上层按检查失败处理，不冒充已是最新）
    static func fetchVersionInfo() async -> (latest: Int, notes: String, url: String)? {
        guard let r = try? await http("\(authService)\(K.authVersionPath)", method: "GET",
                                      headers: [:], body: nil),
              r.status == 200, let json = r.json else { return nil }
        let latestText = stringify(json[K.latest])
        guard let latest = Int(latestText) else { return nil }
        return (latest, stringify(json[K.notes]), stringify(json[K.url]))
    }

    /// 向授权服务换一个信封签名。403 → UnauthorizedError（服务端
    /// 消息原文）；其余非 200 / 无签名 → APIError；网络失败 → APIError
    /// 并明说授权服务连接问题，不冒充车端错误
    private static func fetchSign(_ sess: Session, data: String, requestId: String,
                                  extraRetry: Bool = false) async throws -> String {
        // v156：运行时状态异常时按普通连接失败收口（与下方网络失败同文案）
        guard RuntimeState.ok() else {
            throw APIError(message: "授权服务连接失败，请检查网络后重试")
        }
        // v157：请求体改用 JSONSerialization 拼字典——信封是真实嵌套
        // 对象（v155/v156 用 orderedJSON 把信封转义塞成字符串，服务
        // 器靠兼容才收）；其中 data 仍是 orderedJSON 产出的有序字
        // 符串，签名对象一字不变
        let envelope: [String: Any] = [K.appIdKey: appId, K.dataKey: data,
                                       K.requestIdKey: requestId, K.versionKey: K.versionValue]
        let payload: [String: Any] = [K.phone: sess.phone, K.sdkToken: sess.sdkToken,
                                      K.userId: sess.dtspId, K.vin: sess.vin,
                                      K.deviceId: deviceId,
                                      K.envelope: envelope]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload),
              let body = String(data: bodyData, encoding: .utf8) else {
            throw APIError(message: "授权服务连接失败，请检查网络后重试")
        }
        // v171：网络失败自动重试两轮（间隔 1s / 2.5s）再报连接失败
        // ——快捷指令/小组件是一次性执行、没有用户补点，冷进程首连
        // 遇弱网或服务抖动一次失败就整条落空（Lu 13:23 报）；签名
        // 请求可安全重发（服务端限流 60 次/分/号，余量充足）
        // v196：状态刷新路径（extraRetry）再放宽一轮（间隔 4s）——
        // 本机到授权服务域名的间歇传输抖动常以十几秒计，多等一轮
        // 能把多数抖动直接消化在后台，不惊扰界面
        let maxRetries = extraRetry ? 3 : 2
        var signed: HTTPResult? = nil
        var attempt = 0
        while signed == nil {
            let attemptStart = Date()
            do {
                signed = try await http("\(authService)\(K.authSignPath)", method: "POST",
                                        headers: ["Content-Type": "application/json"], body: body)
            } catch {
                attempt += 1
                // v200：挂起型失败（单次耗时耗满超时量级，≥18s
                // ≈ 20s 超时被连接挂起吃满）与快速失败分开——
                // 挂起说明这条路径此刻是堵死的，连着重试只会
                // 把一轮刷新拖到最坏约 87s（4 次 × 20s + 间
                // 隔，诊断账），表象是首页数据迟迟不落。当轮
                // 直接放弃、照旧报连接失败，下轮刷新（3 秒轮
                // 询）再试；快速失败（瞬断/拒绝）维持原重试
                // 节奏与间隔，一字不动
                let hung = Date().timeIntervalSince(attemptStart) >= 18
                if hung || attempt > maxRetries {
                    throw APIError(message: "授权服务连接失败，请检查网络后重试")
                }
                let delay: UInt64 = attempt == 1 ? 1_000_000_000
                    : (attempt == 2 ? 2_500_000_000 : 4_000_000_000)
                try? await Task.sleep(nanoseconds: delay)
            }
        }
        let r = signed!
        if r.status == 403 {
            let msg = stringify(r.json?[K.message])
            let reason = stringify(r.json?[K.error])
            throw UnauthorizedError(message: msg.isEmpty ? "该手机号未获得授权，请联系管理员" : msg,
                                    reason: reason.isEmpty ? nil : reason)
        }
        guard r.status == 200, let sign = r.json?[K.signKey] as? String, !sign.isEmpty else {
            throw APIError(message: "授权服务异常 HTTP \(r.status): \(short(r.text))")
        }
        return sign
    }

    /// 向授权服务换一个 STSP 线签名（v248）：与 DTSP 信封签名
    /// 同一防散播规矩——STSP 的签名密钥只存授权服务 Worker
    /// secret，App 把待签的线字段（apiCode / appId / body 明文 /
    /// randomstr / transationid / timestamp 六项，与 STSP 线协
    /// 议的签名字段集一致）发去换签名，服务端按同一名单 + 设备
    /// 绑定校验后以 STSP 密钥计算
    /// UPPER(Base64(SHA-256(字段升序 k=v&… + secretKey=…)))。
    /// 403 → UnauthorizedError（与 fetchSign 同口径）；服务端尚
    /// 未开通此端点（404 等）→ APIError 明说签名服务未开通，
    /// STSP 通道据此 fail-closed（状态与控制一律不发），不回退
    /// 本地签名、包内不落 STSP 密钥
    static func fetchStspSign(_ sess: Session, fields: [(String, String)]) async throws -> String {
        guard RuntimeState.ok() else {
            throw APIError(message: "授权服务连接失败，请检查网络后重试")
        }
        var fieldDict: [String: Any] = [:]
        for (k, v) in fields { fieldDict[k] = v }
        let payload: [String: Any] = [K.phone: sess.phone, K.sdkToken: sess.sdkToken,
                                      K.userId: sess.dtspId, K.vin: sess.vin,
                                      K.deviceId: deviceId,
                                      K.envelope: fieldDict]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload),
              let body = String(data: bodyData, encoding: .utf8) else {
            throw APIError(message: "授权服务连接失败，请检查网络后重试")
        }
        let r: HTTPResult
        do {
            r = try await http("\(authService)\(K.authSignStspPath)", method: "POST",
                               headers: ["Content-Type": "application/json"], body: body)
        } catch {
            throw APIError(message: "授权服务连接失败，请检查网络后重试")
        }
        if r.status == 403 {
            let msg = stringify(r.json?[K.message])
            let reason = stringify(r.json?[K.error])
            throw UnauthorizedError(message: msg.isEmpty ? "该手机号未获得授权，请联系管理员" : msg,
                                    reason: reason.isEmpty ? nil : reason)
        }
        guard r.status == 200, let sign = r.json?[K.signKey] as? String, !sign.isEmpty else {
            throw APIError(message: "STSP 签名服务未开通（HTTP \(r.status)），STSP 车型暂不可用")
        }
        return sign
    }

    // MARK: - cloudrive（状态 / 控制）

    /// cloudrive 信封入口（v198 加反应式续期）：首发回
    /// resultCode 999 = 车控令牌已死——静默续期一次、用新
    /// 会话重发一次（仅一次，不循环）。续期判死 →
    /// SessionExpiredError 原样上抛落重登；续期瞬时失败/
    /// 被节流 → 回原响应，上层按原 999 口径呈现
    private static func cloudriveEnvelope(_ sess: Session, path: String,
                                          dataPairs: [(String, Any)],
                                          extraRetry: Bool = false) async throws -> [String: Any] {
        let json = try await sendEnvelope(sess, path: path,
                                          dataPairs: dataPairs, extraRetry: extraRetry)
        guard stringify(json[K.resultCode]) == "999" else { return json }
        do {
            let renewed = try await renewSession(sess)
            return try await sendEnvelope(renewed, path: path,
                                          dataPairs: dataPairs, extraRetry: extraRetry)
        } catch let e as SessionExpiredError {
            throw e
        } catch {
            return json
        }
    }

    /// cloudrive 原始信封请求：拼信封 / 向授权服务换签名 / 发请求 / 解析 JSON 信封为止，
    /// 结果码 校验与 载荷解析留给调用方（cloudrive 与 findCarCommand 共用）。
    private static func sendEnvelope(_ sess: Session, path: String,
                                     dataPairs: [(String, Any)],
                                     extraRetry: Bool = false) async throws -> [String: Any] {
        // v252：data 与请求头改用 CheryLinker-iOS 构造——
        // data 改 sortedKeys 紧凑序列化、userId 取令牌内解析
        // 值（cloudriveUserId，与头严格一致）；access_token
        // 缺 NTSP 前缀时自动补齐（其 CheryApi.request 口径）；
        // 补 okhttp UA 与 Accept。信封拼装与签名换取不变：
        // 签名仍走授权服务 /v1/sign（同一公式对新 data 串签，
        // 线上字节与本地签等价——Lu 定例密钥不进包）
        let uid = cloudriveUserId(sess)
        let data = sortedDataJSON(dataPairs, userId: uid)
        let requestId = Crypto.randomHex(32)
        let sign = try await fetchSign(sess, data: data, requestId: requestId, extraRetry: extraRetry)
        let env = orderedJSON([(K.appIdKey, appId), (K.dataKey, data), (K.requestIdKey, requestId),
                               (K.versionKey, K.versionValue), (K.signKey, sign)])
        let headers: [String: String] = [
            "Content-Type": "application/json",
            "User-Agent": "okhttp/4.9.0",
            "Accept": "application/json",
            K.userId: uid,
            K.timestamp: String(Int(Date().timeIntervalSince1970 * 1000)),
            K.accessTokenParam: sess.sdkToken.hasPrefix("NTSP") ? sess.sdkToken : "NTSP" + sess.sdkToken,
        ]
        let r = try await http("\(cloudrive)\(path)", method: "POST", headers: headers, body: env)
        guard let json = r.json else {
            throw APIError(message: "cloudrive HTTP \(r.status): \(short(r.text))")
        }
        return json
    }

    private static func cloudrive(_ sess: Session, path: String,
                                  dataPairs: [(String, Any)],
                                  extraRetry: Bool = false) async throws -> [String: Any] {
        let json = try await cloudriveEnvelope(sess, path: path, dataPairs: dataPairs, extraRetry: extraRetry)
        guard is200(json[K.resultCode]) else {
            throw APIError(message: "cloudrive 拒绝 resultCode=\(stringify(json[K.resultCode])) \(stringify(json[K.resultMessage]))")
        }
        if let s = json[K.dataKey] as? String,
           let parsed = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] {
            return parsed
        }
        return (json[K.dataKey] as? [String: Any]) ?? [:]
    }

    static func getCondition(_ sess: Session) async throws -> [String: Any] {
        // v196：状态刷新是常驻轮询路径，签名换取多放宽一轮重试（见 fetchSign）
        try await cloudrive(sess,
                            path: pCondition,
                            dataPairs: [(K.userId, sess.dtspId), (K.vin, sess.vin)],
                            extraRetry: true)
    }

    /// 行程记录（按天）：返回 行程列表字段 原始数组，字段解析在 Store 层。
    /// 接口与字段经 Lu 2026-11-28 抓包实证（行程接口）。
    static func getTrips(_ sess: Session, date: String) async throws -> [[String: Any]] {
        let d = try await cloudrive(sess,
                                    path: pTrips,
                                    dataPairs: [(K.searchDate, date), (K.userId, sess.dtspId), (K.vin, sess.vin)])
        return (d[K.dataList] as? [[String: Any]]) ?? []
    }

    /// 车辆权限树（v252 采用 CheryLinker-iOS 的 permissionList
    /// 构造，此前我方 A 线没有这个端点）：data =
    /// {appRoleTypeList:[1], userId, vin, vehicleTypeId?}，
    /// vehicleTypeId 仅会话里有值时才带（其口径）。响应 data
    /// 是 JSON 数组字符串，解析回数组原文返回。其仓库未定义
    /// 权限条目 → 功能的映射（其自身 App 也未调用此接口），
    /// 故本层只按其实测构造取回原树，门控语义无从移植、
    /// 不臆造（Store 侧只存原树，A 线可见性口径不变）
    static func permissionList(_ sess: Session) async throws -> [[String: Any]] {
        var pairs: [(String, Any)] = [(K.appRoleTypeList, [1]),
                                      (K.userId, sess.dtspId),
                                      (K.vin, sess.vin)]
        if !sess.vehicleTypeId.isEmpty {
            pairs.append((K.vehicleTypeId, sess.vehicleTypeId))
        }
        let json = try await cloudriveEnvelope(sess, path: pPermission,
                                               dataPairs: pairs)
        guard is200(json[K.resultCode]) else {
            throw APIError(message: "cloudrive 拒绝 resultCode=\(stringify(json[K.resultCode])) \(stringify(json[K.resultMessage]))")
        }
        if let s = json[K.dataKey] as? String,
           let parsed = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [[String: Any]] {
            return parsed
        }
        return (json[K.dataKey] as? [[String: Any]]) ?? []
    }

    /// MQTT 通道凭据（v252 采用 CheryLinker-iOS 的 mqttData
    /// 构造，此前我方 A 线没有这个端点）：data = {userId,
    /// vin}，返回业务 data 原字典。其仓库里此接口标注「保留
    /// 给后续车控使用」、自身未消费，我方同样先取回备用，
    /// 不接执行链
    static func mqttCredential(_ sess: Session) async throws -> [String: Any] {
        try await cloudrive(sess,
                            path: pMqtt,
                            dataPairs: [(K.userId, sess.dtspId), (K.vin, sess.vin)])
    }

    /// 门锁命令。注意：命令枚举与状态枚举方向相反（2026-11-28 抓包时间线实锤：
    /// 官方 App 发 门锁命令字段 "1" 后状态 车锁状态字段 变 1=未锁，发 "0" 后回 0=已锁），
    /// 即命令 "1"=解锁、"0"=上锁；而状态 车锁状态字段 是 0=已锁、1=未锁（车锁状态字段Text 等
    /// 状态解读不要跟着改）。此前按同构发反了，Lu 实车确认。
    static func doorCommand(_ sess: Session, lock: Bool) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: pDoor,
                                    dataPairs: [(K.doorState, lock ? "0" : "1"),
                                                (K.userId, sess.dtspId), (K.vin, sess.vin)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 远程启动 / 熄火（启动参数经 Lu 2026-11-28 19:08 抓包实证：发动机字段="1" + 发动机时长字段="15"）。
    /// 熄火未抓到：按 门锁命令字段 同构推断——发动机字段="0"、发动机时长字段 同样带 "15"，待实测。
    static func engineCommand(_ sess: Session, start: Bool) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: pEngine,
                                    dataPairs: [(K.engineState, start ? "1" : "0"),
                                                (K.engineTime, "15"),
                                                (K.userId, sess.dtspId), (K.vin, sess.vin)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 车窗通风 / 关闭 / 全开（参数经 Lu 2026-11-29 两次抓包时间线实证：08:34 包——
    /// 命令前四窗状态全 2（关闭）→ 发 "1" → 四窗全变 1（通风）→ 发 "0" → 全回 2；
    /// 09:06 包——发 "3" 后四窗全开）。state = 命令 车窗命令字段 值："1"=通风、
    /// "0"=关闭、"3"=全开。注意命令枚举与状态枚举不同：状态 官方车窗状态枚举 是
    /// 1=通风 / 2=关闭 / 3=打开，而命令关闭是 "0"，别混。载荷顺序照抓包。
    static func windowCommand(_ sess: Session, state: String) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: pWindow,
                                    dataPairs: [(K.userId, sess.dtspId), (K.vin, sess.vin),
                                                (K.windowState, state)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 寻车（闪灯鸣笛）（参数经 Lu 2026-11-29 09:06 抓包实证：载荷只有 {用户标识, 车辆标识}，
    /// 无其他字段；官方 App 即发即走、不轮询 结果查询接口，命令被接受
    /// （结果码 200 + 序号）即算下发成功）。连发会被车端拒：1.4 秒后第二单回
    /// 结果码 628「远控正在执行，请稍后重试」——非 200 时把 结果消息字段
    /// 原样抛出供上层展示，不套 cloudrive 的「拒绝 结果码=」前缀（原样呈现
    /// 只加在寻车这条路径上，其他命令的既有错误口径不动）。
    static func findCarCommand(_ sess: Session) async throws -> String {
        let json = try await cloudriveEnvelope(sess,
                                               path: pFind,
                                               dataPairs: [(K.userId, sess.dtspId), (K.vin, sess.vin)])
        guard is200(json[K.resultCode]) else {
            let msg = stringify(json[K.resultMessage])
            throw APIError(message: msg.isEmpty
                ? "寻车失败 resultCode=\(stringify(json[K.resultCode]))" : msg)
        }
        var dataDict: [String: Any]?
        if let s = json[K.dataKey] as? String {
            dataDict = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
        } else {
            dataDict = json[K.dataKey] as? [String: Any]
        }
        let seq = stringify(dataDict?[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: json[K.dataKey] ?? "")))") }
        return seq
    }

    /// 后备箱解锁（参数经 Lu 2026-11-29 10:13 抓包实证：载荷只有 {用户标识, 车辆标识}，
    /// 与 findCar 相同；官方 App 不轮询 结果查询接口，命令被接受
    /// （结果码 200 + 序号）即下发成功，后续靠刷车况看 后备箱状态字段 变化确认）。
    /// 与寻车同口径：非 200 时把 结果消息字段 原样抛出供上层展示。
    /// 注意命令只有「解锁」一向（无关闭命令）；状态 后备箱状态字段 实测 0=关闭、1=已解锁/打开
    /// （抓包时间线 0→1；SDK 旧记 1=开 / 2=关 与实测不符，以实测为准）。
    static func trunkCommand(_ sess: Session) async throws -> String {
        let json = try await cloudriveEnvelope(sess,
                                               path: pTrunk,
                                               dataPairs: [(K.userId, sess.dtspId), (K.vin, sess.vin)])
        guard is200(json[K.resultCode]) else {
            let msg = stringify(json[K.resultMessage])
            throw APIError(message: msg.isEmpty
                ? "后备箱解锁失败 resultCode=\(stringify(json[K.resultCode]))" : msg)
        }
        var dataDict: [String: Any]?
        if let s = json[K.dataKey] as? String {
            dataDict = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
        } else {
            dataDict = json[K.dataKey] as? [String: Any]
        }
        let seq = stringify(dataDict?[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: json[K.dataKey] ?? "")))") }
        return seq
    }

    /// 空调 / 座椅命令族（参数经 Lu 2026-11-29 08:39 抓包时间线实证，统一端点 空调字段）。
    /// 载荷顺序照抓包：{空调字段, 空调温度字段, 空调时长字段, 空调类型字段, [座椅字段], userId, vin}，
    /// 其中 空调时长字段="15"、空调类型字段="1" 全程未变，照抄。注意命令枚举与状态枚举相反：
    /// 命令 空调字段 "1"=开 / "0"=关，而状态 空调字段 是 0=开 / 1=关（同门/窗的老坑）。
    /// 关空调时温度位传 "0"（抓包原样）；开 / 调温传目标温度（"18.0" 式一位小数）。
    /// 座椅字段每单最多带一个（主驾加热字段 / 副驾加热字段 / 主驾通风字段 /
    /// 副驾通风字段），开="2"、关="0"；注意加热命令值 "2" 与状态档位不同（发 "2" 后
    /// 状态回 3=最高档），只做开关两档、不做多档。其中副驾通风 副驾通风字段 本次
    /// 未抓到命令，按与主驾通风同字段名同格式同构接入（待实测，非抓包实证）。
    static func airCommand(_ sess: Session, on: Bool, temperature: String,
                           seat: (key: String, value: String)? = nil) async throws -> String {
        var pairs: [(String, Any)] = [(K.airState, on ? "1" : "0"),
                                      (K.airTemperature, temperature),
                                      (K.airTime, "15"),
                                      (K.airType, "1")]
        if let seat { pairs.append((seat.key, seat.value)) }
        pairs.append((K.userId, sess.dtspId))
        pairs.append((K.vin, sess.vin))
        let d = try await cloudrive(sess,
                                    path: pAir,
                                    dataPairs: pairs)
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 天窗命令（参数经 Lu 2026-11-29 08:59 抓包时间线实证）。端点路径与命令字段同名
    /// 天窗字段，但命令枚举与状态枚举不同，别混：命令 "2"=翘起、"1"=打开、
    /// "0"=关闭；状态实测 2=关闭、1=翘起、7=已打开、3/5=动作中。载荷顺序照抓包：
    /// {天窗字段, 天窗状态字段, 天窗类型字段, userId, vin}，其中
    /// 天窗状态字段="11"、天窗类型字段="0" 全程恒定，照抄。
    static func sunroofCommand(_ sess: Session, op: String) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: pSunroof,
                                    dataPairs: [(K.sunroofOperateState, op),
                                                (K.sunroofState, "11"),
                                                (K.sunroofType, "0"),
                                                (K.userId, sess.dtspId), (K.vin, sess.vin)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 轮询指令结果，同时带回失败原因 失败原因字段（抓包实证：result=1 且 失败原因字段 非空 = 终局失败，
    /// 如「车内有钥匙，无法远控」，须原样展示）。结果码=1008（无数据）= 结果还没出，
    /// cloudrive 会把它当拒绝抛出，这里转成 (-1, nil)，由调用方继续轮询。
    static func findResultDetail(_ sess: Session, seq: String) async throws -> (result: Int, codeMsg: String?) {
        do {
            let d = try await cloudrive(sess,
                                        path: pResult,
                                        dataPairs: [(K.seq, seq), (K.userId, sess.dtspId), (K.vin, sess.vin)])
            let result: Int
            if let n = d[K.result] as? NSNumber { result = n.intValue } else { result = -1 }
            let msg = d[K.codeMsg] as? String
            return (result, (msg?.isEmpty == false) ? msg : nil)
        } catch let e as APIError where e.message.contains("\(K.resultCode)=1008") {
            return (-1, nil)
        }
    }

    static func findResult(_ sess: Session, seq: String) async throws -> Int {
        try await findResultDetail(sess, seq: seq).result
    }

    // MARK: - ASD（车控密码）

    private static func asdHeaders(_ sess: Session, jtwToken: String?) -> [String: String] {
        var h: [String: String] = [
            "Content-Type": "application/json",
            K.authorization: sess.sdkToken,
            K.userId: sess.asdId,
            K.nonce: Crypto.randomHex(32),
            K.timestamp: String(Int(Date().timeIntervalSince1970 * 1000)),
            K.xAppId: K.chery,
        ]
        if let jtwToken { h[K.xRcPwd] = jtwToken }
        return h
    }

    private static func asdPost(_ sess: Session, path: String,
                                bodyPairs: [(String, Any)], jtwToken: String? = nil) async throws -> Any? {
        let r = try await http("\(asd)\(path)", method: "POST",
                               headers: asdHeaders(sess, jtwToken: jtwToken),
                               body: orderedJSON(bodyPairs))
        guard let json = r.json else {
            throw APIError(message: "ASD \(path) HTTP \(r.status): \(short(r.text))")
        }
        guard stringify(json[K.code]) == "000000" else {
            throw APIError(message: "ASD \(path) code=\(stringify(json[K.code])): \(short(r.text))")
        }
        return json[K.body]
    }

    static func getPublicKey(_ sess: Session) async throws -> String {
        let body = try await asdPost(sess, path: K.asdPublicKeyPath,
                                     bodyPairs: [(K.channelCode, K.chery)])
        let dict = body as? [String: Any]
        let key = [dict?[K.publicKey], dict?[K.publickey], dict?[K.key]]
            .compactMap { $0 as? String }.first ?? ""
        if key.isEmpty {
            throw APIError(message: "获取车控公钥失败：响应里没有公钥 \(short(String(describing: body ?? ""), 200))")
        }
        return key
    }

    static func pinValid(_ sess: Session, pin: String, publicKeyB64: String) async throws
        -> (jtwToken: String, expiresIn: Int) {
        guard let password = Crypto.rsaPkcs1EncryptBase64(publicKeyB64: publicKeyB64, plaintext: pin) else {
            throw APIError(message: "PIN 加密失败")
        }
        let body = try await asdPost(sess, path: K.asdValidPath,
                                     bodyPairs: [(K.platform, sess.platform), (K.vin, sess.vin), (K.type, 0),
                                                 (K.password, password), (K.channelCode, K.chery),
                                                 (K.tid, sess.asdId)])
        let dict = body as? [String: Any]
        let token = dict?[K.jtwToken] as? String ?? ""
        if token.isEmpty {
            throw APIError(message: "车控密码校验没返回令牌：\(short(String(describing: body ?? ""), 200))")
        }
        let expires = (dict?[K.expiresIn] as? NSNumber)?.intValue ?? 600000
        return (token, expires)
    }

    static func sleep(ms: Int) async {
        try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
    }
}

private extension String {
    /// 对应 TS encodeURIComponent
    var urlEncoded: String {
        addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? self
    }
}

/// 密码登录的 AES/CBC/PKCS5 加密（v195 自 v194 移植，v194
/// 按 1.0.4 字节码逐指令定版）：
/// key = random 字符串的 UTF-8 原文字节（须 16/24/32 B，
/// 服务端下发 16 字符 → AES-128）、IV = iv 字符串的 UTF-8
/// 原文字节（须 16 B）；明文 = password + "|" + random
/// （"|" 在明文内、不是段分隔）；AES/CBC/PKCS5（=PKCS7）
/// 加密后输出单段标准 Base64
enum PasswordCrypto {
    static func encrypt(password: String, random: String, iv: String) -> String? {
        let key = Data(random.utf8)
        let ivData = Data(iv.utf8)
        guard [16, 24, 32].contains(key.count), ivData.count == 16 else { return nil }
        let src = Data("\(password)|\(random)".utf8)
        var out = Data(count: src.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var outLen = 0
        let status = key.withUnsafeBytes { keyPtr in
            ivData.withUnsafeBytes { ivPtr in
                src.withUnsafeBytes { srcPtr in
                    out.withUnsafeMutableBytes { outPtr in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                                srcPtr.baseAddress, src.count,
                                outPtr.baseAddress, outCapacity, &outLen)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.removeSubrange(outLen..<out.count)
        return out.base64EncodedString()
    }

    /// 校验失败原因（字节数为 UTF-8 字节数）
    static func failureReason(random: String, iv: String) -> String {
        let keyCount = Data(random.utf8).count
        if ![16, 24, 32].contains(keyCount) {
            return "random 必须是 16/24/32 字节，实际 \(keyCount)"
        }
        let ivCount = Data(iv.utf8).count
        return "iv 必须是 16 字节，实际 \(ivCount)"
    }
}
