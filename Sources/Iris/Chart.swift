import SwiftUI

enum OscillatorPane: Hashable, Codable { case rsi, wave, study(UUID) }

struct PaneScale: Equatable {
    var center: Double
    var span: Double

    func value(at fraction: Double) -> Double { center + (0.5 - fraction) * span }
    func fraction(at value: Double) -> Double { 0.5 + (center - value) / span }

    func zoomed(by factor: Double, at anchor: Double, fit: PaneScale) -> PaneScale {
        let next = min(fit.span * 4, max(fit.span / 8, span / factor))
        return PaneScale(center: value(at: anchor) - (0.5 - anchor) * next, span: next)
    }
}

struct Viewport {
    var paneScales = [OscillatorPane: PaneScale]()
    var paneHeights = [OscillatorPane: CGFloat]() // Fractions of the chart height.
    var tileBars: CGFloat?
    var spacing: CGFloat = 10
    static func initialSpacing(_ interval: Interval, compact: Bool) -> CGFloat {
        if interval == .month { return compact ? 12 : 20 }
        return compact ? 8 : 10
    }
    var offset: CGFloat = 0  // Bars back from the newest candle. Negative values leave space after it.
    // Fractions of the fitted price range, measured down from its top.
    private(set) var priceOffset: Double = 0
    private(set) var priceSpan: Double = 1
    private(set) var pinnedPrices: (top: Double, range: Double)?
    var canPanPrice: Bool { priceSpan != 1 || pinnedPrices != nil }

    func limited(width: CGFloat, count: Int) -> CGFloat {
        let visible = max(0, width / spacing)
        // Keep the last three candles in view when dragging left.
        return min(max(offset, min(0, 2 - visible)), max(0, CGFloat(count - 1) - visible))
    }

    mutating func zoom(factor: CGFloat, fromRight: CGFloat, limits: ClosedRange<CGFloat> = 2.5...58) {
        let anchor = offset + fromRight / spacing
        spacing = min(limits.upperBound, max(limits.lowerBound, spacing * factor))
        let shifted = anchor - fromRight / spacing
        // Zooming out on a chart following the latest bar should not introduce a gap.
        offset = offset < 0 ? shifted : max(0, shifted)
    }

    mutating func zoomPrice(factor: Double, fromTop: Double) {
        let next = min(4, max(0.125, priceSpan / factor))
        let start = priceOffset + fromTop * (priceSpan - next)
        // Once the user positions the chart, zoom around that position without snapping back.
        priceOffset = pinnedPrices == nil ? min(max(0, 1 - next), max(min(0, 1 - next), start)) : start
        priceSpan = next
    }

    mutating func panPrice(by fraction: Double, fit: (top: Double, range: Double)) {
        guard canPanPrice else { return }
        pinnedPrices = pinnedPrices ?? fit
        priceOffset -= fraction * priceSpan
    }

    mutating func fitPrice() {
        pinnedPrices = nil
        priceOffset = 0
        priceSpan = 1
    }

    mutating func follow(_ other: Viewport, fit: (top: Double, range: Double)?) {
        offset = other.offset
        tileBars = other.tileBars
        priceOffset = other.priceOffset
        priceSpan = other.priceSpan
        // Never copy an absolute price range between instruments.
        pinnedPrices = other.pinnedPrices == nil ? nil : (pinnedPrices ?? fit)
    }
}

struct Chart: NSViewRepresentable {
    let plot: CandlePlot
    let sessions: SessionBars
    let price: Double?
    let instrument: Instrument
    let interval: Interval
    let compact: Bool
    let timeZone: TimeZone
    let indicators: Indicators
    let simulation: HullSimulation?
    @Binding var inspected: Candle?
    let requestOlder: (Int) -> Void
    var wavePending = false
    var waveClose: Int?
    var activate: (() -> Void)? = nil
    var overview: OverviewOptions? = nil
    var timeline: OverviewTimeline? = nil
    var candleEnd: ((Int) -> Int)? = nil
    var alerts: AlertLayer? = nil
    var limitOrder: ((_ price: Double, _ buy: Bool) -> Void)? = nil
    var alertCandle: Int? = nil
    var drawings: DrawingLayer? = nil
    var account = AccountOverlay()
    var practice: IrisPaper?
    var paperChart: PaperChart?
    var countdown: String?
    @Environment(\.colorScheme) var scheme

    // SwiftUI can briefly create two placements of the same pane while switching tabs.
    // Only the placement in the window should own the pane's retained plot.
    final class Host: NSView {
        var plot: CandlePlot? {
            didSet {
                if oldValue !== plot, oldValue?.superview === self { oldValue?.removeFromSuperview() }
                attach()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        private func attach() {
            guard window != nil, let plot, plot.superview !== self else { return }
            plot.frame = bounds
            plot.autoresizingMask = [.width, .height]
            addSubview(plot)
        }
    }

    func makeNSView(context: Context) -> Host { Host() }

    @ViewBuilder func priceCountdown(store: MarketStore, enabled: Bool) -> some View {
        if enabled {
            TimelineView(CandleCountdown.schedule) { context in
                withCountdown(store.candleSecondsLeft(at: context.date))
            }
        } else {
            self
        }
    }

    private func withCountdown(_ seconds: Int?) -> Chart {
        var chart = self
        chart.countdown = seconds.map(CandleCountdown.label)
        return chart
    }

    func updateNSView(_ host: Host, context: Context) {
        host.plot = plot
        let view = plot
        view.practice = practice
        view.paperChart = paperChart
        view.countdown = countdown
        view.account = account
        view.alerts = alerts
        view.limitOrder = limitOrder
        view.drawing.attach(to: plot, layer: drawings)
        view.configure(sessions.displayed, price: price, instrument: instrument, interval: interval,
                       compact: compact, dark: scheme == .dark, indicators: indicators, simulation: simulation,
                       timeZone: timeZone, sessions: sessions, overview: overview, wavePending: wavePending, waveClose: waveClose)
        view.alertCandle = alertCandle
        view.candleEnd = candleEnd
        view.link(timeline)
        let selection = $inspected
        view.activate = activate
        view.requestOlder = requestOlder
        view.inspect = { if selection.wrappedValue != $0 { selection.wrappedValue = $0 } }
    }
}

enum Ink {
    static func accent(_ dark: Bool) -> NSColor { color(dark ? 0xaaa1ff : 0x6251ce) }
    static func overlay(_ rgb: Int, dark: Bool) -> NSColor {
        if rgb == 0 && dark { return color(0xedf0f5) }
        if rgb == 0xffffff && !dark { return color(0x697586) }
        if rgb == 0x673ab7 && dark { return color(0xa684f4) }
        if rgb == 0x2962ff && dark { return color(0x578aff) }
        return color(rgb)
    }

    // Small quote text needs more contrast on white than a filled candle does.
    static func movement(_ change: Double, dark: Bool) -> Color {
        guard change != 0 else { return .secondary }
        if dark { return Color(nsColor: change > 0 ? up(true) : down(true)) }
        return Color(nsColor: color(change > 0 ? 0x00715f : 0xc42244))
    }

    static func up(_ dark: Bool) -> NSColor { dark ? color(0x20c7a6) : color(0x00977f) }
    static func down(_ dark: Bool) -> NSColor { dark ? color(0xff667b) : color(0xe1495b) }
    static func surface(_ dark: Bool) -> NSColor { color(dark ? 0x141820 : 0xffffff) }
    static func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

struct ChartAlertHandle {
    let line: AlertLayer.Line
    let y: CGFloat
    let bell: CGRect
}

private struct AlertDrag {
    let handle: ChartAlertHandle
    let scale: DrawingScale
    let start: CGPoint
    var point: CGPoint

    var moved: Bool { abs(point.y - start.y) >= 2 }
    var preview: AlertLayer.Line? {
        guard moved else { return handle.line }
        let p = CGPoint(x: point.x, y: handle.y + point.y - start.y)
        return handle.line.moved(to: scale.anchor(p, snap: false).price)
    }
}

final class CandlePlot: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    let drawing = DrawingInteraction()
    var alerts: AlertLayer? {
        didSet {
            guard alerts?.lines != oldValue?.lines else { return }
            if let alertDrag, alerts?.lines.contains(alertDrag.handle.line) != true { self.alertDrag = nil }
            alertHandles.removeAll()
            needsDisplay = true
        }
    }
    private(set) var alertHandles = [ChartAlertHandle]()
    private var alertDrag: AlertDrag?
    private var hoveredAlert: UUID?
    private var hoveredOrder: ChartOrderLevel?
    private var tradeLabels = [ChartTradeLabel]()
    weak var practice: IrisPaper?
    var limitOrder: ((_ price: Double, _ buy: Bool) -> Void)?
    var limitField: Binding<String>? {
        didSet { needsDisplay = true }
    }
    private var limitClick: Double?
    var paperChart: PaperChart?
    var account = AccountOverlay() {
        didSet {
            if oldValue.editable != account.editable || oldValue.pendingLimit != account.pendingLimit {
                orderHandles.removeAll()
                orderDrag = nil
                orderNotice = nil
                needsDisplay = true
            }
        }
    }
    private(set) var orderHandles = [ChartOrderHandle]()
    private(set) var orderDrag: ChartOrderDrag?
    private var orderNotice: String?
    private var pendingFill: BrokerFill?

    var drawingCompact: Bool { compact }
    var canChooseDrawing: Bool {
        drawing.editable && !data.isEmpty && drag == nil && orderDrag == nil && alertDrag == nil && !drawing.busy && drawing.editor == nil
    }
    // Keep the text editor active until a chart click has supplied its price.
    private var ordersEditable: Bool { drawing.editable || (overview != nil && account.pendingLimit != nil) }
    override var acceptsFirstResponder: Bool { (ordersEditable || alertDrag != nil) && limitField == nil }

    private var data = [Candle]()
    private var chartHours = TradingHours.extended
    private var lastExtendedBar: Candle?
    private var levelPrices = [Date: (high: Double, low: Double)]()
    private var price: Double?
    var countdown: String?
    private var interval = Interval.five
    private var instrument = Instrument.catalog[0]
    private var compact = false
    private(set) var overview: OverviewOptions?
    private weak var timeline: OverviewTimeline?
    private var dark = false
    private(set) var indicators = Indicators()
    private var periods: TradingPeriods?
    private(set) var wavePoints = [WaveTrend.Point?]()
    private var wavePending = false
    private var formingWaveBar = false
    private var oscillator = [RSISettings.Point?]()
    private(set) var priceLines = [PriceLine]()
    private var nativeLines = [PriceLine]()
    private var studyTask: Task<Void, Never>?
    private(set) var studyPlots = [StudyPlot]()
    private var studyIDs = [OscillatorPane]()
    private var studyClosed = false
    private var studySource = [Candle]()
    private var simulation: HullSimulation?
    private var hasWave: Bool { !wavePoints.isEmpty }
    private(set) var selectedTrade: HullSimulation.Trade?
    private(set) var tradeMarks = [TradeMark]()
    private(set) var accountTradeMarks = [AccountTradeMark]()
    private(set) var port = Viewport()
    private var tracking: NSTrackingArea?
    private static weak var cursorOwner: CandlePlot?
    private var chartCursor: NSCursor?
    private var pointer: CGPoint?
    private enum DragMode {
        case zoom(Axis), pan(movesPrice: Bool, pane: OscillatorPane?)
        case resize(OscillatorPane, initialHeight: CGFloat, otherHeight: CGFloat)
    }
    private var drag: (mode: DragMode, point: CGPoint, initial: Viewport, moved: Bool)?
    private var calendar = Calendar(identifier: .gregorian)
    private let timeLabel = DateFormatter()
    private let dateLabel = DateFormatter()
    private let crossLabel = DateFormatter()
    private let syncDateLabel = DateFormatter()
    private let syncTimeLabel = DateFormatter()
    var inspect: ((Candle?) -> Void)?
    var activate: (() -> Void)?
    var requestOlder: ((Int) -> Void)?
    var candleEnd: ((Int) -> Int)?

    private var right: CGFloat { bounds.width - (overview != nil ? 56 : compact ? 67 : 84) }
    private var latestX: CGFloat { right - (overview == nil ? min(54, max(14, right * 0.057)) : port.spacing / 2) }
    private var visibleTrade: HullSimulation.Trade? {
        guard !account.hidden, let trade = selectedTrade, x(trade.exit) >= 0, x(trade.position.entry) < right else { return nil }
        return trade
    }
    var tradeStripHeight: CGFloat {
        guard visibleTrade != nil else { return 0 }
        return compact || right < 440 || bounds.height < (hasWave ? 450 : indicators.rsi ? 370 : 280) ? 44 : 0
    }
    private var chartBottom: CGFloat { bounds.height - tradeStripHeight }
    private var bottom: CGFloat { chartBottom - (overview != nil ? 21 : compact ? 26 : 34) }
    private var paneMinimum: CGFloat {
        min(compact ? 48 : 64, max(0, bottom - priceTop) * 0.24, paneBudget / CGFloat(max(1, panes.count)))
    }
    private var panes = [OscillatorPane]()
    private func updatePanes() {
        panes = indicators.orderedPanes(studyIDs + (indicators.rsi ? [.rsi] : []) + (hasWave ? [.wave] : []))
    }
    private func start(_ pane: OscillatorPane) -> CGFloat {
        var edge = bottom
        for p in panes.reversed() {
            edge -= paneHeight(p)
            if p == pane { break }
        }
        return edge
    }
    private func panePlot(_ pane: OscillatorPane) -> (top: CGFloat, height: CGFloat) {
        if pane == .rsi { return (rsiTop,rsiHeight) }
        if pane == .wave { return (waveTop,waveHeight) }
        let inset: CGFloat = compact ? 14 : 18
        return (start(pane)+inset,max(1,paneHeight(pane)-inset-3))
    }
    private var paneBudget: CGFloat { max(0, bottom - priceTop - min(compact ? 64 : 90, (bottom - priceTop) * 0.45)) }
    private func paneHeight(_ pane: OscillatorPane) -> CGFloat {
        if !studyIDs.isEmpty {
            let list = panes
            let fallback = min(compact ? 0.31 : 0.28, 0.44 / Double(list.count))
            func desired(_ key: OscillatorPane) -> CGFloat { max(paneMinimum, bottom * (port.paneHeights[key] ?? fallback)) }
            let total = list.reduce(CGFloat.zero) { $0 + desired($1) }
            return desired(pane) * min(1,paneBudget / max(total,1))
        }
        let both = indicators.rsi && hasWave
        let fallback: CGFloat = both ? (compact ? 0.225 : 0.205) : (compact ? 0.31 : 0.28)
        let desired = bottom * (port.paneHeights[pane] ?? fallback)
        let last = panes.last ?? .wave
        let reserved = !both ? 0 : pane == last ? paneMinimum : paneHeight(last)
        return min(paneBudget - reserved, max(paneMinimum, desired))
    }
    var waveStart: CGFloat { hasWave ? start(.wave) : bottom }
    var priceBottom: CGFloat { panes.first.map(start) ?? bottom }
    private var waveTop: CGFloat { waveStart + (compact ? 17 : 21) }
    private var waveHeight: CGFloat { max(1, paneHeight(.wave) - (compact ? 17 : 21) - 8) }
    private var planHeight: CGFloat = 0
    private var indicatorHeight: CGFloat {
        if overview != nil { return 0 }
        if compact && bounds.height < 210 && tradeStripHeight > 0 { return 0 }
        return priceLines.isEmpty && simulation == nil ? 0 : (compact ? 17 : 23)
    }
    private var legendHeight: CGFloat { indicatorHeight + planHeight }
    private var priceTop: CGFloat { legendHeight + (indicators.sessions && !interval.weeklyLevels ? (compact ? 16 : 21) : 0) }
    private var priceHeight: CGFloat { max(1, priceBottom - priceTop) }
    private var priceAxis: CGRect {
        CGRect(x: right, y: priceTop, width: bounds.width - right, height: priceHeight)
    }
    func containsPlot(_ point: CGPoint) -> Bool {
        point.x < right && point.y >= priceTop && point.y < priceBottom
    }
    private var rsiTop: CGFloat { start(.rsi) + (compact ? 13 : 18) }
    private var rsiHeight: CGFloat { max(1, paneHeight(.rsi) - (compact ? 13 : 18) - 3) }
    private var waveFit = PaneScale(center: 0, span: 160)

