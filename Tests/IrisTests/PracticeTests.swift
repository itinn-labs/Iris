import SwiftUI
import Testing
@testable import Iris

private let mes = Instrument.catalog[0], qqq = Instrument.catalog[1]
private let start = Int(ISO8601DateFormatter().date(from: "2026-03-01T23:00:00Z")!.timeIntervalSince1970)
private func quote(_ price: Double, _ time: Int = start, _ symbol: Instrument = mes, _ source: PracticeSource = .live) -> PracticeQuote {
    .init(source: source, instrument: symbol, expiry: symbol.isFuture ? MESRoll(at: time).expiry : nil, price: price, time: time)
}
private func account(_ name: String = "Swing", _ source: PracticeSource = .live) -> PracticeAccount {
    .init(name: name, source: source, currency: "USD", startingBalance: 10000, shareFee: 0.01, contractFee: 2.5)
}
private func plan(_ config: StrategyConfiguration, time: Int) -> ForwardPlan {
    ForwardPlan(name: "Example", symbol: "MES", expiry: MESRoll(at: time).expiry, interval: .five,
                hours: .extended, strategy: config, quantity: 1, started: time)
}

@Test @MainActor func updateRestartActivityAcrossAccounts() throws {
    let desk = IrisPaper(url: nil)
    #expect(!AppUpdates.hasActivity(desk))
    var open = account("Open")
    try open.fill(quote(100), size: 1, at: start, reason: "Manual")
    #expect(desk.create(open))
    #expect(desk.create(account("Selected")))
    #expect(AppUpdates.hasActivity(desk))
}

@Test @MainActor func practiceRestingLimitsSurviveRestartAndRespectStops() throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let a = account()
    let desk = IrisPaper(url: url)
    #expect(desk.create(a))
    #expect(throws: PracticeAccount.Failure.limit) {
        try desk.manual(account: a.id, quote: quote(100), size: 2, expected: nil, limit: 99.1, at: start)
    }
    try desk.manual(account: a.id, quote: quote(100), size: 2, expected: nil, stop: 95, target: 110, limit: 99, at: start)
    #expect(!desk.start(plan(.adaptive, time: start), account: a.id, quote: quote(100), at: start))
    let restored = IrisPaper(url: url)
    #expect(restored.selected?.limits?["MES"]?.price == 99)
    for q in [quote(98, start - 1), quote(98, start, mes, .demo), quote(99.25, start + 1), quote(97)] {
        restored.observe(q, now: start + 2, account: a.id)
    }
    #expect(restored.selected?.fills.isEmpty == true)
    for _ in 0..<2 { restored.observe(quote(98, start + 3), now: start + 3, account: a.id) }
    let p = try #require(restored.selected?.positions["MES"])
    #expect(p.average == 98 && p.stop == 95 && restored.selected?.fills.count == 1)
    try restored.manual(account: a.id, quote: quote(98, start + 3), size: -1, expected: p, limit: 105, at: start + 3)
    restored.observe(quote(94, start + 4), now: start + 4, account: a.id)
    restored.observe(quote(110, start + 5), now: start + 5, account: a.id)
    let saved = try #require(IrisPaper(url: url).selected)
    #expect(saved.positions.isEmpty && saved.limits?.isEmpty == true && saved.fills.count == 2)
    #expect(saved.fills.last?.closed == p && saved.fills.last?.net == -50)
}

@Test @MainActor func practiceRepriceKeepsOrderAndRejectsLateEdits() throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let desk = IrisPaper(url: url), a = account()
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: quote(100), size: 2, expected: nil, stop: 95, target: 105, limit: 97, at: start)
    let first = try #require(desk.selected?.limits?["MES"])
    for bad in [98.1, 100, 101, 95] {
        #expect(throws: PracticeAccount.Failure.self) { try desk.moveLimit(first, account: a.id, price: bad, at: start) }
    }
    #expect(throws: PracticeAccount.Failure.quote) { try desk.moveLimit(first, account: a.id, price: 99, at: start + 91) }
    #expect(desk.create(account("Another")))
    #expect(throws: PracticeAccount.Failure.changed) { try desk.moveLimit(first, account: a.id, price: 99, at: start + 1) }
    desk.select(a.id)
    #expect(desk.selected?.limits?["MES"] == first)
    try desk.moveLimit(first, account: a.id, price: 99, at: start + 3)
    desk.cancel(first, account: a.id)
    #expect(throws: PracticeAccount.Failure.changed) { try desk.moveLimit(first, account: a.id, price: 98, at: start + 4) }
    let restored = IrisPaper(url: url)
    let moved = try #require(restored.selected?.limits?["MES"])
    #expect(moved.id == first.id && moved.price == 99 && moved.size == 2 && moved.placed == start + 3)
    #expect(moved.stop == 95 && moved.target == 105)
    restored.observe(quote(98, start + 2), now: start + 4, account: a.id)
    #expect(restored.selected?.fills.isEmpty == true)
    restored.observe(quote(98, start + 5), now: start + 5, account: a.id)
    #expect(throws: PracticeAccount.Failure.changed) { try restored.moveLimit(moved, account: a.id, price: 97, at: start + 6) }
    #expect(restored.selected?.fills.count == 1 && restored.selected?.limits?.isEmpty == true)
    #expect(restored.selected?.positions["MES"]?.stop == 95 && restored.selected?.positions["MES"]?.target == 105)
}

@Test @MainActor func practicePendingExitsFollowEntryThroughRestartAndFill() throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let desk = IrisPaper(url: url), a = account()
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: quote(101), size: 2, expected: nil, limit: 99, at: start)
    let original = try #require(desk.selected?.limits?["MES"])
    for (stop, target) in [(99.0, 100.0), (98, 99), (98.1, 100), (100, 98)] {
        #expect(throws: PracticeAccount.Failure.bracket) {
            try desk.updateLimitExits(original, account: a.id, stop: stop, target: target, at: start)
        }
    }
    #expect(throws: PracticeAccount.Failure.quote) {
        try desk.updateLimitExits(original, account: a.id, stop: 98, target: 100, at: start + 91)
    }
    try desk.updateLimitExits(original, account: a.id, stop: nil, target: 100, at: start + 1)
    let withTarget = try #require(desk.selected?.limits?["MES"])
    #expect(throws: PracticeAccount.Failure.changed) {
        try desk.updateLimitExits(original, account: a.id, stop: 97, target: nil, at: start + 1)
    }
    try desk.updateLimitExits(withTarget, account: a.id, stop: 98, target: 100, at: start + 2)
    let restored = IrisPaper(url: url)
    let saved = try #require(restored.selected?.limits?["MES"])
    #expect(saved.id == original.id && saved.price == 99 && saved.size == 2 && saved.stop == 98 && saved.target == 100)
    restored.observe(quote(98.75, start + 1), now: start + 3, account: a.id)
    #expect(restored.selected?.fills.isEmpty == true)
    restored.observe(quote(98.75, start + 3), now: start + 3, account: a.id)
    let position = try #require(restored.selected?.positions["MES"])
    #expect(position.stop == 98 && position.target == 100 && position.average == 98.75)
    #expect(throws: PracticeAccount.Failure.changed) {
        try restored.updateLimitExits(saved, account: a.id, stop: 97, target: nil, at: start + 3)
    }
    restored.observe(quote(100, start + 4), now: start + 4, account: a.id)
    #expect(restored.selected?.fills.last?.reason == "Target" && restored.selected?.positions.isEmpty == true)
}

