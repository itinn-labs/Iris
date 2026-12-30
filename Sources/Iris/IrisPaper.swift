import Foundation
import Observation

// Local simulation owns no IBKR session or order interface. It receives
// fresh prices, candle transitions and read-only history after a disconnect.
@MainActor @Observable
final class IrisPaper {
    private struct Journal: Codable {
        var version = 1
        var accounts: [PracticeAccount] = []
        var selection: UUID?
        var checkedThrough: [UUID: Int]?
    }

    static var file: URL {
        URL.applicationSupportDirectory.appending(path: Edition.directory + "/Iris Paper/accounts.json")
    }

    let url: URL?
    private var journal = Journal()
    private(set) var runs: [UUID: ForwardTest] = [:]
    private var marks: [PracticeSource: [String: PracticeQuote]] = [:]
    @ObservationIgnored private var recoveries: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var waiting: [UUID: [(PracticeQuote, Int, Double)]] = [:]
    private(set) var recoveryStatus: [UUID: PracticeRecovery.Status] = [:]
    private(set) var failure: String?
    var visible = false {
        didSet {
            if !visible { quickUnlocked = false }
            if visible != oldValue { subscriptionsChanged?() }
        }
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
            let changed = journal.selection != updated.selection
            if changed { quickUnlocked = false }
            journal = updated
            if changed { subscriptionsChanged?() }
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
        var changed = Set<UUID>()
        for p in accounts[i].positions.values where account.positions[p.symbol] != p {
            changed.insert(p.id)
            if let order = accounts[i].limits?[p.symbol] { changed.insert(order.id) }
        }
        for order in (accounts[i].limits ?? [:]).values where account.limits?[order.symbol] != order {
            changed.insert(order.id)
        }
        for id in changed { copy.checkedThrough?[id] = nil }
        copy.accounts[i] = account
        guard commit(copy) else { return false }
        for id in changed {
            recoveries.removeValue(forKey: id)?.cancel()
            recoveryStatus[id] = nil
            waiting[id] = nil
        }
        return true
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
        let rate = usdRate(quote.instrument, account: account, now: time)
        let reducing = expected.map { ($0.size > 0) != (size > 0) } ?? false
        if account.limits?[key] != nil && (limit != nil || !reducing) { throw PracticeAccount.Failure.pending }
        if let limit {
            guard quote.instrument.validTick(limit) else { throw PracticeAccount.Failure.limit }
            let order = PracticeLimit(symbol: key, expiry: quote.expiry, placed: time, size: size,
                                      price: limit, stop: stop, target: target, position: expected?.id,
                                      forex: quote.instrument.isForex ? true : nil)
            if order.matches(quote.execution(size)) {
                try account.fill(quote, size: size, at: time, reason: "Limit", stop: stop, target: target, usdRate: rate)
            } else {
                try account.setPending(order, quote: quote, usdRate: rate)
            }
        } else {
            try account.fill(quote, size: size, at: time, reason: "Manual", stop: stop, target: target, usdRate: rate)
        }
        guard save(account) else { throw CocoaError(.fileWriteUnknown) }
        remember(quote)
        subscriptionsChanged?()
    }

    func limitQuote(_ order: PracticeLimit, account id: UUID, at time: Int) throws(PracticeAccount.Failure) -> PracticeQuote {
        guard failure == nil, let account = selected, account.id == id, order.rejection == nil,
              account.limits?[order.symbol] == order, order.position == account.positions[order.symbol]?.id,
              runs[id]?.plan.symbol != order.symbol else { throw PracticeAccount.Failure.changed }
        guard let quote = marks[account.source]?[order.symbol], quote.expiry == order.expiry,
              quote.valid(at: time), time >= order.placed else { throw PracticeAccount.Failure.quote }
        if quote.instrument.isForex && order.forex != true { throw .legacy }
        guard usdRate(quote.instrument, account: account, now: time) != nil else { throw .conversion }
        return quote
    }

    func moveLimit(_ order: PracticeLimit, account id: UUID, price: Double, at time: Int) throws {
        var moved = order
        moved.price = price
        try replaceLimit(order, with: moved, account: id, at: time)
    }

    func updateLimitExits(_ order: PracticeLimit, account id: UUID, stop: Double?, target: Double?, at time: Int) throws {
        guard order.position == nil else { throw PracticeAccount.Failure.changed }
        var updated = order
        updated.stop = stop
        updated.target = target
        try replaceLimit(order, with: updated, account: id, at: time)
    }

    private func replaceLimit(_ original: PracticeLimit, with updated: PracticeLimit, account id: UUID, at time: Int) throws {
        let quote = try limitQuote(original, account: id, at: time)
        try updated.validateMove(to: updated.price, quote: quote)
        guard var account = selected, updated != original else { return }
        var replacement = updated
        // A delayed tick from before the edit must not fill an order with the new exits.
        replacement.placed = time
        try account.setPending(replacement, quote: quote, usdRate: usdRate(quote.instrument, account: account, now: time))
        guard save(account) else { throw CocoaError(.fileWriteUnknown) }
    }

