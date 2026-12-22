import AppKit

// Anchor each badge to its price. Keep the marker visible even when the label
// would cover another fill. Place editable levels before trade annotations.
struct ChartBadges {
    let area: CGRect
    let dark: Bool
    var used: [CGRect] = []

    static func marker(_ cg: CGContext, at p: CGPoint, sign: CGFloat, diamond: Bool,
                       color: NSColor, dark: Bool, radius r: CGFloat = 5) {
        cg.setLineWidth(1.3)
        cg.setStrokeColor(Ink.surface(dark).cgColor)
        cg.setFillColor(color.cgColor)
        cg.move(to: CGPoint(x: p.x, y: p.y - r * sign))
        cg.addLine(to: CGPoint(x: p.x + r, y: diamond ? p.y : p.y + r * sign))
        if diamond { cg.addLine(to: CGPoint(x: p.x, y: p.y + r * sign)) }
        cg.addLine(to: CGPoint(x: p.x - r, y: diamond ? p.y : p.y + r * sign))
        cg.closePath()
        cg.drawPath(using: .fillStroke)
    }

    @discardableResult
    mutating func label(_ text: String, pin: CGPoint, center: CGPoint, ink: NSColor, cg: CGContext,
                        trailing: CGFloat = 0, allowMargins: Bool = false) -> CGRect? {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
        let w = min(area.width - 6, ceil((text as NSString).size(withAttributes: attrs).width) + 14 + trailing)
        let x = min(area.maxX - w - 3, max(area.minX + 3, center.x - w / 2))
        var candidates = [0, -22, 22, -44, 44, -66, 66].map { offset in
            CGRect(x: x, y: min(area.maxY - 21, max(area.minY + 2, center.y - 10 + CGFloat(offset))), width: w, height: 19)
        }
        if allowMargins {
            let edges = [area.minY + 2, area.maxY - 21].sorted { abs($0 - center.y) < abs($1 - center.y) }
            for dx: CGFloat in [0, w / 2, -w / 2, w, -w] {
                let shifted = min(area.maxX - w - 3, max(area.minX + 3, x + dx))
                for y in edges { candidates.append(CGRect(x: shifted, y: y, width: w, height: 19)) }
            }
        }
        for rect in candidates {
            guard !used.contains(where: { $0.intersects(rect) }) else { continue }
            used.append(rect)
            cg.setStrokeColor(ink.withAlphaComponent(0.7).cgColor)
            cg.setLineWidth(1)
            cg.move(to: pin)
            cg.addLine(to: CGPoint(x: min(rect.maxX, max(rect.minX, pin.x)), y: rect.midY))
            cg.strokePath()
            let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
            Ink.surface(dark).withAlphaComponent(0.97).setFill()
            path.fill()
            path.stroke()
            var title = rect.insetBy(dx: 6, dy: 2)
            title.size.width = max(0, title.width - trailing)
            (text as NSString).draw(in: title, withAttributes: attrs)
            return rect
        }
        return nil
    }
}

