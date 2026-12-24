import AppKit
import SwiftUI
import Testing
@testable import Iris

private let stocks = "AAPL MSFT NVDA AMZN META GOOGL AMD TSLA NFLX JPM DIS AVGO QQQ SPY TSM COST"
    .split(separator: " ").compactMap { Instrument.find(String($0)) }

@Test func overviewGeometry() {
    let size = CGSize(width: 1160, height: 605)
    for (count, columns, rows) in [(1, 1, 1), (4, 2, 2), (6, 3, 2), (9, 3, 3), (12, 4, 3), (16, 4, 4)] {
        let layout = OverviewLayout(count: count, size: size)
        #expect(layout.columns == columns)
        #expect((layout.height + 1) * CGFloat(rows) <= size.height + 1)
    }
    let small = OverviewLayout(count: 16, size: CGSize(width: 825, height: 360))
    #expect(small.columns == 3 && small.height == 136)
    #expect(small.destination(CGPoint(x: 350, y: 145), count: 16) == 4)
    #expect(small.destination(CGPoint(x: 350, y: 700), count: 16) == nil)
    #expect(small.destination(CGPoint(x: -1, y: 0), count: 16) == nil)
}

@Test @MainActor func overviewSharedControlsAndRestoration() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let original = model.current
    let originalSetup = original.selected.setup
    let xetra = try #require(Instrument.find("IBIS:SAP"))
    let adr = try #require(Instrument.find("SAP"))
    for stock in [xetra, adr] + Array(stocks.prefix(2)) { model.settings.toggleFavorite(stock.id) }
    let favorites = model.settings.favorites.compactMap { Instrument.find($0) }
    model.createOverview("Stocks", instruments: favorites + [adr])
    let workspace = model.current
    #expect(workspace.visible.count == 4 && workspace.panes.map { $0.store.instrument.id } == model.settings.favorites)
    #expect(workspace.panes.allSatisfy { $0.store.simulation == nil && $0.store.presets.current.count == 1 })
    model.focus(1)
    model.addWindow()
    let detail = try #require(workspace.windows.first)
    let selected = workspace.selected
    model.store.select(adr, .hour)
    model.store.chartHours = .regular
    model.store.presets.current.hull = true
    model.store.presets.current.averages[0].length = 33
    model.store.presets.current.volume = true
    model.updateOverview(line: true, bars: 92)
    model.addTickers([adr, stocks[2], stocks[2], stocks[3]])
    #expect(workspace.panes.count == 6)
    #expect(workspace.panes.allSatisfy {
        $0.store.interval == .hour && $0.store.chartHours == .regular &&
        $0.store.presets.current == selected.store.presets.current
    })
    #expect(detail.store.instrument == adr && detail.store.interval == .fifteen && !detail.store.presets.current.hull)
    #expect(original.selected.setup.indicators == originalSetup.indicators)
    let first = workspace.panes[0]
    model.moveTile(selected, to: 4)
    model.removeTile(first)
    #expect(model.store === selected.store && workspace.focus == 3)
    let before = workspace.panes.map { $0.store.instrument.id }
    model.store.select(stocks[5], .hour)
    #expect(workspace.panes.enumerated().allSatisfy { i, pane in i == 3 || pane.store.instrument.id == before[i] })
    model.duplicate(workspace)
    #expect(model.current.overview == workspace.overview && model.current.panes.count == 5)
    model.store.presets.current.hull = false
    #expect(workspace.selected.store.presets.current.hull)
    model.select(workspace)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.current.overview == OverviewOptions(line: true, bars: 92))
    #expect(restored.current.focus == 3 && restored.store.instrument == stocks[5])
    #expect(restored.current.panes.map { $0.store.instrument.id } == workspace.panes.map { $0.store.instrument.id })
    #expect(restored.current.panes.allSatisfy { $0.store.isOverview && $0.store.presets.current.hull })
    #expect(restored.current.windows.first?.store.isOverview == false)
    #expect(restored.workspaces.first?.overview == nil)
}

