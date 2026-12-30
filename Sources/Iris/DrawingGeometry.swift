import AppKit

// Reproject the saved timestamp against the current session's candles. A weekend
// takes one bar of screen space, while measurements still use elapsed time.
struct DrawingScale {
    let area: CGRect
    let bars: [Candle]
    let lastX: CGFloat
    let spacing: CGFloat
    let top: Double
    let range: Double
    let interval: Interval
    let instrument: Instrument

    private func index(_ x: CGFloat) -> Int {
        bars.count - 1 + Int(((x - lastX) / spacing).rounded())
    }

    // Count steps between actual chart bars, excluding gaps and blank margins.
    func candleDistance(from start: CGFloat, to end: CGFloat) -> Int {
        func loadedIndex(_ x: CGFloat) -> Int { min(bars.count - 1, max(0, index(x))) }
        return abs(loadedIndex(end) - loadedIndex(start))
    }

    private func time(_ i: Int) -> Int {
        let nearest = min(bars.count - 1, max(0, i))
        return interval.offset(bars[nearest].time, by: i - nearest, zone: instrument.zone)
    }

    func position(_ stamp: Int) -> CGFloat {
        var time = stamp
        if !interval.isIntraday {
            time = interval.calendarStart(stamp + (instrument.isForex ? instrument.tradingDayShift : 0), zone: instrument.zone, cmeSession: instrument.isFuture)
        }
        let count = bars.count
        func stampAt(_ i: Int) -> Int { bars[i].time }
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if stampAt(mid) < time { lo = mid + 1 } else { hi = mid }
        }
        if lo < count, stampAt(lo) == time { return CGFloat(lo) }
        if interval == .month && (lo == 0 || lo == count) {
            let edge = lo == 0 ? 0 : count - 1
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = instrument.zone
            let from = Date(timeIntervalSince1970: Double(stampAt(edge)))
            let to = Date(timeIntervalSince1970: Double(time))
            return CGFloat(edge + calendar.dateComponents([.month], from: from, to: to).month!)
        }
        if lo == 0 { return CGFloat(time - stampAt(0)) / CGFloat(interval.seconds) }
        let previous = stampAt(lo - 1)
        let span = lo < count ? stampAt(lo) - previous : interval.seconds
        return CGFloat(lo - 1) + CGFloat(time - previous) / CGFloat(span)
    }

    func point(_ anchor: DrawingAnchor) -> CGPoint {
        CGPoint(x: lastX + (position(anchor.time) - CGFloat(bars.count - 1)) * spacing,
                y: area.minY + (top - anchor.price) / range * area.height)
    }

    func anchor(_ point: CGPoint, snap: Bool) -> DrawingAnchor {
        let x = min(area.maxX, max(area.minX, point.x))
        let y = min(area.maxY, max(area.minY, point.y))
        return anchor(at: index(x), y: y, snap: snap)
    }

    private func anchor(at i: Int, y: CGFloat, snap: Bool) -> DrawingAnchor {
        let price = top - range * (y - area.minY) / area.height
        let ticks = (1 / instrument.tick).rounded()
        var rounded = (price * ticks).rounded() / ticks
        if snap, bars.indices.contains(i) {
            let b = bars[i]
            rounded = [b.open, b.high, b.low, b.close].min { abs($0 - price) < abs($1 - price) }!
        }
        return DrawingAnchor(time: time(i), price: rounded)
    }

    func moved(_ item: ChartDrawing, from origin: CGPoint, to p: CGPoint, snap: Bool) -> ChartDrawing {
        var result = item
        let a = point(item.start)
        // A whole shape can straddle the viewport. Only mouse-placed handles
        // clamp to the plot edges, otherwise a drag would pull hidden ends in.
        let shift = item.tool == .level ? 0 : Int(((p.x - origin.x) / spacing).rounded())
        let column = item.tool == .level ? index(p.x) : index(a.x) + shift
        let next = anchor(at: column, y: a.y + p.y - origin.y, snap: snap)
        let priceChange = item.tool == .vertical ? 0 : next.price - item.start.price
        func move(_ source: DrawingAnchor) -> DrawingAnchor {
            let i = index(point(source).x)
            let stamp = shift == 0 ? source.time : source.time + time(i + shift) - time(i)
            return DrawingAnchor(time: stamp, price: source.price + priceChange)
        }
        result.start = move(item.start)
        result.end = item.end.map(move)
        result.plan?.target += priceChange
        return result
    }
}

struct DrawingShape {
    enum Hit { case start, end, target, body }
    let position: PlanShape?
    let item: ChartDrawing
    let start, end: CGPoint
    let a, b: CGPoint
    let box: CGRect
    let title: String
    let detail: String?
    let label: CGRect

    static var font: NSFont { .monospacedDigitSystemFont(ofSize: 11, weight: .semibold) }

