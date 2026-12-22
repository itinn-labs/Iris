import AppKit
import Testing
@testable import Iris

@Test @MainActor func workspaceRestorationAndChartIndependence() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("SPY", forKey: "symbol")
    defaults.set("1m", forKey: "interval")
    let legacy = ChartPresets(defaults: defaults)
    legacy.current.vwap = false
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let original = model.store
    #expect(original.instrument.symbol == "SPY" && original.interval == .minute)
    #expect(!original.presets.current.vwap)
    model.nameWorkspace("  Indices ", renaming: true)
    model.setLayout(.grid)
    #expect(Set(model.current.visible.map { $0.store.interval }).count == 4)
    model.focus(1)
    model.store.select(.catalog[1], .fourHours)
    model.store.presets.current.rsi = false
    model.store.presets.save("No RSI")
    #expect(original.presets.current.rsi && original.presets.saved["No RSI"]?.rsi == false)
    #expect(!model.canName(" indices ", renaming: false) && !model.canName(" ", renaming: true))
    model.nameWorkspace("Stocks", renaming: false)
    model.store.select(.catalog[3], .day)
    model.setLayout(.columns)
    model.focus(1)
    model.store.select(.catalog[4], .hour)
    model.addWindow()
    let extra = try #require(model.current.windows.first)
    extra.store.select(.catalog[5], .minute)
    model.positionWindow(extra, frame: "24 24 920 540 0 0 1512 982 ")
    model.setLayout(.single)
    #expect(model.current.focus == 0 && model.store.instrument.symbol == "AAPL")
    model.cycle(-1)
    #expect(model.current.name == "Indices" && model.current.layout == .grid)
    #expect(model.store.interval == .fourHours && model.store.instrument.symbol == "QQQ")
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.workspaces.map(\.name) == ["Indices", "Stocks"])
    #expect(restored.current.focus == 1 && restored.current.layout == .grid)
    #expect(restored.store.instrument.symbol == "QQQ" && restored.store.interval == .fourHours)
    #expect(!restored.store.presets.current.rsi && restored.current.panes[0].store.presets.current.rsi)
    restored.cycle(1)
    #expect(restored.store.instrument.symbol == "AAPL" && restored.current.layout == .single)
    let window = try #require(restored.current.windows.first)
    #expect(window.store.instrument.symbol == "MSFT" && window.store.interval == .minute)
    #expect(window.windowFrame == extra.windowFrame)
    restored.setLayout(.rows)
    restored.focus(1)
    #expect(restored.store.instrument.symbol == "NVDA" && restored.store.interval == .hour)
    restored.removeCurrent()
    restored.removeCurrent()
    #expect(restored.workspaces.count == 1 && restored.current.name == "Indices")
}

@Test @MainActor func duplicateTabCopiesTheWholeWorkspaceIndependently() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let source = model.current
    model.setLayout(.grid)
    model.focus(1)
    model.store.select(.catalog[1], .fifteen)
    model.store.chartHours = .regular
    model.store.presets.current.rsi = false
    model.store.strategy = try #require(StrategyConfiguration.builtIns.last).config
    model.store.simulateHull = true
    model.addWindow()
    let detached = try #require(source.windows.first)
    model.positionWindow(detached, frame: "24 24 920 540 0 0 1512 982 ")
    model.setLinkGroup(.blue, for: source.selected)
    model.setLinkGroup(.blue, for: detached)
    model.setLinkGroup(.orange, for: source.panes[3])
    model.setLayout(.columns)
    model.nameWorkspace("main copy", renaming: false)
    model.duplicate(source)
    let copy = model.current
    #expect(model.workspaces.map(\.name) == ["Main", "Main Copy 2", "main copy"])
    #expect(copy.id != source.id && copy.focus == 1 && copy.layout == .columns)
    #expect(copy.panes.count == 4 && copy.panes[3].linkGroup == .orange)
    #expect(copy.selected.store !== source.selected.store)
    #expect(copy.windows.first?.windowFrame == detached.windowFrame)
    #expect(copy.windows.first?.linkGroup == .blue && copy.selected.linkGroup == .blue)
    #expect(model.store.interval == .fifteen && model.store.chartHours == .regular)
    #expect(model.store.simulateHull && model.store.strategy == source.selected.store.strategy)
    #expect(!model.store.presets.current.rsi)
    model.store.select(.catalog[3], .hour)
    model.store.presets.current.rsi = true
    #expect(copy.windows.first?.store.instrument.symbol == "AAPL")
    #expect(detached.store.instrument.symbol == "QQQ" && !source.selected.store.presets.current.rsi)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.current.name == copy.name && restored.current.focus == 1)
    #expect(restored.store.interval == .hour && restored.store.presets.current.rsi)
    #expect(restored.current.windows.first?.store.instrument.symbol == "AAPL")
    #expect(restored.workspaces[0].windows.first?.store.instrument.symbol == "QQQ")
}

