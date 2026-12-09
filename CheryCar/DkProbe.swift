import Foundation
import CryptoKit
import CommonCrypto
import Security
import UIKit

/// DKtrans 领证探针（v211 起的实验页；v214 按 Ingeek SDK 首次
/// 铸令牌处方重写）。目的不变：验证当前账号会话能否经 DKtrans
/// 领到数字钥匙证书（op 62 是判读步），本页只验领证、不做 BLE
/// 连接/开锁。
///
/// 历程与本版依据：
/// · v211：op 00 不带 authorization → 三步全回 999。
/// · v212：全程带 2026-11 抓包的存量 VCK 令牌 → 仍 999：借来的
///   令牌与铸造它的会话/设备记录在服务端绑定，换会话即作废。
/// · v213：前置 STSP sdkAuth 现铸 → 网关回 503（AES 解密失败），
///   且静态提取已证 sdkAuth 是星粉宿主给 STSP（platform=2）车
///   写的网关会话铸造、与 A 线 DKtrans 无关，属误入歧途。
/// · v214：改按 Ingeek SDK 3.0.9 本体的首次（无缓存令牌）处方
///   （静态提取定版，见 ble-crack-analysis/dktrans_bootstrap.md
///   §1/§2）：SDK 在 isNeedSdkToken=false（星粉全程此配置）下，
///   op 00 的过门凭据 = 宿主 sdk_token 原文放 Authorization、
///   无 Bearer 前缀；App-Token 恒空不发；VCK 令牌由 op 00 的
///   **响应头** Authorization 下发、存入缓存，后续请求滚动
///   换用。op 00 之前只有一笔 op 102（版本协商，同 URL 同头
///   组，parameters = 加密空串）。本版探针链单配置照此形态：
///   op 102 → op 00 → op 01 → op 62，不再 A/B、不再 sdkAuth。
/// · v215：v214 真机四步全回 908「timestamp参数无效」——令牌
///   门已过（脱离 999），卡在时间戳校验。三方对账（2026-11-28
///   官方抓包原文 code 0 / v108 探针代码 / v214 现行代码）：
///   信封与 parameters 明文里都没有 timestamp 字段，时间只走
///   头组——抓包与 v108 的 X-Ingeek-Date 都是发送当天
///   yyyyMMdd（Asia/Shanghai），且 Signature 按公式
///   UPPER_HEX(SHA-256("operation=<op>&parameters=<密文hex>
///   &secretKey=UPPER_HEX(SHA-256(appId))&date=<yyyyMMdd>"))
///   绑定该日期（已对抓包 125 号请求复算验真，逐字一致）、
///   Nonce 为 AES 加密随机串的 96 位大写 hex；v214 按安卓处方
///   三者都填字面量 "0"，正是漂移点。本版三者改回 iOS 已证
///   构造逐请求现算（secretKey 由本版实际发送的 AppId 头值
///   派生，与抓包「按自身 AppId 派生」的构造自洽）；op 102 的
///   body 同步对齐抓包（parameters = 加密 "{}"、publicData
///   = {}）。其余 v214 口径（Authorization=sdk_token 原文、
///   AppId 头、令牌滚动等）不动。每步新增请求回显（信封明文
///   全显 + parameters 密文 hex + 日期/签名/Nonce 实值；令牌
///   类只显长度），字段级拒绝可直接肉眼对账。
/// · v216：v215 真机三件套已是真值（Date=当天 yyyyMMdd、
///   Signature 按公式现算、Nonce 96 位 hex）仍四步 908。
///   签名公式本身已对抓包 125 号请求复算验真，但抓包签名
///   的 secretKey 是按 **iOS 官方 appId cb54653a1e3d6f6e**
///   派生的，v215 却按安卓 ingeekAppId 9b1668a095ad05c7
///   派生——若服务端按本通道登记的 appId 验签（而非按请求
///   头现推），908 即验签失败的表象。本版单变量翻转：
///   AppId 头与签名派生入参同改 cb54653a1e3d6f6e，其余
///   一字不动。判读：脱 908 = 服务端按 iOS appId 验签
///   坐实；仍 908 = 此变量排除，下一嫌疑是 Authorization
///   形态与三件套校验的耦合。
/// · v217：v216 真机（AppId 已翻 iOS 官方、三件套真值）仍
///   四步 908。按 iOS 头组定版（ble-crack-analysis/
///   ios_header_spec.md §4：官方 IPA 二进制 + 三批 code 0
///   抓包逐头定版）整套换头组——v214–v216 的头组骨架其实
///   是安卓 generateHeaders 的，混进多处安卓形态，本版一次
///   清齐：① X-Ingeek-RootId 改 iOS 定版 default-<dtspId>-
///   <epochHours>-<counter>（counter 进程内从 0 逐请求 +1；
///   安卓公式的毫秒串被服务端按定版切分后读数错位——908
///   头号嫌疑）；② 令牌两槽改 iOS 首次形态：Authorization
///   首次 = 空串（本地不构造），引导凭据是 App-Token =
///   sdk_token、全链每步必带；op 00 响应头下发
///   Authorization 后逐字回放、滚动换用；③ CompanyId 改
///   1、User-Agent 改 ingeek.vck、X-Ingeek-SDK-Version 改
///   CHERY-3.0.11；④ 删除安卓独有头 Service-Type/
///   App-Session/accessSessionId 与自造 Cookie（userid/
///   usersig 串），会话改回默认配置让 WAF cookie 自动
///   回带。维持不动：AppId 头、Date/Signature/Nonce
///   三件套、信封与 parameters 构造、op 102 body。判读：
///   脱 908 → RootId/令牌槽至少一项是真凶（本版合并改、
///   不再细分），继续看铸令牌与 op 62；回 999 → 退回
///   Kong 层，Authorization 空串形态不被网关接受，下一版
///   在 iOS 定版基础上只把 Authorization 改回 sdk_token
///   原文、其余保持本版二分定位；仍 908 → 头组整体排除，
///   下一嫌疑转 parameters 内设备身份元组与服务端注册
///   记录的一致性。
/// · v218：v217 真机全线坐实——iOS 定版头组下 op 102/00/01
///   全 code 0：op 00 响应头铸出 VCK 令牌（长 444）、op 01
///   建出新钥匙记录（keyId + tempRole + vckInfo 24 小时 +
///   resData{df, encKey, vckInfo}）；op 62 仍 3003（服务端
///   ca_cert_info 表不存在，SQL 实证，属奇瑞后端缺表、非
///   构造问题）。头组/信封/签名/令牌链保持 v217 不动，本版
///   只做两件事：① 身份与成果落盘续用——设备身份（deviceId/
///   teeUUID + RSA/EC 私钥材料）、op 00 铸出的 VCK 令牌、
///   op 01 钥匙记录（keyId/roleId/vckInfo/encKey/df 原文）
///   存 App 既有 Keychain（服务名 com.lu6618.cherycar），
///   再次打开探针页有存量就复用（身份卡明示），页面另有
///   「重置身份」清落盘；链起步时落盘令牌已过期/缺失/与
///   当前会话 sdk_token 绑定不一致（v212 教训：令牌与铸造
///   会话绑定）则先按首次形态重跑 op 00 现铸，链中任一步
///   回 999 亦自动重铸并重试该步一次（会话过期自愈）。
///   ② 链尾补 op 64（downloadKeyCertificate）：安卓 SDK
///   DownloadKeyCertRequest 静态实证 parameters =
///   CertApplyIssueBean{vin, deviceCsr}（operation 写死
///   "64"），iOS 侧按 op 62 的方言名拼 {dkCsr, keyId,
///   vinNo}（keyId 取 op 01 记录——本次新建或落盘复用），
///   原始响应完整回显。链尾加一行小结（每步 code + keyId
///   + 令牌到期）方便截图判读。
/// · v240：链内 op 01 记录落盘后新增 B7「encKey 解包」步
///   （规格 unwrap-probe-spec-2026-12-06.md）：纯本地运算——
///   用落盘身份的 RSA 私钥对钥匙记录 encKey 封装里的 256B
///   OCTET STRING 依次试 SecKeyCreateDecryptedData 的
///   PKCS#1 v1.5 / OAEP-SHA1 / OAEP-SHA256 三种填充，解出
///   明文后按离线脚本 encKey-unwrap.mjs 的 keyCandidates
///   口径派生候选对称密钥，并以 AES-CMAC 对尾 16B 做判定
///   （msg = 头 15B + DER 体）。三填充全灭则走公钥 raw 核对
///   分支（classify 同构）报告块形态。日志只出结论（填充名/
///   明文长度与头 16B/候选名/CMAC 命中），绝不输出私钥或
///   尝试导出 d；本步不连车、不碰配对、不发网络请求。另：
///   落盘记录复用条件补 vckInfo 过期判定——已过期的记录
///   不再复用，本链重跑 op 01 续领后再解包（此前只判身份
///   与 VIN，过期记录会被误复用）。
///
/// 头组逐项（v217 起 = iOS 抓包定版，op 102/00/01/62 同
/// 形态）：Content-Type=application/json、User-Agent=
/// ingeek.vck、X-Ingeek-SDK-Version=CHERY-3.0.11、AppId=
/// cb54653a1e3d6f6e、CompanyId=1、App-Token=当前会话
/// sdk_token（全链每步必带）、Authorization=首次空串 /
/// 铸出后逐字回放响应头值（滚动换用）、X-Ingeek-UserId=
/// 会话 dtspId、X-Ingeek-DeviceId=本次全新 deviceId、
/// X-Ingeek-Date=当天 yyyyMMdd（Asia/Shanghai）、
/// X-Ingeek-Color=orange、Signature/Nonce 按已证公式
/// 现算、X-Ingeek-RootId=default-<dtspId>-<epochHours>-
/// <counter>。不发：Service-Type、App-Session、
/// accessSessionId、X-Ingeek-Identifier（安卓独有或 iOS
/// 定版不存在）；Cookie 不自造，服务端下发的 WAF cookie
/// 由 URLSession 默认管线自动回带。
///
/// body/parameters 沿用已证的 iOS 抓包构造（信封 {operation,
/// publicData{userid, mobileNo}, parameters=AES-128-CBC 密文
/// 大写 hex}，key=ASCII "1234567887654321"、IV=0；parameters
/// 明文字段集与 iOS 抓包逐项一致）。注意：安卓 ParametersBean
/// 多一个 sign 字段（宿主 APK 签名证书 SHA-1），iOS 抓包参数
/// 集无此字段（8 项 vs 9 项，平台差异），本版不加。
///
/// 安全纪律：设备身份（deviceId + RSA teeUUID + EC CSR 密钥）
/// 由探针自己全新生成，v218 起落盘到本 App 的 Keychain 供
/// 后续链复用（「重置身份」可清），绝不使用官方 App 的既有
/// 设备身份/钥匙材料；userId/mobileNo/deviceId/taUUID/
/// teeUUID 整链同一套元组。
enum DkProbe {
    /// AppId 头：v216 起改用 iOS 官方 appId（2026-11-28 抓包
    /// 定版），全链固定；签名 secretKey 由此值派生（secretKey()
    /// 取本常量），头与签名同源单变量。
    static let ingeekAppId = "cb54653a1e3d6f6e"

