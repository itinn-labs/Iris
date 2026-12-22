import Foundation
import Testing
@testable import Iris

private let mes = Instrument.catalog[0]

@Test @MainActor func countdownPlacementAndCalendarFavoritesPersist() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(["5m", "1D"], forKey: "favoriteIntervals")
    let settings = AppSettings(defaults: defaults)
    #expect(settings.countdown == .both && settings.timeframes.last == .month)
    #expect(settings.favoriteIntervals == [.five, .day])
    settings.toggleInterval(.week)
    settings.toggleInterval(.month)
    for (choice, axis, header) in [(AppSettings.CountdownPlacement.axis, true, false), (.header, false, true),
                                   (.off, false, false), (.both, true, true)] {
        settings.countdown = choice
        let saved = AppSettings(defaults: defaults)
        #expect(saved.countdown.onAxis == axis && saved.countdown.inHeader == header)
        #expect(saved.favoriteIntervals == [.five, .day, .week, .month])
    }
}

@Test func weeklyCandlesUseTradingDatesAndReplaceLiveVolume() throws {
    func stamp(_ iso: String) throws -> Int { Int(try Date(iso, strategy: .iso8601).timeIntervalSince1970) }
    let qqq = try #require(Instrument.find("QQQ"))
    var builder = BarBuilder(qqq, .week, simulate: true, sessionAligned: true)
    #expect(builder.source == .day && builder.days == nil && !builder.splitSession)
    // The first loaded week starts on Tuesday. The next Monday follows a DST change.
    let tuesday = try stamp("2026-03-03T05:00:00Z")
    let friday = try stamp("2026-03-06T05:00:00Z")
    let monday = try stamp("2026-03-09T04:00:00Z")
    let first = Candle(time: tuesday, open: 100, high: 105, low: 98, close: 103, volume: 12)
    var last = Candle(time: friday, open: 104, high: 110, low: 95, close: 96, volume: 20)
    let bars = builder.history([first, last]).candles
    #expect(bars.count == 1 && bars[0].volume == 32)
    last.high = 108
    last.low = 99
    last.close = 107
    last.volume = 30
    let start = try stamp("2026-03-02T05:00:00Z")
    #expect(builder.put(last) == Candle(time: start, open: 100, high: 108, low: 98, close: 107, volume: 42))
    let next = Candle(time: monday, open: 106, high: 106, low: 106, close: 106, volume: 1)
    #expect(builder.put(next) == next)
    #expect(try builder.closeTime(for: monday, hours: .extended, demo: false) == stamp("2026-03-13T20:00:00Z"))
    #expect(SessionBars(bars, instrument: qqq, interval: .week, hours: .regular).displayed == bars)
    let cmeOpen = try stamp("2026-03-08T22:00:00Z")
    let cmeDate = try stamp("2026-03-09T05:00:00Z")
    #expect(Interval.week.calendarStart(cmeOpen, zone: mes.zone, cmeSession: true) == cmeDate)
    #expect(try BarBuilder(mes, .week, simulate: false).closeTime(for: cmeDate, hours: .extended, demo: false) ==
            stamp("2026-03-13T21:00:00Z"))
    let sap = try #require(Instrument.find("IBIS:SAP"))
    let berlin = try stamp("2026-03-08T23:00:00Z")
    #expect(Interval.week.calendarStart(tuesday + 7 * 86400, zone: sap.zone) == berlin)
    #expect(OverviewTimeline.key(berlin, daily: true) == OverviewTimeline.key(cmeDate, daily: true))
    let christmas = try stamp("2026-12-21T12:00:00Z")
    for (instrument, end) in [(qqq, "2026-12-24T18:00:00Z"), (mes, "2026-12-24T18:15:00Z"), (sap, "2026-12-23T16:30:00Z")] {
        let week = BarBuilder(instrument, .week, simulate: false)
        let start = Interval.week.calendarStart(christmas, zone: instrument.zone)
        #expect(try week.closeTime(for: start, hours: .extended, demo: false) == stamp(end))
    }
}