@Test @MainActor func tabOrderPersistsWithoutReselectingCharts() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let main = model.current
    model.nameWorkspace("Stocks", renaming: false)
    model.nameWorkspace("Indices", renaming: false)
    let active = model.current
    let request = model.store.requestID
    var windowChanges = 0
    model.windowsChanged = { windowChanges += 1 }
    model.move(active, to: 0)
    #expect(model.workspaces.map(\.name) == ["Indices", "Main", "Stocks"])
    model.move(main, to: 2)
    model.move(active, to: -1)
    model.move(main, to: 3)
    model.move(active, to: 0)
    #expect(model.current === active && model.store.requestID == request && windowChanges == 0)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.workspaces.map(\.name) == ["Indices", "Stocks", "Main"])
    #expect(restored.current.name == "Indices")
    restored.cycle(-1)
    #expect(restored.current.name == "Main")
}

@Test @MainActor func linkedTickersKeepChartSettingsAndStayInTheirWorkspace() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    model.setLayout(.grid)
    model.addWindow()
    let workspace = model.current
    let first = workspace.panes[0]
    let second = workspace.panes[1]
    let window = try #require(workspace.windows.first)
    #expect(workspace.active.allSatisfy { $0.linkGroup == nil })
    second.store.select(.catalog[1], .fourHours)
    second.store.presets.current.rsi = false
    let intervals = workspace.active.map { $0.store.interval }
    let independentID = workspace.panes[2].store.requestID
    model.setLinkGroup(.blue, for: second)
    model.setLinkGroup(.blue, for: first)
    model.setLinkGroup(.blue, for: window)
    #expect(first.store.instrument.symbol == "QQQ" && window.store.instrument.symbol == "QQQ")
    window.store.select(.catalog[3], window.store.interval)
    #expect(first.store.instrument.symbol == "AAPL" && second.store.instrument.symbol == "AAPL")
    #expect(workspace.active.map { $0.store.interval } == intervals)
    #expect(!second.store.presets.current.rsi && first.store.presets.current.rsi)
    #expect(workspace.panes[2].store.requestID == independentID)
    let firstID = first.store.requestID
    second.store.select(.catalog[3], .minute)
    #expect(first.store.requestID == firstID)
    model.setLayout(.single)
    first.store.select(.catalog[4], .five)
    #expect(second.store.instrument.symbol == "NVDA" && second.store.series.candles.isEmpty)
    model.setLayout(.columns)
    #expect(second.store.interval == .minute && !second.store.series.candles.isEmpty)
    model.nameWorkspace("Other", renaming: false)
    #expect(model.current.selected.linkGroup == nil)
    model.setLinkGroup(.blue, for: model.current.selected)
    model.store.select(.catalog[2], .day)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    restored.cycle(-1)
    #expect(restored.current.panes.map(\.linkGroup) == [.blue, .blue, nil, nil])
    let extra = try #require(restored.current.windows.first)
    #expect(extra.linkGroup == .blue && extra.store.instrument.symbol == "NVDA")
    restored.setLinkGroup(nil, for: extra)
    restored.store.select(.catalog[0], .five)
    #expect(extra.store.instrument.symbol == "NVDA")
    #expect(restored.current.panes[1].store.instrument.symbol == "MES")
    #expect(restored.current.panes[1].store.interval == .minute)
    restored.cycle(1)
    #expect(restored.store.instrument.symbol == "SPY")
}

