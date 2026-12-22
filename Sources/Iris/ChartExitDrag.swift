import AppKit

enum ChartExit: String { case target = "TP", stop = "SL" }

enum ChartExitPosition: Equatable {
    case iris(accountID: UUID, position: PracticePosition)
    case ibkr(PaperChartPosition)

    func includes(_ contract: BrokerListing, paper: Bool?) -> Bool {
        switch self {
        case .iris: return contract.practiceSource != nil
        case .ibkr(let p): return paper == true && contract.contractID == p.contract.contractID
        }
    }

    var levels: (stop: Double?, target: Double?) {
        switch self {
        case .iris(_, let p): return (p.stop, p.target)
        case .ibkr(let p): return (p.stop, p.target)
        }
    }

    var missing: [ChartExit] {
        var result: [ChartExit] = []
        if levels.target == nil { result.append(.target) }
        if levels.stop == nil { result.append(.stop) }
        return result
    }
}

struct ChartExitHandle {
    let exit: ChartExit
    let badge, line: CGRect
}

// Capture the original position and price scale. Ticks can still close the
// position at its saved exit while the mouse is down.
struct ChartExitDrag {
    let subject: ChartExitPosition
    let handle: ChartExitHandle
    let scale: DrawingScale
    let start: CGPoint
    var point: CGPoint

    var price: Double? {
        guard abs(point.y - start.y) >= 3, scale.area.contains(point) else { return nil }
        let offset = handle.line.contains(start) ? handle.line.midY - start.y : 0
        let y = min(scale.area.maxY, max(scale.area.minY, point.y + offset))
        let raw = scale.top - scale.range * (y - scale.area.minY) / scale.area.height
        // Divide integer cents or quarter points so equality with a quoted price triggers the exit.
        let ticksPerUnit = 1 / scale.instrument.tick
        return (raw * ticksPerUnit).rounded() / ticksPerUnit
    }

    struct Preview {
        let price: Double
        let quote: PracticeQuote?
        let detail: String
    }

    @MainActor func preview(in paper: IrisPaper, at time: Int, broker: PaperChart? = nil) -> Preview? {
        guard let price else { return nil }
        let quote: PracticeQuote?
        let size: Int
        let amount: Double
        let suffix: String
        switch subject {
        case .iris(let id, let p):
            guard paper.visible, paper.showChart, let account = paper.selected, account.id == id,
                  account.positions[p.symbol] == p, paper.runs[id]?.plan.symbol != p.symbol,
                  p.symbol == scale.instrument.id else {
                return Preview(price: price, quote: nil, detail: "Position changed")
            }
            quote = paper.price(p, source: account.source, now: time)
            size = p.size
            amount = p.profit(at: price) - Double(abs(size)) * 2 * account.fee(p.symbol)
            suffix = "net"
        case .ibkr(let p):
            guard let broker, !paper.visible, broker.session.draft == nil, scale.instrument.id == broker.store.instrument.id else {
                return Preview(price: price, quote: nil, detail: "Check IBKR Paper")
            }
            quote = broker.quote(for: p, at: Date(timeIntervalSince1970: Double(time)))
            size = p.quantity
            amount = (price - p.average) * Double(size) * (scale.instrument.contractDollarsPerPoint ?? 1)
            suffix = "gross · Review"
        }
        let (stop, target) = subject.levels
        guard let quote, scale.instrument.validExits(long: size > 0, mark: quote.price, stop: stop, target: target) else {
            return Preview(price: price, quote: nil, detail: "Waiting for a fresh price")
        }
        let tp = handle.exit == .target
        guard scale.instrument.validExits(long: size > 0, mark: quote.price,
                                          stop: tp ? stop : price, target: tp ? price : target) else {
            let side = tp == (size > 0) ? "above" : "below"
            return Preview(price: price, quote: nil, detail: "Place \(side) \(priceText(quote.price))")
        }
        return Preview(price: price, quote: quote,
                       detail: "\(amount > 0 ? "+" : "")\(priceText(amount)) \(scale.instrument.currency) \(suffix)")
    }

    @MainActor func finish(in paper: IrisPaper, at time: Int, broker: PaperChart? = nil) -> String? {
        guard let preview = preview(in: paper, at: time, broker: broker) else { return nil }
        guard let quote = preview.quote else { return preview.detail }
        if case .ibkr(let position) = subject, let broker {
            let change = PaperChartChange(position: position, store: broker.store, windowID: broker.windowID,
                                          exit: handle.exit, price: preview.price)
            if change.previous != change.price {
                broker.session.draft = PaperDraft(instrument: scale.instrument, protect: true, chart: change)
            }
            return nil
        }
        guard case .iris(let id, let p) = subject else { return "Check IBKR Paper" }
        let stop = handle.exit == .stop ? preview.price : p.stop
        let target = handle.exit == .target ? preview.price : p.target
        guard stop != p.stop || target != p.target else { return nil }
        do {
            try paper.updateExits(account: id, position: p, quote: quote,
                                  stop: stop, target: target, at: time)
            return nil
        } catch let error as PracticeAccount.Failure { return error.rawValue }
        catch { return "Couldn’t save exits" }
    }
}
