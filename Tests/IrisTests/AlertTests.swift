import AppKit
import SwiftUI
import Testing
import UserNotifications
@testable import Iris

@Test @MainActor func alertThresholdsAndRepeatSurviveRestart() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var book = AlertBook(defaults: defaults)
    let mes = try #require(Instrument.find("MES"))
    let start = Date()
    func sample(_ price: Double, _ offset: Double, age: Double = 0, source: AlertQuote.Source = .broker) {
        let now = start.addingTimeInterval(offset)
        book.observe(AlertQuote(source: source, price: price, previous: 100, time: now.addingTimeInterval(-age)),
                     for: mes, now: now)
    }
    let one = AlertRule(symbol: "MES", source: .broker, threshold: 105)
    let repeatDown = AlertRule(symbol: "MES", source: .broker, upward: false, threshold: 95, repeating: true)
    book.save(one)
    book.save(repeatDown)
    book.save(AlertRule(symbol: "MES", source: .broker, threshold: .nan))
    #expect(book.rules.count == 2)
    sample(105, 0, source: .demo)
    sample(105, 0, age: 95)
    sample(105, 0, age: -8)
    #expect(book.history.isEmpty)
    sample(105, 0)
    sample(106, 1)
    sample(95, 2)
    sample(94, 3)
    #expect(book.history.map(\.price) == [95, 105] && book.unread)
    book = AlertBook(defaults: defaults)
    sample(94, 4)
    sample(99, 2) // out of order
    sample(92, 5)
    #expect(book.history.count == 2)
    sample(106, 6)
    sample(93, 7)
    #expect(book.history.map(\.price) == [93, 95, 105])
    #expect(book.active(for: "MES").map(\.id) == [repeatDown.id])
    book.markRead()
    book.remove(one)
    let restored = AlertBook(defaults: defaults)
    #expect(!restored.unread && restored.rules.count == 1 && restored.history.count == 3)
}

@Test @MainActor func alertDailyMovesUseListingAndTradingDay() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let book = AlertBook(defaults: defaults)
    let mes = try #require(Instrument.find("MES"))
    let sap = try #require(Instrument.find("IBIS:SAP"))
    let us = try #require(Instrument.find("SAP"))
    let day = try #require(ISO8601DateFormatter().date(from: "2026-03-10T21:59:50Z"))
    func tick(_ item: Instrument, _ price: Double, prior: Double?, offset: Double = 0) {
        let now = day.addingTimeInterval(offset)
        book.observe(AlertQuote(source: .broker, price: price, previous: prior, time: now), for: item, now: now)
    }
    book.save(AlertRule(symbol: "MES", source: .broker, metric: .movement, threshold: 10, repeating: true))
    book.save(AlertRule(symbol: sap.id, source: .broker, metric: .movement, upward: false, threshold: 2))
    tick(us, 98, prior: 100)
    tick(sap, 98, prior: nil)
    tick(mes, 110, prior: 0)
    #expect(book.history.isEmpty)
    tick(sap, 98, prior: 100)
    tick(mes, 110, prior: 100)
    tick(mes, 111, prior: 100, offset: 5)
    #expect(book.history.count == 2)
    tick(mes, 112, prior: 100, offset: 11) // New CME session begins at 17:00 Chicago.
    #expect(book.history.map(\.change) == [12, 10, -2])
    let hit = try #require(book.history.last)
    let request = AlertNotifications.request(for: hit)
    #expect(request.identifier == hit.id.uuidString && request.trigger == nil)
    #expect(request.content.title.contains("IBIS:SAP") && request.content.title.contains("2.00%"))
    #expect(request.content.userInfo["listing"] as? String == sap.id)
    #expect(request.content.body.contains("98.00") && request.content.body.contains("IBKR"))
}

