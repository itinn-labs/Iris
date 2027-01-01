import AppKit
import SwiftUI
import Testing
@testable import Iris

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func oscillatorPaneGestures() throws {
    _ = NSApplication.shared
    let chart = CandlePlot(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
    let window = NSWindow(contentRect: chart.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = chart
    defer { window.close() }
    let instrument = Instrument.catalog[0]
    var demo = Demo(instrument, .fifteen)
    let data = demo.history(at: .now, close: instrument.demoPrice)
    var indicators = Indicators()
    indicators.waveTrend = true
    indicators.rsi = true
    func configure() {
        chart.configure(data, price: nil, instrument: instrument, interval: .fifteen, compact: false,
                        dark: true, indicators: indicators)
    }
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: chart.convert(CGPoint(x: x, y: y), to: nil),
                                       modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
    }
    func drag(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat) throws {
        chart.mouseDown(with: try mouse(.leftMouseDown, x, y))
        chart.mouseDragged(with: try mouse(.leftMouseDragged, x + dx, y + dy))
        chart.mouseUp(with: try mouse(.leftMouseUp, x + dx, y + dy))
    }
    configure()
    let original = chart.priceBottom, wave = chart.waveStart
    try drag(400, original, 23, -80)
    #expect(abs(chart.priceBottom - original + 80) < 0.001 && chart.waveStart == wave)
    try drag(400, wave, 29, -36)
    #expect(abs(chart.priceBottom - original + 80) < 0.001 && abs(chart.waveStart - wave + 36) < 0.001)
    #expect(chart.port.offset == 0)
    let rsiY = chart.priceBottom + 60, waveY = chart.waveStart + 70
    chart.scroll(at: CGPoint(x: 860, y: rsiY), dx: 0, dy: 5, precise: false)
    let first = try #require(chart.port.paneScales[.rsi])
    #expect(first.span < 100 && chart.port.paneScales[.wave] == nil)
    try drag(330, rsiY, 20, 15)
    let moved = try #require(chart.port.paneScales[.rsi])
    #expect(moved.center > first.center && moved.span == first.span && chart.port.offset > 0)
    try drag(860, waveY, 0, -70)
    let second = try #require(chart.port.paneScales[.wave])
    #expect(second.span < 160 && chart.port.paneScales[.rsi] == moved)
    try drag(330, waveY, 12, -20)
    #expect(try #require(chart.port.paneScales[.wave]).center < second.center)
    #expect(chart.port.priceSpan == 1 && chart.port.priceOffset == 0)
    chart.scroll(at: CGPoint(x: 400, y: waveY), dx: 0, dy: 3, precise: false)
    #expect(chart.port.spacing > 10)
    configure()
    let bitmap = try #require(chart.bitmapImageRepForCachingDisplay(in: chart.bounds))
    chart.cacheDisplay(in: chart.bounds, to: bitmap)
    let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
    try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("panes.png"))
    chart.mouseDown(with: try mouse(.leftMouseDown, 860, waveY, clicks: 2))
    #expect(chart.port.paneScales[.wave] == nil && chart.port.paneScales[.rsi] == moved)
    try drag(260, chart.priceBottom, 0, -500)
    #expect(chart.priceBottom >= 90)
    chart.mouseDown(with: try mouse(.leftMouseDown, 260, chart.priceBottom, clicks: 2))
    #expect(chart.priceBottom == original && chart.waveStart == wave)
    indicators.movePane(.wave, by: -1)
    configure()
    #expect(chart.waveStart == chart.priceBottom)
    #expect(abs(chart.priceBottom - original) < 0.001)
    #expect(chart.port.paneScales[.rsi] == moved)
    chart.scroll(at: CGPoint(x: 860, y: chart.waveStart + 45), dx: 0, dy: 5, precise: false)
    #expect(chart.port.paneScales[.wave] != nil && chart.port.paneScales[.rsi] == moved)
    try drag(400, wave, 0, -22)
    let resized = try #require(chart.port.paneHeights[.rsi])
    #expect(resized > (try #require(chart.port.paneHeights[.wave])))
    #expect(abs(chart.priceBottom - original) < 0.001)
    chart.cacheDisplay(in: chart.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("panes-reordered.png"))
    chart.reset()
    #expect(chart.port.paneScales.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func chartCursorStaysInsidePlot() throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close(); NSCursor.arrow.set() }
    let chart = CandlePlot(frame: CGRect(x: 0, y: 50, width: 800, height: 440))
    let content = try #require(window.contentView)
    content.addSubview(chart)
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let store = model.store
    let bars = store.series.candles
    chart.drawing.attach(to: chart, layer: model.drawingLayer(store.instrument))
    chart.configure(bars, price: nil, instrument: store.instrument, interval: store.interval,
                    compact: false, dark: false, indicators: Indicators())
    #expect(window.makeFirstResponder(chart))
    func event(_ point: CGPoint, _ type: NSEvent.EventType = .mouseMoved) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: chart.convert(point, to: nil), modifierFlags: [],
                                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                        eventNumber: 1, clickCount: 1, pressure: 1))
    }
    let plot = CGPoint(x: 380, y: 145)
    let toolbar = CGPoint(x: 380, y: -50)
    let price = CGPoint(x: 760, y: 145)
    let time = CGPoint(x: 300, y: 420)
    chart.mouseMoved(with: try event(plot))
    #expect(NSCursor.current == .crosshair)
    chart.mouseExited(with: try event(toolbar))
    #expect(NSCursor.current == .arrow)
    // The first responder can still receive moves outside its own tracking area.
    for outside in [toolbar, CGPoint(x: 830, y: 145), CGPoint(x: 300, y: 460)] {
        NSCursor.arrow.set()
        chart.mouseMoved(with: try event(outside))
        #expect(NSCursor.current == .arrow)
    }
    NSCursor.iBeam.set()
    chart.cursorUpdate(with: try event(toolbar))
    #expect(NSCursor.current == .iBeam)
    chart.mouseMoved(with: try event(price))
    #expect(NSCursor.current == .resizeUpDown)
    chart.mouseMoved(with: try event(time))
    #expect(NSCursor.current == .resizeLeftRight)
    chart.mouseMoved(with: try event(CGPoint(x: price.x, y: 350)))
    #expect(NSCursor.current == .resizeUpDown)
    chart.mouseMoved(with: try event(CGPoint(x: plot.x, y: chart.priceBottom)))
    #expect(NSCursor.current == .resizeUpDown)
    let button = NSButton(frame: chart.convert(CGRect(x: 300, y: 120, width: 160, height: 50), to: content))
    content.addSubview(button)
    NSCursor.arrow.set()
    chart.mouseMoved(with: try event(plot))
    #expect(NSCursor.current == .arrow)
    button.removeFromSuperview()
    chart.mouseMoved(with: try event(plot))
    #expect(NSCursor.current == .crosshair)
    chart.mouseDown(with: try event(plot, .leftMouseDown))
    chart.mouseDragged(with: try event(toolbar, .leftMouseDragged))
    #expect(NSCursor.current == .closedHand)
    chart.mouseUp(with: try event(toolbar, .leftMouseUp))
    #expect(NSCursor.current == .arrow)
    chart.mouseMoved(with: try event(time))
    chart.mouseDown(with: try event(time, .leftMouseDown))
    chart.mouseDragged(with: try event(plot, .leftMouseDragged))
    #expect(NSCursor.current == .resizeLeftRight)
    chart.mouseUp(with: try event(plot, .leftMouseUp))
    #expect(NSCursor.current == .crosshair)
    NSCursor.iBeam.set()
    chart.mouseExited(with: try event(toolbar))
    #expect(NSCursor.current == .iBeam)
    // AppKit can enter the new pane before delivering the old pane's exit.
    let sibling = CandlePlot(frame: CGRect(x: 0, y: 490, width: 800, height: 110))
    sibling.configure(bars, price: nil, instrument: store.instrument, interval: store.interval,
                      compact: true, dark: false, indicators: Indicators())
    content.addSubview(sibling)
    chart.mouseMoved(with: try event(plot))
    let siblingPlot = chart.convert(CGPoint(x: plot.x, y: sibling.priceBottom - 10), from: sibling)
    sibling.mouseMoved(with: try event(siblingPlot))
    chart.mouseExited(with: try event(toolbar))
    #expect(NSCursor.current == .crosshair)
    sibling.mouseMoved(with: try event(chart.convert(CGPoint(x: plot.x, y: sibling.priceBottom), from: sibling)))
    #expect(NSCursor.current == .resizeUpDown)
    sibling.removeFromSuperview()
    chart.mouseMoved(with: try event(plot))
    // A popover has a separate window. The underlying hit test still returns the plot.
    window.center()
    window.orderBack(nil)
    let screen = window.convertPoint(toScreen: chart.convert(plot, to: nil))
    let popover = NSPanel(contentRect: CGRect(x: screen.x-60, y: screen.y-60, width: 120, height: 120),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    popover.isReleasedWhenClosed = false
    window.addChildWindow(popover, ordered: .above)
    defer { window.removeChildWindow(popover); popover.close() }
    chart.mouseMoved(with: try event(plot))
    #expect(NSCursor.current == .arrow)
    #expect(chart.hoveredIndex == nil)
    NSCursor.iBeam.set()
    chart.cursorUpdate(with: try event(plot))
    #expect(NSCursor.current == .iBeam)
    NSCursor.arrow.set()
    window.orderOut(nil)
    chart.mouseMoved(with: try event(plot))
    #expect(NSCursor.current == .crosshair)
    chart.removeFromSuperview()
    #expect(NSCursor.current == .arrow)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func strategyPopoverFitsItsContents() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    store.select(try #require(Instrument.find("AMZN")), .fifteen)
    let panel = NSHostingController(rootView: StrategyPanel(store: store, plot: CandlePlot(),
                                                            accent: .indigo, settings: AppSettings(defaults: defaults)))
    // A popover can propose the full screen height even if the intrinsic size is small.
    let proposal = CGSize(width: 396, height: 1400)
    let compact = panel.sizeThatFits(in: proposal)
    #expect(compact.width == 396 && (300...470).contains(compact.height))
    store.simulateHull = true
    try await Task.sleep(for: .milliseconds(100))
    #expect(panel.sizeThatFits(in: proposal).height > compact.height)
    store.simulateHull = false
    try await Task.sleep(for: .milliseconds(100))
    #expect(panel.sizeThatFits(in: proposal) == compact)
}