@Test @MainActor func practiceSellLimitsCancelAndRejectInvalidGaps() throws {
    let desk = IrisPaper(url: nil)
    let a = account()
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: quote(100), size: -1, expected: nil, limit: 102, at: start)
    let order = try #require(desk.selected?.limits?["MES"])
    desk.cancel(order, account: a.id)
    desk.observe(quote(103), now: start, account: a.id)
    #expect(desk.selected?.fills.isEmpty == true)
    try desk.manual(account: a.id, quote: quote(100), size: -1, expected: nil, stop: 104, limit: 102, at: start)
    desk.cancel(order, account: a.id)
    desk.observe(quote(105), now: start, account: a.id)
    let rejected = try #require(desk.selected?.limits?["MES"])
    #expect(rejected.rejection != nil && desk.selected?.fills.isEmpty == true)
    desk.cancel(rejected, account: a.id)
    try desk.manual(account: a.id, quote: quote(100), size: -1, expected: nil, limit: 102, at: start)
    desk.observe(quote(103), now: start, account: a.id)
    let p = try #require(desk.selected?.positions["MES"])
    #expect(p.size == -1 && p.average == 103)
    try desk.manual(account: a.id, quote: quote(102), size: 1, expected: p, limit: 103, at: start)
    #expect(desk.selected?.fills.last?.price == 102 && desk.selected?.positions.isEmpty == true)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func practiceFreshTradeBetweenDisplayTicks() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let model = StudioModel(defaults: defaults)
    defer { model.stop(); defaults.removePersistentDomain(forName: suite) }
    let store = model.store
    store.select(qqq, .five)
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"))
    let desk = model.practice, a = account()
    #expect(desk.create(a))
    desk.visible = true
    model.settings.oneClickPaper = true
    desk.quickUnlocked = true
    func tick(_ price: Double) throws {
        let t = Int(Date.now.timeIntervalSince1970)
        store.receive(BrokerEvent(id: store.requestID, kind: "type", value: 1))
        store.receive(BrokerEvent(id: store.requestID, kind: "last", value: price))
        store.receive(BrokerEvent(id: store.requestID, kind: "tradeTime", value: Double(t)))
        let mark = try #require(store.practiceQuote(at: .now))
        if desk.selected?.positions.isEmpty == true {
            try desk.manual(account: a.id, quote: mark, size: 1, expected: nil, at: t)
        } else {
            desk.observe(mark, now: t, account: a.id)
        }
    }
    try tick(100)
    let selected = try #require(desk.selected)
    let host = NSHostingView(rootView: VStack {
        QuickPaperTrade(model: model, account: selected, instrument: qqq)
        PracticePanel(model: model, sheet: .constant(nil))
    })
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 245),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = host
    window.orderFront(nil)
    func snapshot() throws -> Data {
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }
    // Deliver a new timestamp for the same price between the one- and two-second UI refreshes.
    try await Task.sleep(for: .milliseconds(200))
    let baseline = try snapshot()
    let boundary = Date.now.timeIntervalSince1970.rounded(.down) + 1
    try await Task.sleep(for: .seconds(boundary - Date.now.timeIntervalSince1970 + 0.02))
    try tick(100)
    try await Task.sleep(for: .milliseconds(80))
    let updated = try snapshot()
    let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
    try baseline.write(to: out.appendingPathComponent("paper-time-before.png"))
    try updated.write(to: out.appendingPathComponent("paper-time-after.png"))
    #expect(baseline == updated, "A fresh trade at the same price should not blank marks or disable quick trading.")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func practiceLimitChartInteractions() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let model = StudioModel(defaults: defaults)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 735),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close(); model.stop(); defaults.removePersistentDomain(forName: suite) }
    let desk = model.practice
    #expect(desk.create(account("Chart practice", .demo)))
    let host = NSHostingView(rootView: Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}))
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    let plot = model.current.selected.plot
    let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
    func render(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
    }
    func controls<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { controls(type, in: $0) }
    }
    func mouse(_ type: NSEvent.EventType, _ view: NSView, _ point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    try await render("chart-read-only")
    let point = CGPoint(x: 300, y: 190)
    let menuEvent = try mouse(.rightMouseDown, plot, point)
    let initial = try #require(plot.menu(for: menuEvent))
    #expect(!initial.items.contains { $0.title.contains("Limit") })
    model.portfolioMode = .irisPaper
    try await render("chart-quick")
    let scale = try #require(plot.drawing.scale)
    let price = scale.anchor(point, snap: false).price
    let menu = try #require(plot.menu(for: try mouse(.rightMouseDown, plot, point)))
    let index = try #require(menu.items.firstIndex { $0.title.contains("Sell Limit") })
    menu.performActionForItem(at: index)
    try await render("chart-ticket")
    #expect(model.practiceOrder?.limit == price && model.practiceOrder?.buy == false)
    #expect(!desk.quickUnlocked && desk.selected?.fills.isEmpty == true)
    func pickPrice(_ field: NSTextField, at target: CGPoint) async throws {
        let plot = model.current.selected.plot
        field.selectText(nil)
        try await Task.sleep(for: .milliseconds(100))
        try #require(plot.limitField != nil)
        let expected = try #require(plot.drawing.scale).anchor(target, snap: false).price
        try #require(host.hitTest(plot.convert(target, to: host.superview)) === plot)
        plot.mouseDown(with: try mouse(.leftMouseDown, plot, target))
        plot.mouseUp(with: try mouse(.leftMouseUp, plot, target))
        try await Task.sleep(for: .milliseconds(100))
        #expect(field.stringValue == String(format: "%.2f", expected))
        #expect(plot.limitField == nil)
        #expect(desk.selected?.fills.isEmpty == true && desk.selected?.limits?.isEmpty != false)
    }
    let field = try #require(controls(NSTextField.self, in: host).first { $0.stringValue == String(format: "%.2f", price) })
    try await pickPrice(field, at: CGPoint(x: 200, y: 80))
    try await render("chart-picked")
    try await pickPrice(field, at: CGPoint(x: 120, y: 150))
    window.setContentSize(NSSize(width: 825, height: 490))
    window.appearance = NSAppearance(named: .aqua)
    try await render("chart-small")
    // Place a resting sell via the pinned button, even with the ticket at its smallest height.
    let top = try #require(plot.drawing.scale).area.minY + 2
    try await pickPrice(field, at: CGPoint(x: 120, y: top))
    let picked = try #require(Double(field.stringValue))
    try #require(picked > (model.store.price ?? .infinity))
    let button = CGPoint(x: host.bounds.maxX - 70, y: host.isFlipped ? host.bounds.maxY - 65 : 65)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        window.sendEvent(try mouse(type, host, button))
        try await Task.sleep(for: .milliseconds(50))
    }
    let account = try #require(desk.selected)
    let order = try #require(account.limits?["MES"])
    #expect(order.price == picked && order.size == -1 && account.fills.isEmpty)
    #expect(model.practiceOrder == nil && model.limitAction(for: model.current.selected) == nil)
    try await render("chart-pending-sell")
    let badge = try #require(plot.orderHandles.first).badge
    let cancelMenu = try #require(plot.menu(for: try mouse(.rightMouseDown, plot, CGPoint(x: badge.midX, y: badge.midY))))
    #expect(cancelMenu.items.contains { $0.title.hasPrefix("Add Alert") })
    cancelMenu.performActionForItem(at: try #require(cancelMenu.items.firstIndex { $0.title.hasPrefix("Cancel Iris Paper") }))
    #expect(desk.selected?.limits?.isEmpty == true)
    window.setContentSize(NSSize(width: 1160, height: 735))
    try await Task.sleep(for: .milliseconds(150))
    let picker = try #require(controls(NSSegmentedControl.self, in: host).first { $0.segmentCount == 2 && $0.label(forSegment: 1) == "Limit" })
    picker.selectedSegment = 1
    picker.sendAction(picker.action, to: picker.target)
    try await render("chart-quick-limit")
    let quick = try #require(controls(NSTextField.self, in: host).first { $0.isEditable && $0.stringValue.isEmpty })
    try await pickPrice(quick, at: CGPoint(x: plot.bounds.maxX - 20, y: 120))
    try await render("chart-quick-picked")
    let before = quick.stringValue
    quick.selectText(nil)
    try await Task.sleep(for: .milliseconds(100))
    let oldOffset = plot.port.offset
    let end = CGPoint(x: point.x + 45, y: point.y)
    plot.mouseDown(with: try mouse(.leftMouseDown, plot, point))
    plot.mouseDragged(with: try mouse(.leftMouseDragged, plot, end))
    plot.mouseUp(with: try mouse(.leftMouseUp, plot, end))
    #expect(quick.stringValue == before && plot.port.offset != oldOffset)
    let axis = CGPoint(x: plot.bounds.maxX - 20, y: 120)
    let axisMenu = try #require(plot.menu(for: try mouse(.rightMouseDown, plot, axis)))
    axisMenu.performActionForItem(at: try #require(axisMenu.items.firstIndex { $0.title.contains("Buy Limit") }))
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.practiceOrder?.buy == true && plot.limitField == nil)
    model.store.select(qqq, .five)
    try await Task.sleep(for: .milliseconds(150))
    #expect(model.practiceOrder == nil && desk.selected?.fills.isEmpty == true)
    menu.performActionForItem(at: index)
    #expect(model.practiceOrder == nil)

    model.createOverview("Practice overview", instruments: [mes, qqq])
    try await render("chart-overview")
    let other = model.current.panes[1].plot
    let tileMenu = try #require(other.menu(for: try mouse(.rightMouseDown, other, CGPoint(x: 70, y: 80))))
    tileMenu.performActionForItem(at: try #require(tileMenu.items.firstIndex { $0.title.contains("Buy Limit") }))
    try await render("chart-overview-ticket")
    #expect(model.practiceOrder?.instrument.id == qqq.id && model.current.selected.plot === other)
    let stock = try #require(model.practiceOrder?.limit)
    let stockField = try #require(controls(NSTextField.self, in: host).first { $0.stringValue == String(format: "%.2f", stock) })
    try await pickPrice(stockField, at: CGPoint(x: 90, y: 55))
    model.portfolioMode = .readOnly
    try await Task.sleep(for: .milliseconds(150))
    #expect(model.practiceOrder == nil && other.limitField == nil)

    model.portfolioMode = .irisPaper
    let now = Date.now
    let mark = try #require(model.store.practiceQuote(at: now))
    let buy = (mark.price - 1).rounded()
    try desk.manual(account: account.id, quote: mark, size: 2, expected: nil, limit: buy, at: Int(now.timeIntervalSince1970))
    try await render("chart-overview-pending")
    let handle = try #require(other.orderHandles.first)
    let anchor = CGPoint(x: (handle.badge.maxX + handle.line.maxX) / 2, y: handle.line.midY)
    try #require(handle.line.contains(anchor) && !handle.badge.contains(anchor))
    let target = CGPoint(x: anchor.x, y: anchor.y + 35)
    other.mouseDown(with: try mouse(.leftMouseDown, other, anchor))
    other.mouseDragged(with: try mouse(.leftMouseDragged, other, target))
    let adjusted = try #require(other.orderDrag?.price)
    other.mouseUp(with: try mouse(.leftMouseUp, other, target))
    #expect(adjusted < buy && desk.selected?.limits?[qqq.id]?.price == adjusted)
    try await render("chart-overview-moved")
    for (exit, cents) in [(ChartExit.target, 50.0), (.stop, -50.0)] {
        let chip = try #require(other.orderHandles.first {
            if case .exit(.pending, exit) = $0.level { return true }
            return false
        }).badge
        let scale = try #require(other.drawing.scale)
        let price = ((adjusted * 100).rounded() + cents) / 100
        let y = scale.point(DrawingAnchor(time: mark.time, price: price)).y
        let start = CGPoint(x: chip.midX, y: chip.midY)
        let end = CGPoint(x: scale.area.midX, y: y)
        other.mouseDown(with: try mouse(.leftMouseDown, other, start))
        other.mouseDragged(with: try mouse(.leftMouseDragged, other, end))
        other.mouseUp(with: try mouse(.leftMouseUp, other, end))
        try await render("chart-overview-" + exit.rawValue)
        let order = try #require(desk.selected?.limits?[qqq.id])
        #expect((exit == .target ? order.target : order.stop) == price)
    }
    let cancel = try #require(other.orderHandles.first).cancelRect
    let click = CGPoint(x: cancel.midX, y: cancel.midY)
    other.mouseDown(with: try mouse(.leftMouseDown, other, click))
    other.mouseUp(with: try mouse(.leftMouseUp, other, click))
    #expect(desk.selected?.limits?.isEmpty == true && desk.selected?.fills.isEmpty == true)
}