@Test func monthlyCandlesUseCalendarMonthsAndYearlyLevels() throws {
    func stamp(_ iso: String) throws -> Int { Int(try Date(iso, strategy: .iso8601).timeIntervalSince1970) }
    let qqq = try #require(Instrument.find("QQQ"))
    var builder = BarBuilder(qqq, .month, simulate: true, sessionAligned: true)
    #expect(builder.source == .day && builder.days == nil && !builder.splitSession)
    let february = try stamp("2024-02-01T05:00:00Z")
    let march = try stamp("2024-03-01T05:00:00Z")
    let april = try stamp("2024-04-01T04:00:00Z")
    let early = Candle(time: february + 86400, open: 100, high: 104, low: 98, close: 102, volume: 12)
    var leap = Candle(time: try stamp("2024-02-29T05:00:00Z"), open: 103, high: 108, low: 101, close: 106, volume: 33)
    let first = builder.history([early, leap]).candles
    #expect(first.count == 1 && first.first?.time == february && first.first?.volume == 45)
    leap.volume = 35
    leap.close = 107
    #expect(builder.put(leap) == Candle(time: february, open: 100, high: 108, low: 98, close: 107, volume: 47))
    let next = Candle(time: march, open: 106, high: 110, low: 106, close: 109, volume: 1)
    #expect(builder.put(next) == next)
    #expect(try builder.closeTime(for: february, hours: .extended, demo: false) == stamp("2024-02-29T21:00:00Z"))
    #expect(builder.closeTime(for: march, hours: .extended, demo: true) == april)
    #expect(try builder.closeTime(for: april, hours: .extended, demo: false) == stamp("2024-04-30T20:00:00Z"))
    let january = try stamp("2025-01-01T05:00:00Z")
    let bars = first + [next, Candle(time: january, open: 110, high: 112, low: 109, close: 111, volume: 2)]
    let periods = TradingPeriods(bars, instrument: qqq, interval: .month).periods
    #expect(periods.map(\.first) == [0, 2] && periods.first?.high == 1 && periods.first?.low == 0)
    let scale = DrawingScale(area: CGRect(x: 0, y: 0, width: 100, height: 100), bars: first,
                             lastX: 20, spacing: 10, top: 110, range: 20, interval: .month, instrument: qqq)
    #expect(scale.anchor(CGPoint(x: 40, y: 50), snap: false).time == april)
    #expect(scale.position(april) == 2 && scale.position(january) == 11)
    #expect(try Interval.month.calendarStart(stamp("2026-05-31T22:00:00Z"), zone: mes.zone, cmeSession: true)
            == stamp("2026-06-01T05:00:00Z"))
    let sap = try #require(Instrument.find("IBIS:SAP"))
    let berlin = try stamp("2026-11-30T23:00:00Z")
    #expect(Interval.month.calendarStart(berlin + 3600, zone: sap.zone) == berlin)
    #expect(try BarBuilder(sap, .month, simulate: false).closeTime(for: berlin, hours: .extended, demo: false)
            == stamp("2026-12-30T13:00:00Z"))
    let weekend = try stamp("2026-02-01T05:00:00Z")
    #expect(try builder.closeTime(for: weekend, hours: .extended, demo: false) == stamp("2026-02-27T21:00:00Z"))
}

@Test @MainActor func countdownFollowsTheDisplayedBar() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let equity = try #require(Instrument.find("QQQ"))
    store.select(equity, .five)
    let now = try Date("2026-12-21T15:00:00Z", strategy: .iso8601)
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"), now: now)
    let id = store.requestID
    var bar = Candle(time: Int(now.timeIntervalSince1970), open: 100, high: 100, low: 100, close: 100, volume: 1)
    store.receive(BrokerEvent(id: id, kind: "history", bars: [bar]), now: now)
    store.receive(BrokerEvent(id: id, kind: "bar", bars: [bar]), now: now)
    #expect(store.candleSecondsLeft(at: now) == 300)
    #expect(store.candleSecondsLeft(at: now.addingTimeInterval(31.5)) == 269)
    #expect(store.candleSecondsLeft(at: now.addingTimeInterval(120)) == nil)
    store.receive(BrokerEvent(id: id, kind: "bar", bars: [bar]), now: now.addingTimeInterval(299))
    #expect(store.candleSecondsLeft(at: now.addingTimeInterval(299)) == 1)
    let next = now.addingTimeInterval(300)
    #expect(store.candleSecondsLeft(at: next) == nil)
    bar = Candle(time: bar.time + 300, open: 100, high: 100, low: 100, close: 100, volume: 1)
    store.receive(BrokerEvent(id: id, kind: "bar", bars: [bar]), now: next)
    #expect(store.candleSecondsLeft(at: next) == 300)
    store.receive(BrokerEvent(id: id, kind: "type", value: 3), now: next)
    #expect(store.candleSecondsLeft(at: next) == nil)
    store.receive(BrokerEvent(id: id, kind: "type", value: 1), now: next)
    #expect(store.candleSecondsLeft(at: next) == 300)
    store.receive(BrokerEvent(kind: "disconnect"), now: next)
    #expect(store.candleSecondsLeft(at: next) == nil)
    #expect(CandleCountdown.label(9) == "00:09")
    #expect(CandleCountdown.label(3662) == "1:01:02")
    #expect(CandleCountdown.label(3 * 86400 + 3662) == "3d 01:01")
}