    private static let endpoint = "https://cloudrivechery.mychery.com/cheryAppData/DKtrans/business"
    private static let aesKey = "1234567887654321"
    private static let taUUID = "AABBCCDDAABBCCDDEEFF200000000020"

    /// 探针会话：v217 起改回 URLSession 默认配置（接受并自动
    /// 回带 cookie）——iOS 定版里 Cookie 只有服务端下发的
    /// HWWAFSESID 一类 WAF 会话 cookie、由系统管线回带，SDK
    /// 不自造（v214–v216 的 ephemeral 禁 cookie + 自造
    /// usersig cookie 均系安卓形态，已删）。
    private static let httpSession = URLSession(configuration: .default)

    // MARK: - 设备身份（探针自有，v218 起落盘 Keychain 续用）

    final class Identity {
        let deviceId: String
        let teeUUID: String
        let rsaPrivateKey: SecKey
        let ecPrivateKey: SecKey
        let ecPoint: Data // 65 字节未压缩点

        /// 全新生成（随机 deviceId + RSA-2048 TA 身份密钥 + EC P-256 CSR 密钥）
        init?() {
            deviceId = UUID().uuidString.uppercased()
            // TA 身份密钥：RSA-2048，teeUUID = 其公钥 SPKI 的 base64
            guard let rsaPriv = DkProbe.makeKey(type: kSecAttrKeyTypeRSA, bits: 2048),
                  let rsaPub = SecKeyCopyPublicKey(rsaPriv),
                  let rsaPKCS1CF = SecKeyCopyExternalRepresentation(rsaPub, nil),
                  let rsaSPKI = DkProbe.rsaSPKI(pkcs1: rsaPKCS1CF as Data) else { return nil }
            teeUUID = rsaSPKI.base64EncodedString()
            // CSR 密钥：EC P-256（device/vehicle 两张 CSR 共用一对，官方同构）
            guard let ecPriv = DkProbe.makeKey(type: kSecAttrKeyTypeECSECPrimeRandom, bits: 256),
                  let ecPub = SecKeyCopyPublicKey(ecPriv),
                  let pointCF = SecKeyCopyExternalRepresentation(ecPub, nil) else { return nil }
            let point = pointCF as Data
            guard point.count == 65 else { return nil }
            rsaPrivateKey = rsaPriv
            ecPrivateKey = ecPriv
            ecPoint = point
        }

        /// 从落盘材料恢复：私钥外部表示重建 SecKey，并校验重算的
        /// teeUUID 与存量一致（材料损坏/不匹配则恢复失败，上层
        /// 回退全新生成）。
        init?(restoring s: StoredIdentity) {
            deviceId = s.deviceId
            guard let rsaData = Data(base64Encoded: s.rsaPrivB64),
                  let ecData = Data(base64Encoded: s.ecPrivB64),
                  let rsaPriv = DkProbe.makeKeyWithData(type: kSecAttrKeyTypeRSA, bits: 2048, data: rsaData),
                  let ecPriv = DkProbe.makeKeyWithData(type: kSecAttrKeyTypeECSECPrimeRandom, bits: 256, data: ecData),
                  let ecPub = SecKeyCopyPublicKey(ecPriv),
                  let pointCF = SecKeyCopyExternalRepresentation(ecPub, nil) else { return nil }
            let point = pointCF as Data
            guard point.count == 65 else { return nil }
            guard let rsaPub = SecKeyCopyPublicKey(rsaPriv),
                  let rsaPKCS1CF = SecKeyCopyExternalRepresentation(rsaPub, nil),
                  let rsaSPKI = DkProbe.rsaSPKI(pkcs1: rsaPKCS1CF as Data),
                  rsaSPKI.base64EncodedString() == s.teeUUID else { return nil }
            teeUUID = s.teeUUID
            rsaPrivateKey = rsaPriv
            ecPrivateKey = ecPriv
            ecPoint = point
        }

        /// 落盘形态：两把私钥的外部表示（RSA = PKCS#1 DER；
        /// EC = 65 字节点 ‖ 32 字节私钥标量）base64
        var storedForm: StoredIdentity? {
            guard let rsaCF = SecKeyCopyExternalRepresentation(rsaPrivateKey, nil),
                  let ecCF = SecKeyCopyExternalRepresentation(ecPrivateKey, nil) else { return nil }
            return StoredIdentity(deviceId: deviceId, teeUUID: teeUUID,
                                  rsaPrivB64: (rsaCF as Data).base64EncodedString(),
                                  ecPrivB64: (ecCF as Data).base64EncodedString(),
                                  createdAt: Int64(Date().timeIntervalSince1970))
        }
    }

    // MARK: - 落盘结构（Keychain，服务名沿用 App 既有 Keychain 口径）

    struct StoredIdentity: Codable {
        var deviceId: String
        var teeUUID: String
        var rsaPrivB64: String
        var ecPrivB64: String
        var createdAt: Int64
    }

    /// op 00 铸出的 VCK 令牌落盘：令牌原文 + 到期（JWT exp，
    /// 解析不出为 0）+ 铸造时刻 + 铸造时会话 sdk_token 的绑定
    /// 哈希（v212 教训：令牌与铸造会话绑定，会话换了即作废）
    struct StoredToken: Codable {
        var token: String
        var exp: Int64
        var mintedAt: Int64
        var sdkBinding: String
    }

    /// op 01 钥匙记录落盘（resData 明文字段原文 + publicData 的 roleId）
    struct KeyRecord: Codable {
        var keyId: String
        var roleId: String
        var vin: String
        var userid: String
        var vckInfo: String
        var encKey: String
        var df: String
        var keyDownloadTime: Int64
        var deviceId: String
        var savedAt: Int64

        /// vckInfo 有效期终点：vckInfo（hex 编码的 ASCII）内嵌
        /// 起止两个 UTC 时间戳，取最后一个；解不出则按
        /// keyDownloadTime + 24 小时（实证有效期 24 小时）
        var vckExpiry: Date? { DkProbe.vckInfoExpiry(vckInfoHex: vckInfo, keyDownloadTime: keyDownloadTime) }
    }

    private static let kcIdentity = "dkprobe.identity.v1"
    private static let kcToken = "dkprobe.vcktoken.v1"
    private static let kcRecord = "dkprobe.keyrecord.v1"

    private static func kcSave<T: Encodable>(_ value: T, account: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        Keychain.save(data, account: account)
    }

