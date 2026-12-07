import Foundation
import CryptoKit
import CommonCrypto

/// 蓝牙钥匙的纯算法层：不碰 CoreBluetooth，不碰网络，不发帧。
///
/// 这一层可以被单元测试直接钉死（向量见 BleKeyCore.vectors / 工程根目录 docs/vectors.json）：
/// - 后缀派生：SHA256(raw 6B) 前 6 字节 → 12 位大写 hex
/// - 配对码（type 2）：SHA256(SHA256(raw)) 前 4B ⊕ 广播前 4B，取 1/2/3 字节大端 24 位，
///   模 1_000_000，非零余数 < 100_000 时加 100_000；余数 0 属于原厂随机兜底 → 明确失败
/// - 填充：0x80 + 0x00（**不是 PKCS#7**）
/// - 数据帧：IV = AES-ECB(key, counter)，密文 = AES-CBC(pad80(明文))，
///   尾巴 16B = CMAC(key, counter ‖ 密文)
enum BleKeyCore {

    enum Failure: LocalizedError, Equatable {
        case badIdentifier
        case unsupportedType
        case shortAdvertisement
        case randomFallback
        case crypto(String)

        var errorDescription: String? {
            switch self {
            case .badIdentifier: return "原始蓝牙 ID 不是十二位十六进制"
            case .unsupportedType: return "当前只验证了配对类型 2"
            case .shortAdvertisement: return "广播数据不足 4 字节"
            case .randomFallback: return "本轮广播落入原厂随机兜底分支，不生成猜测码"
            case .crypto(let m): return m
            }
        }
    }

    struct PairCodeResult: Equatable {
        let value: Int
        let xor: [UInt8]
        let integer: Int
        let remainder: Int
        var text: String { String(format: "%06d", value) }
    }