extension AccountOverlay {
    func draw(in cg: CGContext, scale: DrawingScale, indices: ClosedRange<Int>, dark: Bool, pointer: CGPoint?,
              zone: TimeZone, trades: [AccountTradeMark], moving: ChartExit? = nil) -> [ChartExitHandle] {
        guard !holdings.isEmpty || !orders.isEmpty || !fills.isEmpty else { return [] }
        var handles: [ChartExitHandle] = []
        let area = scale.area
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.clip(to: area)
        cg.setLineDash(phase: 0, lengths: [])
        var badges = ChartBadges(area: area, dark: dark)
        var levelLines: [CGRect] = []
        // Keep the newest candles legible even with the position and both exits shown.
        func reserveCandle(_ i: Int) {
            let bar = scale.bars[i]
            let high = scale.point(DrawingAnchor(time: bar.time, price: bar.high))
            let low = scale.point(DrawingAnchor(time: bar.time, price: bar.low))
            badges.used.append(CGRect(x: high.x - scale.spacing / 2, y: high.y - 3,
                                      width: scale.spacing, height: low.y - high.y + 6))
        }
        for i in indices.suffix(8) { reserveCandle(i) }
        let candleCount = badges.used.count
        func ink(_ up: Bool) -> NSColor {
            Ink.color(up ? (dark ? 0x4fe0be : 0x00715f) : (dark ? 0xff8795 : 0xc42244))
        }
        func origin(_ contract: BrokerListing, _ paper: Bool?) -> String {
            if contract.practiceSource != nil { return "Iris" }
            return paper == true ? "IB Paper" : "IB"
        }
        func qty(_ q: Double) -> String { q.formatted(.number.precision(.fractionLength(0...6))) }
        func level(_ price: Double, _ title: String, _ color: NSColor, _ contract: BrokerListing,
                   order: Bool, exit: ChartExit? = nil, missing: [ChartExit] = []) {
            guard let first = indices.first(where: { contract.matches(scale.instrument, expiry: scale.bars[$0].mesExpiry) }) else { return }
            if let exit, exit == moving { return }
            let p = scale.point(DrawingAnchor(time: scale.bars[first].time, price: price))
            var left = max(area.minX, p.x - scale.spacing / 2)
            if editable != nil {
                for tag in badges.used.dropFirst(candleCount) where tag.minX <= 3 && p.y >= tag.minY && p.y <= tag.maxY {
                    left = max(left, tag.maxX)
                }
            }
            let outside = p.y < area.minY || p.y > area.maxY
            if !outside {
                levelLines.append(CGRect(x: left, y: p.y - 2, width: area.maxX - left, height: 4))
                cg.setStrokeColor(color.withAlphaComponent(0.85).cgColor)
                cg.setLineWidth(1.3)
                cg.setLineDash(phase: 0, lengths: order ? [5, 4] : [])
                cg.move(to: CGPoint(x: left, y: p.y))
                cg.addLine(to: CGPoint(x: area.maxX, y: p.y))
                cg.strokePath()
                cg.setLineDash(phase: 0, lengths: [])
            }
            let arrow = outside ? (p.y < area.minY ? "↑ " : "↓ ") : ""
            let pin = CGPoint(x: left, y: min(area.maxY, max(area.minY, p.y)))
            let caption = arrow + (exit == nil ? "" : "↕ ") + title
            let center = CGPoint(x: area.minX + 45, y: pin.y)
            let trailing = CGFloat(missing.count) * 40
            var rect = badges.label(caption, pin: pin, center: center, ink: color, cg: cg, trailing: trailing)
            if rect == nil, !missing.isEmpty {
                // At high zoom even the last eight bars can span the whole pane.
                var compact = ChartBadges(area: area, dark: dark)
                rect = compact.label(arrow + origin(contract, true), pin: pin, center: center, ink: color, cg: cg, trailing: trailing)
                if let rect { badges.used.append(rect) }
            }
            if let exit {
                let line = CGRect(x: left, y: p.y - 4, width: area.maxX - left, height: 8)
                handles.append(ChartExitHandle(exit: exit, badge: rect ?? .null, line: outside ? .null : line))
            }
            if let rect {
                for (i, kind) in missing.enumerated() {
                    let chip = CGRect(x: rect.maxX - CGFloat(missing.count - i) * 40, y: rect.minY + 1,
                                      width: 37, height: 17)
                    let tint = ink(kind == .target)
                    tint.withAlphaComponent(dark ? 0.18 : 0.11).setFill()
                    NSBezierPath(roundedRect: chip, xRadius: 4, yRadius: 4).fill()
                    (("+ " + kind.rawValue) as NSString).draw(at: CGPoint(x: chip.minX + 4, y: chip.minY + 1),
                        withAttributes: [.font: DrawingShape.font, .foregroundColor: tint])
                    handles.append(ChartExitHandle(exit: kind, badge: chip, line: .null))
                }
            }
        }
        func holding(_ p: Holding) {
            guard let average = p.average else { return }
            let side = p.quantity > 0 ? "Long" : "Short"
            let unit = p.stream?.unrealized == nil ? p.contract.currency : "P&L"
            let pnl = p.displayedUnrealized.map { "  ·  \($0 > 0 ? "+" : "")\(priceText($0 == 0 ? 0 : $0)) \(unit)" } ?? ""
            let compact = interactive(p.contract, p.paper) && area.width < 430
            let title = compact ? "\(p.quantity > 0 ? "▲" : "▼") \(priceText(average))" + pnl :
                "\(origin(p.contract, p.paper)) \(side) \(qty(abs(p.quantity))) @ \(priceText(average))" + pnl
            level(average, title, ink((p.displayedUnrealized ?? 0) >= 0), p.contract, order: false,
                  missing: interactive(p.contract, p.paper) ? editable?.missing ?? [] : [])
        }
        func orderLevel(_ order: BrokerOrder) {
            guard ["Submitted","PreSubmitted","PendingCancel"].contains(order.status) else { return }
            let source = origin(order.contract, order.paper)
            let color = Ink.color(dark ? 0xffc277 : 0xa45500)
            if order.type == "Local limit", let price = order.limit {
                level(price, "Iris \(order.side) \(qty(order.quantity ?? 0)) limit · " + priceText(price),
                      color, order.contract, order: true)
                return
            }
            let adjustable = interactive(order.contract, order.paper)
            let named = order.contract.practiceSource != nil || adjustable
            if let limit = order.limit {
                let title = named ? "\(source) TP · " : "\(source) \(order.side) limit · "
                level(limit, title + priceText(limit), named ? ink(true) : color, order.contract,
                      order: true, exit: adjustable ? .target : nil)
            }
            if let stop = order.stop {
                let title = named ? "\(source) SL · " : "\(source) \(order.side) stop · "
                level(stop, title + priceText(stop), named ? ink(false) : color, order.contract,
                      order: true, exit: adjustable ? .stop : nil)
            }
        }
        // Reserve room for the open position controls before laying out fill labels.
        func interactive(_ contract: BrokerListing, _ paper: Bool?) -> Bool {
            editable?.includes(contract, paper: paper) == true
        }
        for p in holdings where interactive(p.contract, p.paper) { holding(p) }
        for order in orders where interactive(order.contract, order.paper) { orderLevel(order) }
        for p in holdings where !interactive(p.contract, p.paper) { holding(p) }
        for order in orders where !interactive(order.contract, order.paper) { orderLevel(order) }
        // Keep individual markers when the chart session omits a leg.
        var linked = Set<BrokerFill>()
        for mark in trades where mark.trade.entry.contract.practiceSource == nil {
            linked.insert(mark.trade.entry)
            if let exit = mark.trade.exit { linked.insert(exit) }
        }
        let marks = fills.compactMap { fill -> (BrokerFill, Int)? in
            guard fill.contract.practiceSource == nil,
                  !linked.contains(fill),
                  let i = fill.index(in: scale.bars, instrument: scale.instrument, interval: scale.interval),
                  indices.contains(i) else { return nil }
            return (fill, i)
        }
        var reserved = false
        for (f, i) in marks {
            let p = scale.point(DrawingAnchor(time: scale.bars[i].time, price: f.price))
            guard area.contains(p) else { continue }
            let color = f.reportedResult.map { ink($0 > 0) } ?? Ink.color(dark ? 0x94bdff : 0x214ea7)
            let sign: CGFloat = f.buy ? 1 : -1
            ChartBadges.marker(cg, at: p, sign: sign, diamond: f.reportedResult != nil, color: color,
                               dark: dark, radius: f == focus ? 7 : 5)
            guard let pointer, abs(pointer.x - p.x) <= 9, abs(pointer.y - p.y) <= 9 else { continue }
            if !reserved {
                for i in indices.dropLast(candleCount) { reserveCandle(i) }
                badges.used += levelLines
                reserved = true
            }
            let center = CGPoint(x: p.x, y: p.y + sign * 42)
            var text = "\(origin(f.contract, f.paper)) \(f.action) \(qty(f.quantity))  ·  \(priceText(f.price))"
            if let result = f.reportedResult {
                text += "  ·  \(result > 0 ? "+" : "")\(priceText(result)) P&L"
            }
            let stamp = Date(timeIntervalSince1970: Double(f.time))
            text += "  ·  " + stamp.formatted(Date.FormatStyle(date: .omitted, time: .standard, timeZone: zone))
            badges.label(text, pin: p, center: center, ink: color, cg: cg, allowMargins: true)
        }
        for mark in trades { mark.draw(cg, dark: dark) }
        return handles
    }
}

