import SwiftUI
import Testing
@testable import Iris

private let mes = Instrument.catalog[0]
private let epoch = 1_798_500_000

private func sample(_ i: Int) -> Candle {
    Candle(time: epoch + i * 300, open: 100, high: 108, low: 94, close: 102, volume: 1)
}

private func geometry(_ bars: [Candle] = (0..<100).map(sample), frame: Interval = .five) -> DrawingScale {
    DrawingScale(area: CGRect(x: 0, y: 0, width: 1000, height: 400), bars: bars, lastX: 990, spacing: 10,
                 top: 120, range: 40, interval: frame, instrument: mes)
}

@Test func drawingAnchorsUsePriceAndTime() throws {
    let source = geometry()
    let p = CGPoint(x: 400, y: 132)
    let anchor = source.anchor(p, snap: false)
    #expect(anchor.time == sample(40).time && anchor.price == 106.75)
    #expect(source.anchor(p, snap: true).price == 108)
    let older = geometry((-400..<100).map(sample))
    #expect(older.point(anchor) == source.point(anchor))
    let hourly = geometry(stride(from: 0, through: 96, by: 12).map(sample), frame: .hour)
    #expect(abs(hourly.point(anchor).x - (990 - 56.0 / 12 * 10)) < 0.001)
    #expect(hourly.point(anchor).y == source.point(anchor).y)
    let future = source.anchor(CGPoint(x: 1000, y: 100), snap: true)
    #expect(future.time == sample(100).time && source.point(future).x == 1000)
    let zone = ChartDrawing(symbol: "MES", tool: .zone, start: anchor, end: future)
    let moved = source.moved(zone, from: p, to: CGPoint(x: 370, y: 162), snap: false)
    #expect(moved.start.time == sample(37).time && moved.start.price == 103.75)
    #expect(moved.end?.time == sample(97).time && moved.end?.price == 107)
    let shape = DrawingShape(zone, scale: source, compact: false)
    #expect(shape.hit(CGPoint(x: 600, y: 115), selected: false) == nil)
    #expect(shape.hit(CGPoint(x: 600, y: 100), selected: false) == .body)
    #expect(shape.hit(source.point(future), selected: true) == .end)
}

@Test func drawingOutsideChartEdges() {
    let source = geometry()
    let outside = DrawingAnchor(time: sample(-50).time, price: 138)
    let inside = DrawingAnchor(time: sample(73).time, price: 104)
    let trend = ChartDrawing(symbol: "MES", tool: .trend, start: outside, end: inside)
    let moved = source.moved(trend, from: CGPoint(x: 369, y: 60), to: CGPoint(x: 399, y: 110), snap: false)
    #expect(moved.start == DrawingAnchor(time: sample(-47).time, price: 133))
    #expect(moved.end == DrawingAnchor(time: sample(76).time, price: 99))
    let far = DrawingAnchor(time: sample(140).time, price: 100)
    let ray = ChartDrawing(symbol: "MES", tool: .ray, start: far)
    let shape = DrawingShape(ray, scale: source, compact: false)
    #expect(shape.label.isNull && shape.hit(CGPoint(x: 999, y: 200), selected: false) == nil)
    let level = ChartDrawing(symbol: "MES", tool: .level, start: far)
    let snapped = source.moved(level, from: CGPoint(x: 800, y: 200), to: CGPoint(x: 810, y: 127), snap: true)
    #expect(snapped.start.time == far.time && snapped.start.price == 108)
}

