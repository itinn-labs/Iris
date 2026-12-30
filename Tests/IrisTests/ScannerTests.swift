import AppKit
import SwiftUI
import Testing
@testable import Iris

private let universe = "AAPL MSFT NVDA AMZN META GOOGL AMD TSLA NFLX JPM DIS AVGO QQQ SPY TSM COST"
    .split(separator: " ").compactMap { Instrument.find(String($0)) }

private func sample(_ item: Instrument = universe[0], price: Double = 200, request: Int = 1) -> ScanSample {
    let now = ISO8601DateFormatter().date(from: "2026-12-29T18:12:23Z")!
    var demo = Demo(item, .five)
    let candles = demo.history(at: now, close: price, minimumCount: 950)
    return ScanSample(item: item, request: request, source: .five, bars: candles, hours: [], price: price,
                      previous: 190, status: "Simulated data", origin: .demo, now: now)
}

@Test func scannerStudiesAndAggregation() async throws {
    let input = sample()
    let engine = ScanEngine()
    var layout = ScanLayout()
    layout.frame = .five
    let row = try #require(await engine.rows([input], layout: layout).first)
    let closed = Array(input.bars.dropLast().suffix(700))
    let last = try #require(closed.last)
    #expect(row.candles[.five] == last.time)
    #expect(row.value(.rsi, .five) == RSISettings().calculate(closed).last??.value)
    let line = MovingAverage.defaults[1].calculate(closed)
    #expect(row.value(.ema, .five) == ScanEngine.distance(last.close, line.last ?? nil))
    #expect(row.value(.atr, .five) == StrategyExits.adaptive.atr(closed).last)
    #expect(row.value(.relative, .five) == last.volume / (closed.dropLast().suffix(20).reduce(0) { $0 + $1.volume } / 20))
    #expect(row.value(.day, .five) == ScanEngine.distance(200,190))
    #expect(row.values[.change] == 10)
    #expect(row.values[.week] != nil && row.values[.month] != nil)
    #expect(row.alignment?.count == 5)
    let fx = try #require(Instrument.find("EURUSD"))
    let forex = try #require(await engine.rows([sample(fx, price: 1.05, request: 2)], layout: layout).first)
    #expect(forex.values[.volume] == nil)
    #expect(forex.value(.vwap, .five) == nil && forex.value(.relative, .five) == nil)
    let iterations = await engine.calculations
    let updated = ScanSample(item: input.item, request: 1, source: .five, bars: input.bars, hours: [],
                             price: 210, previous: 190, status: input.status, origin: .demo, now: input.now)
    let changed = try #require(await engine.rows([updated], layout: layout).first)
    #expect(changed.studies == row.studies && changed.values[.price] == 210)
    #expect(await engine.calculations == iterations)
    let quarter = ScanEngine.aggregate(input.bars.dropLast(), input, [], .fifteen)
    let end = try #require(quarter.last)
    #expect(end.time + 900 <= Int(input.now.timeIntervalSince1970))
    let pieces = closed.filter { $0.time >= end.time && $0.time < end.time + 900 }
    #expect(pieces.count == 3 && pieces.map(\.high).max() == end.high)
    #expect(pieces.reduce(0) { $0 + $1.volume } == end.volume)
    let gap = input.bars.dropLast().filter { $0.time != end.time + 300 }
    #expect(ScanEngine.aggregate(gap[...], input, [], .fifteen).isEmpty)
}