    private func pane(at point: CGPoint) -> OscillatorPane? {
        guard point.y < bottom else { return nil }
        return panes.last { point.y >= start($0) }
    }

    private func divider(at point: CGPoint) -> OscillatorPane? {
        panes.first { abs(point.y - start($0)) <= 4 }
    }

    private func fit(_ pane: OscillatorPane) -> PaneScale {
        if case .study = pane, let plot = studyPlots.first(where: { $0.panel == pane }) { return plot.axis }
        return pane == .wave ? waveFit : PaneScale(center: 50, span: 100)
    }

    private func scale(_ pane: OscillatorPane) -> PaneScale { port.paneScales[pane] ?? fit(pane) }

    private func paneFraction(_ y: CGFloat, in pane: OscillatorPane) -> CGFloat {
        let area = panePlot(pane)
        return (y - area.top) / area.height
    }

    private var offset: CGFloat {
        if alertCandle != nil {
            // Even the first and last candles of a short event snapshot can be centered.
            let newest = (right / 2 - latestX) / port.spacing
            return min(max(newest, port.offset), newest + CGFloat(max(0, data.count - 1)))
        }
        return port.limited(width: latestX - port.spacing / 2, count: data.count)
    }
    private func columnX(_ slot: CGFloat) -> CGFloat {
        latestX + (slot - CGFloat(data.count - 1) + offset) * port.spacing
    }
    func x(_ i: Int) -> CGFloat { columnX(CGFloat(i)) }

    private func index(_ x: CGFloat) -> Int {
        let target = data.count - 1 + Int(((x - latestX) / port.spacing - offset).rounded())
        return min(data.count - 1, max(0, target))
    }

    private func lowerBound(_ time: Int, by key: (Candle) -> Int) -> Int {
        var lo = 0, hi = data.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if key(data[mid]) < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func timeKey(_ bar: Candle) -> Int { OverviewTimeline.key(bar.time, daily: !interval.isIntraday) }

    var rightEdgeTime: Int? {
        guard !data.isEmpty else { return nil }
        return timeKey(data[index(latestX)])
    }

    var prefetchTime: Int? {
        guard !data.isEmpty, right > 0 else { return nil }
        let margin = max(12 * port.spacing, latestX / 4)
        return data[index(-margin)].time
    }

    func link(_ next: OverviewTimeline?) {
        guard timeline != nil || next != nil else { return }
        if timeline !== next {
            timeline?.hover(nil, from: self)
            timeline = next
            pointer = nil
            cursorChanged()
        }
        next?.refresh()
        if let next { follow(next.view, anchor: next.anchor) }
    }

    func follow(_ view: Viewport, anchor: Int?) {
        guard timeline != nil, let overview else { return }
        let pin = view.pinnedPrices != nil && port.pinnedPrices == nil && !data.isEmpty && right > 0
        let fit = pin ? fittedPrices(index(0)...index(right), levels: []) : nil
        port.follow(view, fit: fit)
        if let anchor, !data.isEmpty {
            let next = lowerBound(anchor, by: timeKey)
            let i = next < data.count && timeKey(data[next]) == anchor ? next : max(0, next - 1)
            port.offset = CGFloat(data.count - 1 - i) + view.offset - view.offset.rounded()
        }
        if right > 0 { port.spacing = right / (view.tileBars ?? CGFloat(overview.bars)) }
        needsDisplay = true
    }

    private var localHoveredIndex: Int? {
        guard let pointer, !data.isEmpty else { return nil }
        let i = index(pointer.x)
        return abs(pointer.x - x(i)) <= port.spacing / 2 ? i : nil
    }

    // Match intraday instants to the containing candle. Calendar candles
    // share trading dates, and a date on an intraday chart selects its first bar.
    private var synchronizedCursor: (position: CGFloat, index: Int?)? {
        guard let timeline, let stamp = timeline.cursor, !data.isEmpty else { return nil }
        let key: (Candle) -> Int
        let target: Int
        if interval.isIntraday {
            key = timeline.cursorIsDate ? { self.instrument.historyDay($0.time) } : { $0.time }
            target = timeline.cursorIsDate ? stamp / 86400 : stamp
        } else {
            key = timeKey
            let day = timeline.cursorIsDate ? stamp : instrument.historyDay(stamp) * 86400 + 43200
            let period = interval.calendarStart(day, zone: TimeZone(secondsFromGMT: 0)!)
            target = OverviewTimeline.key(period, daily: true)
        }
        let next = lowerBound(target, by: key)
        if next < data.count, key(data[next]) == target { return (x(next), next) }
        if interval.isIntraday, !timeline.cursorIsDate, next > 0 {
            let bar = data[next - 1]
            let end = bar.coveredUntil ?? candleEnd?(bar.time) ?? bar.time + interval.seconds
            if stamp < end { return (x(next - 1), next - 1) }
        }
        // A missing timestamp falls between real candles, with no price attached.
        if next == 0 { return (x(0) - port.spacing, nil) }
        if next == data.count { return (x(data.count - 1) + port.spacing, nil) }
        let previous = key(data[next - 1])
        let fraction = CGFloat(target - previous) / CGFloat(key(data[next]) - previous)
        return (x(next - 1) + fraction * port.spacing, nil)
    }

    var hoveredIndex: Int? {
        if timeline != nil { return synchronizedCursor?.index }
        return localHoveredIndex
    }

    func cursorChanged() {
        needsDisplay = true
        // Linking and detaching also happen during SwiftUI view updates.
        // Defer changes to the pane's inspection binding until that update ends.
        if overview == nil {
            Task { @MainActor [weak self] in
                guard let self else { return }
                inspect?(hoveredIndex.map { data[$0] })
            }
        }
    }

    func configure(_ bars: [Candle], price: Double?, instrument: Instrument,
                   interval: Interval, compact: Bool, dark: Bool, indicators: Indicators, simulation: HullSimulation? = nil,
                   timeZone: TimeZone? = nil, sessions: SessionBars? = nil, overview: OverviewOptions? = nil,
                   wavePending: Bool = false, waveClose: Int? = nil) {
        var indicators = indicators
        if instrument.isForex { indicators.volume = false; indicators.vwap = false }
        let tileZoomChanged = self.overview?.bars != overview?.bars
        self.overview = overview
        let hours = sessions?.hours ?? .extended
        let sessionChanged = chartHours != hours
        let latest = sessions?.extended.last
        let changed = self.instrument != instrument || self.interval != interval || bars != data || sessionChanged
            || (indicators.highLow && indicators.hours.highLow == .extended && latest != lastExtendedBar)
        lastExtendedBar = latest
        if changed || simulation == nil { tradeMarks.removeAll(keepingCapacity: true) }
        // Moving the volume sliders only affects drawing. Reuse the calculated indicator series.
        self.indicators.volumeSettings = indicators.volumeSettings
        let previousStudies = self.indicators.studies
        self.indicators.studies = indicators.studies
        let forming = waveClose.map { $0 > Int(Date.now.timeIntervalSince1970) } ?? false
        if changed || formingWaveBar != forming || self.wavePending != wavePending || self.indicators != indicators || simulation?.indicators != self.simulation?.indicators {
            formingWaveBar = forming
            self.wavePending = wavePending
            let inputs = sessions ?? SessionBars(bars, instrument: instrument, interval: interval)
            let other: TradingHours = hours == .extended ? .regular : .extended
            let levels = indicators.hours.highLow.hours(on: hours)
            let vwap = indicators.hours.vwap.hours(on: hours)
            let rsi = indicators.hours.rsi.hours(on: hours)
            func groups(_ input: TradingHours) -> TradingPeriods {
                if !interval.weeklyLevels, let simulation, simulation.inputHours == input { return simulation.periods }
                return TradingPeriods(inputs.bars(input), instrument: instrument, interval: interval)
            }
            periods = indicators.sessions || indicators.highLow || indicators.vwap ? groups(hours) : nil
            let alternate = (indicators.highLow && levels == other) || (indicators.vwap && vwap == other) ? groups(other) : nil
            levelPrices.removeAll(keepingCapacity: true)
            if indicators.highLow {
                let source = inputs.bars(levels)
                for period in (levels == hours ? periods : alternate)?.periods ?? [] {
                    levelPrices[period.date] = (source[period.high].high, source[period.low].low)
                }
            }
            oscillator = indicators.rsi ? inputs.project(StudyEngine.rsi(indicators.settings, inputs.bars(rsi)), from: rsi) : []
            if indicators.waveTrend {
                let input = indicators.wave.session.hours(on: hours)
                let points = indicators.wave.calculate(inputs.bars(input), instrument: instrument, interval: interval,
                                                       hours: input, pending: wavePending, lastClose: waveClose)
                wavePoints = inputs.project(points, from: input)
            } else if let simulation, simulation.indicators.wave?.showPane == true, simulation.wavePoints.count == bars.count {
                wavePoints = simulation.wavePoints
            } else {
                wavePoints = []
            }
            // Draw the chart's own lines last so their colors win when the curves coincide.
            nativeLines = (simulation?.overlays ?? []) + indicators.priceLines(bars, periods: vwap == hours ? periods : alternate,
                                                                               sessions: inputs)
            priceLines = nativeLines + studyPlots.flatMap(\.overlays)
        }
        let studies = indicators.studies
        let now = Int(Date.now.timeIntervalSince1970)
        let closed = !studies.isEmpty && bars.last.map {
            BarBuilder(instrument,interval,simulate:false).closeTime(for:$0.time,hours:hours,demo:false) + 8 <= now
        } == true
        if changed || previousStudies != studies || studyClosed != closed ||
            (!studies.isEmpty && studySource != (sessions?.extended ?? bars)) {
            studyTask?.cancel()
            studyClosed = closed
            studySource = studies.isEmpty ? [] : sessions?.extended ?? bars
            if studies.isEmpty || data.count != bars.count || self.interval != interval ||
                self.instrument != instrument || data.first?.time != bars.first?.time || data.last?.time != bars.last?.time {
                studyPlots = []
                studyIDs = []
                priceLines = nativeLines
            }
            if !studies.isEmpty {
                let inputs = sessions ?? SessionBars(bars,instrument:instrument,interval:interval)
                studyTask = Task.detached(priority:.userInitiated) { [weak self] in
                    let plots = StudyPlot.calculate(studies,inputs,item:instrument,interval:interval,now:now)
                    guard !Task.isCancelled else { return }
                    await self?.applyStudies(plots)
                }
            }
        }
        if let trade = selectedTrade {
            // A history refresh may shift the bar indices. Keep the same entry, never a neighboring trade.
            let stamp = data[trade.position.entry].time
            selectedTrade = self.interval == interval && self.instrument == instrument ? simulation?.trades.first {
                bars[$0.position.entry].time == stamp && $0.position.side == trade.position.side
            } : nil
        }
        self.simulation = simulation
        self.indicators = indicators
        updatePanes()
        // A daily bar's timestamp encodes its exchange date, not a local instant.
        let zone = !interval.isIntraday ? instrument.zone : (timeZone ?? instrument.zone)
        let continuous = bars.last?.mesExpiry != nil
        if self.interval != interval || calendar.timeZone != zone || data.isEmpty || continuous != (data.last?.mesExpiry != nil) {
            calendar.timeZone = zone
            for formatter in [timeLabel, dateLabel, crossLabel, syncDateLabel, syncTimeLabel] {
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = zone
            }
            timeLabel.dateFormat = "HH:mm"
            syncDateLabel.dateFormat = continuous || !interval.isIntraday ? "MMM d ’yy" : "MMM d"
            syncTimeLabel.dateFormat = "HH:mm"
            dateLabel.dateFormat = interval == .month ? "MMM ’yy" : continuous || interval == .week ? "MMM d ’yy" : "MMM d"
            let dateFormat = interval == .month ? "MMMM yyyy" : continuous || !interval.isIntraday ? "EEE, MMM d yyyy" : "EEE, MMM d"
            crossLabel.dateFormat = !interval.isIntraday ? dateFormat : dateFormat + "   HH:mm z"
        }
        let displayZone = timeZone ?? instrument.zone
        if syncDateLabel.timeZone != displayZone {
            syncDateLabel.timeZone = displayZone
            syncTimeLabel.timeZone = displayZone
        }
        if self.instrument != instrument || self.interval != interval || self.compact != compact || data.isEmpty || sessionChanged || tileZoomChanged {
            timeline?.hover(nil, from: self)
            port = Viewport(paneHeights: port.paneHeights, spacing: Viewport.initialSpacing(interval, compact: compact))
            drawing.cancel()
            drawing.scale = nil
            alertDrag = nil
            alertHandles.removeAll()
            hoveredAlert = nil
            hoveredOrder = nil
            tradeLabels.removeAll()
            orderHandles.removeAll()
            orderDrag = nil
            orderNotice = nil
            drag = nil
            pointer = nil
            toolTip = nil
        } else if let last = data.last, let newest = bars.last, newest.time > last.time,
                  let previous = bars.lastIndex(where: { $0.time == last.time }) {
            // Offset is measured from the right. Only new live bars move it,
            // even if a historical page was delivered in the same frame.
            let added = CGFloat(bars.count - 1 - previous)
            if port.offset > 0 { port.offset += added }
            if let drag, drag.initial.offset > 0 { self.drag?.initial.offset += added }
        }
        data = bars
        chartHours = hours
        self.price = price
        self.instrument = instrument
        self.interval = interval
        self.dark = dark
        self.compact = compact
        if let fill = pendingFill {
            if account.focus != fill { pendingFill = nil }
            else if !bars.isEmpty { revealAccountTrade(fill) }
        }
        if changed, timeline?.ownsCursor(self) == true {
            if bars.isEmpty { pointer = nil }
            syncHover()
        }
        needsDisplay = true
    }

    private func applyStudies(_ plots: [StudyPlot]) {
        guard !Task.isCancelled else { return }
        studyPlots = plots
        studyIDs = plots.filter(\.pane).map(\.panel)
        updatePanes()
        priceLines = nativeLines + plots.flatMap(\.overlays)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking); self.tracking = nil }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited,
                                                        .mouseMoved, .cursorUpdate], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    // A native popover can open over a stationary cursor without a chart exit event.
    static func releasePointer() {
        guard let owner = cursorOwner, owner.drag == nil else { return }
        owner.restoreCursor()
        owner.hover(nil)
    }

