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

    /// 「有没有钥匙」要比一句"还没领到"具体得多——每一种缺失都能指向下一步动作。
    enum MaterialStatus {
        case ready(payloadBytes: Int, rootKeyBytes: Int, unverified: Bool = false)
        case noRecord                       // 本机压根没有 dkprobe.keyrecord.v1
        case otherVIN(found: String)        // 记录在，但属于别的车
        case brokenRecord(String)           // vckInfo/df 缺失或长度不合规
        case unwrapFailed(String)           // encKey 解不开 / 候选没过 CMAC

        var isReady: Bool { if case .ready = self { return true }; return false }

        var text: String {
            switch self {
            case .ready(let p, let k, let loose):
                return "钥匙就绪（载荷 \(p)B · rootKey \(k)B）" + (loose ? " · 未经 CMAC 校验（车端会话会再验一次）" : "")
            case .noRecord: return "本机还没有领到钥匙记录（先去「领证探针」走一遍领证）"
            case .otherVIN(let v): return "钥匙记录属于另一台车（VIN \(v)），换车后需重新领"
            case .brokenRecord(let why): return "钥匙记录不完整：\(why)"
            case .unwrapFailed(let why): return "钥匙解不开：\(why)"
            }
        }
    }

    /// 只读检查，不发网络、不改任何东西；UI 可以直接显示 text 告诉用户下一步。
    static func status(for config: BleKeyConfig, unwrap: ((DkProbe.KeyRecord) -> Data?)?) -> MaterialStatus {
        // 0) 手动导入的材料优先（云端绑死时这是唯一能走的路）
        if let imported = BleKeyMaterialStore.load(vin: config.vin) {
            return .ready(payloadBytes: imported.payload.count, rootKeyBytes: imported.rootKey.count)
        }
        guard let record = DkProbe.storedRecord else { return .noRecord }
        guard record.vin.uppercased() == config.vin.uppercased() else { return .otherVIN(found: record.vin) }
        guard !record.vckInfo.isEmpty, !record.df.isEmpty else {
            return .brokenRecord("vckInfo 或 df 为空（这条记录可能只跑了版本协商）")
        }
        guard let vckInfo = BleKeyCore.bytes(record.vckInfo), let df = BleKeyCore.bytes(record.df) else {
            return .brokenRecord("vckInfo / df 不是合法 hex")
        }
        guard vckInfo.count == 147 else {
            return .brokenRecord("vckInfo 应为 147B，实际 \(vckInfo.count)B")
        }
        guard df.count + vckInfo.count <= 508 else {
            return .brokenRecord("df+\(vckInfo.count)B 超过 508B 上限")
        }
        guard let unwrap else { return .unwrapFailed("没有注入解包入口") }
        guard let rootKey = unwrap(record) else {
            // 让 DkProbe 自己说清楚卡在哪：填充失败 / 候选过不了 CMAC / 尾长不对
            let why = DkProbe.diagnoseMaterial(for: record).reason
            return .unwrapFailed(why)
        }
        guard rootKey.count == 16 || rootKey.count == 32 else {
            return .unwrapFailed("rootKey 长度 \(rootKey.count)B，应为 16 或 32")
        }
        // 记录没有 CMAC 尾时，密钥是"解出来但未经校验"的，文案要如实说明
        let unverified = DkProbe.diagnoseMaterial(for: record).reason.contains("未经校验")
        return .ready(payloadBytes: df.count + vckInfo.count, rootKeyBytes: rootKey.count,
                      unverified: unverified)
    }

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
        // 0) 手动导入优先：不依赖 DkProbe 记录，也不依赖云端
        if let imported = BleKeyMaterialStore.load(vin: config.vin) {
            return BleKeySession.Material(rootKey: imported.rootKey, payload: imported.payload)
        }
        guard let record = DkProbe.storedRecord, record.vin.uppercased() == config.vin.uppercased() else {
            return nil
        }
        guard !record.vckInfo.isEmpty, !record.df.isEmpty else { return nil }
        guard let vckInfo = BleKeyCore.bytes(record.vckInfo),
              let df = BleKeyCore.bytes(record.df) else { return nil }
        // 车端约束：info 恒 147B，payload = df ‖ vckInfo，合计 ≤ 508B
        guard vckInfo.count == 147, df.count + vckInfo.count <= 508 else { return nil }

        let diagnosis = DkProbe.diagnoseMaterial(for: record)
        let rootKey = diagnosis.key ?? rootKeyProvider(record) ?? {
            // 兜底：先看 Keychain 里有没有已经解好的 rootKey（你自己另存的）
            Keychain.load(account: "blekey.rootkey.\(record.vin)").map { Data($0) }
        }()
        guard let rootKey, rootKey.count == 16 || rootKey.count == 32 else { return nil }

        // 主密钥是启发式派生的，未必对；把其他候选一起带下去，
        // 由认证挑战（32B 密文解出 24B）来做最终裁决。
        let candidates = diagnosis.plaintext.map { DkProbe.candidateKeys(from: $0) } ?? []
        return BleKeySession.Material(rootKey: rootKey, payload: df + vckInfo, candidates: candidates)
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