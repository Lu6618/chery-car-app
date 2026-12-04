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
enum DkProbe {
    static let appIdXingfen = "9e8213d97817eb44"
    static let appIdOfficial = "cb54653a1e3d6f6e"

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
        let model = deviceModel()
        let system = UIDevice.current.systemVersion

        // op 00：引导步，取 VCK Authorization（响应头下发，SDK 后续复用）
        let p00 = orderedJSON([
            ("deviceId", id.deviceId), ("system", system), ("taUUID", taUUID),
            ("mobileNo", session.phone), ("userid", session.dtspId),
            ("model", model), ("brand", "iPhone"), ("teeUUID", id.teeUUID),
        ])
        let r00 = await send(op: "00", appId: appId, plainParams: p00,
                             session: session, deviceId: id.deviceId, authorization: nil)
        out += "\n--- op 00 requestAccessToken ---\n" + r00.text
        var auth = r00.authorizationFromHeader
        if let a = auth {
            out += "\n[op 00 已下发 Authorization，已带入后续请求]"
            if !a.lowercased().hasPrefix("bearer ") { auth = "Bearer " + a }
        } else {
            out += "\n[op 00 未下发 Authorization，后续请求不带该头]"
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
}