    private func restoreCursor() {
        // A neighboring chart can get its enter event before this one's exit.
        guard Self.cursorOwner === self else { return }
        Self.cursorOwner = nil
        // Leave native control cursors alone, especially the text insertion beam.
        if let chartCursor, NSCursor.current == chartCursor { NSCursor.arrow.set() }
        chartCursor = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow {
            restoreCursor()
            if newWindow == nil {
                timeline?.hover(nil, from: self)
                account = AccountOverlay()
                pendingFill = nil
            }
            pointer = nil
            alertDrag = nil
            hoveredAlert = nil
            hoveredOrder = nil
            drag = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func orderHandle(at point: CGPoint) -> ChartOrderHandle? {
        guard !orderHandles.isEmpty, practice != nil, ordersEditable, drawing.tool == nil,
              !drawing.busy, drawing.scale?.area.contains(point) == true else { return nil }
        // TP/SL chips sit inside the pending limit badge and take precedence over its drag area.
        if let badge = orderHandles.last(where: { $0.badge.contains(point) }) { return badge }
        let line = orderHandles.filter { $0.line.contains(point) }
            .min { abs($0.line.midY - point.y) < abs($1.line.midY - point.y) }
        return line != nil && drawing.hit(point) == nil ? line : nil
    }

    private func alertHandle(at point: CGPoint) -> ChartAlertHandle? {
        guard !alertHandles.isEmpty, drawing.tool == nil, !drawing.busy,
              drawing.scale?.area.contains(point) == true else { return nil }
        // The bell is always a dedicated target, even on a drawing or order at the same price.
        if let bell = alertHandles.first(where: { $0.bell.contains(point) }) { return bell }
        guard let nearest = alertHandles.min(by: { abs($0.y - point.y) < abs($1.y - point.y) }),
              abs(nearest.y - point.y) <= 5, orderHandle(at: point) == nil, drawing.hit(point) == nil else { return nil }
        return nearest
    }

    private func tradeLabel(at point: CGPoint) -> ChartTradeLabel? {
        tradeLabels.last { $0.badge.contains(point) } ?? tradeLabels.last { $0.line.contains(point) }
    }

    private func accountTrade(at point: CGPoint) -> AccountTrade? {
        guard !account.hidden, drawing.scale?.area.contains(point) == true else { return nil }
        return accountTradeMarks.last { $0.contains(point) }?.trade
    }

    private func cursor(at point: CGPoint) -> NSCursor {
        if alertDrag != nil { return .resizeUpDown }
        if let orderDrag { return orderDrag.cancelling ? .pointingHand : .resizeUpDown }
        switch drag?.mode {
        case .pan: return .closedHand
        case .resize: return .resizeUpDown
        case .zoom(let axis): return axis == .horizontal ? .resizeLeftRight : .resizeUpDown
        case nil: break
        }
        if limitField != nil, containsPlot(point) || priceAxis.contains(point) { return .crosshair }
        if drawing.busy { return drawing.tool == nil ? .closedHand : .crosshair }
        if point.y >= chartBottom { return .pointingHand }
        if divider(at: point) != nil || priceAxis.contains(point) || (point.x >= right && pane(at: point) != nil) { return .resizeUpDown }
        if point.y >= bottom { return .resizeLeftRight }
        guard point.x < right, point.y >= legendHeight else { return .arrow }
        if drawing.tool == nil {
            if alertHandle(at: point) != nil { return .resizeUpDown }
            if let handle = orderHandle(at: point) { return handle.cancelRect.contains(point) ? .pointingHand : .resizeUpDown }
            if let (item, _) = drawing.hit(point) { return item.locked ? .pointingHand : .openHand }
            if tradeLabel(at: point) != nil || accountTrade(at: point) != nil || trade(at: point) != nil { return .pointingHand }
        }
        return .crosshair
    }

    // As first responder for drawing shortcuts, a chart can receive moves over
    // the toolbar, a sibling chart or a control covering the plot.
    private func updateCursor(for event: NSEvent) -> CGPoint? {
        guard let window, event.window === window, let content = window.contentView,
              !data.isEmpty else { restoreCursor(); return nil }
        let point = convert(event.locationInWindow, from: nil)
        // Window-local hit testing cannot see a popover or another floating panel.
        if drag == nil, window.isVisible {
            let screen = window.convertPoint(toScreen: event.locationInWindow)
            guard NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) == window.windowNumber else {
                if Self.cursorOwner === self { Self.releasePointer() }
                return nil
            }
        }
        if drag == nil && !drawing.busy {
            let location = convert(point, to: content.superview)
            guard visibleRect.contains(point), content.hitTest(location) === self else {
                restoreCursor()
                return nil
            }
        }
        let next = cursor(at: point)
        if let previous = Self.cursorOwner, previous !== self { previous.hover(nil) }
        next.set()
        Self.cursorOwner = self
        chartCursor = next
        return point
    }

    override func cursorUpdate(with event: NSEvent) {
        _ = updateCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let point = updateCursor(for: event) else {
            if pointer != nil || hoveredAlert != nil || hoveredOrder != nil { hover(nil) }
            return
        }
        if limitField == nil, let alert = alertHandle(at: point) {
            hover(nil)
            hoveredAlert = alert.line.rule.id
            toolTip = "\(alert.line.status.rawValue) · \(alert.line.rule.condition). Drag to change the level or right-click for alert options."
            return
        }
        if limitField == nil, let handle = orderHandle(at: point) {
            hover(nil)
            hoveredOrder = handle.level
            switch handle.level {
            case .limit(let pending):
                toolTip = handle.cancelRect.contains(point) ?
                    "Cancel Iris Paper \(pending.title) at \(instrument.formatPrice(pending.order.price))" :
                    "Drag to change the Iris Paper \(pending.title) at \(instrument.formatPrice(pending.order.price)). Release to save or press Esc to cancel the move."
            case .exit(.ibkr, let exit):
                toolTip = "Drag IBKR Paper \(exit.rawValue). Release to review or press Esc to cancel."
            case .exit(.pending(let pending), let exit):
                toolTip = "Drag \(exit.rawValue) relative to the \(instrument.formatPrice(pending.order.price)) limit. It activates on fill."
            case .exit(.iris, let exit):
                toolTip = "Drag to place Iris Paper \(exit.rawValue). Release to save or press Esc to cancel."
            }
            return
        }
        drawing.move(point, snap: event.modifierFlags.contains(.command))
        hover(point)
        if drawing.tool == nil, let (item, _) = drawing.hit(point) {
            toolTip = "\(item.tool.rawValue) · Right-click for drawing options."
        } else if drawing.tool == nil, tradeLabel(at: point) != nil || accountTrade(at: point) != nil || trade(at: point) != nil {
            toolTip = "Right-click for trade options."
        }
    }
    override func mouseExited(with event: NSEvent) {
        if drag == nil && !drawing.busy { restoreCursor() }
        hover(nil)
    }
    override func mouseDown(with event: NSEvent) {
        activate?()
        orderNotice = nil
        let point = convert(event.locationInWindow, from: nil)
        limitClick = nil
        if limitField != nil, event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty,
           let price = chartPrice(at: point), instrument.validTick(price) {
            // Defer the pick until mouse-up so dragging still pans or scales the chart.
            limitClick = price
            let mode: DragMode = priceAxis.contains(point) ? .zoom(.vertical) : .pan(movesPrice: port.canPanPrice, pane: nil)
            drag = (mode, point, port, false)
            return
        }
        if point.y >= chartBottom {
            selectedTrade = nil
            hover(nil)
            return
        }
        if let divider = divider(at: point) {
            if event.clickCount == 2 {
                port.paneHeights.removeAll()
            } else {
                let other = panes.prefix { $0 != divider }.last.map(paneHeight) ?? bottom - priceBottom - paneHeight(divider)
                drag = (.resize(divider, initialHeight: paneHeight(divider), otherHeight: other), point, port, false)
            }
            hover(nil)
            return
        }
        if event.modifierFlags.intersection([.shift, .command, .control]).isEmpty,
           let handle = alertHandle(at: point), let scale = drawing.scale {
            drag = nil
            hover(nil)
            if event.clickCount == 2 {
                alerts?.perform(handle.line, .edit)
            } else {
                alertDrag = AlertDrag(handle: handle, scale: scale, start: point, point: point)
                window?.makeFirstResponder(self)
            }
            return
        }
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .control]).isEmpty,
           let handle = orderHandle(at: point), let scale = drawing.scale {
            drawing.focus()
            drag = nil
            orderDrag = ChartOrderDrag(handle: handle, scale: scale, start: point, point: point)
            hover(nil)
            cursorUpdate(with: event)
            return
        }
        if drawing.down(point, snap: event.modifierFlags.contains(.command), clicks: event.clickCount,
                        measure: event.modifierFlags.contains(.shift)) {
            drag = nil
            hover(nil)
            cursorUpdate(with: event)
            return
        }
        if event.clickCount == 2 {
            if let pane = pane(at: point) {
                port.paneScales[pane] = nil
                hover(nil)
            } else if priceAxis.contains(point) {
                port.fitPrice()
                timeline?.navigate(from: self)
                hover(nil)
            } else if overview == nil || !containsPlot(point) {
                reset()
            }
            return
        }
        let mode: DragMode
        if priceAxis.contains(point) || (point.x >= right && pane(at: point) != nil) {
            mode = .zoom(.vertical)
        } else if point.y >= bottom {
            mode = .zoom(.horizontal)
        } else {
            mode = .pan(movesPrice: containsPlot(point) && port.canPanPrice, pane: pane(at: point))
        }
        drag = (mode, point, port, false)
    }

    override func mouseDragged(with event: NSEvent) {
        if alertDrag != nil {
            alertDrag?.point = convert(event.locationInWindow, from: nil)
            needsDisplay = true
            cursorUpdate(with: event)
            return
        }
        if orderDrag != nil {
            orderDrag?.point = convert(event.locationInWindow, from: nil)
            needsDisplay = true
            cursorUpdate(with: event)
            return
        }
        if drawing.busy {
            drawing.move(convert(event.locationInWindow, from: nil), snap: event.modifierFlags.contains(.command))
            cursorUpdate(with: event)
            return
        }
        guard let drag, !data.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dx = point.x - drag.point.x
        let dy = point.y - drag.point.y
        if case .pan = drag.mode, !drag.moved && hypot(dx, dy) < 3 { return }
        self.drag?.moved = true
        switch drag.mode {
        case .zoom(let axis):
            // Use total displacement from mouse-down, so reversing a drag restores the original scale.
            let distance = axis == .horizontal ? dx : -dy
            port = drag.initial
            if distance != 0 { zoom(exp2(distance / 120), at: drag.point) }
            else { timeline?.navigate(from: self) }
            hover(nil)
        case .resize(let pane, let initial, let other):
            guard bottom > 0 else { return }
            // The lower divider redistributes space between the two indicators.
            let previous = panes.prefix { $0 != pane }.last
            let shared = previous != nil
            let limit = shared ? initial + other - paneMinimum : paneBudget - other
            let height = min(limit, max(paneMinimum, initial - dy))
            port.paneHeights[pane] = height / bottom
            if let previous { port.paneHeights[previous] = (initial + other - height) / bottom }
            hover(nil)
        case .pan(let movesPrice, let pane):
            if let pane, dy != 0 {
                var current = scale(pane)
                current.center += dy * current.span / panePlot(pane).height
                port.paneScales[pane] = current
            } else if movesPrice {
                // Capture the scale before moving in time, so new highs/lows cannot move the grab point.
                let indices = index(0)...index(right)
                let fit = port.pinnedPrices ?? fittedPrices(indices, levels: visibleLevels(indices))
                port.panPrice(by: dy / priceHeight, fit: fit)
            }
            pan(dx, to: point)
            self.drag?.point = point
        }
        cursorUpdate(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        defer { limitClick = nil; cursorUpdate(with: event) }
        if var move = alertDrag {
            alertDrag = nil
            needsDisplay = true
            move.point = convert(event.locationInWindow, from: nil)
            guard move.moved, visibleRect.contains(move.point), move.scale.area.contains(move.point),
                  move.scale.area == drawing.scale?.area, move.scale.instrument.id == instrument.id else { return }
            if let next = move.preview {
                alerts?.perform(move.handle.line, .move(next.price))
            } else {
                showOrderNotice(move.handle.line.previous == nil ? "Choose a positive price" : "Keep the same side of the previous close")
            }
            return
        }
        if let price = limitClick, let drag, !drag.moved, let limitField {
            self.drag = nil
            let point = convert(event.locationInWindow, from: nil)
            guard visibleRect.contains(point), hypot(point.x - drag.point.x, point.y - drag.point.y) < 3 else { return }
            limitField.wrappedValue = String(format: "%.*f", instrument.decimals, price)
            self.limitField = nil
            drawing.focus()
            return
        }
        if var move = orderDrag {
            orderDrag = nil
            needsDisplay = true
            move.point = convert(event.locationInWindow, from: nil)
            guard let practice, visibleRect.contains(move.point), move.scale.area == drawing.scale?.area,
                  move.scale.instrument.id == instrument.id, ordersEditable else { return }
            if move.cancelling {
                if case .limit(let pending) = move.handle.level,
                   move.handle.cancelRect.contains(move.point),
                   orderHandle(at: move.point)?.cancelRect.contains(move.point) == true {
                    cancelLimit(pending)
                }
            } else if let reason = move.finish(in: practice, at: Int(Date.now.timeIntervalSince1970), broker: paperChart) {
                showOrderNotice(reason)
            }
            return
        }
        if drawing.busy {
            drawing.up(convert(event.locationInWindow, from: nil), snap: event.modifierFlags.contains(.command))
            needsDisplay = true
            return
        }
        if let drag, case .pan(_, nil) = drag.mode, !drag.moved, simulation != nil {
            let hit = trade(at: drag.point)
            selectedTrade = hit?.position.entry == selectedTrade?.position.entry ? nil : hit
            hover(nil)
        }
        drag = nil
    }

    private func showOrderNotice(_ reason: String) {
        orderNotice = reason
        needsDisplay = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard self?.orderNotice == reason else { return }
            self?.orderNotice = nil
            self?.needsDisplay = true
        }
    }

    private func cancelLimit(_ pending: ChartLimit) {
        guard let practice, practice.visible, practice.showChart, account.pendingLimit == pending,
              pending.order.symbol == instrument.id, ordersEditable else { return }
        if !practice.cancel(pending.order, account: pending.accountID) {
            showOrderNotice(practice.failure ?? "Limit already changed")
        }
    }

    private func removeLimitExit(_ exit: ChartExit, from pending: ChartLimit) {
        guard let practice, practice.visible, practice.showChart, account.pendingLimit == pending,
              pending.order.symbol == instrument.id, ordersEditable else { return }
        do {
            try pending.setExit(exit, price: nil, in: practice, at: Int(Date.now.timeIntervalSince1970))
        } catch let error as PracticeAccount.Failure { showOrderNotice(error.rawValue) }
        catch { showOrderNotice("Couldn’t save the change") }
    }

