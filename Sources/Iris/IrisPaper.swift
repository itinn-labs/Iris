import Foundation
import Observation

// Local simulation owns no IBKR session or order interface. Its only market
// inputs are fresh prices and chronologically observed candle transitions.
@MainActor @Observable
final class IrisPaper {
    private struct Journal: Codable {
        var version = 1
        var accounts: [PracticeAccount] = []
        var selection: UUID?
    }

    static var file: URL {
        URL.applicationSupportDirectory.appending(path: Edition.directory + "/Iris Paper/accounts.json")
    }

    let url: URL?
    private var journal = Journal()
    private(set) var runs: [UUID: ForwardTest] = [:]
    private var marks: [PracticeSource: [String: PracticeQuote]] = [:]
    private(set) var failure: String?
    var visible = false {
        didSet { if !visible { quickUnlocked = false } }
    }
    var quickUnlocked = false
    private let defaults: UserDefaults?
    var showChart: Bool {
        didSet { defaults?.set(showChart, forKey: "irisPaperOnChart") }
    }
    @ObservationIgnored var subscriptionsChanged: (() -> Void)?

    var accounts: [PracticeAccount] { journal.accounts }
    var selected: PracticeAccount? { accounts.first { $0.id == journal.selection } ?? accounts.first }

    init(url: URL?, defaults: UserDefaults? = nil) {
        self.defaults = defaults
        showChart = defaults?.object(forKey: "irisPaperOnChart") as? Bool ?? true
        self.url = url
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let saved = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: url))
            guard saved.version == 1, saved.accounts.allSatisfy(\.valid),
                  Set(saved.accounts.map(\.id)).count == saved.accounts.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            journal = saved
        } catch {
            failure = "Couldn’t read the Iris Paper journal. The file is untouched. Check Application Support and restart Iris."
        }
    }

    // Persist the account, positions and fills together before exposing a change.
    @discardableResult private func commit(_ updated: Journal) -> Bool {
        guard failure == nil else { return false }
        do {
            if let url {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(updated).write(to: url, options: .atomic)
            }
            if journal.selection != updated.selection { quickUnlocked = false }
            journal = updated
            return true
        } catch {
            failure = "Couldn’t save Iris Paper. Trading stopped. Check local storage before restarting."
            runs.removeAll()
            subscriptionsChanged?()
            return false
        }
    }

    func create(_ account: PracticeAccount) -> Bool {
        guard account.valid, !accounts.contains(where: {
            $0.id == account.id || $0.name.localizedCaseInsensitiveCompare(account.name) == .orderedSame
        }) else { return false }
        var copy = journal
        copy.accounts.append(account)
        copy.selection = account.id
        return commit(copy)
    }

    func select(_ id: UUID) {
        guard accounts.contains(where: { $0.id == id }) else { return }
        var copy = journal
        copy.selection = id
        commit(copy)
    }

    private func save(_ account: PracticeAccount) -> Bool {
        guard let i = accounts.firstIndex(where: { $0.id == account.id }) else { return false }
        var copy = journal
        copy.accounts[i] = account
        return commit(copy)
    }

    func manual(account id: UUID, quote: PracticeQuote, size: Int, expected: PracticePosition?,
                stop: Double? = nil, target: Double? = nil, limit: Double? = nil, at time: Int) throws {
        let key = quote.instrument.id
        guard var account = selected, account.id == id, account.source == quote.source,
              account.positions[key] == expected else { throw PracticeAccount.Failure.changed }
        guard runs[id]?.plan.symbol != key else { throw PracticeAccount.Failure.running }
        guard current(quote), quote.valid(at: time) else {
            throw PracticeAccount.Failure.quote
        }
        let reducing = expected.map { ($0.size > 0) != (size > 0) } ?? false
        if account.limits?[key] != nil && (limit != nil || !reducing) { throw PracticeAccount.Failure.pending }
        if let limit {
            guard quote.instrument.validTick(limit) else { throw PracticeAccount.Failure.limit }
            let order = PracticeLimit(symbol: key, expiry: quote.expiry, placed: time, size: size,
                                      price: limit, stop: stop, target: target, position: expected?.id)
            if order.matches(quote.price) {
                try account.fill(quote, size: size, at: time, reason: "Limit", stop: stop, target: target)
            } else {
                // Validate at the requested price without recording a hypothetical fill.
                var check = account
                let atLimit = PracticeQuote(source: quote.source, instrument: quote.instrument, expiry: quote.expiry,
                                            price: limit, time: quote.time)
                try check.fill(atLimit, size: size, at: time, reason: "Limit", stop: stop, target: target)
                if account.limits == nil { account.limits = [:] }
                account.limits?[key] = order
            }
        } else {
            try account.fill(quote, size: size, at: time, reason: "Manual", stop: stop, target: target)
        }
        guard save(account) else { throw CocoaError(.fileWriteUnknown) }
        remember(quote)
        subscriptionsChanged?()
    }

    func cancel(_ order: PracticeLimit, account id: UUID) {
        guard var account = selected, account.id == id, account.limits?[order.symbol]?.id == order.id else { return }
        account.limits?[order.symbol] = nil
        if save(account) { subscriptionsChanged?() }
    }

    func updateExits(account id: UUID, position: PracticePosition, quote: PracticeQuote,
                     stop: Double?, target: Double?, at time: Int) throws {
        guard var account = selected, account.id == id, account.positions[position.symbol] == position else {
            throw PracticeAccount.Failure.changed
        }
        guard runs[id]?.plan.symbol != position.symbol else { throw PracticeAccount.Failure.running }
        guard quote.source == account.source, quote.instrument.id == position.symbol, quote.expiry == position.expiry,
              quote.valid(at: time), quote.time >= (price(position, source: account.source, now: time)?.time ?? 0),
              position.trigger(at: quote.price) == nil else { throw PracticeAccount.Failure.quote }
        guard quote.instrument.validExits(long: position.size > 0, mark: quote.price, stop: stop, target: target) else {
            throw PracticeAccount.Failure.levels
        }
        account.positions[position.symbol]?.stop = stop
        account.positions[position.symbol]?.target = target
        account.positions[position.symbol]?.exitsSetAt = stop == nil && target == nil ? nil : time
        guard save(account) else { throw CocoaError(.fileWriteUnknown) }
        remember(quote)
    }

    func settle(account id: UUID, position: PracticePosition, price: Double, at time: Int) throws {
        guard var account = selected, account.id == id, runs[id]?.plan.symbol != position.symbol else {
            throw PracticeAccount.Failure.changed
        }
        try account.settle(position, price: price, at: time)
        guard save(account) else { throw CocoaError(.fileWriteUnknown) }
        subscriptionsChanged?()
    }

    func start(_ plan: ForwardPlan, account id: UUID, quote: PracticeQuote, at time: Int) -> Bool {
        guard var account = selected, id == account.id, account.currency == quote.instrument.currency,
              account.source == quote.source, quote.valid(at: time), current(quote), plan.symbol == quote.instrument.id,
              plan.expiry == quote.expiry, plan.started == time, plan.supported, (1...1_000_000).contains(plan.quantity),
              runs[id] == nil, account.positions[plan.symbol] == nil, account.limits?[plan.symbol] == nil,
              account.available > 0 else { return false }
        account.tests.append(plan)
        guard save(account) else { return false }
        runs[id] = ForwardTest(plan: plan)
        remember(quote)
        subscriptionsChanged?()
        return true
    }

    func stop(_ id: UUID, at time: Int = Int(Date.now.timeIntervalSince1970)) {
        guard let run = runs.removeValue(forKey: id), var account = accounts.first(where: { $0.id == id }),
              let i = account.tests.firstIndex(where: { $0.id == run.plan.id }) else { return }
        account.tests[i].ended = time
        _ = save(account)
        subscriptionsChanged?()
    }

    func suspendPrices() {
        marks = [:]
        for id in Array(runs.keys) {
            runs[id]?.lastBar = nil
            runs[id]?.status = "Waiting for a fresh feed"
        }
    }

    func baseline(_ id: UUID, candle: Int?) {
        guard runs[id] != nil else { return }
        runs[id]?.lastBar = candle
        runs[id]?.status = "Watching for the next close"
    }

    // Chart and background subscriptions for the same listing can arrive out of order.
    private func current(_ quote: PracticeQuote) -> Bool {
        guard let last = marks[quote.source]?[quote.instrument.id], last.expiry == quote.expiry else { return true }
        return quote.time >= last.time
    }

    private func remember(_ quote: PracticeQuote) {
        let key = quote.instrument.id
        if marks[quote.source]?[key] != quote { marks[quote.source, default: [:]][key] = quote }
    }

    func price(_ position: PracticePosition, source: PracticeSource, now: Int) -> PracticeQuote? {
        guard let quote = marks[source]?[position.symbol], quote.expiry == position.expiry,
              quote.valid(at: now) else { return nil }
        return quote
    }

    func observe(_ quote: PracticeQuote, now: Int, account id: UUID, bars: [Candle]? = nil) {
        guard failure == nil, quote.valid(at: now), let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        var account = accounts[index]
        let key = quote.instrument.id
        guard account.source == quote.source, account.currency == quote.instrument.currency else { return }
        guard current(quote) else { return }
        var run = runs[id].flatMap { $0.plan.symbol == key && $0.plan.expiry == quote.expiry ? $0 : nil }
        let position = account.positions[key]
        let limit = account.limits?[key]
        guard run != nil || position != nil || limit != nil else { return }
        if let position {
            guard position.expiry == quote.expiry, quote.time >= (position.exitsSetAt ?? position.opened) else { return }
        }
        remember(quote)
        let count = account.fills.count
        do {
            var decision = ForwardTest.Decision()
            if let position, let exit = position.trigger(at: quote.price) ?? run?.timedExit(position, at: quote.time) {
                decision.exit = exit
                run?.lastForcedExit = quote.time
                if let bar = bars?.last { run?.lastBar = bar.time }
            } else if let limit, limit.rejection == nil, quote.time >= limit.placed, limit.expiry == quote.expiry,
                      limit.position == position?.id, limit.matches(quote.price) {
                // No fills from candle extremes or old snapshots. Recheck funds and exits on a gap.
                do {
                    try account.fill(quote, size: limit.size, at: now, reason: "Limit", stop: limit.stop, target: limit.target)
                } catch let error as PracticeAccount.Failure {
                    account.limits?[key]?.rejection = error.rawValue
                }
            } else if let bars, let signal = run?.observe(bars, quote: quote, now: now, position: position) {
                decision = signal
            }
            if let exit = decision.exit, let position {
                try account.fill(quote, size: -position.size, at: now, reason: exit)
                run?.status = "\(exit) exit"
            }
            if let entry = decision.entry, let plan = run?.plan, account.positions[key] == nil {
                let size = entry.side == .long ? plan.quantity : -plan.quantity
                // Preserve sub-cent trade prices for P&L. Only the bracket needs whole ticks.
                let ticks = 1 / quote.instrument.tick
                func level(_ price: Double) -> Double { (price * ticks).rounded() / ticks }
                try account.fill(quote, size: size, at: now, reason: "Signal", test: plan.id,
                                 stop: level(entry.stop), target: entry.hasTarget ? level(entry.target) : nil)
                run?.status = "\(entry.side.rawValue) · \(priceText(quote.price))"
            }
        } catch let error as PracticeAccount.Failure { run?.status = error.rawValue }
        catch { run?.status = "Couldn’t simulate fill" }
        if let run, runs[id]?.lastBar != run.lastBar || runs[id]?.status != run.status { runs[id] = run }
        if account.fills.count != count || account.limits?[key] != limit, save(account) { subscriptionsChanged?() }
    }
}
