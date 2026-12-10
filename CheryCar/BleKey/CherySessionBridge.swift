import Foundation

/// 把本 App 现有登录态（CheryAPI.loadSession）翻译成蓝牙钥匙领料与厂商桥接
/// 需要的字段，替代 zhilian 原版对 CheryVehicleSDK 的
/// KeychainStore.loadActiveCherySession 的依赖。
///
/// 不新增任何存储、不碰钥匙串：只读 CheryAPI 已有的会话。
/// 找不到等价物时不编造——loadActive 直接返回 nil，调用方按「未登录」处理。
enum CherySessionBridge {
    struct Credentials {
        /// 手机号（领料 phone / 厂商 mobile）
        let phone: String
        /// SDK 令牌（领料 sdkToken / 厂商 appToken / usersig）
        let sdkToken: String
        /// 车控用户标识（领料 dtspUserId / 厂商 userId）
        let dtspUserId: String
        /// 登录 accessToken（厂商 currentAccessToken 首选）
        let accessToken: String
    }

    static func loadActive() -> Credentials? {
        guard let s = CheryAPI.loadSession() else { return nil }
        return Credentials(phone: s.phone, sdkToken: s.sdkToken,
                           dtspUserId: s.dtspId, accessToken: s.accessToken)
    }
}
