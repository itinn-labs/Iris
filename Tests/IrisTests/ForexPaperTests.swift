import AppKit
import SwiftUI
import Testing
@testable import Iris

private func book(_ bid: Double, _ ask: Double, _ time: Int, _ symbol: String = "EURUSD") -> PracticeQuote {
    PracticeQuote(source: .live, instrument: Instrument.find(symbol)!, expiry: nil, price: (bid + ask) / 2,
                  time: time, bid: bid, ask: ask)
}

private func virtual(_ currency: String = "USD", cash: Double = 100_000) -> PracticeAccount {
    PracticeAccount(name: "FX", source: .live, currency: currency, startingBalance: cash, shareFee: 0.01, contractFee: 2)
}

@Test @MainActor func forexPaperLongSpreadPartialExitAndTarget() throws {
    let desk = IrisPaper(url: nil), a = virtual()
    try #require(desk.create(a))
    let entry = book(1.10000, 1.10020, 1)
    try desk.manual(account: a.id, quote: entry, size: 10_000, expected: nil, stop: 1.099, target: 1.1012, at: 1)
    let open = try #require(desk.selected)
    let p = try #require(open.positions["EURUSD"])
    #expect(p.average == 1.10020 && open.fills[0].fee == 0 && open.available == 88998)
    #expect(p.pips(at: 1.10) == "-2.0 pips")
    let loss = try #require(desk.profit(p, at: 1.10, account: open, now: 1))
    #expect(abs(loss + 2) < 1e-8)
    // An ask or midpoint touch cannot close a long.
    desk.observe(book(1.10115, 1.10135, 2), now: 2, account: a.id)
    #expect(desk.selected?.positions["EURUSD"] == p)
    try desk.manual(account: a.id, quote: book(1.10070, 1.10090, 3), size: -5000, expected: p, at: 3)
    let partial = try #require(desk.selected)
    #expect(partial.available == 94501.5 && partial.balance == 100002.5)
    #expect(partial.fills.last?.closed?.pips(at: 1.10070) == "+5.0 pips")
    desk.observe(book(1.10120, 1.10140, 4), now: 4, account: a.id)
    let final = try #require(desk.selected)
    #expect(final.positions.isEmpty && final.available == 100007.5)
    #expect(final.fills.last?.reason == "Target" && final.fills.last?.net == 5)
    #expect(PracticeStats(final.fills).net == 7.5)
}

@Test func forexPaperLimitDragChecksProposedPriceAgainstExecutableSide() throws {
    let quote = book(1.10000, 1.10020, 1)
    for size in [1000, -1000] {
        let order = PracticeLimit(symbol: "EURUSD", expiry: nil, placed: 1, size: size,
                                  price: size > 0 ? 1.099 : 1.101, position: nil, forex: true)
        // A price inside the spread can rest. Touching or crossing the executable side cannot.
        try order.validateMove(to: 1.10010, quote: quote)
        for price in [quote.execution(size), size > 0 ? 1.10021 : 1.09999] {
            #expect(throws: PracticeAccount.Failure.marketable) {
                try order.validateMove(to: price, quote: quote)
            }
        }
    }
}

@Test @MainActor func forexPaperShortTargetAtEntryShowsZero() throws {
    let desk = IrisPaper(url: nil), a = virtual("EUR")
    desk.visible = true
    try #require(desk.create(a))
    let quote = book(1.10000, 1.10020, 1)
    try desk.manual(account: a.id, quote: quote, size: -1000, expected: nil, at: 1)
    let short = try #require(desk.selected?.positions["EURUSD"])
    let scale = DrawingScale(area: CGRect(x: 0, y: 0, width: 400, height: 200), bars: [],
                             lastX: 350, spacing: 10, top: 1.101, range: 0.002, interval: .five, instrument: quote.instrument)
    let handle = ChartOrderHandle(level: .exit(.iris(accountID: a.id, position: short), .target), badge: .zero, line: .null)
    let drag = ChartOrderDrag(handle: handle, scale: scale, start: CGPoint(x: 40, y: 50), point: CGPoint(x: 150, y: 100))
    #expect(drag.preview(in: desk, at: 1)?.detail == "+0.0 pips · 0.00 EUR")
}