@Test @MainActor func independentTickerGroups() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    model.setLayout(.grid)
    let panes = model.current.panes
    let frames = panes.map { $0.store.interval }
    for (index, pane) in panes.enumerated() {
        model.setLinkGroup(index < 2 ? .purple : .orange, for: pane)
    }
    let orangeIDs = panes.suffix(2).map { $0.store.requestID }
    panes[1].store.select(.catalog[1], frames[1])
    #expect(panes.suffix(2).map { $0.store.requestID } == orangeIDs)
    panes[2].store.select(.catalog[3], frames[2])
    #expect(panes.map { $0.store.instrument.symbol } == ["QQQ", "QQQ", "AAPL", "AAPL"])
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    let charts = restored.current.panes
    #expect(charts.map(\.linkGroup) == [.purple, .purple, .orange, .orange])
    restored.setLinkGroup(.orange, for: charts[0])
    #expect(charts[0].store.instrument.symbol == "AAPL")
    charts[0].store.select(.catalog[4], frames[0])
    #expect(charts.map { $0.store.instrument.symbol } == ["NVDA", "QQQ", "NVDA", "NVDA"])
    restored.setLinkGroup(.green, for: charts[3])
    restored.setLinkGroup(nil, for: charts[2])
    charts[0].store.select(.catalog[0], frames[0])
    #expect(charts.map { $0.store.instrument.symbol } == ["MES", "QQQ", "NVDA", "NVDA"])
    #expect(charts.map { $0.store.interval } == frames)
}

@Test @MainActor func legacyTickerLinksBecomePurple() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let old = Workspace.Configuration(name: "Saved", layout: .columns, focus: 1, charts: [
        ChartSetup(symbol: "QQQ", interval: .hour, indicators: Indicators(), linked: true),
        ChartSetup(symbol: "AAPL", interval: .five, indicators: Indicators(), linked: false)
    ], windows: [ChartSetup(symbol: "QQQ", interval: .day, indicators: Indicators(), linked: true)])
    let json = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
    defaults.set(Data("{\"selected\":0,\"workspaces\":[\(json)]}".utf8), forKey: "workspaces")
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    #expect(model.current.active.map(\.linkGroup) == [.purple, nil, .purple])
    #expect(model.store.instrument.symbol == "AAPL")
}

@Test @MainActor func linkedChartsRejectOldQuotes() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    model.setLayout(.columns)
    for pane in model.current.active {
        model.setLinkGroup(.green, for: pane)
        pane.store.beginConnection()
    }
    model.receive(BrokerEvent(kind: "ready"))
    let peer = model.current.panes[1].store
    let oldID = peer.requestID
    model.receive(BrokerEvent(id: oldID, kind: "last", value: 100))
    model.store.select(.catalog[1], .five)
    model.receive(BrokerEvent(id: oldID, kind: "last", value: 200))
    #expect(peer.price == nil && peer.instrument.symbol == "QQQ" && peer.interval == .fifteen)
    model.receive(BrokerEvent(id: peer.requestID, kind: "last", value: 300))
    #expect(peer.price == 300 && model.store.price == nil)
}

@Test @MainActor func workspaceFeedIsolation() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    model.setLayout(.columns)
    let first = model.store
    let second = model.current.panes[1].store
    for pane in model.current.visible { pane.store.beginConnection() }
    model.receive(BrokerEvent(kind: "ready"))
    let oldID = second.requestID
    model.receive(BrokerEvent(id: first.requestID, kind: "last", value: 100))
    model.receive(BrokerEvent(id: oldID, kind: "last", value: 200))
    #expect(first.price == 100 && second.price == 200)
    second.select(.catalog[2], .minute)
    model.receive(BrokerEvent(id: oldID, kind: "last", value: 300))
    #expect(second.price == nil && first.price == 100)
    model.receive(BrokerEvent(kind: "disconnect"))
    model.setLayout(.grid)
    #expect(model.current.visible.allSatisfy { $0.store.source == .offline })
    #expect(first.price == 100)
    model.nameWorkspace("Other", renaming: false)
    #expect(model.store.source == .offline && model.store.price == nil)
    model.useDemo()
    #expect(model.store.source == .demo && model.store.price != nil)
}

