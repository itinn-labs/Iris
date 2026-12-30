import SwiftUI
import Testing
@testable import Iris

private let equity = Instrument.catalog[1]
private let contract = BrokerListing(contractID: 9, symbol: "QQQ", local: "QQQ", kind: "STK", currency: "USD", venue: "NASDAQ", expiry: "")
private let sample = Holding(contract: contract, quantity: 3, average: 100, price: 102, value: 306, unrealized: 6, realized: 1,
                             stream: PositionPnL(at: Int(Date.now.timeIntervalSince1970), daily: 10, unrealized: 11, realized: nil))

@Test func paperValidation() {
    var ticket = PaperTicket(equity, close: sample)
    #expect(ticket.quantity == 3 && ticket.side == "SELL" && ticket.closeID == 9)
    ticket.quantity = 4
    #expect(ticket.problem(for: equity, bracket: false, maximum: 3) != nil)
    let mes = Instrument.catalog[0]
    ticket = PaperTicket(mes)
    #expect(ticket.expiry?.count == 6)
    ticket.price = 6000
    ticket.stop = 5999
    ticket.target = 6020
    #expect(ticket.problem(for: mes, bracket: true, maximum: nil) == nil)
    ticket.side = "SELL"
    #expect(ticket.problem(for: mes, bracket: true, maximum: nil) != nil)
    ticket.stop = 6000.1
    ticket.target = 5999
    #expect(ticket.problem(for: mes, bracket: true, maximum: nil) != nil)
    ticket.stop = 6001
    #expect(ticket.problem(for: mes, bracket: true, maximum: nil) == nil)
    ticket.quantity = 0
    #expect(ticket.problem(for: mes, bracket: true, maximum: nil) != nil)
    #expect(sample.displayedRealized == 1 && sample.displayedUnrealized == 11)
}

@Test func paperProtectionTickets() {
    var t = PaperTicket(equity, close: sample)
    t.type = "EXIT"
    t.price = 102
    func valid(_ t: PaperTicket) -> Bool { t.problem(for: equity, bracket: false, maximum: 3) == nil }
    #expect(!valid(t))
    t.target = 106
    #expect(valid(t))
    t.stop = 101
    #expect(valid(t))
    t.target = 0
    #expect(valid(t))
    t.stop = 103
    #expect(!valid(t))
    t.side = "BUY"
    #expect(valid(t))
    t.target = 100.005
    #expect(!valid(t))
    t.target = 99
    #expect(valid(t))
    t.quantity = 2
    #expect(!valid(t))
}

@MainActor private func connectFixture(_ paper: PaperSession) -> @MainActor (BrokerEvent) -> Void {
    var deliver: (@MainActor (BrokerEvent) -> Void)!
    paper.connect(port: 4002, primary: 7496) { broker, port, sink in
        #expect(broker.role == .paper && port == 4002)
        deliver = sink
    }
    deliver(BrokerEvent(kind: "ready"))
    deliver(BrokerEvent(kind: "accounts", accounts: ["1 · ••••1234"]))
    let order = BrokerOrder(contract: contract, side: "SELL", type: "LMT", status: "Submitted", tif: "DAY",
                            quantity: 3, filled: 0, limit: 105, stop: nil, paperID: 5, editable: true)
    let now = Int(Date.now.timeIntervalSince1970)
    let snapshot = PortfolioSnapshot(currency: "USD", holdings: ["9": sample], working: [order],
                                     balancesAt: now, workingAt: now, completedAt: now, tradesAt: now)
    deliver(BrokerEvent(id: paper.portfolio.requestID, kind: "portfolio", portfolio: snapshot))
    return deliver
}

