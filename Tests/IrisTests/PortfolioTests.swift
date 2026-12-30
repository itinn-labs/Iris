import SwiftUI
import Testing
@testable import Iris

private let mes = Instrument.catalog[0]
private let stamp = 1_798_500_000
private let contract = BrokerListing(contractID: 1, symbol: "MES", local: "MESH7", kind: "FUT", currency: "USD",
                                     venue: "CME", expiry: "202703")
private func fill(_ time: Int, price: Double = 100, side: String = "BOT", size: Double = 1,
                  result: Double? = nil, listing: BrokerListing = contract) -> BrokerFill {
    BrokerFill(contract: listing, time: time, reported: "Fixture", side: side, exchange: "CME", quantity: size,
               price: price, fee: 0.62, feeCurrency: "USD", realized: result)
}

@Test func brokerTradeScalePartialAndReversal() throws {
    let data = PortfolioSnapshot(balancesAt: 1, tradesAt: 1)
    let start = fill(stamp, size: 2)
    let add = fill(stamp + 1, price: 106)
    let reduce = fill(stamp + 2, price: 103, side: "SLD", result: 3.76)
    let flip = fill(stamp + 3, price: 101, side: "SELL", size: 5, result: -12.48)
    let cover = fill(stamp + 4, price: 98, side: "BUY", size: 3, result: 41.28)
    let pairs = data.matchedTrades([cover, flip, reduce, add, start])
    try #require(pairs.count == 3)
    #expect(pairs.map(\.closedSize) == [1, 2, 3])
    #expect(pairs.map(\.pnl) == [3.76, -12.48, 41.28])
    #expect(pairs.map(\.averageEntry) == [102, 102, nil])
    #expect(pairs[0].entry == start && pairs[0].exit == reduce && pairs[1].entry == start)
    #expect(pairs[2].entry == flip && pairs[2].exit == cover)
    #expect(pairs[0].summary.hasPrefix("IB ▲ avg ") && pairs[2].summary.hasPrefix("IB ▼"))
    #expect(pairs[1].details(zone: mes.zone).first?.contains("2 closed") == true)
    #expect(pairs.allSatisfy { $0.stop == nil && $0.target == nil })
}

@Test func brokerTradeHistoryBoundaries() throws {
    var data = PortfolioSnapshot(balancesAt: 1, tradesAt: 1)
    let buy = fill(stamp)
    let close = fill(stamp + 5, price: 99, side: "SLD", result: -6.24)
    let carry = fill(stamp - 10, price: 105, side: "SLD", result: 16.25)
    let pair = data.matchedTrades([close, buy, carry])
    #expect(pair.count == 1 && pair.first?.entry == buy && pair.first?.exit == close)
    #expect(data.matchedTrades([buy, carry]).isEmpty)
    #expect(data.matchedTrades([close, fill(close.time)]).isEmpty)
    #expect(data.matchedTrades([close, fill(0)]).isEmpty)
    #expect(data.matchedTrades([close, fill(stamp, side: "UNKNOWN")]).isEmpty)
    let unknown = data.matchedTrades([fill(stamp + 1, side: "SLD", result: 0), buy])
    #expect(unknown.count == 1 && unknown.first?.pnl == nil)
    #expect(data.matchedTrades([fill(stamp + 1, side: "SLD"), buy]).count == 1)
    let june = BrokerListing(contractID: 2, symbol: "MES", local: "MESM7", kind: "FUT", currency: "USD",
                             venue: "CME", expiry: "202706")
    #expect(data.matchedTrades([close, fill(stamp, listing: june)]).isEmpty)
    data.warning = "Incomplete"
    #expect(data.matchedTrades([close, buy]).isEmpty)
    data.warning = ""
    data.tradesAt = 0
    #expect(data.matchedTrades([close, buy]).isEmpty)
}