    private func chartPrice(at point: CGPoint) -> Double? {
        guard let scale = drawing.scale, scale.instrument.id == instrument.id,
              scale.area.contains(point) || priceAxis.contains(point) else { return nil }
        return scale.anchor(point, snap: false).price
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        activate?()
        let point = convert(event.locationInWindow, from: nil)
        if let handle = alertHandle(at: point), let alerts {
            let menu = NSMenu()
            let line = handle.line
            menu.addItem(withTitle: "\(line.rule.condition) · \(line.status.rawValue)", action: nil, keyEquivalent: "")
            menu.addItem(ChartMenuAction("Edit Alert…") { alerts.perform(line, .edit) })
            let toggle = line.status == .active ? "Pause Alert" : line.status == .expired ? "Rearm Without Expiry" : "Enable Alert"
            menu.addItem(ChartMenuAction(toggle) { alerts.perform(line, .toggle) })
            menu.addItem(.separator())
            menu.addItem(ChartMenuAction("Delete Alert…") { alerts.perform(line, .delete) })
            return menu
        }
        let level = orderHandle(at: point)?.level
        let existing = level == nil ? drawing.menu(at: point) : nil
        let menu = existing ?? NSMenu()
        func copyPrice(_ price: Double, _ name: String) {
            let value = String(format: "%.*f", instrument.decimals, price)
            menu.addItem(ChartMenuAction("Copy \(name) · \(instrument.formatPrice(price))") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            })
        }
        if case .limit(let pending) = level {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let title = "Cancel Iris Paper \(pending.title) at \(instrument.formatPrice(pending.order.price))"
            menu.addItem(ChartMenuAction(title) { [weak self] in self?.cancelLimit(pending) })
        } else if case .exit(.pending(let pending), let exit) = level,
                  let price = exit == .target ? pending.order.target : pending.order.stop {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(ChartMenuAction("Remove pending \(exit.rawValue) at \(instrument.formatPrice(price))") { [weak self] in
                self?.removeLimitExit(exit, from: pending)
            })
        } else if case .exit(let position, let exit) = level,
                  let price = exit == .target ? position.levels.target : position.levels.stop {
            copyPrice(price, "\(exit.rawValue) Price")
        } else if level == nil, existing == nil, !account.hidden, let tag = tradeLabel(at: point) {
            menu.addItem(withTitle: tag.title, action: nil, keyEquivalent: "")
            copyPrice(tag.price, "Price")
        } else if level == nil, existing == nil, let match = accountTrade(at: point) {
            menu.addItem(withTitle: match.summary, action: nil, keyEquivalent: "")
            func leg(_ fill: BrokerFill, _ title: String) {
                if fill.index(in: data, instrument: instrument, interval: interval) != nil {
                    menu.addItem(ChartMenuAction("Show \(title) Candle") { [weak self] in self?.revealAccountTrade(fill) })
                }
                copyPrice(fill.price, "\(title) Price")
            }
            leg(match.entry, "Entry")
            if let exit = match.exit { leg(exit, "Exit") }
        } else if level == nil, existing == nil, let match = trade(at: point) {
            menu.addItem(ChartMenuAction("Inspect Simulated Trade") { [weak self] in self?.reveal(match) })
            copyPrice(match.position.price, "Entry Price")
            copyPrice(match.price, "Exit Price")
        }
        guard let alerts, let threshold = chartPrice(at: point) else { return menu.items.isEmpty ? nil : menu }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        if threshold > 0 {
            menu.addItem(ChartMenuAction("Add Alert at \(instrument.formatPrice(threshold))…") { alerts.present(threshold) })
        }
        menu.addItem(ChartMenuAction("Manage Alerts…") { alerts.present(nil) })
        if let limitOrder, instrument.validTick(threshold) {
            menu.addItem(.separator())
            menu.addItem(ChartMenuAction("Iris Paper · Buy Limit at \(instrument.formatPrice(threshold))…") { limitOrder(threshold, true) })
            menu.addItem(ChartMenuAction("Iris Paper · Sell Limit at \(instrument.formatPrice(threshold))…") { limitOrder(threshold, false) })
        }
        return menu
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: cancelOperation(nil)
        case 51, 117: if orderDrag == nil && alertDrag == nil { drawing.deleteSelection() }
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if orderDrag != nil || alertDrag != nil {
            alertDrag = nil
            orderDrag = nil
            needsDisplay = true
            restoreCursor()
        } else { drawing.cancel() }
    }

    private func trade(at point: CGPoint) -> HullSimulation.Trade? {
        guard !account.hidden, simulation != nil, point.x < right, point.y >= priceTop, point.y <= priceTop + priceHeight else { return nil }
        var best: HullSimulation.Trade?
        var distance: CGFloat = 10
        for mark in tradeMarks {
            let d = mark.distance(to: point)
            if d <= distance {
                distance = d
                best = mark.trade
            }
        }
        return best
    }

    override func scrollWheel(with event: NSEvent) {
        if overview != nil && event.modifierFlags.contains(.option) {
            super.scrollWheel(with: event)
            return
        }
        activate?()
        scroll(at: convert(event.locationInWindow, from: nil), dx: event.scrollingDeltaX,
               dy: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
    }

    func scroll(at point: CGPoint, dx: CGFloat, dy: CGFloat, precise: Bool) {
        guard orderDrag == nil, alertDrag == nil, point.y < chartBottom else { return }
        let sideways = abs(dx) > abs(dy)
        if sideways && point.y < bottom && point.x < right {
            pan(dx * (precise ? 1 : 12), to: point)
        } else {
            let delta = point.y >= bottom && sideways ? dx : dy
            zoom(exp(delta * (precise ? 0.008 : 0.1)), at: point)
            hover(point)
        }
    }

    override func magnify(with event: NSEvent) {
        guard orderDrag == nil, alertDrag == nil else { return }
        activate?()
        let point = convert(event.locationInWindow, from: nil)
        zoom(1 + event.magnification, at: point)
        hover(point)
    }

    private func zoom(_ factor: CGFloat, at point: CGPoint) {
        if point.x >= right, let pane = pane(at: point) {
            let anchor = min(1, max(0, paneFraction(point.y, in: pane)))
            port.paneScales[pane] = scale(pane).zoomed(by: factor, at: anchor, fit: fit(pane))
        } else if priceAxis.contains(point) {
            port.zoomPrice(factor: factor, fromTop: (point.y - priceTop) / priceHeight)
            timeline?.navigate(from: self)
        } else if point.x < right || point.y >= bottom {
            zoom(factor, at: point.x)
        }
    }

    private func crosshairLevel(at point: CGPoint) -> OverviewTimeline.Level {
        let pane = pane(at: point)
        let fraction = pane.map { paneFraction(point.y, in: $0) } ?? (point.y - priceTop) / priceHeight
        let height = min(1, max(0, fraction))
        var price: Double?
        if pane == nil {
            let indices = index(0)...index(right)
            let scale = displayedPrices(indices, levels: visibleLevels(indices))
            price = scale.top - scale.range * height
        }
        return OverviewTimeline.Level(pane: pane, fraction: height, instrumentID: instrument.id, price: price)
    }

    // Each plot converts the shared height using its own scale and pane sizes.
    func crosshairY(for level: OverviewTimeline.Level, top: Double, range: Double) -> CGFloat? {
        switch level.pane {
        case nil:
            if level.instrumentID == instrument.id, let price = level.price {
                return priceTop + (top - price) / range * priceHeight
            }
            return priceTop + level.fraction * priceHeight
        case .rsi: return indicators.rsi ? rsiTop + level.fraction * rsiHeight : nil
        case .study(let id):
            let target = OscillatorPane.study(id)
            guard studyIDs.contains(target) else { return nil }
            let area = panePlot(target)
            return area.top + level.fraction * area.height
        case .wave: return hasWave ? waveTop + level.fraction * waveHeight : nil
        }
    }

    private func syncHover() {
        guard let timeline else { return }
        timeline.hover(localHoveredIndex.map { timeKey(data[$0]) }, from: self, isDate: !interval.isIntraday,
                       level: pointer.map(crosshairLevel))
    }

    private func hover(_ point: CGPoint?) {
        hoveredAlert = nil
        hoveredOrder = nil
        pointer = point.flatMap { $0.x >= 0 && $0.y >= legendHeight && $0.x <= right && $0.y < bottom && !data.isEmpty ? $0 : nil }
        syncHover()
        let detail = hasWave ? hoveredIndex.flatMap { wavePoints[$0]?.details } : nil
        if toolTip != detail { toolTip = detail }
        inspect?(hoveredIndex.map { data[$0] })
        needsDisplay = true
    }

    func pan(_ distance: CGFloat, to point: CGPoint? = nil) {
        port.offset = offset + distance / port.spacing
        port.offset = offset
        timeline?.navigate(from: self, older: distance > 0)
        hover(point ?? pointer)
        if distance > 0 { prefetchIfNeeded() }
    }

    func zoom(_ factor: CGFloat, at x: CGFloat? = nil) {
        port.offset = offset
        let distance = x.map { max(0, latestX - $0) } ?? max(0, -port.offset * port.spacing)
        if overview != nil, right > 0 {
            port.zoom(factor: factor, fromRight: distance + port.spacing / 2, limits: (right / 400)...(right / 8))
            port.tileBars = right / port.spacing
        } else {
            port.zoom(factor: factor, fromRight: distance)
        }
        port.offset = offset
        timeline?.navigate(from: self, older: factor < 1)
        hover(pointer)
        if factor < 1 { prefetchIfNeeded() }
    }

    func prefetchIfNeeded() {
        guard right > 0 else { return }
        let visible = latestX / port.spacing
        let remaining = CGFloat(data.count) - offset - visible
        if remaining <= max(12, visible / 4) { requestOlder?(Int(ceil(visible + offset)) + 1) }
    }

    func reset() {
        alertDrag = nil
        drag = nil
        orderDrag = nil
        selectedTrade = nil
        port = Viewport(spacing: Viewport.initialSpacing(interval, compact: compact))
        timeline?.navigate(from: self)
        hover(nil)
    }

    var alertCandle: Int? {
        didSet {
            if oldValue != alertCandle {
                centerAlert = alertCandle != nil
                needsDisplay = true
            }
        }
    }
    private var centerAlert = false

    func revealAlert() {
        centerAlert = true
        hover(nil)
    }

    func revealAccountTrade(_ fill: BrokerFill?) {
        pendingFill = fill
        guard let fill, let i = fill.index(in: data, instrument: instrument, interval: interval) else {
            if fill == nil { reset() }
            return
        }
        pendingFill = nil
        port.fitPrice()
        port.offset = CGFloat(data.count - 1 - i) - (latestX - right / 2) / port.spacing
        port.offset = offset
        needsDisplay = true
    }

    func reveal(_ trade: HullSimulation.Trade) {
        guard data.indices.contains(trade.exit) else { return }
        selectedTrade = trade
        port.fitPrice()
        let middle = CGFloat(trade.position.entry + trade.exit) / 2
        let length = CGFloat(trade.exit - trade.position.entry + 1)
        port.spacing = min(port.spacing, max(2.5, (right - 48) / length))
        port.offset = CGFloat(data.count - 1) - middle - (latestX - right / 2) / port.spacing
        port.offset = offset
        hover(nil)
    }

    private var label: NSColor { Ink.color(dark ? 0xa2adbf : 0x637084) }
    private var grid: NSColor { Ink.color(dark ? 0x272d38 : 0xe9edf2) }
    private var font: NSFont { .monospacedDigitSystemFont(ofSize: compact ? 10 : 11.5, weight: .medium) }

    private static let countdownHeight: CGFloat = 14

    private func text(_ string: String, center: CGPoint, fill: NSColor? = nil, width: CGFloat? = nil,
                      detail: String? = nil) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fill == nil ? label : NSColor.white]
        let size = (string as NSString).size(withAttributes: attributes)
        var x = center.x
        if let fill {
            let w = width ?? size.width + 16
            x = max(w / 2, min(bounds.width - w / 2, x))
            let rect = CGRect(x: x - w / 2, y: center.y - 10.5, width: w,
                              height: 21 + (detail == nil ? 0 : Self.countdownHeight))
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            if let detail {
                let style: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: compact ? 9.5 : 10.5, weight: .medium),
                    .foregroundColor: NSColor.white
                ]
                let extent = (detail as NSString).size(withAttributes: style)
                (detail as NSString).draw(at: CGPoint(x: x - extent.width / 2,
                                                     y: center.y + Self.countdownHeight - extent.height / 2),
                                          withAttributes: style)
            }
        }
        (string as NSString).draw(at: CGPoint(x: x - size.width / 2, y: center.y - size.height / 2),
                                  withAttributes: attributes)
    }

    private func gridStep(_ approximate: Double) -> Double {
        let base = pow(10, floor(log10(approximate)))
        let step = [1.0, 2, 2.5, 5, 10].first { $0 * base >= approximate } ?? 10
        return max(instrument.tick, ceil(step * base / instrument.tick) * instrument.tick)
    }

    func crosshairTime(_ date: Date) -> String { crossLabel.string(from: date) }

    private func timeTicks(_ indices: ClosedRange<Int>) -> [(CGFloat, String)] {
        let minDistance: CGFloat = compact ? 63 : 92
        let minBars = Int(ceil(minDistance / port.spacing))
        let minuteStep = [1, 2, 5, 10, 15, 30, 60, 120, 180, 240, 360, 720, 1440]
            .first { $0 >= minBars * interval.seconds / 60 } ?? 1440
        let tradingDays = indicators.sessions && !interval.weeklyLevels && calendar.timeZone == instrument.zone ?
            Dictionary(uniqueKeysWithValues: (periods?.periods ?? []).map { ($0.first, $0.date) }) : [:]
        var result: [(CGFloat, String)] = []
        var previousWasDate = false
        for i in indices {
            let tradingDay = i > 0 ? tradingDays[i] : nil
            let position = x(i) - (tradingDay == nil ? 0 : port.spacing / 2)
            guard position > 25, position < right - 22 else { continue }
            let date = Date(timeIntervalSince1970: Double(data[i].time))
            let minutes = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
            let newDay = tradingDay != nil || (tradingDays.isEmpty && i > 0 &&
                !calendar.isDate(date, inSameDayAs: Date(timeIntervalSince1970: Double(data[i - 1].time))))
            guard newDay || minutes % minuteStep < interval.seconds / 60 else { continue }
            let useDate = !interval.isIntraday || newDay || minuteStep == 1440
            if let last = result.last, position - last.0 < minDistance {
                guard newDay && !previousWasDate else { continue }
                result.removeLast()
            }
            result.append((position, (useDate ? dateLabel : timeLabel).string(from: tradingDay ?? date)))
            previousWasDate = useDate
        }
        return result
    }

    private func fittedPrices(_ indices: ClosedRange<Int>, levels: [Level]) -> (top: Double, range: Double) {
        let visible = data[indices]
        var low = min(visible.map(\.low).min()!, levels.map(\.low).min() ?? .infinity)
        var high = max(visible.map(\.high).max()!, levels.map(\.high).max() ?? -.infinity)
        for line in priceLines {
            for case let value? in line.values[indices] {
                low = min(low, value)
                high = max(high, value)
            }
        }
        if let simulation {
            for position in simulation.positions(in: indices) {
                low = min(low, position.stop, position.hasTarget ? position.target : position.price)
                high = max(high, position.stop, position.hasTarget ? position.target : position.price)
            }
        }
        let padding = simulation != nil ? max(1.16, 1 + 64 / priceHeight)
            : levels.isEmpty ? 1.16 : max(1.16, 1 + 38 / priceHeight)
        let range = max(instrument.tick * 6, high - low) * padding
        return ((high + low + range) / 2, range)
    }

    private func displayedPrices(_ indices: ClosedRange<Int>, levels: [Level]) -> (top: Double, range: Double) {
        if let alertDrag { return (alertDrag.scale.top, alertDrag.scale.range) }
        let fit = port.pinnedPrices ?? fittedPrices(indices, levels: levels)
        return (orderDrag?.scale.top ?? fit.top - fit.range * port.priceOffset,
                orderDrag?.scale.range ?? fit.range * port.priceSpan)
    }

    override func draw(_ dirtyRect: NSRect) {
        tradeMarks.removeAll(keepingCapacity: true)
        accountTradeMarks.removeAll(keepingCapacity: true)
        tradeLabels.removeAll(keepingCapacity: true)
        alertHandles.removeAll(keepingCapacity: true)
        orderHandles.removeAll()
        Ink.surface(dark).setFill()
        bounds.fill()
        guard right > 40, bottom > 60, !data.isEmpty, let cg = NSGraphicsContext.current?.cgContext else {
            orderDrag = nil
            alertDrag = nil
            drawing.scale = nil
            return
        }
        if let overview { port.spacing = right / (port.tileBars ?? CGFloat(overview.bars)) }
        if centerAlert, let alertCandle, let i = data.firstIndex(where: { $0.time == alertCandle }) {
            centerAlert = false
            port.fitPrice()
            port.offset = CGFloat(data.count - 1 - i) - (latestX - right / 2) / port.spacing
            port.offset = offset
        }
        let first = index(0), last = index(right)
        let indices = first...last
        let levels = visibleLevels(indices)
        let plans = drawing.plans
        let focus = overview == nil ? drawing.focusedPlan(plans, from: data[indices.lowerBound].time,
                                                          through: data[indices.upperBound].time) : nil
        if overview != nil || priceBottom - indicatorHeight < 72 { planHeight = 0 }
        else if focus != nil || drawing.tool?.isPlan == true { planHeight = bounds.width < 760 && priceBottom > 170 ? 43 : 26 }
        else { planHeight = 0 }
        let height = priceHeight
        let area = CGRect(x: 0, y: priceTop, width: right, height: height)
        if let orderDrag, orderDrag.scale.area != area || !ordersEditable { self.orderDrag = nil }
        if let alertDrag, alertDrag.scale.area != area { self.alertDrag = nil }
        let (top, range) = displayedPrices(indices, levels: levels)
        let axis = (bounds.width + right) / 2
        let scale = window?.backingScaleFactor ?? 2
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        func y(_ p: Double) -> CGFloat { snap(priceTop + (top - p) / range * height) }
        func line(_ from: CGPoint, _ to: CGPoint, _ color: NSColor, dashed: Bool = false, bold: Bool = false) {
            cg.setStrokeColor(color.cgColor)
            cg.setLineWidth(bold ? 2.5 : dashed ? 1 : 1 / scale)
            cg.setLineDash(phase: 0, lengths: dashed ? [4, 3] : [])
            cg.move(to: from)
            cg.addLine(to: to)
            cg.strokePath()
        }
        let current = price ?? data.last!.close
        let priceY = y(current)
        let showPrice = priceY >= priceTop && priceY <= priceBottom
        let localCursor = timeline == nil || (overview == nil && (timeline?.ownsCursor(self) == true || timeline?.cursor == nil))
        let synced = localCursor ? nil : synchronizedCursor
        let inspecting = synced.map { 0...right ~= $0.position || $0.index == nil } ?? false
        let level = inspecting || timeline?.ownsCursor(self) == true ? timeline?.level : nil
        let lineY = level.flatMap { crosshairY(for: $0, top: top, range: range) } ?? (localCursor ? pointer?.y : nil)
        let sharedPrice = level?.instrumentID == instrument.id ? level?.price : nil
        let cursorY = lineY.map { position in
            if sharedPrice != nil { return min(priceBottom - 11, max(priceTop + 11, position)) }
            return min(bottom - 11, max(11, position))
        }
        let timer = height >= 22 + Self.countdownHeight ? countdown : nil
        let extra = timer == nil ? 0 : Self.countdownHeight
        let badgeY = min(priceBottom - 11 - extra, max(priceTop + 11, priceY))
        let showBadge = (showPrice || overview != nil) &&
            (cursorY.map { $0 < badgeY - 22 || $0 > badgeY + extra + 22 } ?? true)
        if indicators.sessions { drawSessions(cg) }
        if let trade = visibleTrade {
            let left = max(0, x(trade.position.entry) - port.spacing / 2)
            let end = min(right, x(trade.exit) + port.spacing / 2)
            cg.setFillColor(entryColor.withAlphaComponent(dark ? 0.13 : 0.08).cgColor)
            cg.fill(CGRect(x: left, y: priceTop, width: end - left, height: height))
        }
        if let alertCandle, let i = indices.first(where: { data[$0].time == alertCandle }) {
            let tint = Ink.color(dark ? 0xf6b957 : 0xaf6000)
            let width = max(6, port.spacing)
            cg.setFillColor(tint.withAlphaComponent(0.18).cgColor)
            cg.fill(CGRect(x: x(i) - width / 2, y: priceTop, width: width, height: height))
            line(CGPoint(x: x(i), y: priceTop), CGPoint(x: x(i), y: priceBottom), tint, dashed: true)
            let tagY = y(data[i].high) < priceTop + 28 ? priceBottom - 14 : priceTop + 14
            text("Alert", center: CGPoint(x: max(23, min(right - 23, x(i))), y: tagY), fill: Ink.color(0xa85904))
        }
        // Keep the current price, countdown and crosshair ahead of alert labels.
        var alertLabels = [CGFloat]()
        let emphasized = alertDrag?.handle.line.rule.id ?? hoveredAlert
        for original in alerts?.lines ?? [] {
            let focused = original.rule.id == emphasized
            let alert = focused ? alertDrag?.preview ?? original : original
            let pos = y(alert.price)
            guard pos >= priceTop, pos <= priceBottom else { continue }
            let active = alert.status == .active
            let tint = active ? Ink.color(dark ? 0xf6b957 : 0xaf6000) : label
            let stroke = tint.withAlphaComponent(focused ? 1 : active ? 0.78 : 0.52)
            line(CGPoint(x: 0, y: pos), CGPoint(x: right, y: pos), stroke, dashed: true, bold: focused)
            var bell = CGRect(x: right - 25, y: max(priceTop, min(priceBottom - 20, pos - 10)), width: 20, height: 20)
            while bell.minX > 22 && alertHandles.contains(where: { $0.bell.intersects(bell) }) {
                bell.origin.x -= 22
            }
            alertHandles.append(ChartAlertHandle(line: alert, y: pos, bell: bell))
            guard pos >= priceTop + 11, pos <= priceBottom - 11,
                  !showBadge || pos < badgeY - 23 || pos > badgeY + extra + 23,
                  cursorY.map({ abs(pos - $0) > 22 }) ?? true,
                  !alertLabels.contains(where: { abs($0 - pos) < 22 }) else { continue }
            alertLabels.append(pos)
            text(instrument.formatPrice(alert.price), center: CGPoint(x: axis, y: pos), fill: active ? Ink.color(0xa85904) : .systemGray,
                 width: bounds.width - right - 5)
        }
        let step = gridStep(range / max(2, height / (overview != nil ? 24 : compact ? 44 : 54)))
        for value in stride(from: floor(top / step) * step, through: top - range, by: -step) {
            let pos = y(value)
            if pos < priceTop + 9 || pos > priceTop + height - 8 ||
                alertLabels.contains(where: { abs(pos - $0) < 19 }) { continue }
            line(CGPoint(x: 0, y: pos), CGPoint(x: right, y: pos), grid)
            if (!showBadge || pos < badgeY - 20 || pos > badgeY + extra + 20) && (cursorY.map { abs(pos - $0) > 18 } ?? true) {
                text(instrument.formatPrice(value), center: CGPoint(x: axis, y: pos))
            }
        }
        for (pos, title) in timeTicks(indices) {
            line(CGPoint(x: snap(pos), y: priceTop), CGPoint(x: snap(pos), y: bottom), grid)
            if !inspecting { text(title, center: CGPoint(x: pos, y: (chartBottom + bottom) / 2)) }
        }
        if overview == nil && interval != .month && data.last?.mesExpiry != nil {
            let color = Ink.color(dark ? 0x9ec5ff : 0x2257a8)
            for i in indices where i > 0 && data[i].mesExpiry != data[i - 1].mesExpiry {
                guard let expiry = data[i].mesExpiry else { continue }
                let px = snap(x(i) - port.spacing / 2)
                guard px >= 0, px < right else { continue }
                line(CGPoint(x: px, y: priceTop), CGPoint(x: px, y: priceBottom),
                     color.withAlphaComponent(0.8), dashed: true)
                caption("↻ " + MESRoll.symbol(expiry), x: px + 5, y: priceTop + 3, color: color, limit: right)
            }
        }
        line(CGPoint(x: right, y: legendHeight), CGPoint(x: right, y: bottom), grid)
        line(CGPoint(x: 0, y: bottom), CGPoint(x: right, y: bottom), grid)

        let drawingScale = DrawingScale(area: area, bars: data, lastX: x(data.count - 1), spacing: port.spacing,
                                        top: top, range: range, interval: interval, instrument: instrument)
        cg.saveGState()
        cg.clip(to: area)
        for trade in account.accountTrades {
            if let mark = AccountTradeMark(trade, scale: drawingScale, indices: indices) {
                accountTradeMarks.append(mark)
                mark.range.paint(cg, dark: dark, realized: trade.exit == nil ? nil : trade.pnl)
            }
        }
        if !account.hidden, let simulation {
            func shade(_ p: HullSimulation.Position, until end: Int, at price: Double) {
                TradeRange(start: CGPoint(x: x(p.entry), y: y(p.price)), end: CGPoint(x: x(end), y: y(price)),
                           stopY: y(p.stop), targetY: p.hasTarget ? y(p.target) : nil, spacing: port.spacing)
                    .paint(cg, dark: dark)
            }
            for trade in simulation.trades where trade.position.entry <= last && trade.exit >= first {
                shade(trade.position, until: trade.exit, at: trade.price)
            }
            if let open = simulation.open { shade(open, until: data.count - 1, at: current) }
        }
        cg.restoreGState()
        var active: (PlanShape, PlanEvaluation)?
        for item in plans {
            guard let shape = PlanShape(item, scale: drawingScale) else { continue }
            let selected = focus?.id == item.id
            let result = selected ? PlanEvaluation(item, totals: shape.totals, scale: drawingScale) : nil
            shape.background(cg, dark: dark, scale: drawingScale, result: result)
            if let result { active = (shape, result) }
        }

        cg.saveGState()
        cg.setShouldAntialias(false)
        cg.clip(to: CGRect(x: 0, y: priceTop, width: right, height: height))
        let width = max(1, snap(port.spacing * 0.71))
        let up = Ink.up(dark), down = Ink.down(dark)
        let volumeHeight = height * CGFloat(indicators.volumeSettings.heightPercent(compact: compact)) / 100
        let volumeOpacity = CGFloat(indicators.volumeSettings.opacityPercent(dark: dark)) / 100
        let volumeScale = indicators.volume && volumeOpacity > 0
            ? volumeHeight / max(1, data[indices].lazy.map(\.volume).max()!) : 0
        for i in indices {
            let bar = data[i]
            let px = snap(x(i))
            let color = bar.close >= bar.open ? up : down
            let bodyY = min(y(bar.open), y(bar.close))
            let bodyHeight = max(1, abs(y(bar.open) - y(bar.close)))
            let left = snap(px - width / 2)
            if volumeScale > 0 && bar.volume > 0 {
                let vol = max(1, snap(bar.volume * volumeScale))
                cg.setFillColor(color.withAlphaComponent(volumeOpacity).cgColor)
                cg.fill(CGRect(x: left, y: priceBottom - vol, width: width, height: vol))
            }
            if overview?.line == true { continue }
            cg.setFillColor(color.cgColor)
            cg.fill(CGRect(x: snap(px - 0.5), y: y(bar.high), width: 1, height: max(1, y(bar.low) - y(bar.high))))
            cg.fill(CGRect(x: left, y: bodyY, width: width, height: bodyHeight))
        }
        cg.restoreGState()
        if overview?.line == true {
            cg.saveGState()
            cg.clip(to: area)
            cg.setStrokeColor(Ink.color(dark ? 0x7ab5ff : 0x186cbe).cgColor)
            cg.setLineWidth(1.6)
            cg.setLineDash(phase: 0, lengths: [])
            for i in indices {
                let point = CGPoint(x: x(i), y: y(data[i].close))
                if i == first { cg.move(to: point) }
                else { cg.addLine(to: point) }
                if indices.count == 1 {
                    cg.setFillColor(Ink.color(dark ? 0x7ab5ff : 0x186cbe).cgColor)
                    cg.fillEllipse(in: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3))
                }
            }
            cg.strokePath()
            cg.restoreGState()
        }
        for plot in studyPlots where !plot.pane {
            drawStudy(plot, cg, indices, top: priceTop, height: priceHeight, y: y)
        }
        if !priceLines.isEmpty || simulation != nil {
            drawPriceLines(cg, indices: indices, height: height) { priceTop + (top - $0) / range * height }
        }
        if showPrice || overview != nil {
            let badge = Ink.color(current >= data.last!.open ? 0x007763 : 0xc13249)
            if showPrice {
                let color = current >= data.last!.open ? up : down
                line(CGPoint(x: 0, y: priceY), CGPoint(x: right, y: priceY), color.withAlphaComponent(0.75), dashed: true)
            } else if showBadge {
                let dy: CGFloat = priceY < priceTop ? -4 : 4
                cg.setFillColor(badge.cgColor)
                cg.addLines(between: [CGPoint(x: right - 11, y: badgeY - dy), CGPoint(x: right - 6, y: badgeY + dy),
                                      CGPoint(x: right - 1, y: badgeY - dy)])
                cg.fillPath()
            }
            if showBadge {
                text(instrument.formatPrice(current), center: CGPoint(x: axis, y: badgeY), fill: badge,
                     width: bounds.width - right - 5, detail: timer)
            }
        }
        for level in levels {
            drawLevel(cg, level, high: true, y: y(level.high))
            drawLevel(cg, level, high: false, y: y(level.low))
        }
        if let (shape, result) = active {
            let stamp = result.lastIndex.map { Date(timeIntervalSince1970: Double(data[$0].time)) }
            let time = stamp.map { !interval.isIntraday ? dateLabel.string(from: $0) :
                dateLabel.string(from: $0) + " " + timeLabel.string(from: $0) } ?? ""
            shape.drawResult(cg, result: result, scale: drawingScale, dark: dark, time: time,
                             strip: CGRect(x: 0, y: indicatorHeight, width: bounds.width, height: planHeight))
        }
        let overlayPoint = drawing.tool == nil && drag == nil && limitField == nil ? pointer : nil
        let highlighted = overlayPoint.flatMap { drawing.hit($0)?.0.id }
        drawing.draw(cg, scale: drawingScale, compact: compact, dark: dark, overview: overview != nil, highlighted: highlighted)
        let tradePoint = highlighted == nil ? overlayPoint : nil
        orderHandles = account.draw(in: cg, scale: drawingScale, indices: indices, dark: dark, pointer: tradePoint,
                                   zone: calendar.timeZone, trades: accountTradeMarks, moving: orderDrag?.price == nil ? nil : orderDrag?.handle.level,
                                   hoveredOrder: hoveredOrder, collect: { self.tradeLabels.append($0) })
        for i in studyPlots.indices where studyPlots[i].pane {
            studyPlots[i].fit(indices)
            let plot = studyPlots[i], area = panePlot(plot.panel)
            let axis = self.scale(plot.panel)
            drawStudy(plot,cg,indices,top:area.top,height:area.height) { area.top + axis.fraction(at:$0)*area.height }
        }
        if indicators.rsi { drawRSI(cg, indices: indices) }
        if hasWave { drawWave(cg, indices: indices, yPrice: y) }
        if let timeline, let time = timeline.cursor, let synced, inspecting {
            let px = synced.position
            let cross = Ink.color(dark ? 0x505c72 : 0x38435a)
            let date = Date(timeIntervalSince1970: Double(time))
            let stamp = syncDateLabel.string(from: date) + (timeline.cursorIsDate ? "" : "  " + syncTimeLabel.string(from: date))
            if 0...right ~= px {
                line(CGPoint(x: px, y: priceTop), CGPoint(x: px, y: bottom), label, dashed: true)
            }
            if let i = synced.index, timeline.level?.pane == nil {
                let py = y(data[i].close)
                if priceTop...priceBottom ~= py {
                    cg.setFillColor(cross.cgColor)
                    cg.fillEllipse(in: CGRect(x: px - 3.5, y: py - 3.5, width: 7, height: 7))
                }
            }
            text(stamp + (synced.index == nil ? " · No bar" : ""),
                 center: CGPoint(x: min(right, max(0, px)), y: (bottom + chartBottom) / 2), fill: cross)
        } else if localCursor, let point = pointer {
            let px = hoveredIndex.map(x) ?? point.x
            let cross = Ink.color(dark ? 0x505c72 : 0x38435a)
            let stroke = dark ? label : cross.withAlphaComponent(0.68)
            line(CGPoint(x: px, y: legendHeight), CGPoint(x: px, y: bottom), stroke, dashed: true)
            if let i = hoveredIndex {
                let date = Date(timeIntervalSince1970: Double(data[i].time))
                let sessions = indicators.sessions ? periods?.spans.filter {
                    $0.start < Double(i) + 0.5 && $0.end > Double(i) - 0.5
                }.map { $0.session.label(for: instrument) } ?? [] : []
                var contract = data[i].mesExpiry.map { "  ·  " + MESRoll.symbol($0) } ?? ""
                if let first = data[i].openingExpiry(interval), let last = data[i].mesExpiry, first != last {
                    contract = "  ·  \(MESRoll.symbol(first)) → \(MESRoll.symbol(last))"
                }
                let stamp = overview != nil ? dateLabel.string(from: date) + (!interval.isIntraday ? "" : "  " + timeLabel.string(from: date))
                    : crosshairTime(date) + contract + (sessions.isEmpty ? "" : "  ·  " + sessions.joined(separator: " → "))
                text(stamp, center: CGPoint(x: px, y: (bottom + chartBottom) / 2), fill: cross)
            }
        }
        if let lineY, let cursorY {
            let cross = Ink.color(dark ? 0x505c72 : 0x38435a)
            let stroke = localCursor && !dark ? cross.withAlphaComponent(0.68) : label
            let outside = sharedPrice != nil && !(priceTop...priceBottom).contains(lineY)
            if !outside {
                line(CGPoint(x: 0, y: lineY), CGPoint(x: right, y: lineY), stroke, dashed: true)
            }
            let value: Double
            if limitField != nil, localCursor, let pointer, area.contains(pointer) {
                value = drawingScale.anchor(pointer, snap: false).price
            } else if let sharedPrice {
                value = sharedPrice
            } else if let pane = pane(at: CGPoint(x: 0, y: lineY)) {
                value = self.scale(pane).value(at: paneFraction(lineY, in: pane))
            } else {
                value = top - range * (lineY - priceTop) / height
            }
            let direction = outside ? (lineY < priceTop ? "↑" : "↓") : ""
            text(direction + instrument.formatPrice(value), center: CGPoint(x: axis, y: cursorY), fill: cross, width: bounds.width - right - 5)
        }
        if !account.hidden, let simulation { drawSimulation(simulation, cg, indices: indices, y: y) }
        if indicatorHeight > 0 { drawLegend(cg, selected: hoveredIndex ?? data.count - 1) }
        if let pointer = tradePoint, orderDrag == nil {
            for mark in accountTradeMarks.reversed() {
                if mark.inspect(pointer, area: area, dark: dark, zone: calendar.timeZone, cg: cg) { break }
            }
        }
        for handle in alertHandles {
            let alert = handle.line
            let active = alert.status == .active
            let focused = alert.rule.id == emphasized
            let tint = active ? Ink.color(dark ? 0xf6b957 : 0xaf6000) : label
            let symbol = active ? "bell.fill" : "bell.slash.fill"
            let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: alert.status.rawValue)
            let config = NSImage.SymbolConfiguration(paletteColors: [focused ? Ink.surface(dark) : tint])
            (focused ? tint : Ink.surface(dark)).setFill()
            NSBezierPath(ovalIn: handle.bell).fill()
            icon?.withSymbolConfiguration(config)?.draw(in: handle.bell.insetBy(dx: 3, dy: 3), from: .zero,
                                                       operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if focused {
                let title = alert.rule.metric == .movement ? alert.rule.condition + " · " : ""
                let value = instrument.formatPrice(alert.price)
                let tag = right < 235 ? value : "\(alert.status.rawValue) · \(title)\(value)"
                let ty = handle.y < priceTop + 35 ? handle.y + 23 : handle.y - 23
                text(tag, center: CGPoint(x: right / 2, y: ty), fill: active ? Ink.color(0xa85904) : .systemGray)
            }
        }
        if let move = orderDrag, let practice,
           let preview = move.preview(in: practice, at: Int(Date.now.timeIntervalSince1970), broker: paperChart) {
            let tint: NSColor
            if preview.quote == nil { tint = Ink.color(0x965300) }
            else if case .exit(_, let exit) = move.handle.level { tint = Ink.color(exit == .target ? 0x00715f : 0xbc2344) }
            else { tint = Ink.accent(false) }
            let py = y(preview.price)
            let tagY = min(area.maxY - 11, max(area.minY + 11, py))
            let stroke = dark ? tint.blended(withFraction: 0.48, of: .white) ?? tint : tint
            line(CGPoint(x: 0, y: py), CGPoint(x: right, y: py), stroke, dashed: true)
            let tag = right < 265 ? preview.detail : "\(move.handle.level.title)  \(instrument.formatPrice(preview.price))  ·  \(preview.detail)"
            text(tag, center: CGPoint(x: 0, y: tagY), fill: tint)
            text(instrument.formatPrice(preview.price), center: CGPoint(x: axis, y: tagY), fill: tint, width: bounds.width - right - 5)
        } else if let orderNotice {
            text((bounds.width < 330 ? "" : "Unchanged  ·  ") + orderNotice, center: CGPoint(x: right / 2, y: priceTop + 14),
                 fill: Ink.color(0x965300))
        }
    }
}