@Test @MainActor func practiceQuickControlsRequireOptInAndCurrentContext() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let model = StudioModel(defaults: defaults)
    defer { model.stop(); defaults.removePersistentDomain(forName: suite) }
    let a = account("Test", .demo)
    model.practice.visible = true
    #expect(model.practice.create(a))
    #expect(!model.settings.oneClickPaper)
    #expect(throws: PracticeAccount.Failure.changed) {
        try model.quickTrade(account: a, instrument: mes, size: 1, limit: nil, now: .now)
    }
    model.settings.oneClickPaper = true
    #expect(AppSettings(defaults: defaults).oneClickPaper)
    #expect(throws: PracticeAccount.Failure.changed) {
        try model.quickTrade(account: a, instrument: mes, size: 1, limit: nil, now: .now)
    }
    model.practice.quickUnlocked = true
    #expect(throws: PracticeAccount.Failure.changed) {
        try model.quickTrade(account: a, instrument: qqq, size: 1, limit: nil, now: .now)
    }
    try model.quickTrade(account: a, instrument: mes, size: 1, limit: nil, now: .now)
    #expect(throws: PracticeAccount.Failure.changed) {
        try model.quickTrade(account: a, instrument: mes, size: 1, limit: nil, now: .now)
    }
    #expect(model.practice.selected?.fills.count == 1 && !model.paper.armed && model.portfolio.snapshot == nil)
}

@Test @MainActor func paperModePersistsButUnlockDoesNot() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let file = URL.temporaryDirectory.appending(path: suite)
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
    let model = StudioModel(defaults: defaults, practiceURL: file)
    defer { model.stop() }
    let a = account("First", .demo)
    var b = account("Second", .demo)
    try b.fill(quote(100, start, qqq, .demo), size: 1, at: start, reason: "Manual")
    try b.fill(quote(102, start + 300, qqq, .demo), size: -1, at: start + 300, reason: "Manual")
    #expect(model.practice.create(a))
    #expect(model.practice.create(b))
    model.portfolioMode = .irisPaper
    model.settings.oneClickPaper = true
    model.practice.quickUnlocked = true
    model.practice.select(a.id)
    #expect(!model.practice.quickUnlocked)
    model.practice.select(b.id)
    model.practice.quickUnlocked = true
    model.portfolio.expanded = false
    #expect(model.accountOverlay(for: qqq).accountTrades.count == 1)
    let original = try Data(contentsOf: file)
    let restored = StudioModel(defaults: defaults, practiceURL: file)
    defer { restored.stop() }
    #expect(restored.portfolioMode == .irisPaper && restored.practice.selected?.id == b.id)
    #expect(!restored.practice.quickUnlocked && restored.settings.oneClickPaper)
    #expect(!restored.paper.armed && !restored.paper.connected)
    #expect(restored.accountOverlay(for: qqq).accountTrades.count == 1)
    restored.practice.quickUnlocked = true
    restored.portfolioMode = .readOnly
    #expect(!restored.practice.quickUnlocked)
    #expect(restored.accountOverlay(for: qqq) == AccountOverlay())
    restored.tradesHidden = true
    #expect(restored.accountOverlay(for: qqq) == AccountOverlay(hidden: true))
    restored.tradesHidden = false
    #expect(restored.accountOverlay(for: qqq) == AccountOverlay())
    defaults.removeObject(forKey: "portfolioMode")
    let legacy = StudioModel(defaults: defaults, practiceURL: file)
    defer { legacy.stop() }
    #expect(legacy.portfolioMode == .irisPaper && !legacy.practice.quickUnlocked)
    restored.practice.showChart = false
    restored.tradesHidden = true
    restored.portfolioMode = .brokerPaper
    let last = StudioModel(defaults: defaults, practiceURL: file)
    defer { last.stop() }
    #expect(last.portfolioMode == .brokerPaper && !last.paper.armed && !last.paper.connected)
    #expect(!last.practice.showChart && last.tradesHidden)
    last.tradesHidden = false
    #expect(last.accountOverlay(for: qqq).accountTrades.isEmpty)
    #expect(try Data(contentsOf: file) == original)
}

@Test @MainActor func practiceLimitsRespectRolloverAndRecheckBalance() throws {
    let desk = IrisPaper(url: nil)
    let a = account()
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: quote(100), size: 2, expected: nil, limit: 99, at: start)
    let rollover = MESRoll(at: start).end
    desk.observe(quote(95, rollover), now: rollover, account: a.id)
    #expect(desk.selected?.positions.isEmpty == true)
    let order = try #require(desk.selected?.limits?["MES"])
    #expect(throws: PracticeAccount.Failure.quote) { try desk.moveLimit(order, account: a.id, price: 94, at: rollover) }
    desk.cancel(order, account: a.id)
    try desk.manual(account: a.id, quote: quote(100, start, qqq), size: 95, expected: nil, limit: 99, at: start)
    let another = try #require(Instrument.find("SPY"))
    try desk.manual(account: a.id, quote: quote(100, start, another), size: 30, expected: nil, at: start)
    let buy = try #require(desk.selected?.limits?[qqq.id])
    #expect(throws: PracticeAccount.Failure.funds) { try desk.moveLimit(buy, account: a.id, price: 98, at: start) }
    #expect(desk.selected?.limits?[qqq.id] == buy)
    desk.observe(quote(98, start + 1, qqq), now: start + 1, account: a.id)
    #expect(desk.selected?.limits?[qqq.id]?.rejection == PracticeAccount.Failure.funds.rawValue)
    #expect(desk.selected?.positions[qqq.id] == nil && desk.selected?.fills.count == 1)
}

@Test @MainActor func practiceLegacyPartialExitsDoNotInventRiskLevels() throws {
    var a = account()
    try a.fill(quote(100, start, qqq), size: -2, at: start, reason: "Manual")
    try a.fill(quote(104, start, qqq), size: -2, at: start, reason: "Manual")
    try a.fill(quote(101, start, qqq), size: 1, at: start, reason: "Manual")
    a.fills[2].closed = nil
    let desk = IrisPaper(url: nil)
    let restored = try JSONDecoder().decode(PracticeAccount.self, from: JSONEncoder().encode(a))
    #expect(desk.create(restored))
    var overlay = AccountOverlay()
    desk.addOverlay(to: &overlay, instrument: qqq, source: .live, limitsOnly: false)
    try #require(overlay.accountTrades.count == 2)
    let exit = overlay.accountTrades[0]
    #expect(exit.entry.price == 102 && exit.exit?.price == 101 && exit.pnl == 0.98)
    #expect(exit.stop == nil && exit.target == nil && !exit.details(zone: .gmt)[2].contains("R:R"))
    #expect(overlay.accountTrades[1].exit == nil && overlay.holdings.first?.quantity == -3)
}

@Test @MainActor func practiceRejectsOlderMarksAndPreEntryStops() throws {
    let desk = IrisPaper(url: nil)
    let a = account()
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: quote(100), size: 2, expected: nil, stop: 95, at: start)
    let position = try #require(desk.selected?.positions["MES"])
    desk.observe(quote(102, start + 5), now: start + 5, account: a.id)
    #expect(throws: PracticeAccount.Failure.quote) {
        try desk.manual(account: a.id, quote: quote(101, start + 2), size: -1, expected: position, at: start + 6)
    }
    #expect(desk.price(position, source: .live, now: start + 6)?.price == 102)
    desk.suspendPrices()
    desk.observe(quote(93, start - 1), now: start + 7, account: a.id)
    #expect(desk.selected?.positions["MES"] == position)
    desk.observe(quote(94, start + 8), now: start + 8, account: a.id)
    #expect(desk.selected?.fills.count == 2 && desk.selected?.fills.last?.price == 94)
}