@Test func scannerFilterAndMissingData() {
    var layout = ScanLayout()
    layout.filters = [ScanFilter(), ScanFilter(field: .rsi, test: .below, threshold: 40)]
    var row = ScanRow(item: universe[0], status: "Live", origin: .broker, values: [.price: 100, .day: -3])
    row.evaluate(layout)
    #expect(row.matches == nil && row.alignment == nil)
    row.studies[.fifteen] = [.rsi: 45, .trend: 0]
    row.evaluate(layout)
    #expect(row.matches == false)
    layout.any = true
    row.evaluate(layout)
    #expect(row.matches == true)
    var empty = ScanRow(item: universe[1], status: "Quiet")
    empty.evaluate(layout)
    #expect(empty.matches == nil)
    layout.sort = ScanField.price.rawValue
    for ascending in [false,true] {
        layout.ascending = ascending
        #expect(layout.ordered([empty,row]).last?.id == empty.id)
    }
    layout.frames = [.fifteen]
    row.evaluate(layout)
    #expect(row.alignment == [0] && row.values[.up] == 0)
    layout.filters = ScanFilter.reversals
    layout.any = false
    for (rsi, cross, distance, matches) in [(25.0,1.0,-2.0,true), (73,-1,1.2,true), (50,1,1,false), (80,0,1,false), (15,1,0.2,false)] {
        row.studies[.fifteen] = [.rsi: rsi, .cross: cross, .ema: distance]
        row.evaluate(layout)
        #expect(row.matches == matches)
    }
    row.origin = nil
    row.evaluate(layout)
    #expect(row.matches == nil)
}

@Test @MainActor func scannerGroupedAlertsAndRearm() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let items = Array(universe.prefix(2))
    model.createScanner("Movers", items: items)
    let tab = model.current
    model.editScan(tab) { spec in
        spec.layout.frames = [.five, .fifteen]
        spec.notifyEntry = true
        spec.notifyTrend = true
        spec.layout.filters = [ScanFilter()]
    }
    func readings(_ price: Double, live: Bool = true, votes: [Int] = [1,1]) -> [ScanRow] {
        items.map { item in
            var row = ScanRow(item: item, status: live ? "Live" : "Stale", origin: live ? .broker : nil,
                              values: [.price: price, .day: price - 100])
            row.candles[.fifteen] = 900
            row.studies = [.five: [.trend: Double(votes[0])], .fifteen: [.trend: Double(votes[1])]]
            row.evaluate(tab.scan!.layout)
            return row
        }
    }
    #expect(tab.scanEvents(readings(101), at: .now).isEmpty)
    let events = tab.scanEvents(readings(103), at: .now)
    #expect(events.count == 2 && events.first?.candleStart == 900)
    var delivered = [AlertHit]()
    model.alerts.deliver = { delivered.append($0) }
    model.alerts.recordScan(events, at: .now)
    let grouped = try #require(delivered.first)
    #expect(delivered.count == 1 && grouped.groupSymbols?.count == 2)
    #expect(AlertNotifications.request(for: grouped).content.title.contains("2 matches"))
    #expect(model.alerts.history.count == 2 && model.alerts.unreadCount == 2)
    #expect(tab.scanEvents(readings(104), at: .now).isEmpty)
    #expect(tab.scanEvents(readings(100, live: false), at: .now).isEmpty)
    #expect(tab.scanEvents(readings(105), at: .now).isEmpty)
    let turns = tab.scanEvents(readings(105, votes: [-1,1]), at: .now)
    #expect(turns.count == 2 && turns.allSatisfy { $0.interval == .five })
    model.alerts.silence(AlertSilence())
    model.alerts.recordScan(turns, at: .now)
    #expect(delivered.count == 1 && model.alerts.history.first?.silenced == true)
    #expect(AlertBook(defaults: defaults).history.count == 4)
    let template = AlertRule(symbol: "AAPL", source: .demo, metric: .movement, threshold: 3)
    let list = Watchlist(name: "Core", symbols: items.map(\.id))
    let batch = model.templateRules(template, list: list)
    #expect(batch.count == 2 && batch[0].id != batch[1].id)
    batch.forEach { model.alerts.save($0) }
    #expect(model.templateRules(template, list: list).isEmpty)
}

