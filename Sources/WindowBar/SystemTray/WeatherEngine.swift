import Cocoa
import SwiftUI

// MARK: - Models & Settings

struct WeatherCity: Codable, Equatable, Identifiable {
    let name: String
    let admin1: String?
    let country: String?
    let latitude: Double
    let longitude: Double

    var id: String {
        String(format: "%.4f,%.4f", latitude, longitude)
    }

    var subtitle: String {
        let parts = [admin1, country]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != name }
        return parts.joined(separator: " · ")
    }
}

struct WeatherSettings: Codable, Equatable {
    var showStatusBarIcon: Bool = true
    var showTempInStatusBar: Bool = true
    var useCelsius: Bool = true
    var autoLocate: Bool = true
    var selectedCity: WeatherCity? = nil
    var savedCities: [WeatherCity] = []

    private static let storageKey = "mackit.weather.settings.v1"

    static func load() -> WeatherSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(WeatherSettings.self, from: data) else {
            return WeatherSettings()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - WMO Weather Code Mapping

struct WeatherConditionInfo {
    let label: String
    let symbolName: String
    let menuBarSymbolName: String
    let accentColor: Color

    static func from(code: Int, isDay: Bool) -> WeatherConditionInfo {
        switch code {
        case 0:
            return WeatherConditionInfo(
                label: isDay ? "晴" : "晴夜",
                symbolName: isDay ? "sun.max.fill" : "moon.stars.fill",
                menuBarSymbolName: isDay ? "sun.max" : "moon.stars",
                accentColor: isDay ? Color(red: 1.0, green: 0.68, blue: 0.16) : Color(red: 0.45, green: 0.56, blue: 0.96)
            )
        case 1:
            return WeatherConditionInfo(
                label: "大部晴朗",
                symbolName: isDay ? "sun.max.fill" : "moon.stars.fill",
                menuBarSymbolName: isDay ? "sun.max" : "moon.stars",
                accentColor: isDay ? Color(red: 0.98, green: 0.72, blue: 0.24) : Color(red: 0.48, green: 0.58, blue: 0.95)
            )
        case 2:
            return WeatherConditionInfo(
                label: "晴间多云",
                symbolName: isDay ? "cloud.sun.fill" : "cloud.moon.fill",
                menuBarSymbolName: isDay ? "cloud.sun" : "cloud.moon",
                accentColor: isDay ? Color(red: 0.35, green: 0.68, blue: 0.98) : Color(red: 0.48, green: 0.56, blue: 0.88)
            )
        case 3:
            return WeatherConditionInfo(
                label: "阴",
                symbolName: "cloud.fill",
                menuBarSymbolName: "cloud",
                accentColor: Color(red: 0.56, green: 0.63, blue: 0.72)
            )
        case 45, 48:
            return WeatherConditionInfo(
                label: code == 48 ? "冻雾" : "雾",
                symbolName: "cloud.fog.fill",
                menuBarSymbolName: "cloud.fog",
                accentColor: Color(red: 0.62, green: 0.68, blue: 0.75)
            )
        case 51, 53, 55:
            let lbl = code == 51 ? "毛毛雨" : (code == 53 ? "细雨" : "浓毛毛雨")
            return WeatherConditionInfo(
                label: lbl,
                symbolName: "cloud.drizzle.fill",
                menuBarSymbolName: "cloud.drizzle",
                accentColor: Color(red: 0.32, green: 0.66, blue: 0.95)
            )
        case 56, 57, 66, 67:
            return WeatherConditionInfo(
                label: "冻雨",
                symbolName: "cloud.sleet.fill",
                menuBarSymbolName: "cloud.sleet",
                accentColor: Color(red: 0.40, green: 0.74, blue: 0.96)
            )
        case 61, 63, 65:
            let lbl = code == 61 ? "小雨" : (code == 63 ? "中雨" : "大雨")
            let sym = code == 65 ? "cloud.heavyrain.fill" : "cloud.rain.fill"
            let mbSym = code == 65 ? "cloud.heavyrain" : "cloud.rain"
            return WeatherConditionInfo(
                label: lbl,
                symbolName: sym,
                menuBarSymbolName: mbSym,
                accentColor: Color(red: 0.22, green: 0.54, blue: 0.96)
            )
        case 71, 73, 75, 77:
            let lbl = code == 71 ? "小雪" : (code == 73 ? "中雪" : (code == 75 ? "大雪" : "雪粒"))
            return WeatherConditionInfo(
                label: lbl,
                symbolName: "cloud.snow.fill",
                menuBarSymbolName: "cloud.snow",
                accentColor: Color(red: 0.56, green: 0.82, blue: 1.0)
            )
        case 80, 81, 82:
            let lbl = code == 80 ? "小阵雨" : (code == 81 ? "阵雨" : "强阵雨")
            return WeatherConditionInfo(
                label: lbl,
                symbolName: "cloud.rain.fill",
                menuBarSymbolName: "cloud.rain",
                accentColor: Color(red: 0.24, green: 0.56, blue: 0.95)
            )
        case 85, 86:
            return WeatherConditionInfo(
                label: code == 85 ? "小阵雪" : "阵雪",
                symbolName: "cloud.snow.fill",
                menuBarSymbolName: "cloud.snow",
                accentColor: Color(red: 0.56, green: 0.82, blue: 1.0)
            )
        case 95, 96, 99:
            return WeatherConditionInfo(
                label: code == 95 ? "雷阵雨" : "雷暴冰雹",
                symbolName: "cloud.bolt.rain.fill",
                menuBarSymbolName: "cloud.bolt.rain",
                accentColor: Color(red: 0.56, green: 0.42, blue: 0.95)
            )
        default:
            return WeatherConditionInfo(
                label: "多云",
                symbolName: "cloud.fill",
                menuBarSymbolName: "cloud",
                accentColor: Color(red: 0.55, green: 0.65, blue: 0.78)
            )
        }
    }
}

// MARK: - Precipitation, AQI, Alerts & Timeline Models

enum PrecipKind: String, Codable, Equatable {
    case none
    case rain
    case snow
    case mixed
}

struct AirQualityInfo: Codable, Equatable {
    let aqiCN: Int
    let pm25: Double
    let pm10: Double

    var levelLabel: String {
        switch aqiCN {
        case ...50: return "优"
        case 51...100: return "良"
        case 101...150: return "轻度污染"
        case 151...200: return "中度污染"
        case 201...300: return "重度污染"
        default: return "严重污染"
        }
    }

    var normalizedPosition: CGFloat {
        // Scale 0..350 across the AQI spectrum bar
        CGFloat(min(max(Double(aqiCN) / 350.0, 0.02), 0.98))
    }

    static func computeChinaAQI(pm25: Double?, pm10: Double?, fallbackUS: Int?) -> AirQualityInfo? {
        func subIndex(_ c: Double, bps: [(Double, Double, Double, Double)]) -> Int {
            for (cLo, cHi, iLo, iHi) in bps {
                if c <= cHi {
                    let ratio = (c - cLo) / max(cHi - cLo, 0.001)
                    return Int(ceil(ratio * (iHi - iLo) + iLo))
                }
            }
            return 500
        }

        let pm25Bps: [(Double, Double, Double, Double)] = [
            (0, 35, 0, 50), (35, 75, 50, 100), (75, 115, 100, 150),
            (115, 150, 150, 200), (150, 250, 200, 300), (250, 350, 300, 400), (350, 500, 400, 500)
        ]
        let pm10Bps: [(Double, Double, Double, Double)] = [
            (0, 50, 0, 50), (50, 150, 50, 100), (150, 250, 100, 150),
            (250, 350, 150, 200), (350, 420, 200, 300), (420, 500, 300, 400), (500, 600, 400, 500)
        ]

        var indices: [Int] = []
        if let p25 = pm25 { indices.append(subIndex(max(0, p25), bps: pm25Bps)) }
        if let p10 = pm10 { indices.append(subIndex(max(0, p10), bps: pm10Bps)) }

        let aqi = indices.max() ?? fallbackUS
        guard let finalAQI = aqi else { return nil }
        return AirQualityInfo(aqiCN: finalAQI, pm25: pm25 ?? 0, pm10: pm10 ?? 0)
    }
}

enum WeatherAlertSeverity: String, Codable, Equatable {
    case advisory
    case warning
    case severe
}

struct WeatherAlertItem: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let detail: String
    let timeWindow: String
    let symbolName: String
    let severity: WeatherAlertSeverity
}

struct PrecipitationSlot15m: Codable, Equatable, Identifiable {
    let id: String
    let timeLabel: String
    let precipMm: Double
    let rainMm: Double
    let snowCm: Double
    let kind: PrecipKind
    let intensity: Double // 0.0 ... 1.0
}

struct PrecipitationWindow: Codable, Equatable, Identifiable {
    let id: String
    let timeRange: String
    let kindLabel: String
    let amountText: String
    let maxProb: Int
    let kind: PrecipKind
}

struct DailyPrecipBlock: Codable, Equatable, Identifiable {
    let id: Int // 0..11 (each represents a 2-hour block)
    let intensity: Double // 0.0 ... 1.0
    let kind: PrecipKind
    let isCurrentBlock: Bool
}

struct CurrentWeather: Codable, Equatable {
    let temperatureC: Double
    let apparentTempC: Double
    let humidity: Int
    let windSpeedKmh: Double
    let windGustsKmh: Double
    let windDirectionDeg: Double
    let weatherCode: Int
    let isDay: Bool
    let pressureHpa: Double
    let uvIndex: Double
    let precipProb: Int
}

struct HourlyForecastItem: Codable, Equatable, Identifiable {
    let id: String
    let hourLabel: String
    let temperatureC: Double
    let apparentTempC: Double
    let weatherCode: Int
    let isDay: Bool
    let precipProb: Int
    let precipMm: Double
    let rainMm: Double
    let snowCm: Double
    let windSpeedKmh: Double
    let windGustsKmh: Double
    let windDirectionDeg: Double