private extension CandlePlot {
    struct Level {
        let start, end: CGFloat
        let high, low: Double
    }

    func visibleLevels(_ indices: ClosedRange<Int>) -> [Level] {
        guard indicators.highLow, let groups = periods?.periods else { return [] }
        return groups.indices.compactMap { i in
            let period = groups[i]
            let next = i + 1 < groups.count ? groups[i + 1].first : data.count
            guard period.first <= indices.upperBound, next > indices.lowerBound,
                  let prices = levelPrices[period.date] else { return nil }
            return Level(start: max(0, x(period.first) - port.spacing / 2),
                         end: min(right, x(next) - port.spacing / 2),
                         high: prices.high, low: prices.low)
        }
    }

    var captionFont: NSFont { .monospacedDigitSystemFont(ofSize: compact ? 9 : 11, weight: .semibold) }

    func caption(_ title: String, x: CGFloat, y: CGFloat, color: NSColor, limit: CGFloat? = nil) {
        let attributes: [NSAttributedString.Key: Any] = [.font: captionFont, .foregroundColor: color]
        let origin = CGPoint(x: x, y: y)
        if let limit {
            let size = (title as NSString).size(withAttributes: attributes)
            guard x + size.width + 5 <= limit else { return }
            // Keep the live price line and grid from crossing the level text.
            let rect = CGRect(origin: origin, size: size).insetBy(dx: -3, dy: 0)
            Ink.surface(dark).withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        }
        (title as NSString).draw(at: origin, withAttributes: attributes)
    }

