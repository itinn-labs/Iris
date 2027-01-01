import AppKit
import SwiftUI
import Testing
@testable import Iris

private func fxDate(_ stamp: String) -> Date {
    ISO8601DateFormatter().date(from: stamp)!
}

@Test func forexPairsAndPips() throws {
    let majors = ["EURUSD", "GBPUSD", "USDJPY", "USDCHF", "USDCAD", "AUDUSD", "NZDUSD"]
    #expect(Set(Instrument.matches("forex").map(\.id)) == Set(majors))
    for symbol in majors {
        let item = try #require(Instrument.find(symbol))
        #expect(item.isForex && item.venue == "IDEALPRO" && item.currency == String(symbol.suffix(3)))
        #expect(!item.supportsMarketData && !HullSimulation.supports(item, .five))
        for query in [symbol, item.displaySymbol.lowercased(), item.displaySymbol.replacingOccurrences(of: "/", with: ".")] {
            #expect(Instrument.find(query) == item)
            #expect(Instrument.matches(query).first == item)
        }
        let start = DrawingAnchor(time: 0, price: item.demoPrice)
        let end = DrawingAnchor(time: 300, price: start.price + 12.5 * item.pip)
        let ruler = ChartDrawing(symbol: item.id, tool: .measure, start: start, end: end)
        #expect(ruler.measurement(instrument: item, candles: 1).move.contains("+12.5 pips"))
        #expect(item.formatPrice(1.12341) == (symbol == "USDJPY" ? "1.123" : "1.12341"))
    }
    #expect(Instrument.find("BRK.B")?.isForex == false)
    #expect(Instrument.find("IBIS:EURUSD")?.isForex == false)
    #expect(Instrument.find("X/Y") == nil)
}

@Test @MainActor func forexMidpointRequiresBothSidesAndLiveFeed() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = MarketStore(defaults: defaults)
    defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
    store.select(try #require(Instrument.find("EUR/USD")), .five)
    store.beginConnection()
    let now = fxDate("2026-12-29T13:03:00Z")
    store.receive(BrokerEvent(kind: "ready"), now: now)
    let id = store.requestID
    func tick(_ kind: String, _ value: Double? = nil, detail: String? = nil) {
        store.receive(BrokerEvent(id: id, kind: kind, detail: detail, value: value), now: now)
    }
    tick("last", 99)
    tick("fxBid", 1.12341)
    #expect(store.price == nil)
    tick("fxAsk", 1.12339)
    #expect(store.price == nil)
    tick("fxAsk", 1.12345)
    #expect(store.alertQuote(at: now) == nil)
    tick("type", 1)
    #expect(store.quotes(at: now) == "Live" && store.history(at: now) == "Waiting")
    #expect(store.menuBarTitle(at: now).string == "EUR/USD 1.12343")
    let book = try #require(store.practiceQuote(at: now))
    #expect(store.alertQuote(at: now) != nil && book.execution(1) == 1.12345 && book.execution(-1) == 1.12341)
    #expect(store.quotes(at: now.addingTimeInterval(95)) == "Stale")
    #expect(store.alertQuote(at: now.addingTimeInterval(95)) == nil)
    store.receive(BrokerEvent(id: id, kind: "fxAsk", value: 1.12348), now: now.addingTimeInterval(95))
    #expect(store.practiceQuote(at: now.addingTimeInterval(95)) == nil)
    tick("fxAsk", 1.12345)
    store.receive(BrokerEvent(id: id, kind: "marketHours", detail: "20261228:1715-20261229:0900;20261229:1715-20261230:1700",
                              zone: "US/Eastern"), now: now)
    #expect(store.quotes(at: fxDate("2026-12-29T14:01:00Z")) == "Market closed")
    tick("fxBid")
    #expect(store.price == nil && store.alertQuote(at: now) == nil)
    tick("fxBid", 1.12341, detail: "delayed")
    tick("fxAsk", 1.12345, detail: "delayed")
    #expect(store.quotes(at: now) == "Delayed" && store.alertQuote(at: now) == nil)
    #expect(store.practiceQuote(at: now) == nil)
    tick("type", 1)
    tick("fxAsk", 1.12345)
    #expect(store.alertQuote(at: now) == nil)
    store.select(.catalog[1], .five)
    tick("fxBid", 1.12341)
    #expect(store.bid == nil && store.ask == nil && store.price == nil)
}