@Test @MainActor func paperSeparateRolesAndConfirmation() throws {
    let primary = Broker()
    #expect(throws: CancellationError.self) { try primary.paper(PaperRequest(paper: "confirm")) }
    var sent: [PaperRequest] = []
    let paper = PaperSession { broker, request in
        #expect(broker !== primary && broker.role == .paper)
        sent.append(request)
    }
    for p in [7496, 4001, 12345, 0, 65536] {
        paper.connect(port: p, primary: 12345) { _, _, _ in Issue.record("Should refuse live, duplicate and invalid ports") }
        #expect(paper.port == nil)
    }
    let receive = connectFixture(paper)
    var ticket = PaperTicket(equity)
    ticket.price = 100
    paper.preview(ticket)
    #expect(sent.isEmpty && !paper.armed && paper.ready)
    #expect(paper.portfolio.overlay(for: equity).holdings.first?.paper == true)
    paper.unlock("DU1234")
    #expect(sent.last?.paper == "unlock" && !paper.armed)
    receive(BrokerEvent(kind: "armed"))
    paper.preview(ticket)
    let id = try #require(sent.last?.id)
    receive(BrokerEvent(id: id + 1, kind: "review", token: "wrong", listing: contract))
    #expect(paper.review == nil)
    receive(BrokerEvent(id: id, kind: "review", token: "token", listing: contract))
    #expect(paper.review == contract)
    paper.confirm(ticket, now: Date.now.addingTimeInterval(60))
    var changed = ticket
    changed.price += 1
    paper.confirm(changed)
    #expect(sent.last?.paper == "preview")
    paper.confirm(ticket)
    paper.confirm(ticket)
    #expect(sent.count == 3 && sent.last?.token == "token" && sent.last?.ticket == nil)
    paper.preview(ticket)
    receive(BrokerEvent(kind: "disconnect"))
    paper.confirm(ticket)
    #expect(!paper.armed && !paper.connected && paper.portfolio.snapshot == nil && sent.count == 4)
    _ = connectFixture(paper)
    receive(BrokerEvent(kind: "armed"))
    #expect(!paper.armed && paper.ready)
    paper.disconnect()
}

@Test @MainActor func paperDualSessionAndPreviews() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var live: (@MainActor (BrokerEvent) -> Void)!
    let model = StudioModel(defaults: defaults) { broker, port, sink in
        #expect(broker.role == .readOnly && port == 7496)
        live = sink
    }
    defer { model.stop() }
    model.connect(host: .tws, port: 7496)
    live(BrokerEvent(kind: "ready"))
    model.portfolio.toggle()
    live(BrokerEvent(kind: "accounts", accounts: ["1 · ••••0000"]))
    live(BrokerEvent(id: model.portfolio.requestID, kind: "portfolio", portfolio: PortfolioSnapshot(holdings: ["9": sample])))
    let paper = model.paper
    paper.selected = true
    let portfolio = paper.portfolio
    func render<V: View>(_ root: V, _ name: String, panel: Bool = false) throws {
        guard let path = ProcessInfo.processInfo.environment["IRIS_UI_DIR"] else { return }
        let host = NSHostingView(rootView: root.background(Color(nsColor: .windowBackgroundColor)))
        host.frame.size = panel ? CGSize(width: 825, height: 218) : host.fittingSize
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }
    let view = PortfolioPanel(model: model, portfolio: portfolio, maxHeight: 230, accent: .indigo, connect: {})
    try render(view, "paper-connect", panel: true)
    let receive = connectFixture(paper)
    let selected = model.accountOverlay(for: equity)
    #expect(selected.holdings.count == 1 && selected.holdings.first?.paper == true)
    portfolio.showPositions = false
    #expect(model.accountOverlay(for: equity).holdings.isEmpty)
    model.portfolioMode = .readOnly
    #expect(model.accountOverlay(for: equity).holdings == [sample])
    #expect(model.accountOverlay(for: equity).orders.isEmpty)
    model.portfolioMode = .brokerPaper
    portfolio.showPositions = true
    receive(BrokerEvent(kind: "armed"))
    for tab in [PortfolioStore.Tab.positions, .orders] {
        portfolio.tab = tab
        try render(view, "paper-" + tab.rawValue, panel: true)
    }
    try render(PaperOrderSheet(model: model, draft: PaperDraft(instrument: equity)), "paper-new")
    try render(PaperOrderSheet(model: model, draft: PaperDraft(instrument: equity, close: sample, protect: true)), "paper-exits")
    model.connect(host: .gateway, port: 4002)
    #expect(model.port == 7496)
    live(BrokerEvent(kind: "disconnect"))
    #expect(model.portfolio.snapshot == nil && paper.connected && paper.portfolio.snapshot != nil)
    #expect(!defaults.dictionaryRepresentation().keys.contains("paperAccount"))
    model.stop()
    #expect(paper.port == nil && !paper.armed && !paper.connected)
}

private func exitOrder(_ type: String, _ price: Double, id: Int, filled: Double = 0, link: String? = "oca") -> BrokerOrder {
    BrokerOrder(contract: contract, side: "SELL", type: type, status: "Submitted", tif: "DAY",
                quantity: 3, filled: filled, limit: type == "LMT" ? price : nil, stop: type == "STP" ? price : nil,
                paperID: id, exitLink: link)
}