@Test func candleCloseRespectsExchangeBoundaries() throws {
    let equity = try #require(Instrument.find("QQQ"))
    let sap = try #require(Instrument.find("IBIS:SAP"))
    func duration(_ instrument: Instrument, _ frame: Interval, _ iso: String, _ hours: TradingHours) throws -> Int {
        let stamp = Int(try Date(iso, strategy: .iso8601).timeIntervalSince1970)
        let builder = BarBuilder(instrument, frame, simulate: false, sessionAligned: hours == .regular)
        return builder.closeTime(for: stamp, hours: hours, demo: false) - stamp
    }
    #expect(try duration(equity, .hour, "2026-12-21T20:30:00Z", .regular) == 1800)
    #expect(try duration(equity, .fourHours, "2026-12-24T14:30:00Z", .regular) == 210 * 60)
    #expect(try duration(equity, .fourHours, "2026-12-21T02:00:00Z", .extended) == 7200)
    #expect(try duration(sap, .hour, "2026-07-07T15:00:00Z", .regular) == 1800)
    #expect(try duration(mes, .fourHours, "2026-12-20T23:00:00Z", .extended) == 3600)
    #expect(try duration(mes, .fourHours, "2026-12-21T20:00:00Z", .extended) == 7200)
    #expect(try duration(mes, .day, "2026-12-21T06:00:00Z", .extended) == 16 * 3600)
    #expect(try duration(equity, Interval(rawValue: "7m")!, "2026-12-21T15:12:00Z", .regular) == 420)
}

@Test func intervalValidationAndWorkspaceFormat() throws {
    for old in ["1m", "5m", "15m", "1h", "4h", "1D", "1W", "1M", "37m", "23h"] {
        let data = Data("\"\(old)\"".utf8)
        let frame = try JSONDecoder().decode(Interval.self, from: data)
        #expect(frame.rawValue == old)
        #expect(try JSONEncoder().encode(frame) == data)
    }
    #expect(Interval(rawValue: "60m") == .hour)
    #expect(Interval(rawValue: "240m") == .fourHours)
    for bad in ["0m", "-7m", "1.5m", "24h", "1440m", "MSFT", "3D", "99999999999999999999999999m"] {
        #expect(Interval(rawValue: bad) == nil)
    }
}

@Test @MainActor func timeframesPersistWithoutChangingOtherCharts() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let settings = model.settings
    #expect(settings.favoriteIntervals == Interval.defaults)
    model.setLayout(.columns)
    let other = model.current.panes[1].store.interval
    let frame = try #require(Interval(rawValue: "7m"))
    settings.addInterval(frame)
    settings.addInterval(frame)
    settings.addInterval(.five)
    settings.toggleInterval(.hour)
    settings.toggleInterval(frame)
    model.store.select(mes, frame)
    #expect(model.current.panes[1].store.interval == other)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.store.interval == frame)
    #expect(restored.settings.customIntervals == [frame])
    #expect(restored.settings.favoriteIntervals == [.minute, .five, frame, .fifteen, .fourHours, .day, .week, .month])
    restored.settings.removeInterval(frame)
    #expect(restored.store.interval == frame)
    #expect(!restored.settings.timeframes.contains(frame) && !restored.settings.favoriteIntervals.contains(frame))
    for pinned in restored.settings.favoriteIntervals { restored.settings.toggleInterval(pinned) }
    #expect(AppSettings(defaults: defaults).favoriteIntervals.isEmpty)
}

