import AppKit

// Share the cursor's time independently of each chart's candle positions.
@MainActor final class OverviewTimeline {
    private weak var workspace: Workspace?
    private weak var cursorOwner: CandlePlot?
    struct Level: Equatable {
        let pane: OscillatorPane?
        let fraction: CGFloat
        let instrumentID: String
        let price: Double?
    }

    private(set) var cursor: Int?
    private(set) var level: Level?
    private(set) var cursorIsDate = false
    private(set) var view = Viewport()
    private(set) var anchor: Int?
    private var interval: Interval?
    private var hours: TradingHours?

    init(_ workspace: Workspace) { self.workspace = workspace }

    // Daily timestamps encode an exchange date at local midnight. Use noon
    // UTC on that date for comparison across US and European listings.
    nonisolated static func key(_ time: Int, daily: Bool) -> Int {
        daily ? ((time + 43200) / 86400) * 86400 + 43200 : time
    }

    func setEnabled(_ enabled: Bool) {
        guard let workspace else { return }
        clear()
        if enabled, workspace.overview != nil {
            interval = workspace.selected.store.interval
            hours = workspace.selected.store.chartHours
            captureView(from: workspace.selected.plot)
        }
        let visible = workspace.visible
        for pane in workspace.panes {
            pane.plot.link(enabled && visible.contains { $0 === pane } ? self : nil)
        }
    }

    func refresh() {
        guard let workspace, workspace.overview != nil else { return }
        let selected = workspace.selected.store
        guard interval != selected.interval || hours != selected.chartHours else { return }
        interval = selected.interval
        hours = selected.chartHours
        view = Viewport()
        anchor = nil
        clear()
    }

    private func captureView(from source: CandlePlot) {
        view = source.port
        anchor = view.offset > 0 ? source.rightEdgeTime : nil
    }

    // Overview retains linked zoom and pan. The right edge follows a candle
    // time instead of a shared column number when histories differ.
    func navigate(from source: CandlePlot, older: Bool = false) {
        guard let workspace, workspace.overview != nil else { return }
        if cursorOwner != nil && cursorOwner !== source { clear() }
        captureView(from: source)
        for pane in workspace.visible where pane.plot !== source {
            pane.plot.follow(view, anchor: anchor)
            if older {
                if let target = source.prefetchTime, let first = pane.store.chartBars.displayed.first, first.time > target {
                    pane.store.loadOlder(through: target)
                } else {
                    pane.plot.prefetchIfNeeded()
                }
            }
        }
    }

    func ownsCursor(_ source: CandlePlot) -> Bool { cursorOwner === source }

    func hover(_ stamp: Int?, from source: CandlePlot, isDate: Bool = false, level: Level? = nil) {
        guard stamp != nil || cursorOwner === source else { return }
        let changedCandle = cursorOwner !== source || cursor != stamp || cursorIsDate != isDate
        guard changedCandle || self.level != level else { return }
        cursorOwner = stamp == nil ? nil : source
        cursor = stamp
        cursorIsDate = isDate
        self.level = stamp == nil ? nil : level
        for pane in workspace?.visible ?? [] where pane.plot !== source {
            // Moving vertically over a candle only needs a redraw.
            if changedCandle { pane.plot.cursorChanged() }
            else { pane.plot.needsDisplay = true }
        }
    }

    func clear() {
        cursor = nil
        level = nil
        cursorIsDate = false
        cursorOwner = nil
        for pane in workspace?.visible ?? [] { pane.plot.cursorChanged() }
    }
}