@Test func brokerTradeFractionalShares() throws {
    let stock = BrokerListing(contractID: 3, symbol: "QQQ", local: "QQQ", kind: "STK", currency: "USD",
                              venue: "NASDAQ", expiry: "")
    let data = PortfolioSnapshot(balancesAt: 1, tradesAt: 1)
    let fills = [fill(stamp + 3, price: 99, side: "SLD", size: 0.3, result: -0.5, listing: stock),
                 fill(stamp + 1, price: 101, size: 0.2, listing: stock), fill(stamp, size: 0.1, listing: stock)]
    let trade = try #require(data.matchedTrades(fills).first)
    #expect(trade.closedSize == 0.3 && trade.pnl == -0.5)
    let average = try #require(trade.averageEntry)
    #expect(abs(average - (100 + 2.0 / 3)) < 1e-8)
}

@Test @MainActor func brokerTradeLiveReportsAndIsolation() throws {
    for paper in [false, true] {
        let store = PortfolioStore(paper: paper)
        store.start()
        store.receive(BrokerEvent(kind: "accounts", accounts: ["One", "Two"]))
        let slot = store.requestID
        let first = fill(stamp, price: 101)
        let last = fill(stamp + 3, price: 98)
        var data = PortfolioSnapshot(trades: ["a": first, "b": fill(stamp + 2, side: "SLD"), "c": last],
                                     balancesAt: 1, tradesAt: 1)
        func send() -> AccountOverlay {
            store.receive(BrokerEvent(id: slot, kind: "portfolio", portfolio: data))
            return store.overlay(for: mes)
        }
        #expect(send().accountTrades.isEmpty)
        data.trades["b"]?.realized = -6.24
        #expect(send().accountTrades.isEmpty)
        data.holdings["1"] = Holding(contract: contract, quantity: 1, average: last.price, price: nil,
                                     value: nil, unrealized: nil, realized: nil)
        let complete = send()
        #expect(complete.fills.count == 3 && complete.accountTrades.filter { $0.exit != nil }.count == 1)
        let trade = try #require(complete.accountTrades.first)
        #expect(trade.entry.time == first.time && trade.pnl == -6.24)
        #expect(trade.summary.hasPrefix(paper ? "IB Paper ▲" : "IB ▲"))
        data.trades["b"]?.realized = -6.12
        #expect(send().accountTrades.first?.pnl == -6.12)
        store.showTrades = false
        #expect(store.overlay(for: mes).accountTrades.isEmpty)
        store.showTrades = true
        store.select(2)
        #expect(send().accountTrades.isEmpty && store.snapshot == nil)
    }
}

@Test @MainActor func brokerTradeTracksActivePosition() throws {
    let stock = BrokerListing(contractID: 3, symbol: "QQQ", local: "QQQ", kind: "STK", currency: "USD",
                              venue: "NASDAQ", expiry: "")
    let instrument = try #require(stock.instrument)
    let store = PortfolioStore()
    store.start()
    store.receive(BrokerEvent(kind: "accounts", accounts: ["One"]))
    var data = PortfolioSnapshot(holdings: ["3": Holding(contract: stock, quantity: 1, average: 100, price: nil,
        value: nil, unrealized: 4, realized: nil)], trades: ["a": fill(stamp, listing: stock)], balancesAt: 1, tradesAt: 1)
    func update() -> AccountTrade? {
        store.receive(BrokerEvent(id: store.requestID, kind: "portfolio", portfolio: data))
        return store.overlay(for: instrument).accountTrades.first
    }
    let open = try #require(update())
    #expect(open.exit == nil && open.pnl == 4 && open.details(zone: .gmt)[0].contains("IBKR"))
    data.holdings["3"]?.stream = PositionPnL(at: stamp + 1, daily: nil, unrealized: -2, realized: nil)
    #expect(update()?.pnl == -2)
    store.showPositions = false
    #expect(update() == nil)
    data.holdings = [:]
    data.trades["b"] = fill(stamp + 2, price: 99, side: "SLD", result: -1.25, listing: stock)
    #expect(update()?.pnl == -1.25)
}

