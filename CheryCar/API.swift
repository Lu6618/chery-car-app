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
enum ControlChannel: String, Codable {
    case cloudrive
    case asc
}

struct Session: Codable, Equatable {
    var phone: String
    var accessToken: String
    var refreshToken: String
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
    /// 权限表请求要用（v185）：车辆列表项的车型 id 与授权方式
    /// 原值（登录时同批解析；v185 前的旧会话为空，靠
    /// backfillVehicleMeta 用存量 accessToken 回车辆列表补齐，
    /// 不必重新登录）
    var vehicleId: String = ""
    var autMethod: String = ""
    /// 按车能力集（v185）：权限表派生出的能力键排序数组（见
    /// Capabilities）。nil = 从未成功拉到表——与空数组严格
    /// 区分：Lu 定 fail-closed，无表时一切有映射的功能按
    /// 不支持处理。随会话落盘、随凭据镜像同步给扩展
    var capabilities: [String]? = nil
    /// 权限表条目总数（v186）：最近一次成功拉到的权限条目
    /// 数（派生前的 id 全集大小），设置页「功能权限」行
    /// 显示「已获取 N 项」用；Optional，老会话 JSON 无此
    /// 键时解码为 nil，不影响兼容
    var permissionEntries: Int? = nil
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

/// 授权预检三态（v156）：服务不可达与明确拒绝必须分开——前者走
/// 离线宽限，后者落未授权态，两者混同会把服务抖动误判成未授权
/// v177：passed 携带服务端下发的到期时间（nil = 长期授权），
/// 供到期自动提醒排期（AuthExpiryReminder）
enum AuthCheckResult {
    case passed(expiresAt: Date?)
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
    // v183 转正命令路径（尾门 / 方向盘加热，参数来源见对应命令函数注释）
    private static let pLiftgate = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x9E, 0xFD, 0x4A, 0x2B, 0x5F, 0x29, 0x3D, 0x29, 0xBD, 0xE4, 0x49, 0x2D, 0x59, 0x3C, 0x2C, 0x1F, 0x86, 0xF5, 0x58, 0x3A])
    private static let pSteering = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x81, 0xE0, 0x49, 0x3A, 0x4A, 0x21, 0x27, 0x2B, 0xA5, 0xFC, 0x49, 0x3A, 0x54, 0x00, 0x2C, 0x2D, 0x86])
    // v184 命令路径（哨兵模式 / 防盗提醒，参数来源见对应命令函数注释）
    private static let pSentinel = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x81, 0xF1, 0x42, 0x2B, 0x51, 0x26, 0x2C, 0x20, 0xA1, 0xE3, 0x45, 0x2B, 0x5B, 0x20])
    private static let pTheftSet = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7B, 0x27, 0x27, 0x38, 0x80, 0xFB, 0x40, 0x70, 0x4E, 0x2D, 0x21, 0x25, 0x91, 0xF8, 0x49, 0x0D, 0x5D, 0x25, 0x26, 0x38, 0x97, 0xD7, 0x43, 0x31, 0x4C, 0x3A, 0x26, 0x20, 0xDD, 0xE2, 0x49, 0x37, 0x51, 0x2B, 0x25, 0x29, 0xB1, 0xFB, 0x41, 0x32, 0x59, 0x26, 0x2D, 0x63, 0x86, 0xFC, 0x49, 0x39, 0x4C, 0x1A, 0x2C, 0x21, 0x9B, 0xFA, 0x48, 0x0C, 0x4C, 0x29, 0x3D, 0x39, 0x81])
    private static let pTheftGet = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7C, 0x29, 0x3D, 0x2D, 0xDD, 0xE0, 0x44, 0x3A, 0x5E, 0x3C, 0x1B, 0x29, 0x9F, 0xFD, 0x42, 0x3B, 0x17, 0x2F, 0x2C, 0x38, 0xA6, 0xFC, 0x49, 0x39, 0x4C, 0x1A, 0x2C, 0x21, 0x9B, 0xFA, 0x48, 0x0C, 0x4C, 0x29, 0x3D, 0x39, 0x81])
    // v185 权限表端点（A 线按车能力集，参数来源见 fetchPermissionIds）
    private static let pPermissions = Obf.s([0x70, 0x5B, 0x20, 0x2C, 0x3E, 0x8B, 0xD5, 0x5C, 0x2F, 0x7C, 0x29, 0x3D, 0x2D, 0xDD, 0xF6, 0x4D, 0x2C, 0x5D, 0x0C, 0x28, 0x38, 0x93, 0xBB, 0x5A, 0x3A, 0x50, 0x21, 0x2A, 0x20, 0x97, 0xBB, 0x5C, 0x3A, 0x4A, 0x25, 0x20, 0x3F, 0x81, 0xFD, 0x43, 0x31, 0x74, 0x21, 0x3A, 0x38])
    private static let sessionAccount = "chery.session.v1"

    // MARK: - 会话持久化（Keychain；PIN 永不落盘）

    static func loadSession() -> Session? {
        guard let data = Keychain.load(account: sessionAccount),
              let sess = try? JSONDecoder().decode(Session.self, from: data),
              !sess.sdkToken.isEmpty else { return nil }
        return sess
    }

    static func saveSession(_ sess: Session) {
        if let data = try? JSONEncoder().encode(sess) {
            Keychain.save(data, account: sessionAccount)
        }
        // v97：顺手同步凭据镜像，供控制中心 / 小组件按钮在扩展进程里发命令
        SharedCreds.syncSession(sess)
    }

    static func clearSession() {
        renewedRelay = nil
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
                             headers: [String: String], body: String?) async throws -> HTTPResult {
        guard let u = URL(string: url) else { throw APIError(message: "URL 无效") }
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

    private static func short(_ t: String, _ n: Int = 220) -> String {
        t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 与 JSON.stringify 同语义的有序 JSON 拼装（字段顺序与原型一致）
    private static func orderedJSON(_ pairs: [(String, Any)]) -> String {
        let parts = pairs.map { (k, v) -> String in
            if let s = v as? String { return "\(escape(k)):\(escape(s))" }
            if let i = v as? Int { return "\(escape(k)):\(i)" }
            // v185：整数数组（权限请求的 appRoleTypeList）——此前
            // 无调用方传数组、落 null 分支；新增分支不影响存量
            if let a = v as? [Int] { return "\(escape(k)):[\(a.map { String($0) }.joined(separator: ","))]" }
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

    static func sendSms(phone: String) async throws -> String {
        let r = try await http("\(uaa)\(K.smsPath)",
                               method: "POST",
                               headers: ["Content-Type": "application/json",
                                         "accept-language": "zh-CN,zh"],
                               body: orderedJSON([(K.mobile, phone), (K.template, K.loginValue)]))
        if let json = r.json, is200(json[K.status]) { return "验证码已发送" }
        throw APIError(message: "发短信失败 HTTP \(r.status): \(short(r.text))")
    }

    static func loginAndBootstrap(phone: String, code: String) async throws -> Session {
        let r = try await http("\(uaa)\(K.loginPath)",
                               method: "POST",
                               headers: ["Content-Type": "application/json",
                                         "accept-language": "zh-CN,zh"],
                               body: orderedJSON([(K.mobile, phone), (K.verificationCode, code)]))
        guard let json = r.json, is200(json[K.status]),
              let data = json[K.dataKey] as? [String: Any],
              !stringify(data[K.accessToken]).isEmpty else {
            throw APIError(message: "登录失败 HTTP \(r.status): \(short(r.text))")
        }
        let accessToken = stringify(data[K.accessToken])
        let refreshToken = stringify(data[K.refreshToken])

        // 换车控 SDK token（明文通道，与官方 App 请求一致）
        let tsp = try await exchangeSdkToken(accessToken: accessToken)

        // 车辆列表（取 VIN / 车型 / 车牌 + 通道判定字段）
        var vin = "", carName = "", plate = "", modelLine = ""
        var platform = 1, iccid = "", sn = ""
        var vehicleId = "", autMethod = ""
        var channel: ControlChannel = .cloudrive
        let l = try await http(
            "\(consumer)\(K.carListPath)\(accessToken.urlEncoded)\(K.terminalSuffix)",
            method: "GET",
            headers: ["User-Agent": "Dart/3.10 (dart:io)"],
            body: nil)
        if let ljson = l.json, let arr = ljson[K.dataKey] as? [[String: Any]], !arr.isEmpty {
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
            // v185：权限表请求的入参（车型 id 是列表项的
            // vehicleId 字段——与列表项里另一个 vehicleTypeId
            // 字段不是一回事，抓包样本 vehicleId="20402"、
            // vehicleTypeId="6496913"，别取错）
            vehicleId = stringify(v[K.vehicleId])
            autMethod = stringify(v[K.autMethod])
            if platformSeen {
                channel = (platform == 0) ? .asc : .cloudrive
            } else if let cd = Self.parseCustomerData(v[K.customerData]),
                      (cd[K.frameworkPlatform] as? NSNumber)?.intValue == 2,
                      stringify(cd[K.isNewControl]) == "1" {
                channel = .asc
            }
        }

        let sess = Session(phone: phone,
                           accessToken: accessToken,
                           refreshToken: refreshToken,
                           sdkToken: tsp.sdkToken,
                           sdkExpire: tsp.sdkExpire,
                           asdId: tsp.asdId,
                           dtspId: tsp.dtspId,
                           vin: vin, carName: carName, plate: plate,
                           modelLine: modelLine.isEmpty ? nil : modelLine,
                           channel: channel, platform: platform,
                           iccid: iccid, sn: sn,
                           vehicleId: vehicleId, autMethod: autMethod)
        if sess.vin.isEmpty { throw APIError(message: "车辆列表里没拿到 VIN") }
        if sess.dtspId.isEmpty { throw APIError(message: "SDK 令牌响应缺车控用户标识") }
        renewedRelay = nil
        saveSession(sess)
        // ASC 会话补一次 lioncloud 侧的令牌核验（官方 App 登录后
        // 同样先行一步）：失败不阻塞登录，状态/控制请求各自还会
        // 带签名重试，见 LionAPI.verifyToken
        if sess.channel == .asc {
            await LionAPI.verifyToken(sess)
        }
        return sess
    }

    /// 消费端 accessToken → 车控 SDK 令牌全套（登录链与 refresh
    /// 续期共用同一份交换请求：请求形状与登录时逐字一致——路径
    /// 尾随 accessToken、体 "{}"、Dart UA）
    private static func exchangeSdkToken(accessToken: String) async throws
        -> (sdkToken: String, sdkExpire: String, asdId: String, dtspId: String) {
        let t = try await http(
            "\(consumer)\(K.tspPath)\(accessToken.urlEncoded)",
            method: "POST",
            headers: ["Content-Type": "application/json; charset=UTF-8",
                      "User-Agent": "Dart/3.10 (dart:io)"],
            body: "{}")
        guard let tjson = t.json, is200(tjson[K.status]),
              let td = tjson[K.dataKey] as? [String: Any],
              !stringify(td[K.sdkTokenField]).isEmpty else {
            throw APIError(message: "SDK 令牌获取失败 HTTP \(t.status): \(short(t.text))")
        }
        return (stringify(td[K.sdkTokenField]), stringify(td[K.sdkTokenExpire]),
                stringify(td[K.userId]), stringify(td[K.dtspUserId]))
    }

    /// refresh-token 静默续期（v183）：向 UAA 刷新端点以
    /// grant_type=refresh_token 换新 accessToken（响应带新
    /// refreshToken 则轮换、不带则沿用旧的），再重跑 SDK 令牌
    /// 交换（renewThenDerive 同构）；手机号 / 车辆 / 通道字段
    /// 沿用旧会话，落盘（saveSession 连带刷新凭据镜像）后返回
    /// 新会话。流程与参数源自 hajirui 1.0.4 未混淆版反编译确证
    /// （AuthApi.refreshAccessToken + SessionRepository
    /// .renewThenDerive）。任一步失败返回 nil——调用方回落
    /// 现行行为（999 照旧呈现、用户重新登录），不硬接
    static func refreshSession(_ sess: Session) async -> Session? {
        guard !sess.refreshToken.isEmpty,
              let r = try? await http("\(uaa)\(K.refreshPath)",
                                      method: "POST",
                                      headers: ["Content-Type": "application/json",
                                                "accept-language": "zh-CN,zh"],
                                      body: orderedJSON([(K.grantType, K.grantTypeValue),
                                                         (K.refreshToken, sess.refreshToken)])),
              let json = r.json, is200(json[K.status]),
              let data = json[K.dataKey] as? [String: Any] else { return nil }
        let newAccessToken = stringify(data[K.accessToken])
        guard !newAccessToken.isEmpty,
              let tsp = try? await exchangeSdkToken(accessToken: newAccessToken) else { return nil }
        var renewed = sess
        renewed.accessToken = newAccessToken
        let rotated = stringify(data[K.refreshToken])
        if !rotated.isEmpty { renewed.refreshToken = rotated }
        renewed.sdkToken = tsp.sdkToken
        renewed.sdkExpire = tsp.sdkExpire
        renewed.asdId = tsp.asdId
        renewed.dtspId = tsp.dtspId
        saveSession(renewed)
        return renewed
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
        guard let r = try? await http("\(authService)\(K.authCheckPath)", method: "POST",
                                      headers: ["Content-Type": "application/json"], body: body)
        else { return .unreachable }
        if r.status == 200 {
            // 到期时间：服务端回 epoch 毫秒（数值或数字字符串），
            // null / 缺失 = 长期授权（v177 到期提醒的排期输入）
            let ms = Double(stringify(r.json?[K.expiresAt]))
            return .passed(expiresAt: ms.map { Date(timeIntervalSince1970: $0 / 1000) })
        }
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
    private static func fetchSign(_ sess: Session, data: String, requestId: String) async throws -> String {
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
        var signed: HTTPResult? = nil
        var attempt = 0
        while signed == nil {
            do {
                signed = try await http("\(authService)\(K.authSignPath)", method: "POST",
                                        headers: ["Content-Type": "application/json"], body: body)
            } catch {
                attempt += 1
                if attempt > 2 {
                    throw APIError(message: "授权服务连接失败，请检查网络后重试")
                }
                try? await Task.sleep(nanoseconds: attempt == 1 ? 1_000_000_000 : 2_500_000_000)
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

    // MARK: - cloudrive（状态 / 控制）

    /// v183 续期接力：续期发生在 cloudrive 内部，调用方（Store /
    /// 快捷指令执行器）手里仍是旧会话对象——按旧 sdkToken 记住
    /// 续期后的新会话，后续同进程调用在信封入口自动换用，避免
    /// 拿旧 refreshToken 反复续期（轮换型服务端可能吊销整条
    /// 令牌族）；重新登录与退出登录时清除（loginAndBootstrap /
    /// clearSession 各置空一次）
    private static var renewedRelay: (staleSdkToken: String, session: Session)?

    private static func relayedSession(_ sess: Session) -> Session {
        if let r = renewedRelay, r.staleSdkToken == sess.sdkToken { return r.session }
        return sess
    }

    /// cloudrive 原始信封请求：拼信封 / 向授权服务换签名 / 发请求 / 解析 JSON 信封为止，
    /// 结果码 校验与 载荷解析留给调用方（cloudrive 与 findCarCommand 共用）。
    /// v183：resultCode=999（SDK 令牌失效，Lu 2026-12-02 实遇）时
    /// 先走 refreshSession 静默续期，成功用新会话把本请求原样
    /// 重发一次；续期失败则原样返回 999 响应，由 cloudrive()
    /// 照旧抛拒绝（回落现行重新登录行为）。只重发一次，不递归
    private static func cloudriveEnvelope(_ sess: Session, path: String,
                                          dataPairs: [(String, Any)]) async throws -> [String: Any] {
        let sess = relayedSession(sess)
        let json = try await cloudriveEnvelopeOnce(sess, path: path, dataPairs: dataPairs)
        guard stringify(json[K.resultCode]) == "999",
              let renewed = await refreshSession(sess) else { return json }
        renewedRelay = (staleSdkToken: sess.sdkToken, session: renewed)
        return try await cloudriveEnvelopeOnce(renewed, path: path, dataPairs: dataPairs)
    }

    private static func cloudriveEnvelopeOnce(_ sess: Session, path: String,
                                              dataPairs: [(String, Any)]) async throws -> [String: Any] {
        let data = orderedJSON(dataPairs)
        let requestId = Crypto.randomHex(32)
        let sign = try await fetchSign(sess, data: data, requestId: requestId)
        let env = orderedJSON([(K.appIdKey, appId), (K.dataKey, data), (K.requestIdKey, requestId),
                               (K.versionKey, K.versionValue), (K.signKey, sign)])
        let headers: [String: String] = [
            "Content-Type": "application/json",
            K.userId: sess.dtspId,
            K.timestamp: String(Int(Date().timeIntervalSince1970 * 1000)),
            K.accessTokenParam: sess.sdkToken,
        ]
        let r = try await http("\(cloudrive)\(path)", method: "POST", headers: headers, body: env)
        guard let json = r.json else {
            throw APIError(message: "cloudrive HTTP \(r.status): \(short(r.text))")
        }
        return json
    }

    private static func cloudrive(_ sess: Session, path: String,
                                  dataPairs: [(String, Any)]) async throws -> [String: Any] {
        let json = try await cloudriveEnvelope(sess, path: path, dataPairs: dataPairs)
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
        try await cloudrive(sess,
                            path: pCondition,
                            dataPairs: [(K.userId, sess.dtspId), (K.vin, sess.vin)])
    }

    // MARK: - 按车能力集（v185）

    /// 拉本车权限表（A 线）：POST 权限端点，载荷逐字对齐
    /// **官方 App 抓包原文**（capture/2026-11-28-001026
    /// #164/#165/#190/#191 四条一致）：{appRoleTypeList: [1],
    /// userId: <dtspId>, vehicleTypeId: <列表项 vehicleId>,
    /// vin}。响应信封 resultCode="200"，data 为字符串化的
    /// 权限树数组（{"pid","text","code","id"} 节点，id 是
    /// 字符串），collectPermissionIds 递归收 id。
    /// v185 的教训：载荷曾按 hajirui 的派生口径发
    /// appRoleTypeList=[autMethod 拆出的 0] 且漏了 userId——
    /// 真机上表永远拉不到、fail-closed 把按钮全藏了。v186
    /// 按抓包真值修正，并返回脱敏诊断摘要（见
    /// PermissionFetchResult）。走既有 cloudrive 信封（含
    /// 999 续期重发）。成功且条目非空才带回 id 集；其余
    /// 一律 ids=nil（上层按「没表」fail-closed 处理，不把
    /// 一次失败写成空能力集）
    static func fetchPermissionIds(_ sess: Session) async -> PermissionFetchResult {
        guard !sess.vehicleId.isEmpty else {
            return PermissionFetchResult(ids: nil, summary: "A线 未请求：vehicleId 缺失")
        }
        do {
            let json = try await cloudriveEnvelope(
                sess, path: pPermissions,
                dataPairs: [(K.userId, sess.dtspId),
                            (K.vin, sess.vin),
                            (K.vehicleTypeId, sess.vehicleId),
                            (K.appRoleTypeList, Capabilities.roleTypeList)])
            let rc = stringify(json[K.resultCode])
            let data = json[K.dataKey]
            let shape = Capabilities.shapeSummary(data)
            guard is200(json[K.resultCode]) else {
                return PermissionFetchResult(
                    ids: nil, summary: "A线 失败：resultCode=\(rc)，data=\(shape)")
            }
            let ids = Capabilities.collectPermissionIds(from: data ?? "")
            guard !ids.isEmpty else {
                return PermissionFetchResult(
                    ids: nil, summary: "A线 失败：resultCode=\(rc)，data=\(shape)，条目 0")
            }
            return PermissionFetchResult(
                ids: ids, summary: "A线 成功：resultCode=\(rc)，data=\(shape)，条目 \(ids.count)")
        } catch {
            let msg = (error as? APIError)?.message ?? error.localizedDescription
            return PermissionFetchResult(
                ids: nil, summary: "A线 异常：\(String(msg.prefix(80)))")
        }
    }

    /// 旧会话车辆信息回填（v185）：v185 前登录的会话没有
    /// vehicleId / autMethod，权限请求无从构造——用会话里
    /// 存量消费端 accessToken 重拉一次车辆列表（与登录时同一
    /// 请求），按 VIN 命中本车补齐两字段（iccid / sn 为空时
    /// 一并补），落盘后返回新会话。accessToken 已失效 / 列表
    /// 里找不到本车 → nil（上层保持没表、等用户下次正常登录
    /// 时由登录链自然补齐）
    static func backfillVehicleMeta(_ sess: Session) async -> Session? {
        guard sess.vehicleId.isEmpty else { return nil }
        if let filled = await backfillVehicleMetaOnce(sess) { return filled }
        // v186 加固：老会话的消费端 accessToken 多半已过期，
        // 列表拉不到就先走 v183 的静默续期（refreshToken 换
        // 新 accessToken 并落盘）再重试一次——否则 vehicleId
        // 永远补不上、权限表永远没机会拉（v185 真机全藏的
        // 另一条可能断链）
        guard let renewed = await refreshSession(sess) else { return nil }
        return await backfillVehicleMetaOnce(renewed)
    }

    private static func backfillVehicleMetaOnce(_ sess: Session) async -> Session? {
        guard !sess.accessToken.isEmpty,
              let l = try? await http(
                "\(consumer)\(K.carListPath)\(sess.accessToken.urlEncoded)\(K.terminalSuffix)",
                method: "GET",
                headers: ["User-Agent": "Dart/3.10 (dart:io)"],
                body: nil),
              let arr = l.json?[K.dataKey] as? [[String: Any]],
              let v = arr.first(where: { stringify($0[K.vin]) == sess.vin }) else { return nil }
        var out = sess
        out.vehicleId = stringify(v[K.vehicleId])
        out.autMethod = stringify(v[K.autMethod])
        if out.iccid.isEmpty { out.iccid = stringify(v[K.iccid]) }
        if out.sn.isEmpty { out.sn = stringify(v[K.sn]) }
        guard !out.vehicleId.isEmpty else { return nil }
        saveSession(out)
        return out
    }

    /// 行程记录（按天）：返回 行程列表字段 原始数组，字段解析在 Store 层。
    /// 接口与字段经 Lu 2026-11-28 抓包实证（行程接口）。
    static func getTrips(_ sess: Session, date: String) async throws -> [[String: Any]] {
        let d = try await cloudrive(sess,
                                    path: pTrips,
                                    dataPairs: [(K.searchDate, date), (K.userId, sess.dtspId), (K.vin, sess.vin)])
        return (d[K.dataList] as? [[String: Any]]) ?? []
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

    /// 电动尾门开 / 关（v183 转正）。参数源自 hajirui 1.0.4 未混淆版
    /// 反编译确证：其经典通道命令计划与本线同构（同一信封 / 同一
    /// 签名构造），且其门 / 窗 / 发动机枚举与本 App 抓包实证逐项
    /// 吻合，故其尾门参数可信度同级。端点路径尾段与命令字段同名，
    /// 取值字符串 "1"=开 / "0"=关；载荷顺序 {userId, vin, 命令
    /// 字段}（其构造器先放 userId/vin 再放动作字段）。走同一
    /// vehicleCommand + 结果查询轮询口径。注意：方向未经 Lu 实车
    /// 抓包，属「代码确证、待实车核对」一级——核对项见交付清单
    static func liftgateCommand(_ sess: Session, open: Bool) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: pLiftgate,
                                    dataPairs: [(K.userId, sess.dtspId), (K.vin, sess.vin),
                                                (K.liftgateOperateState, open ? "1" : "0")])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 方向盘加热开 / 关（v183 转正）。参数来源同上：三字段均为
    /// 整数——开关字段与档位字段同值（开 1 / 关 0）、持续时长字段
    /// 恒 4；载荷顺序 {userId, vin, 三字段}。A 线无已知方向盘
    /// 状态字段，确认走结果查询轮询（与执行器 confirm 同口径）。
    /// 方向待实车核对（同 liftgateCommand 注释）
    static func steeringWheelCommand(_ sess: Session, on: Bool) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: pSteering,
                                    dataPairs: [(K.userId, sess.dtspId), (K.vin, sess.vin),
                                                (K.switchState, on ? 1 : 0),
                                                (K.gearState, on ? 1 : 0),
                                                (K.continuedTime, 4)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 哨兵模式开 / 关（v184）。参数源自 hajirui 1.0.4 未混淆版
    /// 反编译确证（FULL-DIG §3.6 / v183 EXTRACTION §5）：端点尾段
    /// sentinelSwitch，体 {userId, vin, switchState: 1/0 整数}
    /// （其 Vck 计划 SentinelOn → 1、Off → 0）；走 vehicleCommand
    /// + seq + 结果轮询，与尾门同口径。状态回读键 sentinelMode
    /// （"1"=开）在车况里，翻面以刷新后的车况为准。方向属
    /// 「代码确证、待实车核对」一级——核对项见交付清单
    static func sentinelCommand(_ sess: Session, on: Bool) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: pSentinel,
                                    dataPairs: [(K.userId, sess.dtspId), (K.vin, sess.vin),
                                                (K.switchState, on ? 1 : 0)])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 防盗提醒开 / 关 SET（v184）。参数来源同上：端点尾段与状态
    /// 键同名 theftRemindStatus，体 {userId, vin, theftRemindStatus:
    /// "1"/"0" 字符串}（注意与哨兵的整数开关字段不同型）；走
    /// vehicleCommand + seq + 结果轮询。方向待实车核对（同上）
    static func theftRemindSet(_ sess: Session, on: Bool) async throws -> String {
        let d = try await cloudrive(sess,
                                    path: pTheftSet,
                                    dataPairs: [(K.userId, sess.dtspId), (K.vin, sess.vin),
                                                (K.theftRemindStatus, on ? "1" : "0")])
        let seq = stringify(d[K.seq])
        if seq.isEmpty { throw APIError(message: "指令没返回 seq: \(short(String(describing: d)))") }
        return seq
    }

    /// 防盗提醒状态 GET（v184）：POST cheryAppData/theftRemind/
    /// getTheftRemindStatus，体只有 {vin}（EXTRACTION 确证）。
    /// 响应 data 读同名键 theftRemindStatus（其 TheftStatusMapper
    /// 口径）；data 形态未抓包实证，字符串 / 对象两种都容忍，
    /// 读不到返回 nil（调用方保持未知态、不臆测翻面）。本接口
    /// 不走 vehicleCommand，无 seq、不轮询
    static func theftRemindGet(_ sess: Session) async throws -> Bool? {
        let json = try await cloudriveEnvelope(sess, path: pTheftGet,
                                               dataPairs: [(K.vin, sess.vin)])
        guard is200(json[K.resultCode]) else { return nil }
        func read(_ v: Any?) -> Bool? {
            if let s = v as? String {
                if let parsed = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] {
                    return read(parsed)
                }
                let t = s.trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? nil : (t == "1")
            }
            if let d = v as? [String: Any] {
                let t = stringify(d[K.theftRemindStatus])
                return t.isEmpty ? nil : (t == "1")
            }
            return nil
        }
        return read(json[K.dataKey])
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
