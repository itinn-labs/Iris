import Foundation
import Testing
@testable import Iris

private let mes = Instrument.catalog[0]
private let start = Int(ISO8601DateFormatter().date(from: "2026-03-01T23:00:00Z")!.timeIntervalSince1970)
private func waveBars(_ count: Int) -> [Candle] {
    (0..<count).map { i in
        let price = 100 + sin(Double(i) / 8) * 10
        return Candle(time: start + i * 300, open: price, high: price + 1, low: price - 1, close: price, volume: 1)
    }
}

@Test func waveReferenceCrossesAndFlatWarmup() throws {
    let settings = WaveTrend(hourly: false)
    let bars = waveBars(120)
    let points = settings.calculate(bars, instrument: mes, interval: .five, hours: .extended)
    #expect(points.prefix(4).allSatisfy { $0 == nil })
    #expect(points.indices.filter { (points[$0]?.cross ?? 0) != 0 } == [39, 62, 88, 113])
    #expect(points[39]?.setup == false)
    #expect(points[62]?.cross == -1 && points[62]?.setup == true)
    #expect(points[88]?.cross == 1 && points[88]?.setup == true)
    let preview = settings.calculate(bars, instrument: mes, interval: .five, hours: .extended, pending: true)
    #expect(preview[88]?.fast == points[88]?.fast && preview[88]?.slow == points[88]?.slow)
    #expect(preview.compactMap { $0 }.allSatisfy { !$0.setup && $0.cross == 0 && $0.checks.isEmpty })
    let buy = try #require(points[88])
    #expect(abs(buy.slow + 55.06708044758217) < 0.0000001)
    let flat = settings.calculate(Array(repeating: bars[0], count: 100), instrument: mes, interval: .five, hours: .extended)
    #expect(flat.allSatisfy { $0 == nil })
    let strict = WaveTrend(threshold: 60, hourly: false).calculate(bars, instrument: mes, interval: .five, hours: .extended)
    #expect(!strict.compactMap { $0 }.contains { $0.setup })
}

@Test func waveRequiresCompleteSourceCoverageAndUsesCalendarCloses() throws {
    let settings = WaveTrend(hourly: false)
    let source = waveBars(89)
    var bars = source
    let last = bars[88].time
    bars[88].coveredUntil = last + 60
    let now = Date(timeIntervalSince1970: Double(last + 310))
    #expect(settings.calculate(bars, instrument: mes, interval: .five, hours: .extended, now: now)[88]?.cross == 0)
    let afterGap = bars + [waveBars(90)[89]]
    #expect(settings.calculate(afterGap, instrument: mes, interval: .five, hours: .extended, now: now)[88]?.cross == 0)
    bars[88].coveredUntil = last + 300
    #expect(settings.calculate(bars, instrument: mes, interval: .five, hours: .extended, now: now)[88]?.setup == true)

    // The MES cash session legitimately ends with a 30-minute fragment of the hourly chart.
    let short = Int(try Date("2026-03-02T20:30:00Z", strategy: .iso8601).timeIntervalSince1970)
    var hourly = source.enumerated().map { i, b in
        Candle(time: short + (i - 88) * 3600, open: b.open, high: b.high, low: b.low, close: b.close, volume: 1)
    }
    hourly[88].coveredUntil = short + 1800
    hourly.append(Candle(time: short + 18 * 3600, open: 100, high: 101, low: 99, close: 100, volume: 1))
    #expect(settings.calculate(hourly, instrument: mes, interval: .hour, hours: .regular)[88]?.setup == true)

    let first = Int(try Date("2026-03-01T06:00:00Z", strategy: .iso8601).timeIntervalSince1970)
    let months = source.enumerated().map { i, b in
        Candle(time: Interval.month.offset(first, by: i - 88, zone: mes.zone), open: b.open, high: b.high,
               low: b.low, close: b.close, volume: b.volume)
    }
    let close = try Date("2026-03-31T21:00:00Z", strategy: .iso8601)
    let rules = WaveTrend(hourly: false, weekly: true)
    #expect(rules.mode(.weekly, on: .month) == .off && rules.mode(.weekly, on: .week) == .require)
    #expect(rules.calculate(months, instrument: mes, interval: .month, hours: .extended, now: close.addingTimeInterval(-1))[88]?.cross == 0)
    #expect(rules.calculate(months, instrument: mes, interval: .month, hours: .extended, now: close)[88]?.setup == true)
}

