import Foundation
import CryptoKit
import Security

/// 加密原语：与 Scripting 原型 crypto.ts 一一对应。
/// - sign 用 SHA-256（CryptoKit）
/// - PIN 加密用 RSA PKCS#1 v1.5（Security 框架），与官方 App 的 RSA/ECB/PKCS1Padding 一致
enum Crypto {

    /// UPPER(Base64(SHA256(utf8(msg)))) —— cloudrive 信封签名
    static func sha256Base64Upper(_ message: String) -> String {
        let digest = SHA256.hash(data: Data(message.utf8))
        return Data(digest).base64EncodedString().uppercased()
    }

    /// n 位十六进制随机串（与 TS randomHex 同语义：随机字节 → hex → 截断）
    static func randomHex(_ n: Int) -> String {
        let count = (n + 1) / 2
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(n))
    }

    /// RSA/ECB/PKCS1Padding 加密，输入为 Base64 的 X.509 SPKI 公钥，输出 Base64 密文
    static func rsaPkcs1EncryptBase64(publicKeyB64: String, plaintext: String) -> String? {
        guard let spki = Data(base64Encoded: publicKeyB64),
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

    // MARK: - X.509 SPKI → PKCS#1 RSAPublicKey DER
    // SecKeyCreateWithData 对 RSA 公钥要求 PKCS#1 格式，需剥掉 SPKI 外壳：
    // SPKI = SEQUENCE { SEQUENCE { OID, NULL }, BIT STRING { 0x00, RSAPublicKey } }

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
        // BIT STRING 内容首字节为未用位数（0），其后即 PKCS#1 RSAPublicKey
        return Data(bytes[(bits.contentStart + 1)..<bits.contentEnd])
    }
}