@Test @MainActor func overviewRetiresChartRequests() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults) { _, _, callback in callback(BrokerEvent(kind: "ready")) }
    defer { model.stop() }
    model.connect(host: .tws, port: 7497)
    model.createOverview("Test", instruments: Array(stocks.prefix(4)))
    let old = model.current.panes.map { $0.store.requestID }
    model.store.select(model.store.instrument, .five)
    model.removeTile(model.current.panes[1])
    for id in old { model.receive(BrokerEvent(id: id, kind: "last", value: 42)) }
    #expect(model.current.panes.allSatisfy { $0.store.price == nil })
    let last = try #require(model.current.panes.last?.store)
    model.receive(BrokerEvent(id: last.requestID, kind: "last", value: 123))
    #expect(last.price == 123 && model.store.price == nil)
    model.cycle(-1)
    model.receive(BrokerEvent(id: last.requestID, kind: "last", value: 99))
    #expect(last.price == 123 && model.store.price == nil)
}

@Test @MainActor func overviewSyncUsesTimeWithEvenlySpacedCandles() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    model.createOverview("Compare", instruments: Array(stocks.prefix(2)))
    let workspace = model.current
    let a = workspace.panes[0].plot, b = workspace.panes[1].plot
    let start = 1_798_000_200
    func bar(_ i: Int) -> Candle {
        Candle(time: start + 900 * i, open: 100, high: 102, low: 98, close: 101, volume: 1)
    }
    func configure(_ pane: ChartPane, _ series: [Candle]) {
        let store = pane.store
        store.beginConnection()
        store.receive(BrokerEvent(kind: "ready"))
        store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: series))
        pane.plot.frame = NSRect(x: 0, y: 0, width: 360, height: 190)
        pane.plot.configure(store.chartBars.displayed, price: nil, instrument: store.instrument, interval: store.interval,
                            compact: true, dark: false, indicators: store.presets.current, overview: workspace.overview)
    }
    configure(workspace.panes[0], (0..<120).map(bar))
    configure(workspace.panes[1], (10..<119).filter { $0 != 100 }.map(bar))
    #expect(workspace.overview?.sync != true)
    model.updateOverview(sync: true)
    let spacing = b.port.spacing
    #expect(abs(b.x(90) - b.x(89) - spacing) < 0.001)
    #expect(abs(a.x(101) - a.x(99) - 2 * a.port.spacing) < 0.001)
    a.pan(0, to: CGPoint(x: a.x(100), y: 50))
    #expect(a.hoveredIndex == 100 && b.hoveredIndex == nil)
    let firstLevel = try #require(workspace.timeline.level)
    #expect(b.crosshairY(for: firstLevel, top: 250, range: 40) == 50)
    a.pan(0, to: CGPoint(x: a.x(100), y: 110))
    let moved = try #require(workspace.timeline.level)
    #expect(workspace.timeline.cursor == bar(100).time && moved != firstLevel)
    #expect(b.crosshairY(for: moved, top: 250, range: 40) == 110)
    a.pan(0, to: CGPoint(x: a.x(119), y: 50))
    #expect(a.hoveredIndex == 119 && b.hoveredIndex == nil)
    b.pan(0, to: CGPoint(x: b.x(90), y: 50))
    #expect(a.hoveredIndex == 101 && b.hoveredIndex == 90)
    workspace.timeline.hover(nil, from: a)
    #expect(workspace.timeline.cursor == bar(101).time)
    workspace.timeline.hover(nil, from: b)
    #expect(workspace.timeline.cursor == nil && workspace.timeline.level == nil)
    b.zoom(1.5, at: b.x(90))
    b.pan(42)
    #expect(a.port.offset > 0 && b.port.offset > 0 && a.port.tileBars == b.port.tileBars)
    #expect(a.rightEdgeTime == b.rightEdgeTime)
    #expect(abs(b.x(90) - b.x(89) - b.port.spacing) < 0.001)
    a.scroll(at: CGPoint(x: 330, y: 80), dx: 0, dy: 3, precise: false)
    #expect(b.port.priceSpan == a.port.priceSpan && b.port.priceSpan < 1)
    let old = a.x(101)
    configure(workspace.panes[0], (-8...120).map(bar))
    a.link(workspace.timeline)
    #expect(abs(a.x(109) - old) < 0.001 && abs(b.x(90) - old) < 0.001)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.current.overview?.sync == true && restored.workspaces.first?.overview == nil)
    model.updateOverview(sync: false)
    let prior = b.port.offset
    a.pan(40)
    #expect(b.port.offset == prior && a.port.offset != prior)
    #expect(OverviewTimeline.key(1704063600, daily: true) == OverviewTimeline.key(1704088800, daily: true))
    #expect(OverviewTimeline.key(1704063600, daily: false) != OverviewTimeline.key(1704088800, daily: false))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func overviewSixteenCharts() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let creation = ContinuousClock().measure { model.createOverview("US stocks", instruments: stocks) }
    try #require(model.current.panes.count == 16)
    let size = CGSize(width: 1160, height: 735)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = NSHostingView(rootView: Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}))
    window.contentView = view
    window.appearance = NSAppearance(named: .darkAqua)
    window.orderBack(nil)
    let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
    func capture(_ name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name))
    }
    try await Task.sleep(for: .milliseconds(350))
    try capture("overview.png")
    let plots = model.current.panes.map(\.plot)
    try #require(plots.allSatisfy { $0.window === window && $0.bounds.width > 200 && $0.bounds.height > 70 })
    #expect(plots.allSatisfy { $0.countdown != nil })
    #expect(plots.allSatisfy { $0.priceLines.map(\.title) == ["EMA 20"] })
    let bitmaps = try plots.map { try #require($0.bitmapImageRepForCachingDisplay(in: $0.bounds)) }
    func redraw() -> Duration {
        ContinuousClock().measure {
            for _ in 0..<50 {
                for (i, plot) in plots.enumerated() {
                    plot.needsDisplay = true
                    plot.cacheDisplay(in: plot.bounds, to: bitmaps[i])
                }
            }
        }
    }
    let candles = redraw()
    let tile = plots[0]
    let original = tile.port
    let center = CGPoint(x: 80, y: 40)
    #expect(tile.containsPlot(center))
    #expect(!tile.containsPlot(CGPoint(x: tile.bounds.maxX - 10, y: 40)))
    #expect(!tile.containsPlot(CGPoint(x: 80, y: tile.bounds.maxY - 5)))
    tile.scroll(at: center, dx: 0, dy: 3, precise: false)
    tile.scroll(at: center, dx: 60, dy: 0, precise: true)
    tile.scroll(at: CGPoint(x: tile.bounds.maxX - 20, y: 30), dx: 0, dy: 3, precise: false)
    try capture("overview-zoom.png")
    #expect(tile.port.offset > 0 && tile.port.spacing > original.spacing && tile.port.priceSpan < 1)
    #expect(plots.dropFirst().allSatisfy { $0.port.tileBars == nil && $0.port.offset == 0 && $0.port.priceSpan == 1 })
    model.updateOverview(bars: OverviewOptions().bars)
    #expect(tile.port.offset == 0 && tile.port.tileBars == nil && tile.port.priceSpan == 1)
    model.updateOverview(sync: true)
    try await Task.sleep(for: .milliseconds(150))
    tile.pan(18, to: center)
    try capture("overview-sync.png")
    let synced = redraw()
    #expect(plots.allSatisfy { $0.hoveredIndex != nil && abs($0.port.offset - tile.port.offset) < 0.001 })
    #expect(plots.allSatisfy { $0.hoveredIndex == tile.hoveredIndex })
    print("Overview 16 synchronized charts with crosshairs, 50 full-grid redraws \(synced)")
    model.updateOverview(sync: false)
    model.updateOverview(line: true, bars: 80)
    model.store.presets.current.volume = true
    model.store.presets.current.hull = true
    model.store.presets.current.vwap = true
    window.appearance = NSAppearance(named: .aqua)
    try await Task.sleep(for: .milliseconds(250))
    try capture("overview-lines.png")
    #expect(plots.allSatisfy { $0.priceLines.count == 3 && $0.overview?.line == true && $0.indicators.volume })
    let lines = redraw()
    let interval = ContinuousClock().measure { model.store.select(model.store.instrument, .five) }
    print("Overview 16 demo creation \(creation), timeframe \(interval), tile \(bitmaps[0].pixelsWide)x\(bitmaps[0].pixelsHigh), 50 full-grid redraws candles \(candles), lines with overlays \(lines)")
    let board = model.current
    model.cycle(-1)
    try await Task.sleep(for: .milliseconds(200))
    #expect(model.current.selected.plot.window === window)
    model.select(board)
    try await Task.sleep(for: .milliseconds(250))
    #expect(plots.allSatisfy { $0.window === window })
    model.focus(6)
    model.current.maximized = true
    try await Task.sleep(for: .milliseconds(160))
    #expect(plots[6].bounds.width > 1000)
    model.current.maximized = false
    window.setContentSize(CGSize(width: 825, height: 490))
    try await Task.sleep(for: .milliseconds(180))
    try capture("overview-small.png")
    #expect(plots[0].bounds.width > 200 && plots[0].bounds.height > 70)
}

