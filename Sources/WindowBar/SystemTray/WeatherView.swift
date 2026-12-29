import SwiftUI

// MARK: - Forecast Display Mode (Matches Apple Weather 3-mode Switcher)

enum WeatherForecastMode: String, CaseIterable, Identifiable {
    case condition
    case precipitation
    case wind

    var id: String { rawValue }
}

// MARK: - Weather Forecast View (Embedded in Shared Calendar/Weather Panel)

struct WeatherPanelView: View {
    @ObservedObject var weather: WeatherDataManager
    @Binding var showCityPicker: Bool

    @State private var forecastMode: WeatherForecastMode = .condition
    @State private var searchQuery: String = ""
    @FocusState private var searchFocused: Bool

    private static let rainColor = Color(red: 0.24, green: 0.68, blue: 1.0)
    private static let snowColor = Color(red: 0.78, green: 0.92, blue: 1.0)

    var body: some View {
        VStack(spacing: 0) {
            weatherTopBar
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 8)

            if showCityPicker {
                cityPickerView
            } else if let snap = weather.snapshot {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 10) {
                        heroCard(snap)

                        if !snap.alerts.isEmpty {
                            alertsSection(snap.alerts)
                        }

                        if let aq = snap.airQuality {
                            airQualityCard(aq)
                        }

                        if !snap.hourlySlots.isEmpty {
                            hourlySection(snap)
                        }

                        if !snap.daily.isEmpty {
                            dailySection(snap)
                        }

                        detailMetricsGrid(snap)
                        footerBar
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
            } else if weather.isLoading {
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                        .scaleEffect(0.85)
                    Text("正在获取天气数据...")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "cloud.slash")
                        .font(.system(size: 28))
                        .foregroundColor(.secondary)
                    Text(weather.errorMessage ?? "暂无天气数据")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("重新加载") {
                        weather.refresh(force: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: showCityPicker) { shown in
            if shown {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    searchFocused = true
                }
            } else {
                searchQuery = ""
                weather.searchResults = []
            }
        }
    }

    // MARK: - Top Bar

