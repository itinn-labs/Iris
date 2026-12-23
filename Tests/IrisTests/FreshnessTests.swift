import Foundation
import Testing
@testable import Iris

@Test @MainActor func forwardTestingNeedsHealthyStreamingHistory() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    store.beginConnection()
    store.select(.catalog[1], .five)
    store.receive(BrokerEvent(kind: "ready"))
    let bar = Candle(time: Int(Date.now.timeIntervalSince1970) - 30, open: 100, high: 100, low: 100, close: 100, volume: 5)
    func send(_ kind: String, at now: Date = .now) {
        store.receive(BrokerEvent(id: store.requestID, kind: kind, bars: [bar]), now: now)
    }
    send("history")
    send("bar", at: Date.now.addingTimeInterval(-120))
    #expect(store.forwardBars == nil)
    send("bar")
    #expect(store.forwardBars == [bar])
    send("historyError")
    send("bar")
    #expect(store.forwardBars == nil && store.series.candles == [bar])
    send("snapshot")
    send("bar")
    #expect(store.forwardBars == nil)
    send("history")
    #expect(store.forwardBars == nil)
    send("bar")
    #expect(store.forwardBars == [bar])
    send("disconnect")
    #expect(store.forwardBars == nil)
}

@Test @MainActor func quietTickerNeedsItsOwnLiveBook() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let now = Date(timeIntervalSince1970: 1_798_000_000)
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"), now: now)
    let id = store.requestID
    func send(_ kind: String, _ value: Double? = nil, at date: Date = now) {
        store.receive(BrokerEvent(id: id, kind: kind, value: value), now: date)
    }
    let bar = Candle(time: Int(now.timeIntervalSince1970) - 30, open: 100, high: 100, low: 100, close: 100, volume: 5)
    store.receive(BrokerEvent(id: id, kind: "history", bars: [bar]), now: now)
    send("type", 1)
    send("last", 100)
    send("tradeTime", now.timeIntervalSince1970)
    #expect(store.quotes(at: now.addingTimeInterval(90)) == "Live")
    let later = now.addingTimeInterval(120)
    store.receive(BrokerEvent(id: id + 1, kind: "bidAsk"), now: later)
    #expect(store.quotes(at: later) == "Stale")
    send("bidAsk", at: later)
    #expect(store.status(at: later) == "Quiet · No new bars")
    #expect(store.price == 100 && store.timestamp == now)
    #expect(store.menuBarTitle(at: later).string == "MES 100.00 · Quiet")
    #expect(store.activity(at: later).trade == "2m ago")
    #expect(store.activity(at: later).book == "0s ago")
    #expect(store.quotes(at: later.addingTimeInterval(91)) == "Stale")
    store.receive(BrokerEvent(id: id, kind: "bar", bars: [bar]), now: later)
    #expect(store.status(at: later) == "Quiet")
    #expect(store.activity(at: later).bar == "0s ago")
    send("tradeTime", later.timeIntervalSince1970)
    #expect(store.quotes(at: later) == "Stale")
    #expect(store.freshnessNote(at: later) == "IBKR reported a trade 0s ago. The last price update arrived 2m ago.")
    #expect(store.practiceQuote(at: later) == nil)
    send("last", 101, at: later)
    #expect(store.status(at: later) == "Live")
    #expect(store.freshnessNote(at: later) == nil)
    send("historyError")
    send("tradeTime", now.timeIntervalSince1970)
    #expect(store.status(at: later) == "Quiet · Stale chart")
    send("quoteError")
    #expect(store.quotes(at: later).contains("Unavailable"))
}

@Test @MainActor func stalePriceAndRecentTradeKeepDistinctAges() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let now = Date(timeIntervalSince1970: 1_798_000_000)
    store.beginConnection()
    store.select(try #require(Instrument.find("JPM")), .fifteen)
    store.receive(BrokerEvent(kind: "ready"), now: now.addingTimeInterval(-100))
    let id = store.requestID
    store.receive(BrokerEvent(id: id, kind: "type", value: 1), now: now.addingTimeInterval(-100))
    store.receive(BrokerEvent(id: id, kind: "last", value: 100), now: now.addingTimeInterval(-93))
    let trade = now.addingTimeInterval(-60)
    store.receive(BrokerEvent(id: id, kind: "tradeTime", value: trade.timeIntervalSince1970), now: trade)
    #expect(store.quotes(at: now) == "Stale")
    #expect(store.freshnessNote(at: now) == "IBKR reported a trade 60s ago. The last price update arrived 93s ago.")
}

@Test @MainActor func oldTradeNeverUpgradesAnUnconfirmedFeed() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    store.beginConnection()
    let now = Date()
    store.receive(BrokerEvent(kind: "ready"), now: now)
    let id = store.requestID
    func send(_ kind: String, _ value: Double? = nil) {
        store.receive(BrokerEvent(id: id, kind: kind, value: value), now: now)
    }
    for (type, expected) in [(0, "Stale"), (2, "Frozen"), (3, "Delayed"), (4, "Delayed frozen"), (1, "Quiet")] {
        send("type", Double(type))
        send("tradeTime", now.timeIntervalSince1970 - 7200)
        send("last", 90)
        send("bidAsk")
        #expect(store.quotes(at: now) == expected)
    }
    send("tradeTime", now.timeIntervalSince1970 + 300)
    #expect(store.quotes(at: now) == "Stale")
    store.select(try #require(Instrument.find("QQQ")), .fifteen)
    send("bidAsk")
    #expect(store.activity(at: now).book == nil)
    #expect(store.quotes(at: now) == "Waiting")
}

@Test @MainActor func unresponsiveBrokerIsDifferentFromSilentTicker() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults) { _, _, callback in callback(BrokerEvent(kind: "ready")) }
    defer { model.stop() }
    model.createOverview("Quiet", instruments: Array(Instrument.catalog.prefix(2)))
    model.connect(host: .tws, port: 7497)
    let now = Date()
    let later = now.addingTimeInterval(91)
    #expect(model.current.active.allSatisfy { !$0.store.connectionStale(at: now) })
    #expect(model.current.active.allSatisfy { $0.store.status(at: later) == "No response" })
    #expect(model.store.menuBarQuote(at: later).status == "No response")
    model.disconnect()
    #expect(model.store.status(at: later).contains("Disconnected"))
}
