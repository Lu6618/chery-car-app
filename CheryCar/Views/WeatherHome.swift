import SwiftUI
import CoreLocation

// MARK: - 首页天气（彩云主源 + Open-Meteo 兜底）
//
// 数据口径：设置页填了彩云 Key（app.caiyunKey，只存本机）就直连
// 彩云 v2.6；没填或拉取失败自动切免 Key 的 Open-Meteo，分享 IPA
// 给别人时不带任何人的 Key 也能显示天气。坐标只保留两位小数。
// 位置默认手机定位（复用已有定位权限），拒权/失败回退车辆位置；
// 设置里可改成恒用车辆位置。拉不到天气时胶囊与动画静默隐藏，
// 不影响车控。

enum WeatherCondition {
    case clearDay, clearNight
    case partlyDay, partlyNight
    case cloudy, fog, haze
    case lightRain, moderateRain, heavyRain, stormRain
    case lightSnow, moderateSnow, heavySnow, stormSnow
    case dust, sand, wind

    var label: String {
        switch self {
        case .clearDay: return "晴"
        case .clearNight: return "晴夜"
        case .partlyDay, .partlyNight: return "多云"
        case .cloudy: return "阴"
        case .fog: return "雾"
        case .haze: return "霾"
        case .lightRain: return "小雨"
        case .moderateRain: return "中雨"
        case .heavyRain: return "大雨"
        case .stormRain: return "暴雨"
        case .lightSnow: return "小雪"
        case .moderateSnow: return "中雪"
        case .heavySnow: return "大雪"
        case .stormSnow: return "暴雪"
        case .dust: return "浮尘"
        case .sand: return "沙尘"
        case .wind: return "大风"
        }
    }

    var icon: String {
        switch self {
        case .clearDay: return "sun.max.fill"
        case .clearNight: return "moon.stars.fill"
        case .partlyDay: return "cloud.sun.fill"
        case .partlyNight: return "cloud.moon.fill"
        case .cloudy: return "cloud.fill"
        case .fog: return "cloud.fog.fill"
        case .haze: return "aqi.medium"
        case .lightRain, .moderateRain: return "cloud.rain.fill"
        case .heavyRain: return "cloud.heavyrain.fill"
        case .stormRain: return "cloud.bolt.rain.fill"
        case .lightSnow, .moderateSnow, .heavySnow, .stormSnow:
            return "cloud.snow.fill"
        case .dust, .sand: return "sun.dust.fill"
        case .wind: return "wind"
        }
    }

    /// 彩云 skycon → 动画状态（昼夜已含在 skycon 里）
    init(skycon: String) {
        switch skycon {
        case "CLEAR_DAY": self = .clearDay
        case "CLEAR_NIGHT": self = .clearNight
        case "PARTLY_CLOUDY_DAY": self = .partlyDay
        case "PARTLY_CLOUDY_NIGHT": self = .partlyNight
        case "LIGHT_RAIN": self = .lightRain
        case "MODERATE_RAIN": self = .moderateRain
        case "HEAVY_RAIN": self = .heavyRain
        case "STORM_RAIN": self = .stormRain
        case "FOG": self = .fog
        case "LIGHT_SNOW": self = .lightSnow
        case "MODERATE_SNOW": self = .moderateSnow
        case "HEAVY_SNOW": self = .heavySnow
        case "STORM_SNOW": self = .stormSnow
        case "DUST": self = .dust
        case "SAND": self = .sand
        case "WIND": self = .wind
        case "LIGHT_HAZE", "MODERATE_HAZE", "HEAVY_HAZE": self = .haze
        default: self = .cloudy
        }
    }

