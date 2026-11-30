import Foundation
import CommonCrypto

/// DKtrans 运行时签名版（v107）：parameters 密文与会话请求头沿用既有预构造请求（静态常量），
/// x-ingeek-date、Signature、Nonce 在点按时按点按当天（Asia/Shanghai）现算，不受预构造日期限制。
/// 公式与 ingeek-work/dktrans_build.py 逐项一致：
///   secretKey = UPPER_HEX(SHA-256("cb54653a1e3d6f6e"))
///   Signature = UPPER_HEX(SHA-256("operation=<op>&parameters=<大写hex>&secretKey=<sk>&date=<yyyyMMdd>"))
///   Nonce = AES-128-CBC 加密随机 32 字符（字母+数字）的大写 hex（96 字符）
///   parameters / resData: AES-128-CBC + PKCS7，key = ASCII "1234567887654321"，IV = 16 字节 0
enum DkLive {
    private static let endpoint = "https://cloudrivechery.mychery.com/cheryAppData/DKtrans/business"
    private static let appId = "cb54653a1e3d6f6e"
    private static let aesKey = "1234567887654321"

    /// 会话数据（base64 JSON：headers 模板 + publicData），源自既有预构造请求；
    /// 其中的 x-ingeek-date / signature / nonce 发送时一律覆盖为现算值。
    private static let sessionB64 =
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

    // MARK: parameters 密文（大写 hex，源自 phone-test 预构造请求）
    // v138 瘦身：只保留探针页「数字钥匙证书」两颗按钮用的 params14 / params62，
    // 其余测试参数（01 / 13 / 64 / 异 VIN 对照 / op 60 两条）已随段落删除
    static let params62 =
        "DD64DC22631B016794394B51B594CC0560F2B191AD6F33E748AE4616B83B5C9A78A47B49B5505955659C579F14CA2128C0F5" +
        "E71FF45B1483D697DBA0E9C7F1F38E1972CB67E5AAC2167426E2F5713CCCED4C74C0D88C76432B211C4D5EAE8EF4DD620375" +
        "BF65E98858DC4FCE482233AC3B98D381D3F1CE5D7F0B447CC17FDD3F941B549BD75B3A440BD857C11D00650C3CA93C023634" +
        "20F6B15681434DC0D490F001E18DE709F0C44D75ED10FB7AA1AD82984E3C97367DEAA198A551FDFA40A3778E0BCD0DDAE105" +
        "1D3D8C3A8082682A269C3F1397E84B464A388331CE9DE5FE371E740A9547B4916DE1AF512A7EA1993A91BD6A0697C3EFCDC2" +
        "1255D61413D1375C03C74DB00C51E69D5D7DBC2C0E1D98D23CFFA304BEE4684CD4D6DF781BA548A4B35D4B23867301900891" +
        "0AC206F8C7A23C775E3A18FCC8D25FF6DF21C690EFCF7170FF1CCA35D70B780C88F40CDCB16667EBD78D316A4739CED656C7" +
        "8DE53912CFAB0885631B5B2A4119BAE381B4B2467A836D3CFDB36D112C07FE4C043BC6BA263AE5665F57BB21742198EFA04A" +
        "18C8A403456109B446A31671C7D08FD82F692EA4643B2D05A4D4A3761B10A35D3C62B4908C61F4EE8BC9B06242FA483240A0" +
        "59554BFB49DED767559830EDC75E2FC58B3727B602BAC758ED8D3EF0DA5419A5865165E6864365740345B13C51F737047062" +
        "26741FD80D22688F4E5395C2AA6FD85FD105A877956D5E248D37B1A1136B9F06A9858DBA13F9DE40311BB54CD9E00A3FF6CE" +
        "2484A4800CFA928F370CD4935812D4F56E72D440429434787701327091340EE72C64295F7D8857C87BA4FD84FF6E97902073" +
        "E195B7A3644D0B176DC01A581803BAB40004DFB02936AE13564E90F3BED205F00F045750A1C2AF47154B31DB4665907F8188" +
        "32E9A9AC796393EB23850E30A783FDF8F00F2FD3B1213067E1410EC30A598D963609BCF0F252EE86997764CCBEB2FD6A6B03" +
        "8D6E2B00F827A11C4016FFECCB585F05C9E398B7BD0D04E1F5FC91B768192A182751679D8AFEF123A5FCBDF72160BB814D94" +
        "75561903ABA3C525C67B243689B22FEC30638669FBA02BF70ECB70AA4419CA244E10A16D184270F1957CAAE1E9973BF94DE1" +
        "1EE9A25F7489639706A40A480737F9361DB6353D80E2FB6F51D96F915B9951963E004B054A77492E942B8D6B02603928C7CD" +
        "76B19FF5D300C545FB57D7AFEFC0967EB3C77115FF2E10F309F943485D9CADFDBDC354A164C867C8ED4254F8267DA759EF9F" +
        "0EA6D36BCE32028C28DD48CD6FAFB5937FD9283B5F89285E1C268C6B5420B425AF9A1AE9C4C02A3262F9C0DD6FF374BC5017" +
        "1FF4F88D76C0738C910F45EBDC76F58A4D78FD33CB683AEF4A2255D84154A35358F694A8F2237F61B558"
    static let params14 = "C1FCEDDE82A284AC3B49FD6451D3559DD79A5185B5AC56A21A68A865C1D43F91B4FB3BF64DFB1F9164BC40244ABDD869"


    // MARK: - 运行时组装与发送

    static func sendLive(operation op: String, parametersHex: String,
                         headerOverrides: [String: String] = [:]) async -> String {
        guard let blob = Data(base64Encoded: sessionB64),
              let obj = try? JSONSerialization.jsonObject(with: blob) as? [String: Any],
              var headers = obj["headers"] as? [String: String],
              let publicData = obj["publicData"] as? [String: String],
              let url = URL(string: endpoint) else {
            return "ERROR: 内置会话数据损坏"
        }
        for (k, v) in headerOverrides { headers[k] = v }
        let date = todayString()
        headers["x-ingeek-date"] = date
        headers["signature"] = signature(operation: op, parametersHex: parametersHex, date: date)
        guard let nonce = makeNonce() else { return "ERROR: Nonce 生成失败" }
        headers["nonce"] = nonce
        let bodyObj: [String: Any] = ["operation": op, "publicData": publicData, "parameters": parametersHex]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else {
            return "ERROR: 请求体组装失败"
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = bodyData
        do {
            let (respData, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return "ERROR: 非 HTTP 响应" }
            var out = "STATUS: \(http.statusCode)\n--- HEADERS ---\n"
            for (k, v) in http.allHeaderFields { out += "\(k): \(v)\n" }
            let bodyStr = String(data: respData, encoding: .utf8) ?? "<非 UTF-8, \(respData.count) B>"
            out += "--- BODY ---\n" + bodyStr
            if let plain = decryptResData(fromBody: bodyStr) {
                out += "\n--- resData 明文 ---\n" + plain
            }
            return out
        } catch {
            return "ERROR: \(error.localizedDescription)"
        }
    }

    // MARK: - 公式件

    private static func todayString() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyyMMdd"
        return f.string(from: Date())
    }

    private static func secretKey() -> String { sha256HexUpper(appId) }

    private static func signature(operation op: String, parametersHex: String, date: String) -> String {
        sha256HexUpper("operation=\(op)&parameters=\(parametersHex)&secretKey=\(secretKey())&date=\(date)")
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
