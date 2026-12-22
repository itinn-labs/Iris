import AppKit

struct PositionPlan: Codable, Equatable {
    var target: Double
    var quantity = 1
    var budget: Double?
}

struct PlanTotals: Equatable {
    let quantity: Int
    let perUnit, risk, reward, multiple: Double
}

extension ChartDrawing {
    func planTotals(_ instrument: Instrument) -> PlanTotals? {
        guard tool.isPlan, let plan, let end else { return nil }
        let tick = instrument.tick
        let sign: Double = tool == .long ? 1 : -1
        let prices = [start.price, end.price, plan.target]
        guard prices.allSatisfy({ $0.isFinite && $0 > 0 && abs($0 / tick - ($0 / tick).rounded()) < 0.00001 }) else { return nil }
        let riskTicks = (sign * (start.price - end.price) / tick).rounded()
        let rewardTicks = (sign * (plan.target - start.price) / tick).rounded()
        guard riskTicks > 0, rewardTicks > 0 else { return nil }
        let cents = (tick * (instrument.contractDollarsPerPoint ?? 1) * 100).rounded()
        let perUnit = cents * riskTicks
        var size = plan.quantity
        if let budget = plan.budget {
            guard budget.isFinite, budget > 0, budget < 1e12,
                  abs(budget * 100 - (budget * 100).rounded()) < 0.00001 else { return nil }
            size = Int(((budget * 100).rounded() / perUnit).rounded(.down))
        } else if size < 1 { return nil }
        return PlanTotals(quantity: size, perUnit: perUnit / 100, risk: perUnit * Double(size) / 100,
                          reward: cents * rewardTicks * Double(size) / 100, multiple: rewardTicks / riskTicks)
    }

    mutating func placePlan(to anchor: DrawingAnchor, scale: DrawingScale) {
        let tick = scale.instrument.tick
        start.price = (start.price / tick).rounded() * tick
        let sign: Double = tool == .long ? 1 : -1
        let distance = max(1, (abs(anchor.price - start.price) / tick).rounded()) * tick
        var stop = anchor
        stop.price = start.price - sign * distance
        if stop.time == start.time {
            let origin = scale.point(start)
            let width = min(180, scale.area.width / 3)
            stop.time = scale.anchor(CGPoint(x: origin.x + (origin.x + width > scale.area.maxX ? -width : width),
                                             y: origin.y), snap: false).time
        }
        end = stop
        plan = PositionPlan(target: start.price + sign * distance * 2)
    }

    mutating func adjustPlan(_ part: DrawingShape.Hit, anchor: DrawingAnchor, tick: Double) {
        guard let stop = end, let target = plan?.target else { return }
        let sign: Double = tool == .long ? 1 : -1
        let price = (anchor.price / tick).rounded() * tick
        switch part {
        case .start:
            start.price = sign * max(sign * stop.price + tick, min(sign * target - tick, sign * price))
            if anchor.time != stop.time { start.time = anchor.time }
        case .end, .target:
            if part == .end { end?.price = sign * min(sign * start.price - tick, sign * price) }
            else { plan?.target = sign * max(sign * start.price + tick, sign * price) }
            if anchor.time != start.time { end?.time = anchor.time }
        case .body: break
        }
    }
}

struct PlanShape {
    let item: ChartDrawing
    let entry, stop, target: CGPoint
    let totals: PlanTotals
    let area: CGRect
    let currency: String
    let tick: Double

    init?(_ item: ChartDrawing, scale: DrawingScale) {
        guard let totals = item.planTotals(scale.instrument), let end = item.end, let plan = item.plan else { return nil }
        self.item = item
        self.totals = totals
        entry = scale.point(item.start)
        stop = scale.point(end)
        target = scale.point(DrawingAnchor(time: end.time, price: plan.target))
        area = scale.area
        currency = scale.instrument.currency
        tick = scale.instrument.tick
    }

