import Foundation

// Exclude streaming P&L from the identity. Price ticks should never invalidate
// a drag, but changing the position, either exit or the connection must.
struct PaperChartPosition: Equatable {
    let session: Int
    let contract: BrokerListing
    let quantity: Int
    let average: Double
    var stopID, targetID: Int?
    var stop, target: Double?
    var bracket = false
}

extension PaperSession {
    func chartPosition(for instrument: Instrument, at now: Date) -> PaperChartPosition? {
        guard !instrument.isForex, selected, armed, ready, portfolio.showPositions, portfolio.showOrders,
              let data = portfolio.snapshot, (0...45).contains(Int(now.timeIntervalSince1970) - data.workingAt) else { return nil }
        let expiry = instrument.isFuture ? MESRoll(at: Int(now.timeIntervalSince1970)).expiry : nil
        let matching = data.positions.filter { $0.contract.matches(instrument, expiry: expiry) }
        guard matching.count == 1, let h = matching.first, h.paper == true, h.contract.contractID > 0,
              let average = h.average, let size = Int(exactly: h.quantity),
              (1...1_000_000).contains(abs(h.quantity)) else { return nil }
        var result = PaperChartPosition(session: portfolio.requestID, contract: h.contract, quantity: size, average: average)
        for order in data.working ?? [] where order.contract.contractID == h.contract.contractID {
            if ["Filled", "Cancelled", "ApiCancelled", "Inactive"].contains(order.status) { continue }
            guard order.paper == true, let id = order.paperID, id > 0, order.tif == "DAY",
                  order.exitLink == "oca" || order.exitLink == "bracket",
                  order.status == "Submitted" || order.status == "PreSubmitted",
                  order.quantity == abs(h.quantity), (order.filled ?? 0) == 0,
                  order.side == (size > 0 ? "SELL" : "BUY") else { return nil }
            let bracket = order.exitLink == "bracket"
            if result.stopID != nil || result.targetID != nil, result.bracket != bracket { return nil }
            result.bracket = bracket
            if order.type == "LMT", let limit = order.limit, result.targetID == nil {
                result.targetID = id
                result.target = limit
            } else if order.type == "STP", let stop = order.stop, result.stopID == nil {
                result.stopID = id
                result.stop = stop
            } else { return nil }
        }
        if result.bracket && (result.stopID == nil || result.targetID == nil) { return nil }
        return result
    }
}

struct PaperChart {
    let session: PaperSession
    let store: MarketStore
    var windowID: ChartPane.ID?

    @MainActor func quote(for position: PaperChartPosition, at now: Date) -> PracticeQuote? {
        guard session.chartPosition(for: store.instrument, at: now) == position,
              !store.connectionStale(at: now), let quote = store.practiceQuote(at: now),
              quote.source == .live else { return nil }
        return quote
    }
}

struct PaperChartChange {
    let position: PaperChartPosition
    let store: MarketStore
    let windowID: ChartPane.ID?
    let exit: ChartExit
    let price: Double

    var previous: Double? { exit == .target ? position.target : position.stop }
    var orderID: Int? { exit == .target ? position.targetID : position.stopID }

    @MainActor func ticket(mark: Double) -> PaperTicket {
        var t = PaperTicket(store.instrument)
        t.type = "EXIT"
        t.closeID = position.contract.contractID
        t.side = position.quantity > 0 ? "SELL" : "BUY"
        t.quantity = abs(position.quantity)
        t.stopID = position.stopID
        t.targetID = position.targetID
        t.oldStop = position.stop
        t.oldTarget = position.target
        t.stop = exit == .stop ? price : position.stop ?? 0
        t.target = exit == .target ? price : position.target ?? 0
        t.price = mark
        return t
    }
}
