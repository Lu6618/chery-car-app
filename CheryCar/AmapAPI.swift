import Foundation

/// 高德 Web 服务（REST）：坐标 → 地址文本（逆地理编码）。
/// Key 走构建注入（Secrets.swift 的 AMAP_KEY，仓库 Secret CHERY_AMAP_KEY）；
/// 未注入时返回 nil，调用方回退系统 CLGeocoder。高德国内地点数据比苹果全，
/// 行程起终点、车辆位置的地址都优先走这里。坐标按 GCJ-02 传入（与车机上报一致）。
enum AmapAPI {
    /// Key 优先级：设置页里 Lu 手填的（app.amapKey，只存本机）> 构建注入的内置 key
    private static var key: String {
        let user = (UserDefaults.standard.string(forKey: "app.amapKey") ?? "")
            .trimmingCharacters(in: .whitespaces)
        if !user.isEmpty { return user }
        if !AMAP_KEY.isEmpty, !AMAP_KEY.hasPrefix("INJECTED") { return AMAP_KEY }
        return ""
    }

    static func regeocode(lat: Double, lon: Double) async -> String? {
        let k = key
        guard !k.isEmpty else { return nil }
        var comps = URLComponents(string: "https://restapi.amap.com/v3/geocode/regeo")
        comps?.queryItems = [
            URLQueryItem(name: "key", value: k),
            URLQueryItem(name: "location", value: "\(lon),\(lat)"),
            URLQueryItem(name: "extensions", value: "all"),
            URLQueryItem(name: "output", value: "JSON"),
        ]
        guard let url = comps?.url else { return nil }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let regeo = json["regeocode"] as? [String: Any] else { return nil }
        // 优先最近的 POI 名（更像人话的地点），其次格式化地址
        if let pois = regeo["pois"] as? [[String: Any]],
           let name = pois.first?["name"] as? String, !name.isEmpty {
            return name
        }
        if let addr = regeo["formatted_address"] as? String, !addr.isEmpty {
            return addr
        }
        return nil
    }
}