extension IrisPaper {
    func addOverlay(to result: inout AccountOverlay, instrument: Instrument, source: PracticeSource) {
        guard let account = selected, account.source == source else { return }
        let now = Int(Date.now.timeIntervalSince1970)
        let expiry = instrument.isFuture ? MESRoll(at: now).expiry : nil
        func listing(_ month: Int?) -> BrokerListing {
            BrokerListing(contractID: 0, symbol: instrument.symbol, local: month.map(MESRoll.symbol) ?? instrument.symbol,
                          kind: instrument.isFuture ? "FUT" : "STK", currency: instrument.currency,
                          venue: instrument.market?.rawValue ?? instrument.venue, expiry: month.map(String.init) ?? "",
                          practiceSource: source)
        }
        if let position = account.positions[instrument.id], position.expiry == expiry {
            if runs[account.id]?.plan.symbol != instrument.id && failure == nil {
                result.editable = .iris(accountID: account.id, position: position)
            }
            let item = listing(position.expiry)
            let mark = price(position, source: source, now: now)
            result.holdings.append(Holding(contract: item, quantity: Double(position.size), average: position.average,
                price: mark?.price, value: nil, unrealized: mark.map { position.profit(at: $0.price) }, realized: nil))
            if position.stop != nil || position.target != nil {
                result.orders.append(BrokerOrder(contract: item, side: position.size > 0 ? "SELL" : "BUY", type: "Local",
                    status: "Submitted", tif: "", quantity: Double(abs(position.size)), filled: 0,
                    limit: position.target, stop: position.stop))
            }
        }
        if let order = account.limits?[instrument.id], order.expiry == expiry, order.rejection == nil {
            result.orders.append(BrokerOrder(contract: listing(expiry), side: order.size > 0 ? "Buy" : "Sell",
                type: "Local limit", status: "Submitted", tif: "", quantity: Double(abs(order.size)), filled: 0,
                limit: order.price, stop: nil))
        }
        var basis: BrokerFill?
        var quantity = 0
        let start = result.fills.count
        for f in account.fills where f.symbol == instrument.id {
            let fill = BrokerFill(contract: listing(f.expiry), time: f.time, reported: f.reason,
                side: f.size > 0 ? "BUY" : "SELL", exchange: "Iris", quantity: Double(abs(f.size)), price: f.price,
                fee: f.fee, feeCurrency: account.currency)
            result.fills.append(fill)
            // Older journals have no exit snapshot. Reconstruct only the known average and size.
            if let net = f.net, let entry = basis {
                result.accountTrades.append(AccountTrade(entry: entry, exit: fill, stop: f.closed?.stop,
                                                          target: f.closed?.target, pnl: net))
            } else if let entry = basis {
                let average = (entry.price * Double(quantity) + f.price * Double(f.size)) / Double(quantity + f.size)
                basis = BrokerFill(contract: entry.contract, time: entry.time, reported: "Average", side: entry.side,
                                   exchange: "Iris", quantity: Double(abs(quantity + f.size)), price: average,
                                   fee: nil, feeCurrency: account.currency)
            } else { basis = fill }
            quantity += f.size
            if quantity == 0 { basis = nil }
        }
        result.fills[start...].reverse()
        if let entry = basis, let p = account.positions[instrument.id], p.expiry == expiry {
            let mark = price(p, source: source, now: now)
            result.accountTrades.append(AccountTrade(entry: entry, exit: nil, stop: p.stop, target: p.target,
                pnl: mark.map { p.profit(at: $0.price) }))
        }
    }
}
