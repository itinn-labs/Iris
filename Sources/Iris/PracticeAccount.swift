import Foundation

enum PracticeSource: String, Codable, CaseIterable {
    case live = "Live prices", demo = "Demo prices"
}

struct PracticeQuote: Equatable {
    let source: PracticeSource
    let instrument: Instrument
    let expiry: Int?
    let price: Double
    let time: Int

    func valid(at now: Int) -> Bool {
        guard price.isFinite, price > 0, (0...90).contains(now - time) else { return false }
        if instrument.isFuture { return expiry == MESRoll(at: now).expiry }
        return expiry == nil
    }
}

struct PracticePosition: Codable, Equatable, Identifiable {
    let id: UUID
    let symbol: String
    let expiry: Int?
    var size: Int
    var average: Double
    var stop, target: Double?
    let test: UUID?
    let opened: Int
    // Absent for brackets attached at entry and journals saved before edit times were tracked.
    var exitsSetAt: Int?

    var title: String { expiry.map(MESRoll.symbol) ?? symbol }
    var multiplier: Double { expiry == nil ? 1 : 5 }
    func profit(at price: Double) -> Double { (price - average) * Double(size) * multiplier }

    func trigger(at price: Double) -> String? {
        if let stop, size > 0 ? price <= stop : price >= stop { return "Stop" }
        if let target, size > 0 ? price >= target : price <= target { return "Target" }
        return nil
    }
}

struct PracticeFill: Codable, Identifiable {
    var id = UUID()
    let time: Int
    let symbol: String
    let expiry: Int?
    let size: Int
    let price, fee: Double
    let reason: String
    let test: UUID?
    // A reducing fill realizes its share of both entry and exit costs.
    let net: Double?
    // Keep the basis and the last actual exit settings, even after a full close.
    var closed: PracticePosition?

    var title: String { expiry.map(MESRoll.symbol) ?? symbol }
}

struct PracticeLimit: Codable, Identifiable, Equatable {
    var id = UUID()
    let symbol: String
    let expiry: Int?
    let placed, size: Int
    let price: Double
    let stop, target: Double?
    let position: UUID?
    var rejection: String?

    func matches(_ last: Double) -> Bool { size > 0 ? last <= price : last >= price }
}

struct PracticeStats {
    var curve = [0.0]
    var wins = 0, exits = 0
    var gain = 0.0, loss = 0.0, fees = 0.0, drawdown = 0.0
    var net: Double { curve.last ?? 0 }

    init(_ fills: [PracticeFill]) {
        var peak = 0.0
        for fill in fills {
            fees += fill.fee
            guard let result = fill.net else { continue }
            exits += 1
            if result > 0 { gain += result; wins += 1 } else { loss -= result }
            curve.append(net + result)
            peak = max(peak, net)
            drawdown = max(drawdown, peak - net)
        }
    }
}

struct ForwardPlan: Codable, Identifiable {
    var id = UUID()
    let name: String
    let symbol: String
    let expiry: Int?
    let interval: Interval
    let hours: TradingHours
    let strategy: StrategyConfiguration
    let quantity: Int
    let started: Int
    var ended: Int?

    var title: String { "\(expiry.map(MESRoll.symbol) ?? symbol) · \(interval.rawValue) · \(name)" }
    var supported: Bool {
        guard let instrument = Instrument.find(symbol) else { return false }
        return HullSimulation.supports(instrument, interval) && (strategy.indicators.wave?.supports(interval) ?? true)
    }
}

struct PracticeAccount: Codable, Identifiable {
    var id = UUID()
    let name: String
    let source: PracticeSource
    let currency: String
    let startingBalance, shareFee, contractFee: Double
    var positions: [String: PracticePosition] = [:]
    var fills: [PracticeFill] = []
    var tests: [ForwardPlan] = []
    // Optional for version 1 journals created before limit support.
    var limits: [String: PracticeLimit]?

    var valid: Bool {
        guard !name.isEmpty, name.count <= 40, ["USD", "EUR", "CHF"].contains(currency),
              (0.01...1e12).contains(startingBalance), (0...1000).contains(shareFee), (0...1000).contains(contractFee),
              fills.allSatisfy({ Self.validSize($0.size) && $0.price > 0 && $0.fee >= 0 }) else { return false }
        for (key, order) in limits ?? [:] {
            guard key == order.symbol, let instrument = Instrument.find(key), instrument.currency == currency,
                  (order.expiry != nil) == instrument.isFuture, Self.validSize(order.size),
                  order.position == positions[key]?.id, instrument.validTick(order.price),
                  instrument.validExits(long: order.size > 0, mark: order.price, stop: order.stop, target: order.target)
            else { return false }
        }
        return positions.allSatisfy { key, position in
            guard key == position.symbol, let instrument = Instrument.find(key) else { return false }
            return instrument.currency == currency && instrument.isFuture == (position.expiry != nil)
                && Self.validSize(position.size) && position.average > 0
        }
    }

    private static func validSize(_ size: Int) -> Bool { (-1_000_000...1_000_000).contains(size) && size != 0 }