    func drawLevel(_ cg: CGContext, _ level: Level, high: Bool, y: CGFloat) {
        guard y >= priceTop, y <= priceTop + priceHeight else { return }
        let color = high ? Ink.up(dark) : Ink.down(dark)
        cg.saveGState()
        cg.setLineWidth(1)
        cg.setLineDash(phase: 0, lengths: [7, 3])
        cg.setStrokeColor(color.withAlphaComponent(0.85).cgColor)
        cg.move(to: CGPoint(x: level.start, y: y))
        cg.addLine(to: CGPoint(x: level.end, y: y))
        cg.strokePath()
        cg.restoreGState()
        let room = high ? y - priceTop : priceTop + priceHeight - y
        guard level.end - level.start > 36, room >= (compact ? 12 : 15) else { return }
        let title = high ? "H  \(instrument.formatPrice(level.high))" : "L  \(instrument.formatPrice(level.low))"
        caption(title, x: level.start + 6, y: high ? y - (compact ? 12 : 15) : y + 1, color: color, limit: level.end)
    }

    func drawSessions(_ cg: CGContext) {
        guard let periods else { return }
        cg.saveGState()
        cg.setLineDash(phase: 0, lengths: [])
        for span in periods.spans {
            let from = x(0) + span.start * port.spacing
            let start = max(0, from), end = min(right, x(0) + span.end * port.spacing)
            guard end > start else { continue }
            let color: NSColor = switch span.session {
            case .pre: Ink.color(dark ? 0xf3b450 : 0xb57008)
            case .regular: Ink.color(dark ? 0x55c5a1 : 0x148357)
            case .post: Ink.color(dark ? 0x7db5fc : 0x3479cc)
            case .overnight: label
            }
            cg.setFillColor(color.withAlphaComponent(dark ? 0.065 : 0.04).cgColor)
            cg.fill(CGRect(x: start, y: legendHeight, width: end - start, height: priceBottom - legendHeight))
            cg.setFillColor(color.withAlphaComponent(0.13).cgColor)
            cg.fill(CGRect(x: start, y: legendHeight, width: end - start, height: priceTop - legendHeight))
            if from > 0 && span.start > -0.5 {
                cg.setFillColor(color.withAlphaComponent(0.52).cgColor)
                cg.fill(CGRect(x: from, y: legendHeight, width: 1, height: priceBottom - legendHeight))
            }
            if end - start > (compact ? 66 : 82) {
                caption(span.session.label(for: instrument), x: start + 7, y: legendHeight + (compact ? 2 : 3), color: color)
            } else if end - start >= (compact ? 32 : 39) {
                caption(span.session.label(for: instrument, short: true), x: start + 4, y: legendHeight + (compact ? 2 : 3), color: color)
            }
        }
        let divider = Ink.color(dark ? 0xb3a7ff : 0x6552bf)
        for period in periods.periods where period.first > 0 {
            let pos = x(period.first) - port.spacing / 2
            guard pos >= 0 && pos < right else { continue }
            let weekly = interval.weeklyLevels
            let width: CGFloat = weekly ? 1 : 1.5
            cg.setFillColor(divider.withAlphaComponent(weekly ? 0.32 : 0.75).cgColor)
            cg.fill(CGRect(x: pos - width / 2, y: legendHeight, width: width, height: priceBottom - legendHeight))
        }
        cg.restoreGState()
    }

    func drawLegend(_ cg: CGContext, selected: Int) {
        func width(_ title: String) -> CGFloat { (title as NSString).size(withAttributes: [.font: captionFont]).width }
        if !account.hidden, let simulation {
            let marked = pointer.flatMap { point in tradeMarks.first { $0.badge.contains(point) }?.trade }
            let trade = marked ?? hoveredIndex.flatMap { hover in
                simulation.trades.first { ($0.position.entry - 1 ... $0.exit).contains(hover) }
            }
            if let p = trade?.position ?? simulation.open, trade != nil || (hoveredIndex ?? -2) >= p.entry - 1 {
                let outcome = trade.map { "\($0.reason.rawValue) \(priceText($0.price)) · \(pointsLabel($0)) \(instrument.isFuture ? "pt" : "$/share") gross" } ?? "Open"
                let levels = TradeRange.levels(entry: p.price, stop: p.stop, target: p.hasTarget ? p.target : nil)
                let title = "SIM   \(p.side.rawValue) \(priceText(p.price))   ·   \(levels)   ·   \(outcome)"
                let short = "SIM   \(p.side.rawValue)   ·   \(levels)"
                caption(width(title) + 32 <= bounds.width ? title : short, x: compact ? 7 : 20, y: compact ? 2 : 4,
                        color: Ink.color(dark ? 0xdcd6ff : 0x4d409c))
                return
            }
            if compact, visibleTrade == nil, let mark = tradeMarks.last, mark.badge.isNull {
                let trade = mark.trade
                let prices = "\(priceText(trade.position.price)) → \(priceText(trade.price))"
                let unit = instrument.isFuture ? "pt" : "/sh"
                caption("SIM   \(trade.position.side.rawValue) \(prices)   ·   \(pointsLabel(trade)) \(unit)",
                        x: 7, y: 2, color: Ink.color(dark ? 0xdcd6ff : 0x4d409c), limit: bounds.width)
                return
            }
        }
        let labels = priceLines.map { line in
            if interval.isIntraday, !instrument.isForex, let hours = line.session, hours != chartHours { return "\(line.title) \(hours.short)" }
            return line.title
        }
        let titles = zip(priceLines, labels).map { line, name in
            let value = line.values[selected].map(instrument.formatPrice) ?? "—"
            if compact {
                return name.replacingOccurrences(of: " ", with: "") + " " + value.replacingOccurrences(of: ",", with: "")
            }
            return "\(name)  \(value)"
        }
        let gap: CGFloat = compact ? 16 : 34
        var left: CGFloat = compact ? 7 : 20
        let showValues = left + titles.reduce(0) { $0 + width($1) + gap } <= bounds.width
        for (i, line) in priceLines.enumerated() {
            cg.setLineDash(phase: 0, lengths: line.dashed ? [4,3] : [])
            let color = Ink.overlay(line.color(at: selected), dark: dark)
            let title = showValues ? titles[i] : labels[i]
            let advance = width(title) + gap
            if showValues || left + advance + (i == priceLines.count - 1 ? 0 : 24) <= bounds.width {
                cg.setFillColor(color.cgColor)
                cg.fill(CGRect(x: left, y: indicatorHeight / 2 - 1, width: compact ? 6 : 9, height: 2.5))
                caption(title, x: left + (compact ? 9 : 13), y: compact ? 2 : 4, color: label)
                left += advance
            } else {
                caption("+\(priceLines.count - i)", x: left, y: compact ? 2 : 4, color: label)
                break
            }
        }
    }

