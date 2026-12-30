import AppKit

struct AccountTrade: Equatable {
    let entry: BrokerFill
    let exit: BrokerFill?
    let stop, target: Double?
    var pnl: Double?
    var closedSize: Double?
    var averageEntry: Double?
    var pips: String?

    var summary: String {
        let side = entry.buy ? "▲" : "▼"
        let basis = averageEntry != nil || entry.reported == "Average" ? "avg " : ""
        let format = entry.contract.instrument?.formatPrice ?? priceText
        let end = exit.map { format($0.price) } ?? "Open"
        let value = pnl.map { ($0 > 0 ? "+" : "") + priceText($0 == 0 ? 0 : $0) } ?? "—"
        let broker = entry.contract.practiceSource == nil
        let source = broker ? (entry.paper == true ? "IB Paper" : "IB") : "Iris"
        let unit = broker ? "P&L" : entry.contract.currency
        let move = pips.map { $0 + "  ·  " } ?? ""
        return "\(source) \(side) \(basis)\(format(averageEntry ?? entry.price)) → \(end)  ·  \(move)\(value) \(unit)"
    }

    func details(zone: TimeZone) -> [String] {
        let format = Date.FormatStyle(date: .abbreviated, time: .standard, timeZone: zone)
        func stamp(_ fill: BrokerFill) -> String { Date(timeIntervalSince1970: Double(fill.time)).formatted(format) }
        if entry.contract.practiceSource == nil {
            let source = entry.paper == true ? "IBKR Paper" : "IBKR"
            let size = closedSize.map { $0.formatted(.number.precision(.fractionLength(0...8))) + " closed" } ?? "Open"
            let start = averageEntry == nil ? "Entry" : "First fill"
            let status = exit.map { "Exit \(stamp($0))  ·  " + (pnl == nil ? "P&L unavailable" : "IBKR realized P&L") }
                ?? "Open · IBKR unrealized P&L"
            return ["\(source)  ·  \(entry.buy ? "Long" : "Short")  ·  \(size)", summary,
                    "\(start) \(priceText(entry.price))  ·  \(stamp(entry))", status]
        }
        let status = exit.map { "\($0.reported) · \(stamp($0)) · Net" } ?? "Open · Gross P&L"
        let levels = TradeRange.levels(entry: entry.price, stop: stop, target: target, instrument: entry.contract.instrument)
        return ["Iris Paper  ·  \(entry.buy ? "Long" : "Short")  ·  \(stamp(entry))", summary, levels, status]
    }
}

// Draw protection behind the candles. An exit at a different price (gap or
// manual close) stays distinct from the original horizontal order level.
struct TradeRange {
    let start, end: CGPoint
    let stopY, targetY: CGFloat?
    let spacing: CGFloat

    static func levels(entry: Double, stop: Double?, target: Double?, instrument: Instrument? = nil) -> String {
        let format = instrument?.formatPrice ?? priceText
        var text = "TP " + (target.map(format) ?? "—") + "   SL " + (stop.map(format) ?? "—")
        if let stop, let target, (target - entry) * (entry - stop) > 0 {
            text += "   R:R 1:" + priceText(abs((target - entry) / (entry - stop)))
        }
        return text
    }

    var rect: CGRect {
        let prices = [start.y, end.y, stopY, targetY].compactMap { $0 }
        let pad = max(2, spacing / 2)
        return CGRect(x: start.x - pad, y: prices.min()!, width: end.x - start.x + 2 * pad,
                      height: prices.max()! - prices.min()!)
    }

    func paint(_ cg: CGContext, dark: Bool, realized: Double? = nil) {
        let box = rect
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setLineWidth(1)
        func line(_ y: CGFloat, _ ink: NSColor) {
            cg.setStrokeColor(ink.withAlphaComponent(0.8).cgColor)
            cg.move(to: CGPoint(x: box.minX, y: y))
            cg.addLine(to: CGPoint(x: box.maxX, y: y))
            cg.strokePath()
        }
        cg.setLineDash(phase: 0, lengths: [])
        if stopY == nil, targetY == nil, let realized, realized != 0 {
            // Show the actual move when protective levels are unknown.
            let tint = Ink.color(realized > 0 ? 0x16b397 : 0xe64964)
            cg.setFillColor(tint.withAlphaComponent(dark ? 0.15 : 0.10).cgColor)
            cg.fill(box)
        }
        for (price, color) in [(targetY, Ink.color(dark ? 0x37d6b1 : 0x008468)),
                               (stopY, Ink.color(dark ? 0xff778d : 0xd93151))] {
            guard let price else { continue }
            cg.setFillColor(color.withAlphaComponent(dark ? 0.16 : 0.115).cgColor)
            cg.fill(CGRect(x: box.minX, y: min(price, start.y), width: box.width, height: abs(start.y - price)))
            line(price, color)
        }
        cg.setLineDash(phase: 0, lengths: [3, 3])
        line(start.y, Ink.color(dark ? 0x92beff : 0x345fae))
    }
}