@Test @MainActor func replaySwitchReusesOnlyMatchingLiveComponents() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    store.select(mes, .hour)
    store.simulateHull = true
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"))
    let id = store.requestID
    let start = Int(ISO8601DateFormatter().date(from: "2026-01-05T23:00:00Z")!.timeIntervalSince1970)
    let input = (0..<8).map { Candle(time: start + $0 * 1800, open: 100, high: 102, low: 98, close: 101, volume: 1) }
    store.receive(BrokerEvent(id: id, kind: "history", bars: input))
    #expect(store.series.candles.count == 4)
    store.select(mes, .fourHours)
    #expect(store.requestID == id && store.series.candles.count == 1)
    var last = try #require(input.last)
    last.volume = 11
    store.receive(BrokerEvent(id: id, kind: "bar", bars: [last]))
    #expect(store.series.candles.last?.volume == 18)
    store.select(mes, .thirty)
    #expect(store.requestID == id && store.series.candles.count == 8)
    #expect(store.series.candles.last == last)
    store.select(.catalog[1], .hour)
    #expect(store.requestID != id && store.series.candles.isEmpty)
    store.receive(BrokerEvent(id: id, kind: "history", bars: input))
    #expect(store.series.candles.isEmpty)
}

@Test func customBarCorrectionsAndDayReset() throws {
    let anchor = Int(ISO8601DateFormatter().date(from: "2026-01-05T23:00:00Z")!.timeIntervalSince1970)
    var builder = BarBuilder(mes, try #require(Interval(rawValue: "7m")), simulate: false)
    #expect(builder.source == .minute)
    func bar(_ i: Int, _ price: Double) -> Candle {
        Candle(time: anchor + i * 60, open: price, high: price + 1, low: price - 1, close: price, volume: price)
    }
    let series = builder.history([bar(0, 10), bar(1, 25), bar(1, 12)])
    #expect(series.candles.count == 1)
    let updated = builder.put(bar(1, 9))
    let current = try #require(updated)
    #expect(current.open == 10 && current.high == 11 && current.low == 8)
    #expect(current.close == 9 && current.volume == 19)
    #expect(builder.put(bar(0, 99)) == nil)
    #expect(builder.put(bar(7, 11))?.volume == 11)
    #expect(builder.put(bar(1440, 16))?.time == anchor + 86400)
}

@Test(arguments: ["7m", "20m", "30m", "45m", "1h", "90m", "2h", "4h", "6h"])
func replayUsesFullTradingDaysAndShortFinalBars(_ raw: String) throws {
    let frame = try #require(Interval(rawValue: raw))
    var builder = BarBuilder(mes, frame, simulate: true)
    if frame.minutes.isMultiple(of: 30) { #expect(builder.days == 120) }
    #expect(30 % builder.source.minutes == 0)
    #expect(frame.minutes % builder.source.minutes == 0)
    let now = ISO8601DateFormatter().date(from: "2026-03-10T21:15:00Z")!
    var demo = Demo(mes, builder.source)
    let bars = builder.history(demo.history(at: now, close: 6000, minimumCount: 28 * 1380 / builder.source.minutes)).candles
    let sim = HullSimulation(bars, instrument: mes, interval: frame, now: now)
    #expect(sim.sessions >= 12)
    var ny = Calendar(identifier: .gregorian)
    ny.timeZone = TimeZone(identifier: "America/New_York")!
    func minute(_ i: Int) -> Int {
        let parts = ny.dateComponents([.hour,.minute], from: Date(timeIntervalSince1970: Double(bars[i].time)))
        return parts.hour! * 60 + parts.minute!
    }
    let sessions = sim.periods.spans.filter { $0.session == .regular }.suffix(5)
    #expect(sessions.count == 5)
    for span in sessions {
        let i = Int(span.start + 0.5), j = Int(span.end + 0.5) - 1
        #expect(minute(i) == 570)
        #expect(j - i + 1 == (390 + frame.minutes - 1) / frame.minutes)
        let close = bars[j].coveredUntil ?? (bars[j].time + frame.seconds)
        #expect(close == bars[i].time + 390 * 60)
    }
    for trade in sim.trades {
        #expect(minute(trade.position.entry - 1) >= 570)
        #expect(minute(trade.position.entry) < 960 && minute(trade.exit) < 960)
        #expect(minute(trade.position.entry) <= minute(trade.exit))
    }
    if frame == .fourHours {
        #expect(sim.vwap.breaks.count > TradingPeriods(bars, instrument: mes, interval: frame).periods.count)
        #expect(BarBuilder(mes, frame, simulate: false).source == frame)
    }
}