    func hit(_ p: CGPoint, selected: Bool) -> DrawingShape.Hit? {
        if selected {
            for (point, part) in [(entry, DrawingShape.Hit.start), (stop, .end), (target, .target)] {
                if hypot(p.x - point.x, p.y - point.y) <= 8 { return part }
            }
        }
        let box = CGRect(x: min(entry.x, stop.x), y: min(stop.y, target.y),
                         width: abs(stop.x - entry.x), height: abs(stop.y - target.y))
        return box.insetBy(dx: -5, dy: -5).contains(p) ? .body : nil
    }

    private func colors(_ dark: Bool) -> (up: NSColor, down: NSColor, neutral: NSColor) {
        (Ink.color(dark ? 0x43dbad : 0x00745a), Ink.color(dark ? 0xff8595 : 0xc52c46), Ink.overlay(item.color, dark: dark))
    }

    // Keep the entire price layer behind the candles, including any continuation
    // beyond the user's drawing. Handles and the result marker are drawn last.
    func background(_ cg: CGContext, dark: Bool, scale: DrawingScale, result: PlanEvaluation?) {
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.clip(to: area)
        let (up, down, neutral) = colors(dark)
        let left = min(entry.x, stop.x), right = max(entry.x, stop.x)
        let last = result?.lastIndex.map { scale.lastX - CGFloat(scale.bars.count - 1 - $0) * scale.spacing } ?? right
        for (p, color) in [(stop, down), (target, up), (entry, neutral)] {
            cg.setFillColor(color.withAlphaComponent(dark ? 0.14 : 0.09).cgColor)
            cg.fill(CGRect(x: left, y: min(entry.y, p.y), width: right - left, height: abs(p.y - entry.y)))
            cg.setStrokeColor(color.withAlphaComponent(0.85).cgColor)
            cg.setLineWidth(p == entry ? 1.4 : 1)
            cg.setLineDash(phase: 0, lengths: p == entry ? [5, 3] : [])
            cg.move(to: CGPoint(x: left, y: p.y))
            cg.addLine(to: CGPoint(x: right, y: p.y))
            cg.strokePath()
            if last > right {
                cg.setLineDash(phase: 0, lengths: [2, 4])
                cg.move(to: CGPoint(x: right, y: p.y))
                cg.addLine(to: CGPoint(x: last, y: p.y))
                cg.strokePath()
            }
        }
    }

    func drawResult(_ cg: CGContext, result: PlanEvaluation, scale: DrawingScale, dark: Bool, time: String, strip: CGRect) {
        guard let end = item.end, let plan = item.plan else { return }
        let (up, down, neutral) = colors(dark)
        let text = Ink.color(dark ? 0xd7e0ed : 0x354259)
        let pnl = result.profit ?? 0
        let accent = pnl > 0 ? up : pnl < 0 ? down : text
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setLineDash(phase: 0, lengths: [])
        if let i = result.lastIndex, let price = result.price {
            var pin = scale.point(DrawingAnchor(time: scale.bars[i].time, price: price))
            if result.state == .open { pin.x += max(9, scale.spacing * 0.6 + 4) }
            if area.contains(pin) {
                cg.setFillColor(accent.cgColor)
                cg.setStrokeColor(Ink.surface(dark).cgColor)
                cg.setLineWidth(1.5)
                if result.state == .open {
                    cg.addEllipse(in: CGRect(x: pin.x - 3.5, y: pin.y - 3.5, width: 7, height: 7))
                } else {
                    cg.addLines(between: [CGPoint(x: pin.x, y: pin.y - 6), CGPoint(x: pin.x + 6, y: pin.y),
                                          CGPoint(x: pin.x, y: pin.y + 6), CGPoint(x: pin.x - 6, y: pin.y)])
                    cg.closePath()
                }
                cg.drawPath(using: .fillStroke)
            }
        }
        guard strip.height > 0 else { return }
        cg.clip(to: strip)
        cg.setFillColor(accent.withAlphaComponent(dark ? 0.09 : 0.055).cgColor)
        cg.fill(strip)
        let stacked = strip.height > 30
        let y = stacked ? strip.minY + 11 : strip.midY
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        func width(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) }
        var x: CGFloat = 10
        func put(_ s: String, _ ink: NSColor, at center: CGFloat, gap: CGFloat = 14) {
            (s as NSString).draw(at: CGPoint(x: x, y: (center - 7).rounded()), withAttributes: [.font: font, .foregroundColor: ink])
            x += width(s) + gap
        }
        func signed(_ value: Double) -> String { (value > 0 ? "+" : "") + priceText(value) }
        let direction = item.tool == .long ? "Long" : "Short"
        let name = item.label.isEmpty ? "Plan" : String(item.label.prefix(16))
        let detail = "\(name) · \(direction) \(totals.quantity) @ \(priceText(item.start.price))" +
            (stacked ? "" : " · \(priceText(totals.multiple))R")
        var status = result.state.rawValue
        if let gain = result.profit, let r = result.multiple {
            status += "  \(signed(gain)) \(currency)  \(signed(r))R"
        }
        let short = "Plan · " + direction
        if width(detail) + width(status) + 35 < strip.width { put(detail, neutral, at: y) }
        else if width(short) + width(status) + 35 < strip.width { put(short, neutral, at: y) }
        put(status, accent, at: y)