@Test @MainActor func forexExitLabelsTrackPendingFillAndRemainingSize() throws {
    let desk = IrisPaper(url: nil), a = virtual("EUR")
    try #require(desk.create(a))
    let quote = book(1.10000, 1.10020, 1)
    func estimate(limitsOnly: Bool = false) throws -> ChartExitEstimate {
        var overlay = AccountOverlay()
        desk.addOverlay(to: &overlay, instrument: quote.instrument, source: .live, limitsOnly: limitsOnly)
        return try #require(overlay.exitEstimate)
    }
    try desk.manual(account: a.id, quote: quote, size: -10000, expected: nil,
                    stop: 1.102, target: 1.099, limit: 1.101, at: 1)
    let pending = try estimate(limitsOnly: true)
    #expect(pending.detail(at: 1.099, includePips: true) == "+20.0 pips · +18.20 EUR")
    #expect(pending.detail(at: 1.102, includePips: false) == "-9.07 EUR")
    desk.observe(book(1.10110, 1.10120, 2), now: 2, account: a.id)
    let filled = try estimate()
    #expect(filled.money(at: 1.099) == "+19.11 EUR")
    let position = try #require(desk.selected?.positions["EURUSD"])
    try desk.manual(account: a.id, quote: book(1.10020, 1.10030, 3), size: 5000, expected: position, at: 3)
    let remaining = try estimate()
    #expect(remaining.money(at: 1.099) == "+9.55 EUR")
    #expect(remaining.money(at: 1.102) == "-4.08 EUR")
}

@Test @MainActor func forexPaperShortLimitAndStopSurviveRestart() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let desk = IrisPaper(url: url), a = virtual("EUR")
    try #require(desk.create(a))
    try desk.manual(account: a.id, quote: book(1.0999, 1.1001, 1), size: -10_000, expected: nil, limit: 1.1000, at: 1)
    let order = try #require(desk.selected?.limits?["EURUSD"])
    try desk.moveLimit(order, account: a.id, price: 1.10005, at: 2)
    let moved = try #require(desk.selected?.limits?["EURUSD"])
    try desk.updateLimitExits(moved, account: a.id, stop: 1.10110, target: 1.09800, at: 3)
    let restored = IrisPaper(url: url)
    restored.observe(book(1.09999, 1.10015, 4), now: 4, account: a.id)
    #expect(restored.selected?.fills.isEmpty == true)
    restored.observe(book(1.10010, 1.10020, 5), now: 5, account: a.id)
    let p = try #require(restored.selected?.positions["EURUSD"])
    #expect(p.average == 1.10010 && p.stop == 1.10110 && p.target == 1.098)
    #expect(restored.selected?.available == 90000)
    let reopened = IrisPaper(url: url)
    reopened.observe(book(1.10090, 1.10110, 6), now: 6, account: a.id)
    let saved = try #require(IrisPaper(url: url).selected)
    let fill = try #require(saved.fills.last)
    #expect(saved.positions.isEmpty && fill.reason == "Stop" && fill.price == 1.10110)
    #expect(fill.closed?.pips(at: fill.price) == "-10.0 pips")
    #expect(abs(saved.balance - (100000 - 10 / 1.10110)) < 1e-7)
}