    private var weatherTopBar: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    showCityPicker.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: weather.settings.autoLocate ? "location.fill" : "mappin.and.ellipse")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(PanelPalette.ink)
                    Text(weather.snapshot?.cityName ?? (weather.settings.selectedCity?.name ?? "定位中..."))
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: showCityPicker ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("切换城市或搜索地区")

            Spacer()

            HStack(spacing: 4) {
                Button {
                    weather.settings.useCelsius.toggle()
                } label: {
                    Text(weather.unitSymbol)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 24)
                        .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("切换摄氏度 / 华氏度")

                Button {
                    weather.refresh(force: true)
                } label: {
                    Group {
                        if weather.isLoading {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.72)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .frame(width: 26, height: 24)
                    .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(weather.isLoading)
                .help("刷新天气")
            }
        }
    }

    // MARK: - Hero Card (Clean Two-Row Layout, Zero Collision)

    private func heroCard(_ snap: WeatherSnapshot) -> some View {
        let cond = WeatherConditionInfo.from(code: snap.current.weatherCode, isDay: snap.current.isDay)
        let today = snap.daily.first

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(weather.formatTemp(snap.current.temperatureC))
                        .font(.system(size: 38, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cond.label)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        if !snap.citySubtitle.isEmpty {
                            Text(snap.citySubtitle)
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: cond.symbolName)
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 36))
                    .shadow(color: cond.accentColor.opacity(0.28), radius: 8, y: 2)
            }

            Divider().opacity(0.25)

            HStack(spacing: 12) {
                if let t = today {
                    Label("最高 \(weather.formatTemp(t.tempMaxC))", systemImage: "arrow.up")
                        .labelStyle(CompactStatLabelStyle())
                    Label("最低 \(weather.formatTemp(t.tempMinC))", systemImage: "arrow.down")
                        .labelStyle(CompactStatLabelStyle())
                }
                Spacer(minLength: 0)
                Text("体感 \(weather.formatTemp(snap.current.apparentTempC))")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            cond.accentColor.opacity(0.19),
                            cond.accentColor.opacity(0.05)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cond.accentColor.opacity(0.22), lineWidth: 0.7)
        )
    }

    // MARK: - Extreme Weather Alerts Banner

    private func alertsSection(_ alerts: [WeatherAlertItem]) -> some View {
        VStack(spacing: 6) {
            ForEach(alerts) { alert in
                let tint: Color = {
                    switch alert.severity {
                    case .severe: return Color(red: 1.0, green: 0.27, blue: 0.23)
                    case .warning: return Color(red: 1.0, green: 0.58, blue: 0.0)
                    case .advisory: return Color(red: 0.25, green: 0.65, blue: 0.98)
                    }
                }()

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: alert.symbolName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(tint)
                        .frame(width: 18, height: 18)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(alert.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(alert.timeWindow)
                                .font(.system(size: 9.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundColor(tint)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(tint.opacity(0.16), in: Capsule())
                        }
                        Text(alert.detail)
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(tint.opacity(0.26), lineWidth: 0.7)
                )
            }
        }
    }

    // MARK: - AQI Card (Apple Weather Style)

    private func airQualityCard(_ aq: AirQualityInfo) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(aq.aqiCN) - \(aq.levelLabel)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Spacer()
                Text("空气质量")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }

            GeometryReader { geo in
                let w = geo.size.width
                let dotX = max(4, min(w - 4, w * aq.normalizedPosition))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.22, green: 0.80, blue: 0.42),
                                    Color(red: 0.96, green: 0.82, blue: 0.16),
                                    Color(red: 1.0, green: 0.54, blue: 0.14),
                                    Color(red: 0.95, green: 0.24, blue: 0.28),
                                    Color(red: 0.64, green: 0.26, blue: 0.82),
                                    Color(red: 0.52, green: 0.10, blue: 0.22)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: 5)

                    Circle()
                        .fill(Color.white)
                        .frame(width: 8, height: 8)
                        .shadow(color: Color.black.opacity(0.35), radius: 1.5, y: 0.5)
                        .offset(x: dotX - 4)
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 10)

            HStack {
                Text("当前 AQI (CN) 为 \(aq.aqiCN)")
                Spacer()
                if aq.pm25 > 0 {
                    Text("PM2.5  \(Int(round(aq.pm25)))")
                        .monospacedDigit()
                }
            }
            .font(.system(size: 10))
            .foregroundColor(.secondary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    // MARK: - Multi-Mode 24-Hour Timeline (Apple Weather Style)

    private func hourlySection(_ snap: WeatherSnapshot) -> some View {
        let hasSnow = snap.hourlySlots.contains { slot in
            if case .hour(let h) = slot { return h.precipKind == .snow || h.precipKind == .mixed }
            return false
        }
        let precipTabIcon = hasSnow ? "snowflake" : "cloud.rain.fill"

        let headerTitle: String
        let headerSub: String
        switch forecastMode {
        case .condition:
            headerTitle = "天气状况"
            headerSub = "气温 (\(weather.unitSymbol))"
        case .precipitation:
            headerTitle = "降水"
            headerSub = hasSnow ? "强度 · 混合雨雪概率" : "强度 · 降雨概率"
        case .wind:
            headerTitle = "风力"
            headerSub = "风速 (km/h) · 风向"
        }

        let hasActive15m = snap.minutely15.contains { $0.kind != .none }
        let showPrecipDetails = (forecastMode == .precipitation || hasActive15m || !snap.precipWindows.isEmpty)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(headerTitle)
                        .font(.system(size: 12, weight: .semibold))
                    Text(headerSub)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    modePillButton(.condition, symbol: "cloud.fill", help: "天气状况与气温")
                    modePillButton(.precipitation, symbol: precipTabIcon, help: "降水强度与具体时间")
                    modePillButton(.wind, symbol: "wind", help: "风速与风向")
                }
                .padding(2.5)
                .background(Color.primary.opacity(0.07), in: Capsule())
            }

            if showPrecipDetails {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: hasSnow ? "snowflake" : "drop.fill")
                            .font(.system(size: 10))
                            .foregroundColor(hasSnow ? Self.snowColor : Self.rainColor)
                            .padding(.top, 1.5)
                        Text(snap.precipSummary)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.primary.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if hasActive15m {
                        minutely15Chart(snap.minutely15)
                    }

                    if !snap.precipWindows.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(snap.precipWindows.prefix(4)) { win in
                                    let tint = (win.kind == .snow) ? Self.snowColor : Self.rainColor
                                    HStack(spacing: 4) {
                                        Text(win.timeRange)
                                            .fontWeight(.semibold)
                                            .monospacedDigit()
                                        Text("\(win.kindLabel) \(win.amountText)")
                                            .foregroundColor(.secondary)
                                    }
                                    .font(.system(size: 9.5))
                                    .lineLimit(1)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(tint.opacity(0.14), in: Capsule())
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(snap.hourlySlots) { slot in
                        switch slot {
                        case .sunEvent(_, let timeLabel, let isSunrise):
                            sunEventSlotView(timeLabel: timeLabel, isSunrise: isSunrise)
                        case .hour(let item):
                            hourlySlotView(item)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func modePillButton(_ mode: WeatherForecastMode, symbol: String, help: String) -> some View {
        let selected = (forecastMode == mode)
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                forecastMode = mode
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(selected ? .primary : .secondary)
                .frame(width: 34, height: 24)
                .background(selected ? Color.primary.opacity(0.15) : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func minutely15Chart(_ slots: [PrecipitationSlot15m]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("未来 2 小时 · 每 15 分钟强度")
                .font(.system(size: 9))
                .foregroundColor(.secondary)

            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(slots.enumerated()), id: \.element.id) { idx, s in
                    let barColor: Color = (s.kind == .snow) ? Self.snowColor : Self.rainColor
                    let showTick = (idx == 0 || idx == 2 || idx == 4 || idx == slots.count - 1)
                    VStack(spacing: 3) {
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(Color.primary.opacity(0.07))
                                .frame(height: 22)
                            if s.intensity > 0 {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(barColor)
                                    .frame(height: max(4, 22 * CGFloat(s.intensity)))
                            }
                        }
                        Text(showTick ? s.timeLabel : "")
                            .font(.system(size: 8))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .frame(height: 10)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var hourlyCardHeight: CGFloat {
        forecastMode == .precipitation ? 84 : 78
    }

    private func sunEventSlotView(timeLabel: String, isSunrise: Bool) -> some View {
        VStack(spacing: 0) {
            Text(timeLabel)
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(Color(red: 1.0, green: 0.72, blue: 0.22))
                .lineLimit(1)

            Spacer(minLength: 0)

            Image(systemName: isSunrise ? "sunrise.fill" : "sunset.fill")
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 16))

            Spacer(minLength: 0)

            Text(isSunrise ? "日出" : "日落")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.primary.opacity(0.9))
                .lineLimit(1)
        }
        .padding(.vertical, 7)
        .frame(width: 46, height: hourlyCardHeight)
        .background(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(Color(red: 1.0, green: 0.72, blue: 0.22).opacity(0.09))
        )
    }

    private func hourlySlotView(_ item: HourlyForecastItem) -> some View {
        let isNow = (item.hourLabel == "现在")
        let cond = WeatherConditionInfo.from(code: item.weatherCode, isDay: item.isDay)

        return VStack(spacing: 0) {
            Text(item.hourLabel)
                .font(.system(size: 10, weight: isNow ? .semibold : .regular))
                .foregroundColor(isNow ? PanelPalette.ink : .secondary)
                .lineLimit(1)

            Spacer(minLength: 0)

            switch forecastMode {
            case .condition:
                VStack(spacing: 1.5) {
                    Image(systemName: cond.symbolName)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 15))
                        .frame(height: 18)

                    if item.precipProb >= 20 {
                        Text("\(item.precipProb)%")
                            .font(.system(size: 8.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundColor(item.precipKind == .snow ? Self.snowColor : Self.rainColor)
                            .lineLimit(1)
                            .frame(height: 10)
                    } else {
                        Color.clear.frame(height: 10)
                    }
                }

                Spacer(minLength: 0)

                Text(weather.formatTemp(item.temperatureC))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)

            case .precipitation:
                let level = item.precipIntensityLevel
                let barColor: Color = (item.precipKind == .snow) ? Self.snowColor : Self.rainColor
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                        .frame(width: 18, height: 34)

                    if level > 0 {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(barColor.opacity(0.88))
                            .frame(width: 18, height: max(5, 34 * CGFloat(level)))
                    }

                    VStack(spacing: 0) {
                        Spacer()
                        Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 16, height: 0.6)
                        Spacer()
                        Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 16, height: 0.6)
                        Spacer()
                    }
                    .frame(width: 18, height: 34)
                }

                Spacer(minLength: 0)

                Text("\(item.precipProb)%")
                    .font(.system(size: 10, weight: item.precipProb >= 30 ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundColor(item.precipProb >= 30 ? barColor : .secondary)
                    .lineLimit(1)

            case .wind:
                Image(systemName: "location.north.fill")
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 0.36, green: 0.76, blue: 0.86))
                    .rotationEffect(.degrees(item.windDirectionDeg + 180))

                Spacer(minLength: 0)

                VStack(spacing: 0) {
                    Text("\(Int(round(item.windSpeedKmh)))")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                    Text("km/h")
                        .font(.system(size: 8))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 7)
        .frame(width: 44, height: hourlyCardHeight)
        .background(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(isNow ? Color.primary.opacity(0.12) : Color.primary.opacity(0.045))
        )
    }

    // MARK: - 7-Day Forecast (Zero-Overlap Apple Weather Layout)

    private func dailySection(_ snap: WeatherSnapshot) -> some View {
        let weekMin = snap.daily.map(\.tempMinC).min() ?? 0
        let weekMax = snap.daily.map(\.tempMaxC).max() ?? 30
        let span = max(weekMax - weekMin, 1.0)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: forecastMode == .precipitation ? "cloud.rain" : "calendar")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Text(forecastMode == .precipitation ? "7天降水时段分布" : "7天预报")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                if forecastMode == .precipitation {
                    Text("0时 → 24时")
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary.opacity(0.75))
                }
            }
            .padding(.bottom, 2)

            ForEach(Array(snap.daily.enumerated()), id: \.element.id) { idx, day in
                if forecastMode == .precipitation {
                    dailyPrecipitationRow(day: day, isToday: idx == 0)
                } else {
                    dailyTemperatureRow(
                        day: day,
                        isToday: idx == 0,
                        currentTempC: snap.current.temperatureC,
                        weekMin: weekMin,
                        span: span
                    )
                }

                if idx < snap.daily.count - 1 {
                    Divider().opacity(0.28)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func dailyTemperatureRow(
        day: DailyForecastItem,
        isToday: Bool,
        currentTempC: Double,
        weekMin: Double,
        span: Double
    ) -> some View {
        let cond = WeatherConditionInfo.from(code: day.weatherCode, isDay: true)
        let lowRatio = CGFloat((day.tempMinC - weekMin) / span)
        let highRatio = CGFloat((day.tempMaxC - weekMin) / span)
        let curRatio = CGFloat(min(max((currentTempC - weekMin) / span, 0), 1))

        return HStack(spacing: 8) {
            // Stacked weekday + short date (compact 40px, zero horizontal crowding)
            VStack(alignment: .leading, spacing: 1) {
                Text(day.weekdayLabel)
                    .font(.system(size: 11.5, weight: isToday ? .semibold : .medium))
                    .lineLimit(1)
                Text(day.shortDateLabel)
                    .font(.system(size: 9))
                    .monospacedDigit()
                    .foregroundColor(.secondary.opacity(0.8))
                    .lineLimit(1)
            }
            .frame(width: 38, alignment: .leading)

            // Icon + probability stacked underneath (exact Apple Weather layout, never clips "100%")
            VStack(spacing: 1) {
                Image(systemName: cond.symbolName)
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 14))
                    .frame(height: 16)
                if day.precipProbMax >= 20 {
                    Text("\(day.precipProbMax)%")
                        .font(.system(size: 8.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(day.primaryPrecipKind == .snow ? Self.snowColor : Self.rainColor)
                        .lineLimit(1)
                }
            }
            .frame(width: 34)

            Text(weather.formatTemp(day.tempMinC))
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.secondary)
                .lineLimit(1)
                .frame(width: 30, alignment: .trailing)

            GeometryReader { geo in
                let w = geo.size.width
                let startX = max(0, min(w - 6, w * lowRatio))
                let barW = max(6, w * max(0.06, highRatio - lowRatio))
                let dotX = max(3.5, min(w - 3.5, w * curRatio))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                        .frame(height: 4.5)
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.30, green: 0.72, blue: 0.98),
                                    Color(red: 0.98, green: 0.68, blue: 0.22)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: min(barW, w - startX), height: 4.5)
                        .offset(x: startX)

                    if isToday {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 6.5, height: 6.5)
                            .shadow(color: Color.black.opacity(0.35), radius: 1.2)
                            .offset(x: dotX - 3.25)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 14)

            Text(weather.formatTemp(day.tempMaxC))
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 30, alignment: .trailing)
        }
        .padding(.vertical, 3.5)
    }

    private func dailyPrecipitationRow(day: DailyForecastItem, isToday: Bool) -> some View {
        let iconName: String = {
            switch day.primaryPrecipKind {
            case .snow: return "snowflake"
            case .mixed: return "cloud.sleet.fill"
            case .rain, .none: return "drop.fill"
            }
        }()
        let iconTint: Color = (day.primaryPrecipKind == .snow) ? Self.snowColor : Self.rainColor

        return HStack(spacing: 7) {
            Text(day.weekdayLabel)
                .font(.system(size: 11.5, weight: isToday ? .semibold : .medium))
                .lineLimit(1)
                .frame(width: 30, alignment: .leading)

            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(day.precipBlocks12) { block in
                    let fill: Color = (block.kind == .snow) ? Self.snowColor : Self.rainColor
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 18)

                        if block.intensity > 0 {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(fill.opacity(0.92))
                                .frame(height: max(3.5, 18 * CGFloat(block.intensity)))
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .strokeBorder(block.isCurrentBlock ? Color.white.opacity(0.9) : Color.clear, lineWidth: 1.1)
                    )
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 18)

            Text(day.amountLabel)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundColor(day.precipSumMm > 0 || day.snowSumCm > 0 ? .primary : .secondary.opacity(0.65))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 44, alignment: .trailing)

            HStack(spacing: 2.5) {
                Image(systemName: iconName)
                    .font(.system(size: 9.5))
                    .foregroundColor(day.precipProbMax >= 20 ? iconTint : .secondary.opacity(0.5))
                Text("\(day.precipProbMax)%")
                    .font(.system(size: 10, weight: day.precipProbMax >= 30 ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundColor(day.precipProbMax >= 30 ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(width: 46, alignment: .trailing)
        }
        .padding(.vertical, 4)
    }

    // MARK: - 2x2 Detail Metrics Grid (Spacious, Replaces Cramped 4-Col Strip & Duplicate Footer)

    private func detailMetricsGrid(_ snap: WeatherSnapshot) -> some View {
        let cur = snap.current
        let today = snap.daily.first

        return LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
            spacing: 8
        ) {
            detailTile(
                icon: "humidity.fill",
                tint: Color(red: 0.25, green: 0.65, blue: 0.98),
                title: "湿度",
                value: "\(cur.humidity)%",
                subtitle: "降水概率 \(cur.precipProb)%"
            )
            detailTile(
                icon: "wind",
                tint: Color(red: 0.36, green: 0.76, blue: 0.78),
                title: "风力 · \(weather.windDirectionText(cur.windDirectionDeg))",
                value: "\(Int(round(cur.windSpeedKmh))) km/h",
                subtitle: "阵风 \(Int(round(cur.windGustsKmh))) km/h"
            )
            detailTile(
                icon: "sun.max.trianglebadge.exclamationmark",
                tint: Color(red: 0.98, green: 0.65, blue: 0.20),
                title: "紫外线",
                value: "\(Int(round(cur.uvIndex))) · \(weather.uvLevelText(cur.uvIndex))",
                subtitle: "气压 \(Int(round(cur.pressureHpa))) hPa"
            )
            detailTile(
                icon: "sunrise.fill",
                tint: Color(red: 1.0, green: 0.72, blue: 0.22),
                title: "日出与日落",
                value: today?.sunrise ?? "--:--",
                subtitle: "日落 \(today?.sunset ?? "--:--")"
            )
        }
    }

    private func detailTile(icon: String, tint: Color, title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                    .foregroundColor(tint)
                Text(title)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.048), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Minimal Footer

    private var footerBar: some View {
        HStack {
            Toggle("状态栏显示温度", isOn: $weather.settings.showTempInStatusBar)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
            Spacer()
            Text(weather.lastUpdatedText)
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundColor(.secondary.opacity(0.75))
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    // MARK: - City Picker & Search

    private var cityPickerView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("搜索城市（中文或英文，如：武汉、上海、Tokyo）", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                    .onChange(of: searchQuery) { q in
                        weather.searchCities(query: q)
                    }
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                        weather.searchResults = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            .padding(.horizontal, 14)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        weather.enableAutoLocate()
                        withAnimation(.easeInOut(duration: 0.14)) {
                            showCityPicker = false
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "location.fill")
                                .font(.system(size: 11.5))
                                .foregroundColor(PanelPalette.ink)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("自动定位当前城市")
                                    .font(.system(size: 12, weight: .medium))
                                Text("根据当前网络位置自动更新天气")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if weather.settings.autoLocate {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(PanelPalette.ink)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            weather.settings.autoLocate ? Color.primary.opacity(0.12) : Color.primary.opacity(0.045),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if weather.isSearching {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("正在搜索...")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .padding(.top, 6)
                    } else if !searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                        if weather.searchResults.isEmpty {
                            Text("未找到匹配城市")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .padding(.top, 6)
                        } else {
                            Text("搜索结果")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.secondary)
                                .padding(.top, 4)

                            ForEach(weather.searchResults) { city in
                                cityRow(city: city, isSelected: false, removable: false)
                            }
                        }
                    } else if !weather.settings.savedCities.isEmpty {
                        Text("常用城市")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.secondary)
                            .padding(.top, 4)

                        ForEach(weather.settings.savedCities) { city in
                            let selected = !weather.settings.autoLocate && weather.settings.selectedCity?.id == city.id
                            cityRow(city: city, isSelected: selected, removable: true)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
    }

    private func cityRow(city: WeatherCity, isSelected: Bool, removable: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                weather.selectCity(city)
                withAnimation(.easeInOut(duration: 0.14)) {
                    showCityPicker = false
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "mappin.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(isSelected ? PanelPalette.ink : .secondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(city.name)
                            .font(.system(size: 12, weight: .medium))
                        if !city.subtitle.isEmpty {
                            Text(city.subtitle)
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(PanelPalette.ink)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if removable {
                Button {
                    weather.removeSavedCity(city)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary.opacity(0.75))
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("移除常用城市")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isSelected ? Color.primary.opacity(0.12) : Color.primary.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
    }
}

private struct CompactStatLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.secondary)
            configuration.title
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundColor(.primary.opacity(0.85))
        }
    }
}


// MARK: - Standalone Weather Tray Popover & Controller

struct TrayWeatherSnapshot: Equatable {
    var symbolName: String
    var tempText: String
    var cityName: String
    var conditionText: String
    var tooltip: String
}

private struct StandaloneWeatherContainer: View {
    @ObservedObject var weather = WeatherDataManager.shared
    @State private var showCityPicker = false

    var body: some View {
        WeatherPanelView(weather: weather, showCityPicker: $showCityPicker)
            .padding(.top, 8)
            .frame(width: 344, height: 576)
    }
}

final class WeatherTrayController: NSObject {
    private let panel: GlassPopoverPanel
    private let hostingVC: NSHostingController<StandaloneWeatherContainer>
    private let weather = WeatherDataManager.shared
    private var weatherObserver: Any?

    var onWillOpen: (() -> Void)?
    var onSummaryChanged: (() -> Void)?
    var isShown: Bool { panel.isShown }

    override init() {
        hostingVC = NSHostingController(rootView: StandaloneWeatherContainer())
        panel = GlassPopoverPanel(contentViewController: hostingVC)
        super.init()

        weatherObserver = weather.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.onSummaryChanged?() }
        }
        weather.refreshIfStale(maxAge: 1800)
    }

    func currentSnapshot() -> TrayWeatherSnapshot {
        if let w = weather.snapshot {
            let cond = WeatherConditionInfo.from(code: w.current.weatherCode, isDay: w.current.isDay)
            let temp = "\(Int(round(w.current.temperatureC)))°"
            return TrayWeatherSnapshot(
                symbolName: cond.menuBarSymbolName,
                tempText: temp,
                cityName: w.cityName,
                conditionText: cond.label,
                tooltip: "\(w.cityName) · \(cond.label) \(temp)C\n左键打开天气预报 · 右键刷新"
            )
        }
        return TrayWeatherSnapshot(
            symbolName: "cloud.sun",
            tempText: "--°",
            cityName: "",
            conditionText: "加载中",
            tooltip: "天气预报 · 点击查看详情"
        )
    }

    func toggle(above taskbar: TaskbarPanel, anchor: NSView) {
        if panel.isShown {
            let same = panel.currentHost === taskbar
            closePopover()
            if same { return }
        }
        onWillOpen?()
        weather.refreshIfStale(maxAge: 900)
        panel.show(above: taskbar, anchor: anchor, size: NSSize(width: 344, height: 576))
    }

    func refreshNow() {
        weather.refresh(force: true)
    }

    func closePopover() {
        panel.closePanel()
    }
}
