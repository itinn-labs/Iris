import AppKit

enum ChartExit: String { case target = "TP", stop = "SL" }

// One estimate for the ticket, the drag preview and the saved chart level.
struct ChartExitEstimate: Equatable {
    let instrument: Instrument
    let entry: Double
    let size: Int
    let currency: String
    let fees: Double
    let usdRate: Double?

    init(_ instrument: Instrument, entry: Double, size: Int, account: PracticeAccount, usdRate: Double?) {
        self.instrument = instrument
        self.entry = entry
        self.size = size
        currency = account.currency
        fees = Double(abs(size)) * 2 * account.fee(instrument.id)
        self.usdRate = usdRate
    }

    init(_ instrument: Instrument, broker: PaperChartPosition) {
        self.instrument = instrument
        entry = broker.average
        size = broker.quantity
        currency = instrument.currency
        fees = 0
        usdRate = nil
    }

    func money(at price: Double) -> String? {
        guard let rate = instrument.quoteRate(to: currency, price: price, usdRate: usdRate) else { return nil }
        let gross = (price - entry) * Double(size) * (instrument.contractDollarsPerPoint ?? 1)
        let amount = gross * rate - fees
        let value = priceText(abs(amount))
        let sign = value == "0.00" ? "" : (amount > 0 ? "+" : "-")
        return sign + value + " " + currency
    }

    func detail(at price: Double, includePips: Bool) -> String {
        let cash = money(at: price) ?? "Awaiting FX rate"
        guard includePips && instrument.isForex else { return cash }
        return instrument.pipText(entry: entry, exit: price, size: size) + " · " + cash
    }
}

enum ChartExitPosition: Equatable {
    case iris(accountID: UUID, position: PracticePosition)
    case pending(ChartLimit)
    case ibkr(PaperChartPosition)

    func includes(_ contract: BrokerListing, paper: Bool?) -> Bool {
        switch self {
        case .iris: return contract.practiceSource != nil
        case .pending: return false
        case .ibkr(let p): return paper == true && contract.contractID == p.contract.contractID
        }
    }

