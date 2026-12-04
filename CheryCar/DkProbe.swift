import Foundation
import CommonCrypto
import Security
import UIKit

/// DKtrans 领证探针（v211，实验）：验证「领证通道是否按请求 appId
/// 查 CA 配置」这一假设。星粉 APK 静态分析实证它用原装 Ingeek SDK
/// + 生产 DKtrans、配置 appId = 9e8213d97817eb44（M36T 项目）；
/// 我们 2026-11-29 用官方 iOS 包 appId cb54653a1e3d6f6e（M1E）实测
/// op 62 回 3003（ca_cert_info 缺表）。本探针用当前账号会话、同一
/// 把全新设备身份，分别以两个 appId 各跑一遍 op 00 → 01 → 62，
/// 原始响应全量回显，供截图判读。
///
/// 协议件全部复刻自 v107/v108 探针时期的实证实现（仓库历史
/// 125904e7 的 DkLive.swift + ingeek-work 的 dktrans_build.py /
/// build_csr.py / build_vehicle_csr.py，公式经真实抓包 7/7 复算）：
///   secretKey = UPPER_HEX(SHA-256(appId))
///   Signature = UPPER_HEX(SHA-256("operation=<op>&parameters=<大写
///               hex>&secretKey=<sk>&date=<yyyyMMdd>"))
///   Nonce = AES-128-CBC 加密随机 32 字符的大写 hex
///   parameters / resData: AES-128-CBC + PKCS7，key = ASCII
///               "1234567887654321"，IV = 16 字节 0
///
/// 安全纪律：设备身份（deviceId + RSA teeUUID + EC CSR 密钥）一律
/// 本次运行内全新生成、只存内存，绝不使用官方 App 的既有设备
/// 身份/钥匙材料。本探针只验领证一步，不做 BLE 连接/开锁。
///
/// v212 修正（真机实测 v211 三步全回 999「access_token无效或已
/// 过期」后的逐字段 diff 结论）：v211 的 op 00 没带 authorization
/// 头——而全部已证可用的基准请求（capture-21 + phone-test 的
/// 00/01/62）都带着 SDK 存量 VCK 令牌（Authorization: Bearer
/// <INGEEK.A.T 签发、内层 sub="VCK USER" 的 access token，op 00
/// 的职责是刷新它而非凭空引导）。999 点名的 access_token 就是
/// 这张令牌：槽位缺席 → 第一步即判死。v212 回归基准组装：op 00
/// 起全程携带 VCK 令牌（值取基准会话 blob，即 SDK 的 VCKUserInfo
/// 等价物；内层 exp 2027-05-28，仍在有效期内），op 00 若下发新
/// 令牌则后续换用新值、未下发则沿用基准值；抓包 cookie 亦按
/// 基准带回。app-token / parameters 明文字段 / publicData /
/// 签名公式经 diff 与基准逐项一致，不动；x-ingeek-deviceid 基准
/// 虽为官方注册值，但 op 01f 实证该头与 parameters 内设备 id
/// 不一致照样 code 0（受检身份在 parameters），故保持本次全新
/// deviceId 口径——这是与基准唯一有意保留的不对齐点。
///
/// v213（v212 真机实测：全程带基准 VCK 令牌 + 当前会话 sdkToken、
/// 组装与 v108 逐项对齐，三步仍全回 999）：借来的 VCK 令牌与铸造
/// 它的会话/设备记录在服务端绑定，换会话即作废——本版默认停用
/// （baselineEnabled=false，代码保留）。改为每条探针先走 sdkAuth
/// 现场铸造：构造从星粉 APK 的宿主类 a/h 静态提取（a0 调用门 /
/// b0 信封 / n1.n 签名 / s 执行器，详见 StspAuth 段注释）——POST
/// https://jetour.mychery.com:86/app-vehicle/v1/appKey/sdkAuth，
/// body={userId,phoneSn,osType,osVersion,deviceToken} 经 stspPublicKey
/// RSA 加密、信封以 stspSecret 按 A 线同族公式签名；响应 body 为
/// 服务端私钥加密、stspPublicKey 公钥恢复，解出会话 {userId,
/// aesKey, aesMaterial}。现铸会话的 aesMaterial 作为 DKtrans 三步的
/// authorization 头值（原始值、无 Bearer 前缀），op 00 若下发新值
/// 仍换新。链式：sdkAuth → op 00 → op 01 → op 62。
enum DkProbe {
    static let appIdXingfen = "9e8213d97817eb44"
    static let appIdOfficial = "cb54653a1e3d6f6e"

    /// 借来的基准 VCK 令牌开关：v212 真机实证其与原会话/设备记录
    /// 绑定、换会话作废（带它与不带它三步同回 999），v213 起默认
    /// 停用；置 true 可恢复 v212 行为做对照。
    static let baselineEnabled = false