struct AccountTradeMark {
    let trade: AccountTrade
    let range: TradeRange

    init?(_ trade: AccountTrade, scale: DrawingScale, indices: ClosedRange<Int>) {
        func index(_ fill: BrokerFill) -> Int? {
            fill.index(in: scale.bars, instrument: scale.instrument, interval: scale.interval)
        }
        let end: Int
        if let exit = trade.exit {
            guard let i = index(exit) else { return nil }
            end = i
        } else { end = scale.bars.count - 1 }
        guard end >= indices.lowerBound else { return nil }
        let first = index(trade.entry)
        guard first != nil || (trade.entry.contract.practiceSource != nil && trade.entry.time < scale.bars[0].time)
        else { return nil }
        let begin = first ?? -1
        guard begin <= end, begin <= indices.upperBound else { return nil }
        func x(_ i: Int) -> CGFloat { scale.lastX - CGFloat(scale.bars.count - 1 - i) * scale.spacing }
        func y(_ p: Double) -> CGFloat { scale.area.minY + (scale.top - p) / scale.range * scale.area.height }
        self.trade = trade
        range = TradeRange(start: CGPoint(x: x(begin), y: y(trade.entry.price)),
                           end: CGPoint(x: x(end), y: y(trade.exit?.price ?? trade.entry.price)),
                           stopY: trade.stop.map(y), targetY: trade.target.map(y), spacing: scale.spacing)
    }

    func draw(_ cg: CGContext, dark: Bool, highlighted: Bool = false) {
        let blue = Ink.color(dark ? 0x94bdff : 0x214ea7)
        let color = (trade.pnl ?? 0) == 0 ? blue : (trade.pnl ?? 0) > 0 ?
            Ink.color(dark ? 0x4fe0be : 0x00715f) : Ink.color(dark ? 0xff8795 : 0xc42244)
        var a = range.start, b = range.end
        if trade.exit != nil && abs(a.x - b.x) < 12 {
            a.x -= 5
            b.x += 5
        }
        cg.setLineWidth(highlighted ? 3 : 1.3)
        cg.setStrokeColor(color.cgColor)
        cg.setLineDash(phase: 0, lengths: [4, 3])
        cg.move(to: a)
        cg.addLine(to: b)
        cg.strokePath()
        cg.setLineDash(phase: 0, lengths: [])
        let sign: CGFloat = trade.entry.buy ? 1 : -1
        ChartBadges.marker(cg, at: a, sign: sign, diamond: false, color: blue, dark: dark, radius: highlighted ? 7 : 5)
        guard trade.exit != nil else { return }
        ChartBadges.marker(cg, at: b, sign: sign, diamond: true, color: color, dark: dark, radius: highlighted ? 7 : 5)
    }

    func contains(_ point: CGPoint) -> Bool {
        range.rect.insetBy(dx: -10, dy: -9).contains(point)
    }

    func inspect(_ point: CGPoint, area: CGRect, dark: Bool, zone: TimeZone, cg: CGContext) -> Bool {
        guard area.contains(point), contains(point) else { return false }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let rows = trade.details(zone: zone)
        let width = min(area.width - 8, ceil(rows.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max()!) + 22)
        let box = CGRect(x: point.x > area.midX ? 5 : area.maxX - width - 5,
                         y: point.y > area.midY ? area.minY + 5 : area.maxY - 83, width: width, height: 78)
        guard area.contains(box) else { return false }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setLineDash(phase: 0, lengths: [])
        let path = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)
        Ink.surface(dark).setFill()
        path.fill()
        Ink.color(dark ? 0x515e75 : 0xc6cede).setStroke()
        path.stroke()
        for (i, row) in rows.enumerated() {
            (row as NSString).draw(in: CGRect(x: box.minX + 10, y: box.minY + 6 + CGFloat(i * 17),
                width: width - 18, height: 16), withAttributes: [.font: font,
                .foregroundColor: Ink.color(dark ? 0xe7efff : 0x22334b)])
        }
        return true
    }
}
