import Foundation

// Minute bars locate possible fills. Ordered prints decide which order was
// active at each price, including an entry and exit in the same second.
struct PracticeRecovery {
    let instrument: Instrument
    let until: Int
    let id: UUID
    private var positionAfter: Int
    private let limitAfter: Int
    private var account: PracticeAccount

    struct Fill {
        let reason: String
        let price, mark: Double
        let time: Int
        let estimated: Bool
        var usdRate: Double?
    }

    struct Result {
        var fills: [Fill] = []
        var incomplete = false
    }

    enum Failure: Error { case unavailable, ambiguous }
    // A day count requests minutes ending at stamp. Nil requests ticks starting there.
    typealias Fetch = @MainActor (_ symbol: String, _ side: String, _ stamp: Int, _ days: Int?) async throws -> [Candle]

    enum Status: String {
        case checking = "Checking history…"
        case incomplete = "History incomplete"
    }

    private var position: PracticePosition? { account.positions[instrument.id] }
    private var order: PracticeLimit? {
        guard let order = account.limits?[instrument.id], order.rejection == nil else { return nil }
        return order
    }
    private var protected: Bool { position?.stop != nil || position?.target != nil }
    private var side: String {
        guard instrument.isForex else { return "TRADES" }
        // A reducing limit is on the same side as the position's protection.
        return (order?.size ?? -(position?.size ?? 0)) > 0 ? "ASK" : "BID"
    }

    init?(account: PracticeAccount, instrument: Instrument, until: Int, checked: [UUID: Int]?) {
        guard account.source == .live else { return nil }
        let key = instrument.id
        let p = account.positions[key]
        let limit = account.limits?[key].flatMap { $0.rejection == nil ? $0 : nil }
        let expiry = instrument.isFuture ? MESRoll(at: until).expiry : nil
        let last = account.fills.last { $0.symbol == key }?.time ?? 0
        if let p, p.stop != nil || p.target != nil {
            guard p.expiry == expiry, !instrument.isForex || p.forexReserve != nil else { return nil }
            positionAfter = max(last, p.exitsSetAt ?? p.opened, checked?[p.id] ?? 0)
        } else { positionAfter = until }
        if let limit {
            guard limit.expiry == expiry, limit.position == p?.id, !instrument.isForex || limit.forex == true else { return nil }
            limitAfter = max(last, limit.placed, checked?[limit.id] ?? 0)
        } else { limitAfter = until }
        let after = min(positionAfter, limitAfter)
        guard let id = limit?.id ?? p?.id, after > 0, after < until - 1 else { return nil }
        self.id = id
        self.account = account
        self.instrument = instrument
        self.until = until
    }

    func matches(_ current: PracticeAccount) -> Bool {
        current.id == account.id && current.positions[instrument.id] == position &&
            current.limits?[instrument.id] == account.limits?[instrument.id]
    }

    private func trigger(_ price: Double, at time: Int) -> String? {
        if time > positionAfter, let reason = position?.trigger(at: price) { return reason }
        if time > limitAfter, let order, order.matches(price) { return "Limit" }
        return nil
    }

    @MainActor func scan(_ fetch: Fetch) async -> Result {
        var replay = self
        var result = Result()
        do {
            try await replay.walk(&result, fetch)
        } catch {
            // An established entry remains valid if a later page is unavailable.
            result.incomplete = true
        }
        return result
    }

    @MainActor private mutating func walk(_ result: inout Result, _ fetch: Fetch) async throws {
        var start = min(positionAfter, limitAfter) + 1
        while start < until {
            try Task.checkCancellation()
            // Include the session at the left edge, even across a trading date boundary.
            let end = min((start / 60) * 60 + 6 * 86400, until)
            let pageSide = side
            let bars = try await fetch(instrument.id, pageSide, end, (end - start - 1) / 86400 + 2)
            let window = bars.filter { $0.time + 60 > start && $0.time < end }
            guard !window.isEmpty else { throw Failure.unavailable }
            for bar in window.sorted(by: { $0.time < $1.time }) {
                guard bar.low > 0, bar.high.isFinite, bar.low <= bar.open, bar.open <= bar.high else {
                    throw Failure.unavailable
                }
                let first = max(start, bar.time), limit = min(bar.time + 60, end)
                let up = trigger(bar.high, at: limit - 1), down = trigger(bar.low, at: limit - 1)
                guard up != nil || down != nil else { continue }
                let fullMinute = first == bar.time && limit == bar.time + 60 &&
                    ![limitAfter, positionAfter].contains(where: { first <= $0 && $0 < limit })
                let count = result.fills.count
                do {
                    try await ticks(first..<limit, result: &result, fetch)
                } catch Failure.unavailable {
                    guard result.fills.count == count, fullMinute else { throw Failure.ambiguous }
                    try await estimate(bar, up: up, down: down, result: &result, fetch)
                }
                if order == nil && !protected { return }
                if result.fills.count == count && fullMinute { throw Failure.ambiguous }
                if pageSide != side {
                    // After a Forex entry the other side of the book prices exits.
                    start = limit
                    break
                }
            }
            if pageSide == side { start = end }
        }
    }