@Test @MainActor func forexPaperBuyLimitAndCrossConversionPause() throws {
    let desk = IrisPaper(url: nil), a = virtual("CHF")
    try #require(desk.create(a))
    let entry = book(1.10001, 1.10021, 100)
    #expect(throws: PracticeAccount.Failure.conversion) {
        try desk.manual(account: a.id, quote: entry, size: 10000, expected: nil, at: 100)
    }
    desk.updateForexBook("USDCHF", quote: book(0.8999, 0.9001, 101, "USDCHF"))
    try desk.manual(account: a.id, quote: entry, size: 10000, expected: nil, limit: 1.10011, at: 101)
    desk.observe(book(1.1000, 1.1001, 195), now: 195, account: a.id)
    let pending = try #require(desk.selected?.limits?["EURUSD"])
    #expect(pending.rejection == nil)
    desk.updateForexBook("USDCHF", quote: book(0.8999, 0.9001, 196, "USDCHF"))
    let fill = book(1.0999, 1.10000, 197)
    desk.observe(fill, now: 197, account: a.id)
    let p = try #require(desk.selected?.positions["EURUSD"])
    #expect(p.average == 1.1 && desk.selected?.available == 90100)
    try desk.updateExits(account: a.id, position: p, quote: fill, stop: 1.099, target: 1.101, at: 197)
    desk.updateForexBook("USDCHF", quote: nil)
    var overlay = AccountOverlay()
    desk.addOverlay(to: &overlay, instrument: entry.instrument, source: .live, limitsOnly: false)
    #expect(overlay.exitEstimate?.detail(at: 1.101, includePips: true) == "+10.0 pips · Awaiting FX rate")
    desk.observe(book(1.101, 1.1012, 198), now: 198, account: a.id)
    #expect(desk.selected?.positions.count == 1)
    #expect(desk.profit(p, at: 1.101, account: a, now: 198) == nil)
    desk.updateForexBook("USDCHF", quote: book(0.9099, 0.9101, 199, "USDCHF"))
    desk.observe(book(1.101, 1.1012, 200), now: 200, account: a.id)
    #expect(desk.selected?.balance == 100009.1)
    #expect(desk.selected?.fills.last?.forexRate == 0.91)
}

@Test func forexPaperJPYAndSizing() throws {
    var a = virtual(cash: 1000)
    let entry = book(150, 150.01, 10, "USDJPY")
    #expect(throws: PracticeAccount.Failure.funds) { try a.fill(entry, size: 1001, at: 10, reason: "Manual") }
    #expect(throws: PracticeAccount.Failure.levels) { try a.fill(entry, size: 1000, at: 10, reason: "Manual", stop: 150.005) }
    try a.fill(entry, size: 1000, at: 10, reason: "Manual")
    try a.fill(book(150.11, 150.12, 12, "USDJPY"), size: -1000, at: 12, reason: "Manual")
    let exit = try #require(a.fills.last)
    #expect(exit.closed?.pips(at: exit.price) == "+10.0 pips")
    #expect(abs(a.balance - 1000 - 100 / 150.11) < 1e-7)
    for symbol in ["EURUSD", "GBPUSD", "AUDUSD", "NZDUSD", "USDCHF", "USDCAD", "USDJPY"] {
        let item = try #require(Instrument.find(symbol))
        for currency in ["USD", "EUR", "CHF"] {
            var account = virtual(currency)
            let quote = book(item.demoPrice, item.demoPrice + item.pip, 1, symbol)
            try account.fill(quote, size: -1000, at: 1, reason: "Manual", usdRate: 0.9)
            try account.fill(quote, size: 1000, at: 1, reason: "Manual", usdRate: 0.9)
            #expect(account.balance < account.startingBalance && account.valid && account.positions.isEmpty)
            #expect(account.fills.last?.closed?.pips(at: quote.execution(1)) == "-1.0 pips")
        }
    }
}

