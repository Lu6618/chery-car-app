import Foundation
import Security

/// ProtocolCore 极简 Keychain（v189）：与 App 侧 Keychain 同
/// service（com.lu6618.cherycar），会话条目沿用同一 account，
/// 旧会话 JSON 原地可读（迁移见 SessionStore）
enum PCKeychain {
    private static let service = "com.lu6618.cherycar"

    static func save(_ data: Data, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(attrs) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func load(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 车辆简表（v189，hajirui VehicleBrief 字段集）：登录时从消费端
/// 车辆列表项整表解析；vehicleName / modelLine 是我方展示组装
/// 字段（平台不下发结构化年款/配置，modelLine 在解析时按
/// composeModelLine 拼好落盘，与 v171 口径一致）
struct StoredVehicle: Codable, Equatable {
    var vin: String = ""
    var sn: String = ""
    var iccid: String = ""
    var standardName: String = ""
    var vehicleName: String = ""
    var isDefault: Bool = false
    var vehicleId: String = ""
    var licensenum: String = ""
    var platform: Int = 1
    var vehicleCode: String = ""
    var powerType: Int? = nil
    var airType: String = ""
    var sunroofType: String = ""
    var autMethod: String = ""
    var tempMin: Double? = nil
    var tempMax: Double? = nil
    var tempStep: Double? = nil
    var imageUrl: String = ""
    var modelLine: String? = nil

    /// 展示车名：standardName 优先，缺失回退 vehicleName
    var displayName: String {
        standardName.isEmpty ? vehicleName : standardName
    }

    var channel: PCChannel { PCChannel.from(platform: platform) }
}

/// 存储凭据（v189，hajirui StoredCredentials 的 19 字段 1:1，
/// 另加我方两项：capabilities（能力键派生集，nil = 无表）与
/// permissionEntries（最近一次拉到的条目数，设置页显示用）——
/// 这两项是授权/显隐层的本地状态，不属于协议字段）
struct StoredCredentials: Codable, Equatable {
    var phone: String = ""
    var refreshToken: String = ""
    var accessToken: String = ""
    /// 毫秒 epoch；0 = 未知
    var accessTokenExpire: Int64 = 0
    var refreshExpireAt: Int64 = 0
    /// 手填密钥槽（他的 secretKey）；我方恒空（Vck 签名在服务端）
    var secretKey: String = ""
    var sdkToken: String = ""
    /// 毫秒 epoch；0 = 未知
    var sdkTokenExpire: Int64 = 0
    /// TSP userId（ASD/Lion 侧 userid，即旧 asdId）
    var userId: String = ""
    /// cloudrive 侧 userId（旧 dtspId）
    var dtspUserId: String = ""
    var stspUserId: String = ""
    var vin: String = ""
    var platform: Int = 1
    var vehicles: [StoredVehicle] = []
    /// 毫秒 epoch
    var vehiclesFetchedAt: Int64 = 0
    var provider: String = "chery"
    var zhiyunGlobalId: String = ""
    var zhiyunDeviceId: String = ""
    var qqDeviceId: String = ""

    // 我方本地状态（非协议字段）
    var capabilities: [String]? = nil
    var permissionEntries: Int? = nil
    /// 权限条目 id 原始全集（v191）：catalog 条目级门控
    /// （vehicle_standby 的 permissionIds）要对原始 id 判定，
    /// 派生能力键表达不了矩阵外的 id，故随会话一并落盘
    var permissionIds: [String]? = nil

    var channel: PCChannel { PCChannel.from(platform: platform) }

    /// 当前车（按选中 VIN 命中，缺失回退第一辆 / 默认车）
    var currentVehicle: StoredVehicle? {
        vehicles.first(where: { $0.vin == vin })
            ?? vehicles.first(where: { $0.isDefault })
            ?? vehicles.first
    }

    var carName: String { currentVehicle?.displayName ?? "" }
    var plate: String { currentVehicle?.licensenum ?? "" }
    var modelLine: String? { currentVehicle?.modelLine }
    var vehicleId: String { currentVehicle?.vehicleId ?? "" }
    var autMethod: String { currentVehicle?.autMethod ?? "" }
    var powerType: Int? { currentVehicle?.powerType }

    /// 能力集（nil = 无表，fail-closed）
    var capabilitySet: Set<String>? {
        capabilities.map { Set($0) }
    }

    /// 权限条目 id 原始集（nil = 无表，fail-closed）
    var permissionIdSet: Set<String>? {
        permissionIds.map { Set($0) }
    }

    /// 会话是否已过期（他的 SessionCache 口径）：已知任一到期
    /// 时刻已过即视为需要续期；到期时刻全未知时不臆断
    var needsRenewal: Bool {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if sdkTokenExpire > 0, now >= sdkTokenExpire { return true }
        if accessTokenExpire > 0, now >= accessTokenExpire { return true }
        return false
    }
}

/// 旧会话 JSON 的解码形状（v188 及以前的 Session，仅迁移用）
private struct OldSessionDTO: Codable {
    var phone: String = ""
    var accessToken: String = ""
    var refreshToken: String = ""
    var sdkToken: String = ""
    var sdkExpire: String = ""
    var asdId: String = ""
    var dtspId: String = ""
    var vin: String = ""
    var carName: String = ""
    var plate: String = ""
    var modelLine: String? = nil
    var platform: Int = 1
    var iccid: String = ""
    var sn: String = ""
    var vehicleId: String = ""
    var autMethod: String = ""
    var capabilities: [String]? = nil
    var permissionEntries: Int? = nil
}

/// 会话存储（v189，hajirui SessionStore/SessionCache 口径）：
/// Keychain 条目沿用旧 account（chery.session.v1）——首启
/// load() 时若读到旧形状 JSON，按蓝图 §5 就地迁移成新形态
/// 并回写，用户无感（token 全套平移、能力集原样带过来，
/// 不触发重新登录、不重拉权限表）
enum PCSessionStore {
    static let account = "chery.session.v1"

    static func load() -> StoredCredentials? {
        guard let data = PCKeychain.load(account: account) else { return nil }
        if let creds = try? JSONDecoder().decode(StoredCredentials.self, from: data),
           !creds.sdkToken.isEmpty {
            return creds
        }
        // 旧形状迁移（蓝图 §5）
        guard let old = try? JSONDecoder().decode(OldSessionDTO.self, from: data),
              !old.sdkToken.isEmpty else { return nil }
        let migrated = migrate(old)
        save(migrated)
        return migrated
    }

    static func save(_ creds: StoredCredentials) {
        if let data = try? JSONEncoder().encode(creds) {
            PCKeychain.save(data, account: account)
        }
    }

    static func clear() {
        PCKeychain.delete(account: account)
    }

    /// 旧会话 → 新凭据（蓝图 §5 迁移表）：车辆简表由旧会话的
    /// 扁平车辆字段拼一条；sdkExpire 字符串尽力解析为毫秒
    /// epoch（解析不出置 0 = 未知，靠后续 999/报错回登录，
    /// 不臆断到期）
    fileprivate static func migrate(_ old: OldSessionDTO) -> StoredCredentials {
        var vehicle = StoredVehicle()
        vehicle.vin = old.vin
        vehicle.sn = old.sn
        vehicle.iccid = old.iccid
        vehicle.standardName = old.carName
        vehicle.isDefault = true
        vehicle.vehicleId = old.vehicleId
        vehicle.licensenum = old.plate
        vehicle.platform = old.platform
        vehicle.autMethod = old.autMethod
        vehicle.modelLine = old.modelLine

        var creds = StoredCredentials()
        creds.phone = old.phone
        creds.refreshToken = old.refreshToken
        creds.accessToken = old.accessToken
        creds.sdkToken = old.sdkToken
        creds.sdkTokenExpire = parseEpochMs(old.sdkExpire)
        creds.userId = old.asdId
        creds.dtspUserId = old.dtspId
        creds.vin = old.vin
        creds.platform = old.platform
        creds.vehicles = old.vin.isEmpty ? [] : [vehicle]
        creds.vehiclesFetchedAt = 0
        creds.capabilities = old.capabilities
        creds.permissionEntries = old.permissionEntries
        return creds
    }

    /// epoch 字符串解析：纯数字按量级判秒/毫秒；日期串按
    /// 常见格式试；都失败返回 0
    static func parseEpochMs(_ s: String) -> Int64 {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return 0 }
        if let v = Int64(t) {
            if v > 1_000_000_000_000 { return v }
            if v > 1_000_000_000 { return v * 1000 }
            return 0
        }
        if let d = Double(t) {
            if d > 1_000_000_000_000 { return Int64(d) }
            if d > 1_000_000_000 { return Int64(d * 1000) }
            return 0
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
            f.dateFormat = fmt
            if let date = f.date(from: t) {
                return Int64(date.timeIntervalSince1970 * 1000)
            }
        }
        return 0
    }
}