    var balance: Double {
        startingBalance + fills.reduce(0) { $0 + ($1.net ?? 0) }
            - positions.values.reduce(0) { $0 + Double(abs($1.size)) * fee($1.symbol) }
    }
    var available: Double {
        balance - positions.values.filter { $0.expiry == nil }.reduce(0) { $0 + Double(abs($1.size)) * $1.average }
    }
    func fee(_ symbol: String) -> Double { symbol == "MES" ? contractFee : shareFee }

    enum Failure: String, Error {
        case size = "Enter a whole quantity from 1 to 1,000,000."
        case quote = "Waiting for a fresh matching price."
        case currency = "Account and quote currencies must match."
        case funds = "Insufficient virtual balance for this size and fee."
        case reverse = "Close the existing position before reversing."
        case protected = "Close the protected position before adding more."
        case levels = "Use valid ticks. For a long, place SL below the current price and TP above. Reverse for a short."
        case changed = "The position or test changed. Review again."
        case running = "Stop the forward test before trading this symbol manually."
        case limit = "Enter a positive limit price on a valid tick."
        case pending = "Clear the existing limit in Positions before placing another order for this symbol."
    }

    // Only the local journal changes. A position has one cost basis per listing.
    mutating func fill(_ quote: PracticeQuote, size: Int, at time: Int, reason: String,
                       test: UUID? = nil, stop: Double? = nil, target: Double? = nil) throws {
        guard quote.source == source, quote.valid(at: time) else { throw Failure.quote }
        try record(quote, size: size, at: time, reason: reason, test: test, stop: stop, target: target)
    }

    // The continuous feed no longer prices the old contract. An explicit local
    // settlement is the only way to close it without inventing a roll price.
    mutating func settle(_ expected: PracticePosition, price: Double, at time: Int) throws {
        guard let expiry = expected.expiry, expiry < MESRoll(at: time).expiry, expected.symbol == "MES",
              positions["MES"] == expected, price.isFinite, price > 0, price < 1e9,
              (price * 4).rounded() == price * 4, let mes = Instrument.find("MES") else { throw Failure.changed }
        let quote = PracticeQuote(source: source, instrument: mes, expiry: expiry, price: price, time: time)
        try record(quote, size: -expected.size, at: time, reason: "Manual settlement", test: nil, stop: nil, target: nil)
    }

    private mutating func record(_ quote: PracticeQuote, size: Int, at time: Int, reason: String,
                                 test: UUID?, stop: Double?, target: Double?) throws {
        let instrument = quote.instrument
        let key = instrument.id
        guard currency == instrument.currency else { throw Failure.currency }
        guard Self.validSize(size) else { throw Failure.size }
        let charge = fee(key) * Double(abs(size))
        let previous = positions[key]
        guard previous == nil || previous?.expiry == quote.expiry else { throw Failure.quote }
        var result: Double?
        if var p = previous, (p.size > 0) != (size > 0) {
            guard abs(size) <= abs(p.size) else { throw Failure.reverse }
            guard stop == nil && target == nil else { throw Failure.levels }
            result = ((quote.price - p.average) * Double(-size) * p.multiplier - charge * 2).roundedCash
            p.size += size
            positions[key] = p.size == 0 ? nil : p
        } else {
            let reserve = instrument.isFuture ? 0 : Double(abs(size)) * quote.price
            guard available > 0, available + 1e-8 >= reserve + charge else { throw Failure.funds }
            guard instrument.validExits(long: size > 0, mark: quote.price, stop: stop, target: target) else { throw Failure.levels }
            if var p = previous {
                guard p.test == test, p.stop == nil, p.target == nil, stop == nil, target == nil else { throw Failure.protected }
                guard abs(p.size + size) <= 1_000_000 else { throw Failure.size }
                p.average = (p.average * Double(p.size) + quote.price * Double(size)) / Double(p.size + size)
                p.size += size
                positions[key] = p
            } else {
                positions[key] = PracticePosition(id: UUID(), symbol: key, expiry: quote.expiry, size: size, average: quote.price,
                    stop: stop, target: target, test: test, opened: time)
            }
        }
        // A reduction or protective exit must never leave a resting reversal.
        limits?[key] = nil
        fills.append(PracticeFill(time: time, symbol: key, expiry: quote.expiry, size: size, price: quote.price,
                                  fee: charge, reason: reason, test: previous?.test ?? test, net: result,
                                  closed: result == nil ? nil : previous))
    }
}

extension Instrument {
    func validTick(_ price: Double) -> Bool {
        let ticks = price / tick
        return price > 0 && price < 1e9 && abs(ticks - ticks.rounded()) < 1e-6
    }

    func validExits(long: Bool, mark: Double, stop: Double?, target: Double?) -> Bool {
        guard mark.isFinite, mark > 0 else { return false }
        for value in [stop, target].compactMap({ $0 }) {
            guard validTick(value) else { return false }
        }
        if let stop, long ? stop >= mark : stop <= mark { return false }
        if let target, long ? target <= mark : target >= mark { return false }
        return true
    }
}

private extension Double {
    var roundedCash: Double { (self * 1e8).rounded() / 1e8 }
}