@Test @MainActor func forexPaperLegacyDemoAndBadBooks() throws {
    let desk = IrisPaper(url: nil)
    var a = PracticeAccount(name: "Old", source: .demo, currency: "USD", startingBalance: 1500, shareFee: 0.01, contractFee: 0)
    let eur = try #require(Instrument.find("EURUSD"))
    let prior = PracticePosition(id: UUID(), symbol: "EURUSD", expiry: nil, size: 2, average: 60, test: nil, opened: 1)
    a.positions[eur.id] = prior
    a.limits = ["USDJPY": PracticeLimit(symbol: "USDJPY", expiry: nil, placed: 1, size: 1, price: 180, position: nil)]
    try #require(desk.create(a))
    let price = PracticeQuote(source: .demo, instrument: eur, expiry: nil, price: 1.1, time: 2, bid: 1.09995, ask: 1.10005)
    #expect(throws: PracticeAccount.Failure.legacy) {
        try desk.manual(account: a.id, quote: price, size: -2, expected: prior, at: 2)
    }
    let jpy = try #require(Instrument.find("USDJPY"))
    desk.observe(PracticeQuote(source: .demo, instrument: jpy, expiry: nil, price: 150, time: 2, bid: 149.99, ask: 150.01), now: 2, account: a.id)
    #expect(desk.selected?.fills.isEmpty == true && desk.selected?.balance == 1499.98)
    var overlay = AccountOverlay()
    desk.addOverlay(to: &overlay, instrument: eur, source: .demo, limitsOnly: false)
    #expect(overlay.holdings.isEmpty)
    #expect(!book(1.11, 1.1, 0).valid(at: 0))
    #expect(!book(1.11, 1.12, 0).valid(at: 91))
    #expect(!book(1.11, .infinity, 0).valid(at: 0))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func forexPaperStudioOrders() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let model = StudioModel(defaults: defaults)
    let desk = model.practice, item = try #require(Instrument.find("EURUSD"))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close(); model.stop(); defaults.removePersistentDomain(forName: suite) }
    model.store.select(item, .five)
    let a = PracticeAccount(name: "Practice", source: .demo, currency: "EUR", startingBalance: 10000, shareFee: 1, contractFee: 0)
    try #require(desk.create(a))
    model.portfolioMode = .irisPaper
    model.portfolio.expanded = true
    let host = NSHostingView(rootView: Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}))
    window.contentView = host
    window.orderFront(nil)
    let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
    func render(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("fx-paper-" + name + ".png"))
    }
    let quote = try #require(model.store.practiceQuote(at: .now))
    #expect(abs(quote.execution(1) - quote.execution(-1) - item.pip) < 1e-10)
    let limit = (quote.price * 100000 - 40).rounded() / 100000
    let action = try #require(model.limitAction(for: model.current.selected))
    action(limit, true)
    try await render("ticket")
    #expect(model.practiceOrder?.limit == limit)
    model.practiceOrder = nil
    model.settings.oneClickPaper = true
    desk.quickUnlocked = true
    try model.quickTrade(account: a, instrument: item, size: 1000, limit: limit, now: .now)
    try await render("pending")
    let plot = model.current.selected.plot
    let chip = try #require(plot.orderHandles.first { $0.level.title == "Pending TP" })
    let scale = try #require(plot.drawing.scale)
    let start = CGPoint(x: chip.badge.midX, y: chip.badge.midY)
    let y = scale.point(DrawingAnchor(time: quote.time, price: limit + 0.00121)).y
    let drag = ChartOrderDrag(handle: chip, scale: scale, start: start, point: CGPoint(x: scale.area.midX, y: y))
    let now = Int(Date.now.timeIntervalSince1970)
    let preview = try #require(drag.preview(in: desk, at: now))
    #expect(preview.detail.contains("+12.1 pips") && preview.detail.contains("EUR"))
    #expect(drag.finish(in: desk, at: now) == nil)
    let pending = try #require(desk.selected?.limits?[item.id])
    #expect(pending.target == preview.price)
    try await render("pending-exits")
    #expect(plot.account.exitEstimate?.detail(at: preview.price, includePips: true) == preview.detail)
    #expect(desk.cancel(pending, account: a.id))
    try model.quickTrade(account: a, instrument: item, size: 1000, limit: nil, now: .now)
    let p = try #require(desk.selected?.positions[item.id])
    let overlay = model.accountOverlay(for: item)
    let opened = try #require(overlay.accountTrades.first)
    #expect(opened.summary.contains("-1.0 pips") && opened.summary.contains("EUR"))
    #expect(opened.entry.contract.matches(item, expiry: nil))
    var real = opened.entry.contract
    real.practiceSource = nil
    #expect(!real.matches(item, expiry: nil))
    let current = try #require(model.store.practiceQuote(at: .now))
    try desk.updateExits(account: a.id, position: p, quote: current, stop: limit, target: preview.price, at: now)
    try await render("open")
    #expect(plot.orderHandles.count == 2)
    let active = try #require(desk.selected)
    try model.quickTrade(account: active, instrument: item, size: -1000, limit: nil, now: .now)
    let closed = try #require(model.accountOverlay(for: item).accountTrades.first)
    #expect(closed.summary.contains("pips") && closed.summary.contains("EUR"))
    #expect(closed.details(zone: .current).joined().contains(item.formatPrice(limit)))
}