    @discardableResult
    func cancel(_ order: PracticeLimit, account id: UUID) -> Bool {
        guard var account = selected, account.id == id, account.limits?[order.symbol] == order else { return false }
        account.limits?[order.symbol] = nil
        guard save(account) else { return false }
        subscriptionsChanged?()
        return true
    }

    func updateExits(account id: UUID, position: PracticePosition, quote: PracticeQuote,
                     stop: Double?, target: Double?, at time: Int) throws {
        guard var account = selected, account.id == id, account.positions[position.symbol] == position else {
            throw PracticeAccount.Failure.changed
        }
        guard runs[id]?.plan.symbol != position.symbol else { throw PracticeAccount.Failure.running }
        guard quote.source == account.source, quote.instrument.id == position.symbol, quote.expiry == position.expiry,
              quote.valid(at: time), quote.time >= (price(position, source: account.source, now: time)?.time ?? 0),
              position.trigger(at: quote.execution(-position.size)) == nil else { throw PracticeAccount.Failure.quote }
        if quote.instrument.isForex && position.forexReserve == nil { throw PracticeAccount.Failure.legacy }
        guard quote.instrument.validExits(long: position.size > 0, mark: quote.execution(-position.size), stop: stop, target: target) else {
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
        var copy = journal
        func checkpoint(_ id: UUID, _ symbol: String, _ expiry: Int?, since: Int) {
            guard let q = marks[.live]?[symbol], q.expiry == expiry,
                  q.time > (copy.checkedThrough?[id] ?? since) else { return }
            if copy.checkedThrough == nil { copy.checkedThrough = [:] }
            copy.checkedThrough?[id] = q.time
        }
        for account in accounts where account.source == .live {
            for p in account.positions.values where p.stop != nil || p.target != nil {
                if recoveryStatus[p.id] != nil { continue }
                if let order = account.limits?[p.symbol], recoveryStatus[order.id] != nil { continue }
                checkpoint(p.id, p.symbol, p.expiry, since: p.exitsSetAt ?? p.opened)
            }
            for order in (account.limits ?? [:]).values where order.rejection == nil && recoveryStatus[order.id] == nil {
                checkpoint(order.id, order.symbol, order.expiry, since: order.placed)
            }
        }
        if copy.checkedThrough != journal.checkedThrough { _ = commit(copy) }
        for task in recoveries.values { task.cancel() }
        recoveries.removeAll()
        waiting.removeAll()
        recoveryStatus.removeAll()
        marks = [:]
        for id in Array(runs.keys) {
            runs[id]?.lastBar = nil
            runs[id]?.status = "Waiting for a fresh feed"
        }
    }

    func recoverExits(account id: UUID, instrument: Instrument, until: Int,
                      fetch: @escaping PracticeRecovery.Fetch) {
        guard failure == nil, let account = accounts.first(where: { $0.id == id }),
              let check = PracticeRecovery(account: account, instrument: instrument, until: until, checked: journal.checkedThrough),
              recoveries[check.id] == nil else { return }
        recoveryStatus[check.id] = .checking
        recoveries[check.id] = Task { [weak self] in
            for delay in [0, 30, 120] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                let result = await check.scan(fetch)
                guard let self, !Task.isCancelled else { return }
                if self.finishRecovery(check, account: id, result: result, fetch: fetch) { break }
            }
            if !Task.isCancelled { self?.recoveries[check.id] = nil }
        }
    }