    /// Open-Meteo WMO weather_code → 动画状态
    init(wmoCode: Int, isDay: Bool) {
        switch wmoCode {
        case 0: self = isDay ? .clearDay : .clearNight
        case 1, 2: self = isDay ? .partlyDay : .partlyNight
        case 45, 48: self = .fog
        case 51, 53, 55, 56, 57, 61, 80: self = .lightRain
        case 63, 66, 81: self = .moderateRain
        case 65, 67, 82: self = .heavyRain
        case 71, 77, 85: self = .lightSnow
        case 73: self = .moderateSnow
        case 75, 86: self = .heavySnow
        case 95, 96, 99: self = .stormRain
        default: self = .cloudy
        }
    }
}

struct HomeWeather {
    var condition: WeatherCondition
    var isNight: Bool = false
    var locationAccuracy: Double?    // 米，手机定位时有
    var temperature: Double
    var apparentTemperature: Double?
    var humidity: Double?            // 0–1
    var windSpeedKmh: Double?
    var windDirection: Double?       // 度
    var visibilityKm: Double?
    var aqi: Int?
    var aqiDesc: String?
    var todayHigh: Double?
    var todayLow: Double?
    var summary: String?             // 分钟级 / 逐小时一句话
    var alertTitle: String?
    var placeName: String = ""
    var sourceLabel: String          // 手机定位 / 车辆位置
    var provider: String             // 彩云天气 / Open-Meteo
    var updatedAt: Date = Date()
}

// MARK: - 一次性定位（天气专用，拒权/超时静默回退车辆位置）

private final class WeatherLocationHelper: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var completion: (((CLLocationCoordinate2D, Double))?) -> Void)?
    private var timeout: DispatchWorkItem?
    /// 收集到的最佳定位点（首个点常是缓存粗定位，等它收敛）
    private var best: CLLocation?

    override init() {
        super.init()
        manager.delegate = self
        // 精准定位（Lu 定）：胶囊显示街道级地名，精度拉满
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
    }

    func request(_ completion: @escaping (((CLLocationCoordinate2D, Double))?) -> Void) {
        self.completion = completion
        best = nil
        // 最多等 8 秒收敛，超时用期间精度最好的点
        let work = DispatchWorkItem { [weak self] in
            guard let self, let best = self.best else {
                self?.finish(nil)
                return
            }
            self.finish((best.coordinate, best.horizontalAccuracy))
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            start()
        default:
            finish(nil)
        }
    }

    private func start() {
        // 模糊定位授权会偏几百米到几公里：等临时精准授权批下来
        // 再开始定位，否则先拿到的全是模糊点
        if manager.accuracyAuthorization == .reducedAccuracy {
            manager.requestTemporaryFullAccuracyAuthorization(
                withPurposeKey: "WeatherPrecise") { [weak self] _ in
                self?.manager.startUpdatingLocation()
            }
        } else {
            manager.startUpdatingLocation()
        }
    }

    private func finish(_ coord: ((CLLocationCoordinate2D, Double))?) {
        guard let completion else { return }
        self.completion = nil
        timeout?.cancel()
        timeout = nil
        manager.stopUpdatingLocation()
        completion(coord)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard completion != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            start()
        case .denied, .restricted:
            finish(nil)
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager,
                         didUpdateLocations locations: [CLLocation]) {
        for loc in locations {
            // 只收新鲜点（10 秒内），精度取最优
            guard loc.horizontalAccuracy >= 0,
                  abs(loc.timestamp.timeIntervalSinceNow) < 10 else { continue }
            if best == nil
                || loc.horizontalAccuracy < best!.horizontalAccuracy {
                best = loc
            }
        }
        // 精度进 20 米就够街道级地名了，不再等
        if let best, best.horizontalAccuracy <= 20 {
            finish((best.coordinate, best.horizontalAccuracy))
        }
    }

    func locationManager(_ manager: CLLocationManager,
                         didFailWithError error: Error) {
        // 瞬时失败不放弃，等超时用最佳点兜底
        if best == nil, (error as? CLError)?.code == .denied {
            finish(nil)
        }
    }
}

// MARK: - 坐标系转换（WGS-84 ↔ GCJ-02 火星坐标）