    @MainActor private mutating func ticks(_ range: Range<Int>, result: inout Result, _ fetch: Fetch) async throws {
        var cursor = range.lowerBound
        var observed = false
        while cursor < range.upperBound {
            try Task.checkCancellation()
            let prints: [Candle]
            do { prints = try await fetch(instrument.id, side, cursor, nil) }
            catch is CancellationError { throw CancellationError() }
            catch { throw Failure.unavailable }
            guard let last = prints.last, last.time >= cursor else { throw Failure.unavailable }
            for tick in prints where tick.time >= cursor && tick.time < range.upperBound {
                guard tick.low > 0, tick.low <= tick.open, tick.open <= tick.high, tick.high.isFinite else {
                    throw Failure.ambiguous
                }
                observed = true
                // The bridge preserves the paired bid and ask in each FX tick's range.
                let price = instrument.isForex ? (side == "ASK" ? tick.high : tick.low) : tick.open
                let mark = instrument.isForex ? (side == "ASK" ? tick.low : tick.high) : tick.open
                guard let reason = trigger(price, at: tick.time) else { continue }
                try await apply(Fill(reason: reason, price: price, mark: mark, time: tick.time, estimated: false),
                                result: &result, fetch)
                if order == nil && !protected { return }
            }
            if prints.count < 1000 { break }
            cursor = last.time + 1
        }
        guard observed else { throw Failure.unavailable }
    }

    @MainActor private mutating func estimate(_ bar: Candle, up: String?, down: String?,
                                             result: inout Result, _ fetch: Fetch) async throws {
        let opening = trigger(bar.open, at: bar.time)
        guard let reason = opening ?? up ?? down else { throw Failure.unavailable }
        if opening == nil && up != nil && down != nil { throw Failure.ambiguous }
        if opening == nil, protected, let order, order.matches(bar.low) || order.matches(bar.high) {
            // A reducing limit and a target may be crossed in the same direction.
            throw Failure.ambiguous
        }
        let level: Double?
        if reason == "Limit" {
            // Require a two-sided quote for FX and ordered ticks if the same
            // minute could also have traded through an attached level.
            guard !instrument.isForex, let order,
                  ![order.stop, order.target].compactMap({ $0 }).contains(where: { bar.low <= $0 && $0 <= bar.high }),
                  !protected else { throw Failure.ambiguous }
            level = order.price
        } else { level = reason == "Stop" ? position?.stop : position?.target }
        guard let price = opening == nil ? level : bar.open else { throw Failure.unavailable }
        try await apply(Fill(reason: reason, price: price, mark: price, time: bar.time, estimated: true),
                        result: &result, fetch)
    }

    @MainActor private mutating func apply(_ match: Fill, result: inout Result, _ fetch: Fetch) async throws {
        var fill = match
        if let pair = instrument.conversionPair(to: account.currency) {
            guard let rates = try? await fetch(pair, "MIDPOINT", fill.time - 90, nil) else { throw Failure.ambiguous }
            guard let fx = rates.last(where: { $0.time <= fill.time && $0.time >= fill.time - 90 }),
                  fx.open > 0, fx.open.isFinite else { throw Failure.ambiguous }
            fill.usdRate = account.currency == "EUR" ? 1 / fx.open : fx.open
        }
        let opening = position == nil
        try account.recover(fill, instrument: instrument)
        result.fills.append(fill)
        // A reduction keeps the original bracket's activation time.
        if opening { positionAfter = fill.time - 1 }
    }
}