@Test @MainActor func scannerWatchlistUpgradeAndSleep() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let original = model.current
    model.watchlists.add(Array(universe.prefix(4)))
    model.watchlists.studioVisible = true
    model.watchlists.sidebar = true
    model.createScanner("Stocks", items: model.watchlists.items, list: model.watchlists.current.id)
    let tab = model.current
    model.editScan(tab) { spec in
        spec.badge = true
        spec.layout.widths["Price"] = 121
        spec.layout.filters = [ScanFilter(field: .price, test: .above, threshold: 1)]
        spec.layout.sort = "Price"
        spec.layout.fields = [.rsi,.price,.trend]
    }
    let spec = try #require(tab.scan)
    model.saveScanPreset("Focus", layout: spec.layout)
    await model.checkScans(at: .now)
    #expect(model.watchFeeds.count == 3)
    #expect(model.menuMatches == 4)
    #expect(model.includingWatchlist([model.store]).count == 4)
    model.watchlists.remove(universe[3].id)
    await model.checkScans(at: .now)
    #expect(tab.matches.count == 3 && model.watchFeeds.count == 2)
    model.willSleep()
    #expect(tab.matches.isEmpty && model.menuMatches == 0)
    model.didWake()
    await model.checkScans(at: .now)
    #expect(model.menuMatches == 3)
    model.duplicate(tab)
    #expect(model.current.scan?.badge == false)
    #expect(model.current.scan?.layout == spec.layout)
    model.select(tab)
    model.editScan(tab) { $0.overview = true }
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.current.scan?.layout == spec.layout && restored.current.scan?.overview == true)
    #expect(restored.scanPresets.first?.layout == spec.layout)
    #expect(restored.workspaces.first?.drawingID == original.drawingID)
    let first = try #require(restored.scanPresets.first)
    restored.deleteScanPreset(first.id)
    #expect(restored.scanPresets.isEmpty)
    model.select(original)
    model.watchlists.sidebar = false
    #expect(model.watchFeeds.count == 3)
    model.editScan(tab) { $0.badge = false }
    #expect(model.watchFeeds.isEmpty && model.menuMatches == nil)
}

@Test func scannerSixteenByFive() async throws {
    let engine = ScanEngine()
    let inputs = universe.enumerated().map { sample($0.element, request: $0.offset+1) }
    let cold = ContinuousClock.now
    let rows = await engine.rows(inputs, layout: ScanLayout())
    #expect(rows.count == 16)
    #expect(rows.allSatisfy { row in
        let candles = row.chart
        return candles.count >= 50 && candles.allSatisfy { $0.time.isMultiple(of: 900) } &&
            zip(candles, candles.dropFirst()).allSatisfy { $1.time > $0.time }
    })
    #expect(rows.allSatisfy { $0.alignment?.count == 5 })
    let start = ContinuousClock.now
    let count = await engine.calculations
    for _ in 0..<50 {
        let next = await engine.rows(inputs, layout: ScanLayout())
        #expect(next == rows)
    }
    let elapsed = start.duration(to: .now)
    #expect(await engine.calculations == count)
    print("Scanner 16 × 5 cold including Demo history", cold.duration(to: start), "50 cached scans", elapsed, "study calculations",count)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func scannerWindow() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    model.watchlists.studioVisible = true
    model.watchlists.add(universe)
    model.createScanner("US stocks", items: universe, list: model.watchlists.current.id)
    let tab = model.current
    await model.checkScans(at: .now)
    let window = NSWindow(contentRect: CGRect(x: 0,y: 0,width: 1300,height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = NSHostingView(rootView: Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}))
    window.contentView = view
    window.appearance = NSAppearance(named: .darkAqua)
    window.orderBack(nil)
    let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
    func capture(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(350))
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name))
    }
    try await capture("scanner-dark.png")
    func table(in host: NSView) -> NSTableView? {
        if let table = host as? NSTableView { return table }
        return host.subviews.lazy.compactMap { table(in: $0) }.first
    }
    let table = try #require(table(in: view))
    #expect(table.numberOfRows == 16)
    let column = try #require(table.tableColumns.first { $0.identifier.rawValue == "Price" })
    column.width = 129
    #expect(tab.scan?.layout.widths["Price"] == 129)
    table.delegate?.tableView?(table, didClick: column)
    #expect(tab.scan?.layout.sort == "Price")
    window.appearance = NSAppearance(named: .aqua)
    window.setContentSize(NSSize(width: 825, height: 490))
    model.watchlists.sidebar = true
    try await capture("scanner-small.png")
    model.watchlists.sidebar = false
    model.editScan(tab) { $0.overview = true }
    window.setContentSize(NSSize(width: 1300, height: 760))
    try await capture("scanner-grid.png")
    #expect(tab.matches.count == 16)
    var draft = try #require(tab.scan)
    draft.layout.filters = ScanFilter.reversals
    for kind in [ScannerView.Editor.filters, .columns, .trend, .alerts] {
        let editor = NSHostingView(rootView: ScanEditor(model: model, tab: tab, kind: kind, initial: draft)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = editor
        window.setContentSize(editor.fittingSize)
        try await Task.sleep(for: .milliseconds(90))
        editor.layoutSubtreeIfNeeded()
        #expect(editor.bounds.height >= 300 && editor.bounds.height <= 500)
        let bitmap = try #require(editor.bitmapImageRepForCachingDisplay(in: editor.bounds))
        editor.cacheDisplay(in: editor.bounds, to: bitmap)
        let name = "scanner-" + kind.rawValue.lowercased() + ".png"
        try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name))
    }
    model.openScanChart(universe[3], frame: .fourHours)
    let pane = try #require(tab.windows.first)
    #expect(pane.store.interval == .fourHours && pane.store.instrument.id == universe[3].id)
    model.closeWindow(pane)
    #expect(tab.windows.isEmpty)
}

