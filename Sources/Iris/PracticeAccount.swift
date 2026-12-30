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
    var bid, ask: Double?
    var oldestSide: Int?

    func execution(_ size: Int) -> Double {
        guard instrument.isForex else { return price }
        return (size > 0 ? ask : bid) ?? .nan
    }

    func valid(at now: Int) -> Bool {
        guard price.isFinite, price > 0, (0...90).contains(now - time) else { return false }
        if instrument.isForex {
            guard let bid, let ask, bid > 0, bid <= price, price <= ask, ask.isFinite,
                  (0...90).contains(now - (oldestSide ?? time)) else { return false }
        }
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
    // Frozen account-currency cost. Nil also identifies pre-Forex demo stock entries.
    var forexReserve: Double?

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
    var forexRate: Double?

    var title: String { expiry.map(MESRoll.symbol) ?? symbol }
}

struct PracticeLimit: Codable, Identifiable, Equatable {
    var id = UUID()
    let symbol: String
    let expiry: Int?
    var placed: Int
    let size: Int
    var price: Double
    var stop, target: Double?
    let position: UUID?
    var rejection: String?
    var forex: Bool?

    func matches(_ last: Double, at limit: Double? = nil) -> Bool {
        let level = limit ?? price
        return size > 0 ? last <= level : last >= level
    }

