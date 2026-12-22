import Foundation
import Testing
@testable import Iris

private func bar(_ date: String, _ price: Double, _ volume: Double) -> Candle {
    let time = ISO8601DateFormatter().date(from: date)!
    return Candle(time: Int(time.timeIntervalSince1970), open: price - 1, high: price + 4,
                  low: price - 1, close: price, volume: volume)
}

@Test func hullWarmupSourceAndDirection() throws {
    let bars = (1...80).map { bar("2026-01-05T12:00:00Z", Double($0), 1) }
    let defaults = HullSettings()
    let line = defaults.line(bars)
    #expect(line.title == "HMA 56")
    #expect(line.values.count == bars.count)
    #expect(line.values.prefix(61).allSatisfy { $0 == nil })
    let first = try #require(line.values[61])
    #expect(abs(first - 60 - 1.0 / 3) < 1e-8)
    #expect(line.color(at: 62) == defaults.rising)
    #expect(defaults.calculate(Array(bars.prefix(60))).allSatisfy { $0 == nil })
    #expect(defaults.calculate([]).isEmpty)

    let short = HullSettings(length: 4, source: .open, rising: 1, falling: 2)
    var samples = Array(bars.prefix(6))
    let before = short.line(samples)
    #expect(abs((before.values[4] ?? 0) - 4) < 1e-8)
    #expect(before.color(at: 5) == 1)
    samples[5] = bars[0]
    let after = short.line(samples)
    #expect(after.values.prefix(5) == before.values.prefix(5))
    #expect(after.color(at: 5) == 2)
    #expect(short.line(Array(repeating: bars[0], count: 6)).color(at: 5) == 2)
}

@Test func ribbonDefaultsAndIndependentAverages() {
    var indicators = Indicators()
    #expect(indicators.averages.map(\.title) == ["SMA 10", "EMA 55", "EMA 113", "SMA 144"])
    #expect(indicators.averages.allSatisfy { $0.enabled && $0.source == .close })
    #expect(indicators.averages.map(\.color) == [0x000000, 0x673ab7, 0x2962ff, 0x4caf50])
    #expect(indicators.ribbon && indicators.vwap && indicators.vwapColor == 0xff9800)
    let candles = [10.0, 14, 12, 16].enumerated().map {
        bar("2026-01-05T12:0\($0.offset):00Z", $0.element, 1)
    }
    indicators.averages = [
        MovingAverage(id: 1, kind: .ema, length: 3, color: 0x123456),
        MovingAverage(id: 2, kind: .ema, length: 1, color: 0x654321, source: .open),
        MovingAverage(id: 3, kind: .sma, length: 2, color: 0xabcdef),
        MovingAverage(id: 4, kind: .sma, length: 7, color: 0x000000, enabled: false)
    ]
    indicators.vwap = false
    let lines = indicators.priceLines(candles, periods: nil)
    #expect(lines.map(\.color) == [0x123456, 0x654321, 0xabcdef])
    #expect(lines[0].values == [10, 12, 12, 14])
    #expect(lines[1].values == [9, 13, 11, 15])
    #expect(lines[2].values == [nil, 12, 13, 14])
    #expect(indicators.averages[3].calculate(candles) == [nil, nil, nil, nil])
    #expect(indicators.averages[0].calculate([]).isEmpty)
    indicators.ribbon = false
    #expect(indicators.priceLines(candles, periods: nil).isEmpty)
}

@Test func sessionVWAPAndCorrections() throws {
    let indicators = Indicators(sessions: false, highLow: false, rsi: false, ribbon: false)
    var series = Series()
    series.replace([
        bar("2026-01-05T21:45:00Z", 5, 0),
        bar("2026-01-05T21:50:00Z", 9, 3),
        bar("2026-01-05T21:55:00Z", 17, 1),
        bar("2026-01-05T23:00:00Z", 19, 2),
        bar("2026-01-05T23:05:00Z", 99, 0),
        bar("2026-01-06T06:00:00Z", 29, 2)
    ])
    func vwap() throws -> PriceLine {
        let bars = series.candles
        let periods = TradingPeriods(bars, instrument: .catalog[0], interval: .five)
        return try #require(indicators.priceLines(bars, periods: periods).first)
    }
    let initial = try vwap()
    #expect(initial.breaks == [0, 3])
    #expect(initial.values == [nil, 10, 12, 20, 20, 25])
    series.put(bar("2026-01-06T06:00:00Z", 27, 6))
    let updated = try vwap()
    #expect(updated.values == [nil, 10, 12, 20, 20, 26])
}

@Test func weeklyVWAPOnDailyCandles() throws {
    let bars = [
        bar("2026-01-02T06:00:00Z", 9, 2),
        bar("2026-01-05T06:00:00Z", 19, 1),
        bar("2026-01-06T06:00:00Z", 29, 4)
    ]
    let periods = TradingPeriods(bars, instrument: .catalog[0], interval: .day)
    let vwap = try #require(Indicators().priceLines(bars, periods: periods).last)
    #expect(vwap.breaks == [0, 1])
    #expect(vwap.values == [10, 20, 28])
}

@Test @MainActor func legacyAndCustomPricePresets() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var old = Indicators()
    old.settings.length = 9
    old.sessions = false
    let encoded = try JSONEncoder().encode(old)
    var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    for key in ["volume", "volumeSettings", "ribbon", "averages", "vwap", "vwapColor", "hull", "hullSettings"] {
        legacy.removeValue(forKey: key)
    }
    defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "chartIndicators")
    defaults.set(try JSONSerialization.data(withJSONObject: ["Original": legacy]), forKey: "chartPresets")
    let presets = ChartPresets(defaults: defaults)
    #expect(presets.current.settings.length == 9 && !presets.current.sessions)
    #expect(presets.current.volume)
    let volume = presets.current.volumeSettings
    #expect(volume.heightPercent(compact: true) == 14 && volume.heightPercent(compact: false) == 16)
    #expect(volume.opacityPercent(dark: true) == 32 && volume.opacityPercent(dark: false) == 25)
    #expect(!presets.current.ribbon && !presets.current.vwap)
    #expect(presets.saved["Original"] == presets.current)
    #expect(!presets.current.hull && presets.current.hullSettings == HullSettings())
    presets.current.volume = false
    presets.current.hull = true
    presets.current.hullSettings = HullSettings(length: 21, source: .low, rising: 0x11aaff, falling: 0x22bbff)
    presets.current.ribbon = true
    presets.current.vwap = true
    presets.current.vwapColor = 0xff00ff
    presets.current.averages.removeFirst()
    presets.current.averages[0].enabled = false
    presets.current.averages[1].source = .high
    presets.current.averages.append(MovingAverage(id: 5, kind: .ema, length: 21, color: 0x11aaff))
    let custom = presets.current
    presets.save("Ribbon")
    presets.current.clear()
    let restored = ChartPresets(defaults: defaults)
    #expect(restored.current.count == 0)
    #expect(restored.current.averages == custom.averages)
    restored.apply("Ribbon")
    #expect(restored.current == custom)
    restored.apply("Original")
    #expect(restored.current.volume)
    #expect(!restored.current.ribbon && !restored.current.vwap && restored.current.settings.length == 9)
}