@Test @MainActor func scannerLiveDataDisconnectAndReconnection() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let chart = ChartSetup(symbol: "AAPL", interval: .five, indicators: Indicators())
    let store = MarketStore(defaults: defaults, chart: chart)
    let input = sample()
    let now = input.now
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"), now: now)
    let old = store.requestID
    func tick(_ kind: String, _ value: Double? = nil, bars: [Candle]? = nil) {
        store.receive(BrokerEvent(id: store.requestID, kind: kind, value: value, bars: bars), now: now)
    }
    tick("history", bars: input.bars)
    tick("type", 1)
    tick("tradeTime",now.timeIntervalSince1970)
    tick("last",200)
    #expect(store.scanSample(at: now, hours: []).origin == nil)
    tick("bar",bars: [input.bars.last!])
    #expect(store.scanSample(at: now, hours: []).origin == .broker)
    #expect(store.scanSample(at: now.addingTimeInterval(95), hours: []).origin == nil)
    tick("type",3)
    #expect(store.scanSample(at: now, hours: []).origin == nil)
    store.receive(BrokerEvent(kind: "disconnect"), now: now)
    #expect(store.scanSample(at: now, hours: []).origin == nil)
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"), now: now)
    store.receive(BrokerEvent(id: old, kind: "last", value: 500), now: now)
    #expect(store.scanSample(at: now, hours: []).origin == nil)
    tick("history", bars: input.bars)
    tick("type", 1)
    tick("tradeTime",now.timeIntervalSince1970)
    tick("last",201)
    tick("bar",bars: [input.bars.last!])
    #expect(store.scanSample(at: now, hours: []).origin == .broker && store.price == 201)
    store.stop()
}