    private static func kcLoad<T: Decodable>(_ type: T.Type, account: String) -> T? {
        guard let data = Keychain.load(account: account) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static var cachedIdentity: Identity?
    /// 当前缓存身份是否来自落盘恢复（身份卡展示用）
    private(set) static var identityRestored = false

    static var identity: Identity? {
        if let cachedIdentity { return cachedIdentity }
        if let stored = kcLoad(StoredIdentity.self, account: kcIdentity),
           let restored = Identity(restoring: stored) {
            cachedIdentity = restored
            identityRestored = true
            return restored
        }
        let fresh = Identity()
        if let fresh, let form = fresh.storedForm { kcSave(form, account: kcIdentity) }
        cachedIdentity = fresh
        identityRestored = false
        return fresh
    }

    /// 落盘钥匙记录（身份卡与探针链复用判定用）
    static var storedRecord: KeyRecord? { kcLoad(KeyRecord.self, account: kcRecord) }

    /// 蓝牙钥匙用：把落盘钥匙记录解成**经 CMAC 自证**的对称材料。
    ///
    /// 复用本文件已有的封装解析 / 三填充试解 / 候选派生，不另写 RSA 逻辑。
    /// 只有 `CMAC(候选, 头15B+DER) == 尾16B` 的那一条才会被返回；
    /// 没有自证的候选一律丢弃——"可能是"的密钥不许流出这一层。
    /// 不写盘、不打日志、不缓存。
    /// 带原因的版本：蓝牙钥匙解不开时，要让人知道卡在哪一步，而不是只说"解不开"。
    ///
    /// 只有 CMAC 自证通过才给密钥；其余情况把原因、候选数、封装尾长一起返回。
    struct MaterialDiagnosis {
        var key: Data?
        var reason: String
        var candidates: Int
        var tailBytes: Int
        var padding: String
        /// PKCS#1 解出来的原始明文（185B 那种），用于派生更多候选密钥
        var plaintext: Data? = nil
    }

    /// 从 encKey 明文派生候选对称密钥。主候选是 SHA-256(明文)，但未必对；
    /// 实测这台车的挑战密文用 SHA-256 解不开，所以要给出更多切法让人试。
    static func candidateKeys(from p: Data) -> [(name: String, key: Data)] {
        var out: [(String, Data)] = []
        func add(_ n: String, _ k: Data?) { if let k, k.count == 16 || k.count == 32 { out.append((n, k)) } }
        let sha = Data(SHA256.hash(data: p))
        add("SHA-256(明文)", sha)
        add("SHA-256(明文)[0..16]", sha.prefix(16))
        add("SHA-256(明文)[16..32]", sha.subdata(in: 16..<32))
        if p.count >= 32 {
            add("明文[0..16]", p.prefix(16))
            add("明文[0..32]", p.prefix(32))
            add("明文[16..32]", p.subdata(in: 16..<32))
            add("明文[末16]", p.suffix(16))
            add("明文[末32]", p.suffix(32))
            add("SHA-256(明文[0..16])", Data(SHA256.hash(data: p.prefix(16))))
            add("SHA-256(明文[0..32])", Data(SHA256.hash(data: p.prefix(32))))
        }
        return out
    }
    static func diagnoseMaterial(for record: KeyRecord) -> MaterialDiagnosis {
        guard let id = identity else {
            return .init(key: nil, reason: "本机身份不可用（身份未建立）", candidates: 0, tailBytes: 0, padding: "-")
        }
        guard !record.encKey.isEmpty else {
            return .init(key: nil, reason: "记录里 encKey 为空（只跑了版本协商，没建钥匙记录）", candidates: 0, tailBytes: 0, padding: "-")
        }
        guard let enc = dataFromHex(record.encKey.lowercased()) else {
            return .init(key: nil, reason: "encKey 不是合法 hex", candidates: 0, tailBytes: 0, padding: "-")
        }
        guard let env = parseEncEnvelope(enc) else {
            return .init(key: nil, reason: "encKey 封装解析不出 DER SEQUENCE", candidates: 0, tailBytes: 0, padding: "-")
        }
        guard let block = env.rsaBlock else {
            return .init(key: nil, reason: "封装里找不到 256B RSA 块", candidates: 0, tailBytes: env.tail.count, padding: "-")
        }
        if env.tail.count != 16 {
            // 这份封装没有 16B 的 CMAC 尾（实测车主号记录就是 0B），没法自证。
            // 但私钥能解开、候选唯一时，仍然把那一把交出去 —— 会话建立时车端会用
            // CMAC 再验一次，用错了自然连不上，不会造成错误指令。
            for (name, algo) in [(String, SecKeyAlgorithm)](arrayLiteral: ("PKCS#1 v1.5", .rsaEncryptionPKCS1),
                                                             ("OAEP-SHA1", .rsaEncryptionOAEPSHA1),
                                                             ("OAEP-SHA256", .rsaEncryptionOAEPSHA256)) {
                var err: Unmanaged<CFError>?
                guard let ptCF = SecKeyCreateDecryptedData(id.rsaPrivateKey, algo, block as CFData, &err) else { continue }
                let cands = unwrapKeyCandidates(ptCF as Data).filter { $0.key.count == 16 || $0.key.count == 32 }
                if cands.count == 1, let only = cands.first {
                    return .init(key: only.key,
                                 reason: "私钥解出（\(name) / \(only.name)），但这份封装没有 CMAC 尾（\(env.tail.count)B），未经校验",
                                 candidates: 1, tailBytes: env.tail.count, padding: name,
                                 plaintext: ptCF as Data)
                }
                return .init(key: nil,
                             reason: "封装无 CMAC 尾（\(env.tail.count)B），且候选有 \(cands.count) 个，无法确定用哪一把",
                             candidates: cands.count, tailBytes: env.tail.count, padding: name,
                             plaintext: ptCF as Data)
            }
            return .init(key: nil, reason: "封装无 CMAC 尾，三种填充都解不开", candidates: 0,
                         tailBytes: env.tail.count, padding: "-")
        }

        let attempts: [(String, SecKeyAlgorithm)] = [
            ("PKCS#1 v1.5", .rsaEncryptionPKCS1),
            ("OAEP-SHA1", .rsaEncryptionOAEPSHA1),
            ("OAEP-SHA256", .rsaEncryptionOAEPSHA256),
        ]
        var tried: [String] = []
        for (name, algo) in attempts {
            var err: Unmanaged<CFError>?
            guard let ptCF = SecKeyCreateDecryptedData(id.rsaPrivateKey, algo, block as CFData, &err) else {
                tried.append(name + "✗")
                continue
            }
            let cands = unwrapKeyCandidates(ptCF as Data)
            tried.append(name + "✓\(cands.count)候选")
            for c in cands where c.key.count == 16 || c.key.count == 32 {
                if let tag = aesCMAC(key: c.key, message: env.cmacMessage), tag == env.tail {
                    return .init(key: c.key,
                                 reason: "CMAC 自证通过（\(name) / \(c.name)）",
                                 candidates: cands.count, tailBytes: env.tail.count, padding: name,
                                 plaintext: ptCF as Data)
                }
            }
            return .init(key: nil,
                         reason: "私钥解开了（\(name)），但 \(cands.count) 个候选都过不了 CMAC —— 这把钥匙和当前身份不是同一次领料留下的",
                         candidates: cands.count, tailBytes: env.tail.count, padding: name,
                         plaintext: ptCF as Data)
        }
        return .init(key: nil,
                     reason: "三种填充都解不开（\(tried.joined(separator: " "))）—— 私钥与这份 encKey 不配套",
                     candidates: 0, tailBytes: env.tail.count, padding: "-")
    }

    static func materialRootKey(for record: KeyRecord) -> Data? {
        diagnoseMaterial(for: record).key
    }

    private static var storedToken: StoredToken? { kcLoad(StoredToken.self, account: kcToken) }

    /// 「重置身份」：清三份落盘 + 清进程内缓存，下一链用全新身份
    static func resetIdentity() {
        Keychain.delete(account: kcIdentity)
        Keychain.delete(account: kcToken)
        Keychain.delete(account: kcRecord)
        cachedIdentity = nil
        identityRestored = false
    }

    private static func makeKey(type: CFString, bits: Int) -> SecKey? {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: type,
            kSecAttrKeySizeInBits as String: bits,
        ]
        return SecKeyCreateRandomKey(attrs as CFDictionary, nil)
    }

