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
    private var completion: ((CLLocationCoordinate2D?) -> Void)?
    private var timeout: DispatchWorkItem?

    override init() {
        super.init()
        manager.delegate = self
        // 精准定位（Lu 定）：胶囊显示街道级地名，精度拉满
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func request(_ completion: @escaping (CLLocationCoordinate2D?) -> Void) {
        self.completion = completion
        let work = DispatchWorkItem { [weak self] in self?.finish(nil) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            // 模糊定位授权会偏几百米到几公里：请求临时精准授权
            if manager.accuracyAuthorization == .reducedAccuracy {
                manager.requestTemporaryFullAccuracyAuthorization(
                    withPurposeKey: "WeatherPrecise") { _ in }
            }
            manager.requestLocation()
        default:
            finish(nil)
        }
    }

    private func finish(_ coord: CLLocationCoordinate2D?) {
        guard let completion else { return }
        self.completion = nil
        timeout?.cancel()
        timeout = nil
        completion(coord)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard completion != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        case .denied, .restricted:
            finish(nil)
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager,
                         didUpdateLocations locations: [CLLocation]) {
        finish(locations.last?.coordinate)
    }

    func locationManager(_ manager: CLLocationManager,
                         didFailWithError error: Error) {
        finish(nil)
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
                wgsCoord = gps
                gcjCoord = CoordTransform.wgsToGcj(gps)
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
                                          longitude: lastCoord.longitude)) < 5000 {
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
        return HomeWeather(
            condition: WeatherCondition(skycon: r.skycon),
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
                row("位置", weather.sourceLabel)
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

// MARK: - 全屏天气动画层（车模之上、控制层之下，不挡交互）

struct WeatherOverlayView: View {
    let condition: WeatherCondition
    var active: Bool = true
    var reduceMotion: Bool = false

    var body: some View {
        Group {
            if reduceMotion || !active {
                Canvas { context, size in
                    draw(context, size, time: 0, animated: false)
                }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    Canvas { context, size in
                        draw(context, size,
                             time: timeline.date.timeIntervalSinceReferenceDate,
                             animated: true)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    /// 确定性伪随机：同一粒子每帧位置可复算，不用维护粒子状态
    private func rand(_ i: Int, _ salt: Double) -> Double {
        let x = sin(Double(i) * 12.9898 + salt * 78.233) * 43758.5453
        return x - floor(x)
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize,
                      time: Double, animated: Bool) {
        let t = animated ? time : 0
        switch condition {
        case .clearDay:
            sun(context, size, t, strength: 1)
            clouds(context, size, t, count: 3, alpha: 0.10, tint: .white)
        case .partlyDay:
            sun(context, size, t, strength: 0.65)
            clouds(context, size, t, count: 6, alpha: 0.14, tint: .white)
        case .clearNight:
            stars(context, size, t)
            moon(context, size)
        case .partlyNight:
            stars(context, size, t)
            moon(context, size)
            clouds(context, size, t, count: 5, alpha: 0.10, tint: .white)
        case .cloudy:
            clouds(context, size, t, count: 9, alpha: 0.16, tint: .gray)
        case .fog:
            fogBands(context, size, t, tint: .white, alpha: 0.08)
        case .haze:
            fogBands(context, size, t, tint: Color(red: 0.85, green: 0.75, blue: 0.55),
                     alpha: 0.10)
        case .lightRain:
            clouds(context, size, t, count: 6, alpha: 0.14, tint: .gray)
            rain(context, size, t, count: 60, speed: 0.55)
        case .moderateRain:
            clouds(context, size, t, count: 7, alpha: 0.16, tint: .gray)
            rain(context, size, t, count: 110, speed: 0.7)
        case .heavyRain:
            clouds(context, size, t, count: 8, alpha: 0.18, tint: .gray)
            rain(context, size, t, count: 170, speed: 0.85)
        case .stormRain:
            clouds(context, size, t, count: 8, alpha: 0.20, tint: .gray)
            rain(context, size, t, count: 200, speed: 0.95)
            lightning(context, size, t)
        case .lightSnow:
            clouds(context, size, t, count: 5, alpha: 0.12, tint: .gray)
            snow(context, size, t, count: 50)
        case .moderateSnow:
            clouds(context, size, t, count: 6, alpha: 0.14, tint: .gray)
            snow(context, size, t, count: 90)
        case .heavySnow, .stormSnow:
            clouds(context, size, t, count: 7, alpha: 0.16, tint: .gray)
            snow(context, size, t, count: 150)
        case .dust, .sand:
            windStreaks(context, size, t,
                        tint: Color(red: 0.85, green: 0.72, blue: 0.45))
        case .wind:
            clouds(context, size, t, count: 5, alpha: 0.12, tint: .white)
            windStreaks(context, size, t, tint: .white)
        }
    }

    private func sun(_ context: GraphicsContext, _ size: CGSize,
                     _ t: Double, strength: Double) {
        let center = CGPoint(x: size.width * 0.82, y: size.height * 0.15)
        let glow = Path(ellipseIn: CGRect(x: center.x - 130, y: center.y - 130,
                                          width: 260, height: 260))
        context.fill(glow, with: .radialGradient(
            Gradient(colors: [Color.orange.opacity(0.38 * strength),
                              Color.yellow.opacity(0.16 * strength),
                              .clear]),
            center: center, startRadius: 0, endRadius: 130))
        let disc = Path(ellipseIn: CGRect(x: center.x - 26, y: center.y - 26,
                                          width: 52, height: 52))
        context.fill(disc, with: .color(Color.yellow.opacity(0.85 * strength)))
        // 缓慢旋转的光芒
        for i in 0..<12 {
            let angle = Double(i) * .pi / 6 + t * 0.05
            let inner = 38.0, outer = 58.0 + 8 * sin(t * 0.8 + Double(i))
            var ray = Path()
            ray.move(to: CGPoint(x: center.x + cos(angle) * inner,
                                 y: center.y + sin(angle) * inner))
            ray.addLine(to: CGPoint(x: center.x + cos(angle) * outer,
                                    y: center.y + sin(angle) * outer))
            context.stroke(ray,
                           with: .color(Color.orange.opacity(0.35 * strength)),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }

    private func moon(_ context: GraphicsContext, _ size: CGSize) {
        let center = CGPoint(x: size.width * 0.82, y: size.height * 0.15)
        let glow = Path(ellipseIn: CGRect(x: center.x - 90, y: center.y - 90,
                                          width: 180, height: 180))
        context.fill(glow, with: .radialGradient(
            Gradient(colors: [Color.white.opacity(0.20), .clear]),
            center: center, startRadius: 0, endRadius: 90))
        let disc = Path(ellipseIn: CGRect(x: center.x - 24, y: center.y - 24,
                                          width: 48, height: 48))
        context.fill(disc, with: .color(Color(red: 0.96, green: 0.95, blue: 0.88)
            .opacity(0.92)))
        var cut = context
        cut.blendMode = .destinationOut
        let shadow = Path(ellipseIn: CGRect(x: center.x - 8, y: center.y - 30,
                                            width: 44, height: 44))
        cut.fill(shadow, with: .color(.black))
    }

    private func stars(_ context: GraphicsContext, _ size: CGSize, _ t: Double) {
        for i in 0..<80 {
            let x = rand(i, 1) * size.width
            let y = rand(i, 2) * size.height * 0.55
            let twinkle = 0.35 + 0.65 * abs(sin(t * (0.6 + rand(i, 3)) + Double(i)))
            let r = 0.8 + rand(i, 4) * 1.4
            let star = Path(ellipseIn: CGRect(x: x - r, y: y - r,
                                              width: r * 2, height: r * 2))
            context.fill(star, with: .color(Color.white.opacity(0.75 * twinkle)))
        }
    }

    private func clouds(_ context: GraphicsContext, _ size: CGSize, _ t: Double,
                        count: Int, alpha: Double, tint: Color) {
        for i in 0..<count {
            let speed = 6 + rand(i, 5) * 10          // pt/s 缓慢漂移
            let span = size.width + 360
            let x = (rand(i, 6) * span + t * speed)
                .truncatingRemainder(dividingBy: span) - 180
            let y = size.height * (0.06 + rand(i, 7) * 0.26)
            let scale = 0.7 + rand(i, 8) * 0.9
            cloudPuff(context, center: CGPoint(x: x, y: y),
                      scale: scale, alpha: alpha, tint: tint)
        }
    }

    private func cloudPuff(_ context: GraphicsContext, center: CGPoint,
                           scale: Double, alpha: Double, tint: Color) {
        let puffs: [(dx: Double, dy: Double, r: Double)] = [
            (-52, 6, 34), (-24, -8, 44), (8, -14, 50), (40, -4, 40), (64, 8, 30),
        ]
        for puff in puffs {
            let r = puff.r * scale
            let rect = CGRect(x: center.x + puff.dx * scale - r,
                              y: center.y + puff.dy * scale - r * 0.72,
                              width: r * 2, height: r * 1.44)
            context.fill(Path(ellipseIn: rect),
                         with: .color(tint.opacity(alpha)))
        }
    }

    private func rain(_ context: GraphicsContext, _ size: CGSize, _ t: Double,
                      count: Int, speed: Double) {
        for i in 0..<count {
            let fall = (rand(i, 11) + t * speed * (0.75 + rand(i, 12) * 0.5))
                .truncatingRemainder(dividingBy: 1.15)
            let x = rand(i, 13) * (size.width + 80) - 40 + fall * 30
            let y = fall * size.height - size.height * 0.08
            let length = 13 + rand(i, 14) * 13
            var drop = Path()
            drop.move(to: CGPoint(x: x, y: y))
            drop.addLine(to: CGPoint(x: x - length * 0.22, y: y + length))
            context.stroke(drop,
                           with: .color(Color(red: 0.65, green: 0.78, blue: 0.95)
                               .opacity(0.45)),
                           style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
    }

    private func snow(_ context: GraphicsContext, _ size: CGSize, _ t: Double,
                      count: Int) {
        for i in 0..<count {
            let fall = (rand(i, 21) + t * 0.055 * (0.7 + rand(i, 22) * 0.7))
                .truncatingRemainder(dividingBy: 1.1)
            let sway = sin(t * (0.7 + rand(i, 23)) + Double(i) * 1.7) * 16
            let x = rand(i, 24) * size.width + sway
            let y = fall * size.height - size.height * 0.05
            let r = 1.4 + rand(i, 25) * 2.4
            let flake = Path(ellipseIn: CGRect(x: x - r, y: y - r,
                                               width: r * 2, height: r * 2))
            context.fill(flake, with: .color(Color.white.opacity(0.85)))
        }
    }

    private func fogBands(_ context: GraphicsContext, _ size: CGSize, _ t: Double,
                          tint: Color, alpha: Double) {
        for i in 0..<6 {
            let speed = 10 + rand(i, 31) * 16
            let span = size.width + 520
            let x = (rand(i, 32) * span + t * speed)
                .truncatingRemainder(dividingBy: span) - 260
            let y = size.height * (0.16 + Double(i) * 0.13)
            let rect = CGRect(x: x - 240, y: y, width: 480, height: 54)
            context.fill(Path(ellipseIn: rect), with: .color(tint.opacity(alpha)))
        }
    }

    private func windStreaks(_ context: GraphicsContext, _ size: CGSize,
                             _ t: Double, tint: Color) {
        for i in 0..<46 {
            let speed = 0.35 + rand(i, 41) * 0.45
            let move = (rand(i, 42) + t * speed).truncatingRemainder(dividingBy: 1.25)
            let x = move * (size.width + 160) - 160
            let y = rand(i, 43) * size.height * 0.8 + size.height * 0.08
            let length = 34 + rand(i, 44) * 56
            var streak = Path()
            streak.move(to: CGPoint(x: x, y: y))
            streak.addLine(to: CGPoint(x: x + length, y: y - length * 0.06))
            context.stroke(streak, with: .color(tint.opacity(0.28)),
                           style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
    }

    private func lightning(_ context: GraphicsContext, _ size: CGSize, _ t: Double) {
        let cycle = t.truncatingRemainder(dividingBy: 7)
        guard cycle < 0.14 else { return }
        let flash = Path(CGRect(origin: .zero, size: size))
        context.fill(flash, with: .color(Color.white.opacity(0.16)))
        var bolt = Path()
        let x = size.width * 0.76, y = size.height * 0.10
        bolt.move(to: CGPoint(x: x, y: y))
        bolt.addLine(to: CGPoint(x: x - 14, y: y + 44))
        bolt.addLine(to: CGPoint(x: x + 2, y: y + 44))
        bolt.addLine(to: CGPoint(x: x - 18, y: y + 96))
        context.stroke(bolt, with: .color(Color.yellow.opacity(0.85)),
                       style: StrokeStyle(lineWidth: 3, lineCap: .round,
                                          lineJoin: .round))
    }
}