@Test func cumulativeVolumeAndLatestCandle() {
    var series = Series()
    var bar = Candle(time: 100, open: 100, high: 102, low: 98, close: 101, volume: 420)
    series.put(bar)
    bar.close = 102
    bar.volume = 505
    series.put(bar)
    #expect(series.candles == [bar])
    let next = Candle(time: 400, open: 102, high: 103, low: 99, close: 100, volume: 20)
    series.put(next)
    series.put(bar)
    #expect(series.candles == [bar, next])
}

@Test(arguments: Interval.allCases)
func reproducibleBars(interval: Interval) throws {
    let mes = Instrument.catalog[0]
    let now = Date(timeIntervalSince1970: 1_798_000_000)
    var a = Demo(mes, interval)
    var b = a
    let bars = a.history(at: now, close: mes.demoPrice)
    #expect(bars == b.history(at: now, close: mes.demoPrice))
    #expect(zip(bars, bars.dropFirst()).allSatisfy { $0.time < $1.time })
    #expect(bars.allSatisfy {
        $0.low <= min($0.open, $0.close) && $0.high >= max($0.open, $0.close) &&
        $0.volume > 0 && $0.close.truncatingRemainder(dividingBy: mes.tick) == 0
    })
    let last = try #require(bars.last)
    let update = a.tick(at: now, last: last)
    #expect(update.time == last.time)
    #expect(update.open == last.open && update.volume > last.volume)
    let next = a.tick(at: now.addingTimeInterval(Double(interval.seconds)), last: update)
    #expect(next.time > update.time && next.open == update.close)
}

@Test func demoIntervalAggregation() throws {
    let mes = Instrument.catalog[0]
    let now = Date(timeIntervalSince1970: 1_798_000_000)
    var minute = Demo(mes, .minute)
    var five = Demo(mes, .five)
    let bars = minute.history(at: now, close: mes.demoPrice)
    let combined = try #require(five.history(at: now, close: mes.demoPrice).last)
    let slice = bars.filter { $0.time >= combined.time }
    #expect(slice.first?.open == combined.open && slice.last?.close == combined.close)
    #expect(slice.map(\.high).max() == combined.high && slice.map(\.low).min() == combined.low)
    #expect(slice.map(\.volume).reduce(0, +) == combined.volume)
    #expect(minute.reference == five.reference && five.reference != nil)
    var changed = Demo(mes, .hour)
    let updated = changed.history(at: now, close: mes.demoPrice + 1)
    #expect(changed.reference == five.reference && updated.last?.close == mes.demoPrice + 1)
}

@Test func zoomKeepsThePointUnderTheCursor() {
    var view = Viewport(spacing: 10, offset: 75)
    view.zoom(factor: 2, fromRight: 200)
    #expect(view.offset + 200 / view.spacing == 95)
    view.offset = 200
    #expect(view.limited(width: 600, count: 100) == 69)
    #expect(view.limited(width: 600, count: 5) == 0)
}

@Test func rightMarginKeepsRecentCandlesVisible() {
    let view = Viewport(spacing: 10, offset: -500)
    #expect(view.limited(width: 600, count: 100) == -58)
    #expect(view.limited(width: 600, count: 1) == -58)
    #expect(view.limited(width: 10, count: 1) == 0)
    var latest = Viewport()
    latest.zoom(factor: 0.5, fromRight: 200)
    #expect(latest.offset == 0)
}

@Test func priceZoomPreservesAnchorAndTime() {
    var view = Viewport(spacing: 17, offset: 32)
    view.zoomPrice(factor: 2, fromTop: 0.25)
    #expect(view.priceSpan == 0.5)
    #expect(view.priceOffset + 0.25 * view.priceSpan == 0.25)
    view.zoomPrice(factor: 0.25, fromTop: 0.25)
    #expect(view.priceSpan == 2)
    #expect(view.priceOffset + 0.25 * view.priceSpan == 0.25)
    view.zoomPrice(factor: 100, fromTop: 1)
    #expect(view.priceSpan == 0.125 && view.priceOffset + view.priceSpan == 1)
    view.zoomPrice(factor: 0.001, fromTop: 0)
    #expect(view.priceSpan == 4 && view.priceOffset == 0)
    view.fitPrice()
    #expect(view.priceSpan == 1 && view.priceOffset == 0)
    #expect(view.spacing == 17 && view.offset == 32)
}