    var precipKind: PrecipKind {
        if snowCm > 0.01 && rainMm > 0.05 { return .mixed }
        if snowCm > 0.01 || [71, 73, 75, 77, 85, 86].contains(weatherCode) { return .snow }
        if [56, 57, 66, 67].contains(weatherCode) { return .mixed }
        if rainMm > 0.05 || precipMm > 0.05 || [51, 53, 55, 61, 63, 65, 80, 81, 82, 95, 96, 99].contains(weatherCode) { return .rain }
        return .none
    }

    var precipIntensityLevel: Double {
        if snowCm > 0.01 {
            return min(1.0, max(0.22, snowCm / 1.5))
        }
        if precipMm > 0.05 {
            return min(1.0, max(0.22, precipMm / 6.0))
        }
        return 0.0
    }
}

enum HourlyTimelineSlot: Codable, Equatable, Identifiable {
    case hour(HourlyForecastItem)
    case sunEvent(id: String, timeLabel: String, isSunrise: Bool)

    var id: String {
        switch self {
        case .hour(let h): return "h_\(h.id)"
        case .sunEvent(let id, _, _): return "s_\(id)"
        }
    }
}

struct DailyForecastItem: Codable, Equatable, Identifiable {
    let id: String
    let weekdayLabel: String
    let shortDateLabel: String
    let weatherCode: Int
    let tempMaxC: Double
    let tempMinC: Double
    let precipProbMax: Int
    let precipSumMm: Double
    let rainSumMm: Double
    let snowSumCm: Double
    let windMaxKmh: Double
    let sunrise: String
    let sunset: String
    let precipBlocks12: [DailyPrecipBlock]

    var primaryPrecipKind: PrecipKind {
        if snowSumCm > 0.05 && rainSumMm > 0.2 { return .mixed }
        if snowSumCm > 0.05 || [71, 73, 75, 77, 85, 86].contains(weatherCode) { return .snow }
        if [56, 57, 66, 67].contains(weatherCode) { return .mixed }
        if precipSumMm > 0.1 || precipProbMax >= 20 { return .rain }
        return .none
    }

