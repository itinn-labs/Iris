import Foundation

// The second anchor controls the width of the drawing, never the trading horizon.
// Recalculate from the chart's actual candles so edits and history reloads agree.
struct PlanEvaluation {
    enum State: String {
        case waiting = "Waiting for entry", open = "Open", target = "Target hit", stop = "Stopped"
        case ambiguous = "Both hit · order unknown", history = "Load earlier bars"
        case roll = "Contract rolled", budget = "Over budget"
    }

    var state: State = .waiting
    var entryIndex: Int?
    var lastIndex: Int?
    var price: Double?
    var profit: Double?
    var multiple: Double?
    var boxEndProfit: Double?

    init(_ drawing: ChartDrawing, totals: PlanTotals, scale: DrawingScale) {
        guard let end = drawing.end, let target = drawing.plan?.target else { return }
        let stop = end.price
        guard totals.quantity > 0 else { state = .budget; return }
        let bars = scale.bars
        guard !bars.isEmpty else { state = .history; return }
        let anchor = scale.position(drawing.start.time)
        guard anchor >= 0 else { state = .history; return }
        guard anchor <= CGFloat(bars.count - 1) else { return }
        let first = Int(anchor.rounded(.up))
        let entry = drawing.start.price
        let long = drawing.tool == .long
        let units = Double(totals.quantity) * (scale.instrument.contractDollarsPerPoint ?? 1) * (long ? 1 : -1)
        let edge = scale.position(end.time).rounded(.down)
        for i in first..<bars.count {
            let b = bars[i]
            guard b.mesExpiry == bars[first].mesExpiry, b.openingExpiry(scale.interval) == b.mesExpiry else {
                state = .roll; return
            }
            if entryIndex == nil {
                guard b.low <= entry && entry <= b.high else { continue }
                entryIndex = i
            }
            lastIndex = i
            let hitStop = long ? b.low <= stop : b.high >= stop
            let hitTarget = long ? b.high >= target : b.low <= target
            // A gap at the open of a later bar resolves the order before its wicks.
            if i != entryIndex {
                if long ? b.open <= stop : b.open >= stop { state = .stop; price = b.open; break }
                if long ? b.open >= target : b.open <= target { state = .target; price = target; break }
            }
            if hitStop && hitTarget { state = .ambiguous; return }
            // On the entry bar, ignore wicks that might have happened before entry.
            if hitStop && (i != entryIndex || (long ? b.open >= entry || b.close <= stop : b.open <= entry || b.close >= stop)) {
                state = .stop; price = stop; break
            }
            if hitTarget && (i != entryIndex || (long ? b.open <= entry || b.close >= target : b.open >= entry || b.close <= target)) {
                state = .target; price = target; break
            }
            if edge > anchor && CGFloat(i) == edge && i < bars.count - 1 {
                boxEndProfit = (b.close - entry) * units
            }
        }
        guard let i = lastIndex else { return }
        if price == nil { state = .open; price = bars[i].close }
        guard let price else { return }
        let move = (price - entry) * (long ? 1 : -1)
        profit = (price - entry) * units
        multiple = move / abs(entry - stop)
    }
}