@Test func waveConfirmedOnlyAtClose() throws {
    var bars = waveBars(89)
    let settings = WaveTrend(hourly: false)
    let time = Date(timeIntervalSince1970: Double(bars[88].time + 300))
    func calculate(_ now: Date) throws -> WaveTrend.Point {
        try #require(settings.calculate(bars, instrument: mes, interval: .five, hours: .extended, now: now)[88])
    }
    #expect(try calculate(time.addingTimeInterval(-1)).cross == 0)
    #expect(try calculate(time).setup)
    bars[88].close -= 20
    #expect(try !calculate(time).setup)
}

@Test func waveChecksWaitForCompletedHigherBars() {
    var bars = waveBars(1100)
    let settings = WaveTrend()
    let points = settings.calculate(bars, instrument: mes, interval: .five, hours: .extended)
    #expect(points[62]?.reason == "Waiting for 48 hourly bars")
    #expect(points[1007]?.four == nil)
    #expect(points[1008]?.four != nil)
    bars[1055].close += 1000
    let changed = settings.calculate(bars, instrument: mes, interval: .five, hours: .extended)
    #expect(changed[1055]?.four == points[1055]?.four)
    #expect(changed[1056]?.four == 1)
    let daily = settings.calculate(Array(bars.prefix(120)), instrument: mes, interval: .day, hours: .extended)
    #expect(daily[88]?.setup == true && daily[88]?.checks.isEmpty == true)
}

@Test func waveSundayRolloverAndCalendar() {
    var bars = waveBars(7)
    bars[5] = Candle(time: start + 4 * 86400, open: 100, high: 102, low: 99, close: 101, volume: 1)
    // Sunday 17:00 Chicago after spring DST
    bars[6] = Candle(time: start + 7 * 86400 - 3600, open: 101, high: 102, low: 98, close: 99, volume: 1)
    let points = WaveTrend().calculate(bars, instrument: mes, interval: .five, hours: .extended)
    #expect(points[5]?.week == nil)
    #expect(points[6]?.week == 1)
    func event(_ stamp: String) -> String? {
        WaveTrend.event(at: Int(ISO8601DateFormatter().date(from: stamp)!.timeIntervalSince1970))
    }
    #expect(event("2025-01-10T13:00:00Z") == "CPI / jobs window")
    #expect(event("2025-01-10T14:30:00Z") == nil)
    #expect(event("2026-06-17T17:30:00Z") == "Fed decision window")
    #expect(event("2026-06-17T19:30:00Z") == nil)
    #expect(event("2027-01-08T13:30:00Z") == "CPI / jobs window")
    #expect(event("2027-07-14T12:00:00Z") == "CPI / jobs window")
    #expect(event("2027-07-14T13:30:00Z") == nil)
    #expect(event("2027-10-27T18:00:00Z") == nil)
    #expect(event("2027-11-17T18:30:00Z") == "Fed decision window")
    #expect(event("2027-12-08T19:00:00Z") == nil)
    #expect(event("2027-12-10T13:30:00Z") == "CPI / jobs window")
    #expect(event("2028-01-07T13:30:00Z") == "Calendar unavailable")
}

@Test @MainActor func wavePresetMigrationAndSessionProjection() throws {
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Indicators())) as? [String: Any])
    json["wave"] = nil
    json["waveTrend"] = nil
    var old = try JSONDecoder().decode(Indicators.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(old == Indicators())
    old.waveTrend = true
    old.wave = WaveTrend(session: .regular, threshold: 65, priceMarkers: true, weekly: true, avoidEvents: true)
    old.wave.setMode(.confirm, for: .recentRSI)
    #expect(old.needsRegular)
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let presets = ChartPresets(defaults: prefs)
    presets.current = old
    presets.save("Waves")
    presets.current.clear()
    #expect(presets.current.count == 0 && !presets.current.needsRegular)
    let restored = ChartPresets(defaults: prefs)
    restored.apply("Waves")
    #expect(restored.current == old)
    let bars = waveBars(300)
    let sessions = SessionBars(bars, instrument: mes, interval: .five)
    let plot = CandlePlot()
    plot.configure(bars, price: nil, instrument: mes, interval: .five, compact: true, dark: true, indicators: old, sessions: sessions)
    #expect(plot.wavePoints.count == bars.count)
    #expect(plot.wavePoints.prefix(186).allSatisfy { $0 == nil })
    #expect(plot.wavePoints.compactMap { $0 }.count == 74)
    old.clear()
    plot.configure(bars, price: nil, instrument: mes, interval: .five, compact: true, dark: true, indicators: old)
    #expect(plot.wavePoints.isEmpty)
}