    private func finishRecovery(_ check: PracticeRecovery, account id: UUID,
                                result: PracticeRecovery.Result, fetch: @escaping PracticeRecovery.Fetch) -> Bool {
        let key = check.instrument.id
        let live = waiting.removeValue(forKey: check.id) ?? []
        recoveryStatus[check.id] = nil
        guard var account = accounts.first(where: { $0.id == id }), check.matches(account) else { return true }
        // Other symbols may have used funds while we waited. Revalidate on the
        // latest account and commit the entire sequence in one journal write.
        if !result.fills.isEmpty {
            do {
                for fill in result.fills {
                    try account.recover(fill, instrument: check.instrument)
                    if account.limits?[key]?.rejection != nil { break }
                }
                guard save(account) else { return true }
                if runs[id]?.plan.symbol == key, let exit = result.fills.last, exit.reason != "Limit" {
                    runs[id]?.lastForcedExit = exit.time
                    runs[id]?.status = "Recovered exit"
                }
                subscriptionsChanged?()
            } catch {
                recoveryStatus[check.id] = .incomplete
            }
        } else if result.incomplete {
            recoveryStatus[check.id] = .incomplete
        }
        for (quote, now, rate) in live {
            guard let current = accounts.first(where: { $0.id == id }),
                  current.positions[key] != nil || current.limits?[key] != nil else { break }
            if let last = result.fills.last, quote.time <= last.time { continue }
            apply(quote, now: now, account: current, rate: rate, bars: nil)
        }
        // A confirmed entry can outlive a missing page of exit history.
        if result.incomplete, !result.fills.isEmpty, recoveryStatus[check.id] == nil,
           accounts.first(where: { $0.id == id })?.positions[key] != nil {
            recoverExits(account: id, instrument: check.instrument, until: check.until, fetch: fetch)
        }
        return recoveryStatus[check.id] == nil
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

    // A recovering conversion pair can be the last missing input after reconnect.
    @discardableResult
    func updateForexBook(_ symbol: String, quote: PracticeQuote?) -> Bool {
        guard let quote else {
            marks[.live]?[symbol] = nil
            return false
        }
        guard quote.source == .live, quote.instrument.id == symbol, current(quote) else { return false }
        let recovered = marks[.live]?[symbol]?.valid(at: quote.time) != true
        remember(quote)
        return recovered
    }

    func usdRate(_ item: Instrument, account: PracticeAccount, now: Int) -> Double? {
        guard let pair = item.conversionPair(to: account.currency) else { return 1 }
        let midpoint: Double
        if account.source == .demo, let reference = Instrument.find(pair) {
            midpoint = reference.demoPrice
        } else {
            guard let quote = marks[.live]?[pair], quote.valid(at: now) else { return nil }
            midpoint = quote.price
        }
        return account.currency == "EUR" ? 1 / midpoint : midpoint
    }

    func price(_ position: PracticePosition, source: PracticeSource, now: Int) -> PracticeQuote? {
        guard let quote = marks[source]?[position.symbol], quote.expiry == position.expiry,
              !quote.instrument.isForex || position.forexReserve != nil,
              quote.valid(at: now) else { return nil }
        return quote
    }

    func observe(_ quote: PracticeQuote, now: Int, account id: UUID, bars: [Candle]? = nil) {
        guard failure == nil, quote.valid(at: now), let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        let account = accounts[index]
        let key = quote.instrument.id
        guard account.source == quote.source, quote.instrument.isForex || account.currency == quote.instrument.currency else { return }
        guard current(quote) else { return }
        let run = runs[id].flatMap { $0.plan.symbol == key && $0.plan.expiry == quote.expiry ? $0 : nil }
        let position = account.positions[key]
        let limit = account.limits?[key]
        guard run != nil || position != nil || limit != nil else { return }
        if quote.instrument.isForex, let position, position.forexReserve == nil { return }
        if let position {
            guard position.expiry == quote.expiry, quote.time >= (position.exitsSetAt ?? position.opened) else { return }
        }
        remember(quote)
        guard let rate = usdRate(quote.instrument, account: account, now: now) else { return }
        // A live limit and its later exit can both arrive during the history request.
        if let pending = [limit?.id, position?.id].compactMap({ $0 }).first(where: { recoveryStatus[$0] == .checking }) {
            if waiting[pending]?.last?.0 != quote {
                waiting[pending, default: []].append((quote, now, rate))
            }
            return
        }
        apply(quote, now: now, account: account, rate: rate, bars: bars)
    }

    private func apply(_ quote: PracticeQuote, now: Int, account: PracticeAccount, rate: Double, bars: [Candle]?) {
        var account = account
        let id = account.id, key = quote.instrument.id
        let position = account.positions[key], limit = account.limits?[key]
        var run = runs[id].flatMap { $0.plan.symbol == key && $0.plan.expiry == quote.expiry ? $0 : nil }
        let count = account.fills.count
        do {
            var decision = ForwardTest.Decision()
            if let position, let exit = position.trigger(at: quote.execution(-position.size)) ?? run?.timedExit(position, at: quote.time) {
                decision.exit = exit
                run?.lastForcedExit = quote.time
                if let bar = bars?.last { run?.lastBar = bar.time }
            } else if let limit, limit.rejection == nil, quote.time >= limit.placed, limit.expiry == quote.expiry,
                      !quote.instrument.isForex || limit.forex == true,
                      limit.position == position?.id, limit.matches(quote.execution(limit.size)) {
                // No fills from candle extremes or old snapshots. Recheck funds and exits on a gap.
                do {
                    try account.fill(quote, size: limit.size, at: now, reason: "Limit", stop: limit.stop, target: limit.target, usdRate: rate)
                } catch let error as PracticeAccount.Failure {
                    account.limits?[key]?.rejection = error.rawValue
                }
            } else if let bars, let signal = run?.observe(bars, quote: quote, now: now, position: position) {
                decision = signal
            }
            if let exit = decision.exit, let position {
                try account.fill(quote, size: -position.size, at: now, reason: exit, usdRate: rate)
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
