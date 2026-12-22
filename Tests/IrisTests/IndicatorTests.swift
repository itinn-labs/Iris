import Foundation
import Testing
@testable import Iris

private func sample(_ stamp: String, _ price: Double = 10) -> Candle {
    let time = ISO8601DateFormatter().date(from: stamp)!
    return Candle(time: Int(time.timeIntervalSince1970), open: price, high: price + 1,
                  low: price - 1, close: price, volume: 100)
}

@Test func chicagoTradingDayAndExtremes() {
    let bars = [
        sample("2026-01-05T22:00:00Z"),
        sample("2026-01-05T23:00:00Z", 5),
        sample("2026-01-06T06:00:00Z", 14),
        sample("2026-01-06T17:00:00Z", 8),
        sample("2026-07-06T21:00:00Z"),
        sample("2026-07-06T22:00:00Z")
    ]
    for interval in [Interval.minute, .five, .fifteen, .hour] {
        let groups = TradingPeriods(bars, instrument: .catalog[0], interval: interval).periods
        #expect(groups.map(\.first) == [0, 1, 4, 5])
        #expect(groups[1].high == 2 && groups[1].low == 1)
    }
    let stock = TradingPeriods(bars, instrument: .catalog[1], interval: .hour)
    #expect(stock.periods.map(\.first) == [0, 2, 4])
}

@Test func cashSessionAndHalfHourOpen() {
    let morning = sample("2026-07-06T13:00:00Z")
    let hourly = TradingPeriods([morning], instrument: .catalog[0], interval: .hour)
    #expect(hourly.spans.map(\.session) == [.pre, .regular])
    #expect(hourly.spans[0].end == 0 && hourly.spans[1].start == 0)

    let winter = [
        sample("2026-01-05T08:55:00Z"), sample("2026-01-05T09:00:00Z"),
        sample("2026-01-05T14:25:00Z"), sample("2026-01-05T14:30:00Z"),
        sample("2026-01-05T21:00:00Z"), sample("2026-01-05T23:00:00Z"),
        sample("2026-01-06T01:00:00Z"), sample("2026-01-11T23:00:00Z")
    ]
    let spans = TradingPeriods(winter, instrument: .catalog[0], interval: .five).spans
    #expect(spans.map(\.session) == [.overnight, .pre, .regular, .post, .post, .overnight, .overnight])
    #expect(spans.map(\.start) == [-0.5, 0.5, 2.5, 3.5, 4.5, 5.5, 6.5])
}

@Test func weeklyDailyBarsUseTradingDates() {
    let bars = [
        sample("2025-12-26T06:00:00Z"), sample("2025-12-29T06:00:00Z", 12),
        sample("2026-01-02T06:00:00Z", 8), sample("2026-01-05T06:00:00Z")
    ]
    let weekly = TradingPeriods(bars, instrument: .catalog[0], interval: .day)
    #expect(weekly.spans.isEmpty)
    #expect(weekly.periods.map(\.first) == [0, 1, 3])
    #expect(weekly.periods[1].high == 1 && weekly.periods[1].low == 2)
}

@Test func demoSessionsAcrossWeekend() throws {
    let mes = Instrument.catalog[0]
    var demo = Demo(mes, .hour)
    let now = try #require(ISO8601DateFormatter().date(from: "2026-12-15T17:00:00Z"))
    let bars = demo.history(at: now, close: 100)
    let periods = TradingPeriods(bars, instrument: mes, interval: .hour).periods
    let monday = periods[periods.count - 2].first
    #expect(bars[monday].time == sample("2026-12-13T23:00:00Z").time)
    #expect(bars[monday - 1].time == sample("2026-12-11T21:00:00Z").time)
    #expect(periods.last?.first == monday + 23)

    var minute = Demo(mes, .minute)
    let detail = minute.history(at: now, close: 100)
    let latest = try #require(TradingPeriods(detail, instrument: mes, interval: .minute).periods.last)
    let hourly = try #require(periods.last)
    #expect(detail[latest.first].time == bars[hourly.first].time)
    #expect(detail[latest.high].high == bars[hourly.high].high)
    #expect(detail[latest.low].low == bars[hourly.low].low)
}