    func drawPriceLines(_ cg: CGContext, indices: ClosedRange<Int>, height: CGFloat, y: (Double) -> CGFloat) {
        let selected = hoveredIndex ?? data.count - 1
        let start = max(0, indices.lowerBound - 1)
        let end = min(data.count - 1, indices.upperBound + 1)
        cg.saveGState()
        cg.clip(to: CGRect(x: 0, y: priceTop, width: right, height: height))
        cg.setLineJoin(.round)
        cg.setLineDash(phase: 0, lengths: [])
        for line in priceLines {
            let color = Ink.overlay(line.color(at: selected), dark: dark)
            var stroke = line.color(at: start)
            cg.setStrokeColor(Ink.overlay(stroke, dark: dark).cgColor)
            cg.setLineWidth(line.risingColor == nil ? (compact ? 1.2 : 1.6) : 2)
            cg.setFillColor(color.cgColor)
            var drawing = false
            for j in start...end {
                guard let price = line.values[j] else { drawing = false; continue }
                let p = CGPoint(x: x(j), y: y(price))
                if !drawing || line.breaks.contains(j) {
                    cg.move(to: p)
                    if j == data.count - 1 || line.breaks.contains(j + 1) {
                        cg.fillEllipse(in: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3))
                    }
                } else {
                    if line.risingColor != nil, line.color(at: j) != stroke {
                        let previous = cg.currentPointOfPath
                        cg.strokePath()
                        stroke = line.color(at: j)
                        cg.setStrokeColor(Ink.overlay(stroke, dark: dark).cgColor)
                        cg.move(to: previous)
                    }
                    cg.addLine(to: p)
                }
                drawing = true
            }
            cg.strokePath()
            if let selected = hoveredIndex, let price = line.values[selected] {
                cg.fillEllipse(in: CGRect(x: x(selected) - 2.5, y: y(price) - 2.5, width: 5, height: 5))
            }
        }
        cg.restoreGState()
    }

    func pointsLabel(_ trade: HullSimulation.Trade) -> String {
        let value = trade.points
        let amount = value.rounded() == value ? String(Int(value)) : priceText(value)
        return (value > 0 ? "+" : "") + amount
    }

    var entryColor: NSColor { Ink.color(dark ? 0x8bb9ff : 0x1d55b8) }

    func drawSimulation(_ replay: HullSimulation, _ cg: CGContext, indices: ClosedRange<Int>, y: (Double) -> CGFloat) {
        cg.saveGState()
        let area = CGRect(x: 0, y: priceTop, width: right, height: priceHeight)
        cg.clip(to: area)
        cg.setLineJoin(.round)
        let gain = Ink.color(dark ? 0x34dbaf : 0x008869)
        let loss = Ink.color(dark ? 0xff778d : 0xcd304b)
        let surface = Ink.surface(dark)
        let ink = Ink.color(dark ? 0xecf1f8 : 0x17202c)
        let blue = entryColor
        let selected = visibleTrade?.position.entry
        var occupied = [CGRect]()
        func result(_ trade: HullSimulation.Trade) -> NSColor {
            trade.points == 0 ? label : trade.points > 0 ? gain : loss
        }
        func line(_ a: CGPoint, _ b: CGPoint, _ color: NSColor, _ width: CGFloat, dash: [CGFloat] = []) {
            cg.setStrokeColor(color.cgColor)
            cg.setLineDash(phase: 0, lengths: dash)
            cg.setLineWidth(width)
            cg.move(to: a)
            cg.addLine(to: b)
            cg.strokePath()
        }
        func marker(_ point: CGPoint, color: NSColor, direction: Double) {
            let px = point.x, py = point.y
            if direction == 0 {
                cg.move(to: CGPoint(x: px, y: py - 7))
                cg.addLine(to: CGPoint(x: px + 7, y: py))
                cg.addLine(to: CGPoint(x: px, y: py + 7))
                cg.addLine(to: CGPoint(x: px - 7, y: py))
            } else {
                cg.move(to: CGPoint(x: px, y: py - direction * 6))
                cg.addLine(to: CGPoint(x: px + 7, y: py + direction * 6))
                cg.addLine(to: CGPoint(x: px - 7, y: py + direction * 6))
            }
            cg.closePath()
            cg.setLineWidth(1.7)
            cg.setLineDash(phase: 0, lengths: [])
            cg.setFillColor(color.cgColor)
            cg.setStrokeColor(surface.cgColor)
            cg.drawPath(using: .fillStroke)
        }
        func write(_ value: String, _ px: CGFloat, _ py: CGFloat, _ color: NSColor,
                   size: CGFloat = 11, trailing: Bool = false) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold), .foregroundColor: color
            ]
            let string = value as NSString
            let left = trailing ? px - string.size(withAttributes: attributes).width : px
            string.draw(at: CGPoint(x: left.rounded(), y: py.rounded()), withAttributes: attributes)
        }
        func background(_ box: CGRect, _ color: NSColor) {
            let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
            surface.setFill()
            path.fill()
            color.withAlphaComponent(dark ? 0.15 : 0.08).setFill()
            path.fill()
            color.withAlphaComponent(0.35).setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        // Reserve all pins before placing a single summary per trade in free space.
        for trade in replay.trades where trade.position.entry <= indices.upperBound && trade.exit >= indices.lowerBound {
            let mark = TradeMark(trade: trade, entry: CGPoint(x: x(trade.position.entry), y: y(trade.position.price)),
                                 exit: CGPoint(x: x(trade.exit), y: y(trade.price)))
            tradeMarks.append(mark)
            for pin in [mark.entryPin, mark.exitPin] {
                occupied.append(CGRect(x: pin.x - 9, y: pin.y - 9, width: 18, height: 18))
            }
        }
        func badge(_ title: String, at pin: CGPoint, outcome: String = "", color: NSColor) -> CGRect {
            guard area.contains(pin) else { return .null }
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            let w = ceil(((title + outcome) as NSString).size(withAttributes: [.font: font]).width) + 26
            let left = min(max(3, pin.x - w / 2), right - w - 3)
            let bars = data[index(left)...index(left + w)]
            let above = min(pin.y - 16, y(bars.map(\.high).max()!) - 6) - 21
            let below = max(pin.y + 16, y(bars.map(\.low).min()!) + 6)
            for top in [above, below].sorted(by: { abs($0 + 10 - pin.y) < abs($1 + 10 - pin.y) }) {
                let box = CGRect(x: left, y: top.rounded(), width: w, height: 21)
                guard area.contains(box), abs(box.midY - pin.y) < 90,
                      !occupied.contains(where: { $0.intersects(box) }) else { continue }
                occupied.append(box.insetBy(dx: -3, dy: -3))
                line(pin, CGPoint(x: pin.x, y: box.midY), blue, 1)
                background(box, blue)
                write(title, left + 8, box.minY + 4, blue)
                write(outcome, box.maxX - 8, box.minY + 4, color, trailing: true)
                return box
            }
            return .null
        }
        if let position = replay.open {
            let pin = CGPoint(x: x(position.entry), y: y(position.price))
            let delta = ((price ?? data.last!.close) - position.price) * position.side.sign
            let value = (delta > 0 ? "+" : "") + priceText(delta) + (instrument.isFuture ? " pt" : "/sh")
            _ = badge("\(position.side.rawValue) \(priceText(position.price))", at: pin,
                      outcome: value, color: delta >= 0 ? gain : loss)
            marker(pin, color: blue, direction: position.side.sign)
        }
        if let pending = replay.pending {
            let point = CGPoint(x: x(data.count - 1), y: y(data.last!.close))
            _ = badge("\(pending.rawValue) setup", at: point, color: blue)
        }
        if selected == nil {
            for i in tradeMarks.indices.reversed() {
                let mark = tradeMarks[i], trade = mark.trade
                let side = trade.position.side
                let title = (side == .long ? "▲ " : "▼ ") + priceText(trade.position.price) + " → " + priceText(trade.price)
                let reason = trade.ambiguous ? "Stop*" : trade.reason.rawValue
                tradeMarks[i].badge = badge(title, at: mark.entryPin,
                                            outcome: "\(reason) \(pointsLabel(trade))\(instrument.isFuture ? " pt" : "/sh")", color: result(trade))
            }
        }

        let hoveredEntry = pointer.flatMap { trade(at: $0)?.position.entry }
        func pins(_ mark: TradeMark) {
            let color = result(mark.trade)
            let hot = hoveredEntry == mark.trade.position.entry
            line(mark.entry, mark.exit, surface, hot ? 5 : 3.5)
            line(mark.entry, mark.exit, hot ? color : label, hot ? 3 : 1.6, dash: [4, 3])
            if mark.crowded {
                for (point, pin, tint) in [(mark.entry, mark.entryPin, blue), (mark.exit, mark.exitPin, color)] {
                    line(point, pin, tint, 1.5)
                    line(CGPoint(x: point.x - 3, y: point.y), CGPoint(x: point.x + 3, y: point.y), tint, 1.5)
                }
            }
            marker(mark.entryPin, color: blue, direction: mark.trade.position.side.sign)
            marker(mark.exitPin, color: color, direction: 0)
        }

        func leader(_ pin: CGPoint, _ box: CGRect, _ color: NSColor) {
            guard area.contains(pin) else { return }
            let end = CGPoint(x: min(box.maxX - 14, max(box.minX + 14, pin.x)),
                              y: pin.y > box.midY ? box.maxY : box.minY)
            let bend = CGPoint(x: end.x, y: pin.y + min(16, max(-16, end.y - pin.y)))
            for (tint, width) in [(surface, 3.5), (color, 1.5)] {
                line(pin, bend, tint, width)
                line(bend, end, tint, width)
            }
        }

        func details(_ mark: TradeMark, entry: CGRect, exit: CGRect) {
            let trade = mark.trade, position = trade.position
            let color = result(trade)
            let start = Date(timeIntervalSince1970: Double(data[position.entry].time))
            let end = trade.exitTime(on: data[trade.exit], interval: interval) {
                timeLabel.string(from: Date(timeIntervalSince1970: Double($0)))
            }
            let reason = trade.ambiguous ? "Stop*" : trade.reason.rawValue
            for (box, title, stamp, price, info, tint, side) in [
                (entry, position.side.rawValue, "\(timeLabel.string(from: start)) open", position.price,
                 dateLabel.string(from: start), blue, position.side.sign),
                (exit, reason, end, trade.price, "\(pointsLabel(trade)) \(instrument.isFuture ? "pt" : "$/share") gross", color, 0.0)
            ] {
                background(box, tint)
                marker(CGPoint(x: box.minX + 14, y: box.minY + 12), color: tint, direction: side)
                write(title, box.minX + 26, box.minY + 5, tint, size: 12)
                write(stamp, box.maxX - 9, box.minY + 6, ink, trailing: true)
                write(instrument.formatPrice(price), box.minX + 9, box.minY + 22, ink, size: 13)
                write(info, box.maxX - 9, box.minY + 23, side == 0 ? tint : label, trailing: true)
            }
        }

        for mark in tradeMarks where mark.trade.position.entry != selected { pins(mark) }
        let focus = tradeMarks.first { $0.trade.position.entry == selected }
        if let focus {
            if tradeStripHeight == 0 {
                let boxes = focus.labels(in: area) { box in
                    data[index(box.minX)...index(box.maxX)].contains {
                        y($0.high) < box.maxY + 3 && y($0.low) > box.minY - 3
                    }
                }
                leader(focus.entryPin, boxes.entry, blue)
                leader(focus.exitPin, boxes.exit, result(focus.trade))
                details(focus, entry: boxes.entry, exit: boxes.exit)
            }
            pins(focus)
        }
        cg.restoreGState()
        if let focus, tradeStripHeight > 0 {
            let box = CGRect(x: 4, y: chartBottom + 1, width: bounds.midX - 6, height: tradeStripHeight - 3)
            details(focus, entry: box, exit: box.offsetBy(dx: bounds.midX - 2, dy: 0))
        }
    }

    func drawDivider(_ cg: CGContext, y: CGFloat) {
        cg.setFillColor(grid.cgColor)
        cg.fill(CGRect(x: 0, y: y, width: bounds.width, height: 1))
        cg.setFillColor(label.withAlphaComponent(0.55).cgColor)
        cg.fill(CGRect(x: right / 2 - 14, y: y - 1, width: 28, height: 3))
    }

    func drawPaneAxis(_ pane: OscillatorPane, top: CGFloat, height: CGFloat) {
        guard let scale = port.paneScales[pane] else { return }
        let step = max(1, ceil(scale.span / max(2, height / 35) / 5) * 5)
        let bounded = pane == .rsi || studyPlots.contains { $0.panel == pane && $0.rsiPoints != nil }
        for value in stride(from: floor(scale.value(at: 0) / step) * step, through: scale.value(at: 1), by: -step) {
            if bounded && !(0...100).contains(value) { continue }
            let y = top + scale.fraction(at: value) * height
            guard y > top + 6, y < top + height - 6 else { continue }
            text(String(Int(value)), center: CGPoint(x: (right + bounds.width) / 2, y: y))
        }
    }

    func drawRSI(_ cg: CGContext, indices: ClosedRange<Int>, pane: OscillatorPane = .rsi,
                 study: StudyInstance? = nil, points: [RSISettings.Point?]? = nil) {
        let settings = study?.rsiSettings ?? indicators.settings
        let oscillator = points ?? self.oscillator
        let (rsiTop, rsiHeight) = panePlot(pane)
        let rsiStart = start(pane)
        func color(_ key: String) -> NSColor {
            Ink.overlay(study?.colors[key] ?? RSISettings.color(key, dark: dark), dark: dark)
        }
        func visible(_ key: String) -> Bool { study?.hidden.contains(key) != true }
        let strength = color("strength")
        let average = color("signal")
        let selected = hoveredIndex ?? data.count - 1
        let point = oscillator[selected]
        let top = rsiStart + 1
        drawDivider(cg, y: rsiStart)
        caption("RSI \(settings.length)   \(point.map { priceText($0.value) } ?? "—")",
                x: 7, y: top, color: strength)
        if settings.showEMA {
            caption("EMA \(settings.emaLength)   \(point.map { priceText($0.ema) } ?? "—")",
                    x: compact ? 87 : 112, y: top, color: average)
        }

        let axis = scale(pane)
        func y(_ value: Double) -> CGFloat { rsiTop + axis.fraction(at: value) * rsiHeight }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.clip(to: CGRect(x: 0, y: rsiTop, width: bounds.width, height: rsiHeight))
        drawPaneAxis(pane, top: rsiTop, height: rsiHeight)
        let upper = y(Double(settings.upper)), lower = y(Double(settings.lower))
        if settings.background {
            cg.setFillColor(color("background").withAlphaComponent(dark ? 0.14 : 0.09).cgColor)
            cg.fill(CGRect(x: 0, y: upper, width: right, height: lower - upper))
        }
        cg.saveGState()
        if settings.showBands {
            cg.setLineDash(phase: 0, lengths: [4, 4])
            cg.setLineWidth(1)
            for (key, level) in [("upper", settings.upper), ("middle", 50), ("lower", settings.lower)] where visible(key) {
                let pos = y(Double(level))
                cg.setStrokeColor(color(key).withAlphaComponent(level == 50 ? 0.35 : 0.7).cgColor)
                cg.move(to: CGPoint(x: 0, y: pos))
                cg.addLine(to: CGPoint(x: right, y: pos))
                cg.strokePath()
                let gap: CGFloat = compact ? 10 : 13
                if port.paneScales[pane] == nil && lower - upper > gap && (level != 50 || min(lower - pos, pos - upper) > gap) {
                    text("\(level)", center: CGPoint(x: (right + bounds.width) / 2, y: pos))
                }
            }
        }
        cg.restoreGState()

        let first = max(0, indices.lowerBound - 1)
        let last = min(data.count - 1, indices.upperBound + 1)
        guard first <= last else { return }
        let rsi = CGMutablePath(), ema = CGMutablePath()
        var segments = [(start: Int, end: Int)]()
        for i in first...last {
            guard let p = oscillator[i] else { continue }
            let a = CGPoint(x: x(i), y: y(p.value)), b = CGPoint(x: x(i), y: y(p.ema))
            if i == first || oscillator[i - 1] == nil {
                segments.append((i, i))
                rsi.move(to: a)
                ema.move(to: b)
            } else {
                segments[segments.count - 1].end = i
                rsi.addLine(to: a)
                ema.addLine(to: b)
            }
        }
        // An empty path leaves the plot unclipped, so gradients would fill the
        // entire pane while RSI is warming up or the visible session has no values.
        guard !segments.isEmpty else { return }
        cg.saveGState()
        cg.clip(to: CGRect(x: 0, y: rsiTop - 1, width: right, height: rsiHeight + 2))
        func gradient(_ color: NSColor, from: CGFloat, to: CGFloat) {
            cg.saveGState()
            for segment in segments {
                cg.move(to: CGPoint(x: x(segment.start), y: from))
                for i in segment.start...segment.end {
                    cg.addLine(to: CGPoint(x: x(i), y: y(oscillator[i]!.value)))
                }
                cg.addLine(to: CGPoint(x: x(segment.end), y: from))
                cg.closePath()
            }
            cg.clip()
            let colors = [color.withAlphaComponent(0.06).cgColor, color.withAlphaComponent(0.75).cgColor]
            if let fade = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil) {
                cg.drawLinearGradient(fade, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
            }
            cg.restoreGState()
        }
        if settings.overbought { gradient(color("highFill"), from: upper, to: y(100)) }
        if settings.oversold { gradient(color("lowFill"), from: lower, to: y(0)) }
        cg.setLineDash(phase: 0, lengths: [])
        cg.setLineJoin(.round)
        if settings.showEMA {
            if study?.dashed?.contains("signal") == true { cg.setLineDash(phase: 0, lengths: [4, 3]) }
            cg.setLineWidth(1.25)
            cg.setStrokeColor(average.cgColor)
            cg.addPath(ema)
            cg.strokePath()
        }
        guard visible("strength") else { cg.restoreGState(); return }
        cg.setLineDash(phase: 0, lengths: study?.dashed?.contains("strength") == true ? [4, 3] : [])
        cg.setLineWidth(1.6)
        cg.setStrokeColor(strength.cgColor)
        cg.addPath(rsi)
        cg.strokePath()
        if let point, hoveredIndex != nil || first == last {
            cg.setFillColor(strength.cgColor)
            cg.fillEllipse(in: CGRect(x: x(selected) - 3, y: y(point.value) - 3, width: 6, height: 6))
        }
        cg.restoreGState()
    }
}