    var amountLabel: String {
        if snowSumCm >= 0.1 {
            return String(format: "%.1f cm", snowSumCm)
        }
        if precipSumMm >= 0.1 {
            return String(format: "%.1f mm", precipSumMm)
        }
        return "0 mm"
    }
}

struct WeatherSnapshot: Codable, Equatable {
    let cityName: String
    let citySubtitle: String
    let latitude: Double
    let longitude: Double
    let fetchedAt: Date
    let current: CurrentWeather
    let airQuality: AirQualityInfo?
    let alerts: [WeatherAlertItem]
    let minutely15: [PrecipitationSlot15m]
    let precipSummary: String
    let precipWindows: [PrecipitationWindow]
    let hourlySlots: [HourlyTimelineSlot]
    let daily: [DailyForecastItem]
}

// MARK: - Open-Meteo API Decoders

private struct OpenMeteoForecastResponse: Decodable {
    let current: OMCurrent
    let minutely_15: OMMinutely15?
    let hourly: OMHourly
    let daily: OMDaily

    struct OMCurrent: Decodable {
        let time: String
        let temperature_2m: Double
        let relative_humidity_2m: Int
        let apparent_temperature: Double
        let is_day: Int
        let weather_code: Int
        let surface_pressure: Double
        let wind_speed_10m: Double
        let wind_gusts_10m: Double?
        let wind_direction_10m: Double
    }

    struct OMMinutely15: Decodable {
        let time: [String]
        let precipitation: [Double?]?
        let rain: [Double?]?
        let snowfall: [Double?]?
        let weather_code: [Int?]?
    }

    struct OMHourly: Decodable {
        let time: [String]
        let temperature_2m: [Double]
        let apparent_temperature: [Double?]?
        let precipitation_probability: [Int?]?
        let precipitation: [Double?]?
        let rain: [Double?]?
        let snowfall: [Double?]?
        let weather_code: [Int]
        let is_day: [Int]?
        let uv_index: [Double?]?
        let wind_speed_10m: [Double?]?
        let wind_gusts_10m: [Double?]?
        let wind_direction_10m: [Double?]?
    }

    struct OMDaily: Decodable {
        let time: [String]
        let weather_code: [Int]
        let temperature_2m_max: [Double]
        let temperature_2m_min: [Double]
        let sunrise: [String]?
        let sunset: [String]?
        let uv_index_max: [Double?]?
        let precipitation_probability_max: [Int?]?
        let precipitation_sum: [Double?]?
        let rain_sum: [Double?]?
        let snowfall_sum: [Double?]?
        let wind_speed_10m_max: [Double?]?
        let wind_gusts_10m_max: [Double?]?
    }
}

private struct OpenMeteoAirQualityResponse: Decodable {
    let current: OMAQCurrent?

    struct OMAQCurrent: Decodable {
        let us_aqi: Int?
        let pm2_5: Double?
        let pm10: Double?
    }
}

private struct OpenMeteoGeocodeResponse: Decodable {
    let results: [OMGeoItem]?

    struct OMGeoItem: Decodable {
        let name: String
        let admin1: String?
        let country: String?
        let latitude: Double
        let longitude: Double
    }
}

private struct IPWhoResponse: Decodable {
    let success: Bool?
    let city: String?
    let region: String?
    let country: String?
    let latitude: Double?
    let longitude: Double?
}

private struct GeoJSResponse: Decodable {
    let city: String?
    let region: String?
    let country: String?
    let latitude: String?
    let longitude: String?
}

// MARK: - Weather Data Manager

final class WeatherDataManager: ObservableObject {
    static let shared = WeatherDataManager()

    @Published var settings: WeatherSettings {
        didSet {
            settings.save()
            onStatusBarNeedsUpdate?()
        }
    }

    @Published var snapshot: WeatherSnapshot?
    @Published var isLoading: Bool = false
    @Published var errorMessage: String? = nil

    @Published var searchResults: [WeatherCity] = []
    @Published var isSearching: Bool = false

    var onStatusBarNeedsUpdate: (() -> Void)?

    private var refreshTimer: Timer?
    private var searchTask: URLSessionDataTask?
    private var searchDebounce: DispatchWorkItem?
    private var lastFetchAttempt: Date = .distantPast

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 18
        return URLSession(configuration: cfg)
    }()