/// 手机 GPS 是 WGS-84；高德、彩云用 GCJ-02，不转换在国内偏几百米。
/// 车机上报坐标本身就是 GCJ-02。Open-Meteo / CLGeocoder 用 WGS-84。
enum CoordTransform {
    private static let a = 6378245.0
    private static let ee = 0.00669342162296594323

    private static func outOfChina(_ c: CLLocationCoordinate2D) -> Bool {
        c.longitude < 72.004 || c.longitude > 137.8347
            || c.latitude < 0.8293 || c.latitude > 55.8271
    }

    private static func transformLat(x: Double, y: Double) -> Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y
            + 0.1 * x * y + 0.2 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * .pi) + 40.0 * sin(y / 3.0 * .pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * .pi) + 320.0 * sin(y * .pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    private static func transformLon(x: Double, y: Double) -> Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x
            + 0.1 * x * y + 0.1 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * .pi) + 40.0 * sin(x / 3.0 * .pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * .pi) + 300.0 * sin(x / 30.0 * .pi)) * 2.0 / 3.0
        return ret
    }

    static func wgsToGcj(_ c: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        if outOfChina(c) { return c }
        var dLat = transformLat(x: c.longitude - 105.0, y: c.latitude - 35.0)
        var dLon = transformLon(x: c.longitude - 105.0, y: c.latitude - 35.0)
        let radLat = c.latitude / 180.0 * .pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * .pi)
        dLon = (dLon * 180.0) / (a / sqrtMagic * cos(radLat) * .pi)
        return CLLocationCoordinate2D(latitude: c.latitude + dLat,
                                      longitude: c.longitude + dLon)
    }

    /// 迭代反解，精度足够天气/地名用
    static func gcjToWgs(_ c: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        if outOfChina(c) { return c }
        var guess = c
        for _ in 0..<3 {
            let converted = wgsToGcj(guess)
            guess = CLLocationCoordinate2D(
                latitude: guess.latitude + (c.latitude - converted.latitude),
                longitude: guess.longitude + (c.longitude - converted.longitude))
        }
        return guess
    }
}

// MARK: - 天气数据仓库

@MainActor
final class WeatherStore: ObservableObject {
    @Published var weather: HomeWeather?
    @Published var loading = false

    private let locator = WeatherLocationHelper()
    private var lastFetch: Date?
    private var lastCoord: CLLocationCoordinate2D?
    private var lastExpectedProvider: String?
    private var lastSource: String?