    func validateMove(to price: Double, quote: PracticeQuote) throws(PracticeAccount.Failure) {
        guard quote.instrument.validTick(price) else { throw PracticeAccount.Failure.limit }
        guard !matches(quote.execution(size), at: price) else { throw PracticeAccount.Failure.marketable }
        guard quote.instrument.validExits(long: size > 0, mark: price, stop: stop, target: target) else {
            throw PracticeAccount.Failure.bracket
        }
    }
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
        func matchesCurrency(_ item: Instrument) -> Bool {
            item.currency == currency || item.isForex
        }
        for (key, order) in limits ?? [:] {
            guard key == order.symbol, let instrument = Instrument.find(key), matchesCurrency(instrument),
                  (order.expiry != nil) == instrument.isFuture, Self.validSize(order.size),
                  order.position == positions[key]?.id, instrument.validTick(order.price),
                  instrument.validExits(long: order.size > 0, mark: order.price, stop: order.stop, target: order.target)
            else { return false }
        }
        return positions.allSatisfy { key, position in
            guard key == position.symbol, let instrument = Instrument.find(key) else { return false }
            return matchesCurrency(instrument) && instrument.isFuture == (position.expiry != nil)
                && Self.validSize(position.size) && position.average > 0
                && (position.forexReserve.map { instrument.isForex && $0.isFinite && $0 > 0 } ?? true)
        }
    }

    private static func validSize(_ size: Int) -> Bool { (-1_000_000...1_000_000).contains(size) && size != 0 }

    var balance: Double {
        startingBalance + fills.reduce(0) { $0 + ($1.net ?? 0) }
            - positions.values.reduce(0) { $0 + Double(abs($1.size)) * entryFee($1) }
    }
    var available: Double {
        balance - positions.values.filter { $0.expiry == nil }.reduce(0) {
            $0 + ($1.forexReserve ?? Double(abs($1.size)) * $1.average)
        }
    }
    private func entryFee(_ position: PracticePosition) -> Double {
        if position.forexReserve != nil { return 0 }
        return position.expiry == nil ? shareFee : contractFee
    }
    func fee(_ symbol: String) -> Double {
        if Instrument.find(symbol)?.isForex == true { return 0 }
        return symbol == "MES" ? contractFee : shareFee
    }

    enum Failure: String, Error {
        case size = "Enter a whole quantity from 1 to 1,000,000."
        case quote = "Waiting for a fresh matching price."
        case currency = "Account and quote currencies must match."
        case conversion = "Waiting for a fresh currency conversion quote."
        case legacy = "This older demo stock entry cannot be traded as Forex."
        case funds = "Insufficient virtual balance for this size and fee."
        case reverse = "Close the existing position before reversing."
        case protected = "Close the protected position before adding more."
        case levels = "Use valid ticks. For a long, place SL below the current price and TP above. Reverse for a short."
        case changed = "The position or test changed. Review again."
        case running = "Stop the forward test before trading this symbol manually."
        case limit = "Enter a positive limit price on a valid tick."
        case marketable = "Keep buy limits below the buy price and sell limits above the sell price."
        case bracket = "Check TP and SL prices."
        case pending = "Clear the existing limit in Positions before placing another order for this symbol."
    }

    // Validate new and moved limits against the same funds, size and exit rules without recording a fill.
    mutating func setPending(_ order: PracticeLimit, quote: PracticeQuote, usdRate: Double? = nil) throws {
        var check = self
        let atLimit = PracticeQuote(source: quote.source, instrument: quote.instrument, expiry: quote.expiry,
                                    price: order.price, time: quote.time, bid: order.price, ask: order.price)
        try check.fill(atLimit, size: order.size, at: order.placed, reason: "Limit", stop: order.stop, target: order.target, usdRate: usdRate)
        if limits == nil { limits = [:] }
        limits?[order.symbol] = order
    }

    // Only the local journal changes. A position has one cost basis per listing.
    mutating func fill(_ quote: PracticeQuote, size: Int, at time: Int, reason: String,
                       test: UUID? = nil, stop: Double? = nil, target: Double? = nil, usdRate: Double? = nil) throws {
        guard quote.source == source, quote.valid(at: time) else { throw Failure.quote }
        try record(quote.instrument, expiry: quote.expiry, price: quote.execution(size), size: size, at: time,
                   reason: reason, test: test, stop: stop, target: target, mark: quote.execution(-size), usdRate: usdRate)
    }

    // The continuous feed no longer prices the old contract. An explicit local
    // settlement is the only way to close it without inventing a roll price.
    mutating func settle(_ expected: PracticePosition, price: Double, at time: Int) throws {
        guard let expiry = expected.expiry, expiry < MESRoll(at: time).expiry, expected.symbol == "MES",
              positions["MES"] == expected, price.isFinite, price > 0, price < 1e9,
              (price * 4).rounded() == price * 4, let mes = Instrument.find("MES") else { throw Failure.changed }
        try record(mes, expiry: expiry, price: price, size: -expected.size, at: time, reason: "Manual settlement")
    }

    mutating func recover(_ fill: PracticeRecovery.Fill, instrument: Instrument) throws {
        let key = instrument.id
        guard source == .live, fill.price.isFinite, fill.price > 0 else { throw Failure.changed }
        let reason = fill.reason + (fill.estimated ? " · 1m estimate" : " · replay")
        if fill.reason == "Limit" {
            guard let order = limits?[key], order.rejection == nil, order.position == positions[key]?.id,
                  order.placed < fill.time, order.matches(fill.price),
                  order.expiry == (instrument.isFuture ? MESRoll(at: fill.time).expiry : nil),
                  !instrument.isForex || order.forex == true else { throw Failure.changed }
            do {
                try record(instrument, expiry: order.expiry, price: fill.price, size: order.size, at: fill.time,
                           reason: reason, stop: order.stop, target: order.target, mark: fill.mark, usdRate: fill.usdRate)
            } catch let error as Failure where error == .funds || error == .levels {
                // A gap can invalidate the saved bracket, just as on a live fill.
                limits?[key]?.rejection = error.rawValue
                return
            }
        } else {
            guard let p = positions[key], p.trigger(at: fill.price) == fill.reason else { throw Failure.changed }
            try record(instrument, expiry: p.expiry, price: fill.price, size: -p.size, at: fill.time,
                       reason: reason, test: p.test, usdRate: fill.usdRate)
        }
        // Keep equal-time prints in exchange order, even across a restart.
        let item = fills.removeLast()
        fills.insert(item, at: fills.firstIndex(where: { $0.time > item.time }) ?? fills.endIndex)
    }

    private mutating func record(_ instrument: Instrument, expiry: Int?, price: Double, size: Int, at time: Int,
                                 reason: String, test: UUID? = nil, stop: Double? = nil, target: Double? = nil,
                                 mark: Double? = nil, usdRate: Double? = nil) throws {
        let key = instrument.id
        guard instrument.isForex || currency == instrument.currency else { throw Failure.currency }
        guard Self.validSize(size) else { throw Failure.size }
        guard let rate = instrument.quoteRate(to: currency, price: price, usdRate: usdRate) else { throw Failure.conversion }
        let charge = fee(key) * Double(abs(size))
        let previous = positions[key]
        if instrument.isForex, previous != nil, previous?.forexReserve == nil { throw Failure.legacy }
        guard previous == nil || previous?.expiry == expiry else { throw Failure.quote }
        var result: Double?
        if var p = previous, (p.size > 0) != (size > 0) {
            guard abs(size) <= abs(p.size) else { throw Failure.reverse }
            guard stop == nil && target == nil else { throw Failure.levels }
            result = ((price - p.average) * Double(-size) * p.multiplier * rate - charge * 2).roundedCash
            if let reserve = p.forexReserve { p.forexReserve = reserve * Double(p.size + size) / Double(p.size) }
            p.size += size
            positions[key] = p.size == 0 ? nil : p
        } else {
            let reserve = instrument.isFuture ? 0 : Double(abs(size)) * price * rate
            guard available > 0, available + 1e-8 >= reserve + charge else { throw Failure.funds }
            guard let mark, instrument.validExits(long: size > 0, mark: price, stop: stop, target: target),
                  instrument.validExits(long: size > 0, mark: mark, stop: stop, target: target)
            else { throw Failure.levels }
            if var p = previous {
                guard p.test == test, p.stop == nil, p.target == nil, stop == nil, target == nil else { throw Failure.protected }
                guard abs(p.size + size) <= 1_000_000 else { throw Failure.size }
                p.average = (p.average * Double(p.size) + price * Double(size)) / Double(p.size + size)
                if instrument.isForex { p.forexReserve = (p.forexReserve ?? 0) + reserve }
                p.size += size
                positions[key] = p
            } else {
                positions[key] = PracticePosition(id: UUID(), symbol: key, expiry: expiry, size: size, average: price,
                    stop: stop, target: target, test: test, opened: time, forexReserve: instrument.isForex ? reserve : nil)
            }
        }
        // A reduction or protective exit must never leave a resting reversal.
        limits?[key] = nil
        fills.append(PracticeFill(time: time, symbol: key, expiry: expiry, size: size, price: price,
                                  fee: charge, reason: reason, test: previous?.test ?? test, net: result,
                                  closed: result == nil ? nil : previous, forexRate: instrument.isForex ? rate : nil))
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