@Test @MainActor func practiceMarksStaySeparateAcrossPriceSources() throws {
    let desk = IrisPaper(url: nil)
    let live = account(), demo = account("Offline", .demo)
    #expect(desk.create(live))
    try desk.manual(account: live.id, quote: quote(100), size: 2, expected: nil, stop: 95, at: start)
    let position = try #require(desk.selected?.positions["MES"])
    let now = start + 10
    desk.observe(quote(102, now), now: now, account: live.id)
    #expect(desk.create(demo))
    try desk.manual(account: demo.id, quote: quote(200, now, mes, .demo), size: -1, expected: nil, at: now)
    let other = try #require(desk.selected?.positions["MES"])
    #expect(desk.price(position, source: .live, now: now)?.price == 102)
    desk.observe(quote(94, now - 1), now: now, account: live.id)
    #expect(desk.accounts.first?.positions["MES"] == position)
    #expect(desk.price(other, source: .demo, now: now)?.price == 200)
}

@Test func practiceCashAndCostBasis() throws {
    var a = account()
    try a.fill(quote(100), size: 2, at: start, reason: "Test")
    try a.fill(quote(103), size: 1, at: start, reason: "Test")
    #expect(a.positions["MES"]?.average == 101)
    #expect(a.positions["MES"]?.profit(at: 102) == 15)
    #expect(a.balance == 9992.5)
    try a.fill(quote(105), size: -2, at: start, reason: "Test")
    #expect(a.fills.last?.net == 30)
    #expect(a.balance == 10027.5 && a.positions["MES"]?.size == 1)
    try a.fill(quote(99), size: -1, at: start, reason: "Test")
    #expect(a.positions.isEmpty && a.balance == 10015)
    let stats = PracticeStats(a.fills)
    #expect(stats.wins == 1 && stats.exits == 2 && stats.net == 15 && stats.drawdown == 15)
    #expect(stats.curve == [0,30,15] && stats.fees == 15 && stats.gain == 30 && stats.loss == 15)
    try a.fill(quote(100, start, qqq), size: -50, at: start, reason: "Test")
    #expect(a.available == 5014.5)
    try a.fill(quote(97, start, qqq), size: 50, at: start, reason: "Test")
    #expect(a.balance == 10164)
}

@Test func practiceRejectsInvalidFills() throws {
    var a = account()
    #expect(throws: PracticeAccount.Failure.funds) { try a.fill(quote(100, start, qqq), size: 100, at: start, reason: "") }
    #expect(throws: PracticeAccount.Failure.quote) { try a.fill(quote(100), size: 1, at: start + 91, reason: "") }
    #expect(throws: PracticeAccount.Failure.quote) { try a.fill(quote(.nan), size: 1, at: start, reason: "") }
    #expect(throws: PracticeAccount.Failure.size) { try a.fill(quote(100), size: 0, at: start, reason: "") }
    #expect(throws: PracticeAccount.Failure.levels) { try a.fill(quote(100), size: -1, at: start, reason: "", stop: 99) }
    #expect(throws: PracticeAccount.Failure.levels) { try a.fill(quote(100), size: 1, at: start, reason: "", target: 101.1) }
    let german = try #require(Instrument.find("IBIS:VOW3"))
    #expect(throws: PracticeAccount.Failure.currency) { try a.fill(quote(100, start, german), size: 1, at: start, reason: "") }
    #expect(a.fills.isEmpty && a.positions.isEmpty && a.balance == 10000)
    try a.fill(quote(100), size: -2, at: start, reason: "", stop: 110, target: 90)
    #expect(throws: PracticeAccount.Failure.reverse) { try a.fill(quote(99), size: 3, at: start, reason: "") }
    #expect(throws: PracticeAccount.Failure.protected) { try a.fill(quote(99), size: -1, at: start, reason: "") }
    #expect(a.positions["MES"]?.size == -2 && a.fills.count == 1)
}

@Test @MainActor func practiceJournalIsolationAndRestart() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "journal.json")
    let paper = IrisPaper(url: url)
    let a = account(), b = account("Offline", .demo)
    #expect(paper.create(a))
    #expect(!paper.create(account("sWING")))
    try paper.manual(account: a.id, quote: quote(100), size: -2, expected: nil, stop: 110, target: 90, at: start)
    #expect(paper.create(b))
    #expect(throws: PracticeAccount.Failure.changed) {
        try paper.manual(account: a.id, quote: quote(101), size: 1, expected: nil, at: start)
    }
    #expect(throws: PracticeAccount.Failure.changed) {
        try paper.manual(account: b.id, quote: quote(101), size: 1, expected: nil, at: start)
    }
    let run = plan(.adaptive, time: start)
    #expect(paper.start(run, account: b.id, quote: quote(100, start, mes, .demo), at: start))
    let copy = IrisPaper(url: url)
    #expect(copy.selected?.id == b.id && copy.selected?.tests.first?.strategy == .adaptive)
    #expect(copy.runs.isEmpty && copy.selected?.fills.isEmpty == true)
    copy.observe(quote(87, start + 1, mes, .demo), now: start + 1, account: a.id)
    copy.observe(quote(88, start + 2), now: start + 100, account: a.id)
    copy.select(a.id)
    #expect(copy.selected?.positions["MES"]?.target == 90)
    copy.observe(quote(87, start + 2), now: start + 2, account: a.id)
    copy.observe(quote(87, start + 2), now: start + 2, account: a.id)
    let restored = IrisPaper(url: url)
    #expect(restored.selected?.id == a.id && restored.selected?.positions.isEmpty == true)
    #expect(restored.selected?.fills.count == 2 && restored.selected?.fills.last?.net == 120)
    #expect(restored.selected?.fills.last?.reason == "Target")
    let bytes = Data("invalid".utf8)
    try bytes.write(to: url)
    let broken = IrisPaper(url: url)
    #expect(broken.failure != nil && !broken.create(a))
    #expect(try Data(contentsOf: url) == bytes)
}

@Test @MainActor func practiceRejectsInconsistentJournalsWithoutOverwritingThem() throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    var a = account()
    try a.fill(quote(100), size: 2, at: start, reason: "Manual")
    var invalid = a, wrongSymbol = a
    invalid.positions["MES"]?.size = Int.min
    wrongSymbol.positions["QQQ"] = wrongSymbol.positions.removeValue(forKey: "MES")
    for accounts in [[invalid], [wrongSymbol], [a, a]] {
        let rows = try JSONSerialization.jsonObject(with: JSONEncoder().encode(accounts))
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "accounts": rows])
        try data.write(to: url)
        let restored = IrisPaper(url: url)
        #expect(restored.failure != nil && restored.accounts.isEmpty)
        #expect(!restored.create(account("New")))
        #expect(try Data(contentsOf: url) == data)
    }
}

@Test @MainActor func practiceFailedExitSaveKeepsLastCommittedPosition() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "journal.json"), backup = dir.appending(path: "saved.json")
    let paper = IrisPaper(url: url), a = account()
    let wave = WaveStrategy(interval: .five, settings: WaveTrend(hourly: false), schedule: .all)
    let bars = waveBars(from: start), time = bars[63].time
    let run = plan(.init(indicators: StrategyIndicators(wave: wave)), time: time - 1)
    #expect(paper.create(a))
    #expect(paper.start(run, account: a.id, quote: quote(109, run.started), at: run.started))
    paper.baseline(a.id, candle: bars[62].time)
    paper.observe(quote(109, time), now: time, account: a.id, bars: Array(bars[...63]))
    let entered = try #require(paper.selected?.positions["MES"])
    // Make the destination unwritable without relying on process permissions.
    try FileManager.default.moveItem(at: url, to: backup)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    paper.observe(quote(70, time + 1), now: time + 1, account: a.id)
    #expect(paper.failure != nil && paper.runs.isEmpty)
    #expect(paper.selected?.positions["MES"] == entered && paper.selected?.fills.count == 1)

    let restored = IrisPaper(url: backup)
    #expect(restored.runs.isEmpty && restored.selected?.positions["MES"] == entered)
    for _ in 0..<2 { restored.observe(quote(69, time + 2), now: time + 2, account: a.id) }
    let saved = try #require(IrisPaper(url: backup).selected)
    #expect(saved.fills.count == 2 && saved.fills.last?.test == run.id && saved.fills.last?.reason == "Target")
    #expect(saved.positions.isEmpty && saved.balance == 10195)
}

@Test @MainActor func practiceAttachEditAndRemoveExits() throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let desk = IrisPaper(url: url)
    let a = account()
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: quote(100), size: 2, expected: nil, at: start)
    let original = try #require(desk.selected?.positions["MES"])
    let now = start + 5
    func edit(_ p: PracticePosition, _ sl: Double?, _ tp: Double?, _ mark: PracticeQuote) throws {
        try desk.updateExits(account: a.id, position: p, quote: mark, stop: sl, target: tp, at: now)
    }
    let current = quote(104, now)
    for bad in [quote(104, now - 91), quote(104, now, qqq), quote(104, now, mes, .demo)] {
        #expect(throws: PracticeAccount.Failure.quote) { try edit(original, 102, nil, bad) }
    }
    #expect(throws: PracticeAccount.Failure.levels) { try edit(original, 104, 106, current) }
    #expect(throws: PracticeAccount.Failure.levels) { try edit(original, nil, 105.15, current) }
    try edit(original, 102, nil, current)
    let one = try #require(desk.selected?.positions["MES"])
    #expect(one.stop == 102 && one.target == nil)
    #expect(throws: PracticeAccount.Failure.changed) { try edit(original, nil, 111, current) }
    try edit(one, 103, 111, current)
    let both = try #require(desk.selected?.positions["MES"])
    #expect(both.stop == 103 && both.target == 111 && both.id == original.id)
    try edit(both, nil, nil, current)
    #expect(desk.selected?.positions["MES"] == original)
    try edit(original, 101, 112, current)
    let restored = IrisPaper(url: url)
    let protected = try #require(restored.selected?.positions["MES"])
    #expect(protected.target == 112 && protected.stop == 101 && restored.selected?.fills.count == 1)
    try restored.manual(account: a.id, quote: current, size: -1, expected: protected, at: now)
    restored.observe(quote(113, now + 1), now: now + 1, account: a.id)
    restored.observe(quote(90, now + 2), now: now + 2, account: a.id)
    #expect(restored.selected?.fills.count == 3 && restored.selected?.positions.isEmpty == true)
    #expect(restored.selected?.fills.last?.net == 60 && restored.selected?.fills.last?.reason == "Target")
}