    /// 进首页 / 回到首页时调；30 分钟内同位置同数据源不重复拉。
    /// 填了彩云 Key 后数据源口径变化，会绕过缓存立刻重拉。
    func refresh(carCoordinate: CLLocationCoordinate2D?, force: Bool = false) async {
        if loading { return }
        let key = (UserDefaults.standard.string(forKey: "app.caiyunKey") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let useCar = UserDefaults.standard.bool(forKey: "app.weatherUseCarLocation")

        // 手机 GPS = WGS-84，车机坐标 = GCJ-02；两种坐标系都备好，
        // 高德/彩云传 GCJ-02，Open-Meteo/CLGeocoder 传 WGS-84
        var wgsCoord: CLLocationCoordinate2D?
        var gcjCoord: CLLocationCoordinate2D?
        var accuracy: Double?
        var source = "手机定位"
        if useCar, let carCoordinate {
            gcjCoord = carCoordinate
            wgsCoord = CoordTransform.gcjToWgs(carCoordinate)
            source = "车辆位置"
        } else {
            let gps = await withCheckedContinuation { cont in
                locator.request { cont.resume(returning: $0) }
            }
            if let gps {
                wgsCoord = gps.0
                accuracy = gps.1
                gcjCoord = CoordTransform.wgsToGcj(gps.0)
            } else if let carCoordinate {
                gcjCoord = carCoordinate
                wgsCoord = CoordTransform.gcjToWgs(carCoordinate)
                source = "车辆位置"
            }
        }
        guard let wgsCoord, let gcjCoord else { return }
        let coord = wgsCoord

        let expectedProvider = key.isEmpty ? "Open-Meteo" : "彩云天气"
        if !force, weather != nil, let lastFetch,
           Date().timeIntervalSince(lastFetch) < 1800,
           lastExpectedProvider == expectedProvider, lastSource == source,
           let lastCoord,
           CLLocation(latitude: coord.latitude, longitude: coord.longitude)
               .distance(from: CLLocation(latitude: lastCoord.latitude,
                                          longitude: lastCoord.longitude)) < 300 {
            // 天气数据走缓存，但地名每次都按当前坐标重解析，
            // 免得人挪了位置地名还停在旧处
            if var cached = weather {
                if let place = await AmapAPI.regeocodeArea(
                    lat: gcjCoord.latitude, lon: gcjCoord.longitude) {
                    cached.placeName = place
                }
                cached.locationAccuracy = accuracy
                weather = cached
            }
            return
        }

        loading = true
        defer { loading = false }

        var result: HomeWeather?
        if !key.isEmpty {
            // 彩云坐标系是 GCJ-02
            result = await fetchCaiyun(key: key, coord: gcjCoord, source: source)
        }
        if result == nil {
            result = await fetchOpenMeteo(coord: wgsCoord, source: source)
        }
        guard var result else { return }
        // 地名：高德（GCJ-02，区县街道级）优先，系统解析（WGS-84）兜底
        var place = await AmapAPI.regeocodeArea(lat: gcjCoord.latitude,
                                                lon: gcjCoord.longitude)
        if place == nil {
            let placemarks = try? await CLGeocoder().reverseGeocodeLocation(
                CLLocation(latitude: wgsCoord.latitude,
                           longitude: wgsCoord.longitude))
            if let p = placemarks?.first {
                let parts = [p.subLocality, p.thoroughfare]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                place = parts.isEmpty ? p.locality : parts.joined()
            }
        }
        result.placeName = place
            ?? (source == "车辆位置" ? "车辆位置" : "当前位置")
        result.locationAccuracy = accuracy
        weather = result
        lastFetch = Date()
        lastCoord = coord
        lastExpectedProvider = expectedProvider
        lastSource = source
    }

    // MARK: 彩云 v2.6

    private struct CaiyunResponse: Decodable {
        struct Result: Decodable {
            struct Alert: Decodable {
                struct Content: Decodable { let title: String? }
                let content: [Content]?
            }
            struct Realtime: Decodable {
                struct Wind: Decodable { let speed: Double?; let direction: Double? }
                struct AQI: Decodable {
                    struct Value: Decodable { let chn: Int? }
                    struct Desc: Decodable { let chn: String? }
                    let aqi: Value?
                    let description: Desc?
                }
                let temperature: Double
                let apparentTemperature: Double?
                let humidity: Double?
                let skycon: String
                let visibility: Double?
                let wind: Wind?
                let airQuality: AQI?
                enum CodingKeys: String, CodingKey {
                    case temperature, humidity, skycon, visibility, wind
                    case apparentTemperature = "apparent_temperature"
                    case airQuality = "air_quality"
                }
            }
            struct Minutely: Decodable { let description: String? }
            struct Hourly: Decodable { let description: String? }
            struct Daily: Decodable {
                struct Temp: Decodable { let max: Double?; let min: Double? }
                let temperature: [Temp]?
            }
            let alert: Alert?
            let realtime: Realtime
            let minutely: Minutely?
            let hourly: Hourly?
            let daily: Daily?
        }
        let status: String
        let result: Result
    }

    private func fetchCaiyun(key: String, coord: CLLocationCoordinate2D,
                             source: String) async -> HomeWeather? {
        let posix = Locale(identifier: "en_US_POSIX")
        let lon = String(format: "%.2f", locale: posix, coord.longitude)
        let lat = String(format: "%.2f", locale: posix, coord.latitude)
        let urlString = "https://api.caiyunapp.com/v2.6/\(key)/\(lon),\(lat)"
            + "/weather?alert=true&dailysteps=2&hourlysteps=24&lang=zh_CN"
        guard let url = URL(string: urlString),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let resp = try? JSONDecoder().decode(CaiyunResponse.self, from: data),
              resp.status == "ok" else { return nil }
        let r = resp.result.realtime
        // skycon 只有晴/多云带昼夜后缀，阴雨雪雾按本地时段判昼夜
        let hour = Calendar.current.component(.hour, from: Date())
        let isNight = r.skycon.hasSuffix("_NIGHT")
            || (!r.skycon.hasSuffix("_DAY") && (hour >= 18 || hour < 6))
        return HomeWeather(
            condition: WeatherCondition(skycon: r.skycon),
            isNight: isNight,
            temperature: r.temperature,
            apparentTemperature: r.apparentTemperature,
            humidity: r.humidity,
            windSpeedKmh: r.wind?.speed,
            windDirection: r.wind?.direction,
            visibilityKm: r.visibility,
            aqi: r.airQuality?.aqi?.chn,
            aqiDesc: r.airQuality?.description?.chn,
            todayHigh: resp.result.daily?.temperature?.first?.max,
            todayLow: resp.result.daily?.temperature?.first?.min,
            summary: resp.result.minutely?.description
                ?? resp.result.hourly?.description,
            alertTitle: resp.result.alert?.content?.first?.title,
            sourceLabel: source,
            provider: "彩云天气")
    }

    // MARK: Open-Meteo 兜底（免 Key）

    private struct OpenMeteoResponse: Decodable {
        struct Current: Decodable {
            let temperature: Double
            let humidity: Double?
            let apparent: Double?
            let isDay: Int?
            let code: Int
            let windSpeed: Double?
            let windDirection: Double?
            enum CodingKeys: String, CodingKey {
                case temperature = "temperature_2m"
                case humidity = "relative_humidity_2m"
                case apparent = "apparent_temperature"
                case isDay = "is_day"
                case code = "weather_code"
                case windSpeed = "wind_speed_10m"
                case windDirection = "wind_direction_10m"
            }
        }
        struct Daily: Decodable {
            let max: [Double]?
            let min: [Double]?
            enum CodingKeys: String, CodingKey {
                case max = "temperature_2m_max"
                case min = "temperature_2m_min"
            }
        }
        let current: Current
        let daily: Daily?
    }

    private func fetchOpenMeteo(coord: CLLocationCoordinate2D,
                                source: String) async -> HomeWeather? {
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        comps?.queryItems = [
            URLQueryItem(name: "latitude", value: String(coord.latitude)),
            URLQueryItem(name: "longitude", value: String(coord.longitude)),
            URLQueryItem(name: "current",
                         value: "temperature_2m,relative_humidity_2m,"
                             + "apparent_temperature,is_day,weather_code,"
                             + "wind_speed_10m,wind_direction_10m"),
            URLQueryItem(name: "daily",
                         value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "2"),
        ]
        guard let url = comps?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let resp = try? JSONDecoder().decode(OpenMeteoResponse.self,
                                                   from: data)
        else { return nil }
        let c = resp.current
        return HomeWeather(
            condition: WeatherCondition(wmoCode: c.code, isDay: c.isDay != 0),
            isNight: c.isDay == 0,
            temperature: c.temperature,
            apparentTemperature: c.apparent,
            humidity: c.humidity.map { $0 / 100 },
            windSpeedKmh: c.windSpeed,
            windDirection: c.windDirection,
            todayHigh: resp.daily?.max?.first,
            todayLow: resp.daily?.min?.first,
            sourceLabel: source,
            provider: "Open-Meteo")
    }
}

// MARK: - 天气胶囊（点按展开详情）

struct WeatherCapsuleView: View {
    let weather: HomeWeather
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: weather.condition.icon)
                        .font(.system(size: 20))
                        .foregroundStyle(Color.mint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(weather.placeName)  \(Int(weather.temperature.rounded()))°  \(weather.condition.label)")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.softWhite)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.dimText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if weather.alertTitle != nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.amberSoft)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.dimText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .contentShape(RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(PressableButtonStyle())

            if expanded {
                Divider().overlay(Color.hairline)
                    .padding(.horizontal, 14)
                detail
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            }
        }
        .frostedPanel(radius: 16)
        .overlay(RoundedRectangle(cornerRadius: 16)
            .strokeBorder(Color.hairline, lineWidth: 1))
    }

    private var subtitle: String {
        var parts: [String] = []
        if let apparent = weather.apparentTemperature {
            parts.append("体感 \(Int(apparent.rounded()))°")
        }
        if let humidity = weather.humidity {
            parts.append("湿度 \(Int((humidity * 100).rounded()))%")
        }
        if let summary = weather.summary, !summary.isEmpty {
            parts.append(summary)
        }
        return parts.isEmpty ? weather.sourceLabel : parts.joined(separator: " · ")
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let alert = weather.alertTitle {
                Text(alert)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.amberSoft)
            }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: 6) {
                if let high = weather.todayHigh, let low = weather.todayLow {
                    row("今日", "\(Int(low.rounded()))° ~ \(Int(high.rounded()))°")
                }
                if let apparent = weather.apparentTemperature {
                    row("体感", "\(Int(apparent.rounded()))°")
                }
                if let humidity = weather.humidity {
                    row("湿度", "\(Int((humidity * 100).rounded()))%")
                }
                if let wind = weather.windSpeedKmh {
                    row("风", "\(windDirectionText)\(Int(wind.rounded())) km/h")
                }
                if let visibility = weather.visibilityKm {
                    row("能见度", String(format: "%.1f km", visibility))
                }
                if let aqi = weather.aqi {
                    row("空气质量", "\(aqi)\(weather.aqiDesc.map { " · \($0)" } ?? "")")
                }
                row("位置", weather.locationAccuracy.map {
                    "\(weather.sourceLabel) ±\(Int($0.rounded()))m"
                } ?? weather.sourceLabel)
                row("更新", timeText)
            }
            Text("数据来源：\(weather.provider)")
                .font(.system(size: 10))
                .foregroundStyle(Color.dimText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(Color.dimText)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.softWhite)
        }
    }

    private var windDirectionText: String {
        guard let direction = weather.windDirection else { return "" }
        let names = ["北风", "东北风", "东风", "东南风",
                     "南风", "西南风", "西风", "西北风"]
        let index = Int(((direction.truncatingRemainder(dividingBy: 360)) + 22.5) / 45) % 8
        return names[index] + " "
    }

    private var timeText: String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt.string(from: weather.updatedAt)
    }
}
// MARK: - 苹果天气式天空背景（Metal 着色器，WeatherSky.metal）
//
// 全屏背景层：渐变天空 + fbm 云层缓飘 + 星星 + 太阳/月亮光晕 +
// 雨丝/雪粒，车模场景透明浮在上面，与苹果天气同一结构。

