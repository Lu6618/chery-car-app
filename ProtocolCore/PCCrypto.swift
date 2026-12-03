import Foundation
import CryptoKit
import Security
import CommonCrypto

/// ProtocolCore 加密原语（v189，双 target 共用一份）：
/// - Lion 头签名：UPPER(Base64(HMAC-SHA256(key, msg)))
/// - Vck 信封签名在服务端（/v1/sign），本地不算
/// - PIN 加密：RSA/ECB/PKCS1Padding（与官方 App 一致）
/// v190 补第二步三通道原语：Zhiyun PIN 的 SHA-256 小写 hex、
/// Stsp 的 MD5 / AES-ECB、Qq 的 MD5 大写 hex / AES-CBC
enum PCCrypto {
    static func hmacSHA256Base64Upper(key: String, message: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data(message.utf8),
            using: SymmetricKey(data: Data(key.utf8)))
        return Data(mac).base64EncodedString().uppercased()
    }

    static func sha256Base64Upper(_ message: String) -> String {
        let digest = SHA256.hash(data: Data(message.utf8))
        return Data(digest).base64EncodedString().uppercased()
    }

    /// SHA-256 小写 hex（v190，Zhiyun hashZhiyunPin：PIN 的
    /// UTF-8 字节逐字节两位零填充小写十六进制）
    static func sha256HexLower(_ message: String) -> String {
        SHA256.hash(data: Data(message.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// SHA-256 原始摘要字节（Stsp sign 的拼接哈希用）
    static func sha256Data(_ message: String) -> Data {
        Data(SHA256.hash(data: Data(message.utf8)))
    }

    /// MD5 十六进制（v190：Stsp deriveAesKey 取 hex 的
    /// substring(8,24)；Qq sign 取大写 hex）
    static func md5Hex(_ data: Data, upper: Bool = false) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { ptr in
            _ = CC_MD5(ptr.baseAddress, CC_LONG(data.count), &digest)
        }
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return upper ? hex.uppercased() : hex
    }

    // MARK: - AES（CommonCrypto；Stsp ECB / Qq CBC，PKCS7）

    /// AES/ECB/PKCS5Padding 加密 → Base64（Stsp 请求体）
    static func aesECBEncryptBase64(_ plaintext: String, key: Data) -> String? {
        aesCrypt(operation: kCCEncrypt, algorithm: kCCAlgorithmAES, options: kCCOptionECBMode | kCCOptionPKCS7Padding,
                 key: key, iv: nil, data: Data(plaintext.utf8))?.base64EncodedString()
    }

    /// AES/ECB/PKCS5Padding 解密（Stsp 回包 body）
    static func aesECBDecryptBase64(_ cipherBase64: String, key: Data) -> String? {
        guard let cipher = Data(base64Encoded: cipherBase64),
              let plain = aesCrypt(operation: kCCDecrypt, algorithm: kCCAlgorithmAES,
                                   options: kCCOptionECBMode | kCCOptionPKCS7Padding,
                                   key: key, iv: nil, data: cipher) else { return nil }
        return String(data: plain, encoding: .utf8)
    }

    /// AES/CBC/PKCS5Padding 加密 → Base64（Qq 字段加密）
    static func aesCBCEncryptBase64(_ plaintext: String, key: Data, iv: Data) -> String? {
        aesCrypt(operation: kCCEncrypt, algorithm: kCCAlgorithmAES, options: kCCOptionPKCS7Padding,
                 key: key, iv: iv, data: Data(plaintext.utf8))?.base64EncodedString()
    }

    /// AES/CBC/PKCS5Padding 解密（Qq 回包，预留对称口）
    static func aesCBCDecryptBase64(_ cipherBase64: String, key: Data, iv: Data) -> String? {
        guard let cipher = Data(base64Encoded: cipherBase64),
              let plain = aesCrypt(operation: kCCDecrypt, algorithm: kCCAlgorithmAES, options: kCCOptionPKCS7Padding,
                                   key: key, iv: iv, data: cipher) else { return nil }
        return String(data: plain, encoding: .utf8)
    }

    private static func aesCrypt(operation: Int, algorithm: Int, options: Int,
                                 key: Data, iv: Data?, data: Data) -> Data? {
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var outLen = 0
        let status: CCCryptorStatus = key.withUnsafeBytes { keyPtr in
            data.withUnsafeBytes { dataPtr in
                out.withUnsafeMutableBytes { outPtr in
                    if let iv {
                        return iv.withUnsafeBytes { ivPtr in
                            CCCrypt(CCOperation(operation), CCAlgorithm(algorithm), CCOptions(options),
                                    keyPtr.baseAddress, key.count, ivPtr.baseAddress,
                                    dataPtr.baseAddress, data.count,
                                    outPtr.baseAddress, outCapacity, &outLen)
                        }
                    }
                    return CCCrypt(CCOperation(operation), CCAlgorithm(algorithm), CCOptions(options),
                                   keyPtr.baseAddress, key.count, nil,
                                   dataPtr.baseAddress, data.count,
                                   outPtr.baseAddress, outCapacity, &outLen)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.removeSubrange(outLen..<out.count)
        return out
    }

    /// n 位十六进制随机串
    static func randomHex(_ n: Int) -> String {
        let count = (n + 1) / 2
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(n))
    }

    /// 随机字母数字串（Vck requestId：32 位 [0-9A-Za-z]）
    static func randomId(_ n: Int = 32) -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return String(bytes.map { alphabet[Int($0) % alphabet.count] })
    }

    /// RSA/ECB/PKCS1Padding 加密：入参为 PEM 文本或裸 Base64
    /// 的 X.509 SPKI 公钥（他的 ControlPassword 口径：PEM 去
    /// 头尾与空白 → Base64 → SPKI DER），输出 Base64 密文
    static func rsaPkcs1EncryptBase64(publicKey: String, plaintext: String) -> String? {
        let b64 = publicKey
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let spki = Data(base64Encoded: b64),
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

    // MARK: - X.509 SPKI → PKCS#1 RSAPublicKey DER（与 App 侧 Crypto 同实现）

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
}