@Test @MainActor func practiceEditedExitsIgnoreEarlierTradesAfterRestart() throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let desk = IrisPaper(url: url)
    let a = account()
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: quote(100), size: 2, expected: nil, at: start)
    let before = try #require(desk.selected?.positions["MES"])
    let edit = start + 30
    try desk.updateExits(account: a.id, position: before, quote: quote(104, edit), stop: 102, target: 110, at: edit)

    let restored = IrisPaper(url: url)
    // This quote is fresh by age, but the new stop did not exist when it traded.
    restored.observe(quote(100, edit - 5), now: edit + 1, account: a.id)
    #expect(restored.selected?.fills.count == 1)
    restored.observe(quote(111, edit + 2), now: edit + 2, account: a.id)
    let saved = try #require(IrisPaper(url: url).selected)
    #expect(saved.fills.count == 2 && saved.fills.last?.reason == "Target")
    #expect(saved.balance == 10100)
}

@Test @MainActor func practiceShortExitsUseCurrentPrice() throws {
    let desk = IrisPaper(url: nil)
    let a = account()
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: quote(100), size: -1, expected: nil, at: start)
    let short = try #require(desk.selected?.positions["MES"])
    let current = quote(96, start + 1)
    #expect(throws: PracticeAccount.Failure.levels) {
        try desk.updateExits(account: a.id, position: short, quote: current, stop: 95, target: nil, at: start + 1)
    }
    try desk.updateExits(account: a.id, position: short, quote: current, stop: 98, target: 85, at: start + 1)
    desk.observe(quote(99, start + 2), now: start + 2, account: a.id)
    #expect(desk.selected?.fills.last?.reason == "Stop" && desk.selected?.fills.last?.net == 0)
    #expect(desk.selected?.positions.isEmpty == true)
}

private func waveBars(from time: Int) -> [Candle] {
    (0..<90).map { i in
        let price = 100 + sin(Double(i) / 8) * 10
        return Candle(time: time + i * 300, open: price, high: price + 1, low: price - 1, close: price, volume: 1)
    }
}

@Test @MainActor func practiceStockSignalKeepsSubcentFillAndReconcilesAtClose() throws {
    let open = Int(ISO8601DateFormatter().date(from: "2026-12-23T14:30:00Z")!.timeIntervalSince1970)
    let bars = waveBars(from: open)
    let rules = WaveStrategy(interval: .five, settings: WaveTrend(hourly: false), schedule: .intraday)
    let config = StrategyConfiguration(indicators: StrategyIndicators(wave: rules))
    let time = bars[63].time, close = open + 390 * 60
    let plan = ForwardPlan(name: "Intraday", symbol: qqq.id, expiry: nil, interval: .five, hours: .regular,
                           strategy: config, quantity: 10, started: time - 1)
    let paper = IrisPaper(url: nil)
    let a = account()
    #expect(paper.create(a))
    #expect(paper.start(plan, account: a.id, quote: quote(109, time - 1, qqq), at: time - 1))
    paper.baseline(a.id, candle: bars[62].time)
    paper.observe(quote(109.004, time, qqq), now: time, account: a.id, bars: Array(bars[...63]))
    let p = try #require(paper.selected?.positions[qqq.id])
    #expect(p.size == -10 && p.average == 109.004)
    #expect(p.stop == 110.50 && p.target == 107.50)
    paper.observe(quote(108, close - 1, qqq), now: close + 1, account: a.id)
    #expect(paper.selected?.positions[qqq.id] == p)
    for _ in 0..<2 { paper.observe(quote(108.04, close + 2, qqq), now: close + 2, account: a.id) }
    let result = try #require(paper.selected)
    #expect(result.positions.isEmpty && result.fills.count == 2 && result.fills.last?.reason == "EOD")
    #expect(result.fills.last?.net == 9.44 && result.balance == 10009.44)
    #expect(result.fills.allSatisfy { $0.test == plan.id })
}

@Test @MainActor func practicePriceExitWinsEvenWhenBarArrivesAfterQuote() throws {
    let bars = waveBars(from: start)
    let wave = WaveStrategy(interval: .five, settings: WaveTrend(hourly: false), schedule: .all)
    let config = StrategyConfiguration(indicators: StrategyIndicators(wave: wave))
    let run = plan(config, time: bars[62].time + 10)
    for quoteFirst in [false, true] {
        let paper = IrisPaper(url: nil)
        let a = account()
        #expect(paper.create(a))
        #expect(paper.start(run, account: a.id, quote: quote(110, run.started), at: run.started))
        paper.baseline(a.id, candle: bars[62].time)
        for i in 63...89 {
            // The short hits its stop just as the long setup becomes actionable.
            let tick = quote(i == 89 ? 150 : 109, bars[i].time)
            if quoteFirst { paper.observe(tick, now: tick.time, account: a.id, bars: Array(bars[..<i])) }
            paper.observe(tick, now: tick.time, account: a.id, bars: Array(bars[...i]))
        }
        #expect(paper.selected?.fills.map(\.reason) == ["Signal", "Stop"])
        #expect(paper.selected?.positions.isEmpty == true)
    }
}

@Test @MainActor func practiceWaveForwardOnlyAndNoReplay() throws {
    let bars = waveBars(from: start)
    let rules = WaveStrategy(interval: .five, settings: WaveTrend(hourly: false), schedule: .all)
    let config = StrategyConfiguration(indicators: StrategyIndicators(wave: rules))
    let paper = IrisPaper(url: nil)
    let a = account(), b = account("Another")
    let run = plan(config, time: bars[62].time + 10)
    for ac in [a,b] {
        #expect(paper.create(ac))
        #expect(paper.start(run, account: ac.id, quote: quote(110, run.started), at: run.started))
    }
    func tick(_ i: Int, _ price: Double, _ id: UUID, late: Int = 0) {
        let stamp = bars[i].time + late
        paper.observe(quote(price, stamp), now: stamp, account: id, bars: Array(bars[...i]))
    }
    tick(62, 110, a.id, late: 10)
    tick(63, 109, a.id)
    tick(63, 108, a.id)
    tick(63, 109, b.id)
    #expect(paper.selected?.fills.isEmpty == true)
    paper.select(a.id)
    #expect(paper.selected?.fills.count == 1 && paper.selected?.positions["MES"]?.size == -1)
    let managed = try #require(paper.selected?.positions["MES"])
    #expect(throws: PracticeAccount.Failure.running) {
        try paper.updateExits(account: a.id, position: managed, quote: quote(109, bars[63].time),
                              stop: 110, target: nil, at: bars[63].time)
    }
    #expect(paper.selected?.fills.first?.price == 109 && paper.selected?.fills.first?.time == bars[63].time)
    for i in 64...89 { tick(i, 100, a.id) }
    let account = try #require(paper.selected)
    #expect(account.fills.count == 3 && account.fills[1].reason == "WT" && account.positions["MES"]?.size == 1)
    #expect(account.fills.allSatisfy { $0.test == run.id })
    #expect(throws: PracticeAccount.Failure.running) {
        try paper.manual(account: a.id, quote: quote(100, bars[89].time), size: -1, expected: account.positions["MES"], at: bars[89].time)
    }
    paper.stop(a.id, at: bars[89].time)
    #expect(paper.runs[a.id] == nil && paper.runs[b.id] != nil)
    #expect(paper.selected?.positions.count == 1)
    paper.select(b.id)
    paper.baseline(b.id, candle: bars[88].time)
    tick(89, 100, b.id, late: 35)
    #expect(paper.selected?.fills.isEmpty == true)
    paper.suspendPrices()
    tick(89, 100, b.id)
    #expect(paper.selected?.fills.isEmpty == true)
}

@Test @MainActor func practiceHullUsesFreshQuoteAndStops() throws {
    let anchor = Int(ISO8601DateFormatter().date(from: "2026-01-05T23:00:00Z")!.timeIntervalSince1970)
    let bars = (0..<264).map { i in
        let price = 200 - Double(min(i, 190)) * 0.25 + Double(max(0, i - 190)) * 0.25
        return Candle(time: anchor + i * 300, open: price, high: price + 1, low: price - 0.25, close: price, volume: 1)
    }
    let replay = HullSimulation(bars, instrument: mes, interval: .five, now: .distantFuture)
    let i = try #require(replay.trades.first?.position.entry)
    let entry = bars[i].time
    let config = StrategyConfiguration.adaptive
    let adaptive = HullSimulation(bars, instrument: mes, interval: .five, now: .distantFuture,
                                  indicators: config.indicators, exits: config.exits)
    let trade = try #require(adaptive.trades.first)
    let boundary = bars[trade.position.entry].time
    var run = ForwardTest(plan: plan(config, time: boundary - 20), lastBar: boundary - 300)
    let decision = run.observe(Array(bars[...trade.position.entry]), quote: quote(155, boundary), now: boundary, position: nil)
    #expect(decision.entry?.side == trade.position.side && decision.entry?.exits == trade.position.exits)
    let paper = IrisPaper(url: nil)
    let a = account()
    #expect(paper.create(a))
    #expect(paper.start(plan(.init(), time: entry - 10), account: a.id, quote: quote(150, entry - 10), at: entry - 10))
    paper.baseline(a.id, candle: bars[i-1].time)
    paper.observe(quote(155, entry - 1), now: entry, account: a.id, bars: Array(bars[...i]))
    #expect(paper.selected?.fills.isEmpty == true)
    paper.observe(quote(155, entry + 1), now: entry + 1, account: a.id, bars: Array(bars[...i]))
    #expect(paper.selected?.positions["MES"]?.stop == 145 && paper.selected?.positions["MES"]?.target == 169)
    paper.observe(quote(144, entry + 5), now: entry + 5, account: a.id, bars: Array(bars[...i]))
    #expect(paper.selected?.fills.last?.net == -60 && paper.selected?.fills.last?.reason == "Stop")
}