struct WeatherSkyBackground: View {
    let condition: WeatherCondition
    var isNight: Bool = false
    var active: Bool = true
    var reduceMotion: Bool = false

    private struct Palette {
        var skyTop: SIMD4<Float>
        var skyBottom: SIMD4<Float>
        var cloud: SIMD4<Float>
        var coverage: Float
        var cloudAlpha: Float
        var drift: Float
        var precipType: Float = 0      // 0无 1雨 2雪 3雷雨
        var precipIntensity: Float = 0
        var stars: Float = 0
        var sunMoon: Float = 0         // 0无 1太阳 2月亮
        var fog: Float = 0
    }

    private func rgb(_ r: Double, _ g: Double, _ b: Double) -> SIMD4<Float> {
        SIMD4(Float(r), Float(g), Float(b), 1)
    }

    private var palette: Palette {
        switch condition {
        case .clearDay:
            return Palette(skyTop: rgb(0.10, 0.34, 0.78),
                           skyBottom: rgb(0.45, 0.68, 0.92),
                           cloud: rgb(1.0, 1.0, 1.0),
                           coverage: 0.16, cloudAlpha: 0.85,
                           drift: 0.006, sunMoon: 1)
        case .partlyDay:
            return Palette(skyTop: rgb(0.13, 0.37, 0.76),
                           skyBottom: rgb(0.52, 0.70, 0.90),
                           cloud: rgb(0.98, 0.99, 1.0),
                           coverage: 0.46, cloudAlpha: 0.92,
                           drift: 0.008, sunMoon: 1)
        case .clearNight:
            return Palette(skyTop: rgb(0.015, 0.03, 0.11),
                           skyBottom: rgb(0.07, 0.12, 0.27),
                           cloud: rgb(0.16, 0.20, 0.34),
                           coverage: 0.10, cloudAlpha: 0.7,
                           drift: 0.005, stars: 1, sunMoon: 2)
        case .partlyNight:
            return Palette(skyTop: rgb(0.03, 0.05, 0.16),
                           skyBottom: rgb(0.12, 0.18, 0.36),
                           cloud: rgb(0.24, 0.29, 0.44),
                           coverage: 0.58, cloudAlpha: 0.95,
                           drift: 0.007, stars: 0.55, sunMoon: 2)
        case .cloudy:
            if isNight {
                return Palette(skyTop: rgb(0.04, 0.06, 0.15),
                               skyBottom: rgb(0.13, 0.17, 0.32),
                               cloud: rgb(0.26, 0.30, 0.43),
                               coverage: 0.78, cloudAlpha: 0.97,
                               drift: 0.008, stars: 0.3)
            }
            return Palette(skyTop: rgb(0.30, 0.40, 0.55),
                           skyBottom: rgb(0.58, 0.65, 0.74),
                           cloud: rgb(0.82, 0.85, 0.89),
                           coverage: 0.78, cloudAlpha: 0.97,
                           drift: 0.009)
        case .fog:
            if isNight {
                return Palette(skyTop: rgb(0.08, 0.10, 0.16),
                               skyBottom: rgb(0.20, 0.23, 0.30),
                               cloud: rgb(0.42, 0.45, 0.52),
                               coverage: 0.55, cloudAlpha: 0.8,
                               drift: 0.005, fog: 0.75)
            }
            return Palette(skyTop: rgb(0.52, 0.58, 0.66),
                           skyBottom: rgb(0.76, 0.79, 0.82),
                           cloud: rgb(0.90, 0.91, 0.93),
                           coverage: 0.55, cloudAlpha: 0.85,
                           drift: 0.005, fog: 0.8)
        case .haze:
            if isNight {
                return Palette(skyTop: rgb(0.10, 0.09, 0.12),
                               skyBottom: rgb(0.26, 0.22, 0.20),
                               cloud: rgb(0.45, 0.40, 0.36),
                               coverage: 0.55, cloudAlpha: 0.8,
                               drift: 0.005, fog: 0.65)
            }
            return Palette(skyTop: rgb(0.55, 0.52, 0.46),
                           skyBottom: rgb(0.82, 0.76, 0.64),
                           cloud: rgb(0.92, 0.87, 0.78),
                           coverage: 0.55, cloudAlpha: 0.85,
                           drift: 0.005, fog: 0.7)
        case .lightRain, .moderateRain, .heavyRain, .stormRain:
            let intensity: Float = condition == .lightRain ? 0.35
                : condition == .moderateRain ? 0.6
                : condition == .heavyRain ? 0.85 : 1.0
            if isNight {
                return Palette(skyTop: rgb(0.03, 0.05, 0.12),
                               skyBottom: rgb(0.10, 0.14, 0.26),
                               cloud: rgb(0.22, 0.26, 0.38),
                               coverage: 0.82, cloudAlpha: 0.97,
                               drift: 0.011,
                               precipType: condition == .stormRain ? 3 : 1,
                               precipIntensity: intensity)
            }
            return Palette(skyTop: rgb(0.22, 0.32, 0.48),
                           skyBottom: rgb(0.46, 0.55, 0.68),
                           cloud: rgb(0.66, 0.71, 0.79),
                           coverage: 0.82, cloudAlpha: 0.97,
                           drift: 0.011,
                           precipType: condition == .stormRain ? 3 : 1,
                           precipIntensity: intensity)
        case .lightSnow, .moderateSnow, .heavySnow, .stormSnow:
            let intensity: Float = condition == .lightSnow ? 0.4
                : condition == .moderateSnow ? 0.65 : 0.95
            if isNight {
                return Palette(skyTop: rgb(0.04, 0.06, 0.15),
                               skyBottom: rgb(0.14, 0.18, 0.32),
                               cloud: rgb(0.30, 0.34, 0.47),
                               coverage: 0.72, cloudAlpha: 0.95,
                               drift: 0.007,
                               precipType: 2, precipIntensity: intensity,
                               stars: 0.25)
            }
            return Palette(skyTop: rgb(0.36, 0.47, 0.64),
                           skyBottom: rgb(0.68, 0.74, 0.84),
                           cloud: rgb(0.90, 0.92, 0.95),
                           coverage: 0.72, cloudAlpha: 0.95,
                           drift: 0.007,
                           precipType: 2, precipIntensity: intensity)
        case .dust, .sand:
            return Palette(skyTop: rgb(0.52, 0.40, 0.24),
                           skyBottom: rgb(0.80, 0.64, 0.40),
                           cloud: rgb(0.88, 0.74, 0.52),
                           coverage: 0.5, cloudAlpha: 0.8,
                           drift: 0.02, fog: 0.55)
        case .wind:
            if isNight {
                return Palette(skyTop: rgb(0.03, 0.05, 0.15),
                               skyBottom: rgb(0.12, 0.18, 0.35),
                               cloud: rgb(0.26, 0.31, 0.46),
                               coverage: 0.5, cloudAlpha: 0.92,
                               drift: 0.028, stars: 0.5, sunMoon: 2)
            }
            return Palette(skyTop: rgb(0.14, 0.38, 0.76),
                           skyBottom: rgb(0.54, 0.71, 0.90),
                           cloud: rgb(0.98, 0.99, 1.0),
                           coverage: 0.5, cloudAlpha: 0.92,
                           drift: 0.028, sunMoon: 1)
        }
    }

    var body: some View {
        GeometryReader { geo in
            if active && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    sky(size: geo.size,
                        time: Float(timeline.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 3600)))
                }
            } else {
                sky(size: geo.size, time: 120)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func sky(size: CGSize, time: Float) -> some View {
        let p = palette
        return Rectangle()
            .fill(Color(red: Double(p.skyBottom.x),
                        green: Double(p.skyBottom.y),
                        blue: Double(p.skyBottom.z)))
            .colorEffect(ShaderLibrary.weatherSky(
                .float2(Float(size.width), Float(size.height)),
                .float(time),
                .float4(p.skyTop.x, p.skyTop.y, p.skyTop.z, p.skyTop.w),
                .float4(p.skyBottom.x, p.skyBottom.y,
                        p.skyBottom.z, p.skyBottom.w),
                .float4(p.cloud.x, p.cloud.y, p.cloud.z, p.cloud.w),
                .float4(p.coverage, p.cloudAlpha, p.drift, p.precipType),
                .float4(p.precipIntensity, p.stars, p.sunMoon, p.fog)
            ))
    }
}