@Test func verticalPanMovesPricesWithThePointer() {
    var view = Viewport(spacing: 17, offset: 32)
    let fit = (top: 110.0, range: 20.0)
    view.panPrice(by: 0.25, fit: fit)
    #expect(view.priceOffset == 0 && view.pinnedPrices == nil)

    view.zoomPrice(factor: 2, fromTop: 0.5)
    let start = view.priceOffset
    view.panPrice(by: 0.25, fit: fit)
    #expect((start - view.priceOffset) / view.priceSpan == 0.25)
    #expect(view.spacing == 17 && view.offset == 32)
    view.panPrice(by: -0.25, fit: (top: 200, range: 100))
    #expect(view.priceOffset == start && view.priceSpan == 0.5)
    #expect(view.pinnedPrices?.top == fit.top && view.pinnedPrices?.range == fit.range)

    view.panPrice(by: 0.75, fit: fit)
    let anchor = view.priceOffset + 0.25 * view.priceSpan
    view.zoomPrice(factor: 2, fromTop: 0.25)
    #expect(view.priceOffset + 0.25 * view.priceSpan == anchor)
    view.fitPrice()
    #expect(view.pinnedPrices == nil && !view.canPanPrice)
    #expect(view.priceOffset == 0 && view.priceSpan == 1)
}

@Test func searchByCompanyNameAndAlias() {
    for query in ["vw", " VolksWagen ", "volks wag", "Völkswagen"] {
        #expect(Instrument.matches(query).prefix(4).map(\.id) == ["IBIS:VOW", "IBIS:VOW3", "VWAGY", "VWAPY"])
    }
    #expect(Instrument.matches("google").map(\.symbol) == ["GOOGL", "GOOG"])
    #expect(Instrument.matches("AMAZON").map(\.symbol) == ["AMZN"])
    #expect(Instrument.matches("coca cola").first?.symbol == "KO")
    #expect(Instrument.matches("BRK.B").first?.symbol == "BRK B")
    #expect(Instrument.matches("advanced micro").first?.symbol == "AMD")
    #expect(Instrument.matches("SPY", favorites: ["SPYG"]).first?.symbol == "SPY")
    #expect(Instrument.matches("Q").contains { $0.symbol == "Q" })
    #expect(Instrument.matches("unknown name").isEmpty)
    #expect(Instrument.matches("???").isEmpty)
}

@Test @MainActor func brokerSearchMergesAndRemembersNames() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    let hit = SymbolMatch(symbol: "EXM", name: "Example Motors", exchange: "NYSE")
    let other = SymbolMatch(symbol: "VWOT", name: "Other", exchange: "NASDAQ")
    #expect(Instrument.matches("vw", favorites: ["VWOT"], remote: [other]).first?.id == "IBIS:VOW")
    #expect(Instrument.matches("example", allowDirect: false).isEmpty)
    let rows = Instrument.matches("example", favorites: ["EXM"], remote: [hit, hit])
    #expect(rows.map(\.symbol) == ["EXM"])
    let result = try #require(rows.first)
    #expect(result.name == "Example Motors")
    settings.remember(result)
    settings.toggleFavorite(result.symbol)
    let restored = AppSettings(defaults: defaults)
    #expect(Instrument.matches("", favorites: restored.favorites, names: restored.symbolNames).first == result)
    #expect(Instrument.matches("motors", names: restored.symbolNames).first == result)
    defaults.set(result.symbol, forKey: "symbol")
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    #expect(store.instrument == result)
}