    private static let baselineSessionB64 =
        "eyJoZWFkZXJzIjp7ImFwcGlkIjoiY2I1NDY1M2ExZTNkNmY2ZSIsImFwcC10b2tlbiI6Ik5UU1BleUpoYkdjaU9pSklVekkxTmlJ" +
        "c0luUjVjQ0k2SWtwWFZDSjkuZXlKbGVIQWlPakUzT1Rjd09ERXpNeklzSW5WelpYSmZibUZ0WlNJNkludGNJbU5vWVc1dVpXeERi" +
        "MlJsWENJNlhDSmphR1Z5ZVZ3aUxGd2laSFJ6Y0ZWelpYSkpaRndpT2x3aU1qZzBNemMyTmx3aUxGd2lkSGx3WlZ3aU9sd2lRVkJR" +
        "WENJc1hDSjFjMlZ5U1dSY0lqcGNJalkxTVRVeE5Gd2lmU0lzSW1GMWRHaHZjbWwwYVdWeklqcGJJaW82S2pvcUlsMHNJbXAwYVNJ" +
        "NklrcFJhUzFCWms5MU5uQnVZVmRvV25Sd2FtSmZhRFpTTFdoQ1FTSXNJbU5zYVdWdWRGOXBaQ0k2SW01MGMzQXRZWEJ3SWl3aWMy" +
        "TnZjR1VpT2xzaVlXeHNJbDE5LklKM2dmNHhuMkNwWGlGOTAtcXE1Z2tjbjQ5eFl0ZzdCVFNFdkJSa25DX0kiLCJ4LWluZ2Vlay1z" +
        "ZGstdmVyc2lvbiI6IkNIRVJZLTMuMC4xMSIsIngtaW5nZWVrLXVzZXJpZCI6IjI4NDM3NjYiLCJ4LWluZ2Vlay1jb2xvciI6Im9y" +
        "YW5nZSIsIngtaW5nZWVrLXJvb3RpZCI6ImRlZmF1bHQtMjg0Mzc2Ni00OTg4NjctMCIsImNvbXBhbnlpZCI6IjEiLCJhdXRob3Jp" +
        "emF0aW9uIjoiQmVhcmVyIGV5SmhiR2NpT2lKSVV6STFOaUo5LmV5SnpkV0lpT2lKbGVVcHdZek5OYVU5cFNrcFVhMlJHVWxWemRW" +
        "RlROVlZKYVhkcFl6TldhVWxxYjJsV2EwNU1TVVpXVkZKV1NXbE1RMHBvWkZkUmFVOXBTWGxQUkZGNlRucFpNa2xwZDJsYVdHaDNT" +
        "V3B2ZUU5RVJYaE9WRmwzVFZSVk1FNXFSWGxNUTBwMVdXMVphVTlwU2sxVU1HUktWR2xDUjFOV1NsUldRMGx6U1cxc2FHUkRTVFpO" +
        "VkdNMVRsUnJlVTFVWXpGT1JGbDRUV2wzYVdGdVVuQkphbTlwVDBSTmVscHFRbWhPYWtrd1QwZFdhazVFV214TlZHZDZUbTFhYUZw" +
        "VVp6SmFha3BxV2xkYWJWcHFVV2xNUTBwNVdsZE5hVTlwU1hoT2VrbDNUVlJGTUU1RVozaFBRMGx6U1c1S2RtSkhWV2xQYVVwV1ZU" +
        "QldVMGx1TUQwaUxDSmxlSEFpT2pFNE1URTFOakF4TlRSOS5BNHY1cDZRWk5FVDF1SnpJT2tiLVRzZURFdUpGTTdCUUNMaUlpUFVQ" +
        "NU9RIiwieC1pbmdlZWstZGV2aWNlaWQiOiIxNTU3NEYyMi0zN0M2LTRGMzYtQUI2RC0wQzc4ODBDRTJBQ0MiLCJhY2NlcHQtbGFu" +
        "Z3VhZ2UiOiJ6aC1DTix6aC1IYW5zO3E9MC45IiwidXNlci1hZ2VudCI6ImluZ2Vlay52Y2siLCJ4LWluZ2Vlay1kYXRlIjoiMjAy" +
        "NjExMjkiLCJzaWduYXR1cmUiOiI5MkMxNDcwMUQzMDhBMTRDQUYwOEQzMzA5NUVEMTRCMDIyMEY2ODMyQUVDQUIwQTFFQjdCNjFG" +
        "MEI5RDI0NzJFIiwibm9uY2UiOiIxQ0VBMDlDNUY4RTNEQjYwQTUwOUU4MUM0MkM3QTkyMERBMUEzMjE1MzUzOTExQjAwMERCNkZC" +
        "MzQ5OTJFNDNCMjg2N0IxQ0ZGN0RGMkJGRkY2ODVGMjE1OTY4MzU4NDMiLCJhY2NlcHQiOiIqLyoiLCJjb250ZW50LXR5cGUiOiJh" +
        "cHBsaWNhdGlvbi9qc29uIiwiYWNjZXB0LWVuY29kaW5nIjoiZ3ppcCwgZGVmbGF0ZSIsImNvb2tpZSI6IkhXV0FGU0VTSUQ9Mjk3" +
        "NTQxMDE4NWExMWRjYmM4ODg7IEhXV0FGU0VTVElNRT0xNzk1OTIxOTA0ODIxIn0sInB1YmxpY0RhdGEiOnsidXNlcmlkIjoiMjg0" +
        "Mzc2NiIsIm1vYmlsZU5vIjoiMTcyMDExNDQ4MTgifX0="

    /// 基准会话 blob 的请求头模板（与 v108 DkLive 同一份抓包数据）：
    /// 本类只读其中 authorization（VCK 令牌）与 cookie 两项——它们
    /// 是抓包死值、运行时无从现生成（VCK 令牌由服务端在 op 00
    /// 下发/刷新，SDK 存 VCKUserInfo 复用）；其余头一律用当前
    /// 会话现值组装，不读 blob。
    private static var baselineHeaders: [String: String]? {
        guard let blob = Data(base64Encoded: baselineSessionB64),
              let obj = try? JSONSerialization.jsonObject(with: blob) as? [String: Any],
              let headers = obj["headers"] as? [String: String] else { return nil }
        return headers
    }