@Test @MainActor func paperChartExitEligibility() throws {
    let paper = PaperSession { _, _ in }
    let receive = connectFixture(paper)
    defer { paper.disconnect() }
    let stamp = Int(Date.now.timeIntervalSince1970)
    func snapshot(_ orders: [BrokerOrder]) {
        let data = PortfolioSnapshot(holdings: ["9": sample], working: orders, balancesAt: stamp, workingAt: stamp)
        receive(BrokerEvent(id: paper.portfolio.requestID, kind: "portfolio", portfolio: data))
    }
    var position: PaperChartPosition? { paper.chartPosition(for: equity, at: .now) }
    paper.selected = true
    snapshot([])
    #expect(position == nil)
    receive(BrokerEvent(kind: "armed"))
    #expect(position?.quantity == 3)
    #expect(paper.chartPosition(for: equity, at: .now.addingTimeInterval(46)) == nil)
    #expect(paper.chartPosition(for: Instrument.catalog[0], at: .now) == nil)
    let target = exitOrder("LMT", 105, id: 8)
    for conflict in [exitOrder("STP", 95, id: 9, link: nil), exitOrder("STP", 95, id: 9, filled: 1),
                     exitOrder("LMT", 104, id: 9), exitOrder("STP", 95, id: 9, link: "bracket")] {
        snapshot([target, conflict])
        #expect(position == nil)
    }
    snapshot([target])
    #expect(position?.targetID == 8 && position?.stopID == nil)
    snapshot([exitOrder("LMT", 105, id: 8, link: "bracket"), exitOrder("STP", 95, id: 9, link: "bracket")])
    #expect(position?.bracket == true)
    paper.portfolio.showOrders = false
    #expect(position == nil)
    paper.portfolio.showOrders = true
    paper.selected = false
    #expect(position == nil)
    paper.selected = true
    paper.lock()
    #expect(position == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func paperChartExitReview() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var sent: [PaperRequest] = []
    let paper = PaperSession { broker, request in
        #expect(broker.role == .paper)
        sent.append(request)
    }
    let model = StudioModel(defaults: defaults, paper: paper)
    let store = model.store
    store.select(equity, .five)
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"))
    let now = Int(Date.now.timeIntervalSince1970)
    let bars = (0..<90).map { i in
        let p = 101 + sin(Double(i) / 8) * 7
        return Candle(time: 1_798_550_400 + i * 300, open: p, high: p + 1, low: p - 1, close: p + 0.5, volume: 200)
    }
    store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: bars))
    store.receive(BrokerEvent(id: store.requestID, kind: "type", value: 1))
    store.receive(BrokerEvent(id: store.requestID, kind: "tradeTime", value: Double(now)))
    store.receive(BrokerEvent(id: store.requestID, kind: "last", value: 102))
    try #require(store.practiceQuote(at: .now)?.price == 102)
    let receive = connectFixture(paper)
    paper.selected = true
    receive(BrokerEvent(kind: "armed"))
    func snapshot(_ rows: [BrokerOrder]) {
        let data = PortfolioSnapshot(holdings: ["9": sample], working: rows, balancesAt: now, workingAt: now)
        receive(BrokerEvent(id: paper.portfolio.requestID, kind: "portfolio", portfolio: data))
    }
    // Same symbol and contract on the primary connection. Only the paper row may receive controls.
    model.portfolio.start()
    model.portfolio.receive(BrokerEvent(kind: "accounts", accounts: ["primary"]))
    let live = PortfolioSnapshot(holdings: ["9": sample], working: [exitOrder("STP", 94, id: 77)])
    model.portfolio.receive(BrokerEvent(id: model.portfolio.requestID, kind: "portfolio", portfolio: live))
    snapshot([])
    let host = NSHostingController(rootView: Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}))
    let window = NSWindow(contentViewController: host)
    window.setContentSize(NSSize(width: 1050, height: 720))
    window.isReleasedWhenClosed = false
    window.orderFront(nil)
    defer {
        window.close()
        model.stop()
        NSCursor.arrow.set()
    }
    let chart = model.current.selected.plot
    func render(_ view: NSView, _ name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let path = try #require(ProcessInfo.processInfo.environment["IRIS_UI_DIR"])
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appending(path: name + ".png"))
    }
    func drag(_ kind: ChartExit, to price: Double, line: Bool = false) throws {
        let h = try #require(chart.orderHandles.first { if case .exit(_, kind) = $0.level { return true }; return false })
        let rect = line ? h.line : h.badge
        try #require(!rect.isNull)
        let scale = try #require(chart.drawing.scale)
        let point = CGPoint(x: scale.area.midX, y: scale.point(DrawingAnchor(time: now, price: price)).y)
        func event(_ type: NSEvent.EventType, _ at: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: chart.convert(at, to: nil), modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 1, clickCount: 1, pressure: 1))
        }
        chart.mouseDown(with: try event(.leftMouseDown, CGPoint(x: rect.midX, y: rect.midY)))
        chart.mouseDragged(with: try event(.leftMouseDragged, point))
        #expect(paper.draft == nil)
        chart.mouseUp(with: try event(.leftMouseUp, point))
    }
    try await Task.sleep(for: .milliseconds(300))
    try render(chart, "paper-chart-add")
    #expect(chart.account.holdings.count == 1 && chart.account.holdings.first?.paper == true && chart.orderHandles.count == 2)
    try drag(.target, to: 106)
    try await Task.sleep(for: .milliseconds(400))
    let add = try #require(sent.last)
    #expect(sent.count == 1 && add.paper == "preview" && add.ticket?.closeID == 9 && add.ticket?.target == 106)
    receive(BrokerEvent(id: add.id, kind: "review", token: "new", listing: contract))
    try await Task.sleep(for: .milliseconds(200))
    let sheet = try #require(window.attachedSheet)
    try render(try #require(sheet.contentView), "paper-chart-new")
    #expect(sent.count == 1 && paper.review == contract && model.practice.accounts.isEmpty)
    paper.draft = nil
    try await Task.sleep(for: .milliseconds(450))
    #expect(sent.last?.paper == "discard" && paper.review == nil)
    #expect(window.attachedSheet == nil)
    snapshot([exitOrder("STP", 96, id: 6), exitOrder("LMT", 106, id: 7)])
    try await Task.sleep(for: .milliseconds(200))
    try render(chart, "paper-chart-active")
    #expect(chart.orderHandles.count == 2)
    try drag(.stop, to: 98, line: true)
    try await Task.sleep(for: .milliseconds(350))
    let modify = try #require(sent.last)
    let ticket = try #require(modify.ticket)
    #expect(modify.paper == "preview" && ticket.stopID == 6 && ticket.targetID == 7)
    #expect(ticket.oldStop == 96 && ticket.stop == 98 && ticket.target == 106)
    receive(BrokerEvent(id: modify.id, kind: "review", token: "modify", listing: contract))
    try await Task.sleep(for: .milliseconds(200))
    let review = try #require(window.attachedSheet)
    let content = try #require(review.contentView)
    try render(content, "paper-chart-modify")
    #expect(!sent.contains { $0.paper == "confirm" })
    // Click the confirmation button in the isolated SwiftUI test window.
    let button = CGPoint(x: content.bounds.maxX - 68, y: 33)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let click = try #require(NSEvent.mouseEvent(with: type, location: button, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: review.windowNumber, context: nil,
                                                    eventNumber: 1, clickCount: 1, pressure: 1))
        review.sendEvent(click)
    }
    try await Task.sleep(for: .milliseconds(350))
    #expect(sent.last?.paper == "confirm" && window.attachedSheet == nil)
    paper.confirm(ticket)
    #expect(sent.filter { $0.paper == "confirm" }.count == 1 && sent.last?.token == "modify")
    #expect(model.portfolio.snapshot?.working == live.working && model.practice.accounts.isEmpty)
    paper.draft = nil
    try await Task.sleep(for: .milliseconds(400))
    // A quote can cross a proposed exit while its confirmation sheet is open.
    let position = try #require(paper.chartPosition(for: equity, at: .now))
    let change = PaperChartChange(position: position, store: store, windowID: nil, exit: .stop, price: 98)
    paper.draft = PaperDraft(instrument: equity, protect: true, chart: change)
    paper.preview(ticket)
    let request = try #require(sent.last)
    receive(BrokerEvent(id: request.id, kind: "review", token: "expired-price", listing: contract))
    store.receive(BrokerEvent(id: store.requestID, kind: "last", value: 97))
    paper.confirm(ticket)
    #expect(sent.last?.paper == "discard" && sent.filter { $0.paper == "confirm" }.count == 1)
    paper.draft = nil
}
