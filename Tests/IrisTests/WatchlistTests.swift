import AppKit
import SwiftUI
import Testing
@testable import Iris

private let tickers = "MES QQQ AAPL IBIS:SAP SAP MSFT NVDA SPY TSLA GOOGL META AMD AMZN JPM DIS AVGO"
    .split(separator: " ").compactMap { Instrument.find(String($0)) }

@Test @MainActor func watchlistNamesFavoritesAndRestart() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    let book = Watchlists(defaults: defaults, settings: settings)
    let initial = book.current.id
    settings.toggleFavorite("IBIS:SAP")
    settings.toggleFavorite("SAP")
    book.importFavorites()
    book.importFavorites()
    #expect(book.current.symbols == ["IBIS:SAP", "SAP"])
    book.move("SAP", to: 0)
    #expect(book.current.symbols == ["SAP", "IBIS:SAP"])
    book.name("  Tech  ", rename: false)
    #expect(book.current.name == "Tech")
    #expect(!book.canName(" teCH ", rename: false))
    #expect(!book.canName(" ", rename: true))
    book.add([Instrument(symbol: "TESTX", name: "Synthetic company", demoPrice: 100)])
    book.add([tickers[1], tickers[1]])
    book.name("Growth", rename: true)
    book.sort(by: .volume)
    book.move("QQQ", to: 0)
    book.sidebar = true
    let restored = Watchlists(defaults: defaults, settings: AppSettings(defaults: defaults))
    #expect(restored.lists.count == 2 && restored.current.name == "Growth")
    #expect(restored.current.symbols == ["TESTX", "QQQ"])
    #expect(restored.items.first?.name == "Synthetic company")
    #expect(restored.current.sort == .volume && restored.sidebar && !restored.visible)
    restored.select(initial)
    restored.remove("SAP")
    #expect(restored.current.symbols == ["IBIS:SAP"] && settings.favorites == ["IBIS:SAP", "SAP"])
    restored.deleteCurrent()
    #expect(restored.current.name == "Growth")
    restored.deleteCurrent()
    #expect(restored.lists.count == 1 && restored.items.isEmpty)
}

@Test @MainActor func watchlistSortingAndTradingDays() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let book = Watchlists(defaults: defaults, settings: AppSettings(defaults: defaults))
    func bar(_ time: String, _ price: Double, _ volume: Double) -> Candle {
        let stamp = Int(ISO8601DateFormatter().date(from: time)!.timeIntervalSince1970)
        return Candle(time: stamp, open: price, high: price, low: price, close: price, volume: volume)
    }
    // March daylight time. Chicago 17:00 is 22:00 UTC.
    let bars = [bar("2026-03-10T20:45:00Z", 50, 25), bar("2026-03-10T22:00:00Z", 80, 5),
                bar("2026-03-10T22:15:00Z", 90, 8)]
    let mes = WatchQuote(instrument: tickers[0], price: 90, previous: 100, bars: bars, interval: .fifteen, status: "Demo")
    let stock = WatchQuote(instrument: tickers[1], price: 80, previous: 40, bars: bars, interval: .fifteen, status: "Demo")
    let waiting = WatchQuote(instrument: tickers[2], price: nil, previous: 0, bars: [], interval: .day, status: "Waiting")
    #expect(mes.volume == 13 && mes.closes == [80, 90] && mes.change == -10)
    #expect(stock.volume == 38 && stock.closes == [50, 80, 90] && stock.change == 100)
    let rows = [waiting, mes, stock]
    for column in Watchlist.Sort.allCases {
        book.sort(by: column)
        #expect(book.current.ordered(rows).map(\.id) == (column == .price ? ["MES","QQQ","AAPL"] : ["QQQ","MES","AAPL"]))
        book.sort(by: column)
        #expect(book.current.ordered(rows).map(\.id) == (column == .price ? ["QQQ","MES","AAPL"] : ["MES","QQQ","AAPL"]))
        book.sort(by: column)
        #expect(book.current.ordered(rows).map(\.id) == rows.map(\.id))
    }
}

@Test @MainActor func watchlistWorkspaceSelectionAndOverview() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let book = model.watchlists
    book.name("Main", rename: true)
    book.add(Array(tickers.prefix(3)))
    model.setLayout(.columns)
    for pane in model.current.panes { model.setLinkGroup(.green, for: pane) }
    let frames = model.current.panes.map { $0.store.interval }
    model.chooseWatchItem(tickers[1])
    #expect(model.current.panes.allSatisfy { $0.store.instrument.id == "QQQ" })
    #expect(model.current.panes.map { $0.store.interval } == frames)
    book.quickOpen = true
    #expect(model.watchFeeds.count == 2)
    #expect(model.watchStores[1] === model.store)
    model.focus(1)
    #expect(model.watchStores[1] === model.store)
    model.overviewFromWatchlist()
    #expect(model.current.name == "Main 2" && model.current.overview != nil)
    #expect(model.watchFeeds.isEmpty && model.watchStores.count == 3)
    model.chooseWatchItem(tickers[2])
    #expect(model.current.focus == 2 && model.current.panes.count == 3)
    model.chooseWatchItem(tickers[3])
    #expect(model.current.focus == 3 && model.current.panes.count == 4)
    book.remove("QQQ")
    #expect(model.current.panes.map { $0.store.instrument.id } == ["MES", "QQQ", "AAPL", "IBIS:SAP"])
    #expect(book.current.symbols == ["MES", "AAPL"])
}