    // MARK: - 十六进制

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func bytes(_ hex: String) -> Data? {
        let s = hex.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "0X", with: "")
        guard s.count % 2 == 0 else { return nil }
        var out = Data()
        var i = s.startIndex
        while i < s.endIndex {
            let next = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<next], radix: 16) else { return nil }
            out.append(b)
            i = next
        }
        return out
    }

    // MARK: - 身份

    /// 接受裸 hex / 六组冒号或连字符 MAC / 0x 前缀；非法输入一律 nil，不做修补。
    static func normalizeId(_ text: String) -> String? {
        guard text.unicodeScalars.allSatisfy({ $0.isASCII }) else { return nil }
        var v = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if v.hasPrefix("0X") { v.removeFirst(2) }
        if v.contains(":") || v.contains("-") {
            let sep: Character = v.contains(":") ? ":" : "-"
            let groups = v.split(separator: sep, omittingEmptySubsequences: false)
            guard groups.count == 6,
                  groups.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
            v = groups.joined()
        }
        guard v.count == 12, v.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        return v
    }

    /// 原始 ID → 车端广播名后缀（12 位大写 hex）。
    static func derivedSuffix(forRaw rawId: String) -> String? {
        guard let raw = normalizeId(rawId), let data = bytes(raw) else { return nil }
        let digest = SHA256.hash(data: data)
        return Data(digest.prefix(6)).map { String(format: "%02X", $0) }.joined()
    }

    /// 原始 ID 与广播名后缀是否自洽。不一致时扫到了也配不上。
    static func suffixMatches(rawId: String, advertisedSuffix: String) -> Bool {
        guard let expected = derivedSuffix(forRaw: rawId) else { return false }
        let given = normalizeId(advertisedSuffix) ?? advertisedSuffix.trimmingCharacters(in: .whitespaces).uppercased()
        return expected == given
    }

    // MARK: - 配对码

    static func pairCode(rawId: String, advertisement: Data, pairCodeType: Int) throws -> PairCodeResult {
        guard pairCodeType == 2 else { throw Failure.unsupportedType }
        guard let raw = normalizeId(rawId), let rawData = bytes(raw) else { throw Failure.badIdentifier }
        guard advertisement.count >= 4 else { throw Failure.shortAdvertisement }

        let first = SHA256.hash(data: rawData)
        let key = Array(SHA256.hash(data: Data(first)).prefix(4))
        let head = [UInt8](advertisement.prefix(4))
        let enc = (0..<4).map { head[$0] ^ key[$0] }
        let integer = (Int(enc[1]) << 16) | (Int(enc[2]) << 8) | Int(enc[3])
        let remainder = integer % 1_000_000
        guard remainder != 0 else { throw Failure.randomFallback }
        let value = remainder < 100_000 ? remainder + 100_000 : remainder
        return PairCodeResult(value: value, xor: enc, integer: integer, remainder: remainder)
    }

    /// 写码载荷：4 字节小端整数。只接受 100000…999999，绝不发 000000。
    static func littleEndian(_ text: String) -> Data? {
        guard text.count == 6, text.allSatisfy({ $0.isASCII && $0.isNumber }),
              let v = Int(text), (100_000...999_999).contains(v) else { return nil }
        var le = UInt32(v).littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }

    // MARK: - 填充

    static func pad80(_ data: Data) -> Data {
        var out = data
        out.append(0x80)
        while out.count % 16 != 0 { out.append(0x00) }
        return out
    }

    static func stripPad80(_ data: Data) -> Data? {
        guard let last = data.lastIndex(where: { $0 != 0x00 }) else { return nil }
        guard data[last] == 0x80 else { return nil }
        return data.prefix(upTo: last)
    }

    // MARK: - AES

    private static func aes(_ input: Data, key: Data, iv: Data?, encrypt: Bool, ecb: Bool) throws -> Data {
        guard !input.isEmpty else { return Data() }
        var out = Data(count: input.count + kCCBlockSizeAES128)
        var moved = 0
        let status = out.withUnsafeMutableBytes { outBuf -> CCCryptorStatus in
            input.withUnsafeBytes { inBuf -> CCCryptorStatus in
                key.withUnsafeBytes { keyBuf -> CCCryptorStatus in
                    let ivPtr = iv?.withUnsafeBytes { $0.baseAddress } ?? nil
                    return CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                                   CCAlgorithm(kCCAlgorithmAES),
                                   CCOptions(ecb ? kCCOptionECBMode : 0),
                                   keyBuf.baseAddress, key.count,
                                   ecb ? nil : ivPtr,
                                   inBuf.baseAddress, input.count,
                                   outBuf.baseAddress, outBuf.count, &moved)
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.crypto("AES 返回 \(status)") }
        out.removeSubrange(moved..<out.count)
        return out
    }

    static func aesCBC(_ input: Data, key: Data, iv: Data, encrypt: Bool) throws -> Data {
        try aes(input, key: key, iv: iv, encrypt: encrypt, ecb: false)
    }

    static func aesECB(_ input: Data, key: Data) throws -> Data {
        try aes(input, key: key, iv: nil, encrypt: true, ecb: true)
    }

    // MARK: - CMAC（RFC 4493）

    static func cmac(key: Data, message: Data) throws -> Data {
        let zero = Data(repeating: 0, count: 16)
        let l = try aesECB(zero, key: key)

        func shift(_ input: Data) -> Data {
            var out = [UInt8](repeating: 0, count: 16)
            var carry: UInt8 = 0
            for i in stride(from: 15, through: 0, by: -1) {
                let v = input[input.startIndex + i]
                out[i] = (v << 1) | carry
                carry = (v & 0x80) != 0 ? 1 : 0
            }
            if carry == 1 { out[15] ^= 0x87 }
            return Data(out)
        }

        let k1 = shift(l)
        let k2 = shift(k1)

        var blocks: [Data] = []
        var offset = 0
        let base = message.startIndex
        while offset < message.count {
            let end = min(offset + 16, message.count)
            blocks.append(Data(message[(base + offset)..<(base + end)]))
            offset = end
        }
        var last: Data
        if !message.isEmpty && message.count % 16 == 0 {
            last = blocks.removeLast()
            last = Data(zip(last, k1).map { $0 ^ $1 })
        } else {
            last = blocks.popLast() ?? Data()
            last.append(0x80)
            while last.count < 16 { last.append(0x00) }
            last = Data(zip(last, k2).map { $0 ^ $1 })
        }

        var state = zero
        for block in blocks + [last] {
            state = try aesECB(Data(zip(state, block).map { $0 ^ $1 }), key: key)
        }
        return state
    }

    // MARK: - 会话

    /// SHA256(serverRandom ‖ localRandom ‖ 00 00 00 01)，取 [16, 32)。
    static func sessionKey(serverRandom: Data, localRandom: Data) -> Data {
        var seed = serverRandom + localRandom
        seed.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        let digest = Data(SHA256.hash(data: seed))
        return digest.subdata(in: 16..<32)
    }

    /// 16 字节大端计数器加 n。
    static func advance(_ base: Data, by n: Int) -> Data? {
        guard base.count == 16, n >= 0 else { return nil }
        var bytes = [UInt8](base)
        for _ in 0..<n {
            var carry = true
            for i in (0..<16).reversed() {
                if !carry { break }
                let r = bytes[i].addingReportingOverflow(1)
                bytes[i] = r.partialValue
                carry = r.overflow
            }
            if carry { return nil }
        }
        return Data(bytes)
    }

    /// 封一帧上行：IV = ECB(key, counter+offset) → pad80 → CBC → CMAC(key, counter‖密文)。
    static func seal(key: Data, counter: Data, plaintext: Data, offset: Int = 1) throws -> Data {
        guard offset == 0 || offset == 1 else { throw Failure.crypto("偏移只支持 0/1") }
        guard let ctr = advance(counter, by: offset) else { throw Failure.crypto("发送计数器溢出") }
        let iv = try aesECB(ctr, key: key)
        let cipher = try aesCBC(pad80(plaintext), key: key, iv: iv, encrypt: true)
        let tag = try cmac(key: key, message: ctr + cipher)
        return cipher + tag
    }

    struct OpenResult { let offset: Int; let plain: Data }

    /// 解一帧下行：**只有 CMAC 对上才返回明文**，否则 nil（不许"猜明文"）。
    static func open(key: Data, seedCounter: Data, payload: Data) -> OpenResult? {
        guard payload.count >= 32, payload.count % 16 == 0 else { return nil }
        let cipher = payload.prefix(payload.count - 16)
        let tag = payload.suffix(16)
        for n in 0...8 {
            guard let ctr = advance(seedCounter, by: n),
                  let expect = try? cmac(key: key, message: ctr + cipher),
                  expect == tag,
                  let iv = try? aesECB(ctr, key: key),
                  let plain = try? aesCBC(cipher, key: key, iv: iv, encrypt: false),
                  let body = stripPad80(plain) else { continue }
            return OpenResult(offset: n, plain: body)
        }
        return nil
    }

    // MARK: - 帧

    struct Frame {
        let type: UInt8
        let cmd: UInt8
        let declaredLength: Int
        let messageId: UInt16
        let payload: Data

        var statusByte: UInt8? { payload.count >= 4 ? payload[payload.startIndex + 3] : nil }
    }

    static func encodeFrame(type: UInt8, cmd: UInt8, messageId: UInt16,
                            payload: Data, declaredLength: Int? = nil) -> Data {
        let len = UInt16(clamping: declaredLength ?? payload.count)
        var out = Data([type, cmd, UInt8(len >> 8), UInt8(len & 0xff),
                        UInt8(messageId >> 8), UInt8(messageId & 0xff)])
        out.append(payload)
        return out
    }

    static func parseFrame(_ data: Data) -> Frame? {
        guard data.count >= 6 else { return nil }
        let b = [UInt8](data)
        return Frame(type: b[0], cmd: b[1],
                     declaredLength: Int(b[2]) << 8 | Int(b[3]),
                     messageId: UInt16(b[4]) << 8 | UInt16(b[5]),
                     payload: Data(b[6...]))
    }

    /// 状态明文：`90 73 02 04 + 会话序号` 开头，后面 tag/len/value 的 TLV。
    static func describeStatus(_ plain: Data) -> String? {
        guard plain.count >= 16 else { return nil }
        let b = [UInt8](plain)
        var parts: [String] = []
        var i = 8
        while i + 1 < b.count {
            let tag = b[i], len = Int(b[i + 1]), start = i + 2
            guard start + len <= b.count else { break }
            let value = b[start..<(start + len)]
            let shown = len <= 4
                ? String(value.reduce(0) { ($0 << 8) | Int($1) })
                : value.map { String(format: "%02x", $0) }.joined()
            parts.append(String(format: "%02x=%@", tag, shown))
            i = start + len
        }
        return "头 \(hex(Data(b[0..<8])))  \(parts.joined(separator: " "))"
    }
}