    var levels: (stop: Double?, target: Double?) {
        switch self {
        case .iris(_, let p): return (p.stop, p.target)
        case .pending(let pending): return (pending.order.stop, pending.order.target)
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

struct ChartLimit: Equatable {
    let accountID: UUID
    let order: PracticeLimit
    let contract: BrokerListing

    var title: String { "\(order.size > 0 ? "Buy" : "Sell") \(abs(order.size)) limit" }

    @MainActor func setExit(_ exit: ChartExit, price: Double?, in paper: IrisPaper, at time: Int) throws {
        try paper.updateLimitExits(order, account: accountID, stop: exit == .stop ? price : order.stop,
                                   target: exit == .target ? price : order.target, at: time)
    }
}

enum ChartOrderLevel: Equatable {
    case exit(ChartExitPosition, ChartExit)
    case limit(ChartLimit)

    var title: String {
        switch self {
        case .exit(.pending, let exit): return "Pending " + exit.rawValue
        case .exit(_, let exit): return exit.rawValue
        case .limit(let pending): return pending.title
        }
    }
}

struct ChartOrderHandle {
    let level: ChartOrderLevel
    let badge, line: CGRect

    static let cancelWidth: CGFloat = 23
    var cancelRect: CGRect {
        guard case .limit = level, !badge.isNull else { return .null }
        return badge.divided(atDistance: Self.cancelWidth, from: .maxXEdge).slice
    }
}

// The original level remains active while dragging. Check its snapshot again on release.
struct ChartOrderDrag {
    let handle: ChartOrderHandle
    let scale: DrawingScale
    let start: CGPoint
    var point: CGPoint

    var cancelling: Bool { handle.cancelRect.contains(start) }

    var price: Double? {
        guard !cancelling, abs(point.y - start.y) >= 3, scale.area.contains(point) else { return nil }
        let offset = handle.line.contains(start) ? handle.line.midY - start.y : 0
        let y = min(scale.area.maxY, max(scale.area.minY, point.y + offset))
        let raw = scale.top - scale.range * (y - scale.area.minY) / scale.area.height
        // Divide whole ticks so equality with a quoted price triggers the exit.
        let ticksPerUnit = (1 / scale.instrument.tick).rounded()
        return (raw * ticksPerUnit).rounded() / ticksPerUnit
    }

    struct Preview {
        let price: Double
        let quote: PracticeQuote?
        let detail: String
    }

    @MainActor func preview(in paper: IrisPaper, at time: Int, broker: PaperChart? = nil) -> Preview? {
        guard let price else { return nil }
        if case .limit(let pending) = handle.level {
            let order = pending.order
            guard paper.visible, paper.showChart, order.symbol == scale.instrument.id else { return nil }
            do {
                let quote = try paper.limitQuote(order, account: pending.accountID, at: time)
                try order.validateMove(to: price, quote: quote)
                return Preview(price: price, quote: quote, detail: "From " + scale.instrument.formatPrice(order.price))
            } catch {
                let detail = switch error {
                case .marketable: scale.instrument.isForex ? (order.size > 0 ? "Keep below ask" : "Keep above bid") :
                    (order.size > 0 ? "Keep below last" : "Keep above last")
                case .changed: "Order changed"
                case .quote: "Need fresh price"
                default: error.rawValue
                }
                return Preview(price: price, quote: nil, detail: detail)
            }
        }
        guard case .exit(let subject, let exit) = handle.level else { return nil }
        let quote: PracticeQuote?
        let size: Int
        let estimate: ChartExitEstimate
        let suffix: String
        let entry: Double?
        switch subject {
        case .pending(let pending):
            let order = pending.order
            guard paper.visible, paper.showChart, order.position == nil, order.symbol == scale.instrument.id,
                  let account = paper.selected, account.id == pending.accountID, account.limits?[order.symbol] == order else {
                return Preview(price: price, quote: nil, detail: "Order changed")
            }
            quote = try? paper.limitQuote(order, account: pending.accountID, at: time)
            entry = order.price
            size = order.size
            estimate = ChartExitEstimate(scale.instrument, entry: order.price, size: size, account: account,
                                         usdRate: paper.usdRate(scale.instrument, account: account, now: time))
            suffix = "est. net"
        case .iris(let id, let p):
            guard paper.visible, paper.showChart, let account = paper.selected, account.id == id,
                  account.positions[p.symbol] == p, paper.runs[id]?.plan.symbol != p.symbol,
                  p.symbol == scale.instrument.id else {
                return Preview(price: price, quote: nil, detail: "Position changed")
            }
            quote = paper.price(p, source: account.source, now: time)
            entry = nil
            size = p.size
            estimate = ChartExitEstimate(scale.instrument, entry: p.average, size: size, account: account,
                                         usdRate: paper.usdRate(scale.instrument, account: account, now: time))
            suffix = "net"
        case .ibkr(let p):
            guard let broker, !paper.visible, broker.session.draft == nil, scale.instrument.id == broker.store.instrument.id else {
                return Preview(price: price, quote: nil, detail: "Check IBKR Paper")
            }
            quote = broker.quote(for: p, at: Date(timeIntervalSince1970: Double(time)))
            entry = nil
            size = p.quantity
            estimate = ChartExitEstimate(scale.instrument, broker: p)
            suffix = "gross · Review"
        }
        let (stop, target) = subject.levels
        // An unfilled order's exits straddle its limit, even if the market is already past its target.
        guard let quote, scale.instrument.validExits(long: size > 0, mark: entry ?? quote.execution(-size), stop: stop, target: target) else {
            return Preview(price: price, quote: nil, detail: "Waiting for a fresh price")
        }
        let reference = entry ?? quote.execution(-size)
        let tp = exit == .target
        guard scale.instrument.validExits(long: size > 0, mark: reference,
                                          stop: tp ? stop : price, target: tp ? price : target) else {
            let side = tp == (size > 0) ? "above" : "below"
            return Preview(price: price, quote: nil, detail: "Place \(side) \(scale.instrument.formatPrice(reference))")
        }
        let detail = estimate.detail(at: price, includePips: true)
        return Preview(price: price, quote: quote, detail: scale.instrument.isForex ? detail : detail + " " + suffix)
    }

    @MainActor func finish(in paper: IrisPaper, at time: Int, broker: PaperChart? = nil) -> String? {
        guard let preview = preview(in: paper, at: time, broker: broker) else { return nil }
        guard let quote = preview.quote else { return preview.detail }
        do {
            switch handle.level {
            case .limit(let pending):
                try paper.moveLimit(pending.order, account: pending.accountID, price: preview.price, at: time)
            case .exit(.pending(let pending), let exit):
                try pending.setExit(exit, price: preview.price, in: paper, at: time)
            case .exit(.ibkr(let position), let exit):
                guard let broker else { return "Check IBKR Paper" }
                let change = PaperChartChange(position: position, store: broker.store, windowID: broker.windowID,
                                              exit: exit, price: preview.price)
                if change.previous != change.price {
                    broker.session.draft = PaperDraft(instrument: scale.instrument, protect: true, chart: change)
                }
            case .exit(.iris(let id, let p), let exit):
                let stop = exit == .stop ? preview.price : p.stop
                let target = exit == .target ? preview.price : p.target
                guard stop != p.stop || target != p.target else { return nil }
                try paper.updateExits(account: id, position: p, quote: quote,
                                      stop: stop, target: target, at: time)
            }
            return nil
        } catch let error as PracticeAccount.Failure { return error.rawValue }
        catch { return "Couldn’t save the change" }
    }
}