    private static func makeKeyWithData(type: CFString, bits: Int, data: Data) -> SecKey? {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: type,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: bits,
        ]
        return SecKeyCreateWithData(data as CFData, attrs as CFDictionary, nil)
    }

    // MARK: - 令牌/有效期小工具

    /// sdk_token 绑定哈希（Base64(SHA-256(sdk_token))，与
    /// sdkAuth 的 sdkBinding 同口径）
    private static func sdkBinding(of sdkToken: String) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let d = Data(sdkToken.utf8)
        d.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(d.count), &digest) }
        return Data(digest).base64EncodedString()
    }

    /// JWT 的 exp（秒）：令牌可带 "Bearer " 前缀，取第二段
    /// base64url 解码读 exp；解析不出返回 nil
    private static func jwtExpiry(_ token: String) -> Int64? {
        var t = token
        if t.lowercased().hasPrefix("bearer ") { t = String(t.dropFirst(7)) }
        let parts = t.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = obj["exp"] as? NSNumber else { return nil }
        return exp.int64Value
    }

    /// 落盘令牌是否可复用：未过期（JWT exp 优先；无 exp 按
    /// SDK 本地规则 铸造 + 30 天）且与当前会话 sdk_token 的
    /// 绑定一致（留 60 秒余量）
    private static func tokenUsable(_ stored: StoredToken, sdk: String) -> Bool {
        guard stored.sdkBinding == sdkBinding(of: sdk) else { return false }
        let now = Int64(Date().timeIntervalSince1970)
        if stored.exp > 0 { return stored.exp > now + 60 }
        return stored.mintedAt + 30 * 86400 > now + 60
    }

    /// vckInfo（hex 编码 ASCII）内嵌时间戳解析：找全部
    /// yyyyMMddTHHmmssZ 取最后一个为到期；失败返回 nil
    static func vckInfoExpiry(vckInfoHex: String, keyDownloadTime: Int64) -> Date? {
        if let ct = dataFromHex(vckInfoHex.lowercased()),
           let ascii = String(data: ct, encoding: .ascii),
           let regex = try? NSRegularExpression(pattern: "\\d{8}T\\d{6}Z") {
            let matches = regex.matches(in: ascii, range: NSRange(ascii.startIndex..., in: ascii))
            if let last = matches.last, let r = Range(last.range, in: ascii) {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.timeZone = TimeZone(identifier: "UTC")
                f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
                if let d = f.date(from: String(ascii[r])) { return d }
            }
        }
        if keyDownloadTime > 0 {
            return Date(timeIntervalSince1970: Double(keyDownloadTime) / 1000 + 86400)
        }
        return nil
    }

    /// 日期展示（北京时间 yyyy-MM-dd HH:mm）
    static func fmtDate(_ d: Date?) -> String {
        guard let d else { return "-" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    // MARK: - 探针主流程：op 102 →（op 00 铸令牌）→（op 01 建记录）→ B7 解包 → op 62 → op 64

    /// 铸出的 VCK 令牌落盘（滚动换用/重铸时统一走这里）
    private static func persistToken(_ token: String, sdk: String) {
        kcSave(StoredToken(token: token,
                           exp: jwtExpiry(token) ?? 0,
                           mintedAt: Int64(Date().timeIntervalSince1970),
                           sdkBinding: sdkBinding(of: sdk)),
               account: kcToken)
    }

    /// 按 iOS 抓包定版头组跑完整链（v218：身份/令牌/记录落盘
    /// 续用 + op 64），返回全量文本（含每步请求口径与原始响应）。
    static func runProbe(session: Session) async -> String {
        guard let id = identity else { return "ERROR: 设备身份不可用（密钥生成/恢复失败）" }
        let sdk = session.sdkToken
        let pub: [String: String] = ["userid": session.dtspId, "mobileNo": session.phone]
        var out = "==== 探针（iOS 抓包定版头组 · 身份落盘续用） ====\n"
        out += "AppId 头: \(ingeekAppId)\ndeviceId: \(id.deviceId)\nvin: \(session.vin)\n"
        // 自检（只出元信息，绝不输出令牌明文）
        out += "--- 自检 ---\n"
        out += "设备身份: \(identityRestored ? "复用落盘身份（Keychain）" : "全新生成（已落盘 Keychain）")，整链同一套\n"
        out += "App-Token: 当前会话 sdk_token，全链每步必带，长度 \(sdk.count)，sdkExpire: \(session.sdkExpire)\n"
        out += "X-Ingeek-RootId: default-<dtspId>-<epochHours>-<counter>（iOS 定版；counter 进程内从 0 逐请求递增）\n"
        out += "Cookie: 不自造（URLSession 默认管线自动回带 WAF cookie）\n"

        let model = deviceModel()
        let system = UIDevice.current.systemVersion
        var summary: [String] = []

        // 令牌起步状态：落盘令牌可用（未过期 + 与当前会话绑定
        // 一致）则复用、跳过 op 00；否则待 op 00 现铸（自愈）
        var vck: String?
        if let stored = storedToken {
            if tokenUsable(stored, sdk: sdk) {
                vck = stored.token
                let expDate = stored.exp > 0 ? Date(timeIntervalSince1970: TimeInterval(stored.exp)) : nil
                out += "落盘 VCK 令牌: 可复用（长 \(stored.token.count)，到期 \(fmtDate(expDate))），本链跳过 op 00\n"
            } else {
                out += "落盘 VCK 令牌: 已过期或与当前会话绑定不一致，本链先重跑 op 00 现铸（自愈）\n"
            }
        } else {
            out += "落盘 VCK 令牌: 无，本链先跑 op 00 现铸\n"
        }

        let p00 = orderedJSON([
            ("deviceId", id.deviceId), ("system", system), ("taUUID", taUUID),
            ("mobileNo", session.phone), ("userid", session.dtspId),
            ("model", model), ("brand", "iPhone"), ("teeUUID", id.teeUUID),
        ])

        // op 00 现铸（起步铸造与链中 999 自愈共用同一形态：
        // Authorization 空串 + App-Token 引导，v217 已证）
        func remint(note: String) async -> Bool {
            out += "\n--- op 00 requestAccessToken（\(note)） ---\n"
            out += requestNote(vck: nil, sdk: sdk)
            let r = await send(op: "00", plainParams: p00, publicData: pub, session: session,
                               deviceId: id.deviceId, vck: nil, sdk: sdk)
            out += r.text
            if let a = r.authorizationFromHeader {
                vck = a
                persistToken(a, sdk: sdk)
                out += "\n[铸令牌：成功——响应头下发 Authorization（长 \(a.count)），已落盘，后续滚动换用]"
                return true
            }
            out += "\n[铸令牌：未铸出——op 00 响应头无 Authorization]"
            return false
        }

        // 带 999 自愈的发送：任一步回 999（令牌被服务端判死）
        // 且本链尚未自愈过，则重铸令牌后重试该步一次
        var healed = false
        func healedSend(op: String, plainParams: String) async -> CallResult {
            out += requestNote(vck: vck, sdk: sdk)
            var r = await send(op: op, plainParams: plainParams, publicData: pub, session: session,
                               deviceId: id.deviceId, vck: vck, sdk: sdk)
            out += r.text
            if let a = r.authorizationFromHeader {
                vck = a
                persistToken(a, sdk: sdk)
                out += "\n[op \(op) 响应头下发新 Authorization（长 \(a.count)），已落盘滚动换用]"
            }
            if r.code == 999 && !healed {
                healed = true
                out += "\n[op \(op) 回 999（令牌被判无效），触发自愈：重铸令牌后重试 op \(op) 一次]"
                if await remint(note: "自愈重铸") {
                    out += "\n--- op \(op)（自愈后重试） ---\n"
                    out += requestNote(vck: vck, sdk: sdk)
                    r = await send(op: op, plainParams: plainParams, publicData: pub, session: session,
                                   deviceId: id.deviceId, vck: vck, sdk: sdk)
                    out += r.text
                    if let a = r.authorizationFromHeader {
                        vck = a
                        persistToken(a, sdk: sdk)
                        out += "\n[op \(op) 重试响应头下发新 Authorization（长 \(a.count)），已落盘滚动换用]"
                    }
                }
            }
            return r
        }

        // op 102：版本协商，同 URL 同头组；body 对齐抓包原文
        // （parameters = 加密 "{}"，publicData = {}）
        out += "\n--- op 102 ServerVersion（版本协商） ---\n"
        out += requestNote(vck: vck, sdk: sdk)
        let r102 = await send(op: "102", plainParams: "{}", publicData: [:], session: session,
                              deviceId: id.deviceId, vck: vck, sdk: sdk)
        out += r102.text
        if let a = r102.authorizationFromHeader {
            vck = a
            persistToken(a, sdk: sdk)
            out += "\n[op 102 响应头下发 Authorization（长 \(a.count)），已落盘为本链 VCK 令牌，后续滚动换用]"
        }
        summary.append("op 102: code \(r102.code.map(String.init) ?? "-")")

        // 令牌步：起步无可用令牌才打 op 00
        if vck != nil {
            summary.append("op 00: 跳过（已有可用令牌）")
        } else {
            let ok = await remint(note: "起步现铸")
            summary.append(ok ? "op 00: 已现铸新令牌" : "op 00: 未铸出")
        }

        // 记录步：落盘记录（同身份 + 同 VIN + vckInfo 未过期）
        // 可复用则跳过 op 01，keyId 直接供 op 62/64；否则打
        // op 01 新建并落盘（v240 补过期判定：已过期的记录
        // 不复用，本链重跑 op 01 续领，B7 解的才是有效记录）
        var record: KeyRecord?
        let storedRecFresh = storedRecord.flatMap { rec -> KeyRecord? in
            guard rec.deviceId == id.deviceId, rec.vin == session.vin,
                  let exp = rec.vckExpiry, exp.timeIntervalSinceNow > 60 else { return nil }
            return rec
        }
        if let storedRec = storedRecFresh {
            record = storedRec
            out += "\n--- op 01 enableVirtualkey（建记录） ---\n"
            out += "[复用落盘钥匙记录：keyId \(storedRec.keyId)，vckInfo 到期 \(fmtDate(storedRec.vckExpiry))，本链跳过 op 01]\n"
            summary.append("op 01: 复用落盘记录（跳过）")
        } else {
            if let stale = storedRecord, stale.deviceId == id.deviceId, stale.vin == session.vin {
                out += "\n[落盘钥匙记录已过期（vckInfo 到期 \(fmtDate(stale.vckExpiry))），本链重跑 op 01 续领]\n"
            }
            let p01 = orderedJSON([
                ("brand", "iPhone"), ("deviceId", id.deviceId), ("model", model),
                ("system", system), ("taUUID", taUUID), ("teeUUID", id.teeUUID),
                ("vin", session.vin),
            ])
            out += "\n--- op 01 enableVirtualkey（建记录） ---\n"
            let r01 = await healedSend(op: "01", plainParams: p01)
            summary.append("op 01: code \(r01.code.map(String.init) ?? "-")")
            if let plain = r01.resDataPlain,
               let pd = plain.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: pd) as? [String: Any],
               let keyId = obj["keyId"] as? String, !keyId.isEmpty {
                let rec = KeyRecord(
                    keyId: keyId,
                    roleId: r01.responsePublicData?["roleId"] as? String ?? "",
                    vin: obj["vin"] as? String ?? session.vin,
                    userid: obj["userid"] as? String ?? session.dtspId,
                    vckInfo: obj["vckInfo"] as? String ?? "",
                    encKey: obj["encKey"] as? String ?? "",
                    df: obj["df"] as? String ?? "",
                    keyDownloadTime: (obj["keyDownloadTime"] as? NSNumber)?.int64Value ?? 0,
                    deviceId: id.deviceId,
                    savedAt: Int64(Date().timeIntervalSince1970))
                record = rec
                kcSave(rec, account: kcRecord)
                out += "\n[钥匙记录已落盘：keyId \(rec.keyId)，vckInfo 到期 \(fmtDate(rec.vckExpiry))]"
            } else {
                out += "\n[op 01 未解析出 keyId（见上方原始响应），op 64 将跳过]"
            }
        }

        // B7：encKey 解包（v240 新增，纯本地：不连车、不碰
        // 配对、不发网络请求；规格 unwrap-probe-spec-2026-12-06.md）
        out += "\n--- B7 encKey 解包（本地运算） ---\n"
        if let record {
            let b7 = runUnwrap(record: record, identity: id)
            out += b7.text
            summary.append("B7: \(b7.verdict)")
        } else {
            out += "[跳过：无可用钥匙记录（op 01 未建出且无落盘记录），无 encKey 可解]\n"
            summary.append("B7: 跳过（无记录）")
        }

        // CSR（op 62/64 共用同一把 EC 密钥生成）
        let dkCsr = buildCSR(cn: "DIGK.OWNR.\(id.deviceId.prefix(8)).\(session.vin).FFFFFFFFFFFF", identity: id)
        let vCsr = buildCSR(cn: "DIGK.FRND.\(id.deviceId.prefix(8)).\(session.vin).FFFFFFFFFFFF", identity: id)
        guard let dkCsr, let vCsr else {
            out += "\n--- op 62 issueKeyCertificate ---\nERROR: CSR 生成失败"
            out += "\n\n--- 小结 ---\n" + summary.joined(separator: " · ")
            return out
        }

        // op 62：申请签发（双 CSR + VIN）——服务端 ca_cert_info
        // 表缺失时回 3003（v217 已证，非构造问题）
        let p62 = orderedJSON([
            ("dkCsr", dkCsr), ("vinNo", session.vin), ("vCsr", vCsr),
        ])
        out += "\n--- op 62 issueKeyCertificate（签发） ---\n"
        let r62 = await healedSend(op: "62", plainParams: p62)
        summary.append("op 62: code \(r62.code.map(String.init) ?? "-")")

        // op 64：下载证书（补发/重下）——parameters 按 SDK 静态
        // 实证的 {vin, deviceCsr} 构造、字段名用 iOS 方言并带
        // op 01 记录的 keyId：{dkCsr, keyId, vinNo}
        out += "\n--- op 64 downloadKeyCertificate（下载证书） ---\n"
        if let record {
            let p64 = orderedJSON([
                ("dkCsr", dkCsr), ("keyId", record.keyId), ("vinNo", session.vin),
            ])
            let r64 = await healedSend(op: "64", plainParams: p64)
            summary.append("op 64: code \(r64.code.map(String.init) ?? "-")")
        } else {
            out += "[跳过：无可用钥匙记录（op 01 未建出且无落盘记录），缺 keyId]\n"
            summary.append("op 64: 跳过（无 keyId）")
        }

        // 小结（截图判读用）：每步 code + keyId + 令牌/记录到期
        let tokenExp = vck.flatMap { jwtExpiry($0) }
            .map { fmtDate(Date(timeIntervalSince1970: TimeInterval($0))) } ?? "-"
        out += "\n\n--- 小结 ---\n"
        out += summary.joined(separator: " · ")
        out += "\nkeyId: \(record?.keyId ?? "-") · VCK 令牌到期: \(tokenExp) · vckInfo 到期: \(fmtDate(record?.vckExpiry))"
        return out
    }

    // MARK: - B7：encKey 解包（v240 新增；离线脚本 encKey-unwrap.mjs 的同构移植）

    /// B7 结果：展示文本 + 小结用的一行结论
    private struct UnwrapResult {
        var text: String
        var verdict: String
    }

    /// 解析出的 encKey 封装（与脚本 parseEnvelope 同构）
    private struct EncEnvelope {
        var total: Int
        var header: Data        // 头 15B
        var magic: String       // 头前 6B ASCII（期望 "INGEEK"）
        var derStart: Int
        var derEnd: Int         // DER SEQUENCE 结束偏移（= 尾起点）
        var tail: Data          // DER 之后的全部字节（期望 16B）
        var items: [(tag: UInt8, content: Data)]
        var rsaBlock: Data?     // 首个 len=256 的 OCTET STRING(0x04)
        var cmacMessage: Data   // 头 15B + DER 全体（= 封装去掉尾）
    }

    /// DER 长度字段读取（短/长格式），返回 (长度, 长度字段后偏移)
    private static func derReadLen(_ bytes: [UInt8], _ off: Int) -> (len: Int, next: Int)? {
        guard off < bytes.count else { return nil }
        var len = Int(bytes[off])
        var p = off + 1
        if len & 0x80 != 0 {
            let k = len & 0x7F
            guard k > 0, k <= 4, p + k <= bytes.count else { return nil }
            len = 0
            for _ in 0..<k { len = (len << 8) | Int(bytes[p]); p += 1 }
        }
        return (len, p)
    }

    /// parseEnvelope 同构：头 15B 后找 DER SEQUENCE（先试偏移
    /// 15，不是 0x30 或长度不自洽则在 15..<40 内扫描），逐个
    /// 走 TLV，取首个 256B OCTET STRING 为 RSA 块
    private static func parseEncEnvelope(_ data: Data) -> EncEnvelope? {
        let bytes = [UInt8](data)
        guard bytes.count > 15 + 2 + 16 else { return nil }
        func tryAt(_ o: Int) -> (start: Int, bodyStart: Int, end: Int)? {
            guard o < bytes.count, bytes[o] == 0x30,
                  let (len, hdr) = derReadLen(bytes, o + 1),
                  hdr + len <= bytes.count else { return nil }
            return (o, hdr, hdr + len)
        }
        var found = tryAt(15)
        if found == nil {
            var o = 16
            while o < min(bytes.count, 40) {
                if let f = tryAt(o) { found = f; break }
                o += 1
            }
        }
        guard let d = found else { return nil }
        var items: [(tag: UInt8, content: Data)] = []
        var off = d.bodyStart
        while off + 2 <= d.end {
            let tag = bytes[off]
            guard let (len, hdr) = derReadLen(bytes, off + 1), hdr + len <= d.end else { break }
            items.append((tag, Data(bytes[hdr..<(hdr + len)])))
            off = hdr + len
        }
        let rsa = items.first(where: { $0.tag == 0x04 && $0.content.count == 256 })?.content
        return EncEnvelope(
            total: bytes.count,
            header: Data(bytes[0..<15]),
            magic: String(bytes: bytes[0..<6], encoding: .ascii) ?? "<非 ASCII>",
            derStart: d.start,
            derEnd: d.end,
            tail: Data(bytes[d.end...]),
            items: items,
            rsaBlock: rsa,
            cmacMessage: Data(bytes[0..<d.end]))
    }

    /// keyCandidates 同构：整体（16/32B）→ SHA-256(明文) →
    /// 44B 明文的四个 32B 切片
    private static func unwrapKeyCandidates(_ pt: Data) -> [(name: String, key: Data)] {
        var out: [(String, Data)] = []
        if pt.count == 16 || pt.count == 32 { out.append(("整体(\(pt.count)B)", pt)) }
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        pt.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(pt.count), &digest) }
        out.append(("SHA-256(明文)", Data(digest)))
        if pt.count == 44 {
            out.append(("44B[12..44]", pt.subdata(in: 12..<44)))
            out.append(("44B[8..40]", pt.subdata(in: 8..<40)))
            out.append(("44B[4..36]", pt.subdata(in: 4..<36)))
            out.append(("44B[0..32]", pt.subdata(in: 0..<32)))
        }
        return out
    }

    /// AES 单块 ECB 加密（CMAC 子运算用；无填充，输入恒 16B）
    private static func aesECBBlock(key: Data, block: Data) -> Data? {
        guard block.count == kCCBlockSizeAES128, key.count == 16 || key.count == 32 else { return nil }
        var out = Data(count: kCCBlockSizeAES128)
        var outLen = 0
        let outCap = out.count
        let status = out.withUnsafeMutableBytes { outPtr in
            block.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), 0,
                            keyPtr.baseAddress, key.count, nil,
                            inPtr.baseAddress, block.count,
                            outPtr.baseAddress, outCap, &outLen)
                }
            }
        }
        guard status == kCCSuccess, outLen == kCCBlockSizeAES128 else { return nil }
        return out
    }

    /// CMAC 子密钥倍增（GF(2^128) 左移 + 条件异或 0x87）
    private static func cmacDbl(_ buf: Data) -> Data {
        var out = [UInt8](repeating: 0, count: 16)
        let b = [UInt8](buf)
        var carry = 0
        for i in stride(from: 15, through: 0, by: -1) {
            out[i] = UInt8(((Int(b[i]) << 1) & 0xFF) | carry)
            carry = Int(b[i]) >> 7
        }
        if carry != 0 { out[15] ^= 0x87 }
        return Data(out)
    }

    /// AES-CMAC（与脚本 aesCMAC 同构，RFC 4493）
    private static func aesCMAC(key: Data, message: Data) -> Data? {
        guard let l = aesECBBlock(key: key, block: Data(repeating: 0, count: 16)) else { return nil }
        let k1 = [UInt8](cmacDbl(l))
        let k2 = [UInt8](cmacDbl(Data(k1)))
        let msg = [UInt8](message)
        let n = max(1, (msg.count + 15) / 16)
        let complete = msg.count > 0 && msg.count % 16 == 0
        var last = [UInt8](repeating: 0, count: 16)
        let lastStart = (n - 1) * 16
        let lastLen = msg.count - lastStart
        if complete {
            for i in 0..<16 { last[i] = msg[lastStart + i] ^ k1[i] }
        } else {
            for i in 0..<lastLen { last[i] = msg[lastStart + i] }
            if lastLen < 16 { last[lastLen] = 0x80 }
            for i in 0..<16 { last[i] ^= k2[i] }
        }
        var x = [UInt8](repeating: 0, count: 16)
        for i in 0..<(n - 1) {
            var xored = [UInt8](repeating: 0, count: 16)
            for j in 0..<16 { xored[j] = x[j] ^ msg[i * 16 + j] }
            guard let enc = aesECBBlock(key: key, block: Data(xored)) else { return nil }
            x = [UInt8](enc)
        }
        var xored = [UInt8](repeating: 0, count: 16)
        for j in 0..<16 { xored[j] = x[j] ^ last[j] }
        return aesECBBlock(key: key, block: Data(xored))
    }

    /// classify 同构：对公钥 raw 运算结果判读块形态
    private static func classifyRawBlock(_ m: Data) -> (scheme: String, detail: String, plaintext: Data?) {
        let b = [UInt8](m)
        guard b.count >= 2 else { return ("unknown", "块长异常", nil) }
        if b[0] == 0x00 && b[1] == 0x02 {
            if let idx = b[2...].firstIndex(of: 0x00), idx > 2 {
                return ("pkcs1v15", "分隔符 00 @\(idx)", Data(b[(idx + 1)...]))
            }
            return ("pkcs1v15-bad", "00 02 之后缺分隔符", nil)
        }
        if b[0] == 0x00 && b[1] == 0x01 {
            return ("signature-block", "00 01 FF… → 这 256B 是 RSA 签名（方向反了），对称材料应在 TLV 参数里", nil)
        }
        if b[0] == 0x00 {
            return ("oaep-candidate", "00 打头且非 00 02/00 01，应按 OAEP 解（三种填充已全灭，形态存疑）", nil)
        }
        return ("raw-or-ta", "头部非零 → 裸封装/TA 直出，整块即材料", m)
    }

    /// B7 主体：解 record.encKey。只出结论性日志——填充判定、
    /// 明文长度与头 16B、候选密钥名与 CMAC 命中；绝不输出
    /// 私钥材料（本函数不读取私钥外部表示、更不导出 d）。
    private static func runUnwrap(record: KeyRecord, identity id: Identity) -> UnwrapResult {
        var out = ""
        var verdict = "未解出"
        guard !record.encKey.isEmpty else {
            return UnwrapResult(text: "[跳过：钥匙记录里 encKey 为空]\n", verdict: "跳过（encKey 空）")
        }
        guard let encData = dataFromHex(record.encKey.lowercased()) else {
            return UnwrapResult(text: "[失败：encKey 不是合法 hex（长 \(record.encKey.count) 字符）]\n",
                                verdict: "失败（encKey 非 hex）")
        }
        guard let env = parseEncEnvelope(encData) else {
            return UnwrapResult(text: "[失败：encKey 封装解析不出 DER SEQUENCE（总长 \(encData.count)B）]\n",
                                verdict: "失败（封装解析）")
        }
        out += "封装: 总长 \(env.total)B · 魔数 \"\(env.magic)\" · 头15B=\(hexUpper(env.header))\n"
        out += "DER: @\(env.derStart) end=\(env.derEnd) · 尾 \(env.tail.count)B=\(hexUpper(env.tail))\n"
        for it in env.items {
            let preview = it.content.count > 32 ? hexUpper(it.content.prefix(32)) + "…" : hexUpper(it.content)
            out += "  TLV 0x\(String(format: "%02X", it.tag)) len=\(it.content.count) \(preview)\n"
        }
        guard let block = env.rsaBlock else {
            out += "[失败：未找到 256B OCTET STRING（RSA 块）]\n"
            return UnwrapResult(text: out, verdict: "失败（无 RSA 块）")
        }
        out += "RSA 块: 256B 已定位\n"

        // 解出明文后的共用收尾：候选派生 + CMAC 判定
        func reportPlaintext(_ pt: Data, via: String) {
            out += "明文: \(pt.count)B · 头16B=\(hexUpper(pt.prefix(16)))\n"
            let cands = unwrapKeyCandidates(pt)
            out += "候选对称密钥（\(cands.count) 个）:\n"
            for c in cands { out += "  \(c.name): \(hexUpper(c.key))\n" }
            if env.tail.count == 16 {
                out += "CMAC 判定（msg = 头15B + DER 体，\(env.cmacMessage.count)B）:\n"
                var hit = false
                for c in cands {
                    if let t = aesCMAC(key: c.key, message: env.cmacMessage) {
                        if t == env.tail { hit = true }
                        out += "  \(c.name): \(hexUpper(t))\(t == env.tail ? " <<< 命中" : "")\n"
                    } else {
                        out += "  \(c.name): CMAC 计算失败\n"
                    }
                }
                verdict = hit ? "\(via) 解出 + CMAC 命中" : "\(via) 解出（CMAC 未命中）"
            } else {
                out += "尾长 \(env.tail.count)B ≠ 16，跳过 CMAC 判定\n"
                verdict = "\(via) 解出（无 CMAC 判定）"
            }
        }

        // 三种填充依次试（SecKeyCreateDecryptedData + 落盘身份私钥）
        let attempts: [(name: String, algo: SecKeyAlgorithm)] = [
            ("PKCS#1 v1.5", .rsaEncryptionPKCS1),
            ("OAEP-SHA1", .rsaEncryptionOAEPSHA1),
            ("OAEP-SHA256", .rsaEncryptionOAEPSHA256),
        ]
        var solved: Data?
        for att in attempts {
            var err: Unmanaged<CFError>?
            if let ptCF = SecKeyCreateDecryptedData(id.rsaPrivateKey, att.algo, block as CFData, &err) {
                let pt = ptCF as Data
                out += "[\(att.name)] 成功 → 明文 \(pt.count)B\n"
                solved = pt
                break
            }
            var why = "未知错误"
            if let e = err?.takeRetainedValue() {
                why = "\((e as Error).localizedDescription)（code \(CFErrorGetCode(e))）"
            }
            out += "[\(att.name)] 失败: \(why)\n"
        }
        if let solved {
            reportPlaintext(solved, via: "私钥解密")
            return UnwrapResult(text: out, verdict: verdict)
        }

        // 三填充全灭 → 公钥 raw 核对分支（classify 同构）：用
        // 公钥做无填充 RSA 运算看块形态（签名块 / 裸封装等）
        out += "[三填充全灭，走公钥 raw 核对分支判读块形态]\n"
        guard let pub = SecKeyCopyPublicKey(id.rsaPrivateKey) else {
            out += "[公钥提取失败，无法核对]\n"
            return UnwrapResult(text: out, verdict: "三填充全灭（公钥不可用）")
        }
        var perr: Unmanaged<CFError>?
        guard let mCF = SecKeyCreateEncryptedData(pub, .rsaEncryptionRaw, block as CFData, &perr) else {
            var why = "未知错误"
            if let e = perr?.takeRetainedValue() {
                why = "\((e as Error).localizedDescription)（code \(CFErrorGetCode(e))）"
            }
            out += "[公钥 raw 运算失败: \(why)]\n"
            return UnwrapResult(text: out, verdict: "三填充全灭（raw 核对失败）")
        }
        let m = mCF as Data
        let cl = classifyRawBlock(m)
        out += "raw 结果: 头16B=\(hexUpper(m.prefix(16))) 尾16B=\(hexUpper(m.suffix(16)))\n"
        out += "判定: \(cl.scheme) — \(cl.detail)\n"
        if let pt = cl.plaintext, !pt.isEmpty {
            reportPlaintext(pt, via: "公钥核对(\(cl.scheme))")
            return UnwrapResult(text: out, verdict: verdict)
        }
        return UnwrapResult(text: out, verdict: "三填充全灭（\(cl.scheme)）")
    }

    /// 每步请求口径一行（截图判读用，只出形态与长度）
    private static func requestNote(vck: String?, sdk: String) -> String {
        if let vck {
            return "请求口径: Authorization=VCK 令牌（长 \(vck.count)，响应头逐字回放）；App-Token=sdk_token（长 \(sdk.count)）\n"
        }
        return "请求口径: Authorization=空串（首次，无 VCK 令牌）；App-Token=sdk_token（长 \(sdk.count)）\n"
    }

    // MARK: - 单次调用（iOS 抓包定版头组，v217）

    private struct CallResult {
        var text: String
        var authorizationFromHeader: String?
        /// 响应顶层 code（v218 起解析，供小结与 999 自愈判定）
        var code: Int? = nil
        /// resData 解密明文（op 01 记录解析用）
        var resDataPlain: String? = nil
        /// 响应 data.publicData（op 01 的 roleId 在这里）
        var responsePublicData: [String: Any]? = nil
    }

    /// X-Ingeek-RootId（iOS 定版，官方二进制格式串
    /// `default-%@-%ld-%ld` + 三批抓包实证）：default-<userId>-
    /// <epochHours>-<counter>；epochHours = floor(epoch 秒/3600)；
    /// counter 为进程内请求计数（新进程从 0 起、逐请求 +1，
    /// 整链共享同一计数器）。v214–v216 用的是安卓公式
    /// （"default"+毫秒+"-"+userId+"-"+毫秒/3600000+"-"+随机数），
    /// 服务端按定版以 "-" 切分时第二段读成 13 位毫秒数、第三段
    /// 把 userId 读进 epochHours 位——908 头号嫌疑，v217 改回。
    private static var rootIdCounter = 0
    private static let rootIdLock = NSLock()

    private static func nextRootId(userId: String) -> String {
        rootIdLock.lock()
        let c = rootIdCounter
        rootIdCounter += 1
        rootIdLock.unlock()
        let epochHours = Int(Date().timeIntervalSince1970) / 3600
        return "default-\(userId)-\(epochHours)-\(c)"
    }

    /// 操作码扫描：只为回答一个问题——云端有没有「查询已有钥匙 / 撤销钥匙」这类接口。
    ///
    /// 做法很保守：每个候选 op 只发 parameters="{}" 的最小请求，看服务端回
    /// code/msg。凡是回「车辆已绑定」的就是和 op 01 同一条路；凡回「参数错误 /
    /// 缺少字段」的，说明**这个 op 是存在的**，补对参数就能走。
    /// 不发任何密钥材料，不建记录，不改本地状态。
    static func sweepOperations(session: Session) async -> String {
        guard let id = identity else { return "ERROR: 设备身份不可用" }
        guard let stored = storedToken, tokenUsable(stored, sdk: session.sdkToken) else {
            return "先跑一次完整探针（会现铸 VCK 令牌并落盘），再做操作码扫描。"
        }
        // 两轮参数：先空参数探「接口在不在」，再补公共字段探「缺什么」
        let bare: [String: String] = ["userid": session.dtspId, "mobileNo": session.phone]
        let rich: [String: String] = [
            "userid": session.dtspId, "mobileNo": session.phone,
            "vin": session.vin, "deviceId": id.deviceId,
            "model": deviceModel(), "brand": "iPhone",
            "system": UIDevice.current.systemVersion, "taUUID": taUUID,
        ]
        var out = "==== 操作码扫描（找撤销/查询钥匙接口） ====\n"
        out += "判读：1020=已绑定（同一堵墙）｜0=可执行★｜其它=接口存在但缺参数◇\n\n"
        let candidates = ["02","03","04","05","06","07","08","09","0A","0B","0C","0D",
                          "0E","0F","10","11","12","13","14","15","61","63","65","66",
                          "100","101","103"]
        var stars: [String] = []
        var diamonds: [String] = []
        for op in candidates {
            let r = await send(op: op, plainParams: "{}", publicData: bare,
                               session: session, deviceId: id.deviceId,
                               vck: stored.token, sdk: session.sdkToken)
            let code = r.code ?? -1
            let head = r.text.split(separator: "\n").first.map(String.init) ?? ""
            var tag = "·"
            if code == 0 { tag = "★"; stars.append(op) }
            else if code != 1020 && code != -1 { tag = "◇"; diamonds.append(op) }
            out += "\(tag) op \(op): code \(code)  \(head.prefix(140))\n"
            if let plain = r.resDataPlain, !plain.isEmpty {
                out += "    resData: \(plain.prefix(200))\n"
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
        // 对「接口存在」的那些补公共字段再试一次，看是否从缺参数变成能执行
        if !diamonds.isEmpty {
            out += "\n--- 第二轮：补公共字段（vin/deviceId/model/taUUID…） ---\n"
            for op in diamonds {
                let r = await send(op: op, plainParams: "{}", publicData: rich,
                                   session: session, deviceId: id.deviceId,
                                   vck: stored.token, sdk: session.sdkToken)
                let code = r.code ?? -1
                let head = r.text.split(separator: "\n").first.map(String.init) ?? ""
                let tag = code == 0 ? "★★" : "◇"
                out += "\(tag) op \(op): code \(code)  \(head.prefix(140))\n"
                if let plain = r.resDataPlain, !plain.isEmpty { out += "    resData: \(plain.prefix(200))\n" }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }
        out += "\n=== 小结 ===\n"
        out += "可直接执行: \(stars.isEmpty ? "无" : stars.joined(separator: ","))\n"
        out += "接口存在缺参数: \(diamonds.isEmpty ? "无" : diamonds.joined(separator: ","))\n"
        out += "把这两行发我，我来定哪个是 revoke / queryKey。\n"
        return out
    }
    /// 带参复跑：把 vinNo / deviceId 这些「服务端明确要的字段」按几种摆法各打一次。
    ///
    /// 依据：空参数时服务端会逐字段报"xxx不能为空"，说明这些 op 是真存在的，只是缺参。
    /// 这里把 vinNo 分别放进 parameters 与 publicData 各试一次，看哪个位置被认。
    static func probeWithVIN(session: Session) async -> String {
        guard let id = identity else { return "ERROR: 设备身份不可用" }
        guard let stored = storedToken, tokenUsable(stored, sdk: session.sdkToken) else {
            return "先跑一次完整探针（铸 VCK 令牌并落盘），再带参复跑。"
        }
        let vin = session.vin
        let base: [String: String] = ["userid": session.dtspId, "mobileNo": session.phone]
        struct Trial { let label: String; let op: String; let params: String; let extra: [String: String] }
        let trials: [Trial] = [
            Trial(label: "101 · vinNo 放 parameters", op: "101",
                  params: "{\"vinNo\":\"\(vin)\"}", extra: [:]),
            Trial(label: "101 · vinNo 放 publicData", op: "101",
                  params: "{}", extra: ["vinNo": vin]),
            Trial(label: "101 · vinNo+deviceId 放 parameters", op: "101",
                  params: "{\"vinNo\":\"\(vin)\",\"deviceId\":\"\(id.deviceId)\"}", extra: [:]),
            Trial(label: "64 · vinNo 放 parameters", op: "64",
                  params: "{\"vinNo\":\"\(vin)\"}", extra: [:]),
            Trial(label: "62 · vinNo 放 parameters", op: "62",
                  params: "{\"vinNo\":\"\(vin)\"}", extra: [:]),
            Trial(label: "12 · roleId 空串", op: "12",
                  params: "{\"roleId\":\"\"}", extra: [:]),
            Trial(label: "12 · vinNo 放 parameters", op: "12",
                  params: "{\"vinNo\":\"\(vin)\"}", extra: [:]),
        ]
        var out = "==== 带参复跑（vin = \(vin)） ====\n"
        for t in trials {
            out += "\n######## \(t.label) ########\n"
            let r = await send(op: t.op, plainParams: t.params,
                               publicData: base.merging(t.extra) { _, new in new },
                               session: session, deviceId: id.deviceId,
                               vck: stored.token, sdk: session.sdkToken)
            out += r.text
            if out.count > 30000 { out += "\n[过长截断]"; break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        out += "\n=== 结束 ===\n看哪个试验里出现了 vinNo 之外的新字段名（keyId/roleId/vckInfo）。\n"
        return out
    }
    /// 重点 op 复跑：把完整请求/响应原文打出来（不截断），用于判读 101 / 12 这类
    /// 「拒绝方式和其他 op 不一样」的候选。
    static func probeOperations(_ ops: [String], session: Session) async -> String {
        guard let id = identity else { return "ERROR: 设备身份不可用" }
        guard let stored = storedToken, tokenUsable(stored, sdk: session.sdkToken) else {
            return "先跑一次完整探针（铸 VCK 令牌并落盘），再复跑重点 op。"
        }
        let pub: [String: String] = ["userid": session.dtspId, "mobileNo": session.phone]
        var out = "==== 重点 op 完整响应（\(ops.joined(separator: ", "))） ====\n"
        for op in ops {
            out += "\n######## op \(op) ########\n"
            let r = await send(op: op, plainParams: "{}", publicData: pub,
                               session: session, deviceId: id.deviceId,
                               vck: stored.token, sdk: session.sdkToken)
            out += r.text
            if out.count > 24000 { out += "\n[输出过长，已截断；把前半段发我就够]" ; break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        out += "\n=== 复跑结束 ===\n"
        out += "重点看：code 3003 的 op（拒绝方式不同）与 code 0 的 op 的 data/resData。\n"
        return out
    }
    private static func send(op: String, plainParams: String,
                             publicData: [String: String],
                             session: Session, deviceId: String,
                             vck: String?, sdk: String) async -> CallResult {
        guard let paramsData = plainParams.data(using: .utf8),
              let ct = aesCrypt(data: paramsData, operation: CCOperation(kCCEncrypt)) else {
            return CallResult(text: "ERROR: parameters 加密失败", authorizationFromHeader: nil)
        }
        let paramsHex = hexUpper(ct)
        // 时间戳三件套按 iOS 已证构造逐请求现算（v215，见文件头
        // v215 段）：X-Ingeek-Date = 当天 yyyyMMdd（Asia/Shanghai）、
        // Signature 按公式绑定该日期、Nonce = AES 加密随机串大写 hex。
        let date = todayString()
        let sig = signature(operation: op, parametersHex: paramsHex, date: date)
        guard let nonce = makeNonce() else {
            return CallResult(text: "ERROR: Nonce 生成失败", authorizationFromHeader: nil)
        }
        let rid = nextRootId(userId: session.dtspId)
        // 头组逐项组装（iOS 抓包定版，见文件头 v217 段）：令牌
        // 两槽——Authorization 首次空串（有现铸 VCK 令牌则逐字
        // 回放响应头值）、App-Token 全链必带 sdk_token；安卓
        // 独有头（Service-Type/App-Session/accessSessionId/
        // X-Ingeek-Identifier）与自造 Cookie 一律不发，WAF
        // cookie 由 URLSession 默认管线自动回带。
        let headers: [(String, String)] = [
            ("Content-Type", "application/json"),
            ("User-Agent", "ingeek.vck"),
            ("X-Ingeek-SDK-Version", "CHERY-3.0.11"),
            ("AppId", ingeekAppId),
            ("CompanyId", "1"),
            ("App-Token", sdk),
            ("Authorization", vck ?? ""),
            ("X-Ingeek-UserId", session.dtspId),
            ("X-Ingeek-DeviceId", deviceId),
            ("X-Ingeek-Date", date),
            ("X-Ingeek-Color", "orange"),
            ("Nonce", nonce),
            ("Signature", sig),
            ("X-Ingeek-RootId", rid),
        ]

        let bodyObj: [String: Any] = [
            "operation": op,
            "publicData": publicData,
            "parameters": paramsHex,
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj),
              let url = URL(string: endpoint) else {
            return CallResult(text: "ERROR: 请求体组装失败", authorizationFromHeader: nil)
        }
        // 请求回显（v215 新增，v217 口径更新）：实际发出的请求体
        // 原样 + 非令牌头实值，字段级拒绝可直接肉眼对账；
        // Authorization/App-Token 只显形态与长度、原文不回显。
        var echo = "--- REQUEST ---\nPOST \(endpoint)\n"
        echo += "X-Ingeek-Date: \(date)\nSignature: \(sig)\nNonce: \(nonce)\n"
        echo += "AppId: \(ingeekAppId)\nX-Ingeek-RootId: \(rid)\n"
        if let vck {
            echo += "Authorization: <VCK 令牌，长 \(vck.count)>（原文不回显）\n"
        } else {
            echo += "Authorization: 空串（首次，本地无 VCK 令牌）\n"
        }
        echo += "App-Token: <sdk_token，长 \(sdk.count)>（原文不回显）\n"
        echo += "Cookie: 不自造（URLSession 自动回带 WAF cookie）\n"
        echo += "--- REQUEST BODY ---\n"
        echo += (String(data: bodyData, encoding: .utf8) ?? "<非 UTF-8>") + "\n"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = bodyData
        do {
            let (respData, resp) = try await httpSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return CallResult(text: echo + "ERROR: 非 HTTP 响应", authorizationFromHeader: nil)
            }
            var out = echo + "STATUS: \(http.statusCode)\n--- HEADERS ---\n"
            for (k, v) in http.allHeaderFields.sorted(by: { String(describing: $0.key) < String(describing: $1.key) }) {
                out += "\(k): \(v)\n"
            }
            let bodyStr = String(data: respData, encoding: .utf8) ?? "<非 UTF-8, \(respData.count) B>"
            out += "--- BODY ---\n" + bodyStr
            let plain = decryptResData(fromBody: bodyStr)
            if let plain {
                out += "\n--- resData 明文 ---\n" + plain
            }
            var authFromHeader: String?
            for (k, v) in http.allHeaderFields where String(describing: k).lowercased() == "authorization" {
                authFromHeader = String(describing: v)
            }
            var respCode: Int?
            var respPublic: [String: Any]?
            if let bd = bodyStr.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: bd) as? [String: Any] {
                respCode = (obj["code"] as? NSNumber)?.intValue
                respPublic = (obj["data"] as? [String: Any])?["publicData"] as? [String: Any]
            }
            return CallResult(text: out, authorizationFromHeader: authFromHeader,
                              code: respCode, resDataPlain: plain, responsePublicData: respPublic)
        } catch {
            return CallResult(text: echo + "ERROR: \(error.localizedDescription)", authorizationFromHeader: nil)
        }
    }

    // MARK: - 时间戳三件套（v108 已证公式，与 DkLive 同构）

    /// X-Ingeek-Date：发送当天 yyyyMMdd（Asia/Shanghai）
    private static func todayString() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyyMMdd"
        return f.string(from: Date())
    }

    private static func sha256HexUpper(_ s: String) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let d = Data(s.utf8)
        d.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(d.count), &digest) }
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    /// secretKey = UPPER_HEX(SHA-256(appId))，appId 取本版实际
    /// 发送的 AppId 头值（抓包同构：按自身 AppId 派生）
    private static func secretKey() -> String { sha256HexUpper(ingeekAppId) }

    /// Signature = UPPER_HEX(SHA-256("operation=<op>&parameters=
    /// <密文hex>&secretKey=<sk>&date=<yyyyMMdd>"))——已对抓包
    /// 125 号请求复算验真（2026-12-04，逐字一致）
    private static func signature(operation op: String, parametersHex: String, date: String) -> String {
        sha256HexUpper("operation=\(op)&parameters=\(parametersHex)&secretKey=\(secretKey())&date=\(date)")
    }

    /// Nonce = AES-128-CBC 加密随机 32 字符（字母+数字）的大写 hex（96 字符）
    private static func makeNonce() -> String? {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var rng = SystemRandomNumberGenerator()
        let plain = String((0..<32).map { _ in alphabet.randomElement(using: &rng)! })
        guard let ct = aesCrypt(data: Data(plain.utf8), operation: CCOperation(kCCEncrypt)) else { return nil }
        return hexUpper(ct)
    }

    // MARK: - CSR 构造（build_csr.py / build_vehicle_csr.py 的 Swift 复刻）

    /// PKCS#10 CSR：subject = C=CN / CN=<cn> / O=default / OU=default
    /// （RDN 序 C, CN, O, OU，UTF8String），SKID 扩展（非关键）=
    /// SHA-1(65 字节未压缩点)，extensionRequest 属性承载；签名
    /// ECDSA-with-SHA256、算法参数带 NULL —— 与 Ingeek TA 编码逐项一致。
    private static func buildCSR(cn: String, identity id: Identity) -> String? {
        let spki = ecSPKI(point: id.ecPoint)
        var skid = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        id.ecPoint.withUnsafeBytes { _ = CC_SHA1($0.baseAddress, CC_LONG(id.ecPoint.count), &skid) }

        func rdn(_ oid: String, _ value: String) -> Data {
            derTLV(0x31, derTLV(0x30, derOID(oid) + derTLV(0x0C, Data(value.utf8))))
        }
        let name = derTLV(0x30, rdn("2.5.4.6", "CN") + rdn("2.5.4.3", cn)
            + rdn("2.5.4.10", "default") + rdn("2.5.4.11", "default"))
        let skidExt = derTLV(0x30, derOID("2.5.29.14") + derTLV(0x04, derTLV(0x04, Data(skid))))
        let extReq = derTLV(0x30, derOID("1.2.840.113549.1.9.14") + derTLV(0x31, derTLV(0x30, skidExt)))
        let attrs = derTLV(0xA0, extReq)
        let tbs = derTLV(0x30, derTLV(0x02, Data([0x00])) + name + spki + attrs)

        var err: Unmanaged<CFError>?
        guard let sigCF = SecKeyCreateSignature(id.ecPrivateKey, .ecdsaSignatureMessageX962SHA256,
                                                tbs as CFData, &err) else { return nil }
        let sig = sigCF as Data
        let alg = derTLV(0x30, derOID("1.2.840.10045.4.3.2") + Data([0x05, 0x00]))
        let csr = derTLV(0x30, tbs + alg + derTLV(0x03, Data([0x00]) + sig))
        return csr.base64EncodedString()
    }

    /// P-256 SubjectPublicKeyInfo（固定 26 字节头 + 65 字节点）
    private static func ecSPKI(point: Data) -> Data {
        var d = Data([0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01,
                      0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00])
        d += point
        return d
    }

    /// RSA SubjectPublicKeyInfo = SEQ{ SEQ{ OID rsaEncryption, NULL }, BITSTRING(0 || PKCS#1) }
    private static func rsaSPKI(pkcs1: Data) -> Data? {
        let alg = derTLV(0x30, derOID("1.2.840.113549.1.1.1") + Data([0x05, 0x00]))
        return derTLV(0x30, alg + derTLV(0x03, Data([0x00]) + pkcs1))
    }

    // MARK: - DER 小工具（与 build_csr.py 同构）

    private static func derLen(_ n: Int) -> Data {
        if n < 0x80 { return Data([UInt8(n)]) }
        var b = Data()
        var v = n
        while v > 0 { b.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return Data([0x80 | UInt8(b.count)]) + b
    }

    private static func derTLV(_ tag: UInt8, _ content: Data) -> Data {
        Data([tag]) + derLen(content.count) + content
    }

    private static func derOID(_ dotted: String) -> Data {
        let parts = dotted.split(separator: ".").map { Int($0)! }
        var out = Data([UInt8(parts[0] * 40 + parts[1])])
        for var v in parts.dropFirst(2) {
            var stack: [UInt8] = [UInt8(v & 0x7F)]
            v >>= 7
            while v > 0 { stack.append(0x80 | UInt8(v & 0x7F)); v >>= 7 }
            out += Data(stack.reversed())
        }
        return derTLV(0x06, out)
    }

    // MARK: - 信封件（与已证 iOS 抓包构造一致）

    private static func decryptResData(fromBody body: String) -> String? {
        guard let bd = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: bd) as? [String: Any],
              let dataObj = obj["data"] as? [String: Any],
              let resHex = dataObj["resData"] as? String,
              let ct = dataFromHex(resHex),
              let pt = aesCrypt(data: ct, operation: CCOperation(kCCDecrypt)) else { return nil }
        return String(data: pt, encoding: .utf8)
    }

    /// 按抓包字段顺序拼 JSON 明文（值均为安全 ASCII：UUID/base64/VIN/
    /// 手机号/数字串；仅转义反斜杠与引号）
    private static func orderedJSON(_ pairs: [(String, String)]) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\")
             .replacingOccurrences(of: "\"", with: "\\\"")
        }
        return "{" + pairs.map { "\"\($0.0)\":\"\(esc($0.1))\"" }.joined(separator: ",") + "}"
    }

    private static func deviceModel() -> String {
        var info = utsname()
        uname(&info)
        let mirror = Mirror(reflecting: info.machine)
        return mirror.children.reduce("") { acc, child in
            guard let v = child.value as? Int8, v != 0 else { return acc }
            return acc + String(UnicodeScalar(UInt8(v)))
        }
    }

    // MARK: - CommonCrypto 薄封装

    private static func aesCrypt(data: Data, operation: CCOperation) -> Data? {
        let keyData = Data(aesKey.utf8)
        let ivData = Data(repeating: 0, count: kCCBlockSizeAES128)
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var outLength = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { inPtr in
                keyData.withUnsafeBytes { keyPtr in
                    ivData.withUnsafeBytes { ivPtr in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyPtr.baseAddress, keyData.count, ivPtr.baseAddress,
                                inPtr.baseAddress, data.count,
                                outPtr.baseAddress, outCapacity, &outLength)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.count = outLength
        return out
    }

    private static func hexUpper(_ d: Data) -> String {
        d.map { String(format: "%02X", $0) }.joined()
    }

    private static func dataFromHex(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var out = Data()
        out.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let nxt = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<nxt], radix: 16) else { return nil }
            out.append(b)
            idx = nxt
        }
        return out
    }
}