@Test func fourHourTradingWeekAndDemo() throws {
    let mes = Instrument.catalog[0]
    let interval = try #require(Interval(rawValue: "4h"))
    #expect(interval.seconds == 14400)
    for open in ["2026-01-04T23:00:00Z", "2026-07-05T22:00:00Z"] {
        let start = sample(open).time
        let now = Date(timeIntervalSince1970: Double(start + 18 * 3600))
        var demo = Demo(mes, interval)
        let bars = demo.history(at: now, close: mes.demoPrice)
        let groups = TradingPeriods(bars, instrument: mes, interval: interval)
        let week = try #require(groups.periods.last)
        #expect(bars[week.first].time == start)
        #expect(groups.spans.isEmpty)
        let vwap = try #require(Indicators().priceLines(bars, periods: groups).last)
        #expect(vwap.breaks.contains(week.first))
        var hourly = Demo(mes, .hour)
        let hours = hourly.history(at: now, close: mes.demoPrice).filter { $0.time >= start }
        #expect(hourly.reference == demo.reference)
        for i in week.first..<bars.count {
            let end = i + 1 < bars.count ? bars[i + 1].time : Int.max
            let slice = hours.filter { $0.time >= bars[i].time && $0.time < end }
            #expect(slice.count <= 4 && slice.first?.time == bars[i].time)
            #expect(slice.first?.open == bars[i].open && slice.last?.close == bars[i].close)
            #expect(slice.map(\.high).max() == bars[i].high && slice.map(\.low).min() == bars[i].low)
            #expect(slice.map(\.volume).reduce(0, +) == bars[i].volume)
        }
    }
}

@Test func wilderRSIAndEMA() throws {
    let defaults = RSISettings()
    #expect(defaults.length == 14 && defaults.source == .close && defaults.showEMA && defaults.emaLength == 14)
    #expect(defaults.upper == 70 && defaults.lower == 30 && defaults.showBands)
    #expect(defaults.background && defaults.overbought && defaults.oversold)
    var bars = (0..<18).map { i in
        Candle(time: i, open: 100, high: 120, low: 0, close: Double(i), volume: 10)
    }
    let rising = defaults.calculate(bars)
    #expect(rising.prefix(14).allSatisfy { $0 == nil })
    #expect(rising[14]?.value == 100)
    #expect(defaults.calculate(bars.reversed())[14]?.value == 0)
    #expect(RSISettings(source: .open).calculate(bars)[14]?.value == 50)
    for (i, close) in [10.0, 11, 10, 12, 11].enumerated() { bars[i].close = close }
    let settings = RSISettings(length: 3, emaLength: 3)
    let values = settings.calculate(bars)
    #expect(values[3]?.value == 75 && values[3]?.ema == 75)
    let next = try #require(values[4])
    #expect(abs(next.value - 54.545454545) < 1e-8)
    #expect(abs(next.ema - 64.772727273) < 1e-8)
}

@Test func revisedCandleUpdatesBothIndicators() {
    var history = Series()
    history.put(sample("2026-12-15T12:00:00Z", 11))
    history.put(sample("2026-12-15T12:05:00Z", 12))
    history.put(sample("2026-12-15T12:10:00Z", 13))
    let settings = RSISettings(length: 2)
    #expect(settings.calculate(history.candles)[2]?.value == 100)
    history.put(sample("2026-12-15T12:10:00Z", 9))
    let periods = TradingPeriods(history.candles, instrument: .catalog[0], interval: .five)
    #expect(periods.periods.first?.high == 1 && periods.periods.first?.low == 2)
    #expect(settings.calculate(history.candles)[2]?.value == 25)
}

@Test @MainActor func volumeStyleFollowsTheChartAndNamedPreset() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let presets = model.store.presets
    let request = model.store.requestID
    let custom = VolumeSettings(height: 35, opacity: 60)
    presets.current.volumeSettings = custom
    presets.save("Tall")
    presets.current.volumeSettings = VolumeSettings(height: 8, opacity: 15)
    presets.current.volume = false
    presets.save("Quiet")
    #expect(model.store.requestID == request)

    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    let charts = restored.store.presets
    #expect(!charts.current.volume && charts.current.volumeSettings == presets.current.volumeSettings)
    charts.apply("Tall")
    #expect(charts.current.volume && charts.current.volumeSettings == custom)
    #expect(custom.heightPercent(compact: true) == 35 && custom.heightPercent(compact: false) == 35)
    #expect(custom.opacityPercent(dark: true) == 60 && custom.opacityPercent(dark: false) == 60)
    charts.apply("Quiet")
    #expect(!charts.current.volume && charts.current.volumeSettings == presets.current.volumeSettings)
}

@Test @MainActor func presetRoundTrip() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let request = store.requestID
    let presets = store.presets
    presets.save("  ")
    #expect(presets.saved.isEmpty)
    presets.current.settings.length = 9
    presets.current.settings.showEMA = false
    presets.current.sessions = false
    let setup = presets.current
    presets.save("   Custom  ")
    presets.current.rsi = false
    #expect(presets.saved["Custom"] == setup)
    presets.save("Price")
    presets.apply("Custom")
    #expect(presets.current == setup)
    #expect(store.requestID == request)
    let restored = ChartPresets(defaults: defaults)
    #expect(restored.current == setup && restored.saved.count == 2)
    restored.apply("Price")
    #expect(!restored.current.rsi)
    restored.save("Custom")
    restored.remove("Price")
    #expect(ChartPresets(defaults: defaults).saved == ["Custom": restored.current])
}