@Test @MainActor func watchlistSharedFeedsAndReconnect() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults) { broker, _, callback in
        #expect(broker.role == .readOnly)
        callback(BrokerEvent(kind: "ready"))
    }
    defer { model.stop() }
    let book = model.watchlists
    book.add(tickers)
    book.sidebar = true
    #expect(model.watchFeeds.isEmpty)
    book.studioVisible = true
    #expect(model.watchFeeds.count == 15 && model.watchStores.count == 16)
    model.connect(host: .gateway, port: 4001)
    let feed = try #require(model.watchFeeds["AAPL"])
    let first = feed.requestID
    model.receive(BrokerEvent(id: first, kind: "last", value: 123))
    #expect(feed.price == 123 && model.store.price != 123)
    book.quickOpen = true
    book.studioVisible = false
    #expect(model.watchFeeds["AAPL"] === feed && feed.requestID == first)
    model.willSleep()
    #expect(feed.source == .offline)
    model.didWake()
    #expect(feed.source == .connected && feed.requestID != first)
    model.receive(BrokerEvent(id: feed.requestID, kind: "last", value: 125))
    model.receive(BrokerEvent(id: first, kind: "last", value: 99))
    #expect(feed.price == 125)
    model.chooseWatchItem(tickers[2])
    #expect(model.watchFeeds["AAPL"] == nil && model.watchStores[2] === model.store)
    book.quickOpen = false
    #expect(model.watchStores.isEmpty && model.watchFeeds.isEmpty)
    book.studioVisible = true
    model.useDemo()
    #expect(model.watchStores.allSatisfy { $0.source == .demo })
    book.name("Empty", rename: false)
    #expect(model.watchFeeds.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func watchlistStudioAndQuickChart() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let delegate = AppDelegate(defaults: defaults)
    let model = delegate.model
    let book = model.watchlists
    defer {
        delegate.popover.close()
        delegate.studio?.close()
        NSStatusBar.system.removeStatusItem(delegate.item)
        model.stop()
    }
    func render(_ view: NSView, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(260))
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
        try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
    }
    func click(_ view: NSView, _ x: CGFloat, _ top: CGFloat) async throws {
        let window = try #require(view.window)
        let point = view.convert(CGPoint(x: x, y: view.isFlipped ? top : view.bounds.height - top), to: nil)
        for event in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let mouse = try #require(NSEvent.mouseEvent(with: event, location: point, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(mouse)
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(130))
    }
    book.name("Markets", rename: true)
    book.add(Array(tickers.prefix(8)))
    delegate.setupQuickChart()
    try await Task.sleep(for: .milliseconds(250))
    delegate.togglePopover()
    try await Task.sleep(for: .milliseconds(200))
    try #require(delegate.popover.isShown)
    let quick = try #require(delegate.popover.contentViewController?.view)
    try await render(quick, "watch-button")
    try await click(quick, 318, quick.bounds.height - 21)
    try #require(book.quickOpen)
    try await render(quick, "watch-quick")
    #expect(quick.bounds.width == 470 && model.watchStores.count == 8)
    try await click(quick, 69, 132)
    #expect(!book.quickOpen && model.store.instrument.id == "QQQ")
    book.quickOpen = true
    delegate.popover.performClose(nil)
    try await Task.sleep(for: .milliseconds(100))
    #expect(!book.quickOpen && model.watchFeeds.isEmpty)
    delegate.openStudio()
    let studio = try #require(delegate.studio)
    let view = try #require(studio.contentView)
    studio.appearance = NSAppearance(named: .darkAqua)
    studio.setContentSize(NSSize(width: 1160, height: 735))
    try await Task.sleep(for: .milliseconds(250))
    try await click(view, 26, 73)
    try #require(book.sidebar)
    try await render(view, "watch-studio")
    try await click(view, 124, 290)
    #expect(model.store.instrument.id == "MES")
    #expect(model.watchStores.count == 8)
    try await click(view, 155, view.bounds.height - 54)
    try #require(model.current.overview != nil)
    studio.appearance = NSAppearance(named: .aqua)
    try await click(view, 212, 148)
    #expect(book.current.sort == .change)
    try await render(view, "watch-overview")
    studio.setContentSize(NSSize(width: 825, height: 490))
    try await render(view, "watch-small")
    #expect(view.bounds.width <= 825 && model.watchFeeds.isEmpty)
    model.chooseWatchItem(tickers[7])
    try await render(view, "watch-reveal")
    #expect(model.current.focus == 7)
    studio.close()
    #expect(!book.studioVisible)
}
