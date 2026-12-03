import Foundation
import CryptoKit
import Security

/// ProtocolCore 加密原语（v189，双 target 共用一份）：
/// - Lion 头签名：UPPER(Base64(HMAC-SHA256(key, msg)))
/// - Vck 信封签名在服务端（/v1/sign），本地不算
/// - PIN 加密：RSA/ECB/PKCS1Padding（与官方 App 一致）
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
