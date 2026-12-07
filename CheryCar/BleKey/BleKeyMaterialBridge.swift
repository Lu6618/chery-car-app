import Foundation

/// 把「已领到的钥匙记录」接成蓝牙钥匙能吃的材料。
///
/// 现状（重要）：
/// - **能**从 Keychain 读到 `DkProbe.KeyRecord`（`dkprobe.keyrecord.v1`），字段是
///   vckInfo / encKey / df 三段 hex；
/// - **不能**在这里解 encKey —— 它要用落盘身份的 RSA 私钥做 OAEP 解包，
///   那套代码在 `DkProbe.swift` 的私有方法里（`runUnwrap` / `unwrapKeyCandidates`）。
///   所以这里把解包做成一个注入点，由 App 侧把结果喂进来，谁有私钥谁解开。
///
/// 这样设计是有意的：材料解密只在一处，别为了蓝牙再抄一份 RSA 逻辑。
struct BleKeyMaterialBridge: BleKeyMaterialProvider {

    /// 由 App 注入：拿到一条钥匙记录，返回 rootKey（16 或 32 字节）。
    /// 推荐在 DkProbe 里加一行转发，复用已有的解包与候选筛选：
    ///
    /// ```swift
    /// // 加在 enum DkProbe 内部（runUnwrap 旁边，能访问私有方法）
    /// static func materialRootKey(for record: KeyRecord) -> Data? {
    ///     guard let id = loadIdentity() else { return nil }     // 用你现有的身份加载入口
    ///     let result = runUnwrap(record: record, identity: id)
    ///     return result.candidates.first?.key                 // 取你离线脚本验证过的那一条
    /// }
    /// ```
    var rootKeyProvider: (DkProbe.KeyRecord) -> Data?

    init(rootKeyProvider: @escaping (DkProbe.KeyRecord) -> Data?) {
        self.rootKeyProvider = rootKeyProvider
    }

    func material(for config: BleKeyConfig) -> BleKeySession.Material? {
        guard let record = DkProbe.storedRecord, record.vin.uppercased() == config.vin.uppercased() else {
            return nil
        }
        guard !record.vckInfo.isEmpty, !record.df.isEmpty else { return nil }
        guard let vckInfo = BleKeyCore.bytes(record.vckInfo),
              let df = BleKeyCore.bytes(record.df) else { return nil }
        // 车端约束：info 恒 147B，payload = df ‖ vckInfo，合计 ≤ 508B
        guard vckInfo.count == 147, df.count + vckInfo.count <= 508 else { return nil }

        let rootKey = rootKeyProvider(record) ?? {
            // 兜底：先看 Keychain 里有没有已经解好的 rootKey（你自己另存的）
            Keychain.load(account: "blekey.rootkey.\(record.vin)").map { Data($0) }
        }()
        guard let rootKey, rootKey.count == 16 || rootKey.count == 32 else { return nil }

        return BleKeySession.Material(rootKey: rootKey, payload: df + vckInfo)
    }

    /// 给出这台车的配置草稿（不含任何密钥），方便设置页一键填充。
    /// 后缀是不是真的，还得用实车广播名核一遍——这里只填已知项。
    static func draftConfig(for record: DkProbe.KeyRecord, bleSuffix: String, pairCodeType: Int = 2) -> BleKeyConfig {
        var c = BleKeyConfig()
        c.vin = record.vin.uppercased()
        c.blePrefix = "CHR"
        c.bleSuffix = bleSuffix.uppercased()
        c.rawBLEIdentifier = ""
        c.pairCodeType = pairCodeType
        if let expiry = record.vckExpiry {
            // 本机配置的有效期不该超过钥匙本身
            c.exp = expiry.timeIntervalSince1970
        }
        return c
    }
}

extension BleKeyConfig {
    /// 从钥匙记录 + 实车广播名生成一份能直接用的配置：
    /// 原始 ID 必须来自车辆接口，不在本地猜。
    static func from(record: DkProbe.KeyRecord,
                     rawIdentifier: String,
                     advertisedSuffix: String,
                     pairCodeType: Int = 2,
                     bleNameType: Int? = 2) -> BleKeyConfig {
        var c = BleKeyConfig()
        c.vin = record.vin.uppercased()
        c.blePrefix = "CHR"
        c.bleSuffix = advertisedSuffix.uppercased()
        c.rawBLEIdentifier = rawIdentifier.uppercased()
        c.pairCodeType = pairCodeType
        c.exp = record.vckExpiry?.timeIntervalSince1970 ?? (Date().timeIntervalSince1970 + 86_400)
        _ = bleNameType
        return c
    }
}