@Test @MainActor func searchAndPersistence() throws {
    let name = "IrisTest-\(UUID())"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let store = MarketStore(defaults: defaults)
    #expect(store.instrument.symbol == "MES" && store.interval == .five)
    #expect(Instrument.matches("invesco").first?.symbol == "QQQ")
    #expect(Instrument.find("  xyz ")?.symbol == "XYZ")
    #expect(Instrument.find("A$%") == nil)
    store.select(try #require(Instrument.find("qqq")), .fourHours)
    let new = MarketStore(defaults: defaults)
    #expect(new.instrument.symbol == "QQQ" && new.interval == .fourHours)
    #expect(new.status(at: Date()) == "Simulated data")
    store.stop()
    new.stop()
}

@Test @MainActor func appSettingsPersistLocally() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    #expect(settings.showSymbol)
    settings.showSymbol = false
    settings.toggleFavorite("AMD")
    settings.toggleFavorite("QQQ")
    #expect(settings.appearance == .system && !settings.showPrice && !settings.showChange && !settings.openStudio)
    settings.appearance = .light
    settings.showPrice = true
    settings.showChange = true
    settings.openStudio = true
    let restored = AppSettings(defaults: defaults)
    #expect(!restored.showSymbol && restored.favorites == ["AMD", "QQQ"])
    let rows = Instrument.matches("", favorites: restored.favorites).map(\.id)
    #expect(rows.prefix(2) == ["AMD", "QQQ"] && Set(rows).count == rows.count)
    #expect(Instrument.matches("am", favorites: restored.favorites).first?.symbol == "AMD")
    restored.toggleFavorite("QQQ")
    #expect(AppSettings(defaults: defaults).favorites == ["AMD"])
    #expect(restored.appearance == .light && restored.showPrice && restored.showChange && restored.openStudio)
}

@Test @MainActor func dailyMenuBarChange() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    store.beginConnection()
    let now = Date()
    store.receive(BrokerEvent(kind: "ready"), now: now)
    func send(_ kind: String, _ value: Double) {
        store.receive(BrokerEvent(id: store.requestID, kind: kind, value: value), now: now)
    }
    func title() -> NSAttributedString { store.menuBarTitle(at: now, showChange: true) }
    send("type", 1)
    send("tradeTime", now.timeIntervalSince1970)
    send("last", 202.5)
    #expect(title().string == "MES 202.50")
    send("previous", 0)
    #expect(title().string == "MES 202.50")
    send("previous", 200)
    let up = title()
    #expect(up.string == "MES 202.50 +1.25%")
    #expect(up.attribute(.foregroundColor, at: up.length - 1, effectiveRange: nil) as? NSColor == Ink.color(0x005833))
    #expect(store.menuBarTitle(at: now, showChange: true, showSymbol: false).string == "202.50 +1.25%")
    #expect(store.menuBarTitle(at: now, showSymbol: false).string == "202.50")
    #expect(up.attribute(.foregroundColor, at: 5, effectiveRange: nil) == nil)
    #expect(store.menuBarTitle(at: now).string == "MES 202.50")
    send("last", 200)
    let flat = title()
    #expect(flat.string == "MES 200.00 0.00%")
    #expect(flat.attribute(.foregroundColor, at: flat.length - 1, effectiveRange: nil) == nil)
    send("delayed", 199)
    let down = title()
    #expect(down.string == "MES 199.00 −0.50% · Delayed")
    #expect(down.attribute(.foregroundColor, at: 12, effectiveRange: nil) as? NSColor == Ink.color(0x99152d))
    let compact = store.menuBarTitle(at: now, showChange: true, showSymbol: false, dark: true)
    #expect(compact.string == "199.00 −0.50% · Delayed")
    #expect(compact.attribute(.foregroundColor, at: 8, effectiveRange: nil) as? NSColor == Ink.color(0xffb3b0))
    #expect(compact.attribute(.backgroundColor, at: 8, effectiveRange: nil) != nil)
    #expect(down.attribute(.foregroundColor, at: down.length - 1, effectiveRange: nil) == nil)
    store.select(.catalog[1], .hour)
    #expect(title().string == "QQQ —")
}