    init(_ item: ChartDrawing, scale: DrawingScale, compact: Bool) {
        self.item = item
        position = PlanShape(item, scale: scale)
        let area = scale.area
        let first = scale.point(item.start)
        let last = item.end.map(scale.point) ?? first
        start = first
        end = last
        var from = first, to = last
        switch item.tool {
        case .level, .ray:
            if item.tool == .level { from.x = area.minX }
            to.x = max(from.x, area.maxX)
        case .vertical:
            from.y = area.minY
            to.y = area.maxY
        case .trend:
            if item.extendRight && abs(first.x - last.x) > 0.01 {
                if first.x > last.x { swap(&from, &to) }
                let slope = (to.y - from.y) / (to.x - from.x)
                if to.x < area.maxX { to.y += (area.maxX - to.x) * slope; to.x = area.maxX }
            }
        case .zone:
            if item.extendRight {
                from.x = min(first.x, last.x)
                to.x = max(area.maxX, max(first.x, last.x))
            }
        case .note, .measure, .long, .short: break
        }
        a = from
        b = to
        box = CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                     width: abs(from.x - to.x), height: abs(from.y - to.y))
        var text = item.label
        var secondLine: String?
        if item.isLevel {
            text = (text.isEmpty ? "" : text + "  ·  ") + scale.instrument.formatPrice(item.start.price)
        } else if item.tool == .measure {
            let candles = scale.candleDistance(from: first.x, to: last.x)
            let measurement = item.measurement(instrument: scale.instrument, candles: candles)
            text = measurement.move
            secondLine = measurement.detail
        }
        title = text
        detail = secondLine
        func textWidth(_ line: String) -> CGFloat {
            ceil((line as NSString).size(withAttributes: [.font: Self.font]).width)
        }
        let width = min(area.width - 6, max(textWidth(text), secondLine.map(textWidth) ?? 0) + 12)
        let h: CGFloat = secondLine == nil ? (compact ? 17 : 19) : 38
        var x = first.x + 5, y = first.y - h - 4
        switch item.tool {
        case .level, .ray: x = area.maxX - width - 4
        case .vertical: y = area.minY + 5
        case .zone: x = min(box.maxX, area.maxX) - width - 4; y = box.minY + 3
        case .measure:
            x = box.midX - width / 2
            y = box.minY - h - 6
            if y < area.minY && box.maxY + h + 6 <= area.maxY { y = box.maxY + 6 }
        case .trend: x = (first.x + last.x - width) / 2; y = (first.y + last.y) / 2 - h - 3
        case .note: y = first.y - h / 2
        case .long, .short: break
        }
        if item.tool == .measure || (item.tool == .note && area.contains(first)) {
            x = max(area.minX + 3, min(area.maxX - width - 3, x))
            y = max(area.minY + 2, min(area.maxY - h - 2, y))
        } else if item.isLevel && y < area.minY { y = first.y + 3 }
        let visible = box.insetBy(dx: -1, dy: -1).intersects(area)
        label = text.isEmpty || !visible ? .null : CGRect(x: x, y: y, width: width, height: h)
    }

    func hit(_ p: CGPoint, selected: Bool) -> Hit? {
        if let position { return position.hit(p, selected: selected) }
        func near(_ q: CGPoint) -> Bool { hypot(q.x - p.x, q.y - p.y) <= 7 }
        if selected {
            if item.end != nil && near(end) { return .end }
            if near(start) { return .start }
        }
        if label.contains(p) { return .body }
        if item.tool == .note { return near(start) ? .body : nil }
        if item.tool == .zone {
            // Leave the interior free for chart panning.
            return box.insetBy(dx: -5, dy: -5).contains(p) && !box.insetBy(dx: 5, dy: 5).contains(p) ? .body : nil
        }
        let dx = b.x - a.x, dy = b.y - a.y
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / max(0.01, dx * dx + dy * dy)))
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy) <= 5 ? .body : nil
    }

    func draw(_ cg: CGContext, selected: Bool, dark: Bool, overview: Bool, highlighted: Bool = false) {
        if item.tool.isPlan {
            position?.draw(cg, selected: selected || highlighted, dark: dark, overview: overview)
            return
        }
        let ink = Ink.overlay(item.color, dark: dark)
        let surface = Ink.surface(dark)
        cg.setLineWidth((overview ? 1 : CGFloat(item.width)) + (highlighted ? 1.5 : 0))
        cg.setLineDash(phase: 0, lengths: item.stroke.pattern)
        cg.setStrokeColor(ink.cgColor)
        if item.tool == .zone || item.tool == .measure {
            cg.setFillColor(Ink.overlay(item.fill, dark: dark).withAlphaComponent(Double(item.opacity) / 100).cgColor)
            cg.fill(box)
            cg.stroke(box)
        }
        if item.tool != .zone && item.tool != .note {
            cg.move(to: a)
            cg.addLine(to: b)
            cg.strokePath()
        }
        cg.setLineDash(phase: 0, lengths: [])
        if !label.isNull && (!overview || item.tool == .note) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            if detail != nil { paragraph.alignment = .center }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: Self.font, .foregroundColor: ink, .paragraphStyle: paragraph
            ]
            surface.withAlphaComponent(0.94).setFill()
            let background = NSBezierPath(roundedRect: label, xRadius: 4, yRadius: 4)
            background.fill()
            if highlighted {
                ink.setStroke()
                background.lineWidth = 1.5
                background.stroke()
            }
            if let detail {
                ink.withAlphaComponent(0.4).setStroke()
                background.stroke()
                let row = CGRect(x: label.minX + 5, y: label.minY + 4, width: label.width - 10, height: 15)
                (title as NSString).draw(in: row, withAttributes: attributes)
                attributes[.foregroundColor] = Ink.color(dark ? 0xc3cbd9 : 0x45536a)
                (detail as NSString).draw(in: row.offsetBy(dx: 0, dy: 15), withAttributes: attributes)
                cg.setStrokeColor(ink.cgColor)
            } else {
                (title as NSString).draw(in: label.insetBy(dx: 5, dy: (label.height - 15) / 2), withAttributes: attributes)
            }
        }
        guard selected else { return }
        cg.setLineWidth(1.7)
        cg.setFillColor(surface.cgColor)
        for anchor in item.end == nil ? [start] : [start, end] {
            cg.addEllipse(in: CGRect(x: anchor.x - 4, y: anchor.y - 4, width: 8, height: 8))
            cg.drawPath(using: .fillStroke)
        }
    }
}