@Test @MainActor func practiceStudioAndPreviews() throws {
    let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }
    let file = dir.appending(path: "paper.json")
    let model = StudioModel(defaults: defaults, practiceURL: file)
    defer { model.stop() }
    let practice = model.practice
    practice.visible = true
    let now = Int(Date.now.timeIntervalSince1970)
    let account = account("Demo · US indices", .demo)
    let panel = PortfolioPanel(model: model, portfolio: model.portfolio, maxHeight: 230, accent: .indigo, connect: {})
    func render<V: View>(_ root: V, _ name: String, height: CGFloat? = nil, dark: Bool = false) throws {
        guard let path = ProcessInfo.processInfo.environment["IRIS_UI_DIR"] else { return }
        let host = NSHostingView(rootView: root.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame.size = height.map { CGSize(width: 825, height: $0) } ?? host.fittingSize
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }
    try render(panel, "practice-empty", height: 218)
    try render(PracticeEditor(model: model, action: .create), "practice-create")
    #expect(practice.create(account))
    try render(PracticeEditor(model: model, action: .trade), "practice-order")
    try render(QuickPaperTrade(model: model, account: account, instrument: mes), "practice-locked", height: 36, dark: true)
    model.settings.oneClickPaper = true
    practice.quickUnlocked = true
    try render(QuickPaperTrade(model: model, account: account, instrument: mes), "practice-quick", height: 36)
    practice.quickUnlocked = false
    model.settings.oneClickPaper = false
    try practice.manual(account: account.id, quote: quote(100, now, qqq, .demo), size: -2, expected: nil, limit: 105, at: now)
    let order = try #require(practice.selected?.limits?["QQQ"])
    #expect(model.accountOverlay(for: qqq).pendingLimit?.order == order)
    try render(panel, "practice-pending", height: 218)
    practice.cancel(order, account: account.id)
    try render(PracticeEditor(model: model, action: .test), "practice-test")
    for price in [101.0,98,105] {
        try practice.manual(account: account.id, quote: quote(100, now, qqq, .demo), size: 10, expected: nil, at: now)
        try practice.manual(account: account.id, quote: quote(price, now, qqq, .demo), size: -10,
                            expected: practice.selected?.positions["QQQ"], at: now)
    }
    let current = try #require(model.store.practiceQuote(at: .now))
    #expect(current.source == .demo)
    try practice.manual(account: account.id, quote: current, size: 2, expected: nil,
                        stop: current.price - 10, target: current.price + 14, at: now)
    let local = model.accountOverlay(for: mes)
    #expect(local.fills.count == 1 && local.orders.count == 1 && local.holdings.first?.quantity == 2)
    #expect(local.fills.first?.contract.practiceSource == .demo && model.portfolio.snapshot == nil && !model.paper.armed)
    practice.showChart = false
    #expect(model.accountOverlay(for: mes).holdings.isEmpty)
    practice.showChart = true
    try render(panel, "practice-positions", height: 218)
    let position = try #require(practice.selected?.positions["MES"])
    try render(PracticeEditor(model: model, action: .exits(position)), "practice-exits")
    for tab in [PracticePanel.Tab.history, .performance] {
        try render(PracticePanel(model: model, sheet: .constant(nil), tab: tab).font(.system(size: 12)).controlSize(.small),
                   "practice-" + tab.rawValue, height: 178, dark: tab == .performance)
    }
    let b = PracticeAccount(name: "Forward · 5m", source: .demo, currency: "USD", startingBalance: 15000,
                            shareFee: 0.02, contractFee: 1.5)
    #expect(practice.create(b))
    let test = plan(.adaptive, time: now)
    #expect(practice.start(test, account: b.id, quote: current, at: now))
    try render(panel, "practice-running", height: 218, dark: true)
    #expect(model.accountOverlay(for: mes).holdings.isEmpty)
    model.stop()
    let restored = IrisPaper(url: file)
    #expect(restored.accounts.count == 2 && restored.runs.isEmpty && restored.selected?.tests.last?.ended != nil)
    #expect(restored.selected?.startingBalance == 15000 && restored.selected?.contractFee == 1.5)
    restored.select(account.id)
    #expect(restored.selected?.positions["MES"]?.size == 2 && restored.selected?.fills.count == 7)
}

@Test func exitLabelsUseSignedSizeMultiplierAndBothFees() throws {
    let future = ChartExitEstimate(mes, entry: 100, size: 2, account: account(), usdRate: nil)
    #expect(future.money(at: 104) == "+30.00 USD")
    #expect(future.money(at: 98) == "-30.00 USD")
    #expect(future.money(at: 101) == "0.00 USD")
    let short = ChartExitEstimate(qqq, entry: 100, size: -10, account: account(), usdRate: nil)
    #expect(short.money(at: 99) == "+9.80 USD")
    #expect(short.money(at: 101) == "-10.20 USD")
}