@Test @MainActor func scannerWaitsForFinalBrokerUpdateAtTheClose() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults, chart: ChartSetup(symbol: "AAPL", interval: .five, indicators: Indicators()))
    defer { store.stop() }
    let end = try Date("2026-12-30T18:00:00Z", strategy: .iso8601)
    let start = Int(end.timeIntervalSince1970) - 300
    func bar(_ time: Int, _ price: Double) -> Candle {
        Candle(time: time, open: 100, high: 110, low: 90, close: price, volume: 100)
    }
    let hours = (1...90).reversed().map { bar(start + 300 - $0 * 3600, 100) }
    let earlier = (1...200).reversed().map { bar(start - $0 * 300, 100) }
    let before = end.addingTimeInterval(-2)
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"), now: before)
    func send(_ kind: String, _ value: Double? = nil, bars: [Candle]? = nil, at date: Date) {
        store.receive(BrokerEvent(id: store.requestID, kind: kind, value: value, bars: bars), now: date)
    }
    send("history", bars: earlier + [bar(start, 90)], at: before)
    send("type", 1, at: before)
    send("tradeTime", before.timeIntervalSince1970, at: before)
    send("last", 90, at: before)
    send("bar", bars: [bar(start, 90)], at: before)
    let tab = Workspace(name: "Alignment", panes: [])
    var spec = ScanSpec(notifyEntry: false, notifyTrend: true)
    spec.layout.frames = [.five, .fifteen, .hour]
    tab.scan = spec
    func read(_ seconds: Double) async throws -> ScanRow {
        let now = end.addingTimeInterval(seconds)
        let sample = store.scanSample(at: now, hours: hours)
        let row = try #require(await tab.scanEngine.rows([sample], layout: spec.layout).first)
        #expect(row.origin == .broker)
        return row
    }
    let baseline = try await read(-1)
    try #require(baseline.alignment == [0, 0, 0])
    #expect(tab.scanEvents([baseline], at: before).isEmpty)
    send("last", 101, at: end)
    let pending = try await read(0.1)
    #expect(pending.values[.price] == 101)
    #expect(pending.candles == baseline.candles && pending.alignment == baseline.alignment)
    #expect(tab.scanEvents([pending], at: end).isEmpty)
    send("bar", bars: [bar(start, 100)], at: end.addingTimeInterval(3))
    let corrected = try await read(3)
    #expect(tab.scanEvents([corrected], at: end.addingTimeInterval(3)).isEmpty)
    send("bar", bars: [bar(start + 300, 110)], at: end.addingTimeInterval(6))
    let confirmed = try await read(6)
    #expect(confirmed.candles[.five] == start && confirmed.alignment == baseline.alignment)
    #expect(tab.scanEvents([confirmed], at: end.addingTimeInterval(6)).isEmpty)

    // At a break there may be no successor. A genuine change must still fire once.
    let update = end.addingTimeInterval(299)
    send("tradeTime", update.timeIntervalSince1970, at: update)
    send("last", 110, at: update)
    send("bar", bars: [bar(start + 300, 110)], at: update)
    let settled = try await read(310)
    #expect(settled.candles[.five] == start + 300)
    let hits = tab.scanEvents([settled], at: end.addingTimeInterval(310))
    #expect(hits.count == 1 && hits.first?.candleStart == start + 300)
    #expect(tab.scanEvents([settled], at: end.addingTimeInterval(312)).isEmpty)
}

@Test func scannerUsesChartBuckets() throws {
    func stamp(_ time: String) -> Int {
        Int(ISO8601DateFormatter().date(from: "2026-12-29T" + time + ":00Z")!.timeIntervalSince1970)
    }
    for (symbol, first, boundary) in [("MES", "23:00", "00:00"), ("EURUSD", "22:15", "00:00"), ("SPY", "09:00", "12:00")] {
        let item = try #require(Instrument.find(symbol))
        let hour = stamp(first)
        let input = ScanSample(item: item, request: 1, source: .five, bars: [], hours: [], price: nil,
                               previous: nil, status: "Live", origin: .broker, now: .now)
        var builder = input.builder(.fourHours)
        let firstBar = builder.put(Candle(time: hour, open: 100, high: 100, low: 100, close: 100, volume: 0))
        let bar = try #require(firstBar)
        #expect(bar.time == hour)
        let end = builder.closeTime(for: hour, hours: .extended, demo: false)
        #expect(end == stamp(boundary) + (boundary == "00:00" ? 86400 : 0))
        if symbol == "SPY" {
            var day = input.builder(.day)
            let firstDay = day.put(bar)
            let daily = try #require(firstDay)
            #expect(day.closeTime(for: daily.time, hours: .extended, demo: false) == stamp("01:00") + 86400)
        }
    }
}