        let tp = "TP \(priceText(plan.target))", sl = "SL \(priceText(end.price))"
        let levelWidth = width(tp) + width(sl) + 26
        let remaining = strip.maxX - x - (stacked ? 0 : levelWidth)
        if let r = result.multiple, remaining > 90, result.state == .open {
            // Fixed center is entry. Each half measures progress to its own exit.
            let bar = CGRect(x: x, y: y - 2, width: 72, height: 4)
            let fraction = min(1, abs(r) / (r >= 0 ? totals.multiple : 1))
            cg.setFillColor(text.withAlphaComponent(0.18).cgColor)
            cg.fill(bar)
            let span = bar.width * fraction / 2
            cg.setFillColor(accent.cgColor)
            cg.fill(CGRect(x: r < 0 ? bar.midX - span : bar.midX, y: bar.minY, width: span, height: bar.height))
            cg.fill(CGRect(x: bar.midX - 1, y: y - 4, width: 2, height: 8))
            x += bar.width + 14
        } else if let value = result.price, result.state != .open {
            let finish = "@ \(priceText(value))  ·  \(time)"
            if width(finish) + 15 < remaining { put(finish, text, at: y) }
            else if width(time) + 15 < remaining { put(time, text, at: y) }
        }
        if let profit = result.boxEndProfit {
            let endText = "Box end  \(signed(profit)) \(currency)"
            if x + width(endText) + 16 + (stacked ? 0 : levelWidth) < strip.maxX {
                put(endText, profit == 0 ? text : profit > 0 ? up : down, at: y)
            }
        }
        if stacked { x = 10 }
        let row = stacked ? strip.maxY - 11 : y
        func ticks(_ price: Double) -> String { (abs(item.start.price - price) / tick).rounded().formatted(.number) }
        let levels = [
            (tp + "  ·  \(ticks(plan.target)) ticks  ·  +\(priceText(totals.reward))", sl + "  ·  \(ticks(end.price)) ticks  ·  −\(priceText(totals.risk))"),
            (tp + "  +\(priceText(totals.reward))", sl + "  −\(priceText(totals.risk))"),
            (tp, sl)
        ]
        for (a, b) in levels where x + width(a) + width(b) + 26 <= strip.maxX {
            if !stacked { x = strip.maxX - width(a) - width(b) - 26 }
            put(a, up, at: row, gap: 16)
            put(b, down, at: row)
            break
        }
        let ratio = priceText(totals.multiple) + "R"
        if stacked && x + width(ratio) + 8 < strip.maxX { put(ratio, text, at: row) }
    }

    func draw(_ cg: CGContext, selected: Bool, dark: Bool, overview: Bool) {
        guard selected, !overview else { return }
        let (up, down, neutral) = colors(dark)
        cg.setLineDash(phase: 0, lengths: [])
        for (p, color) in [(entry, neutral), (stop, down), (target, up)] {
            let ring = CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)
            cg.setLineWidth(3.5)
            cg.setStrokeColor(Ink.surface(dark).cgColor)
            cg.strokeEllipse(in: ring)
            cg.setLineWidth(2)
            cg.setStrokeColor(color.cgColor)
            cg.strokeEllipse(in: ring)
        }
    }
}