@Test @MainActor func forexExistingSelectionsAndBrokerBoundary() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.set("USDJPY", forKey: "symbol")
    defaults.set(["USDJPY"], forKey: "favoriteSymbols")
    defaults.set(DataProvider.marketData.rawValue, forKey: "usDataProvider")
    let model = StudioModel(defaults: defaults)
    defer { model.stop(); defaults.removePersistentDomain(forName: suite) }
    let item = model.store.instrument
    #expect(item.isForex && item.displaySymbol == "USD/JPY")
    #expect(model.providers.provider(for: item) == .automatic)
    model.watchlists.importFavorites()
    #expect(model.watchlists.current.symbols.contains(item.id))
    model.overviewFromWatchlist()
    #expect(model.current.overviewControls.instrument == item)
    model.addTickers([.catalog[0]])
    model.focus(0)
    #expect(model.store.instrument == item && model.current.overviewControls.instrument.isFuture)
    model.current.overviewControls.chartHours = .regular
    #expect(model.store.chartHours == .regular)
    let source = Broker().historySource(parent: 1, instrument: item, contract: item.id, interval: .five, smart: false, cache: .shared)
    #expect(source.key?.provider == "ibkr-idealpro-midpoint")
    #expect(PaperTicket(item).problem(for: item, bracket: false, maximum: nil) != nil)
    #expect(!PracticeQuote(source: .demo, instrument: item, expiry: nil, price: 100, time: 1).valid(at: 1))
    let old = PracticePosition(id: UUID(), symbol: "USDJPY", expiry: nil, size: 1, average: 100, test: nil, opened: 1)
    let journal = PracticeAccount(name: "Legacy", source: .demo, currency: "USD", startingBalance: 1000, shareFee: 0,
                                  contractFee: 0, positions: [old.symbol: old])
    #expect(journal.valid)
}

@Test func forexSessionsAndCandleAlignment() throws {
    let euro = try #require(Instrument.find("EURUSD"))
    let kiwi = try #require(Instrument.find("NZDUSD"))
    let hours = ForexHours()
    #expect(!hours.isOpen(fxDate("2026-12-25T23:00:00Z"), for: euro))
    #expect(!hours.isOpen(fxDate("2026-12-27T22:14:59Z"), for: euro))
    #expect(hours.isOpen(fxDate("2026-12-27T22:15:00Z"), for: euro))
    #expect(!hours.isOpen(fxDate("2026-07-14T21:05:00Z"), for: euro))
    #expect(!hours.isOpen(fxDate("2026-12-29T18:05:00Z"), for: kiwi))
    #expect(hours.isOpen(fxDate("2026-12-29T18:05:00Z"), for: euro))
    let open = Int(fxDate("2026-12-28T22:15:00Z").timeIntervalSince1970)
    let hourly = BarBuilder(euro, .hour, simulate: true, sessionAligned: true)
    #expect(hourly.source == .hour)
    #expect(hourly.closeTime(for: open, hours: .regular, demo: false) == open + 45 * 60)
    let four = BarBuilder(euro, .fourHours, simulate: false)
    #expect(four.closeTime(for: open, hours: .extended, demo: false) == open + 105 * 60)
    let bars = [-1200, 0, 300, 3600, 27000].map { Candle(time: open + $0, open: 1, high: 1, low: 1, close: 1, volume: 0) }
    let periods = TradingPeriods(bars, instrument: euro, interval: .five)
    #expect(periods.periods.map(\.first) == [0, 1])
    #expect(SessionBars(bars, instrument: euro, interval: .five, hours: .regular).displayed == bars)
    var daily = BarBuilder(euro, .day, simulate: false, historySource: .five)
    #expect(daily.history(bars).candles.count == 2)
    var custom = BarBuilder(euro, try #require(Interval(rawValue: "90m")), simulate: false)
    #expect(custom.closeTime(for: open, hours: .regular, demo: false) == open + 75 * 60)
    #expect(custom.history(bars).candles.count == 3)
    for pair in [euro, kiwi] {
        var demo = Demo(pair, .fourHours)
        let sample = demo.history(at: fxDate("2026-12-29T00:05:00Z"), close: pair.demoPrice)
        #expect(sample.allSatisfy { $0.volume == 0 && hours.isOpen(Date(timeIntervalSince1970: Double($0.time)), for: pair) })
        if pair == euro { #expect(sample.dropLast().last?.time == open) }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func forexChartsPreserveSharedIndicators() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let model = StudioModel(defaults: defaults)
    defer { model.stop(); defaults.removePersistentDomain(forName: suite) }
    let store = model.store
    store.presets.current.volume = true
    store.presets.current.vwap = true
    for compact in [false, true] {
        let item = try #require(Instrument.find(compact ? "USDJPY" : "EURUSD"))
        store.select(item, .five)
        store.beginConnection()
        store.receive(BrokerEvent(kind: "ready"))
        var demo = Demo(item, .five)
        let bars = demo.history(at: .now, close: item.demoPrice)
        let id = store.requestID
        store.receive(BrokerEvent(id: id, kind: "history", bars: bars))
        store.receive(BrokerEvent(id: id, kind: "bar", bars: [bars.last!]))
        store.receive(BrokerEvent(id: id, kind: "type", value: 1))
        store.receive(BrokerEvent(id: id, kind: "previous", value: item.demoPrice - item.pip * 12))
        store.receive(BrokerEvent(id: id, kind: "fxBid", value: item.demoPrice - item.tick))
        store.receive(BrokerEvent(id: id, kind: "fxAsk", value: item.demoPrice + item.tick))
        let size = NSSize(width: compact ? 470 : 1120, height: compact ? 480 : 700)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Dashboard(model: model, compact: compact, openSettings: {}, openStudio: {}))
        window.contentView = host
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(210))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
        try bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("forex-" + item.id + ".png"))
        #expect(store.presets.current.volume && store.presets.current.vwap)
        if !compact {
            let plot = model.current.selected.plot
            #expect(!plot.indicators.volume && !plot.indicators.vwap)
            store.select(.catalog[1], .five)
            try await Task.sleep(for: .milliseconds(150))
            #expect(plot.indicators.volume && plot.indicators.vwap)
        }
    }
}