@Test @MainActor func practiceDragRechecksPriceAndAccountOnRelease() throws {
    let desk = IrisPaper(url: nil)
    desk.visible = true
    let a = account()
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: quote(100, start, qqq), size: 10, expected: nil, at: start)
    let position = try #require(desk.selected?.positions[qqq.id])
    let bar = Candle(time: start, open: 100, high: 101, low: 99, close: 100, volume: 1)
    let scale = DrawingScale(area: CGRect(x: 0, y: 0, width: 400, height: 200), bars: [bar],
                             lastX: 350, spacing: 10, top: 101, range: 2, interval: .five, instrument: qqq)
    let handle = ChartOrderHandle(level: .exit(.iris(accountID: a.id, position: position), .stop), badge: .zero, line: .null)
    let move = ChartOrderDrag(handle: handle, scale: scale, start: CGPoint(x: 155, y: 100), point: CGPoint(x: 160, y: 143.3))
    #expect(move.price == 99.57)
    #expect(move.preview(in: desk, at: start)?.detail == "-4.50 USD net")
    #expect(move.finish(in: desk, at: start + 91) != nil)
    desk.observe(quote(99.50, start + 92, qqq), now: start + 92, account: a.id)
    #expect(move.finish(in: desk, at: start + 92) != nil)
    #expect(desk.selected?.positions[qqq.id] == position)
    desk.observe(quote(101, start + 93, qqq), now: start + 93, account: a.id)
    #expect(desk.create(account("Second")))
    #expect(move.finish(in: desk, at: start + 93) != nil)
    desk.select(a.id)
    #expect(desk.selected?.positions[qqq.id] == position)
    #expect(move.finish(in: desk, at: start + 93) == nil)
    #expect(desk.selected?.positions[qqq.id]?.stop == move.price)
    desk.observe(quote(99.57, start + 94, qqq), now: start + 94, account: a.id)
    #expect(desk.selected?.positions[qqq.id] == nil && desk.selected?.fills.last?.net == -4.5)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func practiceChartExitGestures() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let file = URL.temporaryDirectory.appending(path: suite)
    let model = StudioModel(defaults: defaults, practiceURL: file)
    let chart = CandlePlot(frame: CGRect(x: 0, y: 0, width: 800, height: 420))
    let window = NSWindow(contentRect: chart.frame, styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(chart)
    defer {
        window.close()
        NSCursor.arrow.set()
        model.stop()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: file)
    }
    let desk = model.practice
    desk.visible = true
    let a = account("Demo", .demo)
    #expect(desk.create(a))
    var now = Int(Date.now.timeIntervalSince1970)
    var q: PracticeQuote { quote(100, now, mes, .demo) }
    try desk.manual(account: a.id, quote: q, size: 2, expected: nil, at: now)
    let bars = (0..<90).map { i in
        let open = 100 + 5 * sin(Double(i - 89) / 8)
        return Candle(time: now / 300 * 300 - (89 - i) * 300, open: open, high: open + 1,
                      low: open - 1, close: open + cos(Double(i - 89) / 8) * 0.6, volume: 100)
    }
    chart.drawing.attach(to: chart, layer: model.drawingLayer(mes))
    chart.practice = desk
    var indicators = Indicators()
    indicators.clear()
    func render(_ name: String, dark: Bool = false) throws {
        chart.account = model.accountOverlay(for: mes)
        chart.configure(bars, price: 100, instrument: mes, interval: .five, compact: chart.frame.width < 500,
                        dark: dark, indicators: indicators)
        let bitmap = try #require(chart.bitmapImageRepForCachingDisplay(in: chart.bounds))
        chart.cacheDisplay(in: chart.bounds, to: bitmap)
        let path = try #require(ProcessInfo.processInfo.environment["IRIS_UI_DIR"])
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appending(path: name + ".png"))
    }
    func event(_ p: CGPoint, _ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: chart.convert(p, to: nil), modifierFlags: flags,
                                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                        eventNumber: 1, clickCount: 1, pressure: 1))
    }
    func handle(_ exit: ChartExit, line: Bool = false) throws -> CGPoint {
        let h = try #require(chart.orderHandles.first { if case .exit(_, exit) = $0.level { return true }; return false })
        let rect = line ? h.line : h.badge
        try #require(!rect.isNull)
        return CGPoint(x: rect.midX, y: rect.midY)
    }
    func move(_ from: CGPoint, _ price: Double) throws -> CGPoint {
        let scale = try #require(chart.drawing.scale)
        let y = scale.point(DrawingAnchor(time: now, price: price)).y
        let p = CGPoint(x: scale.area.midX, y: y)
        chart.mouseMoved(with: try event(from, .mouseMoved))
        #expect(NSCursor.current == .resizeUpDown)
        chart.mouseDown(with: try event(from, .leftMouseDown))
        chart.mouseDragged(with: try event(p, .leftMouseDragged))
        try #require(chart.orderDrag != nil)
        return p
    }
    func drop(_ p: CGPoint) throws { chart.mouseUp(with: try event(p, .leftMouseUp)) }
    var position: PracticePosition? { desk.selected?.positions["MES"] }
    try render("practice-add-exits")
    let tp = try move(handle(.target), 103.22)
    try render("practice-preview", dark: true)
    #expect(position?.target == nil)
    #expect(chart.orderDrag?.preview(in: desk, at: now)?.detail == "+22.50 USD net")
    try drop(tp)
    #expect(position?.target == 103.25)
    try render("practice-add-stop")
    try drop(move(handle(.stop), 97))
    try render("practice-both-exits", dark: true)
    let line = try handle(.target, line: true)
    chart.mouseMoved(with: try event(line, .mouseMoved))
    try render("practice-target-hover", dark: true)
    let targetMenu = try #require(chart.menu(for: try event(line, .rightMouseDown)))
    #expect(targetMenu.items.contains { $0.title.hasPrefix("Copy TP Price") })
    let atTarget = AlertRule(symbol: mes.id, source: .demo, threshold: 103.25, enabled: false)
    model.alerts.save(atTarget)
    chart.alerts = model.alertLayer(for: model.store)
    try render("practice-target-alert")
    let bell = try #require(chart.alertHandles.first?.bell)
    let menu = try #require(chart.menu(for: try event(CGPoint(x: bell.midX, y: bell.midY), .rightMouseDown)))
    #expect(menu.items.contains { $0.title == "Edit Alert…" })
    #expect(chart.menu(for: try event(line, .rightMouseDown))?.items.contains { $0.title.hasPrefix("Copy TP Price") } == true)
    chart.alerts = nil
    model.alerts.remove(atTarget)
    chart.mouseDown(with: try event(line, .leftMouseDown, .shift))
    #expect(chart.drawing.measurement != nil && chart.orderDrag == nil)
    chart.cancelOperation(nil)
    try drop(move(line, 104))
    try render("practice-adjusted")
    try drop(move(handle(.stop), 98))
    #expect(position?.target == 104 && position?.stop == 98 && desk.selected?.fills.count == 1)
    #expect(IrisPaper(url: file).selected?.positions["MES"] == position)

    // A reducing limit is independent of the two protective levels.
    now = Int(Date.now.timeIntervalSince1970)
    try desk.manual(account: a.id, quote: q, size: -1, expected: position, limit: 103, at: now)
    func limitHandle() throws -> ChartOrderHandle {
        try #require(chart.orderHandles.first { if case .limit = $0.level { return true }; return false })
    }
    var limit: PracticeLimit? { desk.selected?.limits?["MES"] }
    try render("practice-pending-with-exits", dark: true)
    #expect(chart.orderHandles.count == 3)
    let reduction = try #require(limit)
    #expect(throws: PracticeAccount.Failure.changed) {
        try desk.updateLimitExits(reduction, account: a.id, stop: 105, target: 101, at: now)
    }
    let original = try limitHandle()
    let grab = CGPoint(x: original.line.midX, y: original.line.midY)
    let oldMenu = try #require(chart.menu(for: try event(grab, .rightMouseDown)))
    let cancelIndex = try #require(oldMenu.items.firstIndex { $0.title.hasPrefix("Cancel Iris Paper") })
    let change = try move(grab, 101.63)
    try render("practice-limit-drag")
    #expect(limit?.price == 103 && chart.orderDrag?.price == 101.75)
    try drop(change)
    try render("practice-limit-moved")
    oldMenu.performActionForItem(at: cancelIndex)
    #expect(limit?.price == 101.75 && position?.target == 104 && position?.stop == 98)
    #expect(IrisPaper(url: file).selected?.limits?["MES"] == limit)
    let moved = try limitHandle()
    let label = CGPoint(x: moved.badge.midX, y: moved.badge.midY)
    try drop(move(label, 99))
    #expect(limit?.price == 101.75 && desk.selected?.fills.count == 1)
    let abort = try move(label, 105)
    chart.cancelOperation(nil)
    try drop(abort)
    let x = CGPoint(x: moved.cancelRect.midX, y: moved.cancelRect.midY)
    chart.mouseMoved(with: try event(x, .mouseMoved))
    #expect(NSCursor.current == .pointingHand)
    chart.mouseDown(with: try event(x, .leftMouseDown))
    try drop(label)
    #expect(limit?.price == 101.75)
    chart.mouseDown(with: try event(x, .leftMouseDown))
    try drop(x)
    #expect(limit == nil && position?.size == 2 && position?.stop == 98 && position?.target == 104)
    #expect(IrisPaper(url: file).selected?.limits?.isEmpty == true)

    chart.frame.size = CGSize(width: 380, height: 235)
    try render("practice-compact")
    let sl = try handle(.stop)
    let cancelled = try move(sl, 96)
    let esc = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
                                            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
    chart.keyDown(with: esc)
    try drop(cancelled)
    _ = try move(sl, 96)
    try drop(CGPoint(x: chart.bounds.maxX - 1, y: 150))
    try drop(move(sl, 101))
    #expect(position?.stop == 98)
    let pending = try move(sl, 96)
    // Chart gestures use wall time. The stop tick must follow the actual edit.
    now = Int(Date.now.timeIntervalSince1970)
    desk.observe(quote(97, now, mes, .demo), now: now, account: a.id)
    #expect(position == nil && desk.selected?.fills.last?.reason == "Stop")
    try desk.manual(account: a.id, quote: q, size: -2, expected: nil, at: now)
    try drop(pending)
    #expect(position?.stop == nil)
    try render("practice-compact-short", dark: true)
    try drop(move(handle(.target), 96))
    try render("practice-short")
    try drop(move(handle(.stop), 103))
    #expect(position?.target == 96 && position?.stop == 103)
    // The original order can still fill during the drag. Dropping must never recreate it.
    now = Int(Date.now.timeIntervalSince1970)
    try desk.manual(account: a.id, quote: q, size: 1, expected: position, limit: 99, at: now)
    try render("practice-limit-small")
    let resting = try limitHandle()
    let drag = try move(CGPoint(x: resting.badge.midX, y: resting.badge.midY), 97)
    desk.observe(quote(99, now, mes, .demo), now: now, account: a.id)
    try drop(drag)
    #expect(limit == nil && position?.size == -1 && desk.selected?.fills.last?.price == 99)
    desk.showChart = false
    try render("practice-hidden")
    #expect(chart.orderHandles.isEmpty && !model.paper.armed)

    chart.frame.size = CGSize(width: 940, height: 420)
    desk.showChart = true
    do {
        let waiting = account("Pending entries", .demo)
        #expect(desk.create(waiting))
        now = Int(Date.now.timeIntervalSince1970)
        try desk.manual(account: waiting.id, quote: q, size: -2, expected: nil, limit: 103, at: now)
        chart.frame.size = CGSize(width: 235, height: 160)
        try render("pending-exit-small")
        #expect(chart.orderHandles.count == 3)
        let cancel = try limitHandle().cancelRect
        for exit in [ChartExit.target, .stop] {
            let chip = try handle(exit)
            #expect(chart.bounds.contains(chip) && !cancel.contains(chip))
        }
        chart.frame.size = CGSize(width: 940, height: 420)
        try render("pending-exit-add", dark: true)
        let tpChip = try handle(.target)
        try drop(move(tpChip, 104))
        #expect(limit?.target == nil)
        let preview = try move(tpChip, 101.26)
        try render("pending-exit-preview")
        #expect(chart.orderDrag?.preview(in: desk, at: now)?.detail == "+7.50 USD est. net")
        #expect(limit?.target == nil && position == nil)
        try drop(preview)
        try render("pending-exit-target")
        try drop(move(handle(.stop), 105))
        try render("pending-exit-both", dark: true)
        #expect(limit?.target == 101.25 && limit?.stop == 105)
        try drop(move(handle(.target, line: true), 99))
        try render("pending-exit-adjust-target")
        try drop(move(handle(.stop), 104.5))
        try render("pending-exit-adjust-stop")
        #expect(limit?.target == 99 && limit?.stop == 104.5)
        let menu = try #require(chart.menu(for: try event(handle(.stop), .rightMouseDown)))
        let index = try #require(menu.items.firstIndex { $0.title.hasPrefix("Remove pending SL") })
        menu.performActionForItem(at: index)
        #expect(limit?.target == 99 && limit?.stop == nil && limit?.price == 103)
        try render("pending-exit-removed")
        try drop(move(handle(.stop), 105.5))
        try render("pending-exit-restored")
        menu.performActionForItem(at: index)
        #expect(limit?.stop == 105.5)
        let late = try move(handle(.target, line: true), 98)
        now = Int(Date.now.timeIntervalSince1970)
        desk.observe(quote(103, now, mes, .demo), now: now, account: waiting.id)
        try drop(late)
        #expect(limit == nil && position?.target == 99 && position?.stop == 105.5)
    }
    var history = account("Review", .demo)
    func fill(_ i: Int, _ price: Double, _ size: Int, _ reason: String, stop: Double? = nil, target: Double? = nil) throws {
        let time = bars[i].time
        try history.fill(quote(price, time, mes, .demo), size: size, at: time, reason: reason, stop: stop, target: target)
    }
    try fill(39, 100, 2, "Manual", stop: 98, target: 104)
    try fill(46, 104, -2, "Target")
    try fill(60, 102, 1, "Manual", stop: 99, target: 105)
    try fill(66, 98.75, -1, "Stop")
    try fill(78, 95, 1, "Manual", stop: 93, target: 101)
    #expect(desk.create(history))
    desk.observe(q, now: now, account: history.id)
    try render("practice-ranges")
    try #require(chart.accountTradeMarks.count == 3)
    let first = chart.accountTradeMarks[0]
    #expect(first.trade.summary.contains("+30.00 USD"))
    #expect(first.trade.details(zone: .gmt)[2].contains("1:2.00"))
    #expect(first.range.start.x < first.range.end.x && first.contains(first.range.start))
    #expect(chart.accountTradeMarks[1].trade.pnl == -21.25)
    #expect(!first.contains(chart.accountTradeMarks[1].range.end))
    #expect(chart.accountTradeMarks[2].trade.pnl == 25)
    chart.mouseMoved(with: try event(first.range.start, .mouseMoved))
    try render("practice-ranges-hover", dark: true)
    let tradeMenu = try #require(chart.menu(for: try event(first.range.start, .rightMouseDown)))
    #expect(tradeMenu.items.contains { $0.title == "Show Entry Candle" })
    #expect(tradeMenu.items.contains { $0.title == "Show Exit Candle" })
    let drawing = ChartDrawing(symbol: mes.id, tool: .level, start: DrawingAnchor(time: now, price: 102.5))
    model.drawings.put(drawing)
    chart.drawing.attach(to: chart, layer: model.drawingLayer(mes))
    let scale = try #require(chart.drawing.scale)
    let p = CGPoint(x: 125, y: scale.point(drawing.start).y)
    chart.mouseMoved(with: try event(p, .mouseMoved))
    #expect(chart.toolTip?.contains("drawing options") == true)
    try render("practice-drawing-hover")
    let drawingMenu = try #require(chart.menu(for: try event(p, .rightMouseDown)))
    #expect(drawingMenu.items.first?.title == "Edit…")
    #expect(chart.drawing.selected == drawing.id)
}

