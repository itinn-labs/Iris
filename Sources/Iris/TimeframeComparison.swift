import Foundation
import Observation

struct StrategyTrial: Equatable, Identifiable {
    struct ID: Hashable {
        let interval: Interval
        let preset: String?
    }

    let interval: Interval
    var strategy: StrategyConfiguration
    var preset: String?
    var id: ID { ID(interval: interval, preset: preset) }
    var title: String { preset ?? interval.rawValue }

    func supported(on instrument: Instrument) -> Bool {
        HullSimulation.supports(instrument, interval) && (strategy.indicators.wave?.supports(interval) ?? true)
    }
}

struct TimeframeComparison {
    struct Row {
        let trial: StrategyTrial
        var interval: Interval { trial.interval }
        let stats: HullSimulation.Results
        let recent: Double?
        var count: Int { stats.equity.count - 1 }
    }

    let sessions: [Int]
    private let samples: [(StrategyTrial, [[HullSimulation.Trade]])]

    init(minutes: [Candle], instrument: Instrument, frames: [Interval], now: Date,
         indicators: StrategyIndicators = StrategyIndicators()) throws {
        let strategy = StrategyConfiguration(indicators: indicators)
        try self.init(history: [History(bars: minutes)], source: .minute, instrument: instrument,
                      trials: frames.map { StrategyTrial(interval: $0, strategy: strategy) }, now: now, latest: 20)
    }

    struct History {
        let bars: [Candle]
        var days: Set<Int>?
    }

    init(history: [History], source: Interval, instrument: Instrument, trials: [StrategyTrial],
         now: Date, latest: Int?, chartHours: TradingHours = .extended) throws {
        let eligible = trials.filter { $0.supported(on: instrument) }
        var records = Array(repeating: [Int: [HullSimulation.Trade]](), count: eligible.count)
        let hasWave = eligible.contains { $0.strategy.indicators.wave != nil }
        var calendars = [[WaveReplay.Day]]()
        // Each expiry starts with its own warm-up. Never carry indicators across a roll.
        for contract in history {
            let days = hasWave ? WaveReplay.calendar(contract.bars, instrument: instrument, source: source, now: now) : []
            calendars.append(days)
            var lastFrame: Interval?
            var bars: SessionBars?
            for (index, trial) in eligible.enumerated() {
                try Task.checkCancellation()
                if trial.strategy.indicators.wave != nil {
                    for day in days where day.complete && contract.days?.contains(day.open / 86400) != false {
                        records[index][day.open] = []
                    }
                    continue
                }
                if lastFrame != trial.interval {
                    var builder = BarBuilder(instrument, trial.interval, simulate: true, historySource: source)
                    bars = SessionBars(builder.history(contract.bars).candles, instrument: instrument, interval: trial.interval,
                                       hours: chartHours)
                    lastFrame = trial.interval
                }
                let replay = HullSimulation(bars!, instrument: instrument, interval: trial.interval, now: now,
                                            indicators: trial.strategy.indicators, exits: trial.strategy.exits)
                for (open, range) in replay.sessionTrades where contract.days?.contains(open / 86400) != false {
                    records[index][open] = Array(replay.trades[range])
                }
            }
        }
        var common = Set((records.first ?? [:]).keys)
        for record in records.dropFirst() { common.formIntersection(record.keys) }
        let dates = Array(common.sorted().suffix(latest ?? common.count))
        sessions = dates
        // Determine the common window before starting an overnight strategy. Positions
        // from the warm-up must never spill into a custom date range or a new expiry.
        if hasWave && !dates.isEmpty {
            for (contract, days) in zip(history, calendars) {
                let sample = dates.filter { contract.days?.contains($0 / 86400) != false }
                guard !sample.isEmpty else { continue }
                for (index, trial) in eligible.enumerated() {
                    guard let wave = trial.strategy.indicators.wave else { continue }
                    try Task.checkCancellation()
                    let hours = wave.settings.session.hours(on: chartHours)
                    var builder = BarBuilder(instrument, trial.interval, simulate: true, historySource: source,
                                             sessionAligned: hours == .regular, wave: true)
                    let chart = SessionBars(builder.history(contract.bars).candles, instrument: instrument, interval: trial.interval)
                    let replay = WaveReplay(chart: chart, raw: contract.bars, source: source, instrument: instrument,
                        frame: trial.interval, input: hours, strategy: wave, now: now, calendar: days, sample: sample)
                    for (open, range) in replay.sessions { records[index][open] = Array(replay.trades[range]) }
                }
            }
        }
        samples = zip(eligible, records).map { trial, days in (trial, dates.map { days[$0]! }) }
    }

