import Foundation
import UIKit

/// 授权服务明确拒绝（HTTP 403）：message 是服务端原文，UI 原样
/// 呈现；reason 是服务端 error 码（unauthorized / disabled /
/// expired / device_mismatch），门页按它分流
struct PCUnauthorizedError: Error, LocalizedError {
    let message: String
    var reason: String? = nil
    var errorDescription: String? { message }
}

/// 本机设备 id（identifierForVendor）：同一签名证书下主 App 与
/// appex 取值一致，两侧各自取用、不经镜像（现行口径）
enum PCDevice {
    static var id: String {
        UIDevice.current.identifierForVendor?.uuidString ?? ""
    }
}

/// Vck 信封签名适配（v189，蓝图 §4.1）：签名仍由授权服务
/// /v1/sign 计算（THIRD_KEY 只在 Worker secret 里，包内无
/// 密钥）——计算位置是我方分发形态，线上字节与本地签名一致。
/// 请求形状与现行 fetchSign 逐字一致：{phone, sdkToken,
/// userId, vin, deviceId, envelope:{appId, data, requestId,
/// version}}；网络失败自动重试两轮（1s / 2.5s，v171 口径）；
/// 403 → PCUnauthorizedError（服务端消息原文）
enum PCServerSign {
    static func fetchSign(creds: StoredCredentials, data: String, requestId: String) async throws -> String {
        guard RuntimeState.ok() else {
            throw PCError(message: "授权服务连接失败，请检查网络后重试")
        }
        let envelope: [String: Any] = [K.appIdKey: PCAppId.value, K.dataKey: data,
                                       K.requestIdKey: requestId, K.versionKey: K.versionValue]
        let payload: [String: Any] = [K.phone: creds.phone, K.sdkToken: creds.sdkToken,
                                      K.userId: creds.dtspUserId, K.vin: creds.vin,
                                      K.deviceId: PCDevice.id,
                                      K.envelope: envelope]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
            throw PCError(message: "授权服务连接失败，请检查网络后重试")
        }
        var signed: PCHttp.Response?
        var attempt = 0
        while signed == nil {
            do {
                signed = try await PCHttp.request("\(PCK.authService)\(K.authSignPath)",
                                                  method: "POST",
                                                  headers: ["Content-Type": "application/json"],
                                                  body: bodyData)
            } catch {
                attempt += 1
                if attempt > 2 {
                    throw PCError(message: "授权服务连接失败，请检查网络后重试")
                }
                try? await Task.sleep(nanoseconds: attempt == 1 ? 1_000_000_000 : 2_500_000_000)
            }
        }
        let r = signed!
        if r.status == 403 {
            let msg = PCJson.stringify(r.json?[K.message])
            let reason = PCJson.stringify(r.json?[K.error])
            throw PCUnauthorizedError(
                message: msg.isEmpty ? "该手机号未获得授权，请联系管理员" : msg,
                reason: reason.isEmpty ? nil : reason)
        }
        guard r.status == 200, let sign = r.json?[K.signKey] as? String, !sign.isEmpty else {
            throw PCError(message: "授权服务异常 HTTP \(r.status): \(PCJson.short(r.text))")
        }
        return sign
    }
}

/// cloudrive 信封 appId（与现行 CheryAPI.appId 同值同编码）
enum PCAppId {
    static let value = Obf.s([0x6C, 0x0D, 0x7E, 0x7A, 0x7C, 0xCB, 0xA6, 0x1E, 0x67, 0x00, 0x78, 0x7B, 0x78, 0xCA, 0xA6, 0x14, 0x6F, 0x01])
}