@Test func drawingTradingDayAndSessionGaps() throws {
    let formatter = ISO8601DateFormatter()
    func stamp(_ s: String) throws -> Int { Int(try #require(formatter.date(from: s)).timeIntervalSince1970) }
    let friday = try stamp("2026-03-06T06:00:00Z")
    let sunday = try stamp("2026-03-08T22:00:00Z") // 17:00 Chicago after spring DST
    let monday = try stamp("2026-03-09T05:00:00Z")
    let bars = [friday, monday].map { Candle(time: $0, open: 100, high: 105, low: 98, close: 102, volume: 1) }
    let daily = geometry(bars, frame: .day)
    #expect(daily.point(DrawingAnchor(time: sunday, price: 100)).x == 990)
    #expect(daily.point(DrawingAnchor(time: friday, price: 100)).x == 980)
    let scale = geometry(bars)
    let span = ChartDrawing(symbol: "MES", tool: .measure, start: scale.anchor(CGPoint(x: 980, y: 180), snap: false),
                            end: scale.anchor(CGPoint(x: 990, y: 200), snap: false))
    let shape = DrawingShape(span, scale: scale, compact: false)
    #expect(shape.title == "-2.00 pt  (-1.96%)   ·   -$10.00 / contract")
    #expect(shape.detail == "-8 ticks   ·   1 candle   ·   2d 23h")
}

@Test func drawingRulerCountsChartCandlesAndInstrumentTicks() {
    let scale = geometry()
    let start = DrawingAnchor(time: sample(42).time, price: 100)
    var ruler = ChartDrawing(symbol: mes.id, tool: .measure, start: start, end: start)
    let flat = DrawingShape(ruler, scale: scale, compact: false)
    #expect(flat.title == "0.00 pt  (0.00%)   ·   $0.00 / contract")
    #expect(flat.detail == "0 ticks   ·   0 candles   ·   0m")
    ruler.end?.price += 0.25
    let one = DrawingShape(ruler, scale: scale, compact: false)
    #expect(one.title.hasSuffix("+$1.25 / contract"))
    #expect(one.detail == "+1 tick   ·   0 candles   ·   0m")
    ruler.end = DrawingAnchor(time: sample(30).time, price: 99.75)
    let reverse = DrawingShape(ruler, scale: scale, compact: false)
    #expect(reverse.title.hasSuffix("-$1.25 / contract"))
    #expect(reverse.detail == "-1 tick   ·   12 candles   ·   1h")
    let older = geometry((-400..<100).map(sample))
    #expect(DrawingShape(ruler, scale: older, compact: true).detail == reverse.detail)
    let fifteen = geometry(stride(from: 0, through: 99, by: 3).map(sample), frame: .fifteen)
    let slower = DrawingShape(ruler, scale: fifteen, compact: false)
    #expect(slower.title == reverse.title && slower.detail == "-1 tick   ·   4 candles   ·   1h")
    #expect(scale.candleDistance(from: 970, to: 1100) == 2)
    #expect(scale.candleDistance(from: 1100, to: 1200) == 0)

    let qqq = Instrument.catalog[1]
    let stock = ChartDrawing(symbol: qqq.id, tool: .measure,
                             start: DrawingAnchor(time: sample(0).time, price: 100.01),
                             end: DrawingAnchor(time: sample(2).time, price: 100.16))
    let quote = stock.measurement(instrument: qqq, candles: 2)
    #expect(quote.move == "+0.15 pt  (+0.15%)")
    #expect(quote.detail == "+15 ticks   ·   2 candles   ·   10m")
}

@Test @MainActor func drawingWorkbookSurvivesTabsAndRestart() throws {
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let work = model.current
    let book = model.drawings
    let start = DrawingAnchor(time: epoch, price: 6000)
    let a = ChartDrawing(symbol: mes.id, workspace: work.drawingID, tool: .level, start: start)
    var b = ChartDrawing(symbol: mes.id, tool: .ray, start: start)
    book.put(a)
    book.put(b)
    model.setLayout(.columns)
    model.addWindow()
    for pane in work.active {
        #expect(model.drawingLayer(pane.store.instrument).visible == [a, b])
    }
    let german = try #require(Instrument.find("IBIS:SAP"))
    let adr = try #require(Instrument.find("SAP"))
    book.put(ChartDrawing(symbol: german.id, tool: .vertical, start: start))
    #expect(model.drawingLayer(adr).visible.isEmpty)
    #expect(model.drawingLayer(german).visible.count == 1)
    model.duplicate(work)
    let copy = model.current
    let local = try #require(model.drawingLayer(mes).visible.first { $0.workspace != nil })
    #expect(local.workspace == copy.drawingID && local.id != a.id)
    #expect(model.drawingLayer(mes).visible.contains(b))
    book.remove(local)
    b.label = "Peak"
    book.put(b)
    model.select(work)
    #expect(model.drawingLayer(mes).visible == [a, b])
    model.nameWorkspace("Renamed", renaming: true)
    model.move(work, to: 1)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.current.drawingID == work.drawingID && restored.current.name == "Renamed")
    #expect(restored.drawingLayer(mes).visible == [a, b])
    restored.removeCurrent()
    #expect(restored.drawingLayer(mes).visible == [b])
    #expect(!restored.drawings.items.contains(a))
    restored.drawings.hideAll = true
    #expect(restored.drawingLayer(mes).visible.isEmpty)
    restored.drawings.hideAll = false
    #expect(restored.drawingLayer(mes, editable: false).visible == [b])
    restored.createOverview("Tiles", instruments: [mes])
    #expect(restored.current.overview?.showDrawings != true)
    restored.updateOverview(showDrawings: true)
    #expect(restored.current.overview?.showDrawings == true)
}

@Test @MainActor func drawingQuickMeasureOverExistingLine() throws {
    _ = NSApplication.shared
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let book = DrawingBook(defaults: defaults)
    let plot = CandlePlot()
    let drawing = plot.drawing
    let scale = geometry()
    let a = CGPoint(x: 200, y: 200), b = CGPoint(x: 800, y: 100)
    let line = ChartDrawing(symbol: "MES", tool: .level, start: scale.anchor(a, snap: false))
    book.put(line)
    book.history.removeAllActions()
    drawing.attach(to: plot, layer: DrawingLayer(book: book, workspace: UUID(), symbol: "MES", editable: true))
    drawing.scale = scale
    #expect(drawing.hit(a)?.0 == line)
    #expect(!drawing.down(CGPoint(x: 1100, y: 200), snap: false, clicks: 1, measure: true))
    #expect(drawing.tool == nil)
    #expect(drawing.down(a, snap: false, clicks: 1, measure: true))
    drawing.up(b, snap: false)
    let shape = DrawingShape(try #require(drawing.measurement), scale: scale, compact: false)
    #expect(shape.title == "+10.00 pt  (+10.00%)   ·   +$50.00 / contract")
    #expect(shape.detail == "+40 ticks   ·   60 candles   ·   5h")
    #expect(book.items == [line] && !book.history.canUndo)
    #expect(!drawing.down(b, snap: false, clicks: 1))
    #expect(drawing.measurement == nil)
    for p in [b, a] {
        #expect(drawing.down(p, snap: false, clicks: 1, measure: true))
        drawing.up(p, snap: false)
    }
    #expect(drawing.measurement?.end == line.start && drawing.tool == nil)
    plot.cancelOperation(nil)
    #expect(drawing.measurement == nil && !book.history.canUndo)
}

@Test @MainActor func drawingGesturesAndHistory() throws {
    _ = NSApplication.shared
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let book = DrawingBook(defaults: defaults), workspace = UUID()
    let plot = CandlePlot()
    let tool = plot.drawing
    func attach(_ editable: Bool = true) {
        tool.attach(to: plot, layer: DrawingLayer(book: book, workspace: workspace, symbol: "MES", editable: editable))
        tool.scale = geometry()
    }
    let a = CGPoint(x: 200, y: 200), b = CGPoint(x: 800, y: 100)
    func click(_ p: CGPoint, count: Int = 1) {
        #expect(tool.down(p, snap: false, clicks: count))
        tool.up(p, snap: false)
    }
    attach()
    tool.choose(.trend)
    click(a)
    #expect(book.items.isEmpty && tool.tool == .trend)
    tool.move(b, snap: false)
    click(b)
    let line = try #require(book.items.first)
    #expect(line.workspace == workspace && line.start.price == 100 && line.end?.price == 110)
    attach()
    #expect(tool.down(b, snap: false, clicks: 1))
    tool.move(CGPoint(x: 750, y: 150), snap: true)
    tool.up(CGPoint(x: 700, y: 127), snap: true)
    #expect(book.items[0].start == line.start && book.items[0].end?.price == 108)
    book.history.undo()
    #expect(book.items == [line])
    book.history.redo()
    #expect(book.items[0].end?.price == 108)
    attach()
    tool.deleteSelection()
    #expect(book.items.isEmpty)
    book.history.undo()
    var locked = try #require(book.items.first)
    locked.locked = true
    book.put(locked)
    attach()
    #expect(!tool.down(a, snap: false, clicks: 1))
    tool.deleteSelection()
    #expect(book.items == [locked])
    tool.choose(.measure)
    #expect(tool.down(a, snap: false, clicks: 1))
    tool.up(b, snap: false)
    let ruler = DrawingShape(try #require(tool.measurement), scale: geometry(), compact: false)
    #expect(ruler.title.hasSuffix("+$50.00 / contract"))
    #expect(ruler.detail == "+40 ticks   ·   60 candles   ·   5h")
    #expect(book.items == [locked])
    tool.cancel()
    #expect(tool.measurement == nil)
    tool.global = true
    for kind in [DrawingTool.level, .ray, .vertical, .zone, .note] {
        tool.choose(kind)
        click(a)
        if kind == .zone { click(b) }
        if kind == .note {
            var draft = try #require(tool.editor)
            draft.label = "Test"
            book.put(draft)
            tool.editor = nil
        }
        #expect(book.items.last?.tool == kind && book.items.last?.workspace == nil)
    }
    attach()
    click(a, count: 2)
    #expect(tool.editor?.label == "Test")
    attach(false)
    #expect(!tool.down(a, snap: false, clicks: 1))
    #expect(tool.menu(at: a) == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func drawingPreviews() throws {
    _ = NSApplication.shared
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let view = model.current.selected.plot
    view.frame = CGRect(x: 0, y: 0, width: 945, height: 390)
    var demo = Demo(mes, .five)
    let bars = demo.history(at: Date(timeIntervalSince1970: Double(epoch)), close: 6200)
    var indicators = Indicators()
    indicators.clear()
    let book = model.drawings
    func render(_ plot: NSView, _ filename: String) throws {
        plot.layoutSubtreeIfNeeded()
        let bitmap = try #require(plot.bitmapImageRepForCachingDisplay(in: plot.bounds))
        plot.cacheDisplay(in: plot.bounds, to: bitmap)
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
        try bitmap.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(filename + ".png"))
    }
    func configure(_ dark: Bool) {
        view.drawing.attach(to: view, layer: model.drawingLayer(mes))
        view.configure(bars, price: nil, instrument: mes, interval: .five, compact: false, dark: dark, indicators: indicators)
    }
    configure(false)
    try render(view, "drawing-plain")
    let scale = try #require(view.drawing.scale)
    func anchor(_ x: CGFloat, _ y: CGFloat) -> DrawingAnchor { scale.anchor(CGPoint(x: x, y: y), snap: false) }
    book.put(ChartDrawing(symbol: mes.id, tool: .level, start: anchor(450, 63), label: "Prior high", color: 0x673ab7, stroke: .dashed))
    let zone = ChartDrawing(symbol: mes.id, workspace: model.current.drawingID, tool: .zone, start: anchor(140, 230),
                            end: anchor(650, 290), label: "Pullback zone")
    book.put(zone)
    book.put(ChartDrawing(symbol: mes.id, tool: .trend, start: anchor(330, 330), end: anchor(770, 233), color: 0x009688))
    book.put(ChartDrawing(symbol: mes.id, tool: .note, start: anchor(100, 145), label: "Morning range", color: 0))
    configure(false)
    view.drawing.selected = zone.id
    try render(view, "drawing-light")
    configure(true)
    view.drawing.choose(.measure)
    #expect(view.drawing.down(CGPoint(x: 510, y: 190), snap: false, clicks: 1))
    view.drawing.up(CGPoint(x: 750, y: 99), snap: false)
    try render(view, "drawing-dark")
    view.frame.size = CGSize(width: 412, height: 194)
    view.configure(bars, price: nil, instrument: mes, interval: .five, compact: true, dark: false, indicators: indicators)
    try render(view, "measurement-base")
    let compact = try #require(view.drawing.scale)
    #expect(view.drawing.down(CGPoint(x: 330, y: 5), snap: false, clicks: 1, measure: true))
    view.drawing.up(CGPoint(x: 256, y: 94), snap: false)
    let readout = DrawingShape(try #require(view.drawing.measurement), scale: compact, compact: true)
    #expect(compact.area.contains(readout.label) && readout.label.minY > readout.box.maxY)
    try render(view, "measurement-compact")
    view.drawing.attach(to: view, layer: model.drawingLayer(mes, editable: false))
    for overview in [false, true] {
        view.frame.size = overview ? CGSize(width: 290, height: 145) : CGSize(width: 470, height: 250)
        view.configure(bars, price: nil, instrument: mes, interval: .five, compact: true, dark: true, indicators: indicators,
                       overview: overview ? OverviewOptions(showDrawings: true) : nil)
        try render(view, overview ? "drawing-tile" : "drawing-quick")
        #expect(!view.drawing.editable && view.drawing.measurement == nil)
    }
    let panel = NSHostingView(rootView: DrawingPanel(drawing: view.drawing, book: book, workspace: model.current.drawingID,
                                              instrument: mes, accent: .indigo, close: {}).background(Color(nsColor: .windowBackgroundColor)))
    panel.frame.size = panel.fittingSize
    try render(panel, "drawing-panel")
    let editor = NSHostingView(rootView: DrawingEditor(item: zone, book: book, workspace: model.current.drawingID, instrument: mes) { _ in }
        .background(Color(nsColor: .windowBackgroundColor)))
    editor.frame.size = editor.fittingSize
    try render(editor, "drawing-editor")
    model.store.select(.catalog[1], .fifteen)
    model.settings.toggleInterval(.thirty)
    let narrow = NSHostingView(rootView: Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}))
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 825, height: 490), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = narrow
    try render(narrow, "drawing-narrow")
    #expect(view.window === window && view.drawing.editable)
}