    func ranked(cost: Double, quantity: Int = 1) -> [Row] {
        samples.map { trial, days in
            let recent = days.suffix(5).flatMap { $0 }
            return Row(trial: trial, stats: .init(days.flatMap { $0 }, cost: cost, quantity: quantity),
                       recent: recent.isEmpty ? nil : HullSimulation.Results(recent, cost: cost, quantity: quantity).net)
        }.sorted { a, b in
            if (a.count == 0) != (b.count == 0) { return b.count == 0 }
            if a.stats.net != b.stats.net { return a.stats.net > b.stats.net }
            if a.interval == b.interval { return a.trial.title < b.trial.title }
            return a.interval.minutes < b.interval.minutes
        }
    }
}

/// One explicit request per chart. Live ticks never restart a comparison.
@MainActor @Observable
final class ComparisonRun {
    enum Mode { case favorites, presets, combinations, recommended }
    private(set) var mode = Mode.favorites
    var period = ComparisonPeriod()
    private(set) var activePeriod = ComparisonPeriod()
    private(set) var source = Interval.minute
    var excludedPresets = Set<String>()
    private(set) var result: TimeframeComparison?
    private(set) var excludedWaveRuns = 0
    private(set) var trials: [StrategyTrial] = []
    var comparingPresets: Bool { mode != .favorites }
    var presetNames: [String] { Set(trials.compactMap(\.preset)).sorted() }
    private(set) var started = Date()
    private(set) var progress: String?
    private(set) var error: String?
    private(set) var contract = ""
    private(set) var pageID: Int?
    @ObservationIgnored private weak var broker: Broker?
    @ObservationIgnored private var task: Task<Void, Never>?
    private var parentID = 0
    private var instrument = Instrument.catalog[0]
    private var chartHours = TradingHours.extended
    private var extendedStock = false
    private var equity: EquityHistory?
    private var minutes: [Candle] = []
    private var archive: [String: [Candle]] = [:]
    private var quarters: [MESQuarter] = []
    private var pages = 0
    // Include enough earlier minutes for Hull's warm-up on slow intervals.
    private var recentWeeks = 7
    private var pageCount: Int {
        if let equity { return equity.pages(source: source) }
        return quarters.isEmpty ? recentWeeks : source == .minute ? 15 : 1
    }

    func changeInputs(_ inputs: StrategyConfiguration) {
        guard !comparingPresets else { return }
        if trials.first?.strategy.indicators.sessionChoice(for: instrument) != inputs.indicators.sessionChoice(for: instrument)
            || trials.first?.strategy.indicators.wave != inputs.indicators.wave {
            cancel()
            return
        }
        for index in trials.indices { trials[index].strategy = inputs }
        // A pending download is still usable. Discard only the old calculation.
        guard pageID == nil else { return }
        task?.cancel()
        progress = nil
        result = nil
    }