@Test @MainActor func analysisCrosshairSyncAcrossIntervalsAndLayouts() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let workspace = model.current
    model.setLayout(.grid)
    let plots = workspace.panes.map(\.plot)
    let start = 1_798_012_800 // UTC hour boundary.
    let instrument = stocks[0]
    func configure(_ i: Int, _ frame: Interval, _ times: [Int], listing: Instrument? = nil) {
        let bars = times.map { Candle(time: $0, open: 100, high: 102, low: 98, close: 101, volume: 1) }
        plots[i].frame = NSRect(x: 0, y: 0, width: 500, height: 240)
        plots[i].configure(bars, price: nil, instrument: listing ?? instrument, interval: frame,
                           compact: true, dark: false, indicators: Indicators())
    }
    configure(0, .fifteen, (0..<40).map { start + $0 * 900 })
    configure(1, .hour, (0..<10).filter { $0 != 7 }.map { start + $0 * 3600 })
    configure(2, .five, (0..<120).map { start + $0 * 300 })
    configure(3, .hour, (0..<10).map { start + $0 * 3600 })
    #expect(!workspace.syncEnabled)
    model.setCrosshairSync(true)
    #expect(workspace.syncEnabled)
    plots[0].pan(0, to: CGPoint(x: plots[0].x(33), y: 100))
    #expect(workspace.timeline.cursor == start + 33 * 900)
    #expect(plots[1].hoveredIndex == 7) // Contains the source timestamp.
    #expect(plots[2].hoveredIndex == 99)
    #expect(plots[3].hoveredIndex == 8)
    let level = try #require(workspace.timeline.level)
    let price = try #require(level.price)
    let targetPlot = plots[1]
    let y = try #require(targetPlot.crosshairY(for: level, top: price + 1, range: 4))
    let quarter = OverviewTimeline.Level(pane: nil, fraction: 0.25, instrumentID: stocks[1].id, price: nil)
    #expect(y == targetPlot.crosshairY(for: quarter, top: 200, range: 40))
    let outside = try #require(targetPlot.crosshairY(for: level, top: price - 1, range: 4))
    #expect(outside < y)
    plots[0].pan(0, to: CGPoint(x: plots[0].x(33), y: 190))
    #expect(workspace.timeline.level?.pane == .rsi)
    plots[0].pan(0, to: CGPoint(x: plots[0].x(29), y: 100))
    #expect(plots[1].hoveredIndex == nil)
    #expect(plots[3].hoveredIndex == 7)
    let xetra = try #require(Instrument.find("IBIS:VOW3"))
    configure(2, .day, [Interval.day.calendarStart(start, zone: instrument.zone)])
    configure(3, .day, [Interval.day.calendarStart(start, zone: xetra.zone)], listing: xetra)
    plots[0].pan(0, to: CGPoint(x: plots[0].x(33), y: 100))
    #expect(plots[2].hoveredIndex == 0 && plots[3].hoveredIndex == 0)
    plots[3].pan(0, to: CGPoint(x: plots[3].x(0), y: 100))
    #expect(workspace.timeline.cursorIsDate && plots[0].hoveredIndex == 0 && plots[1].hoveredIndex == 0)
    #expect(plots[2].hoveredIndex == 0)
    let peer = plots[1].port
    plots[0].zoom(1.5)
    plots[0].pan(25)
    #expect(plots[1].port.offset == peer.offset && plots[1].port.spacing == peer.spacing)
    model.setLayout(.columns)
    plots[0].pan(0, to: CGPoint(x: plots[0].x(36), y: 100))
    #expect(plots[2].hoveredIndex == nil && plots[3].hoveredIndex == nil)
    model.setLayout(.single)
    #expect(!workspace.syncEnabled && workspace.timeline.cursor == nil)
    model.setLayout(.rows)
    #expect(workspace.syncEnabled)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.current.syncEnabled && restored.current.layout == .rows)
    model.setCrosshairSync(false)
    #expect(!workspace.syncEnabled && workspace.timeline.cursor == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func overviewSparseFourHourPreview() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let xetra = try #require(Instrument.find("IBIS:VOW3"))
    let ndaq = try #require(Instrument.find("NDAQ"))
    model.createOverview("Mixed sessions", instruments: [stocks[0], ndaq, xetra])
    model.store.select(model.store.instrument, .fourHours)
    model.store.presets.current.hull = true
    let workspace = model.current
    let start = 1_793_577_600 // Monday, 2 November 2026, UTC.
    for (i, pane) in workspace.panes.enumerated() {
        let store = pane.store
        var bars = [Candle]()
        for day in 0..<45 where day % 7 < 5 {
            // Different session openings and a sparse extended-hours feed.
            let minutes = i == 2 ? Array(stride(from: 450, through: 1320, by: 30)) :
                i == 1 && day % 2 == 0 ? [720, 960, 1200] : [480, 720, 960, 1200]
            for minute in minutes {
                let t = start + day * 86400 + minute * 60
                let p = 100 + Double(day) * 0.6 + sin(Double(minute) / 120) + Double(i) * 2
                bars.append(Candle(time: t, open: p, high: p + 1.2, low: p - 0.8, close: p + 0.5, volume: 100))
            }
        }
        store.beginConnection()
        store.receive(BrokerEvent(kind: "ready"))
        store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: bars))
    }
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1160, height: 735),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = NSHostingView(rootView: Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}))
    window.contentView = view
    window.appearance = NSAppearance(named: .aqua)
    window.orderBack(nil)
    try await Task.sleep(for: .milliseconds(300))
    model.setCrosshairSync(true)
    try await Task.sleep(for: .milliseconds(150))
    let source = workspace.panes[0]
    let sparse = workspace.panes[1]
    let bars = source.store.chartBars.displayed
    let i = try #require(bars.lastIndex { bar in
        !sparse.store.chartBars.displayed.contains { $0.time == bar.time }
    })
    let plot = source.plot
    plot.pan(0, to: CGPoint(x: plot.x(i), y: 50))
    #expect(plot.hoveredIndex == i)
    #expect(sparse.plot.hoveredIndex == nil)
    for pane in workspace.panes {
        let plot = pane.plot
        let last = pane.store.chartBars.displayed.count - 1
        #expect(abs(plot.x(last) - plot.x(last - 1) - plot.port.spacing) < 0.001)
        #expect(plot.priceLines.count == 2)
    }
    let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRIS_UI_DIR"]))
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("overview-sparse-4h.png"))

    model.select(model.workspaces[0])
    model.setLayout(.columns)
    let analysis = model.current
    for (i, pane) in analysis.visible.enumerated() {
        let frame: Interval = i == 0 ? .fifteen : .hour
        let store = pane.store
        store.select(stocks[0], frame)
        store.beginConnection()
        store.receive(BrokerEvent(kind: "ready"))
        let bars = (0..<(i == 0 ? 40 : 10)).map { j in
            let price = 100 + sin(Double(j) / 4) + Double(j) / 10
            return Candle(time: start + 12 * 3600 + j * frame.seconds, open: price, high: price + 1,
                          low: price - 1, close: price + 0.3, volume: 100)
        }
        store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: bars))
    }
    try await Task.sleep(for: .milliseconds(200))
    model.setCrosshairSync(true)
    try await Task.sleep(for: .milliseconds(150))
    let left = analysis.panes[0].plot
    let right = analysis.panes[1].plot
    left.pan(0, to: CGPoint(x: left.x(33), y: 200))
    #expect(left.hoveredIndex == 33 && right.hoveredIndex == 8)
    view.layoutSubtreeIfNeeded()
    let analysisBitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: analysisBitmap)
    try analysisBitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("analysis-crosshair.png"))

    // The short preview has no RSI yet. Adding older candles warms up the
    // same ten hourly bars without changing their prices or timestamps.
    let store = analysis.panes[1].store
    let recent = store.chartBars.displayed
    let first = try #require(recent.first)
    let settings = store.presets.current.settings
    #expect(settings.calculate(recent).allSatisfy { $0 == nil })
    let earlier = (1...30).reversed().map { i in
        let price = first.open - Double(i) / 10
        return Candle(time: first.time - i * 3600, open: price, high: price + 1,
                      low: price - 1, close: price + 0.3, volume: 100)
    }
    store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: earlier + recent))
    try await Task.sleep(for: .milliseconds(150))
    #expect(settings.calculate(store.chartBars.displayed).suffix(recent.count).allSatisfy { $0 != nil })
    view.cacheDisplay(in: view.bounds, to: analysisBitmap)
    try analysisBitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("analysis-rsi-loaded.png"))
}
