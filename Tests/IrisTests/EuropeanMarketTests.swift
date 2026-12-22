import Foundation
import Testing
@testable import Iris

@Test func searchDistinguishesVenuesAndCurrencies() throws {
    #expect(Instrument.matches("VOW3.DE").first?.id == "IBIS:VOW3")
    #expect(Instrument.matches("Xetra:VOW").first?.listing == "Xetra · EUR")
    #expect(Instrument.matches("SAP.DE").map(\.id) == ["IBIS:SAP"])
    #expect(Instrument.matches("Nestle").first?.listing == "SIX · CHF")
    #expect(Instrument.find("UNKNOWN:VOW") == nil)
    let de = SymbolMatch(symbol: "EXM", name: "Example AG", exchange: "IBIS")
    let us = SymbolMatch(symbol: "EXM", name: "Example Inc", exchange: "NASDAQ")
    let matches = Instrument.matches("example", remote: [de, us, de])
    #expect(matches.map(\.id) == ["IBIS:EXM", "EXM"])
    #expect(matches.map(\.name) == ["Example AG", "Example Inc"])
    #expect(Instrument.matches("EXM.DE", remote: [us, de]).map(\.id) == ["IBIS:EXM"])
}

@Test @MainActor func sameTickerInTwoMarketsPersistsAndLinks() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let german = try #require(Instrument.find("IBIS:SAP"))
    let american = try #require(Instrument.find("SAP"))
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    model.setLayout(.columns)
    model.current.panes[0].store.select(german, .fifteen)
    model.current.panes[1].store.select(american, .hour)
    model.settings.toggleFavorite(german.id)
    model.settings.toggleFavorite(american.id)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    let panes = restored.current.visible
    #expect(panes.map { $0.store.instrument.currency } == ["EUR", "USD"])
    #expect(restored.settings.favorites.suffix(2) == ["IBIS:SAP", "SAP"])
    for pane in panes { restored.setLinkGroup(.blue, for: pane) }
    #expect(panes[1].store.instrument == german)
    panes[1].store.select(american, .hour)
    #expect(panes[0].store.instrument == american && panes[0].store.interval == .fifteen)
    #expect(!HullSimulation.supports(german, .fifteen) && HullSimulation.supports(american, .fifteen))
}

@Test @MainActor func smartRetryKeepsPrimaryListingAndIgnoresOldTicks() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let vw = try #require(Instrument.find("IBIS:VOW"))
    store.select(vw, .fifteen)
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"))
    let direct = store.requestID
    store.receive(BrokerEvent(id: direct, kind: "historyPermission"))
    let smart = store.requestID
    #expect(smart != direct && store.instrument == vw && store.listing == "Xetra · EUR · SMART")
    let now = Date()
    store.receive(BrokerEvent(id: smart, kind: "type", value: 1), now: now)
    store.receive(BrokerEvent(id: smart, kind: "tradeTime", value: now.timeIntervalSince1970), now: now)
    store.receive(BrokerEvent(id: smart, kind: "last", value: 101), now: now)
    store.receive(BrokerEvent(id: direct, kind: "last", value: 999), now: now)
    #expect(store.menuBarTitle(at: now).string == "VOW €101.00")
    let bar = Candle(time: Int(now.timeIntervalSince1970), open: 100, high: 101, low: 99, close: 100, volume: 1)
    store.receive(BrokerEvent(id: smart, kind: "historyError", detail: "IBKR 2188"))
    store.receive(BrokerEvent(id: smart, kind: "history", bars: [bar]))
    #expect(store.history(at: now).hasSuffix("Recent history delayed"))
    #expect(store.status(at: now) == "Live · Stale chart")
    store.receive(BrokerEvent(id: smart, kind: "historyPermission", detail: "IBKR 162"))
    #expect(store.requestID == smart && store.history(at: now).contains("Unavailable"))
    store.select(.catalog[1], .five)
    #expect(!store.smartFallback && store.listing == "SMART · USD")
}

@Test(arguments: ["2026-03-16T08:00:00Z", "2026-04-13T07:00:00Z"])
func xetraUsesBerlinTimeAcrossDST(_ stamp: String) throws {
    let date = try #require(ISO8601DateFormatter().date(from: stamp))
    let open = Int(date.timeIntervalSince1970)
    let vw = try #require(Instrument.find("IBIS:VOW3"))
    let bars = (-1...17).map { Candle(time: open + $0 * 1800, open: 100, high: 101, low: 99, close: 100, volume: 1) }
    var builder = BarBuilder(vw, .hour, simulate: false)
    #expect(builder.source == .thirty)
    let series = builder.history(bars)
    let rth = SessionBars(series.candles, instrument: vw, interval: .hour).regular
    #expect(rth.count == 9 && rth.first?.time == open)
    #expect(rth.last?.coveredUntil == open + 510 * 60 && rth.last?.volume == 1)
    let periods = TradingPeriods(bars, instrument: vw, interval: .thirty)
    #expect(periods.spans.map { $0.session.label(for: vw) } == ["Pre-market", "Xetra", "Post-market"])
}
