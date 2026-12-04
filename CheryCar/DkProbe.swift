import Foundation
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
/// 一律本次运行内全新生成、只存内存，绝不使用官方 App 的
/// 既有设备身份/钥匙材料；userId/mobileNo/deviceId/taUUID/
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

    // MARK: - 全新设备身份（进程内单例，整链共用同一把）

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

    // MARK: - 探针主流程：op 102 → op 00 → op 01 → op 62

    /// 按 iOS 抓包定版头组跑完整链，返回全量文本（含每步
    /// 请求口径与原始响应）。
    static func runProbe(session: Session) async -> String {
        guard let id = identity else { return "ERROR: 全新设备身份生成失败（密钥生成失败）" }
        let sdk = session.sdkToken
        var out = "==== 探针（iOS 抓包定版头组） ====\n"
        out += "AppId 头: \(ingeekAppId)\ndeviceId: \(id.deviceId)\nvin: \(session.vin)\n"
        // 自检（只出元信息，绝不输出令牌明文）
        out += "--- 自检 ---\n"
        out += "Authorization（op 102/00): 空串（iOS 定版：本地无 VCK 令牌时不构造）；op 00 响应头下发后逐字回放\n"
        out += "App-Token: 当前会话 sdk_token，全链每步必带，长度 \(sdk.count)，sdkExpire: \(session.sdkExpire)\n"
        out += "X-Ingeek-RootId: default-<dtspId>-<epochHours>-<counter>（iOS 定版；counter 进程内从 0 逐请求递增）\n"
        out += "Cookie: 不自造（URLSession 默认管线自动回带 WAF cookie）\n"
        out += "deviceId/teeUUID: 本次运行全新生成（仅内存），整链同一套\n"

        let model = deviceModel()
        let system = UIDevice.current.systemVersion
        var vck: String? // 本次链的现铸 VCK 令牌（响应头值逐字存取）

        // op 102：版本协商，同 URL 同头组；body 对齐抓包原文
        // （parameters = 加密 "{}"，publicData = {}）
        out += "\n--- op 102 ServerVersion（版本协商） ---\n"
        out += requestNote(vck: vck, sdk: sdk)
        let r102 = await send(op: "102", plainParams: "{}", publicData: [:], session: session,
                              deviceId: id.deviceId, vck: vck, sdk: sdk)
        out += r102.text
        if let a = r102.authorizationFromHeader {
            vck = a
            out += "\n[op 102 响应头下发 Authorization（长 \(a.count)），已存为本链 VCK 令牌，后续滚动换用]"
        }

        // op 00：引导凭据 = App-Token 的 sdk_token（Authorization
        // 首次空串）；VCK 令牌从响应头落地
        let p00 = orderedJSON([
            ("deviceId", id.deviceId), ("system", system), ("taUUID", taUUID),
            ("mobileNo", session.phone), ("userid", session.dtspId),
            ("model", model), ("brand", "iPhone"), ("teeUUID", id.teeUUID),
        ])
        out += "\n--- op 00 requestAccessToken ---\n"
        out += requestNote(vck: vck, sdk: sdk)
        let r00 = await send(op: "00", plainParams: p00,
                             publicData: ["userid": session.dtspId, "mobileNo": session.phone], session: session,
                             deviceId: id.deviceId, vck: vck, sdk: sdk)
        out += r00.text
        if let a = r00.authorizationFromHeader {
            vck = a
            out += "\n[铸令牌：成功——op 00 响应头下发 Authorization（长 \(a.count)），已存为本链 VCK 令牌，op 01/62 改带现铸令牌]"
        } else if vck != nil {
            out += "\n[铸令牌：op 00 未下发新值，沿用 op 102 已铸令牌（长 \(vck!.count)）]"
        } else {
            out += "\n[铸令牌：未铸出——op 00 响应头无 Authorization，op 01/62 沿用首次形态（Authorization 空串、App-Token=sdk_token）]"
        }

        // op 01：新建钥匙记录（响应 resData 含服务端分配的 keyId）
        let p01 = orderedJSON([
            ("brand", "iPhone"), ("deviceId", id.deviceId), ("model", model),
            ("system", system), ("taUUID", taUUID), ("teeUUID", id.teeUUID),
            ("vin", session.vin),
        ])
        out += "\n--- op 01 enableVirtualkey（建记录） ---\n"
        out += requestNote(vck: vck, sdk: sdk)
        let r01 = await send(op: "01", plainParams: p01,
                             publicData: ["userid": session.dtspId, "mobileNo": session.phone], session: session,
                             deviceId: id.deviceId, vck: vck, sdk: sdk)
        out += r01.text
        if let a = r01.authorizationFromHeader {
            vck = a
            out += "\n[op 01 响应头下发新 Authorization（长 \(a.count)），已滚动换用]"
        }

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
        out += "\n--- op 62 issueKeyCertificate（签发） ---\n"
        out += requestNote(vck: vck, sdk: sdk)
        let r62 = await send(op: "62", plainParams: p62,
                             publicData: ["userid": session.dtspId, "mobileNo": session.phone], session: session,
                             deviceId: id.deviceId, vck: vck, sdk: sdk)
        out += r62.text
        return out
    }

    /// 每步请求口径一行（截图判读用，只出形态与长度）
    private static func requestNote(vck: String?, sdk: String) -> String {
        if let vck {
            return "请求口径: Authorization=现铸 VCK 令牌（长 \(vck.count)，响应头逐字回放）；App-Token=sdk_token（长 \(sdk.count)）\n"
        }
        return "请求口径: Authorization=空串（首次，无 VCK 令牌）；App-Token=sdk_token（长 \(sdk.count)）\n"
    }

    // MARK: - 单次调用（iOS 抓包定版头组，v217）

    private struct CallResult {
        var text: String
        var authorizationFromHeader: String?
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
            echo += "Authorization: <现铸 VCK 令牌，长 \(vck.count)>（原文不回显）\n"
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
            if let plain = decryptResData(fromBody: bodyStr) {
                out += "\n--- resData 明文 ---\n" + plain
            }
            var authFromHeader: String?
            for (k, v) in http.allHeaderFields where String(describing: k).lowercased() == "authorization" {
                authFromHeader = String(describing: v)
            }
            return CallResult(text: out, authorizationFromHeader: authFromHeader)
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