@Test @MainActor func independentFeedsAndReconnect() throws {
    let name = "IrisTest-\(UUID())"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let store = MarketStore(defaults: defaults)
    store.beginConnection()
    let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    store.receive(BrokerEvent(kind: "ready"), now: now)
    let old = store.requestID
    store.select(try #require(Instrument.find("QQQ")), .five)
    let id = store.requestID
    store.receive(BrokerEvent(id: old, kind: "last", value: 9))
    #expect(store.price == nil)
    let bar = Candle(time: Int(now.timeIntervalSince1970) - 30, open: 15, high: 18, low: 14, close: 16, volume: 20)
    store.receive(BrokerEvent(id: id, kind: "history", bars: [bar]))
    #expect(store.price == 16 && store.status(at: now).contains("Waiting"))
    #expect(store.menuBarTitle(at: now).string == "QQQ —")
    store.receive(BrokerEvent(id: id, kind: "last", value: 16))
    store.receive(BrokerEvent(id: id, kind: "tradeTime", value: now.timeIntervalSince1970 - 4))
    #expect(store.quotes(at: now) == "Unverified")
    store.receive(BrokerEvent(id: id, kind: "tradeTime", value: now.timeIntervalSince1970))
    #expect(store.quotes(at: now) == "Streaming")
    #expect(store.menuBarTitle(at: now).string == "QQQ 16.00 · Streaming")
    #expect(store.quotes(at: now.addingTimeInterval(95)) == "Stale")
    store.receive(BrokerEvent(id: id, kind: "quoteError", detail: "IBKR 354"))
    #expect(store.status(at: now).contains("Unavailable"))
    #expect(store.menuBarTitle(at: now).string == "QQQ · Unavailable")
    #expect(store.series.candles == [bar])
    store.receive(BrokerEvent(id: id, kind: "delayed", value: 17))
    #expect(store.quotes(at: now) == "Delayed")
    #expect(store.menuBarTitle(at: now).string == "QQQ 17.00 · Delayed")
    store.receive(BrokerEvent(id: id, kind: "type", value: 1))
    #expect(store.quotes(at: now) != "Live")
    store.receive(BrokerEvent(id: id, kind: "last", value: 17))
    store.receive(BrokerEvent(id: id, kind: "tradeTime", value: now.timeIntervalSince1970))
    #expect(store.status(at: now) == "Live")
    #expect(store.menuBarTitle(at: now).string == "QQQ 17.00")
    #expect(store.menuBarTitle(at: now.addingTimeInterval(95)).string == "QQQ 17.00 · Stale")
    #expect(store.status(at: now.addingTimeInterval(95)).contains("Stale"))
    store.receive(BrokerEvent(kind: "disconnect"))
    #expect(store.menuBarTitle(at: now).string == "QQQ · Offline")
    #expect(store.status(at: now).contains("Stale"))
    #expect(store.timestamp == now && store.price == 17)
    store.receive(BrokerEvent(id: id, kind: "last", value: 99))
    #expect(store.price == 17)
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"))
    store.receive(BrokerEvent(id: store.requestID, kind: "contract"))
    #expect(store.price == 17 && store.timestamp == now)
    #expect(store.series.candles == [bar] && store.status(at: now).contains("Stale"))
    store.receive(BrokerEvent(id: store.requestID, kind: "historyError", detail: "IBKR 162"))
    store.receive(BrokerEvent(id: store.requestID, kind: "type", value: 1))
    store.receive(BrokerEvent(id: store.requestID, kind: "last", value: 18))
    store.receive(BrokerEvent(id: store.requestID, kind: "tradeTime", value: now.timeIntervalSince1970))
    #expect(store.price == 18 && store.quotes(at: now) == "Live")
    #expect(store.status(at: now).contains("History unavailable"))
    store.receive(BrokerEvent(id: store.requestID, kind: "type", value: 4))
    store.receive(BrokerEvent(id: store.requestID, kind: "delayed", value: 14))
    #expect(store.quotes(at: now) == "Delayed frozen")
    store.useDemo()
    #expect(store.menuBarTitle(at: now).string == "QQQ 548.32 · Demo")
    #expect(store.price == store.instrument.demoPrice)
    store.stop()
}