// Opt in on a Mac with a desktop session. Renders only the in-process demo views.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func quickChartAndStudio() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let delegate = AppDelegate(defaults: defaults)
    defer { delegate.model.stop() }
    let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
    func render(_ view: NSView, _ name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name))
    }
    func checkAxes(_ chart: CandlePlot, _ name: String) throws {
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1,
                   flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: chart.convert(point, to: nil),
                                           modifierFlags: flags, timestamp: 0, windowNumber: chart.window!.windowNumber,
                                           context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
        }
        func drag(from point: CGPoint, dx: CGFloat, dy: CGFloat) throws {
            let end = CGPoint(x: point.x + dx, y: point.y + dy)
            chart.mouseDown(with: try mouse(.leftMouseDown, point))
            chart.mouseDragged(with: try mouse(.leftMouseDragged, end))
            chart.mouseUp(with: try mouse(.leftMouseUp, end))
        }
        let frame = chart.bounds
        let time = CGPoint(x: frame.midX, y: frame.maxY - 8)
        let price = CGPoint(x: frame.maxX - 20, y: frame.height * 0.35)
        let plot = CGPoint(x: frame.midX, y: price.y)
        let spacing = chart.port.spacing
        let margin = spacing * 16
        let header = CGPoint(x: plot.x, y: -25)
        chart.mouseMoved(with: try mouse(.mouseMoved, plot))
        #expect(NSCursor.current == .crosshair)
        chart.mouseMoved(with: try mouse(.mouseMoved, header))
        #expect(NSCursor.current == .arrow)
        if chart.drawing.editable {
            let scale = try #require(chart.drawing.scale)
            let end = CGPoint(x: plot.x + 120, y: plot.y + 32)
            let original = chart.port
            chart.mouseMoved(with: try mouse(.mouseMoved, plot))
            chart.mouseDown(with: try mouse(.leftMouseDown, plot, flags: [.shift, .command]))
            #expect(!chart.canChooseDrawing)
            // Releasing Shift mid-drag must not pan the chart or lose the ruler.
            chart.mouseDragged(with: try mouse(.leftMouseDragged, end))
            #expect(chart.drawing.measurement?.start == scale.anchor(plot, snap: true))
            #expect(chart.drawing.measurement?.end == scale.anchor(end, snap: false))
            chart.mouseUp(with: try mouse(.leftMouseUp, end))
            #expect(chart.drawing.tool == nil && chart.drawing.measurement != nil && chart.canChooseDrawing)
            #expect(chart.port.offset == original.offset && chart.port.priceOffset == original.priceOffset)
            #expect(delegate.model.drawings.items.isEmpty && !delegate.model.drawings.history.canUndo)
            chart.mouseDown(with: try mouse(.leftMouseDown, plot, flags: .shift))
            chart.mouseDragged(with: try mouse(.leftMouseDragged, header, flags: .shift))
            chart.mouseUp(with: try mouse(.leftMouseUp, header, flags: .shift))
            #expect(chart.drawing.measurement != nil && NSCursor.current == .arrow)
            chart.drawing.cancel()
        } else {
            #expect(!chart.canChooseDrawing)
        }
        try drag(from: plot, dx: -margin, dy: 0)
        #expect(chart.port.offset == -16)
        let inspect = chart.inspect
        var selected: Candle?
        chart.inspect = { selected = $0 }
        chart.mouseMoved(with: try mouse(.mouseMoved, plot))
        #expect(selected != nil)
        chart.mouseMoved(with: try mouse(.mouseMoved, CGPoint(x: frame.maxX - 120, y: plot.y)))
        #expect(selected == nil)
        try render(chart, "\(name)-space.png")
        chart.inspect = inspect
        let bars = delegate.store.series.candles
        let last = try #require(bars.last)
        let next = Candle(time: last.time + delegate.store.interval.seconds, open: last.close, high: last.close,
                          low: last.close, close: last.close, volume: 1)
        for series in [bars + [next], bars] {
            chart.configure(series, price: last.close, instrument: delegate.store.instrument,
                            interval: delegate.store.interval, compact: name == "quick", dark: true, indicators: chart.indicators)
            #expect(chart.port.offset == -16)
        }
        chart.zoom(1.25)
        #expect(abs(chart.port.offset * chart.port.spacing + margin) < 0.0001)
        chart.scroll(at: plot, dx: margin, dy: 0, precise: true)
        #expect(abs(chart.port.offset) < 0.0001)
        try drag(from: plot, dx: -margin, dy: 0)
        chart.mouseDown(with: try mouse(.leftMouseDown, plot, clicks: 2))
        #expect(chart.port.offset == 0 && chart.port.spacing == spacing)
        // The starting axis owns the whole gesture, including movements over the plot.
        try drag(from: time, dx: 60, dy: -75)
        #expect(chart.port.spacing > spacing && chart.port.priceSpan == 1)
        let timeZoom = chart.port
        try drag(from: price, dx: -105, dy: -50)
        #expect(chart.port.priceSpan < 1)
        #expect(chart.port.spacing == timeZoom.spacing && chart.port.offset == timeZoom.offset)
        let priceZoom = chart.port
        try drag(from: price, dx: -110, dy: 0)
        #expect(chart.port.priceSpan == priceZoom.priceSpan && chart.port.offset == timeZoom.offset)
        try drag(from: price, dx: 0, dy: 35)
        #expect(chart.port.priceSpan > priceZoom.priceSpan)
        let priceSpan = chart.port.priceSpan
        try drag(from: time, dx: -30, dy: 0)
        #expect(chart.port.spacing < timeZoom.spacing && chart.port.priceSpan == priceSpan)
        // A single drag can cross the chart, reach a zoom limit, then return to its starting point.
        let original = chart.port
        for axis in [time, price] {
            chart.mouseDown(with: try mouse(.leftMouseDown, axis))
            chart.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: axis.x + 800, y: axis.y - 800)))
            chart.mouseDragged(with: try mouse(.leftMouseDragged, plot))
            chart.mouseDragged(with: try mouse(.leftMouseDragged, axis))
            chart.mouseUp(with: try mouse(.leftMouseUp, axis))
            #expect(chart.port.spacing == original.spacing && chart.port.offset == original.offset)
            #expect(chart.port.priceSpan == original.priceSpan && chart.port.priceOffset == original.priceOffset)
            #expect(chart.port.pinnedPrices == nil)
        }
        chart.reset()
        try drag(from: plot, dx: 0, dy: 20)
        #expect(chart.port.pinnedPrices == nil && chart.port.priceOffset == 0)
        chart.scroll(at: time, dx: 0, dy: 2, precise: false)
        #expect(chart.port.spacing > spacing && chart.port.priceSpan == 1)
        let zoomed = chart.port.spacing
        chart.scroll(at: time, dx: 15, dy: 0, precise: true)
        #expect(chart.port.spacing > zoomed)
        let before = chart.port
        chart.scroll(at: price, dx: 1, dy: 85, precise: true)
        #expect(chart.port.spacing == before.spacing && chart.port.offset == before.offset)
        #expect(chart.port.priceSpan < 1)
        try render(chart, "\(name)-zoom.png")
        let scale = chart.port.priceSpan
        let initialY = chart.port.priceOffset
        // The bottom of the price plot, behind the volume bars, must still pan in both axes.
        let priceBottom = (frame.height - (name == "quick" ? 26 : 34)) * (name == "quick" ? 0.69 : 0.72)
        try drag(from: CGPoint(x: plot.x, y: priceBottom - 6), dx: 24, dy: 20)
        #expect(chart.port.priceOffset < initialY && chart.port.priceSpan == scale)
        #expect(abs(chart.port.offset - before.offset - 24 / before.spacing) < 0.0001)
        try render(chart, "\(name)-drag.png")
        let after = chart.port
        var setup = chart.indicators
        let custom = VolumeSettings(height: 35, opacity: 60)
        for style in [custom, nil, setup.volumeSettings] {
            setup.volume = style != nil
            setup.volumeSettings = style ?? custom
            chart.configure(bars, price: last.close, instrument: delegate.store.instrument,
                            interval: delegate.store.interval, compact: name == "quick", dark: true, indicators: setup)
            #expect(chart.port.priceOffset == after.priceOffset && chart.port.priceSpan == after.priceSpan)
            if style == custom { try render(chart, "\(name)-volume-custom.png") }
            if style == nil { try render(chart, "\(name)-volume-off.png") }
        }
        let rsi = CGPoint(x: frame.midX, y: frame.height * 0.8)
        try drag(from: rsi, dx: 12, dy: -22)
        #expect(chart.port.priceOffset == after.priceOffset && chart.port.offset > after.offset)
        let timeOffset = chart.port.offset
        try drag(from: plot, dx: 0, dy: -20)
        #expect(abs(chart.port.priceOffset - initialY) < 0.0001 && chart.port.offset == timeOffset)
        chart.mouseDown(with: try mouse(.leftMouseDown, price, clicks: 2))
        #expect(chart.port.pinnedPrices == nil && chart.port.priceSpan == 1)
        #expect(chart.port.offset == timeOffset && chart.port.spacing == before.spacing)
        chart.scroll(at: price, dx: 1, dy: 85, precise: true)
        chart.scroll(at: plot, dx: 18, dy: 0, precise: true)
        #expect(chart.port.offset > before.offset && chart.port.spacing == before.spacing)
        chart.scroll(at: plot, dx: 0, dy: -1, precise: false)
        #expect(chart.port.spacing < before.spacing && chart.port.priceSpan == scale)
        chart.scroll(at: price, dx: 0, dy: -9, precise: false)
        #expect(chart.port.priceSpan > 1)
        chart.reset()
        #expect(chart.port.priceSpan == 1 && chart.port.priceOffset == 0)
        #expect(chart.port.spacing == spacing && chart.port.offset == 0)
        let load = try #require(chart.requestOlder)
        var requests = 0
        chart.requestOlder = { count in
            #expect(count >= bars.count)
            requests += 1
        }
        chart.pan(10)
        #expect(requests == 0)
        chart.pan(100000)
        #expect(requests == 1)
        let position = chart.port.offset
        let first = try #require(bars.first)
        let prior = Candle(time: first.time - delegate.store.interval.seconds, open: first.open,
                           high: first.high, low: first.low, close: first.close, volume: first.volume)
        chart.configure([prior] + bars + [next], price: next.close, instrument: delegate.store.instrument,
                        interval: delegate.store.interval, compact: name == "quick", dark: true, indicators: chart.indicators)
        #expect(chart.port.offset == position + 1 && chart.port.spacing == spacing)
        chart.zoom(0.9)
        #expect(requests == 2)
        chart.requestOlder = load
        var rolled = bars
        let switchAt = rolled.count - Int(frame.width / (2 * spacing))
        for i in rolled.indices { rolled[i].mesExpiry = i < switchAt ? 202612 : 202703 }
        chart.reset()
        chart.configure(rolled, price: last.close, instrument: delegate.store.instrument,
                        interval: delegate.store.interval, compact: name == "quick", dark: true, indicators: chart.indicators)
        try render(chart, "\(name)-roll.png")
        chart.configure(bars, price: last.close, instrument: delegate.store.instrument,
                        interval: delegate.store.interval, compact: name == "quick", dark: true, indicators: chart.indicators)
        chart.reset()
    }
    let request = delegate.store.requestID
    delegate.setupQuickChart()
    try await Task.sleep(for: .milliseconds(200))
    let active = NSApp.isActive
    let button = try #require(delegate.item.button)
    #expect(button.title.isEmpty && button.image != nil)
    let actionSent = button.sendAction(button.action, to: button.target)
    #expect(actionSent)
    try await Task.sleep(for: .milliseconds(250))
    #expect(delegate.popover.isShown)
    #expect(NSApp.isActive == active)
    let quick = try #require(delegate.popover.contentViewController?.view)
    #expect(quick.bounds.width == 470)
    #expect(quick.bounds.height == 480)
    try render(quick, "quick.png")
    #expect(findChart(quick)?.countdown != nil)
    try checkAxes(try #require(findChart(quick)), "quick")
    let quickSuite = UUID().uuidString
    let quickDefaults = try #require(UserDefaults(suiteName: quickSuite))
    defer { quickDefaults.removePersistentDomain(forName: quickSuite) }
    let quickModel = StudioModel(defaults: quickDefaults)
    quickModel.store.select(.catalog[1], .fifteen)
    quickModel.settings.toggleInterval(.thirty)
    let compact = NSHostingView(rootView: Dashboard(model: quickModel, compact: true, openSettings: {}, openStudio: {})
        .environment(\.colorScheme, .dark))
    compact.frame.size = compact.fittingSize
    #expect(compact.bounds.width == 470)
    try render(compact, "quick-seven.png")
    quickModel.store.presets.current.waveTrend = true
    try await Task.sleep(for: .milliseconds(150))
    compact.frame.size = compact.fittingSize
    #expect(compact.bounds.height == 560)
    let beforeWave = delegate.store.series.candles
    delegate.store.presets.current.waveTrend = true
    #expect(delegate.store.series.candles.count > beforeWave.count)
    #expect(Array(delegate.store.series.candles.suffix(beforeWave.count)) == beforeWave)
    #expect(delegate.store.requestID == request)
    try await Task.sleep(for: .milliseconds(300))
    let wavePlot = try #require(findChart(quick))
    #expect(!wavePlot.wavePoints.isEmpty)
    try render(quick, "quick-wave.png")
    delegate.store.presets.current.waveTrend = false
    quickModel.store.presets.current.waveTrend = false
    for frame in Interval.allCases where !quickModel.settings.favoriteIntervals.contains(frame) {
        quickModel.settings.toggleInterval(frame)
    }
    quickModel.store.select(try #require(Instrument.find("LONGTICKER")), try #require(Interval(rawValue: "135m")))
    try await Task.sleep(for: .milliseconds(100))
    try render(compact, "quick-overflow.png")
    quickModel.stop()
    let presets = delegate.store.presets
    presets.save("All")
    presets.current.rsi = false
    try await Task.sleep(for: .milliseconds(300))
    #expect(quick.bounds.height == 412)
    #expect(findChart(quick)?.indicators.rsi == false)
    presets.apply("All")
    try await Task.sleep(for: .milliseconds(300))
    #expect(quick.bounds.height == 480)
    #expect(findChart(quick)?.indicators.rsi == true)
    delegate.openSettings()
    let settings = try #require(delegate.settingsWindow)
    #expect(settings.isVisible && !delegate.popover.isShown && delegate.studio == nil)
    delegate.settings.showPrice = true
    delegate.settings.appearance = .light
    try await Task.sleep(for: .milliseconds(200))
    #expect(NSApp.appearance?.name == .aqua)
    #expect(button.title.hasPrefix("MES ") && button.title.hasSuffix(" · Demo") && button.image == nil)
    #expect(button.frame.width > 80)
    try render(button, "menu-price.png")
    #expect(!button.title.contains("%"))
    delegate.settings.showChange = true
    try await Task.sleep(for: .milliseconds(150))
    #expect(button.title.hasSuffix("% · Demo"))
    try render(button, "menu-change.png")
    try render(try #require(settings.contentView), "settings.png")
    settings.close()
    #expect(button.sendAction(button.action, to: button.target))
    try await Task.sleep(for: .milliseconds(180))
    #expect(delegate.popover.isShown && delegate.store.requestID == request)
    delegate.openSettings()
    #expect(delegate.settingsWindow === settings && settings.isVisible)
    delegate.settings.appearance = .dark
    delegate.settings.showSymbol = false
    try await Task.sleep(for: .milliseconds(150))
    #expect(NSApp.appearance?.name == .darkAqua)
    #expect(!button.title.contains("MES") && button.title.hasSuffix("% · Demo"))
    #expect(button.toolTip?.contains("MES") == true)
    try render(button, "menu-compact.png")
    try render(try #require(settings.contentView), "settings-dark.png")
    delegate.settings.showSymbol = true
    delegate.settings.showChange = false
    try await Task.sleep(for: .milliseconds(120))
    #expect(!button.title.contains("%") && button.title.hasPrefix("MES "))
    delegate.settings.appearance = .system
    delegate.settings.showPrice = false
    try await Task.sleep(for: .milliseconds(120))
    #expect(NSApp.appearance == nil)
    #expect(button.title.isEmpty && button.image != nil)
    settings.close()
    delegate.openStudio()
    let studio = try #require(delegate.studio)
    studio.appearance = NSAppearance(named: .darkAqua)
    try await Task.sleep(for: .milliseconds(250))
    #expect(!delegate.popover.isShown && studio.isVisible)
    let content = try #require(studio.contentView)
    try render(content, "dark.png")
    let timerPlot = try #require(findChart(content))
    #expect(timerPlot.countdown != nil)
    for placement in [AppSettings.CountdownPlacement.header, .axis, .off, .both] {
        delegate.settings.countdown = placement
        for _ in 0..<20 where (timerPlot.countdown != nil) != placement.onAxis {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect((timerPlot.countdown != nil) == placement.onAxis, "Countdown placement \(placement)")
        if placement == .axis { try render(content, "axis-timer.png") }
    }
    presets.current.waveTrend = true
    presets.current.wave = .indicatorDefaults
    presets.current.wave.priceMarkers = true
    try await Task.sleep(for: .milliseconds(180))
    try render(content, "wave.png")
    let studioPlot = try #require(findChart(content))
    let setup = try #require(studioPlot.wavePoints.lastIndex { $0?.setup == true })
    let distance = CGFloat(studioPlot.wavePoints.count - 1 - setup) * studioPlot.port.spacing
    let right = studioPlot.bounds.width - 84
    let margin = min(54, max(14, right * 0.057))
    studioPlot.pan(distance - right / 2 + margin, to: CGPoint(x: right / 2, y: studioPlot.bounds.height - 70))
    #expect(studioPlot.toolTip?.contains("Confirm") == true)
    try render(content, "wave-hover.png")
    studioPlot.reset()
    let waveEditor = NSHostingView(rootView: WaveTrendEditor(settings: .constant(.indicatorDefaults),
                                                             interval: .fourHours).padding(16).frame(width: 394).background(Color(nsColor: .windowBackgroundColor)))
    waveEditor.frame.size = waveEditor.fittingSize
    try render(waveEditor, "wave-editor.png")
    presets.apply("All")
    try await Task.sleep(for: .milliseconds(180))
    func findChart(_ view: NSView) -> CandlePlot? {
        if let chart = view as? CandlePlot { return chart }
        for child in view.subviews {
            if let chart = findChart(child) { return chart }
        }
        return nil
    }
    let chart = try #require(findChart(content))
    try checkAxes(chart, "studio")
    try checkTradeSelection(render)
    #expect(chart.priceLines.map(\.title) == ["SMA 10", "EMA 55", "EMA 113", "SMA 144", "VWAP"])
    presets.current.clear()
    try await Task.sleep(for: .milliseconds(120))
    #expect(chart.indicators.count == 0)
    #expect(chart.priceLines.isEmpty)
    presets.apply("All")
    try await Task.sleep(for: .milliseconds(120))
    #expect(chart.indicators == Indicators())
    presets.current.ribbon = false
    presets.current.hull = true
    try await Task.sleep(for: .milliseconds(120))
    #expect(chart.priceLines.map(\.title) == ["HMA 56", "VWAP"])
    try render(content, "hull.png")
    delegate.store.strategy = StrategyConfiguration() // Exercise a custom VWAP strategy.
    delegate.store.simulateHull = true
    try await Task.sleep(for: .milliseconds(150))
    #expect(chart.priceLines.map(\.title) == ["SIM HMA 56", "SIM VWAP Close", "HMA 56", "VWAP"])
    delegate.store.strategyIndicators.showHull = false
    try await Task.sleep(for: .milliseconds(120))
    #expect(chart.priceLines.map(\.title) == ["SIM VWAP Close", "HMA 56", "VWAP"])
    delegate.store.strategyIndicators.showVWAP = false
    try await Task.sleep(for: .milliseconds(120))
    #expect(chart.priceLines.map(\.title) == ["HMA 56", "VWAP"])
    #expect(delegate.store.simulation != nil && chart.priceLines.last?.color == presets.current.vwapColor)
    delegate.store.strategyIndicators = StrategyIndicators(hull: HullSettings(length: 21, source: .low),
                                                          vwapSource: .hlc3, vwapColor: 0x673ab7)
    try await Task.sleep(for: .milliseconds(120))
    #expect(chart.priceLines.map(\.title) == ["SIM HMA 21", "SIM VWAP HLC3", "HMA 56", "VWAP"])
    #expect(chart.priceLines[1].color == 0x673ab7 && chart.priceLines.last?.color == 0xff9800)
    try render(content, "strategy-independent.png")
    delegate.store.strategyIndicators = StrategyIndicators()
    try await Task.sleep(for: .milliseconds(120))
    if let trade = delegate.store.simulation?.trades.last { chart.reveal(trade) }
    try render(content, "strategy.png")
    studio.appearance = NSAppearance(named: .aqua)
    chart.zoom(0.48)
    try await Task.sleep(for: .milliseconds(130))
    try render(content, "strategy-light.png")
    studio.appearance = NSAppearance(named: .darkAqua)
    let panel = NSHostingView(rootView: StrategyPanel(store: delegate.store, plot: chart, accent: .indigo, settings: delegate.settings)
        .background(.background))
    panel.frame.size = panel.fittingSize
    #expect(panel.frame.width == 396 && panel.frame.height > 300)
    try render(panel, "strategy-panel.png")
    let editor = NSHostingView(rootView: StrategyIndicatorEditor(indicators: .constant(StrategyIndicators()), back: {})
        .background(.background))
    editor.frame.size = editor.fittingSize
    try render(editor, "strategy-editor.png")
    delegate.store.compare(delegate.settings.favoriteIntervals)
    for _ in 0..<120 where delegate.store.comparison.progress != nil {
        try await Task.sleep(for: .milliseconds(50))
    }
    let comparison = try #require(delegate.store.comparison.result)
    #expect(comparison.sessions.count == 20)
    #expect(comparison.ranked(cost: 1).count == 5)
    let comparisonView = NSHostingView(rootView: ComparisonPanel(store: delegate.store, settings: delegate.settings,
        cost: .constant(1), accent: .indigo, back: {}).background(.background))
    comparisonView.frame.size = comparisonView.fittingSize
    try render(comparisonView, "comparison.png")
    let initialStrategy = delegate.store.strategy
    delegate.store.saveStrategy("Original")
    delegate.store.strategy.exits = try #require(StrategyExits(stop: 6.25, target: 9))
    delegate.store.saveStrategy("Shorter exits")
    let exitsView = NSHostingView(rootView: StrategyPresetsPanel(store: delegate.store,
        favorites: delegate.settings.favoriteIntervals, back: {}, compare: {}).background(.background))
    exitsView.frame.size = exitsView.fittingSize
    try render(exitsView, "strategy-exits.png")
    delegate.store.comparePresets(["Original", "Shorter exits"])
    for _ in 0..<120 where delegate.store.comparison.progress != nil {
        try await Task.sleep(for: .milliseconds(50))
    }
    let compared = try #require(delegate.store.comparison.result)
    #expect(compared.ranked(cost: 1).count == 2)
    comparisonView.frame.size = comparisonView.fittingSize
    try render(comparisonView, "strategy-preset-comparison.png")
    delegate.store.comparePresets(["Original", "Shorter exits"], favorites: delegate.settings.favoriteIntervals)
    for _ in 0..<120 where delegate.store.comparison.progress != nil {
        try await Task.sleep(for: .milliseconds(50))
    }
    let combined = try #require(delegate.store.comparison.result)
    #expect(combined.ranked(cost: 1).count == 10)
    comparisonView.frame.size = comparisonView.fittingSize
    try render(comparisonView, "strategy-combinations.png")
    let builtIns = StrategyConfiguration.builtIns
    delegate.store.strategy = builtIns[1].config
    delegate.store.comparePresets(builtIns.map(\.name))
    for _ in 0..<120 where delegate.store.comparison.progress != nil {
        try await Task.sleep(for: .milliseconds(50))
    }
    let adaptive = try #require(delegate.store.comparison.result)
    #expect(adaptive.ranked(cost: 1).count == builtIns.count && adaptive.sessions == compared.sessions)
    #expect(delegate.store.strategy == builtIns[1].config)
    #expect(chart.priceLines.map(\.title) == ["SIM HMA 56", "SIM EMA 55 Close", "HMA 56", "VWAP"])
    let emaEditor = NSHostingView(rootView: StrategyIndicatorEditor(indicators: .constant(delegate.store.strategyIndicators),
                                                                    back: {}).background(.background))
    emaEditor.frame.size = emaEditor.fittingSize
    try render(emaEditor, "adaptive-editor.png")
    panel.frame.size = panel.fittingSize
    try render(panel, "adaptive-panel.png")
    let adaptiveExits = NSHostingView(rootView: StrategyPresetsPanel(store: delegate.store,
        favorites: delegate.settings.favoriteIntervals, back: {}, compare: {}).background(.background))
    adaptiveExits.frame.size = adaptiveExits.fittingSize
    try render(adaptiveExits, "adaptive-exits.png")
    comparisonView.frame.size = comparisonView.fittingSize
    try render(comparisonView, "adaptive-comparison.png")
    let run = delegate.store.comparison
    run.period = ComparisonPeriod(choice: .custom, from: MESQuarter.date(20250314), through: MESQuarter.date(20250613))
    try await Task.sleep(for: .milliseconds(100))
    adaptiveExits.frame.size = adaptiveExits.fittingSize
    try render(adaptiveExits, "comparison-dates.png")
    panel.frame.size = panel.fittingSize
    try render(panel, "comparison-period.png")
    delegate.store.comparePresets(builtIns.map(\.name))
    for _ in 0..<400 where run.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect(run.result?.sessions.count == 64)
    comparisonView.frame.size = comparisonView.fittingSize
    try render(comparisonView, "comparison-custom.png")
    delegate.store.comparePresets(builtIns.map(\.name), recommended: true)
    for _ in 0..<400 where run.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
    let mixed = try #require(run.result)
    #expect(mixed.sessions.count == 64 && mixed.ranked(cost: 1).count == 7)
    let hourly = try #require(run.trials.first { $0.interval == .hour })
    #expect(hourly.strategy.indicators.wave == .swing)
    #expect(run.trials.filter { $0.interval == .fifteen }.count == 5)
    let stock = MarketStore(defaults: defaults)
    defer { stock.stop() }
    stock.select(.catalog[1], .fifteen)
    stock.simulateHull = true
    let equityPanel = NSHostingView(rootView: StrategyPanel(store: stock, plot: chart, accent: .indigo,
                                                            settings: delegate.settings).background(.background))
    equityPanel.frame.size = equityPanel.fittingSize
    try render(equityPanel, "equity-panel.png")
    stock.presets.current.hull = true
    stock.presets.current.hours.hull = .regular
    let hoursView = NSHostingView(rootView: IndicatorPanel(presets: stock.presets, instrument: stock.instrument,
        interval: stock.interval, chartHours: stock.chartHours).background(.background))
    hoursView.frame.size = hoursView.fittingSize
    try render(hoursView, "equity-hours.png")
    let sessionChart = CandlePlot()
    sessionChart.frame.size = NSSize(width: 940, height: 520)
    for hours in TradingHours.allCases {
        stock.chartHours = hours
        let inputs = stock.chartBars
        sessionChart.configure(inputs.displayed, price: stock.chartPrice, instrument: stock.instrument,
                               interval: stock.interval, compact: false, dark: true, indicators: stock.presets.current,
                               simulation: stock.simulation, sessions: inputs)
        #expect(sessionChart.priceLines[0].values == sessionChart.priceLines[2].values)
        try render(sessionChart, "equity-\(hours.short).png")
    }
    stock.strategy = builtIns[3].config
    try await Task.sleep(for: .milliseconds(100))
    let distanceEditor = NSHostingView(rootView: StrategyIndicatorEditor(indicators: .constant(stock.strategyIndicators),
        future: false, hours: stock.strategyHours, atrLength: stock.strategy.exits.atrLength, back: {}).background(.background))
    distanceEditor.frame.size = distanceEditor.fittingSize
    try render(distanceEditor, "ema-distance.png")
    equityPanel.frame.size = equityPanel.fittingSize
    try render(equityPanel, "near-ema.png")
    let equityExits = NSHostingView(rootView: StrategyPresetsPanel(store: stock,
        favorites: delegate.settings.favoriteIntervals, back: {}, compare: {}).background(.background))
    equityExits.frame.size = equityExits.fittingSize
    try render(equityExits, "equity-exits.png")
    stock.comparePresets(builtIns.map(\.name))
    for _ in 0..<120 where stock.comparison.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect(stock.comparison.result?.sessions.count == 20)
    let equityComparison = NSHostingView(rootView: ComparisonPanel(store: stock, settings: delegate.settings,
        cost: .constant(0.02), accent: .indigo, back: {}).background(.background))
    equityComparison.frame.size = equityComparison.fittingSize
    try render(equityComparison, "equity-comparison.png")
    run.period = ComparisonPeriod()
    delegate.store.strategy = initialStrategy
    try await Task.sleep(for: .milliseconds(100))
    #expect(delegate.store.strategy == initialStrategy)
    let frames = NSHostingView(rootView: TimeframePicker(settings: delegate.settings, store: delegate.store)
        .background(.background))
    frames.frame.size = frames.fittingSize
    try render(frames, "timeframes.png")
    chart.reset()
    delegate.store.simulateHull = false
    presets.apply("All")
    try await Task.sleep(for: .milliseconds(120))
    let prices = chart.priceLines.map(\.values)
    let frame = try #require(chart.bitmapImageRepForCachingDisplay(in: chart.bounds))
    let duration = ContinuousClock().measure {
        for _ in 0..<100 {
            chart.pan(3)
            chart.cacheDisplay(in: chart.bounds, to: frame)
        }
    }
    print("100 chart redraws at \(frame.pixelsWide) × \(frame.pixelsHigh) took \(duration)")
    chart.reset()
    chart.pan(150)
    chart.zoom(1.25)
    chart.scroll(at: CGPoint(x: chart.bounds.maxX - 20, y: 120), dx: 0, dy: 2, precise: false)
    #expect(chart.port.offset > 0 && chart.port.spacing == 12.5)
    #expect(chart.priceLines.map(\.values) == prices)
    let offset = chart.port.offset
    let instant = try #require(ISO8601DateFormatter().date(from: "2026-03-16T13:30:00Z"))
    #expect(chart.crosshairTime(instant).contains("08:30"))
    delegate.settings.displayZone = "Europe/Bratislava"
    try await Task.sleep(for: .milliseconds(150))
    #expect(chart.crosshairTime(instant).contains("14:30"))
    #expect(chart.port.offset == offset && chart.port.spacing == 12.5)
    #expect(delegate.store.requestID == request)
    try render(content, "local-time.png")
    delegate.settings.displayZone = "exchange"
    studio.close()
    #expect(!studio.isVisible)
    delegate.openStudio()
    #expect(studio === delegate.studio && studio.isVisible)
    #expect(findChart(content)?.port.offset == offset)
    #expect(chart.port.priceSpan < 1)
    #expect(delegate.store.requestID == request)
    delegate.store.simulateHull = true
    delegate.store.apply(hourly)
    try await Task.sleep(for: .milliseconds(180))
    #expect(delegate.store.interval == .hour && chart.wavePoints.count > 0)
    try render(content, "wave-replay.png")
    panel.frame.size = panel.fittingSize
    try render(panel, "wave-panel.png")
    let waveStrategyEditor = NSHostingView(rootView: WaveStrategyEditor(strategy: .constant(.pullback), tick: 0.25, intervals: Interval.defaults, back: {})
        .background(.background))
    waveStrategyEditor.frame.size = waveStrategyEditor.fittingSize
    try render(waveStrategyEditor, "wave-rules.png")
    let presetsView = NSHostingView(rootView: StrategyPresetsPanel(store: delegate.store,
        favorites: delegate.settings.favoriteIntervals, back: {}, compare: {}).background(.background))
    presetsView.frame.size = presetsView.fittingSize
    try render(presetsView, "wave-presets.png")
    comparisonView.frame.size = comparisonView.fittingSize
    try render(comparisonView, "wave-comparison.png")
    delegate.store.simulateHull = false
    delegate.store.strategy = initialStrategy
    studio.appearance = NSAppearance(named: .aqua)
    for frame in [Interval.minute, .hour, .fourHours, .day, .week, .month] {
        delegate.store.select(.catalog[0], frame)
        try await Task.sleep(for: .milliseconds(150))
        if !frame.isIntraday {
            delegate.settings.displayZone = "America/Los_Angeles"
            try await Task.sleep(for: .milliseconds(100))
            let midnight = try #require(ISO8601DateFormatter().date(from: "2026-03-16T05:00:00Z"))
            #expect(chart.crosshairTime(midnight) == (frame == .month ? "March 2026" : "Mon, Mar 16 2026"))
            delegate.settings.displayZone = "exchange"
        }
        #expect(chart.port.priceSpan == 1)
        try render(content, frame == .month ? "monthly.png" : "\(frame.rawValue).png")
        if frame == .fourHours {
            studio.setFrameAutosaveName("")
            let size = studio.frame.size
            studio.setContentSize(NSSize(width: 825, height: 490))
            try render(content, "4h-small.png")
            delegate.settings.toggleInterval(.thirty)
            try await Task.sleep(for: .milliseconds(120))
            try render(content, "more-favorites.png")
            delegate.settings.toggleInterval(.thirty)
            studio.setContentSize(size)
        }
    }
    let model = delegate.model
    let original = model.current
    model.nameWorkspace("Indices", renaming: true)
    model.setLayout(.columns)
    try await Task.sleep(for: .milliseconds(200))
    let second = original.panes[1].plot
    #expect(second.window === studio && chart.window === studio)
    let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: second.convert(CGPoint(x: 60, y: 120), to: nil),
                                               modifierFlags: [], timestamp: 0, windowNumber: studio.windowNumber,
                                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    second.mouseDown(with: click)
    second.mouseUp(with: click)
    #expect(model.current.focus == 1)
    model.store.select(.catalog[1], .hour)
    model.store.presets.current.rsi = false
    try await Task.sleep(for: .milliseconds(200))
    #expect(!second.indicators.rsi && chart.indicators.rsi)
    try render(content, "columns.png")
    model.setLayout(.rows)
    try await Task.sleep(for: .milliseconds(200))
    try render(content, "rows.png")
    model.setLayout(.grid)
    original.panes[2].store.select(.catalog[2], .fourHours)
    original.panes[3].store.select(.catalog[3], .five)
    model.setLinkGroup(.blue, for: original.panes[0])
    model.setLinkGroup(.blue, for: original.panes[3])
    model.setLinkGroup(.orange, for: original.panes[1])
    model.setLinkGroup(.orange, for: original.panes[2])
    try await Task.sleep(for: .milliseconds(200))
    #expect(original.visible.allSatisfy { $0.plot.window === studio })
    #expect(original.panes[3].store.instrument.symbol == "MES")
    #expect(original.panes[3].store.interval == .five)
    #expect(original.panes[2].store.instrument.symbol == "QQQ")
    #expect(original.panes[2].store.interval == .fourHours)
    try render(content, "grid.png")
    model.nameWorkspace("Stocks", renaming: false)
    try await Task.sleep(for: .milliseconds(200))
    try render(content, "workspace.png")
    #expect(findChart(content) === model.current.selected.plot)
    model.addWindow()
    let detached = try #require(model.current.windows.first)
    detached.store.select(.catalog[4], .five)
    try await Task.sleep(for: .milliseconds(200))
    let separate = try #require(detached.plot.window)
    #expect(separate !== studio && separate.isVisible)
    #expect(delegate.store.instrument.symbol == "QQQ")
    let screen = try #require(separate.screen)
    separate.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - separate.frame.width / 2,
                                    y: screen.visibleFrame.midY - separate.frame.height / 2))
    try await Task.sleep(for: .milliseconds(150))
    let origin = separate.frame.origin
    #expect(detached.windowFrame != nil)
    try render(try #require(separate.contentView), "detached.png")
    model.select(original)
    studio.appearance = NSAppearance(named: .darkAqua)
    try await Task.sleep(for: .milliseconds(200))
    #expect(model.store.instrument.symbol == "QQQ" && second.window === studio)
    #expect(!separate.isVisible)
    #expect(separate.contentView == nil)
    try render(content, "grid-dark.png")
    let size = studio.frame.size
    studio.setContentSize(NSSize(width: 825, height: 490))
    try render(content, "grid-small.png")
    studio.setContentSize(size)
    model.setLayout(.single)
    try await Task.sleep(for: .milliseconds(200))
    #expect(findChart(content) === chart && second.window == nil)
    model.cycle(1)
    try await Task.sleep(for: .milliseconds(200))
    let reopened = try #require(detached.plot.window)
    #expect(reopened.isVisible)
    #expect(abs(reopened.frame.minX - origin.x) < 1)
    #expect(abs(reopened.frame.minY - origin.y) < 1)
    #expect(detached.store.instrument.symbol == "NVDA")
    reopened.close()
    #expect(model.current.windows.isEmpty)
    model.cycle(-1)
    try await Task.sleep(for: .milliseconds(200))
    #expect(findChart(content) === chart)
    studio.close()
    delegate.settings.showPrice = true
    try await Task.sleep(for: .milliseconds(100))
    #expect(button.title.hasPrefix("MES "))
    delegate.store.select(.catalog[1], .fourHours)
    try await Task.sleep(for: .milliseconds(1100))
    #expect(button.title.hasPrefix("QQQ ") && !delegate.popover.isShown)
    delegate.store.beginConnection()
    delegate.store.receive(BrokerEvent(kind: "ready"))
    let id = delegate.store.requestID
    delegate.store.receive(BrokerEvent(id: id, kind: "previous", value: 100))
    delegate.store.receive(BrokerEvent(id: id, kind: "delayed", value: 101.25))
    delegate.settings.showChange = true
    try await Task.sleep(for: .milliseconds(150))
    #expect(button.title == "QQQ 101.25 +1.25% · Delayed")
    try render(button, "menu-gain.png")
    delegate.settings.showPrice = false
    model.addWindow()
    let remaining = try #require(model.current.windows.first)
    try await Task.sleep(for: .milliseconds(200))
    let lastWindow = try #require(remaining.plot.window)
    #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
    lastWindow.close()
    let relaunch = StudioModel(defaults: defaults)
    defer { relaunch.stop() }
    #expect(relaunch.current.windows.count == 1)
}

@MainActor private func checkTradeSelection(_ render: (NSView, String) throws -> Void) throws {
    let mes = Instrument.catalog[0]
    let now = try #require(ISO8601DateFormatter().date(from: "2026-03-16T21:15:00Z"))
    var demo = Demo(mes, .five)
    let history = demo.history(at: now, close: 6940, minimumCount: 4000)
    func replay(_ candles: [Candle]) -> HullSimulation {
        HullSimulation(candles, instrument: mes, interval: .five, now: now)
    }
    let short = try #require(replay(history).trades.first { $0.position.side == .short && $0.exit > $0.position.entry })
    let i = short.position.entry
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 480), styleMask: .borderless,
                          backing: .buffered, defer: false)
    let chart = CandlePlot()
    window.contentView = chart
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: chart.convert(point, to: nil), modifierFlags: [],
                                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                        eventNumber: 1, clickCount: 1, pressure: 1))
    }
    for (name, width, height, compact, offset) in [("same", 900, 480, false, 0), ("next", 825, 405, false, 1),
                                                  ("strip", 470, 258, true, 0), ("tile", 412, 153, true, 1)] {
        var bars = history
        bars[i + offset].high = short.position.stop + 1
        let simulation = replay(bars)
        let trade = try #require(simulation.trades.first { $0.position.entry == i })
        #expect(trade.exit == i + offset && trade.reason == .stop)
        window.setContentSize(NSSize(width: width, height: height))
        func configure() {
            chart.configure(bars, price: nil, instrument: mes, interval: .five, compact: compact,
                            dark: offset == 1, indicators: Indicators(), simulation: simulation,
                            timeZone: TimeZone(identifier: "America/New_York"))
        }
        configure()
        chart.reveal(trade)
        #expect(chart.selectedTrade?.position.entry == i && (chart.tradeStripHeight > 0) == compact)
        try render(chart, "trade-\(name).png")
        chart.account = AccountOverlay(hidden: true)
        try render(chart, "trade-\(name)-hidden.png")
        #expect(chart.tradeMarks.isEmpty && chart.tradeStripHeight == 0)
        chart.account = AccountOverlay()
        try render(chart, "trade-\(name)-restored.png")
        let mark = try #require(chart.tradeMarks.first { $0.trade.position.entry == i })
        chart.mouseDown(with: try mouse(.leftMouseDown, mark.entryPin))
        chart.mouseUp(with: try mouse(.leftMouseUp, mark.entryPin))
        #expect(chart.selectedTrade == nil && chart.tradeStripHeight == 0)
        try render(chart, "trade-\(name)-collapsed.png")
        let collapsed = try #require(chart.tradeMarks.first { $0.trade.position.entry == i })
        let hit = collapsed.badge.isNull ? collapsed.exitPin : CGPoint(x: collapsed.badge.midX, y: collapsed.badge.midY)
        chart.mouseDown(with: try mouse(.leftMouseDown, hit))
        chart.mouseUp(with: try mouse(.leftMouseUp, hit))
        configure()
        #expect(chart.selectedTrade?.position.entry == i)
        let to = CGPoint(x: hit.x + 12, y: hit.y)
        chart.mouseDown(with: try mouse(.leftMouseDown, hit))
        chart.mouseDragged(with: try mouse(.leftMouseDragged, to))
        chart.mouseUp(with: try mouse(.leftMouseUp, to))
        #expect(chart.selectedTrade != nil)
        let earlier = Candle(time: bars[0].time - 300, open: bars[0].open, high: bars[0].high,
                             low: bars[0].low, close: bars[0].close, volume: 1)
        bars.insert(earlier, at: 0)
        chart.configure(bars, price: nil, instrument: mes, interval: .five, compact: compact,
                        dark: false, indicators: Indicators(), simulation: replay(bars))
        #expect(chart.selectedTrade?.position.entry == i + 1)
        chart.configure(bars, price: nil, instrument: mes, interval: .five, compact: compact,
                        dark: false, indicators: Indicators())
        #expect(chart.selectedTrade == nil && chart.tradeStripHeight == 0)
    }
}