@Test @MainActor func scannerOvernightCloseAndAlerts() async throws {
    // In December the 19:00 ET candle closes at 20:00. Trading resumes at 21:00.
    let close = Int(try Date("2026-12-30T01:00:00Z", strategy: .iso8601).timeIntervalSince1970)
    func bar(_ time: Int, _ price: Double) -> Candle {
        Candle(time: time, open: price, high: price, low: price, close: price, volume: 1)
    }
    let hours = (1...90).reversed().map { bar(close - $0 * 86400 - 3600, 100 + Double($0)) }
    let afternoon = stride(from: close - 3600, to: close, by: 300).map { bar($0, 100) }
    let night = stride(from: close + 3600, to: close + 3 * 3600, by: 300).map { bar($0, 300) }
    let engine = ScanEngine()
    let tab = Workspace(name: "Night", panes: [])
    var spec = ScanSpec(notifyEntry: true, notifyTrend: true)
    spec.layout.frames = [.fourHours, .day]
    spec.layout.frame = .fourHours
    spec.layout.filters = [ScanFilter(field: .rsi, frame: .fourHours, test: .above, threshold: 50)]
    tab.scan = spec
    func read(_ bars: [Candle]) async throws -> ScanRow {
        let last = try #require(bars.last)
        let input = ScanSample(item: universe[0], request: 1, source: .five, bars: bars, hours: hours,
                               price: last.close, previous: nil, status: "Live", origin: .broker,
                               now: Date(timeIntervalSince1970: Double(last.time + 300)))
        return try #require(await engine.rows([input], layout: spec.layout).first)
    }
    let settled = try await read(afternoon)
    #expect(settled.alignment == [-1, -1])
    #expect(tab.scanEvents([settled], at: .now).isEmpty)
    let forming = try await read(afternoon + night.dropLast())
    #expect(forming.studies == settled.studies)
    #expect(forming.candles == settled.candles)
    #expect(forming.alignment == settled.alignment)
    #expect(tab.scanEvents([forming], at: .now).isEmpty)
    let next = try await read(afternoon + night)
    #expect(next.studies[.day] == settled.studies[.day])
    #expect(next.chart.last?.volume == 24)
    #expect(next.alignment == [1, -1])
    let events = tab.scanEvents([next], at: .now)
    #expect(events.count == 1 && events.first?.candleStart == night.first?.time)
    #expect(tab.scanEvents([next], at: .now).isEmpty)
}

@Test func scannerOvernightBoundaries() throws {
    func bar(_ iso: String) throws -> Candle {
        let stamp = Int(try Date(iso, strategy: .iso8601).timeIntervalSince1970)
        return Candle(time: stamp, open: 100, high: 100, low: 100, close: 100, volume: 1)
    }
    let input = ScanSample(item: universe[0], request: 1, source: .five, bars: [], hours: [],
                           price: nil, previous: nil, status: "Live", origin: .broker, now: .now)
    for source in [Interval.five, .hour] {
        var day = input.builder(.day, from: source)
        var four = input.builder(.fourHours, from: source)
        let eve = try bar("2026-12-30T02:00:00Z")
        let midnight = try bar("2026-12-30T05:00:00Z")
        let daily = day.history([eve, midnight]).candles
        #expect(daily.count == 1 && daily.first?.time == midnight.time && daily.first?.volume == 2)
        let morning = try bar("2026-12-30T08:00:00Z")
        let premarket = try bar("2026-12-30T09:00:00Z")
        #expect(four.history([morning, premarket]).candles.map(\.time) == [morning.time])
        #expect(four.history([premarket]).candles.map(\.time) == [premarket.time])
    }
    var early = input.builder(.fourHours)
    let before = try bar("2026-11-27T21:55:00Z")
    let after = try bar("2026-11-27T22:00:00Z")
    let shortened = early.history([before, after]).candles
    #expect(shortened.count == 2 && shortened.last?.time == after.time)
    var days = input.builder(.day)
    let monday = try bar("2026-11-30T05:00:00Z")
    #expect(days.history([before, after]).candles.last?.time == monday.time)
    let summerClose = try bar("2026-07-14T00:00:00Z")
    let summerMidnight = try bar("2026-07-14T04:00:00Z")
    #expect(days.history([summerClose]).candles.first?.time == summerMidnight.time)
    let vw = try #require(Instrument.find("IBIS:VOW3"))
    var europe = BarBuilder(vw, .day, simulate: false, historySource: .five)
    europe.nativeExtended = true
    let auction = try bar("2026-12-29T16:25:00Z")
    let late = try bar("2026-12-29T16:30:00Z")
    #expect(europe.history([auction, late]).candles.map(\.volume) == [1])
}