@Test func portfolioCandleIdentity() throws {
    let a = Candle(time: stamp, open: 100, high: 102, low: 98, close: 101, volume: 1, mesExpiry: 202703)
    var b = a
    b.mesExpiry = 202706
    #expect(fill(stamp + 299).index(in: [a], instrument: mes, interval: .five) == 0)
    #expect(fill(stamp).index(in: [b], instrument: mes, interval: .five) == nil)
    #expect(fill(stamp + 300).index(in: [a], instrument: mes, interval: .five) == nil)
    #expect(fill(stamp - 1).index(in: [a], instrument: mes, interval: .five) == nil)
    b.mesExpiry = a.mesExpiry
    b.coveredUntil = stamp + 60
    #expect(fill(stamp + 129).index(in: [b], instrument: mes, interval: .five) == nil)
    let monday = Candle(time: 1_797_832_800, open: 100, high: 102, low: 98, close: 101, volume: 1, mesExpiry: 202703)
    #expect(fill(monday.time - 6 * 3600).index(in: [monday], instrument: mes, interval: .day) == 0)
    let listing = BrokerListing(contractID: 10, symbol: "SAP", local: "SAP", kind: "STK", currency: "EUR", venue: "IBIS", expiry: "")
    #expect(listing.instrument?.id == "IBIS:SAP")
    #expect(!listing.matches(try #require(Instrument.find("SAP")), expiry: nil))
    let option = BrokerListing(contractID: 11, symbol: "QQQ", local: "QQQ", kind: "OPT", currency: "USD", venue: "SMART", expiry: "")
    #expect(option.instrument == nil)
}