@Test @MainActor func practiceNeverCrossesMESExpiries() throws {
    let paper = IrisPaper(url: nil)
    let a = account()
    #expect(paper.create(a))
    try paper.manual(account: a.id, quote: quote(6000), size: 2, expected: nil, stop: 5990, at: start)
    let p = try #require(paper.selected?.positions["MES"])
    let roll = MESRoll(at: start).end
    paper.observe(quote(5900, roll), now: roll, account: a.id)
    #expect(paper.selected?.positions["MES"] == p)
    #expect(throws: PracticeAccount.Failure.changed) { try paper.settle(account: a.id, position: p, price: 6005, at: roll - 1) }
    try paper.settle(account: a.id, position: p, price: 6005, at: roll)
    #expect(paper.selected?.positions.isEmpty == true)
    #expect(paper.selected?.fills.last?.expiry == p.expiry && paper.selected?.fills.last?.net == 40)
}

@Test @MainActor func preloadPrioritizesPositionsAndNeverFillsPaperExits() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    var deliver: (@MainActor (BrokerEvent) -> Void)!
    let model = StudioModel(defaults: defaults) { broker, _, callback in
        #expect(broker.role == .readOnly)
        deliver = callback
    }
    defer {
        model.stop()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
    model.store.historyCache = HistoryCache(directory: directory)
    let paper = model.practice
    let demo = account("Synthetic", .demo), live = account("Local")
    let now = Int(Date.now.timeIntervalSince1970)
    #expect(paper.create(demo))
    try paper.manual(account: demo.id, quote: quote(100, now, .catalog[3], .demo), size: 1, expected: nil, at: now)
    #expect(paper.create(live))
    try paper.manual(account: live.id, quote: quote(100, now, qqq), size: 1, expected: nil, stop: 95, at: now)
    model.settings.toggleFavorite("SPY")
    model.settings.toggleFavorite("QQQ")
    #expect(model.preloadTargets.map(\.symbol) == ["QQQ", "QQQ", "SPY", "SPY"])
    #expect(model.preloadTargets.map(\.interval) == [.minute, .five, .minute, .five])
    #expect(model.preloading == nil)
    model.connect(host: .tws, port: 7496)
    deliver(BrokerEvent(kind: "ready"))
    let first = Candle(time: now - 60, open: 100, high: 100, low: 90, close: 90, volume: 5)
    deliver(BrokerEvent(id: model.store.requestID, kind: "history", bars: [first]))
    let visible = model.store.series.candles
    #expect(visible == MESRoll(at: now).slice([first]))
    for _ in 0..<90 where model.preloading == nil { try await Task.sleep(for: .milliseconds(50)) }
    let feed = try #require(model.preloading)
    #expect(feed.instrument == qqq && feed.interval == .minute && feed.preload)
    let id = feed.requestID
    var current = first
    current.low = 89
    current.close = 89
    deliver(BrokerEvent(id: id, kind: "snapshot", bars: [current]))
    #expect(feed.series.candles == [current])
    #expect(model.store.series.candles == visible)
    #expect(paper.selected?.fills.count == 1 && paper.selected?.positions["QQQ"] != nil)
    model.settings.toggleFavorite("SPY")
    #expect(!model.preloadTargets.contains { $0.symbol == "SPY" })
    model.disconnect()
    #expect(model.preloading == nil && model.paper.port == nil)
    deliver(BrokerEvent(id: id, kind: "snapshot", bars: [first]))
    #expect(paper.selected?.fills.count == 1 && model.store.series.candles == visible)
}

@Test @MainActor func practiceBackgroundMarketDataAndReconnect() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var deliver: (@MainActor (BrokerEvent) -> Void)!
    let model = StudioModel(defaults: defaults) { broker, _, callback in
        #expect(broker.role == .readOnly)
        deliver = callback
    }
    defer { model.stop() }
    model.connect(host: .tws, port: 7496)
    deliver(BrokerEvent(kind: "ready"))
    let now = Int(Date.now.timeIntervalSince1970)
    let paper = model.practice
    let a = account()
    let test = plan(.adaptive, time: now)
    #expect(paper.create(a) && paper.start(test, account: a.id, quote: quote(100, now), at: now))
    let feed = try #require(model.practiceInput(for: test))
    #expect(feed !== model.store && feed.source == .connected)
    model.duplicate(model.current)
    model.store.select(qqq, .hour)
    #expect(model.practiceInput(for: test) === feed && feed.interval == .five && feed.instrument == mes)
    // Let the paced background subscription establish its MES quarter.
    try await Task.sleep(for: .milliseconds(20))
    let id = feed.requestID
    deliver(BrokerEvent(id: id, kind: "contract", detail: "MES"))
    deliver(BrokerEvent(id: id, kind: "type", value: 3))
    deliver(BrokerEvent(id: id, kind: "tradeTime", value: Double(now)))
    deliver(BrokerEvent(id: id, kind: "delayed", value: 100))
    #expect(feed.practiceQuote(at: .now) == nil)
    deliver(BrokerEvent(id: id, kind: "type", value: 1))
    deliver(BrokerEvent(id: id, kind: "tradeTime", value: Double(now)))
    deliver(BrokerEvent(id: id, kind: "last", value: 101))
    #expect(feed.practiceQuote(at: .now)?.price == 101, "Feed state: \(feed.quotes(at: .now))")
    let bar = Candle(time: now, open: 100, high: 101, low: 99, close: 101, volume: 5)
    deliver(BrokerEvent(id: id, kind: "history", bars: [bar]))
    #expect(paper.runs[a.id]?.lastBar == now && paper.selected?.fills.isEmpty == true)
    let old = deliver
    deliver(BrokerEvent(kind: "disconnect"))
    #expect(model.practiceInput(for: test) == nil && paper.runs[a.id]?.lastBar == nil)
    model.connect(host: .tws, port: 7496)
    deliver(BrokerEvent(kind: "ready"))
    let replacement = try #require(model.practiceInput(for: test))
    #expect(replacement !== feed && replacement.requestID != id)
    old?(BrokerEvent(id: id, kind: "last", value: 109))
    #expect(replacement.practiceQuote(at: .now) == nil)
    paper.stop(a.id)
    #expect(model.practiceInput(for: test) == nil && model.store.source == .connected && model.paper.port == nil)
}