private extension CandlePlot {
    func drawWave(_ cg: CGContext, indices: ClosedRange<Int>, yPrice: (Double) -> CGFloat) {
        let settings = indicators.waveTrend ? indicators.wave : simulation?.indicators.wave?.settings ?? indicators.wave
        let blue = Ink.overlay(settings.fastColor, dark: dark)
        let amber = Ink.overlay(settings.slowColor, dark: dark)
        let visible = max(0, indices.lowerBound - 1)...min(data.count - 1, indices.upperBound + 1)
        var range = max(80.0, Double(settings.threshold + 10))
        for i in visible {
            if let p = wavePoints[i] { range = max(range, abs(p.fast) + 6, abs(p.slow) + 6) }
        }
        waveFit = PaneScale(center: 0, span: ceil(range / 10) * 20)
        let axis = scale(.wave)
        let (waveTop, waveHeight) = panePlot(.wave)
        func y(_ v: Double) -> CGFloat { waveTop + axis.fraction(at: v) * waveHeight }
        cg.saveGState()
        defer { cg.restoreGState() }
        drawDivider(cg, y: waveStart)

        let focus = hoveredIndex ?? data.count - 1
        let point = wavePoints[focus]
        var left: CGFloat = 7
        func add(_ title: String, _ ink: NSColor) {
            let width = (title as NSString).size(withAttributes: [.font: captionFont]).width
            guard left + width < bounds.width - 4 else { return }
            caption(title, x: left, y: waveStart + 1, color: ink)
            left += width + (compact ? 9 : 15)
        }
        add("\(indicators.waveTrend ? "WT1" : "SIM WT1")  \(point.map { priceText($0.fast) } ?? "—")", blue)
        add("WT2  \(point.map { priceText($0.slow) } ?? "—")", amber)
        if wavePending { add("Setups pending history", label) }
        let lastSetup = hoveredIndex ?? indices.last { wavePoints[$0]?.setup == true }
        if let i = lastSetup, let cross = wavePoints[i], cross.cross != 0 {
            let tint = cross.setup ? (cross.cross > 0 ? Ink.up(dark) : Ink.down(dark)) : label
            let age = hoveredIndex == nil && i < focus ? " · \(focus - i) bars ago" : ""
            add((cross.cross > 0 ? "↑ " : "↓ ") + cross.status + age, tint)
            if hoveredIndex != nil {
                for check in cross.checks {
                    let name = check.filter.label + (check.mode == .require ? "*" : "")
                    add("\(check.mark) \(name)", check.failure == nil ? tint : label)
                }
            }
        }
        if !wavePending, let point {
            func arrow(_ side: Int?) -> String { side == 1 ? "↑" : side == -1 ? "↓" : side == 0 ? "→" : "—" }
            if let rsi = point.rsi { add("RSI \(Int(rsi.rounded()))", label) }
            add("4h \(arrow(point.four))   Week \(arrow(point.week))", label)
        }
        guard waveHeight > 8 else { return }
        cg.saveGState()
        cg.clip(to: CGRect(x: 0, y: waveTop, width: bounds.width, height: waveHeight))
        drawPaneAxis(.wave, top: waveTop, height: waveHeight)

        cg.setLineWidth(1)
        for side in [-1.0, 1.0] {
            let tint = side > 0 ? Ink.down(dark) : Ink.up(dark)
            let edge = y(side * 50), outer = y(side * 60)
            cg.setFillColor(tint.withAlphaComponent(dark ? 0.16 : 0.10).cgColor)
            cg.fill(CGRect(x: 0, y: min(edge, outer), width: right, height: abs(edge - outer)))
        }
        let threshold = Double(settings.threshold)
        for level in [-threshold, 0, threshold] {
            let pos = y(level)
            cg.setLineDash(phase: 0, lengths: level == 0 ? [] : [4, 4])
            cg.setStrokeColor(label.withAlphaComponent(level == 0 ? 0.35 : 0.6).cgColor)
            cg.move(to: CGPoint(x: 0, y: pos))
            cg.addLine(to: CGPoint(x: right, y: pos))
            cg.strokePath()
            if port.paneScales[.wave] == nil && (level == 0 || abs(pos - y(0)) >= (compact ? 11 : 14)) {
                text("\(Int(level))", center: CGPoint(x: (right + bounds.width) / 2, y: pos))
            }
        }

        cg.clip(to: CGRect(x: 0, y: waveTop, width: right, height: waveHeight))
        cg.setLineJoin(.round)
        for fast in [true, false] {
            cg.setStrokeColor((fast ? blue : amber).cgColor)
            cg.setLineWidth(fast ? 1.7 : 1.4)
            cg.setLineDash(phase: 0, lengths: fast ? [] : [4, 2])
            for i in visible {
                guard let point = wavePoints[i] else { continue }
                let location = CGPoint(x: x(i), y: y(fast ? point.fast : point.slow))
                if i == visible.lowerBound || wavePoints[i - 1] == nil { cg.move(to: location) }
                else { cg.addLine(to: location) }
            }
            cg.strokePath()
        }
        cg.restoreGState()
        cg.setLineDash(phase: 0, lengths: [])
        cg.setLineJoin(.round)
        cg.clip(to: CGRect(x: 0, y: priceTop, width: right, height: bottom - priceTop))
        let surface = Ink.surface(dark)
        let radius: CGFloat = compact ? 5.5 : 6.5
        let waveBottom = waveTop + waveHeight + 8
        var lastScoreEnd: CGFloat = -1
        for i in indices {
            guard let p = wavePoints[i], p.cross != 0, p.setup || settings.showCrosses else { continue }
            let px = x(i), py = y(p.slow)
            let inside = py >= waveTop && py <= waveBottom - 7
            guard p.setup else {
                guard inside else { continue }
                cg.setLineWidth(1.3)
                cg.setStrokeColor(surface.cgColor)
                cg.setFillColor(label.cgColor)
                cg.addEllipse(in: CGRect(x: px - 2.7, y: py - 2.7, width: 5.4, height: 5.4))
                cg.drawPath(using: .fillStroke)
                continue
            }
            let long = p.cross > 0
            let tint = long ? Ink.up(dark) : Ink.down(dark)
            let (passed, total) = p.score
            // Both shapes start at the tip and run clockwise around their right half.
            func marker(_ vertices: [CGPoint]) {
                let path = CGMutablePath()
                path.addLines(between: vertices)
                path.closeSubpath()
                cg.setLineWidth(4)
                cg.setStrokeColor(surface.cgColor)
                cg.setFillColor(surface.cgColor)
                cg.addPath(path)
                cg.drawPath(using: .fillStroke)
                cg.setStrokeColor(tint.cgColor)
                cg.setFillColor(tint.cgColor)
                cg.setLineWidth(1.8)
                cg.addPath(path)
                cg.drawPath(using: passed == total ? .fillStroke : .stroke)
                if passed > 0 && passed < total {
                    cg.addLines(between: Array(vertices.prefix(3)))
                    cg.fillPath()
                }
            }
            if inside {
                marker([CGPoint(x: px, y: py - radius), CGPoint(x: px + radius, y: py),
                        CGPoint(x: px, y: py + radius), CGPoint(x: px - radius, y: py)])
            }
            let top = long ? py - radius - 16 : py + radius + 1
            if inside && top >= waveTop && top < waveBottom - 14 && total > 0 && !compact &&
                waveHeight > 60 && px > lastScoreEnd + 21 && px < right - 16 {
                let scoreColor = dark ? tint : Ink.color(long ? 0x007363 : 0xbc3049)
                caption("\(passed)/\(total)", x: px - 9, y: top, color: scoreColor, limit: right)
                lastScoreEnd = px + 12
            }
            if settings.priceMarkers {
                let dy: CGFloat = long ? 1 : -1
                let tip = yPrice(long ? data[i].low : data[i].high) + 4 * dy
                let base = tip + 10 * dy
                guard min(base, tip) >= priceTop + 2 && max(base, tip) <= priceBottom - 2 else { continue }
                marker([CGPoint(x: px, y: tip), CGPoint(x: px + 6, y: base),
                        CGPoint(x: px, y: base), CGPoint(x: px - 6, y: base)])
            }
        }
    }
}

private extension CandlePlot {
    func drawStudy(_ plot: StudyPlot, _ cg: CGContext, _ indices: ClosedRange<Int>,
                   top: CGFloat, height: CGFloat, y: (Double) -> CGFloat) {
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setLineDash(phase:0,lengths:[])
        let selected = hoveredIndex ?? data.count-1
        if let points = plot.rsiPoints {
            drawRSI(cg, indices: indices, pane: plot.panel, study: plot.instance, points: points)
            cg.clip(to: CGRect(x: 0, y: top, width: right, height: height))
            drawStudyMarkers(plot, cg, indices, top: top, height: height, y: y)
            return
        }
        if plot.pane {
            let edge = start(plot.panel)
            drawDivider(cg,y:edge)
            let values = plot.lines.compactMap { line in line.values[selected].map { priceText($0) } }
            caption(plot.instance.title + "    " + (plot.error ?? values.joined(separator:"   ")),
                    x:7,y:edge+1,color:label,limit:right-10)
            let axis = scale(plot.panel)
            if height > 24 {
                for fraction in (height > 56 ? [0.12,0.5,0.88] : [0.5]) {
                    text(priceText(axis.value(at:fraction)),center:CGPoint(x:(right+bounds.width)/2,y:top+fraction*height))
                }
            }
        } else if let error = plot.error, studyPlots.first(where: { !$0.pane && $0.error != nil })?.panel == plot.panel {
            caption(plot.instance.name + " · " + error,x:7,y:top+2,color:label,limit:right-12)
        }
        cg.clip(to:CGRect(x:0,y:top,width:right,height:height))
        for (a,b) in plot.program.fills {
            guard let first = plot.lines.first(where: { $0.title == a }),
                  let other = plot.lines.first(where: { $0.title == b }) else { continue }
            cg.setFillColor(Ink.overlay(first.color,dark:dark).withAlphaComponent(0.10).cgColor)
            for i in indices where i > 0 {
                guard let u = first.values[i-1], let v = first.values[i],
                      let w = other.values[i], let z = other.values[i-1] else { continue }
                cg.addLines(between:[CGPoint(x:x(i-1),y:y(u)), CGPoint(x:x(i),y:y(v)),
                                     CGPoint(x:x(i),y:y(w)), CGPoint(x:x(i-1),y:y(z))])
                cg.fillPath()
            }
        }
        if plot.pane {
            for line in plot.lines {
                let kind = plot.program.steps.first { $0.id == line.title }?.kind
                let color = Ink.overlay(line.color,dark:dark)
                cg.setStrokeColor(color.cgColor)
                cg.setFillColor(color.withAlphaComponent(0.72).cgColor)
                cg.setLineWidth(kind == .level ? 0.8 : 1.5)
                cg.setLineDash(phase:0,lengths:kind == .level || plot.instance.dashed?.contains(line.title) == true ? [4,3] : [])
                var drawing = false
                for i in indices {
                    guard let v = line.values[i] else { drawing = false; continue }
                    let p = CGPoint(x:x(i),y:y(v))
                    if kind == .histogram {
                        cg.fill(CGRect(x:p.x-port.spacing*0.35,y:min(y(0),p.y),width:port.spacing*0.7,height:abs(p.y-y(0))))
                    } else if drawing { cg.addLine(to:p) }
                    else { cg.move(to:p); drawing = true }
                }
                cg.strokePath()
            }
        }
        drawStudyMarkers(plot, cg, indices, top: top, height: height, y: y)
    }

    func drawStudyMarkers(_ plot: StudyPlot, _ cg: CGContext, _ indices: ClosedRange<Int>,
                          top: CGFloat, height: CGFloat, y: (Double) -> CGFloat) {
        for (n,key) in plot.program.outputs.enumerated() {
            guard let values = plot.markers[key.id] else { continue }
            cg.setFillColor(Ink.overlay(plot.instance.color(key.id,at:n),dark:dark).cgColor)
            for i in indices where values[i] == 1 {
                let pos = plot.pane ? top+height-5 : y(data[i].low)+7
                cg.fillEllipse(in:CGRect(x:x(i)-3.5,y:pos-3.5,width:7,height:7))
            }
        }
    }
}