@Test func scannerSparseOvernightCandles() throws {
    let reopen = Int(try Date("2026-12-30T02:00:00Z", strategy: .iso8601).timeIntervalSince1970)
    let input = ScanSample(item: universe[0], request: 1, source: .five, bars: [], hours: [],
                           price: nil, previous: nil, status: "Live", origin: .broker, now: .now)
    var builder = input.builder(.fourHours)
    let first = Candle(time: reopen + 6000, open: 100, high: 101, low: 99, close: 100, volume: 5)
    let late = builder.put(first)
    #expect(late?.time == reopen)
    #expect(late?.coveredUntil == reopen)
    // IBKR may carry the entire previous range forward on zero volume.
    let empty = Candle(time: reopen + 7200, open: 110, high: 111, low: 109, close: 110, volume: 0)
    let trade = Candle(time: empty.time + 300, open: 95, high: 98, low: 94, close: 97, volume: 7)
    for frame in [Interval.fourHours, .day] {
        var study = input.builder(frame)
        _ = study.put(empty)
        _ = study.put(trade)
        let updated = study.put(trade)
        #expect(updated?.open == 95 && updated?.high == 98 && updated?.volume == 7)
        if frame == .fourHours { #expect(updated?.coveredUntil == trade.time + 300) }
    }
}

@Test @MainActor func scannerSharesSixteenFeedsWithSixtyFourRules() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    model.createScanner("Shared", items: universe)
    model.editScan(model.current) { $0.badge = true; $0.notifyTrend = true }
    for item in universe {
        for up in [false, true] {
            model.alerts.save(AlertRule(symbol: item.id, source: .demo, upward: up, threshold: up ? 100000 : 1, repeating: true))
            let spec = SignalAlert(kind: up ? .rsiHigh : .rsiLow, interval: .five, hours: .extended,
                                   indicators: Indicators(), strategy: StrategyConfiguration(), preset: "Demo")
            model.alerts.save(AlertRule(symbol: item.id, source: .demo, metric: .indicator,
                                        threshold: 0, repeating: true, signal: spec))
        }
    }
    let feeds = model.scanStores(model.current)
    #expect(feeds.count == 16 && Set(feeds.map(\.requestID)).count == 16)
    #expect(model.watchFeeds.count == 15 && model.signalFeeds.isEmpty && model.alerts.rules.count == 64)
    await model.checkScans(at: .now)
    #expect(model.menuMatches == 16 && model.current.readings.allSatisfy { $0.alignment?.count == 5 })
    let start = ContinuousClock.now
    let cpu = clock()
    for _ in 0..<20 {
        await model.checkScans(at: .now)
        await model.checkSignals(at: .now)
    }
    let used = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print("Scanner 16 × 5 with 64 rules, 20 checks", start.duration(to: .now),
          "CPU seconds", used, "test process peak MiB", usage.ru_maxrss / 1048576)
    #expect(model.scanStores(model.current).map(\.requestID) == feeds.map(\.requestID))
    model.willSleep()
    #expect(model.menuMatches == 0)
    model.didWake()
    await model.checkScans(at: .now)
    #expect(model.menuMatches == 16 && model.alerts.history.isEmpty)
    #expect(model.watchFeeds.count == 15 && model.signalFeeds.isEmpty)
}

@Test @MainActor func scannerOnlyReusesOverlappingHourlyHistory() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
    let store = MarketStore(defaults: defaults, chart: ChartSetup(symbol: "AAPL", interval: .five, indicators: Indicators()))
    defer { store.stop() }
    let input = sample()
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"), now: input.now)
    store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: input.bars), now: input.now)
    let cache = HistoryCache(directory: root)
    store.historyCache = cache
    func key(_ frame: Interval) -> HistorySource.Key {
        HistorySource.Key(provider: "fixture", listing: "AAPL", contract: "AAPL", interval: frame)
    }
    store.historySource = HistorySource(key: key(.five)) { _ in [] }
    let boundary = try #require(input.bars.first?.time)
    var demo = Demo(input.item, .hour)
    let bars = demo.history(at: Date(timeIntervalSince1970: Double(boundary)), close: 200, minimumCount: 2200, before: true)
    await cache.write(Array(bars.dropLast()), for: key(.hour), before: boundary - 3600)
    #expect(await store.cachedScanHours(at: input.now) == nil)
    await cache.write(bars, for: key(.hour), before: boundary)
    #expect(await store.cachedScanHours(at: input.now) == bars)
}