    /// 基准 VCK 令牌（完整头值，含 "Bearer " 前缀；内层 exp
    /// 2027-05-28）。探针全程携带，op 00 下发新值时换用新值。
    static var baselineAuthorization: String? { baselineHeaders?["authorization"] }
    private static var baselineCookie: String? { baselineHeaders?["cookie"] }
    /// 自检展示用：基准 authorization 头值长度（不含明文）。
    static var baselineAuthorizationLength: Int { baselineAuthorization?.count ?? 0 }

    private static let endpoint = "https://cloudrivechery.mychery.com/cheryAppData/DKtrans/business"
    private static let aesKey = "1234567887654321"
    private static let taUUID = "AABBCCDDAABBCCDDEEFF200000000020"

    // MARK: - 全新设备身份（进程内单例，两探针共用同一把）

    final class Identity {
        let deviceId: String
        let teeUUID: String
        let ecPrivateKey: SecKey
        let ecPoint: Data // 65 字节未压缩点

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
            ecPrivateKey = ecPriv
            ecPoint = point
        }
    }

    private static var cachedIdentity: Identity?
    static var identity: Identity? {
        if cachedIdentity == nil { cachedIdentity = Identity() }
        return cachedIdentity
    }

    private static func makeKey(type: CFString, bits: Int) -> SecKey? {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: type,
            kSecAttrKeySizeInBits as String: bits,
        ]
        return SecKeyCreateRandomKey(attrs as CFDictionary, nil)
    }

    // MARK: - 探针主流程：op 00 → op 01 → op 62

    /// 以指定 appId 跑完整领证链，返回全量文本（含每步原始响应）。
    static func runProbe(appId: String, label: String, session: Session) async -> String {
        guard let id = identity else { return "ERROR: 全新设备身份生成失败（密钥生成失败）" }
        var out = "==== 探针 \(label) ====\nappId: \(appId)\ndeviceId: \(id.deviceId)\nvin: \(session.vin)\n"

        // 前置步：sdkAuth 现场铸造会话（v213 新增，构造提取自星粉
        // 宿主类 a/h）。铸出的 aesMaterial 作 DKtrans 三步的
        // authorization；借来的基准 VCK 令牌已默认停用（见类头注）。
        let minted = await runSdkAuth(session: session)

        // 自检（只出元信息，绝不输出令牌明文）：截图判读时先看这段
        out += "--- 自检 ---\n"
        out += "app-token: NTSP + sdkToken（当前会话 getTspSdkToken），sdkToken 长度 \(session.sdkToken.count)，sdkExpire: \(session.sdkExpire)\n"
        if let m = minted.aesMaterial {
            out += "authorization: sdkAuth 现铸 aesMaterial（来源 sdkAuth 解密会话，无 Bearer 前缀），长度 \(m.count)\n"
        } else {
            out += "authorization: 无（sdkAuth 未铸出会话材料，见下方 sdkAuth 原始响应；本链不带 authorization，与 v211 同口径）\n"
        }
        out += "sdkBinding: Base64(SHA-256(sdkToken))，长度 \(sdkBinding(session: session).count)（sdkAuth 侧会话绑定口径，仅自检展示）\n"
        out += "基准 VCK 令牌: 已停用（v213 起默认不走，baselineEnabled=false）\n"
        out += "deviceId/teeUUID: 本次运行全新生成（仅内存）\n"
        out += "\n--- sdkAuth 现铸（前置步） ---\n" + minted.text
        let model = deviceModel()
        let system = UIDevice.current.systemVersion

        // op 00：用现铸 authorization 刷新/换取 DKtrans Authorization；
        // 响应头下发新值则后续换用新值，未下发则沿用现铸值
        // （baselineEnabled=true 时恢复 v212 口径：全程带基准令牌）
        var auth: String? = baselineEnabled ? baselineAuthorization : minted.aesMaterial
        let p00 = orderedJSON([
            ("deviceId", id.deviceId), ("system", system), ("taUUID", taUUID),
            ("mobileNo", session.phone), ("userid", session.dtspId),
            ("model", model), ("brand", "iPhone"), ("teeUUID", id.teeUUID),
        ])
        let r00 = await send(op: "00", appId: appId, plainParams: p00,
                             session: session, deviceId: id.deviceId, authorization: auth)
        out += "\n--- op 00 requestAccessToken ---\n" + r00.text
        if let a = r00.authorizationFromHeader {
            auth = a.lowercased().hasPrefix("bearer ") ? a : "Bearer " + a
            out += "\n[op 00 已下发新 Authorization，后续请求改用新值]"
        } else if auth != nil {
            out += "\n[op 00 未下发新 Authorization，后续请求沿用 sdkAuth 现铸 authorization]"
        } else {
            out += "\n[op 00 未下发新 Authorization，后续请求不带 authorization]"
        }

        // op 01：新建钥匙记录（响应 resData 含服务端分配的 keyId）
        let p01 = orderedJSON([
            ("brand", "iPhone"), ("deviceId", id.deviceId), ("model", model),
            ("system", system), ("taUUID", taUUID), ("teeUUID", id.teeUUID),
            ("vin", session.vin),
        ])
        let r01 = await send(op: "01", appId: appId, plainParams: p01,
                             session: session, deviceId: id.deviceId, authorization: auth)
        out += "\n--- op 01 enableVirtualkey（建记录） ---\n" + r01.text

        // op 62：申请签发（双 CSR + VIN）——本探针的判读步
        guard let dkCsr = buildCSR(cn: "DIGK.OWNR.\(id.deviceId.prefix(8)).\(session.vin).FFFFFFFFFFFF",
                                   identity: id),
              let vCsr = buildCSR(cn: "DIGK.FRND.\(id.deviceId.prefix(8)).\(session.vin).FFFFFFFFFFFF",
                                  identity: id) else {
            out += "\n--- op 62 issueKeyCertificate ---\nERROR: CSR 生成失败"
            return out
        }
        let p62 = orderedJSON([
            ("dkCsr", dkCsr), ("vinNo", session.vin), ("vCsr", vCsr),
        ])
        let r62 = await send(op: "62", appId: appId, plainParams: p62,
                             session: session, deviceId: id.deviceId, authorization: auth)
        out += "\n--- op 62 issueKeyCertificate（签发） ---\n" + r62.text
        return out
    }

    // MARK: - 单次调用

    private struct CallResult {
        var text: String
        var authorizationFromHeader: String?
    }

    private static func send(op: String, appId: String, plainParams: String,
                             session: Session, deviceId: String,
                             authorization: String?) async -> CallResult {
        guard let paramsData = plainParams.data(using: .utf8),
              let ct = aesCrypt(data: paramsData, operation: CCOperation(kCCEncrypt)) else {
            return CallResult(text: "ERROR: parameters 加密失败", authorizationFromHeader: nil)
        }
        let paramsHex = hexUpper(ct)
        let date = todayString()
        var headers: [String: String] = [
            "appid": appId,
            "app-token": "NTSP" + session.sdkToken,
            "x-ingeek-sdk-version": "CHERY-3.0.11",
            "x-ingeek-userid": session.dtspId,
            "x-ingeek-color": "orange",
            "x-ingeek-rootid": "default-\(session.dtspId)-498867-0",
            "companyid": "1",
            "x-ingeek-deviceid": deviceId,
            "accept-language": "zh-CN,zh-Hans;q=0.9",
            "user-agent": "ingeek.vck",
            "x-ingeek-date": date,
            "signature": signature(appId: appId, operation: op, parametersHex: paramsHex, date: date),
            "accept": "*/*",
            "content-type": "application/json",
        ]
        guard let nonce = makeNonce() else {
            return CallResult(text: "ERROR: Nonce 生成失败", authorizationFromHeader: nil)
        }
        headers["nonce"] = nonce
        if let authorization { headers["authorization"] = authorization }
        // 抓包基准的 WAF cookie 属于借来会话的一部分，v213 随基准
        // 令牌一并默认停用（baselineEnabled=true 时才按 v212 带回）
        if baselineEnabled, let cookie = baselineCookie { headers["cookie"] = cookie }

        let bodyObj: [String: Any] = [
            "operation": op,
            "publicData": ["userid": session.dtspId, "mobileNo": session.phone],
            "parameters": paramsHex,
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj),
              let url = URL(string: endpoint) else {
            return CallResult(text: "ERROR: 请求体组装失败", authorizationFromHeader: nil)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = bodyData
        do {
            let (respData, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return CallResult(text: "ERROR: 非 HTTP 响应", authorizationFromHeader: nil)
            }
            var out = "STATUS: \(http.statusCode)\n--- HEADERS ---\n"
            for (k, v) in http.allHeaderFields.sorted(by: { String(describing: $0.key) < String(describing: $1.key) }) {
                out += "\(k): \(v)\n"
            }
            let bodyStr = String(data: respData, encoding: .utf8) ?? "<非 UTF-8, \(respData.count) B>"
            out += "--- BODY ---\n" + bodyStr
            if let plain = decryptResData(fromBody: bodyStr) {
                out += "\n--- resData 明文 ---\n" + plain
            }
            var authFromHeader: String?
            for (k, v) in http.allHeaderFields where String(describing: k).lowercased() == "authorization" {
                authFromHeader = String(describing: v)
            }
            return CallResult(text: out, authorizationFromHeader: authFromHeader)
        } catch {
            return CallResult(text: "ERROR: \(error.localizedDescription)", authorizationFromHeader: nil)
        }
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

    // MARK: - 公式件（与 DkLive 逐项一致）

    private static func todayString() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyyMMdd"
        return f.string(from: Date())
    }

    private static func signature(appId: String, operation op: String, parametersHex: String, date: String) -> String {
        let sk = sha256HexUpper(appId)
        return sha256HexUpper("operation=\(op)&parameters=\(parametersHex)&secretKey=\(sk)&date=\(date)")
    }

    private static func makeNonce() -> String? {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var rng = SystemRandomNumberGenerator()
        let plain = String((0..<32).map { _ in alphabet.randomElement(using: &rng)! })
        guard let ct = aesCrypt(data: Data(plain.utf8), operation: CCOperation(kCCEncrypt)) else { return nil }
        return hexUpper(ct)
    }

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

    private static func sha256HexUpper(_ s: String) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let d = Data(s.utf8)
        d.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(d.count), &digest) }
        return digest.map { String(format: "%02X", $0) }.joined()
    }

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

    // MARK: - sdkAuth 现铸（v213 前置步；构造提取自星粉宿主类 a/h）
    //
    // 提取出处（classes.dex，静态反汇编实证）：
    // · 调用门 a/h.a0：仅当渠道字段 c==2 且车辆 platform==2（STSP
    //   车）才走；先查缓存 'stsp_session'（sdkBinding 匹配 +
    //   expiresAt > now+120s + userId/aesMaterial 非空才复用）。
    // · sdkBinding = Base64(NoWrap, SHA-256(sdk_token 的 UTF-8))。
    // · body 明文 JSON（a0 组装）：{userId, phoneSn, osType, osVersion,
    //   deviceToken:""}——userId 取 NTSP 身份（会话 ntspUserId 或
    //   E() 从 sdk_token 的 JWT payload.user_name.userId 解出；本
    //   App 对应 session.asdId）；osType="ANDROID"、osVersion=
    //   SDK_INT（整数）。本探针在 iOS 上如实填 IOS / 系统版本串、
    //   phoneSn 填本次全新 deviceId（宿主侧字段，iOS 无对应物）。
    // · 信封 a/h.b0（配置取自 protocol.json 的 exeed{}）：TreeMap
    //   {apiCode:"v1/appKey/sdkAuth", appId:stspAppId, body, randomstr:
    //   UUID, timestamp:"yyyyMMddHHmmss"(Asia/Shanghai), transationid:
    //   stspAppId+timestamp+%08d 随机} → sign = a/n1.n(map, stspSecret)
    //   = UPPER(Base64(SHA-256(按 key 升序 k=v& 拼接（跳过 sign 与
    //   空值、value 先 trim）+ "secretKey=<secret>")))——与 A 线
    //   cloudrive sign 同族公式。注意：签名对明文 body 计算，其后
    //   body 才被替换为密文（b0 @00f3 先签、@010e 后加密）。
    // · body 密文 = Base64(RSA/ECB/PKCS1Padding 以 stspPublicKey
    //   加密 body 明文)（a/n1.t 由 Base64 SPKI 构造公钥）。
    // · 请求头（a/i1.d）：Access_token、channelCode、X-BIZ-BRAND 等
    //   （Access_token 的确切取值寄存器来源被混淆遮蔽，本探针填
    //   当前会话 accessToken；channelCode 填 "chery"）。
    // · 执行 a/h.s：POST stspBaseUrl + path（stspModule=/app-vehicle
    //   与 path 前缀同为 /app-vehicle，URL 拼接口径取 base+path）。
    // · 响应（a0 解析）：{errorCode:"200", body:"<Base64>"} → Base64
    //   解码（长度须为 256 的倍数、≤16384）→ RSA/ECB/PKCS1Padding
    //   以 stspPublicKey 公钥恢复（服务端私钥加密）逐 256B 块 →
    //   UTF-8 JSON {userId, aesKey(≤256 字符), aesMaterial(≤4096
    //   字符)} → 落盘会话 {userId, aesMaterial, sdkBinding,
    //   expiresAt = now + 1,200,000ms}。
    // · appId 口径：sdkAuth 的 appId 槽位是 stspAppId（202559382883084599，
    //   与 stspSecret 配对签名），不是 DKtrans 的两个 appId——故
    //   A/B 两条探针共用同一次现铸（铸造在 runProbe 内、每条探针
    //   各铸一次），单变量仍只落在 DKtrans appId 上。protocol.json
    //   的 ingeekAppId(9b1668a095ad05c7) 是 Ingeek SDK 初始化 appId、
    //   sdkConfig 快照的 9e8213d97817eb44 是 M36T 车辆配置 appId，
    //   均不是 sdkAuth 的参数。

    struct MintedSession {
        var text: String
        var aesMaterial: String?
        var userId: String?
    }

    private enum StspAuth {
        static let appId = "202559382883084599"
        static let secret = "t4z2qdut6z5qs6qpkibnk415qa0xy8rh0k2ydwxu5blyr8sfwg90vhtq4cs9ugz1"
        static let publicKeyB64 = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAup00Mu+ZQfjkDt44y6+MGvsbziyVOFF608hTSZtDRefLF35ghotxhZCqUfO39GBbmQtCUJt1qBAgsO8docZ2j1TV9o+3DmTcU0tetb5yDnuvBkDwbJ42UPfVA6F6Vn4I3k7QQoEl+PWJ+BhFYFckaqej2nD89ASOHKuT4EE6iSmpsSSTYpSQBp83SEgUJPoC2GhZ51YHm7Cv9AqwuIS6Af+L4tF8pKu9QvWjCpVxeG/nMzfGFXGVuV6odV1a1/CcJ9wG6M7e8W5AIoaWXa0Ua7i8ea/6u8G3S9sZ9PUBaMjkoZLtu52C6D1wSfzixJJYmHoLajG9A9nYel26RcttXwIDAQAB"
        static let url = "https://jetour.mychery.com:86/app-vehicle/v1/appKey/sdkAuth"
        static let apiCode = "v1/appKey/sdkAuth"
    }

    /// sdkBinding（a/h.a0 口径）：Base64(SHA-256(sdk_token UTF-8))
    static func sdkBinding(session: Session) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let d = Data(session.sdkToken.utf8)
        d.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(d.count), &digest) }
        return Data(digest).base64EncodedString()
    }

    private static func stspTimestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyyMMddHHmmss"
        return f.string(from: Date())
    }

    /// a/n1.n 签名：升序 k=v&（跳过 sign/空值、value trim）+
    /// "secretKey=<secret>" → UPPER(Base64(SHA-256))
    private static func stspSign(params: [(String, String)], secret: String) -> String {
        var msg = ""
        for (k, v) in params.filter({ $0.0.lowercased() != "sign" && !$0.1.isEmpty })
                            .sorted(by: { $0.0 < $1.0 }) {
            msg += "\(k)=\(v.trimmingCharacters(in: .whitespaces))&"
        }
        msg += "secretKey=\(secret)"
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let d = Data(msg.utf8)
        d.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(d.count), &digest) }
        return Data(digest).base64EncodedString().uppercased()
    }

    /// 跑一次 sdkAuth 现铸，返回全量回显文本 + 解出的会话材料。
    static func runSdkAuth(session: Session) async -> MintedSession {
        var text = "POST \(StspAuth.url)\n"
        let ts = stspTimestamp()
        let randomstr = UUID().uuidString.lowercased()
        let rand8 = String(format: "%08d", Int.random(in: 0..<100_000_000))
        let transationid = StspAuth.appId + ts + rand8
        // body 明文字段序按 a0 组装序：userId, phoneSn, osType, osVersion, deviceToken
        let bodyPlain = "{\"userId\":\"\(session.asdId)\",\"phoneSn\":\"\(identity?.deviceId ?? "")\","
            + "\"osType\":\"IOS\",\"osVersion\":\"\(UIDevice.current.systemVersion)\",\"deviceToken\":\"\"}"
        guard let bodyEnc = rsaPublicEncrypt(Data(bodyPlain.utf8), spkiB64: StspAuth.publicKeyB64) else {
            return MintedSession(text: text + "ERROR: sdkAuth body RSA 加密失败", aesMaterial: nil, userId: nil)
        }
        let bodyB64 = bodyEnc.base64EncodedString()
        // 签名对明文 body 计算（b0 口径），其后 body 换密文发出
        let sign = stspSign(params: [
            ("apiCode", StspAuth.apiCode), ("appId", StspAuth.appId), ("body", bodyPlain),
            ("randomstr", randomstr), ("timestamp", ts), ("transationid", transationid),
        ], secret: StspAuth.secret)
        let reqBody = orderedJSON([
            ("apiCode", StspAuth.apiCode), ("appId", StspAuth.appId), ("body", bodyB64),
            ("randomstr", randomstr), ("sign", sign), ("timestamp", ts), ("transationid", transationid),
        ])
        text += "请求参数: apiCode=\(StspAuth.apiCode), appId=\(StspAuth.appId), timestamp=\(ts), transationid=\(transationid)\n"
        text += "randomstr=\(randomstr), sign 长度 \(sign.count), body 密文 Base64 长度 \(bodyB64.count)\n"
        guard let url = URL(string: StspAuth.url) else {
            return MintedSession(text: text + "ERROR: URL 组装失败", aesMaterial: nil, userId: nil)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(session.accessToken, forHTTPHeaderField: "Access_token")
        req.setValue("chery", forHTTPHeaderField: "channelCode")
        req.httpBody = Data(reqBody.utf8)
        do {
            let (respData, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return MintedSession(text: text + "ERROR: 非 HTTP 响应", aesMaterial: nil, userId: nil)
            }
            text += "STATUS: \(http.statusCode)\n--- BODY ---\n"
            let bodyStr = String(data: respData, encoding: .utf8) ?? "<非 UTF-8, \(respData.count) B>"
            text += bodyStr
            guard let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any] else {
                return MintedSession(text: text + "\n[sdkAuth 响应不是 JSON 对象]", aesMaterial: nil, userId: nil)
            }
            let errCode = (obj["errorCode"] as? String) ?? (obj["errorCode"] as? NSNumber)?.stringValue ?? ""
            guard errCode == "200", let encB64 = obj["body"] as? String,
                  let encData = Data(base64Encoded: encB64) else {
                text += "\n[sdkAuth 未成功：errorCode=\(errCode.isEmpty ? "<缺失>" : errCode)，或 body 字段缺失]"
                return MintedSession(text: text, aesMaterial: nil, userId: nil)
            }
            guard let plain = rsaPublicRecover(encData, spkiB64: StspAuth.publicKeyB64),
                  let plainStr = String(data: plain, encoding: .utf8),
                  let sessObj = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
                text += "\n[sdkAuth 响应 body 公钥恢复/解密失败]"
                return MintedSession(text: text, aesMaterial: nil, userId: nil)
            }
            text += "\n--- sdkAuth 解密后会话 ---\n" + plainStr
            return MintedSession(text: text,
                                 aesMaterial: sessObj["aesMaterial"] as? String,
                                 userId: sessObj["userId"] as? String)
        } catch {
            return MintedSession(text: text + "ERROR: \(error.localizedDescription)", aesMaterial: nil, userId: nil)
        }
    }

    // MARK: - RSA 公钥运算（sdkAuth 用）

    /// 公钥加密（PKCS#1 v1.5 type-2 填充，分块 k-11）——与公钥恢复
    /// 共用 BigUInt 模幂（SecKeyCreateEncryptedBlock 在当前 SDK
    /// 不可见，v213 首构建实证，故不走 SecKey）。
    private static func rsaPublicEncrypt(_ data: Data, spkiB64: String) -> Data? {
        guard let spki = Data(base64Encoded: spkiB64),
              let pkcs1 = rsaPKCS1FromSPKI(spki),
              let (n, e) = rsaModulusExponent(pkcs1: pkcs1) else { return nil }
        let k = (n.bitLength + 7) / 8
        guard k > 11 else { return nil }
        var out = Data()
        var off = 0
        while off < data.count {
            let chunk = min(k - 11, data.count - off)
            let psLen = k - chunk - 3
            var ps = [UInt8](repeating: 0, count: psLen)
            let filled = ps.withUnsafeMutableBytes { ptr -> Bool in
                guard SecRandomCopyBytes(kSecRandomDefault, psLen, ptr.baseAddress!) == errSecSuccess else { return false }
                return true
            }
            guard filled else { return nil }
            for i in ps.indices where ps[i] == 0 { ps[i] = 0xA5 }
            var block = [UInt8](repeating: 0, count: k)
            block[1] = 0x02
            for (i, byte) in ps.enumerated() { block[2 + i] = byte }
            block[2 + psLen] = 0x00
            for (j, byte) in data.subdata(in: off..<(off + chunk)).enumerated() {
                block[3 + psLen + j] = byte
            }
            let c = BigUInt.modExp(BigUInt(dataBE: Data(block)), e, n)
            guard let ct = c.toDataBE(length: k) else { return nil }
            out += ct
            off += chunk
        }
        return out
    }

    /// 公钥恢复（服务端私钥加密 → 公钥解出）：Security 框架不提供
    /// 公钥解密，手动 BigUInt 模幂 + PKCS#1 v1.5 type-1 去填充，
    /// 逐 256B 块（与 a0 的块循环同口径）。
    private static func rsaPublicRecover(_ data: Data, spkiB64: String) -> Data? {
        guard let spki = Data(base64Encoded: spkiB64),
              let pkcs1 = rsaPKCS1FromSPKI(spki),
              let (n, e) = rsaModulusExponent(pkcs1: pkcs1) else { return nil }
        let k = (n.bitLength + 7) / 8
        guard k > 0, data.count % k == 0 else { return nil }
        var out = Data()
        var off = 0
        while off < data.count {
            let block = data.subdata(in: off..<(off + k))
            let m = BigUInt.modExp(BigUInt(dataBE: block), e, n)
            guard let blockBytes = m.toDataBE(length: k),
                  let plain = pkcs1Unpad(blockBytes) else { return nil }
            out += plain
            off += k
        }
        return out
    }

    /// PKCS#1 v1.5 去填充：00 || BT(01/02) || PS || 00 || D
    private static func pkcs1Unpad(_ block: Data) -> Data? {
        let b = [UInt8](block)
        guard b.count > 11, b[0] == 0x00, b[1] == 0x01 || b[1] == 0x02 else { return nil }
        var i = 2
        if b[1] == 0x01 { while i < b.count && b[i] == 0xFF { i += 1 } }
        else { while i < b.count && b[i] != 0x00 { i += 1 } }
        guard i < b.count, b[i] == 0x00, i >= 10 else { return nil }
        return Data(b[(i + 1)...])
    }

    /// SPKI(DER) → PKCS#1 RSAPublicKey(DER)：外层 SEQ{ SEQ(alg), BITSTRING(00||pkcs1) }
    private static func rsaPKCS1FromSPKI(_ spki: Data) -> Data? {
        var r = DERReader(bytes: [UInt8](spki))
        guard let outer = r.readTLV(), outer.tag == 0x30 else { return nil }
        var inner = DERReader(bytes: outer.content)
        guard let _ = inner.readTLV() else { return nil } // alg SEQ
        guard let bits = inner.readTLV(), bits.tag == 0x03,
              bits.content.first == 0x00 else { return nil }
        return Data(bits.content.dropFirst())
    }

    /// PKCS#1 RSAPublicKey → (modulus, exponent)：SEQ{ INTEGER n, INTEGER e }
    private static func rsaModulusExponent(pkcs1: Data) -> (BigUInt, BigUInt)? {
        var r = DERReader(bytes: [UInt8](pkcs1))
        guard let seq = r.readTLV(), seq.tag == 0x30 else { return nil }
        var inner = DERReader(bytes: seq.content)
        guard let nTLV = inner.readTLV(), nTLV.tag == 0x02,
              let eTLV = inner.readTLV(), eTLV.tag == 0x02 else { return nil }
        return (BigUInt(dataBE: Data(nTLV.content)), BigUInt(dataBE: Data(eTLV.content)))
    }

    /// 极简 DER TLV 读取器（sdkAuth 的 RSA 材料解析用）
    private struct DERReader {
        var bytes: [UInt8]
        var pos = 0
        mutating func readTLV() -> (tag: UInt8, content: [UInt8])? {
            guard pos + 2 <= bytes.count else { return nil }
            let tag = bytes[pos]; pos += 1
            var len = Int(bytes[pos]); pos += 1
            if len & 0x80 != 0 {
                let nb = len & 0x7F
                guard nb >= 1, nb <= 4, pos + nb <= bytes.count else { return nil }
                len = 0
                for _ in 0..<nb { len = (len << 8) | Int(bytes[pos]); pos += 1 }
            }
            guard pos + len <= bytes.count else { return nil }
            let content = Array(bytes[pos..<(pos + len)])
            pos += len
            return (tag, content)
        }
    }

    /// 大整数（小端 [UInt32]）：只做 RSA 公钥模幂所需的
    /// mul/divmod（长除法）/modExp，2048 位规模足够快。
    private struct BigUInt {
        var limbs: [UInt32]
        init() { limbs = [0] }
        init(limbs: [UInt32]) { self.limbs = limbs.isEmpty ? [0] : limbs; trim() }
        init(dataBE: Data) {
            var ls: [UInt32] = []
            var acc: UInt32 = 0
            var nbits = 0
            for byte in dataBE.reversed() {
                acc |= UInt32(byte) << nbits
                nbits += 8
                if nbits == 32 { ls.append(acc); acc = 0; nbits = 0 }
            }
            if nbits > 0 { ls.append(acc) }
            limbs = ls.isEmpty ? [0] : ls
            trim()
        }
        mutating func trim() { while limbs.count > 1 && limbs.last == 0 { limbs.removeLast() } }
        var isZero: Bool { limbs.allSatisfy { $0 == 0 } }
        var bitLength: Int {
            guard let top = limbs.last, top != 0 else { return 0 }
            return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
        }
        func bit(_ i: Int) -> Bool {
            let w = i / 32
            guard w < limbs.count else { return false }
            return (limbs[w] >> (i % 32)) & 1 == 1
        }
        mutating func setBit(_ i: Int) {
            let w = i / 32
            while limbs.count <= w { limbs.append(0) }
            limbs[w] |= UInt32(1) << (i % 32)
        }
        mutating func shl1() {
            var carry: UInt32 = 0
            for i in limbs.indices {
                let c = limbs[i] >> 31
                limbs[i] = (limbs[i] << 1) | carry
                carry = c
            }
            if carry != 0 { limbs.append(carry) }
        }
        static func compare(_ a: BigUInt, _ b: BigUInt) -> Int {
            if a.limbs.count != b.limbs.count { return a.limbs.count < b.limbs.count ? -1 : 1 }
            var i = a.limbs.count - 1
            while i >= 0 {
                if a.limbs[i] != b.limbs[i] { return a.limbs[i] < b.limbs[i] ? -1 : 1 }
                i -= 1
            }
            return 0
        }
        static func sub(_ a: BigUInt, _ b: BigUInt) -> BigUInt { // 需 a >= b
            var out = [UInt32](repeating: 0, count: a.limbs.count)
            var borrow = false
            for i in a.limbs.indices {
                let bv = i < b.limbs.count ? b.limbs[i] : 0
                let (d1, o1) = a.limbs[i].subtractingReportingOverflow(bv)
                let (d2, o2) = d1.subtractingReportingOverflow(borrow ? 1 : 0)
                out[i] = d2
                borrow = o1 || o2
            }
            return BigUInt(limbs: out)
        }
        static func mul(_ a: BigUInt, _ b: BigUInt) -> BigUInt {
            if a.isZero || b.isZero { return BigUInt() }
            var out = [UInt32](repeating: 0, count: a.limbs.count + b.limbs.count)
            for i in a.limbs.indices {
                var carry: UInt64 = 0
                let av = UInt64(a.limbs[i])
                for j in b.limbs.indices {
                    let t = av * UInt64(b.limbs[j]) + UInt64(out[i + j]) + carry
                    out[i + j] = UInt32(truncatingIfNeeded: t)
                    carry = t >> 32
                }
                var k = i + b.limbs.count
                while carry != 0 {
                    let t = UInt64(out[k]) + carry
                    out[k] = UInt32(truncatingIfNeeded: t)
                    carry = t >> 32
                    k += 1
                }
            }
            return BigUInt(limbs: out)
        }
        static func divmod(_ a: BigUInt, _ m: BigUInt) -> (q: BigUInt, r: BigUInt) {
            if compare(a, m) < 0 { return (BigUInt(), a) }
            var q = BigUInt()
            var r = BigUInt()
            var i = a.bitLength - 1
            while i >= 0 {
                r.shl1()
                if a.bit(i) { r.limbs[0] |= 1 }
                if compare(r, m) >= 0 {
                    r = sub(r, m)
                    q.setBit(i)
                }
                i -= 1
            }
            q.trim(); r.trim()
            return (q, r)
        }
        static func mulmod(_ a: BigUInt, _ b: BigUInt, _ m: BigUInt) -> BigUInt {
            divmod(mul(a, b), m).r
        }
        static func modExp(_ base: BigUInt, _ e: BigUInt, _ m: BigUInt) -> BigUInt {
            var result = BigUInt(limbs: [1])
            let b = divmod(base, m).r
            let bits = e.bitLength
            var i = bits - 1
            while i >= 0 {
                result = mulmod(result, result, m)
                if e.bit(i) { result = mulmod(result, b, m) }
                i -= 1
            }
            return result
        }
        func toDataBE(length: Int) -> Data? {
            var be = Data()
            for limb in limbs.reversed() {
                be.append(UInt8((limb >> 24) & 0xFF))
                be.append(UInt8((limb >> 16) & 0xFF))
                be.append(UInt8((limb >> 8) & 0xFF))
                be.append(UInt8(limb & 0xFF))
            }
            while be.count > length && be.first == 0 { be.removeFirst() }
            guard be.count <= length else { return nil }
            if be.count < length { be = Data(repeating: 0, count: length - be.count) + be }
            return be
        }
    }
}