    func start(_ requested: [StrategyTrial], mode: Mode, store: MarketStore, broker: Broker?, refresh: Bool) {
        self.mode = mode
        let eligible = requested.filter { $0.supported(on: store.instrument) }
        excludedWaveRuns = requested.filter { HullSimulation.supports(store.instrument, $0.interval) }.count - eligible.count
        let stock = !store.instrument.isFuture
        let hours = store.chartHours
        let extended = stock && eligible.contains {
            $0.strategy.indicators.wave != nil || $0.strategy.indicators.sessionChoice(for: store.instrument).hours(on: hours) == .extended
        }
        let weeks = eligible.contains {
            $0.interval.minutes > 60 && $0.strategy.indicators.sessionChoice(for: store.instrument).hours(on: hours) == .regular
        } ? 14 : 7
        let feed = store.historicalFeed
        let plan = stock || feed != nil ? EquityHistory(period: period, trials: eligible) : nil
        let step = feed?.interval ?? period.source(for: eligible, equity: stock)
        // Check before reusing a previous comparison. The same file can support
        // a 5m / 15m study but cannot provide 1m trades in the next study.
        if feed?.provider == .csv, !30.isMultiple(of: step.minutes) ||
            !eligible.allSatisfy({ $0.interval.minutes.isMultiple(of: step.minutes) }) {
            cancel("Import finer CSV bars that divide both 30 minutes and every selected timeframe.")
            return
        }
        let sameSource = !refresh && instrument == store.instrument && contract == store.contract && source == step
            && extendedStock == extended && chartHours == hours && (stock || period.latest == nil || recentWeeks == weeks)
        let reuse = sameSource && period == activePeriod && equity?.weeks == plan?.weeks
        if reuse, trials == eligible, progress != nil || result != nil { return }
        trials = eligible
        guard trials.count >= 2 else {
            switch mode {
            case .favorites: cancel("Star at least two timeframes shorter than 6½ hours in the timeframe picker.")
            case .presets, .recommended: cancel("Select at least two presets on a timeframe shorter than 6½ hours.")
            case .combinations: cancel("Select enough presets and favorites under 6½ hours for at least two combinations.")
            }
            return
        }
        if period.latest == nil && period.quarters.isEmpty {
            activePeriod = period
            cancel("No research sessions on these dates. Choose a wider range.")
            return
        }
        if reuse, pageID != nil { return }
        let subset = plan?.days.map { $0.isSubset(of: equity?.days ?? []) } ?? false
        if !minutes.isEmpty, (reuse || (sameSource && subset && pageID == nil)) {
            task?.cancel()
            activePeriod = period
            equity = plan
            calculate(demo: false)
            return
        }
        // A custom date range can reuse full warm-up histories at the same resolution.
        let keepArchive = sameSource && !stock && period.latest == nil
        stopRequest()
        if !keepArchive { archive = [:] }
        activePeriod = period
        source = step
        instrument = store.instrument
        chartHours = hours
        extendedStock = extended
        recentWeeks = weeks
        equity = plan
        quarters = stock || feed != nil ? [] : period.quarters
        started = .now
        contract = store.contract
        pages = 0
        if let feed, let plan {
            fetchHistory(feed, plan: plan, refresh: refresh)
        } else if store.source == .demo {
            calculate(demo: true)
        } else if store.source == .connected, !contract.isEmpty, let broker {
            self.broker = broker
            parentID = store.requestID
            fetchPage()
        } else {
            error = "Wait for history from the selected chart source, or choose Demo."
        }
    }

    // Collect one immutable sample from the selected provider for all trials.
    private func fetchHistory(_ feed: HistoricalFeed, plan: EquityHistory, refresh: Bool) {
        progress = "Loading \(feed.provider.rawValue) history…"
        let start = (plan.before ?? Int(started.timeIntervalSince1970)) - plan.weeks * 7 * 86400
        task = Task { [weak self, source] in
            var before = plan.before
            var pages = [[Candle]]()
            do {
                repeat {
                    try Task.checkCancellation()
                    let page = try await feed.fetch(source, before, refresh)
                    try Task.checkCancellation()
                    guard let first = page.first else { break }
                    pages.append(page)
                    if feed.provider == .csv || first.time <= start { break }
                    before = first.time
                    self?.progress = "MarketData.app · \(pages.count) pages loaded…"
                } while true
                guard let self, !Task.isCancelled else { return }
                guard !pages.isEmpty else { cancel("No history available for this period."); return }
                minutes = pages.reversed().flatMap { $0 }
                calculate(demo: false)
            } catch {
                if !Task.isCancelled { self?.cancel(error.localizedDescription) }
            }
        }
    }

    private func stopRequest() {
        task?.cancel()
        task = nil
        if let pageID { broker?.cancel(id: pageID) }
        pageID = nil
        minutes = []
        progress = nil
        result = nil
        error = nil
    }

    func cancel(_ reason: String? = nil) {
        stopRequest()
        archive = [:]
        error = reason
    }

