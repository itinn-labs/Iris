import AppKit

// Each column represents one real candle start on at least one chart.
// Closed sessions and quiet tickers leave holes, never invented prices.
@MainActor final class OverviewTimeline {
    private weak var workspace: Workspace?
    private weak var cursorOwner: CandlePlot?
    private(set) var cursor: Int?
    var cursorColumn: Int? { cursor.flatMap { columns[$0] } }
    private(set) var view = Viewport()
    private(set) var times: [Int] = []
    private var columns: [Int: Int] = [:]
    private var interval: Interval?
    private var hours: TradingHours?

    private struct SeriesKey: Equatable {
        let symbol: String
        let count: Int
        let first, last: Int?
    }
    private var series: [SeriesKey] = []

    init(_ workspace: Workspace) { self.workspace = workspace }

    // Daily timestamps encode an exchange date at local midnight. Use noon
    // UTC on that date for the common axis across US and European listings.
    nonisolated static func key(_ time: Int, daily: Bool) -> Int {
        daily ? ((time + 43200) / 86400) * 86400 + 43200 : time
    }

    func index(_ time: Int) -> Int? { columns[Self.key(time, daily: interval?.isIntraday == false)] }

    func setEnabled(_ enabled: Bool) {
        guard let workspace else { return }
        cursor = nil
        cursorOwner = nil
        if enabled {
            refresh()
            let source = workspace.selected.plot
            view = source.port
            if view.offset > 0, let time = source.rightEdgeTime, let column = index(time) {
                view.offset = CGFloat(times.count - 1 - column)
            }
        }
        for pane in workspace.panes { pane.plot.link(enabled ? self : nil) }
    }

    // Only rebuild when history boundaries change. Updating the current
    // candle, moving the pointer and dragging do not merge history again.
    func refresh() {
        guard let workspace else { return }
        let selected = workspace.selected.store
        let changed = interval != selected.interval || hours != selected.chartHours
        let next = workspace.panes.map { pane in
            let bars = pane.store.chartBars.displayed
            return SeriesKey(symbol: pane.store.instrument.id, count: bars.count,
                             first: bars.first?.time, last: bars.last?.time)
        }
        guard changed || next != series else { return }
        if changed {
            interval = selected.interval
            hours = selected.chartHours
            view = Viewport()
            cursor = nil
        }
        series = next
        let prior = times.count - 1 - Int(view.offset)
        let anchor = view.offset > 0 && times.indices.contains(prior) ? times[prior] : nil
        let daily = interval?.isIntraday == false
        var merged = Set<Int>()
        for pane in workspace.panes where pane.store.interval == interval {
            for bar in pane.store.chartBars.displayed { merged.insert(Self.key(bar.time, daily: daily)) }
        }
        times = merged.sorted()
        columns = Dictionary(uniqueKeysWithValues: times.enumerated().map { ($1, $0) })
        if let anchor, let column = columns[anchor] {
            view.offset = CGFloat(times.count - 1 - column) + view.offset.truncatingRemainder(dividingBy: 1)
        }
        if let cursor, columns[cursor] == nil { self.cursor = nil }
        for pane in workspace.panes { pane.plot.follow(view) }
    }

    func navigate(from source: CandlePlot, older: Bool = false) {
        guard let workspace else { return }
        if cursorOwner !== source { cursor = nil; cursorOwner = nil }
        view = source.port
        for pane in workspace.panes where pane.plot !== source { pane.plot.follow(view) }
        guard older, !times.isEmpty else { return }
        let bars = view.tileBars ?? CGFloat(workspace.overview?.bars ?? 52)
        let left = times.count - Int(ceil(bars + view.offset + max(12, bars / 4)))
        let target = times[min(max(0, left), times.count - 1)]
        for pane in workspace.panes {
            let store = pane.store
            guard let first = store.chartBars.displayed.first, let column = index(first.time),
                  column >= left else { continue }
            store.loadOlder(through: target)
        }
    }

    func hover(_ stamp: Int?, from source: CandlePlot) {
        guard stamp != nil || cursorOwner === source else { return }
        cursorOwner = stamp == nil ? nil : source
        guard cursor != stamp else { return }
        cursor = stamp
        for pane in workspace?.panes ?? [] where pane.plot !== source { pane.plot.needsDisplay = true }
    }
}
