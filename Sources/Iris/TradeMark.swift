import Foundation

/// Fill coordinates stay on the original candles, even when the symbols need extra space.
struct TradeMark {
    let trade: HullSimulation.Trade
    let entry, exit: CGPoint
    var badge: CGRect = .null

    var entryAbove: Bool { entry.y < exit.y }
    var crowded: Bool { hypot(exit.x - entry.x, exit.y - entry.y) < 16 }
    var entryPin: CGPoint { pin(entry, above: entryAbove) }
    var exitPin: CGPoint { pin(exit, above: !entryAbove) }

    private func pin(_ point: CGPoint, above: Bool) -> CGPoint {
        CGPoint(x: point.x, y: point.y + (crowded ? (above ? -10 : 10) : 0))
    }

    func distance(to point: CGPoint) -> CGFloat {
        if badge.contains(point) { return 0 }
        let dx = exitPin.x - entryPin.x, dy = exitPin.y - entryPin.y
        let px = point.x - entryPin.x, py = point.y - entryPin.y
        let t = min(1, max(0, (px * dx + py * dy) / (dx * dx + dy * dy)))
        return hypot(px - t * dx, py - t * dy)
    }

    func labels(in area: CGRect, obscuresCandles: (CGRect) -> Bool = { _ in false }) -> (entry: CGRect, exit: CGRect) {
        let width: CGFloat = 172, height: CGFloat = 43
        func box(_ pin: CGPoint, left: Bool, above: Bool) -> CGRect {
            let before = pin.x - width - 16, after = pin.x + 16
            let top = above ? area.minY + 4 : area.maxY - height - 4
            var fallback: CGRect?
            // Prefer the outside of the trade. Switch sides before covering another candle.
            let origins = (left ? [before, after] : [after, before]) + [area.minX + 4, area.maxX - width - 4]
            for x in origins {
                let box = CGRect(x: x.rounded(), y: top, width: width, height: height)
                let clearance = box.insetBy(dx: -10, dy: -10)
                guard area.contains(box), !clearance.contains(entryPin), !clearance.contains(exitPin) else { continue }
                if fallback == nil { fallback = box }
                if abs(box.midX - pin.x) < width && !obscuresCandles(box) { return box }
            }
            return fallback ?? CGRect(x: area.midX - width / 2, y: top, width: width, height: height)
        }
        return (box(entryPin, left: true, above: entryAbove), box(exitPin, left: false, above: !entryAbove))
    }
}

extension HullSimulation.Trade {
    func exitTime(on bar: Candle, interval: Interval, format: (Int) -> String) -> String {
        if let fillTime { return "\(format(fillTime)) \(reason == .event ? "open" : "close")" }
        let end = bar.coveredUntil ?? (bar.time + interval.seconds)
        if reason == .close || reason == .end { return "\(format(end)) close" }
        let stopped = position.side == .long ? bar.open <= position.stop : bar.open >= position.stop
        let hitTarget = position.hasTarget && (position.side == .long ? bar.open >= position.target : bar.open <= position.target)
        if reason == .turn || reason == .wave || reason == .event || stopped || hitTarget {
            return "\(format(bar.time)) open"
        }
        return "\(format(bar.time))–\(format(end))"
    }
}