@Test @MainActor func alertSharedFeedsAndFreshness() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults) { broker, _, callback in
        #expect(broker.role == .readOnly)
        callback(BrokerEvent(kind: "ready"))
    }
    defer { model.stop() }
    let qqq = try #require(Instrument.find("QQQ"))
    let rule = AlertRule(symbol: qqq.id, source: .broker, threshold: 105)
    var sent = [AlertHit]()
    model.alerts.deliver = { sent.append($0) }
    model.alerts.save(rule)
    #expect(model.watchFeeds.isEmpty && sent.isEmpty)
    model.connect(host: .gateway, port: 4001)
    let feed = try #require(model.watchFeeds["QQQ"])
    model.watchlists.quickOpen = true
    model.watchlists.add([qqq])
    #expect(model.watchStores.first === feed)
    model.watchlists.quickOpen = false
    model.watchlists.remove(qqq.id)
    #expect(model.watchFeeds[qqq.id] === feed)
    func update(_ id: Int, type: Double, age: Double, price: Double) {
        model.receive(BrokerEvent(id: id, kind: "type", value: type))
        model.receive(BrokerEvent(id: id, kind: "tradeTime", value: Date.now.timeIntervalSince1970 - age))
        model.receive(BrokerEvent(id: id, kind: "last", value: price))
    }
    let old = feed.requestID
    update(old, type: 3, age: 0, price: 109)
    update(old, type: 2, age: 0, price: 109)
    update(old, type: 1, age: 100, price: 107)
    model.receive(BrokerEvent(id: old, kind: "bidAsk"))
    #expect(feed.quotes(at: .now) == "Quiet")
    model.willSleep()
    update(old, type: 1, age: 0, price: 110)
    model.didWake()
    #expect(feed.requestID != old)
    update(old, type: 1, age: 0, price: 110)
    #expect(sent.isEmpty)
    model.chooseWatchItem(qqq)
    #expect(model.watchFeeds.isEmpty && model.alertStore(qqq.id) === model.store)
    update(model.store.requestID, type: 1, age: 0, price: 104.5)
    #expect(sent.isEmpty && model.alertLayer(for: model.store).lines.map(\.price) == [105])
    model.receive(BrokerEvent(id: model.store.requestID, kind: "last", value: 105.5))
    #expect(sent.map(\.price) == [105.5])
    #expect(model.alertLayer(for: model.store).lines.first?.status == .triggered)
    #expect(model.alerts.active(for: qqq.id).isEmpty)
    model.chooseWatchItem(try #require(Instrument.find("MES")))
    model.alerts.toggle(try #require(model.alerts.rules.first))
    let next = try #require(model.watchFeeds[qqq.id])
    model.alerts.toggle(try #require(model.alerts.rules.first))
    update(next.requestID, type: 1, age: 0, price: 107)
    #expect(model.watchFeeds.isEmpty && sent.count == 1)
}

@Test @MainActor func chartAlertChangesAreScopedAndPreservePausedRules() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let store = model.store
    let symbol = store.instrument.id
    let rule = AlertRule(symbol: symbol, source: .demo, threshold: 10000, repeating: true,
                         enabled: false, priceInterval: .hour, silence: AlertSilence())
    let other = AlertRule(symbol: symbol, source: .broker, threshold: 10000)
    model.alerts.save(other)
    model.alerts.save(rule)
    let layer = model.alertLayer(for: store)
    #expect(layer.lines.count == 1)
    let line = try #require(layer.lines.first)
    #expect(line.status == .paused && line.rule.id == rule.id)
    layer.perform(line, .move(10001.25))
    var changed = rule
    changed.threshold = 10001.25
    #expect(AlertBook(defaults: defaults).rules == [changed, other])
    layer.perform(line, .move(9900))
    #expect(model.alerts.rules == [changed, other])
    let updated = model.alertLayer(for: store)
    let next = try #require(updated.lines.first)
    updated.perform(next, .toggle)
    #expect(model.alerts.rules.first?.enabled == true)
    model.alerts.remove(changed)
    updated.perform(next, .move(9999))
    #expect(model.alerts.rules == [other])
}

@Test func chartMovementAlertsKeepTheirMetricAndDirection() throws {
    let down = AlertRule(symbol: "QQQ", source: .broker, metric: .movement, upward: false, threshold: 2)
    #expect(AlertLayer.Line(down, previous: nil) == nil)
    let line = try #require(AlertLayer.Line(down, previous: 500))
    #expect(line.price == 490)
    #expect(line.moved(to: 492.52)?.price == 492.5)
    #expect(line.moved(to: 492.52)?.rule.threshold == 1.5)
    #expect(line.moved(to: 501) == nil && line.moved(to: 0) == nil)
    var up = down
    up.upward = true
    #expect(AlertLayer.Line(up, previous: 500)?.moved(to: 505)?.rule.threshold == 1)
}

@Test @MainActor func alertDemoSeparationAndHistoryLimit() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let mes = model.store.instrument
    var threshold = model.newAlert(for: mes, price: 6000.12)
    #expect(threshold.threshold == 6000 && !threshold.upward)
    threshold.upward = true
    threshold.source = .broker
    model.alerts.save(threshold)
    #expect(model.alerts.history.isEmpty)
    let demo = AlertRule(symbol: mes.id, source: .demo, threshold: 1)
    model.alerts.save(demo)
    let hit = try #require(model.alerts.history.first)
    #expect(AlertNotifications.request(for: hit).content.body.contains("Demo"))
    let book = AlertBook(defaults: defaults)
    let repeated = AlertRule(symbol: mes.id, source: .demo, threshold: 50, repeating: true)
    book.save(repeated)
    for index in 0..<220 {
        let now = Date().addingTimeInterval(Double(index))
        book.observe(AlertQuote(source: .demo, price: index.isMultiple(of: 2) ? 49 : 51, previous: nil, time: now),
                     for: mes, now: now)
    }
    #expect(book.history.count == 100 && book.history.allSatisfy { $0.rule.id == repeated.id })
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func alertStudioAndWatchlistControls() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let app = AppDelegate(defaults: defaults)
    let model = app.model
    let book = model.alerts
    defer {
        app.reviewWindow?.close()
        app.alertsWindow?.close()
        app.studio?.close()
        NSStatusBar.system.removeStatusItem(app.item)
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
        try await Task.sleep(for: .milliseconds(120))
    }
    let qqq = try #require(Instrument.find("QQQ"))
    let mes = model.store.instrument
    model.watchlists.add([mes, qqq])
    model.watchlists.sidebar = true
    app.setupQuickChart()
    app.openStudio()
    let studio = try #require(app.studio)
    let view = try #require(studio.contentView)
    studio.appearance = NSAppearance(named: .darkAqua)
    studio.setContentSize(NSSize(width: 1160, height: 735))
    try await Task.sleep(for: .milliseconds(350))
    let plot = model.current.selected.plot
    let scale = try #require(plot.drawing.scale)
    let last = try #require(model.store.price)
    let upper = scale.top - scale.range * 0.12
    let lower = scale.top - scale.range * 0.88
    let fraction = upper - last >= last - lower ? 0.12 : 0.88
    let location = CGPoint(x: scale.area.midX, y: scale.area.minY + fraction * scale.area.height)
    let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: plot.convert(location, to: nil),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: studio.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    let menu = try #require(plot.menu(for: event))
    let threshold = scale.anchor(location, snap: false).price
    #expect(menu.items.first?.title == "Add Alert at \(priceText(threshold))…")
    menu.performActionForItem(at: 0)
    let panel = try #require(app.alertsWindow)
    let editor = try #require(panel.contentView)
    panel.appearance = NSAppearance(named: .aqua)
    try await render(editor, "alert-editor")
    try await click(editor, 385, 375)
    try #require(book.rules.first?.threshold == threshold)
    book.save(AlertRule(symbol: "QQQ", source: .demo, metric: .movement, threshold: 8, repeating: true))
    book.save(AlertRule(symbol: "MES", source: .demo, threshold: last - 1))
    try await render(editor, "alert-rules")
    #expect(app.item.button?.toolTip?.contains("unread") == true)
    model.settings.showPrice = true
    try await Task.sleep(for: .milliseconds(130))
    #expect(app.item.button?.image != nil && app.item.button?.attributedTitle.string.isEmpty == false)
    try await click(editor, 164, 25)
    try await render(editor, "alert-history")
    #expect(!book.unread && !book.history.isEmpty)
    #expect(app.item.button?.toolTip?.contains("unread") == false)
    #expect(app.item.button?.image == nil)
    let hit = try #require(book.history.first)
    try await click(editor, 170, 95)
    let review = try #require(app.reviewWindow?.contentView)
    try await render(review, "alert-event")
    func chart(in view: NSView) -> CandlePlot? {
        if let chart = view as? CandlePlot { return chart }
        return view.subviews.lazy.compactMap { chart(in: $0) }.first
    }
    let highlighted = try #require(chart(in: review))
    let candles = try #require(hit.reviewBars)
    let idx = try #require(candles.firstIndex { $0.time == hit.candleStart })
    #expect(highlighted.alertCandle == hit.candleStart)
    #expect(abs(highlighted.x(idx) - (highlighted.bounds.width - 84) / 2) < 1)
    highlighted.pan(20, to: CGPoint(x: highlighted.x(idx - 6), y: highlighted.bounds.midY))
    try #require(highlighted.hoveredIndex != nil)
    highlighted.revealAlert()
    #expect(highlighted.hoveredIndex == nil)
    try await render(review, "alert-recentered")
    #expect(abs(highlighted.x(idx) - (highlighted.bounds.width - 84) / 2) < 1)
    #expect(model.store.instrument == mes && model.current.windows.isEmpty)
    app.reviewWindow?.close()
    panel.close()
    try await render(view, "alert-studio")
    #expect(plot.alerts?.lines.contains(where: { $0.price == threshold }) == true)

    // Two rules at the same price must be independently reachable by their bells.
    let paused = AlertRule(symbol: mes.id, source: .demo, threshold: threshold, repeating: true, enabled: false)
    book.save(paused)
    try await render(view, "alert-paused")
    func chartEvent(_ type: NSEvent.EventType, _ p: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: plot.convert(p, to: nil), modifierFlags: [],
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: studio.windowNumber,
                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    func action(_ name: String, _ p: CGPoint) throws {
        let menu = try #require(plot.menu(for: try chartEvent(.rightMouseDown, p)))
        let index = try #require(menu.items.firstIndex { $0.title == name })
        menu.performActionForItem(at: index)
    }
    let handle = try #require(plot.alertHandles.first { $0.line.rule.id == paused.id })
    let otherBell = try #require(plot.alertHandles.first { $0.line.rule.id != paused.id && $0.line.price == threshold })
    #expect(!handle.bell.intersects(otherBell.bell))
    let bell = CGPoint(x: handle.bell.midX, y: handle.bell.midY)
    plot.mouseMoved(with: try chartEvent(.mouseMoved, bell))
    #expect(plot.toolTip?.contains("Paused") == true && NSCursor.current == .resizeUpDown)
    try await render(view, "alert-hover")
    let point = CGPoint(x: bell.x, y: bell.y + (fraction < 0.5 ? 39 : -39))
    for cancel in [true, false] {
        plot.mouseDown(with: try chartEvent(.leftMouseDown, bell))
        plot.mouseDragged(with: try chartEvent(.leftMouseDragged, point))
        #expect(book.rules.first == paused)
        if cancel { plot.cancelOperation(nil) }
        plot.mouseUp(with: try chartEvent(.leftMouseUp, point))
        if cancel { #expect(book.rules.first == paused) }
    }
    try await render(view, "alert-dragged")
    let updated = try #require(book.rules.first)
    #expect(updated.id == paused.id && !updated.enabled && updated.threshold != paused.threshold)
    #expect(mes.validTick(updated.threshold) && updated.repeating)
    let moved = try #require(plot.alertHandles.first { $0.line.rule.id == paused.id })
    let line = CGPoint(x: scale.area.midX, y: moved.y)
    try action("Enable Alert", line)
    #expect(book.rules.first?.id == paused.id && book.rules.first?.enabled == true)
    try await render(view, "alert-enabled")
    try action("Pause Alert", line)
    try await render(view, "alert-disabled")
    try action("Edit Alert…", line)
    try await render(try #require(app.alertsWindow?.contentView), "alert-chart-editor")
    app.alertsWindow?.close()
    try action("Delete Alert…", line)
    try await Task.sleep(for: .milliseconds(350))
    #expect(book.rules.contains { $0.id == paused.id })
    let sheet = try #require(app.alertsWindow?.attachedSheet)
    let sheetView = try #require(sheet.contentView)
    try await render(sheetView, "alert-chart-confirmation")
    func deleteButton(_ view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == "Delete" { return button }
        return view.subviews.lazy.compactMap(deleteButton).first
    }
    let button = try #require(deleteButton(sheetView))
    button.performClick(nil)
    try await Task.sleep(for: .milliseconds(300))
    #expect(!book.rules.contains { $0.id == paused.id } && book.rules.contains { $0.threshold == threshold })
    app.alertsWindow?.close()
    book.present(qqq, nil, true)
    let other = try #require(app.alertsWindow?.contentView)
    app.alertsWindow?.appearance = NSAppearance(named: .darkAqua)
    try await Task.sleep(for: .milliseconds(280))
    try await click(other, 233, 99)
    try await render(other, "alert-movement")
    try await click(other, 385, 375)
    #expect(book.rules.first?.symbol == "QQQ" && book.rules.first?.metric == .movement)
    for (x, metric) in [(305.0, AlertRule.Metric.indicator), (386.0, .strategy)] {
        book.present(qqq, nil, true, from: model.store)
        let form = try #require(app.alertsWindow?.contentView)
        form.window?.appearance = NSAppearance(named: metric == .indicator ? .aqua : .darkAqua)
        try await Task.sleep(for: .milliseconds(260))
        try await click(form, x, 99)
        try await render(form, metric == .indicator ? "signal-indicator" : "signal-strategy")
        try await click(form, 385, 375)
        #expect(book.rules.first?.metric == metric && book.rules.first?.signal?.interval == model.store.interval)
        try await render(form, "signal-rules")
    }
    for kind in [SignalAlert.Kind.emaPair, .waveSetup] {
        var spec = SignalAlert.snapshot(model.store)
        spec.select(kind, item: mes, chartHours: model.store.chartHours)
        spec.minimum = kind == .waveSetup ? 2 : 0
        let rule = AlertRule(symbol: mes.id, source: .demo, metric: .indicator, threshold: 0, signal: spec)
        book.save(rule)
        book.present(mes, nil, false)
        let list = try #require(app.alertsWindow?.contentView)
        try await Task.sleep(for: .milliseconds(260))
        try await click(list, 395, 79)
        try await render(list, kind == .emaPair ? "signal-ema" : "signal-wave")
        try await click(list, 385, 375)
        #expect(book.rules.first?.signal == spec)
    }
    let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
    try defaults.data(forKey: "priceAlerts")?.write(to: output.appendingPathComponent("synthetic-alerts.json"))
    var waveRule = try #require(book.rules.first)
    book.silence(AlertSilence(until: Date().addingTimeInterval(900)), ruleID: waveRule.id)
    book.silence(AlertSilence())
    try await render(try #require(app.alertsWindow?.contentView), "alert-muted")
    book.silence(nil)
    waveRule.signal?.indicators.wave = WaveTrend(hourly: false, confirmations: [.recentRSI])
    waveRule.signal?.minimum = 0
    waveRule.silence = AlertSilence()
    book.save(waveRule)
    let start = Int(ISO8601DateFormatter().date(from: "2026-03-01T23:00:00Z")!.timeIntervalSince1970)
    let bars = (0..<63).map { i in
        let price = 100 + sin(Double(i) / 8) * 10
        return Candle(time: start + i * 300, open: price, high: price + 1, low: price - 1, close: price, volume: 1)
    }
    let input = SignalInput(item: mes, bars: bars, source: .five, end: start + bars.count * 300)
    let name = try #require(waveRule.signal?.result(input))
    book.recordSignal(waveRule, input: input, event: name)
    let signal = try #require(book.history.first)
    #expect(signal.silenced == true)
    let restored = AlertBook(defaults: defaults)
    #expect(restored.history.first?.candleStart == bars.last?.time)
    book.notifications.handle(id: signal.id.uuidString, actionIdentifier: UNNotificationDefaultActionIdentifier)
    let signalWindow = try #require(app.reviewWindow)
    signalWindow.appearance = NSAppearance(named: .darkAqua)
    let signalChart = try #require(signalWindow.contentView)
    try await render(signalChart, "alert-signal-event")
    #expect(chart(in: signalChart)?.alertCandle == bars.last?.time)
    #expect(model.store.instrument == mes && model.reviewFeed == nil)
}

@Test @MainActor func alertOverviewBurstAndRestart() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let stocks = "SPY AAPL MSFT NVDA AMZN META GOOGL AMD TSLA NFLX JPM DIS AVGO QQQ TSM COST"
        .split(separator: " ").compactMap { Instrument.find(String($0)) }
    model.createOverview("Stocks", instruments: stocks)
    let book = model.alerts
    var deliveries = [UUID]()
    book.deliver = { deliveries.append($0.id) }
    for stock in stocks {
        for offset in 0..<4 {
            book.save(AlertRule(symbol: stock.id, source: .demo, threshold: 10_000 + Double(offset), repeating: true))
        }
    }
    #expect(book.rules.count == 64 && model.watchFeeds.isEmpty)
    func update(_ target: AlertBook, _ price: Double, _ offset: Int) {
        let now = Date().addingTimeInterval(Double(offset))
        for pane in model.current.panes {
            let store = pane.store
            let quote = AlertQuote(source: .demo, price: price, previous: nil, time: now)
            target.observe(quote, for: store.instrument, now: now, chart: store)
        }
    }
    withObservationTracking {
        for stock in stocks { #expect(book.active(for: stock.id).count == 4) }
    } onChange: {
        Issue.record("Repeating crossings should not invalidate the chart levels")
    }
    update(book, 11_000, 1)
    update(book, 11_000, 2)
    #expect(deliveries.count == 64)
    update(book, 9_000, 3)
    update(book, 11_000, 4)
    #expect(deliveries.count == 128 && Set(deliveries).count == 128)
    let size = try #require(defaults.data(forKey: "priceAlerts")).count
    #expect(size < 512 * 1024)
    let restored = AlertBook(defaults: defaults)
    restored.deliver = { deliveries.append($0.id) }
    update(restored, 11_000, 5)
    #expect(deliveries.count == 128 && restored.rules == book.rules)
    #expect(restored.history.count == 100 && restored.unreadCount == 100)
    for hit in restored.history {
        let store = try #require(model.alertStore(hit.rule.symbol))
        #expect(hit.reviewBars == Array(store.series.candles.suffix(80)))
    }
}

@Test @MainActor func alertOverviewBackgroundReconnect() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults) { broker, _, callback in
        #expect(broker.role == .readOnly)
        callback(BrokerEvent(kind: "ready"))
    }
    defer { model.stop() }
    let stocks = "SPY AAPL MSFT NVDA AMZN META GOOGL AMD TSLA NFLX JPM DIS AVGO QQQ TSM COST"
        .split(separator: " ").compactMap { Instrument.find(String($0)) }
    let main = model.current
    model.createOverview("Stocks", instruments: stocks)
    let overview = model.current
    let book = model.alerts
    var deliveries = [UUID: Int]()
    book.deliver = { deliveries[$0.rule.id, default: 0] += 1 }
    for stock in stocks {
        for level in [1.0, 2.0] {
            book.save(AlertRule(symbol: stock.id, source: .broker, threshold: 100 + level, repeating: true))
            book.save(AlertRule(symbol: stock.id, source: .broker, metric: .movement, threshold: level, repeating: true))
        }
    }
    func update(_ ids: [Int], price: Double) {
        for id in ids {
            model.receive(BrokerEvent(id: id, kind: "type", value: 1))
            model.receive(BrokerEvent(id: id, kind: "previous", value: 100))
            model.receive(BrokerEvent(id: id, kind: "tradeTime", value: Date.now.timeIntervalSince1970))
            model.receive(BrokerEvent(id: id, kind: "last", value: price))
        }
    }
    model.connect(host: .gateway, port: 4001)
    let initial = overview.panes.map { $0.store.requestID }
    #expect(initial.count == 16 && book.rules.count == 64 && model.watchFeeds.isEmpty)
    update(initial, price: 103)
    #expect(deliveries.count == 64)
    model.select(main)
    #expect(model.watchFeeds.count == 16 && model.watchFeeds.values.allSatisfy(\.quotesOnly))
    let hidden = model.watchFeeds.values.map(\.requestID)
    update(initial, price: 99)
    update(hidden, price: 103)
    model.willSleep()
    model.willSleep()
    update(hidden, price: 99)
    model.didWake()
    model.didWake()
    let resumed = model.watchFeeds.values.map(\.requestID)
    #expect(resumed.count == 16 && Set(resumed).isDisjoint(with: hidden))
    update(hidden, price: 99)
    update(resumed, price: 103)
    model.receive(BrokerEvent(kind: "disconnect"))
    model.connect(host: .gateway, port: 4001)
    model.select(overview)
    #expect(model.watchFeeds.isEmpty)
    let active = overview.panes.map { $0.store.requestID }
    update(resumed, price: 99)
    update(active, price: 103)
    #expect(deliveries.values.allSatisfy { $0 == 1 })
    update(active, price: 99)
    update(active, price: 103)
    #expect(deliveries.values.allSatisfy { $0 == 2 })
}