@Test @MainActor func scheduledMarketClosureAndReopen() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = MarketStore(defaults: defaults)
    defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
    store.select(try #require(Instrument.find("MES")), .five)
    store.beginConnection()
    let now = fxDate("2027-01-01T19:47:00Z")
    store.receive(BrokerEvent(kind: "ready"), now: now)
    let id = store.requestID
    let bar = Candle(time: Int(fxDate("2026-12-31T21:55:00Z").timeIntervalSince1970),
                     open: 100, high: 101, low: 99, close: 100, volume: 5)
    store.receive(BrokerEvent(id: id, kind: "history", bars: [bar]), now: now)
    let calendar = BrokerEvent(id: id, kind: "marketHours",
        detail: "20270101:CLOSED;20270102:CLOSED;20270103:1700-20270104:1600;20270104:1700-20270105:1600", zone: "US/Central")
    store.receive(calendar, now: now)
    let later = now.addingTimeInterval(30)
    #expect(store.status(at: later) == "Market closed")
    #expect(store.freshnessNote(at: later)?.contains("Next session") == true)
    #expect(store.menuBarQuote(at: later).price == 100)
    #expect(store.menuBarQuote(at: later).status == "Market closed")
    #expect(store.watchQuote(at: later).status == "Market closed")
    #expect(store.scanSample(at: later, hours: []).origin == nil)
    #expect(store.alertQuote(at: later) == nil && store.practiceQuote(at: later) == nil)
    #expect(store.candleSecondsLeft(at: later) == nil && store.timestamp == Date(timeIntervalSince1970: Double(bar.time)))
    let open = fxDate("2027-01-03T23:00:00Z")
    #expect(store.status(at: open.addingTimeInterval(-1)) == "Market closed")
    #expect(store.status(at: open).contains("Stale"))
    #expect(store.status(at: fxDate("2027-01-04T22:15:00Z")) == "Market closed")
    store.receive(BrokerEvent(id: id, kind: "quoteError", detail: "IBKR 354"), now: later)
    #expect(store.status(at: later).contains("IBKR 354"))
    store.receive(BrokerEvent(kind: "disconnect"))
    #expect(store.status(at: later).contains("Disconnected"))
    store.select(try #require(Instrument.find("QQQ")), .five)
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"), now: later)
    store.receive(calendar, now: later)
    #expect(store.quotes(at: later) != "Market closed")
}

@Test func exchangeCalendarsRespectZonesAndCoverage() throws {
    let qqq = try #require(Instrument.find("QQQ"))
    let eastern = try #require(TimeZone(identifier: "US/Eastern"))
    let hours = try #require(MarketHours(";20261231:2100-20270101:0000;20270103:2100-20270104:2000", zone: eastern))
    let holiday = fxDate("2027-01-01T05:00:00Z")
    #expect(hours.isClosed(holiday, for: qqq))
    #expect(!hours.isClosed(holiday.addingTimeInterval(-1), for: qqq))
    #expect(hours.nextOpen(after: holiday) == fxDate("2027-01-04T02:00:00Z"))
    #expect(!hours.isClosed(fxDate("2027-01-07T05:00:00Z"), for: qqq))
    #expect(!hours.isClosed(fxDate("2026-12-31T14:00:00Z"), for: qqq))
    let early = try #require(MarketHours("20271126:0400-20271126:1300;20271127:CLOSED", zone: eastern))
    #expect(early.isClosed(fxDate("2027-11-26T18:00:00Z"), for: qqq))
    #expect(early.isClosed(fxDate("2027-11-28T04:59:00Z"), for: qqq))
    #expect(!early.isClosed(fxDate("2027-11-28T05:00:00Z"), for: qqq))
    let sunday = try #require(MarketHours("20270314:CLOSED;20270315:0400-20270315:2000", zone: eastern))
    #expect(sunday.nextOpen(after: fxDate("2027-03-14T08:30:00Z")) == fxDate("2027-03-15T08:00:00Z"))
    let oneDay = try #require(MarketHours("20270101:CLOSED;", zone: eastern))
    #expect(oneDay.isClosed(holiday, for: qqq))
    #expect(oneDay.nextOpen(after: holiday) == nil)
    #expect(MarketHours("20270101:CLOSED;invalid", zone: eastern) == nil)
    #expect(MarketHours("", zone: eastern) == nil)
    #expect(MarketHours("20270101:2100-20270101:2000", zone: eastern) == nil)
}
