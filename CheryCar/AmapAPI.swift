import Foundation
import CoreLocation

/// 高德 Web 服务（REST）：坐标 → 地址文本（逆地理编码）。
/// Key 只来自设置页手填（app.amapKey，只存本机，不内置默认值）；
/// 没填时返回 nil，调用方回退系统 CLGeocoder。高德国内地点数据比苹果全，
/// 行程起终点、车辆位置的地址都优先走这里。坐标按 GCJ-02 传入（与车机上报一致）。
enum AmapAPI {
    /// Key 只来自设置页手填（app.amapKey，只存本机）；不内置默认值（Lu 定）。
    /// 没填时返回空，地名解析自动跳过、回退系统解析。
    private static var key: String {
        (UserDefaults.standard.string(forKey: "app.amapKey") ?? "")
            .trimmingCharacters(in: .whitespaces)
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

    /// 区县 + 街道级地名（天气胶囊用，不要 POI 店名）。
    /// 坐标按 GCJ-02 传入。
    static func regeocodeArea(lat: Double, lon: Double) async -> String? {
        let k = key
        guard !k.isEmpty else { return nil }
        var comps = URLComponents(string: "https://restapi.amap.com/v3/geocode/regeo")
        comps?.queryItems = [
            URLQueryItem(name: "key", value: k),
            URLQueryItem(name: "location", value: "\(lon),\(lat)"),
            URLQueryItem(name: "extensions", value: "base"),
            URLQueryItem(name: "output", value: "JSON"),
        ]
        guard let url = comps?.url else { return nil }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let regeo = json["regeocode"] as? [String: Any],
              let comp = regeo["addressComponent"] as? [String: Any]
        else { return nil }
        func str(_ key: String) -> String {
            // 高德空字段会给 [] 而不是空字符串
            (comp[key] as? String) ?? ""
        }
        let district = str("district")
        let township = str("township")
        let city = str("city")
        // 细化到路名：streetNumber.street（有才加）
        var street = ""
        if let sn = comp["streetNumber"] as? [String: Any],
           let s = sn["street"] as? String {
            street = s
        }
        let parts = [district.isEmpty ? city : district, township, street]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined()
    }
}

/// 地名解析统一入口：高德优先（国内 POI 全），拿不到回退系统 CLGeocoder；
/// 都没有返回 nil（调用方显示「未知地点」，不回退显示坐标——Lu 定）。
enum PlaceName {
    static func resolve(lat: Double, lon: Double) async -> String? {
        if let a = await AmapAPI.regeocode(lat: lat, lon: lon) { return a }
        let location = CLLocation(latitude: lat, longitude: lon)
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location)
        guard let p = placemarks?.first else { return nil }
        if let name = p.name, !name.isEmpty { return name }
        let parts = [p.locality, p.subLocality, p.thoroughfare]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined()
    }
}
