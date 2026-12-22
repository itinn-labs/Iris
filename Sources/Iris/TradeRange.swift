import AppKit

struct PracticeTrade: Equatable {
    let entry: BrokerFill
    let exit: BrokerFill?
    let stop, target, pnl: Double?

    var summary: String {
        let side = entry.buy ? "▲" : "▼"
        let basis = entry.reported == "Average" ? "avg " : ""
        let end = exit.map { priceText($0.price) } ?? "Open"
        let value = pnl.map { ($0 > 0 ? "+" : "") + priceText($0 == 0 ? 0 : $0) } ?? "—"
        return "\(side) \(basis)\(priceText(entry.price)) → \(end)  ·  \(value) \(entry.contract.currency)"
    }

    func details(zone: TimeZone) -> [String] {
        let format = Date.FormatStyle(date: .abbreviated, time: .standard, timeZone: zone)
        func stamp(_ fill: BrokerFill) -> String { Date(timeIntervalSince1970: Double(fill.time)).formatted(format) }
        let status = exit.map { "\($0.reported) · \(stamp($0)) · Net" } ?? "Open · Gross P&L"
        let levels = TradeRange.levels(entry: entry.price, stop: stop, target: target)
        return ["Iris Paper  ·  \(entry.buy ? "Long" : "Short")  ·  \(stamp(entry))", summary, levels, status]
    }
}

// Draw protection behind the candles. An exit at a different price (gap or
// manual close) stays distinct from the original horizontal order level.
struct TradeRange {
    let start, end: CGPoint
    let stopY, targetY: CGFloat?
    let spacing: CGFloat

    static func levels(entry: Double, stop: Double?, target: Double?) -> String {
        var text = "TP " + (target.map(priceText) ?? "—") + "   SL " + (stop.map(priceText) ?? "—")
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

    func paint(_ cg: CGContext, dark: Bool) {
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

struct PracticeMark {
    let trade: PracticeTrade
    let range: TradeRange
    var badge: CGRect = .null

    init?(_ trade: PracticeTrade, scale: DrawingScale, indices: ClosedRange<Int>) {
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
        guard first != nil || trade.entry.time < scale.bars[0].time else { return nil }
        let begin = first ?? -1
        guard begin <= end, begin <= indices.upperBound else { return nil }
        func x(_ i: Int) -> CGFloat { scale.lastX - CGFloat(scale.bars.count - 1 - i) * scale.spacing }
        func y(_ p: Double) -> CGFloat { scale.area.minY + (scale.top - p) / scale.range * scale.area.height }
        self.trade = trade
        range = TradeRange(start: CGPoint(x: x(begin), y: y(trade.entry.price)),
                           end: CGPoint(x: x(end), y: y(trade.exit?.price ?? trade.entry.price)),
                           stopY: trade.stop.map(y), targetY: trade.target.map(y), spacing: scale.spacing)
    }

    mutating func draw(_ cg: CGContext, badges: inout ChartBadges) {
        let blue = Ink.color(badges.dark ? 0x94bdff : 0x214ea7)
        let color = (trade.pnl ?? 0) == 0 ? blue : (trade.pnl ?? 0) > 0 ?
            Ink.color(badges.dark ? 0x4fe0be : 0x00715f) : Ink.color(badges.dark ? 0xff8795 : 0xc42244)
        var a = range.start, b = range.end
        if trade.exit != nil && abs(a.x - b.x) < 12 {
            a.x -= 5
            b.x += 5
        }
        cg.setLineWidth(1.3)
        cg.setStrokeColor(color.cgColor)
        cg.setLineDash(phase: 0, lengths: [4, 3])
        cg.move(to: a)
        cg.addLine(to: b)
        cg.strokePath()
        cg.setLineDash(phase: 0, lengths: [])
        cg.setStrokeColor(Ink.surface(badges.dark).cgColor)
        let sign: CGFloat = trade.entry.buy ? 1 : -1
        cg.setFillColor(blue.cgColor)
        cg.move(to: CGPoint(x: a.x, y: a.y - 5 * sign))
        cg.addLine(to: CGPoint(x: a.x + 5.5, y: a.y + 5 * sign))
        cg.addLine(to: CGPoint(x: a.x - 5.5, y: a.y + 5 * sign))
        cg.closePath()
        cg.drawPath(using: .fillStroke)
        guard trade.exit != nil else { return }
        cg.setFillColor(color.cgColor)
        cg.move(to: CGPoint(x: b.x, y: b.y - 5))
        cg.addLine(to: CGPoint(x: b.x + 5, y: b.y))
        cg.addLine(to: CGPoint(x: b.x, y: b.y + 5))
        cg.addLine(to: CGPoint(x: b.x - 5, y: b.y))
        cg.closePath()
        cg.drawPath(using: .fillStroke)
        let pin = badges.area.contains(b) ? b : a
        let center = CGPoint(x: range.rect.midX, y: pin.y + (pin.y <= badges.area.midY ? -38 : 38))
        badge = badges.label(trade.summary, pin: pin, center: center, ink: color, cg: cg, allowMargins: true) ?? .null
    }

    func inspect(_ point: CGPoint, area: CGRect, dark: Bool, zone: TimeZone, cg: CGContext) -> Bool {
        guard area.contains(point), badge.contains(point) || range.rect.insetBy(dx: -7, dy: -9).contains(point) else { return false }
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