    private func fetchPage() {
        let quarter = quarters.first { archive[$0.expiry] == nil }
        if !quarters.isEmpty && quarter == nil { calculate(demo: false); return }
        let id = MarketStore.allocateID()
        pageID = id
        if let quarter {
            let done = quarters.filter { archive[$0.expiry] != nil }.count
            let week = pageCount > 1 ? " · Week \(pages + 1) of \(pageCount)" : ""
            progress = "MES \(quarter.expiry) · \(source.rawValue) · Contract \(done + 1) of \(quarters.count)\(week)"
        } else if equity != nil {
            progress = "\(instrument.symbol) · \(source.rawValue) · Batch \(pages + 1) of \(pageCount)"
        } else {
            progress = "Loading MES history · Week \(pages + 1) of \(pageCount)"
        }
        do {
            try broker?.subscribe(id: id, instrument: instrument, interval: source, days: nil,
                                  compareTo: parentID, before: minutes.first?.time ?? quarter?.before ?? equity?.before,
                                  expiry: quarter?.expiry, extended: extendedStock)
            task = Task { [weak self] in
                try? await Task.sleep(for: .seconds(180))
                guard !Task.isCancelled, self?.pageID == id else { return }
                self?.cancel("IBKR history timed out. Try again.")
            }
        } catch {
            cancel("Couldn’t request history. Check the IBKR connection.")
        }
    }

    func receive(_ event: BrokerEvent) {
        guard event.id == pageID else { return }
        let quarter = quarters.first { archive[$0.expiry] == nil }
        if event.kind == "historyError" || event.kind == "contractError" {
            let name = quarter.map { "MES \($0.expiry)" } ?? contract
            cancel("History unavailable for \(name) · \(event.detail ?? "IBKR")")
            return
        }
        guard event.kind == "snapshot" else { return }
        task?.cancel()
        pageID = nil
        guard let bars = event.bars, !bars.isEmpty else {
            cancel("IBKR returned no earlier history. Check the selected period.")
            return
        }
        let end = minutes.first?.time ?? Int.max
        let older = bars.prefix { $0.time < end }
        guard !older.isEmpty else {
            cancel("IBKR returned no earlier history. Try again.")
            return
        }
        minutes.insert(contentsOf: older, at: 0)
        pages += 1
        if pages < pageCount {
            fetchPage()
        } else if let quarter {
            archive[quarter.expiry] = minutes
            minutes = []
            pages = 0
            fetchPage()
        } else {
            calculate(demo: false)
        }
    }

    private func calculate(demo: Bool) {
        result = nil
        error = nil
        let unit = mode == .combinations ? "combinations" : comparingPresets ? "presets" : "timeframes"
        progress = "Replaying \(trials.count) \(unit)…"
        let work = Task.detached(priority: .userInitiated) { [trials, started, recentWeeks, source, quarters, archive, minutes,
                                                            activePeriod, instrument, equity, chartHours] in
            var generator = Demo(instrument, source)
            var recent = minutes
            var contracts = archive
            if demo, let equity {
                // Narrowing the study dates must not change the synthetic price sequence.
                let sample = equity.days == nil ? equity : EquityHistory(period: .init(choice: .study), trials: trials)
                let end = sample.before.map { Date(timeIntervalSince1970: Double($0)) } ?? started
                // Use the same synthetic prices for regular-only and mixed-session comparisons.
                recent = generator.history(at: end, close: instrument.demoPrice,
                                           minimumCount: sample.weeks * 5 * 1440 / source.minutes)
            } else if demo && quarters.isEmpty {
                recent = generator.history(at: started, close: instrument.demoPrice, minimumCount: recentWeeks * 5 * 1380)
            } else if demo && contracts.isEmpty {
                // Use the same synthetic prices when narrowing the research dates.
                for quarter in MESQuarter.study {
                    try Task.checkCancellation()
                    let end = Date(timeIntervalSince1970: Double(quarter.before))
                    contracts[quarter.expiry] = generator.history(at: end, close: instrument.demoPrice,
                                                                  minimumCount: 75 * 1380 / source.minutes)
                }
            }
            let history = quarters.isEmpty ? [TimeframeComparison.History(bars: recent, days: equity?.days)] : quarters.map {
                TimeframeComparison.History(bars: contracts[$0.expiry]!, days: $0.days)
            }
            let result = try TimeframeComparison(history: history, source: source, instrument: instrument,
                                                 trials: trials, now: started, latest: activePeriod.latest, chartHours: chartHours)
            return (result, recent, contracts)
        }
        task = Task { [weak self] in
            let value = await withTaskCancellationHandler {
                try? await work.value
            } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, let (value, recent, contracts) = value else { return }
            task = nil
            minutes = recent
            archive = contracts
            if value.sessions.isEmpty {
                error = "No complete sessions in common after indicator warm-up. Try a shorter length or timeframe."
            } else {
                result = value
            }
            progress = nil
        }
    }
}