@Test func waveConfirmationScoreAndRequiredGates() throws {
    let bars = waveBars(120)
    var settings = WaveTrend(hourly: false)
    func point() throws -> WaveTrend.Point {
        try #require(settings.calculate(bars, instrument: mes, interval: .five, hours: .extended)[88])
    }
    #expect(try point().checks.isEmpty)
    settings.setMode(.confirm, for: .hourly)
    settings.setMode(.confirm, for: .avoidEvents)
    let warming = try point()
    #expect(warming.setup && warming.status == "Long 1/1")
    #expect(warming.checks.map(\.mark) == ["–", "✓"])
    #expect(warming.details?.contains("Waiting for 48 hourly bars") == true)
    settings.setMode(.confirm, for: .recentRSI)
    let mixed = try #require(settings.calculate(bars, instrument: mes, interval: .five, hours: .extended,
                                                confirmation: .init(lower: 10))[88])
    #expect(mixed.setup && mixed.status == "Long 1/2")
    #expect(mixed.checks.map(\.mark) == ["–", "×", "✓"])
    settings.setMode(.off, for: .recentRSI)
    settings.setMode(.require, for: .hourly)
    let blocked = try point()
    #expect(!blocked.setup && blocked.reason == "Waiting for 48 hourly bars")
    #expect(blocked.score.total == 1)
    settings.setMode(.off, for: .hourly)
    #expect(try point().status == "Long 1/1")
    settings.threshold = 60
    #expect(try !point().setup)
    let all = WaveTrend.indicatorDefaults.calculate(bars, instrument: mes, interval: .five, hours: .extended)
    #expect(all.indices.filter { all[$0]?.setup == true } == [62, 88, 113])
}

@Test func waveUnsupportedChecksTemporarilySwitchOff() throws {
    var settings = WaveTrend(fourHours: true, avoidEvents: true)
    let custom = try #require(Interval(rawValue: "45m"))
    #expect(settings.mode(.hourly, on: .fourHours) == .off)
    #expect(settings.mode(.fourHours, on: .fourHours) == .require)
    #expect(settings.mode(.fourHours, on: custom) == .off)
    #expect(settings.mode(.hourly, on: .five) == .require)
    #expect(settings.mode(.avoidEvents, on: .day) == .off)
    settings.setMode(.confirm, for: .fourHours)
    #expect(settings.mode(.fourHours, on: .day) == .off)
    let restored = try JSONDecoder().decode(WaveTrend.self, from: JSONEncoder().encode(settings))
    #expect(restored.mode(.fourHours, on: .hour) == .confirm)
    #expect(restored.mode(.hourly, on: .hour) == .require)
    #expect(restored.mode(.weekly, on: .hour) == .off)
    #expect(!WaveStrategy.pullback.supports(.fourHours))
}

@Test func waveNativeFourHourSessionFragmentsStaySeparate() throws {
    // The short Sunday open and the next IBKR candle used to share one 17:00 CT bucket.
    var bars = waveBars(42)
    for i in bars.indices {
        let hour = i / 7 * 24 + [0, 1, 5, 9, 13, 17, 21][i % 7]
        let price: Double = i % 7 == 0 ? 140 : 100
        bars[i] = Candle(time: start + hour * 3600, open: price, high: price + 1, low: price - 1, close: price, volume: 1)
    }
    let points = WaveTrend().calculate(bars, instrument: mes, interval: .fourHours, hours: .extended)
    var ema = bars[0].close
    for i in 1..<bars.count {
        let prior = ema
        ema += (bars[i - 1].close - prior) / 11
        if i < 21 { #expect(points[i]?.four == nil) }
        else { #expect(points[i]?.four == (ema > prior ? 1 : -1)) }
    }
    #expect(points[22]?.four == 1 && points[23]?.four == -1)
}

@Test func waveLegacyBooleanPresetAndMixedModes() throws {
    let old = WaveTrend(weekly: true)
    let data = try JSONEncoder().encode(old)
    #expect(!String(decoding: data, as: UTF8.self).contains("confirmations"))
    var saved = try JSONDecoder().decode(WaveTrend.self, from: data)
    #expect(saved.mode(.hourly, on: .five) == .require)
    #expect(saved.mode(.weekly, on: .five) == .require)
    #expect(saved.mode(.recentRSI, on: .five) == .off)
    saved.setMode(.confirm, for: .weekly)
    #expect(!saved.weekly && saved.mode(.weekly, on: .five) == .confirm)
    saved.setMode(.require, for: .weekly)
    #expect(saved == old)
}