@Test @MainActor func forexPaperBackgroundQuotesAfterReconnect() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    var deliver: (@MainActor (BrokerEvent) -> Void)!
    let model = StudioModel(defaults: defaults) { broker, _, callback in
        #expect(broker.role == .readOnly)
        deliver = callback
    }
    defer { model.stop(); defaults.removePersistentDomain(forName: suite) }
    let desk = model.practice, a = virtual("CHF")
    try #require(desk.create(a))
    model.portfolioMode = .irisPaper
    let item = try #require(Instrument.find("EURUSD"))
    model.store.select(item, .five)
    model.connect(host: .gateway, port: 4001)
    deliver(BrokerEvent(kind: "ready"))
    let now = Int(Date.now.timeIntervalSince1970)
    // Keep this synthetic session open over weekends too.
    func send(_ feed: MarketStore, bid: Double, ask: Double, type: Double = 1) {
        let id = feed.requestID
        deliver(BrokerEvent(id: id, kind: "fxHours", detail: "20200101:0000-20991231:2300"))
        deliver(BrokerEvent(id: id, kind: "type", value: type))
        deliver(BrokerEvent(id: id, kind: "fxBid", value: bid))
        deliver(BrokerEvent(id: id, kind: "fxAsk", value: ask))
    }
    let rate = try #require(model.practiceInput(for: "USDCHF"))
    #expect(rate.quotesOnly)
    send(rate, bid: 0.8999, ask: 0.9001)
    send(model.store, bid: 1.1001, ask: 1.1003)
    let quote = try #require(model.store.practiceQuote(at: .now))
    try desk.manual(account: a.id, quote: quote, size: 10000, expected: nil, target: 1.1010, limit: 1.1, at: quote.time)
    model.store.select(try #require(Instrument.find("SPY")), .five)
    model.portfolioMode = .readOnly
    let first = try #require(model.practiceInput(for: item.id))
    #expect(first.quotesOnly && first !== model.store)
    send(first, bid: 1.0998, ask: 1.1000, type: 3)
    #expect(desk.selected?.fills.isEmpty == true)
    let old = deliver
    deliver(BrokerEvent(kind: "disconnect"))
    #expect(desk.usdRate(item, account: a, now: now) == nil)
    model.connect(host: .gateway, port: 4001)
    deliver(BrokerEvent(kind: "ready"))
    let fresh = try #require(model.practiceInput(for: item.id))
    #expect(fresh !== first)
    old?(BrokerEvent(id: first.requestID, kind: "fxAsk", value: 1.1))
    send(fresh, bid: 1.0998, ask: 1.1000)
    #expect(desk.selected?.fills.isEmpty == true)
    let newRate = try #require(model.practiceInput(for: "USDCHF"))
    send(newRate, bid: 0.8999, ask: 0.9001)
    #expect(desk.selected?.positions[item.id]?.average == 1.1000)
    deliver(BrokerEvent(id: newRate.requestID, kind: "quoteError", detail: "Unavailable"))
    send(fresh, bid: 1.1010, ask: 1.1012)
    #expect(desk.selected?.fills.count == 1)
    send(newRate, bid: 0.9199, ask: 0.9201)
    #expect(desk.selected?.fills.last?.net == 9.2 && desk.selected?.positions.isEmpty == true)
    #expect(model.practiceInput(for: item.id) == nil && model.practiceInput(for: "USDCHF") == nil)
    #expect(model.paper.port == nil && !model.paper.armed)
}