    private init() {
        self.settings = WeatherSettings.load()
        self.snapshot = Self.loadCache()

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            self?.refresh(force: false)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshIfStale(maxAge: 900)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.refresh(force: false)
        }
    }

    // MARK: - Cache

    private static func cacheURL() -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("com.local.mackit", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("weather-cache-v2.json")
    }

    private static func loadCache() -> WeatherSnapshot? {
        guard let data = try? Data(contentsOf: cacheURL()),
              let decoded = try? JSONDecoder().decode(WeatherSnapshot.self, from: data) else {
            return nil
        }
        return decoded
    }

    private static func saveCache(_ snap: WeatherSnapshot) {
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: cacheURL(), options: .atomic)
        }
    }

    // MARK: - Formatting Helpers

    func displayTempValue(_ celsius: Double) -> Int {
        let val = settings.useCelsius ? celsius : (celsius * 9.0 / 5.0 + 32.0)
        return Int(round(val))
    }

    func formatTemp(_ celsius: Double) -> String {
        "\(displayTempValue(celsius))°"
    }

    var unitSymbol: String {
        settings.useCelsius ? "℃" : "℉"
    }

    func windDirectionText(_ deg: Double) -> String {
        let dirs = ["北风", "东北风", "东风", "东南风", "南风", "西南风", "西风", "西北风"]
        let idx = Int(round(deg.truncatingRemainder(dividingBy: 360) / 45.0)) % 8
        return dirs[(idx + 8) % 8]
    }

    func uvLevelText(_ uv: Double) -> String {
        switch uv {
        case ..<3: return "低"
        case ..<6: return "中等"
        case ..<8: return "高"
        case ..<11: return "很高"
        default: return "极强"
        }
    }

    var lastUpdatedText: String {
        guard let ts = snapshot?.fetchedAt else { return "" }
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return "更新于 \(df.string(from: ts))"
    }

    // MARK: - Refresh Pipeline

    func refreshIfStale(maxAge: TimeInterval = 900) {
        if let snap = snapshot, Date().timeIntervalSince(snap.fetchedAt) < maxAge {
            return
        }
        refresh(force: false)
    }

    func refresh(force: Bool = true) {
        if isLoading { return }
        if !force && Date().timeIntervalSince(lastFetchAttempt) < 15 { return }
        lastFetchAttempt = Date()

        isLoading = true
        errorMessage = nil

        if !settings.autoLocate, let city = settings.selectedCity {
            fetchAll(for: city)
            return
        }

        detectLocationByIP { [weak self] city in
            guard let self = self else { return }
            if let city = city {
                self.fetchAll(for: city)
            } else if let existing = self.settings.selectedCity {
                self.fetchAll(for: existing)
            } else if let cached = self.snapshot {
                let fallbackCity = WeatherCity(
                    name: cached.cityName,
                    admin1: cached.citySubtitle.isEmpty ? nil : cached.citySubtitle,
                    country: nil,
                    latitude: cached.latitude,
                    longitude: cached.longitude
                )
                self.fetchAll(for: fallbackCity)
            } else {
                let beijing = WeatherCity(name: "北京", admin1: "北京市", country: "中国", latitude: 39.9042, longitude: 116.4074)
                self.fetchAll(for: beijing)
            }
        }
    }

    private func detectLocationByIP(completion: @escaping (WeatherCity?) -> Void) {
        guard let url = URL(string: "https://ipwho.is/") else {
            detectLocationFallback(completion: completion)
            return
        }

        session.dataTask(with: url) { [weak self] data, _, _ in
            if let data = data,
               let res = try? JSONDecoder().decode(IPWhoResponse.self, from: data),
               res.success != false,
               let lat = res.latitude,
               let lon = res.longitude {
                let cityName = (res.city?.isEmpty == false ? res.city! : (res.region ?? "当前位置"))
                let city = WeatherCity(
                    name: cityName,
                    admin1: res.region,
                    country: res.country,
                    latitude: lat,
                    longitude: lon
                )
                DispatchQueue.main.async { completion(city) }
                return
            }
            self?.detectLocationFallback(completion: completion)
        }.resume()
    }

    private func detectLocationFallback(completion: @escaping (WeatherCity?) -> Void) {
        guard let url = URL(string: "https://get.geojs.io/v1/ip/geo.json") else {
            DispatchQueue.main.async { completion(nil) }
            return
        }

        session.dataTask(with: url) { data, _, _ in
            if let data = data,
               let res = try? JSONDecoder().decode(GeoJSResponse.self, from: data),
               let latStr = res.latitude, let lat = Double(latStr),
               let lonStr = res.longitude, let lon = Double(lonStr) {
                let cityName = (res.city?.isEmpty == false ? res.city! : (res.region ?? "当前位置"))
                let city = WeatherCity(
                    name: cityName,
                    admin1: res.region,
                    country: res.country,
                    latitude: lat,
                    longitude: lon
                )
                DispatchQueue.main.async { completion(city) }
                return
            }
            DispatchQueue.main.async { completion(nil) }
        }.resume()
    }

    private func fetchAll(for city: WeatherCity) {
        let forecastURLStr = String(
            format: "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current=temperature_2m,relative_humidity_2m,apparent_temperature,is_day,weather_code,surface_pressure,wind_speed_10m,wind_gusts_10m,wind_direction_10m&minutely_15=precipitation,rain,snowfall,weather_code&forecast_minutely_15=16&hourly=temperature_2m,apparent_temperature,precipitation_probability,precipitation,rain,snowfall,weather_code,is_day,uv_index,wind_speed_10m,wind_gusts_10m,wind_direction_10m&daily=weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,uv_index_max,precipitation_probability_max,precipitation_sum,rain_sum,snowfall_sum,wind_speed_10m_max,wind_gusts_10m_max&timezone=auto&forecast_days=7",
            city.latitude,
            city.longitude
        )
        let aqURLStr = String(
            format: "https://air-quality-api.open-meteo.com/v1/air-quality?latitude=%.4f&longitude=%.4f&current=us_aqi,pm2_5,pm10&timezone=auto",
            city.latitude,
            city.longitude
        )

        guard let forecastURL = URL(string: forecastURLStr) else {
            DispatchQueue.main.async {
                self.isLoading = false
                self.errorMessage = "请求地址无效"
            }
            return
        }

        let group = DispatchGroup()
        var forecastRes: OpenMeteoForecastResponse?
        var forecastErr: String?
        var aqInfo: AirQualityInfo?

        group.enter()
        session.dataTask(with: forecastURL) { data, _, error in
            defer { group.leave() }
            if let error = error {
                forecastErr = "网络请求失败：\(error.localizedDescription)"
                return
            }
            guard let data = data,
                  let decoded = try? JSONDecoder().decode(OpenMeteoForecastResponse.self, from: data) else {
                forecastErr = "天气数据解析失败"
                return
            }
            forecastRes = decoded
        }.resume()

        if let aqURL = URL(string: aqURLStr) {
            group.enter()
            session.dataTask(with: aqURL) { data, _, _ in
                defer { group.leave() }
                if let data = data,
                   let decoded = try? JSONDecoder().decode(OpenMeteoAirQualityResponse.self, from: data),
                   let c = decoded.current {
                    aqInfo = AirQualityInfo.computeChinaAQI(pm25: c.pm2_5, pm10: c.pm10, fallbackUS: c.us_aqi)
                }
            }.resume()
        }

        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            guard let res = forecastRes else {
                self.isLoading = false
                self.errorMessage = forecastErr ?? "天气数据获取失败"
                return
            }

            let snap = Self.buildSnapshot(city: city, response: res, airQuality: aqInfo)
            Self.saveCache(snap)
            self.snapshot = snap
            self.isLoading = false
            self.errorMessage = nil
            self.onStatusBarNeedsUpdate?()
        }
    }

    // MARK: - Snapshot Builder (Hourly + Sun Events + 15m Precip + Daily 12-Block + Alerts)

    private static func buildSnapshot(
        city: WeatherCity,
        response: OpenMeteoForecastResponse,
        airQuality: AirQualityInfo?
    ) -> WeatherSnapshot {
        let cur = response.current
        let curHourPrefix = String(cur.time.prefix(13)) // "YYYY-MM-DDTHH"
        let startIdx = response.hourly.time.firstIndex(where: { $0.hasPrefix(curHourPrefix) }) ?? 0
        let endIdx = min(startIdx + 24, response.hourly.time.count)

        // 1. Build 24h hourly items
        var hourlyItems: [HourlyForecastItem] = []
        for idx in startIdx..<endIdx {
            let tStr = response.hourly.time[idx]
            let hourPart: String
            if idx == startIdx {
                hourPart = "现在"
            } else if tStr.count >= 13 {
                let hStart = tStr.index(tStr.startIndex, offsetBy: 11)
                let hEnd = tStr.index(tStr.startIndex, offsetBy: 13)
                hourPart = "\(Int(tStr[hStart..<hEnd]) ?? 0)时"
            } else {
                hourPart = tStr
            }

            let temp = response.hourly.temperature_2m[safe: idx] ?? cur.temperature_2m
            let appTemp = (response.hourly.apparent_temperature?[safe: idx] ?? nil) ?? temp
            let code = response.hourly.weather_code[safe: idx] ?? cur.weather_code
            let isDay = (response.hourly.is_day?[safe: idx] ?? cur.is_day) == 1
            let prob = (response.hourly.precipitation_probability?[safe: idx] ?? nil) ?? 0
            let precip = (response.hourly.precipitation?[safe: idx] ?? nil) ?? 0
            let rain = (response.hourly.rain?[safe: idx] ?? nil) ?? 0
            let snow = (response.hourly.snowfall?[safe: idx] ?? nil) ?? 0
            let wind = (response.hourly.wind_speed_10m?[safe: idx] ?? nil) ?? cur.wind_speed_10m
            let gusts = (response.hourly.wind_gusts_10m?[safe: idx] ?? nil) ?? wind
            let windDir = (response.hourly.wind_direction_10m?[safe: idx] ?? nil) ?? cur.wind_direction_10m

            hourlyItems.append(HourlyForecastItem(
                id: tStr,
                hourLabel: hourPart,
                temperatureC: temp,
                apparentTempC: appTemp,
                weatherCode: code,
                isDay: isDay,
                precipProb: prob,
                precipMm: precip,
                rainMm: rain,
                snowCm: snow,
                windSpeedKmh: wind,
                windGustsKmh: gusts,
                windDirectionDeg: windDir
            ))
        }

        // 2. Interleave exact sunrise & sunset timestamps into the 24h timeline (Apple Weather style)
        var sunEvents: [(iso: String, hhmm: String, isSunrise: Bool)] = []
        for idx in 0..<min(2, response.daily.time.count) {
            if let sr = response.daily.sunrise?[safe: idx], sr.count >= 16 {
                sunEvents.append((sr, String(sr.suffix(5)), true))
            }
            if let ss = response.daily.sunset?[safe: idx], ss.count >= 16 {
                sunEvents.append((ss, String(ss.suffix(5)), false))
            }
        }
        sunEvents.sort { $0.iso < $1.iso }

        var timelineSlots: [HourlyTimelineSlot] = []
        for i in 0..<hourlyItems.count {
            let item = hourlyItems[i]
            timelineSlots.append(.hour(item))
            let nextIso = (i + 1 < hourlyItems.count) ? hourlyItems[i + 1].id : nil
            for ev in sunEvents {
                if ev.iso > item.id && (nextIso == nil ? false : ev.iso < nextIso!) {
                    timelineSlots.append(.sunEvent(id: ev.iso, timeLabel: ev.hhmm, isSunrise: ev.isSunrise))
                }
            }
        }

        // 3. Build 15-minute short-term precipitation slots (next 2 hours = 8 slots)
        var slots15m: [PrecipitationSlot15m] = []
        if let m15 = response.minutely_15, !m15.time.isEmpty {
            let mStart = m15.time.firstIndex(where: { $0 >= cur.time }) ?? 0
            let mEnd = min(mStart + 8, m15.time.count)
            for idx in mStart..<mEnd {
                let tStr = m15.time[idx]
                let hhmm = (idx == mStart) ? "现在" : (tStr.count >= 16 ? String(tStr.suffix(5)) : tStr)
                let p = (m15.precipitation?[safe: idx] ?? nil) ?? 0
                let r = (m15.rain?[safe: idx] ?? nil) ?? 0
                let s = (m15.snowfall?[safe: idx] ?? nil) ?? 0
                let kind: PrecipKind
                if s > 0.005 && r > 0.02 { kind = .mixed }
                else if s > 0.005 { kind = .snow }
                else if p > 0.02 || r > 0.02 { kind = .rain }
                else { kind = .none }

                let intensity: Double
                if kind == .snow { intensity = min(1.0, max(0.2, s / 0.4)) }
                else if kind != .none { intensity = min(1.0, max(0.2, p / 1.5)) }
                else { intensity = 0 }

                slots15m.append(PrecipitationSlot15m(
                    id: tStr,
                    timeLabel: hhmm,
                    precipMm: p,
                    rainMm: r,
                    snowCm: s,
                    kind: kind,
                    intensity: intensity
                ))
            }
        }

        // 4. Extract 24-hour rain/snow time windows + natural-language summary
        let precipWindows = buildPrecipWindows(hourly: hourlyItems)
        let precipSummary = buildPrecipSummary(minutely15: slots15m, windows: precipWindows)

        // 5. Build CurrentWeather
        let currentUV = (response.hourly.uv_index?[safe: startIdx] ?? nil)
            ?? (response.daily.uv_index_max?.first ?? nil)
            ?? 0.0
        let currentPrecip = (response.hourly.precipitation_probability?[safe: startIdx] ?? nil)
            ?? (response.daily.precipitation_probability_max?.first ?? nil)
            ?? 0

        let currentWeather = CurrentWeather(
            temperatureC: cur.temperature_2m,
            apparentTempC: cur.apparent_temperature,
            humidity: cur.relative_humidity_2m,
            windSpeedKmh: cur.wind_speed_10m,
            windGustsKmh: cur.wind_gusts_10m ?? cur.wind_speed_10m,
            windDirectionDeg: cur.wind_direction_10m,
            weatherCode: cur.weather_code,
            isDay: cur.is_day == 1,
            pressureHpa: cur.surface_pressure,
            uvIndex: currentUV,
            precipProb: currentPrecip
        )

        // 6. Build 7-day forecast with 12 two-hour precipitation blocks per day
        let currentHourNum: Int = {
            if cur.time.count >= 13 {
                let s = cur.time.index(cur.time.startIndex, offsetBy: 11)
                let e = cur.time.index(cur.time.startIndex, offsetBy: 13)
                return Int(cur.time[s..<e]) ?? 0
            }
            return 0
        }()
        let currentBlockIdx = min(11, max(0, currentHourNum / 2))

        var dailyItems: [DailyForecastItem] = []
        let cal = Calendar.current
        let isoFmt = DateFormatter()
        isoFmt.dateFormat = "yyyy-MM-dd"
        isoFmt.locale = Locale(identifier: "en_US_POSIX")
        let wdZh = ["日", "一", "二", "三", "四", "五", "六"]

        for dIdx in 0..<response.daily.time.count {
            let dStr = response.daily.time[dIdx]
            let wdLabel: String
            let shortDate: String
            if let dt = isoFmt.date(from: dStr) {
                let m = cal.component(.month, from: dt)
                let d = cal.component(.day, from: dt)
                shortDate = "\(m)/\(d)"
                if dIdx == 0 { wdLabel = "今天" }
                else if dIdx == 1 { wdLabel = "明天" }
                else {
                    let wd = cal.component(.weekday, from: dt) - 1
                    wdLabel = "周\(wdZh[max(0, min(6, wd))])"
                }
            } else {
                wdLabel = dIdx == 0 ? "今天" : dStr
                shortDate = ""
            }

            let sunriseRaw = response.daily.sunrise?[safe: dIdx] ?? ""
            let sunsetRaw = response.daily.sunset?[safe: dIdx] ?? ""
            let sunrise = sunriseRaw.count >= 16 ? String(sunriseRaw.suffix(5)) : "--:--"
            let sunset = sunsetRaw.count >= 16 ? String(sunsetRaw.suffix(5)) : "--:--"

            // Build 12 two-hour precipitation blocks for this day from hourly arrays
            var blocks: [DailyPrecipBlock] = []
            let dayHourBase = dIdx * 24
            for b in 0..<12 {
                let h1 = dayHourBase + b * 2
                let h2 = h1 + 1
                var pSum = 0.0
                var rSum = 0.0
                var sSum = 0.0
                var maxPProb = 0
                for h in [h1, h2] where h < response.hourly.time.count {
                    pSum += (response.hourly.precipitation?[safe: h] ?? nil) ?? 0
                    rSum += (response.hourly.rain?[safe: h] ?? nil) ?? 0
                    sSum += (response.hourly.snowfall?[safe: h] ?? nil) ?? 0
                    maxPProb = max(maxPProb, (response.hourly.precipitation_probability?[safe: h] ?? nil) ?? 0)
                }

                let kind: PrecipKind
                let intensity: Double
                if sSum > 0.02 && rSum > 0.1 {
                    kind = .mixed
                    intensity = min(1.0, max(0.25, (sSum * 2.0 + rSum) / 4.0))
                } else if sSum > 0.02 {
                    kind = .snow
                    intensity = min(1.0, max(0.25, sSum / 2.0))
                } else if pSum > 0.1 || rSum > 0.1 {
                    kind = .rain
                    intensity = min(1.0, max(0.22, pSum / 8.0))
                } else if maxPProb >= 35 {
                    kind = .rain
                    intensity = 0.16
                } else {
                    kind = .none
                    intensity = 0
                }

                blocks.append(DailyPrecipBlock(
                    id: b,
                    intensity: intensity,
                    kind: kind,
                    isCurrentBlock: (dIdx == 0 && b == currentBlockIdx)
                ))
            }

            dailyItems.append(DailyForecastItem(
                id: dStr,
                weekdayLabel: wdLabel,
                shortDateLabel: shortDate,
                weatherCode: response.daily.weather_code[safe: dIdx] ?? 0,
                tempMaxC: response.daily.temperature_2m_max[safe: dIdx] ?? cur.temperature_2m,
                tempMinC: response.daily.temperature_2m_min[safe: dIdx] ?? cur.temperature_2m,
                precipProbMax: (response.daily.precipitation_probability_max?[safe: dIdx] ?? nil) ?? 0,
                precipSumMm: (response.daily.precipitation_sum?[safe: dIdx] ?? nil) ?? 0,
                rainSumMm: (response.daily.rain_sum?[safe: dIdx] ?? nil) ?? 0,
                snowSumCm: (response.daily.snowfall_sum?[safe: dIdx] ?? nil) ?? 0,
                windMaxKmh: (response.daily.wind_speed_10m_max?[safe: dIdx] ?? nil) ?? cur.wind_speed_10m,
                sunrise: sunrise,
                sunset: sunset,
                precipBlocks12: blocks
            ))
        }

        // 7. Detect Extreme Weather Alerts with exact time windows
        let alerts = detectExtremeWeatherAlerts(
            current: currentWeather,
            hourly: hourlyItems,
            daily: dailyItems,
            airQuality: airQuality
        )

        return WeatherSnapshot(
            cityName: city.name,
            citySubtitle: city.subtitle,
            latitude: city.latitude,
            longitude: city.longitude,
            fetchedAt: Date(),
            current: currentWeather,
            airQuality: airQuality,
            alerts: alerts,
            minutely15: slots15m,
            precipSummary: precipSummary,
            precipWindows: precipWindows,
            hourlySlots: timelineSlots,
            daily: dailyItems
        )
    }

    // MARK: - Precipitation Windows & Natural-Language Summary

    private static func hhmmFromISO(_ iso: String) -> String {
        iso.count >= 16 ? String(iso.suffix(5)) : iso
    }

    private static func buildPrecipWindows(hourly: [HourlyForecastItem]) -> [PrecipitationWindow] {
        var windows: [PrecipitationWindow] = []
        var i = 0
        while i < hourly.count {
            let item = hourly[i]
            let active = item.precipKind != .none && (item.precipMm > 0.05 || item.snowCm > 0.01 || item.precipProb >= 40)
            if !active {
                i += 1
                continue
            }
            let startIdx = i
            var totalRain = 0.0
            var totalSnow = 0.0
            var maxProb = 0
            var hasSnow = false
            var hasRain = false

            while i < hourly.count {
                let h = hourly[i]
                let stillActive = h.precipKind != .none && (h.precipMm > 0.05 || h.snowCm > 0.01 || h.precipProb >= 40)
                if !stillActive { break }
                totalRain += h.rainMm
                totalSnow += h.snowCm
                maxProb = max(maxProb, h.precipProb)
                if h.precipKind == .snow || h.precipKind == .mixed { hasSnow = true }
                if h.precipKind == .rain || h.precipKind == .mixed { hasRain = true }
                i += 1
            }

            let endIdx = i - 1
            let startLabel = startIdx == 0 ? "现在" : hhmmFromISO(hourly[startIdx].id)
            let endLabel: String
            if endIdx + 1 < hourly.count {
                endLabel = hhmmFromISO(hourly[endIdx + 1].id)
            } else {
                endLabel = hhmmFromISO(hourly[endIdx].id)
            }

            let kind: PrecipKind = (hasSnow && hasRain) ? .mixed : (hasSnow ? .snow : .rain)
            let kindLabel: String
            let amountText: String
            switch kind {
            case .snow:
                kindLabel = totalSnow >= 2.0 ? "中到大雪" : "降雪"
                amountText = totalSnow >= 0.1 ? String(format: "%.1f cm", totalSnow) : "\(maxProb)%"
            case .mixed:
                kindLabel = "雨夹雪"
                amountText = totalRain + totalSnow >= 0.1 ? String(format: "%.1f mm", totalRain + totalSnow) : "\(maxProb)%"
            case .rain, .none:
                kindLabel = totalRain >= 10.0 ? "中到大雨" : "降雨"
                amountText = totalRain >= 0.1 ? String(format: "%.1f mm", totalRain) : "\(maxProb)%"
            }

            windows.append(PrecipitationWindow(
                id: "\(hourly[startIdx].id)_\(endIdx)",
                timeRange: "\(startLabel)–\(endLabel)",
                kindLabel: kindLabel,
                amountText: amountText,
                maxProb: maxProb,
                kind: kind
            ))
        }
        return windows
    }

    private static func buildPrecipSummary(
        minutely15: [PrecipitationSlot15m],
        windows: [PrecipitationWindow]
    ) -> String {
        let active15 = minutely15.enumerated().filter { $0.element.kind != .none }
        if let first = active15.first {
            let kindWord = first.element.kind == .snow ? "降雪" : (first.element.kind == .mixed ? "雨夹雪" : "降雨")
            if first.offset == 0 {
                // Currently precipitating — find when it stops
                if let stopIdx = minutely15.dropFirst().firstIndex(where: { $0.kind == .none }) {
                    return "当前有\(kindWord)，预计 \(minutely15[stopIdx].timeLabel) 停止"
                }
                return "当前有\(kindWord)，未来 2 小时仍将持续"
            } else {
                let mins = first.offset * 15
                return "约 \(mins) 分钟后（\(first.element.timeLabel)）开始\(kindWord)"
            }
        }

        if let nextWin = windows.first {
            return "未来 2 小时无降水 · 预计 \(nextWin.timeRange) 有\(nextWin.kindLabel)"
        }
        return "未来 24 小时无明显降雨或降雪"
    }

    // MARK: - Extreme Weather Alert Detection

    private static func detectExtremeWeatherAlerts(
        current: CurrentWeather,
        hourly: [HourlyForecastItem],
        daily: [DailyForecastItem],
        airQuality: AirQualityInfo?
    ) -> [WeatherAlertItem] {
        var alerts: [WeatherAlertItem] = []

        // 1. Thunderstorm / Hail
        if let stormIdx = hourly.firstIndex(where: { [95, 96, 99].contains($0.weatherCode) }) {
            let h = hourly[stormIdx]
            let isHail = (h.weatherCode == 96 || h.weatherCode == 99)
            alerts.append(WeatherAlertItem(
                id: "storm",
                title: isHail ? "雷暴冰雹预警" : "雷阵雨提示",
                detail: isHail ? "注意防范强对流、雷电与冰雹天气" : "请注意防雷防雨，减少户外停留",
                timeWindow: stormIdx == 0 ? "当前生效" : "预计 \(hhmmFromISO(h.id)) 起",
                symbolName: "cloud.bolt.rain.fill",
                severity: isHail ? .severe : .warning
            ))
        }

        // 2. Freezing Rain / Ice
        if let freezeIdx = hourly.firstIndex(where: { [56, 57, 66, 67].contains($0.weatherCode) || ($0.temperatureC <= 0.5 && $0.rainMm > 0.1) }) {
            let h = hourly[freezeIdx]
            alerts.append(WeatherAlertItem(
                id: "freeze",
                title: "冻雨 / 道路结冰提示",
                detail: "低温伴随降水，路面湿滑易结冰，出行注意防滑",
                timeWindow: freezeIdx == 0 ? "当前生效" : "预计 \(hhmmFromISO(h.id)) 起",
                symbolName: "snowflake.road.lane",
                severity: .severe
            ))
        }

        // 3. Heavy Rain
        if let rainIdx = hourly.firstIndex(where: { $0.rainMm >= 5.0 || $0.weatherCode == 65 || $0.weatherCode == 82 }) {
            let h = hourly[rainIdx]
            alerts.append(WeatherAlertItem(
                id: "heavy_rain",
                title: "强降雨提醒",
                detail: String(format: "小时雨量可达 %.1f mm，注意低洼积水", max(h.rainMm, h.precipMm)),
                timeWindow: rainIdx == 0 ? "当前生效" : "预计 \(hhmmFromISO(h.id)) 起",
                symbolName: "cloud.heavyrain.fill",
                severity: .warning
            ))
        }

        // 4. Snow / Heavy Snow
        let snow24h = hourly.reduce(0.0) { $0 + $1.snowCm }
        if let snowIdx = hourly.firstIndex(where: { $0.snowCm >= 0.4 || [73, 75, 86].contains($0.weatherCode) }) {
            let h = hourly[snowIdx]
            let heavy = snow24h >= 4.0 || h.snowCm >= 1.5
            alerts.append(WeatherAlertItem(
                id: "snow",
                title: heavy ? "暴雪 / 强降雪预警" : "降雪提醒",
                detail: String(format: "未来24小时累计降雪约 %.1f cm，注意保暖防滑", max(snow24h, h.snowCm)),
                timeWindow: snowIdx == 0 ? "当前生效" : "预计 \(hhmmFromISO(h.id)) 起",
                symbolName: "cloud.snow.fill",
                severity: heavy ? .severe : .advisory
            ))
        }

        // 5. High Wind / Gale
        if let windIdx = hourly.firstIndex(where: { $0.windGustsKmh >= 50 || $0.windSpeedKmh >= 38 }) {
            let h = hourly[windIdx]
            alerts.append(WeatherAlertItem(
                id: "wind",
                title: "大风预警",
                detail: String(format: "阵风可达 %d km/h，户外注意高空坠物", Int(round(max(h.windGustsKmh, h.windSpeedKmh)))),
                timeWindow: windIdx == 0 ? "当前生效" : "预计 \(hhmmFromISO(h.id)) 起",
                symbolName: "wind",
                severity: h.windGustsKmh >= 65 ? .severe : .warning
            ))
        }

        // 6. Extreme Heat or Cold / Sharp Temp Drop
        if let maxH = hourly.max(by: { $0.temperatureC < $1.temperatureC }), maxH.temperatureC >= 35.0 {
            alerts.append(WeatherAlertItem(
                id: "heat",
                title: "高温预警",
                detail: String(format: "最高气温可达 %d℃，注意防暑降温与补水", Int(round(maxH.temperatureC))),
                timeWindow: "预计 \(hhmmFromISO(maxH.id)) 达峰",
                symbolName: "thermometer.sun.fill",
                severity: maxH.temperatureC >= 38.0 ? .severe : .warning
            ))
        } else if let minH = hourly.min(by: { $0.temperatureC < $1.temperatureC }), minH.temperatureC <= -5.0 {
            alerts.append(WeatherAlertItem(
                id: "cold",
                title: "寒潮 / 严寒提醒",
                detail: String(format: "最低气温降至 %d℃，体感寒冷请注意添衣", Int(round(minH.temperatureC))),
                timeWindow: "预计 \(hhmmFromISO(minH.id)) 最低",
                symbolName: "thermometer.snowflake",
                severity: minH.temperatureC <= -12.0 ? .severe : .advisory
            ))
        } else if daily.count >= 2 && (daily[0].tempMaxC - daily[1].tempMaxC) >= 8.0 {
            let drop = Int(round(daily[0].tempMaxC - daily[1].tempMaxC))
            alerts.append(WeatherAlertItem(
                id: "temp_drop",
                title: "剧烈降温提醒",
                detail: "明日最高气温将骤降 \(drop)℃，注意及时增衣",
                timeWindow: "明日生效",
                symbolName: "arrow.down.right.circle.fill",
                severity: .advisory
            ))
        }

        // 7. Heavy Air Pollution
        if let aq = airQuality, aq.aqiCN >= 151 {
            alerts.append(WeatherAlertItem(
                id: "aqi",
                title: "空气质量\(aq.levelLabel)",
                detail: "当前 AQI (CN) 为 \(aq.aqiCN)，建议减少户外剧烈运动",
                timeWindow: "当前生效",
                symbolName: "aqi.high",
                severity: aq.aqiCN >= 201 ? .severe : .warning
            ))
        }

        return Array(alerts.prefix(3))
    }

    // MARK: - City Search & Management

    func searchCities(query: String) {
        searchDebounce?.cancel()
        searchTask?.cancel()

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 1 else {
            searchResults = []
            isSearching = false
            return
        }

        isSearching = true
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "https://geocoding-api.open-meteo.com/v1/search?name=\(encoded)&count=8&language=zh&format=json") else {
                DispatchQueue.main.async { self.isSearching = false }
                return
            }

            let task = self.session.dataTask(with: url) { [weak self] data, _, _ in
                guard let self = self else { return }
                var cities: [WeatherCity] = []
                if let data = data,
                   let res = try? JSONDecoder().decode(OpenMeteoGeocodeResponse.self, from: data),
                   let items = res.results {
                    cities = items.map {
                        WeatherCity(
                            name: $0.name,
                            admin1: $0.admin1,
                            country: $0.country,
                            latitude: $0.latitude,
                            longitude: $0.longitude
                        )
                    }
                }
                DispatchQueue.main.async {
                    self.searchResults = cities
                    self.isSearching = false
                }
            }
            self.searchTask = task
            task.resume()
        }
        searchDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func selectCity(_ city: WeatherCity) {
        var next = settings
        next.autoLocate = false
        next.selectedCity = city
        if !next.savedCities.contains(where: { $0.id == city.id }) {
            next.savedCities.insert(city, at: 0)
            if next.savedCities.count > 6 {
                next.savedCities = Array(next.savedCities.prefix(6))
            }
        }
        settings = next
        searchResults = []
        refresh(force: true)
    }

    func enableAutoLocate() {
        var next = settings
        next.autoLocate = true
        settings = next
        searchResults = []
        refresh(force: true)
    }

    func removeSavedCity(_ city: WeatherCity) {
        var next = settings
        next.savedCities.removeAll { $0.id == city.id }
        if next.selectedCity?.id == city.id {
            next.selectedCity = next.savedCities.first
            if next.selectedCity == nil {
                next.autoLocate = true
            }
        }
        settings = next
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
