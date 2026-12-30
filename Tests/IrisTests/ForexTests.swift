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
    tick("fxHours", detail: "20261228:1715-20261229:0900;20261229:1715-20261230:1700")
    #expect(store.quotes(at: fxDate("2026-12-29T14:01:00Z")) == "Closed")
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
