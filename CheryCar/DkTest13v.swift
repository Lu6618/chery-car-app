import Foundation

/// DKtrans op 13 权限查询（仅 VIN 变体，只读）：请求为 2026-11-29 预构造，签名按当日日期，过期作废。
/// 只发送并回显原始响应，不在 App 内解密。
enum DkTest13v {
    private static let requestB64 = "eyJ1cmwiOiAiaHR0cHM6Ly9jbG91ZHJpdmVjaGVyeS5teWNoZXJ5LmNvbS9jaGVyeUFwcERhdGEvREt0cmFucy9idXNpbmVzcyIsICJoZWFkZXJzIjogeyJhcHBpZCI6ICJjYjU0NjUzYTFlM2Q2ZjZlIiwgImFwcC10b2tlbiI6ICJOVFNQZXlKaGJHY2lPaUpJVXpJMU5pSXNJblI1Y0NJNklrcFhWQ0o5LmV5SmxlSEFpT2pFM09UY3dPREV6TXpJc0luVnpaWEpmYm1GdFpTSTZJbnRjSW1Ob1lXNXVaV3hEYjJSbFhDSTZYQ0pqYUdWeWVWd2lMRndpWkhSemNGVnpaWEpKWkZ3aU9sd2lNamcwTXpjMk5sd2lMRndpZEhsd1pWd2lPbHdpUVZCUVhDSXNYQ0oxYzJWeVNXUmNJanBjSWpZMU1UVXhORndpZlNJc0ltRjFkR2h2Y21sMGFXVnpJanBiSWlvNktqb3FJbDBzSW1wMGFTSTZJa3BSYVMxQlprOTFObkJ1WVZkb1duUndhbUpmYURaU0xXaENRU0lzSW1Oc2FXVnVkRjlwWkNJNkltNTBjM0F0WVhCd0lpd2ljMk52Y0dVaU9sc2lZV3hzSWwxOS5JSjNnZjR4bjJDcFhpRjkwLXFxNWdrY240OXhZdGc3QlRTRXZCUmtuQ19JIiwgIngtaW5nZWVrLXNkay12ZXJzaW9uIjogIkNIRVJZLTMuMC4xMSIsICJ4LWluZ2Vlay11c2VyaWQiOiAiMjg0Mzc2NiIsICJ4LWluZ2Vlay1jb2xvciI6ICJvcmFuZ2UiLCAieC1pbmdlZWstcm9vdGlkIjogImRlZmF1bHQtMjg0Mzc2Ni00OTg4NjctMCIsICJjb21wYW55aWQiOiAiMSIsICJhdXRob3JpemF0aW9uIjogIkJlYXJlciBleUpoYkdjaU9pSklVekkxTmlKOS5leUp6ZFdJaU9pSmxlVXB3WXpOTmFVOXBTa3BVYTJSR1VsVnpkVkZUTlZWSmFYZHBZek5XYVVscWIybFdhMDVNU1VaV1ZGSldTV2xNUTBwb1pGZFJhVTlwU1hsUFJGRjZUbnBaTWtscGQybGFXR2gzU1dwdmVFOUVSWGhPVkZsM1RWUlZNRTVxUlhsTVEwcDFXVzFaYVU5cFNrMVVNR1JLVkdsQ1IxTldTbFJXUTBselNXMXNhR1JEU1RaTlZHTTFUbFJyZVUxVVl6Rk9SRmw0VFdsM2FXRnVVbkJKYW05cFQwUk5lbHBxUW1oT2Fra3dUMGRXYWs1RVdteE5WR2Q2VG0xYWFGcFVaekphYWtwcVdsZGFiVnBxVVdsTVEwcDVXbGROYVU5cFNYaE9la2wzVFZSRk1FNUVaM2hQUTBselNXNUtkbUpIVldsUGFVcFdWVEJXVTBsdU1EMGlMQ0psZUhBaU9qRTRNVEUxTmpBeE5UUjkuQTR2NXA2UVpORVQxdUp6SU9rYi1Uc2VERXVKRk03QlFDTGlJaVBVUDVPUSIsICJ4LWluZ2Vlay1kZXZpY2VpZCI6ICIxNTU3NEYyMi0zN0M2LTRGMzYtQUI2RC0wQzc4ODBDRTJBQ0MiLCAiYWNjZXB0LWxhbmd1YWdlIjogInpoLUNOLHpoLUhhbnM7cT0wLjkiLCAidXNlci1hZ2VudCI6ICJpbmdlZWsudmNrIiwgIngtaW5nZWVrLWRhdGUiOiAiMjAyNjExMjkiLCAic2lnbmF0dXJlIjogIjcxOUJFNDlBQzgxODBEMkIyMjk1RjJBODk2OTg5QzQ0MjU4RDM4RkRDMkI2QUU4Q0Q1NUZFNTE1QTQ3NDRCMjIiLCAibm9uY2UiOiAiQkQ5QTY3QjgwOEVFNjc2QTRGNDVEQzdERkM4RURERTUyREM1ODQxRDAyRDE2MTFCQTZDNTY5REI1Mzc0NzEwNEVEOUMxMUY4RTY1MzRDRUEyMEU1NDA3RjY0RTIzNjhEIiwgImFjY2VwdCI6ICIqLyoiLCAiY29udGVudC10eXBlIjogImFwcGxpY2F0aW9uL2pzb24iLCAiYWNjZXB0LWVuY29kaW5nIjogImd6aXAsIGRlZmxhdGUiLCAiY29va2llIjogIkhXV0FGU0VTSUQ9Mjk3NTQxMDE4NWExMWRjYmM4ODg7IEhXV0FGU0VTVElNRT0xNzk1OTIxOTA0ODIxIn0sICJib2R5IjogIntcIm9wZXJhdGlvblwiOlwiMTNcIixcInB1YmxpY0RhdGFcIjp7XCJ1c2VyaWRcIjpcIjI4NDM3NjZcIixcIm1vYmlsZU5vXCI6XCIxNzIwMTE0NDgxOFwifSxcInBhcmFtZXRlcnNcIjpcIkJGMDk0QTY2QUI4NEY4NzdCNzA5RjVBNUUxODgxNDM5MEEzQTY0OTkwNURGREM1RUVFMjg0Njk1NDMyN0M3Q0RcIn0ifQ=="

    static func send() async -> String {
        guard let data = Data(base64Encoded: requestB64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urlStr = obj["url"] as? String,
              let url = URL(string: urlStr),
              let headers = obj["headers"] as? [String: String],
              let bodyStr = obj["body"] as? String else {
            return "ERROR: 内置请求数据损坏"
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = bodyStr.data(using: .utf8)
        do {
            let (respData, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return "ERROR: 非 HTTP 响应" }
            var out = "STATUS: \(http.statusCode)\n--- HEADERS ---\n"
            for (k, v) in http.allHeaderFields { out += "\(k): \(v)\n" }
            out += "--- BODY ---\n" + (String(data: respData, encoding: .utf8) ?? "<非 UTF-8, \(respData.count) B>")
            return out
        } catch {
            return "ERROR: \(error.localizedDescription)"
        }
    }
}
