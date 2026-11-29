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
    static let params01 =
        "531D867547D77737B90E5B7C0AD6F42FBE3B431225BA3A7513C581514754D4E0A820218F89A6B0B8F751051FFF9F5CF30415" +
        "8CA941498249BE144EC3D2F7A12DC4068F871F574B95B0D076C3355BADC5C2B1A3D9A5B572F44EB143865C6665A37C090151" +
        "BED5F0B1220E931ACB9CEC86FA8B178C38CA1FDF38CFA9E3A091868B1280FBC4728F7FADAF7C83800195E253C6D8462144F3" +
        "734754D661FDA9D21484E7C594773002093FE5035174C9B09C8DBFF2E6D08F5E83E112B554441FBDE886834866A6E25E3E66" +
        "1B0E884E026C1453BBF1880885D1A145EC0FA8F69FDAAEABC3356C38AC1BAFBA72E9D47283C8966688D7F06800074DFD850D" +
        "17C3022A173F3392A1400843BA352A4CE6A2EC63E57D069DB60D10E67AAABBD20AA06925D668054F405CC010359949C29F44" +
        "5F6677782D69D1E587CCC0BC9F53A310507D975FE7AF9083BD967F3453A2089AA6295F3A37756628ECAC60E91CB95CA8EB74" +
        "459BFCA0145209DC0D1A289FD06BB736DB72B69DF4C967CD87EAC3636F6481B4DB23EF1F07BBD00D9BD3C347FBFD0E3D7C08" +
        "E91CBC8D734D14D34A674A6A8DEDB1BCD54A14C22F6EBE398AD56FE1AE8724B637BE541E547CE57DE5218649E32626563C9A" +
        "C7DD60FA6966EC30532B962C6054F3895F5BD598FF2E66B91A19692017EACE20E379F59D7594CF1AE9097AA7235B70575A65" +
        "F5834EFF407212CB77F1C5095032C4933F038798D710B619C9699BCDDCF44207E9A62B7B205C6121AC1CE3D18AC831B60670" +
        "8896F32E9757C8762529ECB2BA479FDAF19EF461E52CC49C3C1488AB1FB3D5C22B18648D776749C43CBA"
    static let params13 = "BF094A66AB84F877B709F5A5E18814390A3A649905DFDC5EEE2846954327C7CD"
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
    static let params64 =
        "5F0EC66B845D6234BE8FF3724CED4F863695EA200AB0B7DFC8D33B9090A70EEDCAF4A603D13F6A230319B74B231790436ED2" +
        "2DFD916FE5B1CD9AB99DF6230B091225D0FC7FD13FF12E30C9786AA0D586A126BB58A010BBC05DF01EB70BEBDE307DEAC14C" +
        "3D13D063D27B66BC69C28C0E5A9658D6413DF4F11058C997C0CAACABC3098C0B678E2B10B29472F2C78CA6CAAB82051C09C7" +
        "1E945AE921F83F5E4B6778D03846C21B9A7E99667D35CF0BFC99917274C4101E1BE2C22373580232254186791DCECD761DAF" +
        "86301E13E8A488BEEF67C38E0001490A392E8BED9A24D646DFEE3297C926C0F0B3A4C457F7F6E3393E27CBBDD85DE7BB1C6E" +
        "2F1BC44810AB0C38EE4444814E649C49B73830666BAF4F35F11FB7583CEB4A380A30F2EEC84D9218106453774849F80B7FCB" +
        "17859DDB31C348383FC2CFCC820A6D29665E88A0988895BB100F6A61929921D8ABC9C2E922A3374DA5081843550CDE4CBE16" +
        "A33096060A6114C30998170CE2FAF1117BF2C075964DAA50E28595E6B38989007D4974B976A7D67C968CDE52C0C2BE8A5699" +
        "DDBC41B6696E51B3B60F82FF199F12961B18B74FC1167A90F6EB63B3A7DE186174782664A56B7226FA82BD680A1BE3B06494" +
        "A142FBD92FD8C6B26D4EB01527D51FD617612032A0548A75BCC1B618F90860A6C5C27977B26678C5F638AF5E8C56F78CFAE2" +
        "E8497DA2D60DA76A67B95813"
    static let params14 = "C1FCEDDE82A284AC3B49FD6451D3559DD79A5185B5AC56A21A68A865C1D43F91B4FB3BF64DFB1F9164BC40244ABDD869"

    // MARK: - 运行时组装与发送

    static func sendLive(operation op: String, parametersHex: String) async -> String {
        guard let blob = Data(base64Encoded: sessionB64),
              let obj = try? JSONSerialization.jsonObject(with: blob) as? [String: Any],
              var headers = obj["headers"] as? [String: String],
              let publicData = obj["publicData"] as? [String: String],
              let url = URL(string: endpoint) else {
            return "ERROR: 内置会话数据损坏"
        }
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