@Test @MainActor func portfolioAccountIsolation() throws {
    let store = PortfolioStore()
    let event = try JSONDecoder().decode(BrokerEvent.self, from: Data(#"""
    {"id":1,"kind":"portfolio","portfolio":{"values":{"Daily":1},"cash":{},"currency":"USD","holdings":{},"working":null,
    "completed":null,"trades":{"test":{"contract":{"symbol":"MES","contractID":1,"kind":"FUT","expiry":"202703",
    "currency":"USD","local":"MESH7","venue":"CME"},"time":1798500000,"reported":"Fixture","side":"BOT","price":100,
    "exchange":"CME","quantity":1,"fee":0.62,"feeCurrency":"USD"}},"balancesAt":1,"workingAt":1,"completedAt":1,"tradesAt":1,"warning":""}}
    """#.utf8))
    store.start()
    store.receive(BrokerEvent(kind: "accounts", accounts: ["One","Two"]))
    var update = event
    update.id = store.requestID
    store.receive(update)
    #expect(store.overlay(for: mes).fills == [fill(stamp)])
    var close = fill(stamp, side: "SLD")
    #expect(close.reportedResult == nil)
    close.realized = 0
    #expect(close.reportedResult == nil)
    close.realized = -7.5
    #expect(close.reportedResult == -7.5)
    store.showTrades = false
    #expect(store.overlay(for: mes).fills.isEmpty)
    store.select(2)
    store.receive(update)
    #expect(store.slot == 2 && store.snapshot == nil)
    store.reload()
    #expect(store.slot == 2)
    update.id = store.requestID
    store.receive(update)
    #expect(store.snapshot?.values["Daily"] == 1)
    store.connect(nil)
    store.receive(update)
    #expect(store.snapshot == nil && store.accounts.isEmpty && !store.monitoring)
}

@Test func portfolioPositionSizing() throws {
    var drawing = ChartDrawing(symbol: "MES", tool: .long, start: DrawingAnchor(time: stamp, price: 7400),
                               end: DrawingAnchor(time: stamp + 300, price: 7390), plan: PositionPlan(target: 7414))
    #expect(drawing.planTotals(mes) == PlanTotals(quantity: 1, perUnit: 50, risk: 50, reward: 70, multiple: 1.4))
    drawing.plan?.budget = 149.99
    #expect(drawing.planTotals(mes)?.quantity == 2)
    drawing.plan?.budget = 49.99
    #expect(drawing.planTotals(mes)?.quantity == 0)
    drawing.plan?.target = 7300
    #expect(drawing.planTotals(mes) == nil)
    drawing.plan?.target = 7400.12
    #expect(drawing.planTotals(mes) == nil)
    let short = ChartDrawing(symbol: "QQQ", tool: .short, start: DrawingAnchor(time: stamp, price: 100),
                             end: DrawingAnchor(time: stamp + 300, price: 100.1), plan: PositionPlan(target: 99.7, budget: 10))
    #expect(short.planTotals(Instrument.catalog[1]) == PlanTotals(quantity: 100, perUnit: 0.1, risk: 10, reward: 30, multiple: 3))
}

@Test func portfolioPlanOutcomeBeyondBox() throws {
    let drawing = ChartDrawing(symbol: "MES", tool: .long, start: DrawingAnchor(time: stamp, price: 100),
                               end: DrawingAnchor(time: stamp + 300, price: 98), plan: PositionPlan(target: 104, quantity: 2))
    let short = ChartDrawing(symbol: "MES", tool: .short, start: drawing.start,
                             end: DrawingAnchor(time: stamp - 300, price: 102), plan: PositionPlan(target: 96))
    func bar(_ i: Int, _ open: Double, _ high: Double, _ low: Double, _ close: Double) -> Candle {
        Candle(time: stamp + i * 300, open: open, high: high, low: low, close: close, volume: 1, mesExpiry: 202703)
    }
    func check(_ item: ChartDrawing, _ bars: [Candle]) throws -> PlanEvaluation {
        let scale = DrawingScale(area: .zero, bars: bars, lastX: 780, spacing: 10, top: 150, range: 120, interval: .five, instrument: mes)
        return PlanEvaluation(item, totals: try #require(item.planTotals(mes)), scale: scale)
    }
    let miss = bar(0, 105, 106, 101, 102)
    let enter = bar(1, 100, 101, 99, 101)
    let up = bar(2, 101, 105, 100, 102)
    let down = bar(3, 101, 101, 95, 96)
    #expect(try check(drawing, [miss]).state == .waiting)
    let open = try check(drawing, [miss, enter])
    #expect(open.state == .open && open.profit == 10 && open.multiple == 0.5)
    let hit = try check(drawing, [miss, enter, up, down])
    #expect(hit.state == .target && hit.entryIndex == 1 && hit.lastIndex == 2 && hit.price == 104)
    #expect(hit.profit == 40 && hit.multiple == 2)
    #expect(hit.boxEndProfit == 10 && open.boxEndProfit == nil)
    let loss = try check(short, [miss, enter, up, down])
    #expect(loss.state == .stop && loss.profit == -10 && loss.multiple == -1)
    #expect(try check(short, [miss, enter, down]).profit == 20)
    let both = try check(drawing, [miss, enter, bar(2, 100, 106, 95, 105)])
    #expect(both.state == .ambiguous && both.profit == nil && both.multiple == nil)
    let gap = try check(drawing, [miss, enter, bar(2, 95, 106, 93, 104)])
    #expect(gap.state == .stop && gap.profit == -50 && gap.price == 95)
    var roll = up
    roll.mesExpiry = 202706
    #expect(try check(drawing, [miss, enter, roll]).state == .roll)
    #expect(try check(drawing, [enter, up]).state == .history)
    #expect(try check(drawing, [bar(-1, 100, 110, 90, 100)]).state == .waiting)
}

@Test @MainActor func portfolioPlanEditing() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let view = model.current.selected.plot
    let interaction = view.drawing
    let scale = DrawingScale(area: NSRect(x: 0, y: 0, width: 800, height: 480), bars: model.store.series.candles,
                             lastX: 780, spacing: 10, top: 150, range: 120, interval: .five, instrument: mes)
    func attach() {
        interaction.attach(to: view, layer: model.drawingLayer(mes))
        interaction.scale = scale
    }
    attach()
    interaction.choose(.long)
    let entry = CGPoint(x: 200, y: 200), stop = CGPoint(x: 450, y: 240)
    #expect(interaction.down(entry, snap: false, clicks: 1))
    interaction.up(stop, snap: false)
    let original = try #require(model.drawings.items.first)
    #expect(original.plan?.target == 120 && original.end?.price == 90)
    attach()
    #expect(interaction.down(CGPoint(x: 450, y: 120), snap: false, clicks: 1))
    interaction.up(CGPoint(x: 450, y: 144), snap: false)
    let revised = try #require(model.drawings.items.first)
    #expect(revised.plan?.target == 114 && revised.planTotals(mes)?.multiple == 1.4)
    let moved = scale.moved(revised, from: entry, to: stop, snap: false)
    #expect(moved.planTotals(mes) == revised.planTotals(mes))
    #expect(DrawingBook(defaults: defaults).items == [revised])
    model.drawings.history.undo()
    #expect(model.drawings.items == [original])
    interaction.choose(.short)
    #expect(interaction.down(entry, snap: false, clicks: 1))
    interaction.up(entry, snap: false)
    #expect(interaction.down(stop, snap: false, clicks: 1))
    interaction.up(stop, snap: false)
    #expect(model.drawings.items.last?.plan?.target == 80)
    #expect(model.drawings.items.last?.end?.price == 110)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func portfolioPreviews() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let view = model.current.selected.plot
    let portfolio = model.portfolio
    portfolio.start()
    portfolio.receive(BrokerEvent(kind: "accounts", accounts: ["1 · ••••1234"]))
    let h = Holding(contract: contract, quantity: 2, average: 6200, price: 6210, value: 62100, unrealized: 100, realized: 50)
    let o = BrokerOrder(contract: contract, side: "SELL", type: "STP", status: "Submitted", tif: "DAY",
                        quantity: 2, filled: 0, limit: nil, stop: 6190)
    let time = Int(Date.now.timeIntervalSince1970)
    var demo = Demo(mes, .five)
    let bars = demo.history(at: Date(timeIntervalSince1970: Double(stamp)), close: 6200).map { bar in
        var sample = bar
        sample.mesExpiry = 202703
        return sample
    }
    let a = bars[bars.count - 37], b = bars[bars.count - 36]
    var exit = fill(b.time, price: b.close, side: "SLD")
    exit.realized = -7.5
    let sample = PortfolioSnapshot(currency: "USD", values: ["NetLiquidation": 10150, "TotalCashValue": 10050, "Daily": 150,
        "Realized": 50, "Unrealized": 100, "AvailableFunds": 8900, "BuyingPower": 20000, "InitMarginReq": 1250,
        "MaintMarginReq": 1000, "ExcessLiquidity": 9150], cash: ["USD": 10050], holdings: ["1": h], working: [o],
        trades: ["a": fill(a.time, price: a.close), "b": exit],
        balancesAt: time, workingAt: time, completedAt: time, tradesAt: time)
    portfolio.receive(BrokerEvent(id: portfolio.requestID, kind: "portfolio", portfolio: sample))
    portfolio.expanded = true
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
    func render(_ plot: NSView, _ filename: String) throws {
        plot.layoutSubtreeIfNeeded()
        let bitmap = try #require(plot.bitmapImageRepForCachingDisplay(in: plot.bounds))
        plot.cacheDisplay(in: plot.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(filename + ".png"))
    }
    for tab in PortfolioStore.Tab.allCases {
        portfolio.tab = tab
        let host = NSHostingView(rootView: PortfolioPanel(model: model, portfolio: portfolio,
            maxHeight: 230, accent: .indigo, connect: {}).background(Color(nsColor: .windowBackgroundColor)))
        host.frame.size = CGSize(width: 825, height: 218)
        try render(host, "portfolio-" + tab.rawValue)
    }
    view.frame.size = CGSize(width: 1000, height: 460)
    var indicators = Indicators()
    indicators.clear()
    view.drawing.attach(to: view, layer: model.drawingLayer(mes))
    view.account = AccountOverlay(holdings: [h], orders: [o], fills: sample.fills)
    view.configure(bars, price: nil, instrument: mes, interval: .five, compact: false, dark: false, indicators: indicators)
    try render(view, "portfolio-plain")
    let original = view.account
    let c = bars[bars.count - 61], d = bars[bars.count - 46]
    let e = bars[bars.count - 32], f = bars[bars.count - 14]
    let book = PortfolioSnapshot(trades: [
        "1": fill(c.time, price: c.close),
        "2": fill(d.time, price: d.close, side: "SLD", result: (d.close - c.close) * 5 - 1.24),
        "3": fill(e.time, price: e.close, side: "SLD"),
        "4": fill(f.time, price: f.close, result: (e.close - f.close) * 5 - 1.24)
    ], balancesAt: time, tradesAt: time)
    portfolio.receive(BrokerEvent(id: portfolio.requestID, kind: "portfolio", portfolio: book))
    view.account = portfolio.overlay(for: mes)
    try render(view, "portfolio-matched")
    try #require(view.accountTradeMarks.count == 2)
    let left = view.accountTradeMarks[0], right = view.accountTradeMarks[1]
    #expect(left.range.start.x < left.range.end.x && left.contains(left.range.end))
    #expect(!left.contains(right.range.end) && view.orderHandles.isEmpty)
    view.configure(bars, price: nil, instrument: mes, interval: .five, compact: false, dark: true, indicators: indicators)
    try render(view, "portfolio-matched-dark")
    let hoverWindow = NSWindow(contentRect: view.frame, styleMask: .titled, backing: .buffered, defer: false)
    hoverWindow.contentView?.addSubview(view)
    let hover = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(left.range.start, to: nil),
        modifierFlags: [], timestamp: 0, windowNumber: hoverWindow.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1))
    view.mouseMoved(with: hover)
    try render(view, "portfolio-matched-hover")
    let click = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: hover.locationInWindow,
        modifierFlags: [], timestamp: 0, windowNumber: hoverWindow.windowNumber, context: nil,
        eventNumber: 1, clickCount: 1, pressure: 1))
    let menu = try #require(view.menu(for: click))
    #expect(menu.items.contains { $0.title == "Show Entry Candle" })
    #expect(menu.items.contains { $0.title.hasPrefix("Copy Exit Price") })
    #expect(view.orderHandles.isEmpty)
    view.mouseExited(with: hover)
    view.removeFromSuperview()
    view.account = original
    view.configure(bars, price: nil, instrument: mes, interval: .five, compact: false, dark: false, indicators: indicators)
    view.drawing.choose(.long)
    #expect(view.drawing.down(CGPoint(x: 90, y: 235), snap: false, clicks: 1))
    view.drawing.up(CGPoint(x: 360, y: 304), snap: false)
    var drawing = try #require(model.drawings.items.first)
    drawing.plan?.budget = 100
    model.drawings.put(drawing)
    view.drawing.attach(to: view, layer: model.drawingLayer(mes))
    try render(view, "portfolio-light")
    view.configure(bars, price: nil, instrument: mes, interval: .five, compact: false, dark: true, indicators: indicators)
    try render(view, "portfolio-dark")
    let entry = bars[bars.count - 5]
    let recent = ChartDrawing(symbol: "MES", tool: .long, start: DrawingAnchor(time: entry.time, price: entry.close),
                              end: DrawingAnchor(time: entry.time + 300, price: entry.close - 15),
                              plan: PositionPlan(target: entry.close + 30))
    model.drawings.put(recent)
    view.drawing.attach(to: view, layer: model.drawingLayer(mes))
    view.drawing.selected = recent.id
    view.account = AccountOverlay()
    view.frame.size = CGSize(width: 455, height: 250)
    try render(view, "plan-small")
    #expect(view.drawing.scale?.area.minY == 43)
    view.frame.size = CGSize(width: 1100, height: 390)
    view.configure(Array(bars.dropLast()), price: nil, instrument: mes, interval: .five, compact: false, dark: false, indicators: indicators)
    try render(view, "plan-open")
    #expect(view.drawing.scale?.area.minY == 26)
    let editor = NSHostingView(rootView: DrawingEditor(item: drawing, book: model.drawings, workspace: model.current.drawingID,
                                                      instrument: mes) { _ in }.background(Color(nsColor: .windowBackgroundColor)))
    editor.frame.size = editor.fittingSize
    try render(editor, "portfolio-editor")
    portfolio.tab = .positions
    let narrow = NSHostingView(rootView: Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}))
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 825, height: 490), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = narrow
    try render(narrow, "portfolio-narrow")
    #expect(view.drawing.scale != nil)
    model.setLayout(.grid)
    try render(narrow, "portfolio-grid")
    #expect(model.current.visible.allSatisfy { $0.plot.frame.height >= 150 })
}
