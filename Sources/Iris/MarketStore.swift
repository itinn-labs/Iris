import Foundation
import Observation

@Observable @MainActor
final class MarketStore {
    enum Source { case demo, connecting, connected, offline, historical }

    private(set) var instrument: Instrument
    private(set) var interval: Interval
    private(set) var series = Series() {
        didSet { replay() }
    }
    private(set) var chartBars = SessionBars([], instrument: .catalog[0], interval: .five)
    var chartHours: TradingHours {
        didSet {
            guard oldValue != chartHours else { return }
            if comparison.trials.contains(where: { $0.strategy.indicators.sessionChoice(for: instrument) == .chart }) {
                comparison.cancel()
            }
            updateHours()
            if chartBars.displayed.isEmpty { loadOlder() }
            onSelection?(false)
        }
    }

    var strategyHours: TradingHours { strategyIndicators.sessionChoice(for: instrument).hours(on: chartHours) }

    private func plan(_ symbol: Instrument, _ frame: Interval) -> BarBuilder {
        let wave = simulateHull && strategy.indicators.wave != nil
        let aligned = chartHours == .regular || (wave ? strategyHours == .regular : presets.current.needsRegular)
        var plan = BarBuilder(symbol, frame, simulate: simulateHull, historySource: historicalFeed?.interval,
                              sessionAligned: aligned, wave: wave)
        // A 1,000-bar 4h page can exceed MarketData.app’s one-year intraday limit.
        if provider == .marketData && plan.source == .fourHours {
            plan = BarBuilder(symbol, frame, simulate: simulateHull, historySource: .hour, sessionAligned: aligned, wave: wave)
        }
        plan.waveTrend = presets.current.waveTrend
        return plan
    }

    private func updateHours() {
        let next = plan(instrument, interval)
        let changedWave = builder.waveSessions != next.waveSessions
        if (builder.splitSession != next.splitSession || builder.waveReplay != next.waveReplay || builder.days != next.days) && source != .offline {
            loadInstrument(instrument, active: true)
        } else if changedWave && next.waveTrend && source == .demo, let start = sourceBars.first {
            // Extend only the prefix. Keep the active demo timer and its most recent ticks.
            cancelHistory()
            var demo = Demo(instrument, builder.source)
            let history = demo.history(at: requested, close: instrument.demoPrice, minimumCount: next.waveHistory)
            let older = history.prefix { $0.time < start.time }
            builder.waveTrend = true
            let bars = Array(older) + sourceBars
            series = builder.history(bars)
        } else {
            builder.waveTrend = next.waveTrend
            if changedWave && (source == .connected || source == .historical) {
                wavePending = next.waveSessions != nil
                if historyReceived && wavePending {
                    _ = checkWaveHistory(sourceBars)
                    if wavePending && provider != .marketData { loadOlder() }
                }
            }
            replay()
        }
    }
    private(set) var simulation: HullSimulation?
    let comparison = ComparisonRun()
    var strategy: StrategyConfiguration {
        didSet {
            if strategy.sameInputs(as: oldValue) {
                simulation?.indicators = strategy.indicators
            } else {
                if simulateHull && (strategy.indicators.wave != nil || oldValue.indicators.wave != nil) {
                    updateHours()
                } else { replay() }
                comparison.changeInputs(strategy)
            }
            onSelection?(false)
        }
    }
    var strategyIndicators: StrategyIndicators {
        get { strategy.indicators }
        set { strategy.indicators = newValue }
    }
    var strategyPresets: [String: StrategyConfiguration] { presets.library.strategies }

    // Keep built-ins out of user defaults. Existing custom names always retain their original meaning.
    var strategyChoices: [(name: String, config: StrategyConfiguration)] {
        let saved = strategyPresets
        let builtIns = StrategyConfiguration.builtIns.map { preset in
            var name = preset.name
            while saved[name] != nil { name += " (Iris)" }
            return (name, preset.config)
        }
        return builtIns + saved.sorted { $0.key < $1.key }.map { key, config in
            var selected = config
            selected.exits = config.exits.aligned(to: instrument)
            return (key, selected)
        }
    }

    func saveStrategy(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, strategyPresets[trimmed] != nil || !strategyChoices.contains(where: { $0.name == trimmed }) else { return }
        presets.library.strategies[trimmed] = strategy
    }

    func removeStrategy(_ name: String) {
        presets.library.strategies[name] = nil
    }
    @ObservationIgnored private var builder = BarBuilder(.catalog[0], .five, simulate: false)
    var simulateHull: Bool {
        didSet {
            updateHours()
            onSelection?(false)
        }
    }
    @ObservationIgnored var providers: DataProviders?
    private(set) var connection = Source.demo
    private(set) var provider = DataProvider.automatic
    private(set) var historicalFeed: HistoricalFeed?
    var source: Source {
        switch provider {
        case .automatic: connection
        case .demo: .demo
        case .marketData, .csv: .historical
        }
    }
    var sourceName: String {
        if source == .historical { return provider.rawValue }
        return source == .demo ? "Demo" : "IBKR"
    }
    private(set) var contract = ""
    private(set) var smartFallback = false
    var listing: String {
        if source == .historical {
            return (instrument.supportsMarketData ? "US · USD" : instrument.listing) + " · \(sourceName)"
        }
        if instrument.isForex && source == .connected { return "IDEALPRO · Midpoint" }
        return instrument.listing + (smartFallback ? " · SMART" : "") + (continuousMES ? " · Continuous" : "")
    }
    var continuousMES: Bool { instrument.isFuture && series.candles.last?.mesExpiry != nil }
    @ObservationIgnored private var lead: MESRoll?
    @ObservationIgnored private var rollTask: Task<Void, Never>?
    private(set) var requestID = 0
    private var historyStatus = ""
    enum Paging: Equatable {
        case ready, loading, reloading, end, failed(String, reload: Bool)
        var busy: Bool { self == .loading || self == .reloading }
    }
    private(set) var paging = Paging.ready
    private(set) var wavePending = false
    var requiredWaveSessions: Int? { wavePending ? builder.waveSessions : nil }
    private(set) var showingCache = false
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var pageTask: Task<Void, Never>?
    @ObservationIgnored private var requestedBars = 0
    @ObservationIgnored var historySource: HistorySource? {
        didSet {
            previewTask?.cancel()
            if let key = historySource?.key, !practiceFeed, !preload, !signalOnly, !historyReceived, series.candles.isEmpty {
                preview(key)
            }
        }
    }
    var canLoadOlder: Bool { (source == .demo || historyReceived) && historySource != nil && !series.candles.isEmpty }
    @ObservationIgnored var historyCache = HistoryCache.shared
    private(set) var quoteError: String?
    private(set) var connectionError: String?
    private var candlePreviousClose: Double?
    private(set) var previousClose: Double? {
        get {
            if let midpoint { return midpoint.previousClose }
            return candlePreviousClose
        }
        set { candlePreviousClose = newValue }
    }
    private var latestMidpoint: MarketMidpoint?
    var midpoint: MarketMidpoint? {
        guard provider == .marketData, providers?.refresh.hybrid == true, let latestMidpoint,
              latestMidpoint.updated.timeIntervalSince1970 >= Double(builder.latest?.time ?? 0) else { return nil }
        return latestMidpoint
    }
    private(set) var candleChecked: Date?
    var priceChecked: Date?
    private(set) var refreshingCandles = false
    private(set) var candleRefreshError: String?
    var marketPage: String { instrument.marketSymbol + "/" + builder.source.rawValue }
    var canRefreshCandles: Bool {
        provider == .marketData && !refreshingCandles && historyStatus != "Waiting" && !paging.busy
    }

    func receiveMidpoint(_ value: MarketMidpoint?, now: Date = .now) {
        if let value, let previous = latestMidpoint, value.updated < previous.updated { return }
        latestMidpoint = value
        if value != nil { alertTick?(self, now) }
    }

    func resetMidpoint() {
        latestMidpoint = nil
        priceChecked = nil
    }
    private var lastPrice: Double?
    private(set) var bid: Double?
    private(set) var ask: Double?
    private var marketHours = MarketHours()
    private var retainedQuote: (price: Double, time: Date)?
    private var tradeTime: Date?
    private var tradeTimeAdvanced = false
    private var lastBarUpdate: Date?
    private var quoteReceived: Date?
    private var bidTime: Date?
    private var askTime: Date?
    private var bidAskChanged: Date?
    static let freshness: TimeInterval = 90
    private var feedType = 0
    private(set) var requested = Date()
    private var historyReceived = false
    private var recentHistoryDelayed = false
    private static var nextRequestID = 0
    static func allocateID() -> Int {
        nextRequestID += 1
        return nextRequestID
    }

    func compare(_ frames: [Interval], refresh: Bool = false) {
        let trials = frames.map { StrategyTrial(interval: $0, strategy: strategy) }
        comparison.start(trials, mode: .favorites, store: self, broker: broker, refresh: refresh)
    }

    func comparePresets(_ names: [String], favorites: [Interval]? = nil, refresh: Bool = false, recommended: Bool = false) {
        let choices = Dictionary(uniqueKeysWithValues: strategyChoices)
        let selected = Set(names).sorted()
        if recommended {
            let trials = selected.compactMap { name in
                choices[name].map { StrategyTrial(interval: $0.indicators.wave?.interval ?? .fifteen, strategy: $0, preset: name) }
            }
            comparison.start(trials, mode: .recommended, store: self, broker: broker, refresh: refresh)
            return
        }
        let frames = Set(favorites ?? [interval]).sorted { $0.minutes < $1.minutes }
        // Keep each interval together so all its presets share one candle build.
        let trials = frames.flatMap { frame in
            selected.compactMap { name in
                choices[name].map { StrategyTrial(interval: frame, strategy: $0, preset: name) }
            }
        }
        comparison.start(trials, mode: favorites == nil ? .presets : .combinations,
                         store: self, broker: broker, refresh: refresh)
    }

    func apply(_ trial: StrategyTrial) {
        if trial.preset != nil { strategy = trial.strategy }
        select(instrument, trial.interval)
    }
    private weak var broker: Broker?
    @ObservationIgnored var onSelection: ((_ symbolChanged: Bool) -> Void)?
    @ObservationIgnored var isOverview = false
    @ObservationIgnored private var pendingSubscription: Task<Void, Never>?
    private var demoTimer: Task<Void, Never>?
    private let defaults: UserDefaults
    let presets: ChartPresets

    init(defaults: UserDefaults = .standard, library: PresetLibrary? = nil, chart: ChartSetup? = nil) {
        self.defaults = defaults
        let presets = ChartPresets(defaults: defaults, library: library, indicators: chart?.indicators)
        self.presets = presets
        let names = defaults.dictionary(forKey: "symbolNames") as? [String: String] ?? [:]
        instrument = Instrument.find(chart?.symbol ?? defaults.string(forKey: "symbol") ?? "", names: names) ?? .catalog[0]
        interval = chart?.interval ?? Interval(rawValue: defaults.string(forKey: "interval") ?? "") ?? .five
        chartHours = chart?.chartHours ?? .extended
        let saved = StrategyConfiguration(indicators: chart?.strategyIndicators ?? StrategyIndicators(),
                                          exits: chart?.strategyExits ?? .standard)
        // Retire the idle default without replacing an active replay or a saved VWAP preset.
        let named = chart?.strategyIndicators != nil && presets.library.strategies.values.contains(saved)
        strategy = chart?.simulateHull != true && !named && saved == StrategyConfiguration() ? .adaptive : saved
        simulateHull = chart?.simulateHull ?? false
        presets.onHoursChange = { [weak self] in self?.updateHours() }
        presets.onStudiesChange = { [weak self] in self?.warmChartStudies() }
        if chart == nil { reload() }
    }

    @ObservationIgnored var practiceFeed = false
    @ObservationIgnored var preload = false
    @ObservationIgnored var scannerHistory = false
    var awaitingHistory: Bool { source == .connected && (paging.busy || (!historyReceived && historyStatus == "Waiting")) }
    @ObservationIgnored var signalOnly = false
    @ObservationIgnored var quotesOnly = false
    @ObservationIgnored var midpointOnly = false
    @ObservationIgnored var alertTick: ((MarketStore, Date) -> Void)?
    @ObservationIgnored var demoTick: ((MarketStore, Date) -> Void)?

    func practiceQuote(at now: Date) -> PracticeQuote? {
        let stamp = Int(now.timeIntervalSince1970)
        let expiry = instrument.isFuture ? MESRoll(at: stamp).expiry : nil
        let quote: PracticeQuote
        if instrument.isForex {
            if source == .demo, let price, let lastBarUpdate {
                let scale = (1 / instrument.tick).rounded()
                let mid = (price * scale).rounded()
                quote = PracticeQuote(source: .demo, instrument: instrument, expiry: nil, price: mid / scale,
                                      time: Int(lastBarUpdate.timeIntervalSince1970), bid: (mid - 5) / scale, ask: (mid + 5) / scale)
            } else {
                guard source == .connected, quotes(at: now) == "Live", let lastPrice, let bid, let ask,
                      let bidTime, let askTime, let quoteReceived else { return nil }
                quote = PracticeQuote(source: .live, instrument: instrument, expiry: nil, price: lastPrice,
                                      time: Int(quoteReceived.timeIntervalSince1970), bid: bid, ask: ask,
                                      oldestSide: Int(min(bidTime, askTime).timeIntervalSince1970))
            }
        } else if source == .demo, let price, let lastBarUpdate {
            quote = PracticeQuote(source: .demo, instrument: instrument, expiry: expiry, price: price,
                                  time: Int(lastBarUpdate.timeIntervalSince1970))
        } else {
            guard source == .connected, ["Live", "Streaming"].contains(quotes(at: now)),
                  let lastPrice, let tradeTime, !instrument.isFuture || lead?.expiry == expiry else { return nil }
            quote = PracticeQuote(source: .live, instrument: instrument, expiry: expiry, price: lastPrice,
                                  time: Int(tradeTime.timeIntervalSince1970))
        }
        return quote.valid(at: stamp) ? quote : nil
    }

    private func hasFreshHistory(at now: Date) -> Bool {
        source == .connected && historyReceived && !showingCache && feedType <= 1 &&
            !recentHistoryDelayed && historyStatus != "Snapshot" && !historyStatus.contains("Unavailable") &&
            !connectionStale(at: now) && now.timeIntervalSince(lastBarUpdate ?? requested) <= Self.freshness
    }

    var signalKey: SignalFeedKey { SignalFeedKey(instrument, builder: builder) }

    func signalReady(_ signal: SignalAlert, source expected: AlertQuote.Source, now: Date) -> Bool {
        guard expected != .midpoint, alertQuote(at: now)?.source == expected,
              let lastBarUpdate, (-5...Self.freshness).contains(now.timeIntervalSince(lastBarUpdate)),
              source == .demo || hasFreshHistory(at: now) else { return false }
        return !(signal.kind.wave || signal.kind.strategy && signal.strategy.indicators.wave != nil) || !wavePending
    }

    // Only the most recent completed candle can trigger. Never infer a close
    // from a quote, a partial component aggregate or an old historical page.
    func signalInput(_ signal: SignalAlert, after: Int, now: Date) -> SignalInput? {
        let bars = series.candles
        let clock = Int(now.timeIntervalSince1970)
        for i in bars.indices.reversed().prefix(2) {
            let bar = bars[i]
            let end = candleCloseTime(at: bar.time, hours: signal.hours)
            guard end <= clock else { continue }
            guard end > after, clock - end <= Int(Self.freshness), (bar.coveredUntil ?? end) >= end else { return nil }
            if i == bars.count - 1 {
                // At a scheduled break there might be no subsequent opening tick.
                guard clock >= end + (signal.kind == .custom ? 8 : 2), let lastBarUpdate, lastBarUpdate.timeIntervalSince1970 >= Double(end - 8) else { return nil }
            }
            let raw = signal.kind.strategy && signal.strategy.indicators.wave != nil ?
                Array(sourceBars.prefix { $0.time < end }) : []
            return SignalInput(item: instrument, bars: Array(bars[...i]), components: raw, source: builder.source, end: end)
        }
        return nil
    }

    var forwardBars: [Candle]? {
        guard source == .demo || (lastBarUpdate != nil && hasFreshHistory(at: .now)) else { return nil }
        return series.candles
    }

    private func replay() {
        if practiceFeed || preload || signalOnly { return }
        chartBars = SessionBars(series.candles, instrument: instrument, interval: interval, hours: chartHours)
        guard simulateHull, !showingCache, !wavePending, HullSimulation.supports(instrument, interval), !series.candles.isEmpty,
              builder.waveReplay || builder.splitSession || 30 % interval.minutes == 0 else {
            if simulation != nil { simulation = nil }
            return
        }
        simulation = HullSimulation(chartBars, instrument: instrument, interval: interval,
                                    indicators: strategy.indicators, exits: strategy.exits,
                                    components: builder.waveReplay ? builder.components.candles : [], source: builder.source)
    }

    var price: Double? { midpoint?.price ?? lastPrice ?? retainedQuote?.price ?? series.candles.last?.close }
    var chartPrice: Double? {
        let last = chartBars.displayed.last
        return last?.time == series.candles.last?.time ? price : last?.close
    }

    var waveClose: Int? {
        guard presets.current.waveTrend else { return nil }
        let hours = presets.current.wave.session.hours(on: chartHours)
        guard let last = chartBars.bars(hours).last else { return nil }
        return candleCloseTime(at: last.time, hours: hours)
    }

    func candleCloseTime(at time: Int, hours: TradingHours? = nil) -> Int {
        let end = builder.closeTime(for: time, hours: hours ?? chartHours, demo: source == .demo)
        guard instrument.isForex else { return end }
        if interval.isIntraday {
            return min(end, marketHours.sessions.first { $0.contains(time) }?.upperBound ?? end)
        }
        // Every calendar candle ends with the last trading session in the period.
        guard let last = marketHours.sessions.last, last.upperBound >= end else { return end }
        return marketHours.sessions.last { $0.upperBound > time && $0.upperBound <= end }?.upperBound ?? end
    }

    func candleSecondsLeft(at now: Date) -> Int? {
        guard let time = chartBars.displayed.last?.time, time == series.candles.last?.time,
              source == .demo || hasFreshHistory(at: now)
        else { return nil }
        let close = candleCloseTime(at: time)
        let stamp = Int(now.timeIntervalSince1970)
        // Daily futures bars carry the following trading date during the evening.
        guard stamp < close, stamp >= (interval.isIntraday ? time : time - instrument.tradingDayShift) else { return nil }
        if marketHours.isClosed(now, for: instrument) { return nil }
        return close - stamp
    }

    var timestamp: Date? {
        if source == .historical, let bar = builder.latest { return Date(timeIntervalSince1970: Double(bar.time)) }
        if lastPrice != nil { return tradeTime ?? quoteReceived }
        return retainedQuote?.time ?? lastBarUpdate ?? series.candles.last.map { Date(timeIntervalSince1970: Double($0.time)) }
    }

    func searchSymbols(_ pattern: String) async -> [SymbolMatch]? {
        guard source == .connected else { return nil }
        return try? await broker?.search(pattern)
    }

    func select(_ selection: Instrument, _ frame: Interval) {
        guard selection != instrument || frame != interval else { return }
        cancelHistory()
        let symbolChanged = selection != instrument
        interval = frame
        let next = plan(selection, frame)
        if !symbolChanged, source == .connected, historyReceived,
           (builder.usesHalfHourHistory && next.usesHalfHourHistory) ||
           (builder.waveReplay && next.waveReplay && builder.source == next.source && builder.days == next.days) {
            // Same contract and subscription. Rebuild only the displayed interval.
            let components = builder.components.candles
            builder = next
            series = builder.history(components)
            if wavePending { loadOlder() }
            if historyStatus.hasSuffix(" bars") { historyStatus = "\(series.candles.count) bars" }
        } else {
            loadInstrument(selection, active: true)
        }
        if let onSelection { onSelection(symbolChanged) }
        else {
            defaults.set(selection.id, forKey: "symbol")
            defaults.set(frame.rawValue, forKey: "interval")
        }
    }

    // Linked peers load their own interval without broadcasting another selection.
    func loadInstrument(_ selection: Instrument, active: Bool) {
        let sameSymbol = selection == instrument
        if !sameSymbol { smartFallback = false }
        if !sameSymbol || comparison.progress != nil { comparison.cancel() }
        instrument = selection
        if source == .connected { broker?.cancel(id: requestID) }
        reload(demoPrice: sameSymbol && source == .demo ? price : nil, active: active)
        let aligned = strategy.exits.aligned(to: selection)
        if aligned != strategy.exits { strategy.exits = aligned }
    }

    func useDemo() {
        stop()
        smartFallback = false
        connection = .demo
        reload()
    }

    func stop() {
        if provider == .marketData { requestID = Self.allocateID() }
        pendingSubscription?.cancel()
        cancelHistory()
        rollTask?.cancel()
        lead = nil
        historySource = nil
        demoTimer?.cancel()
        comparison.cancel()
        if source == .connected { broker?.cancel(id: requestID) }
        broker = nil
    }

    func attachBroker(_ session: Broker?) {
        broker = session
        connection = .connecting
    }

    func beginConnection(_ session: Broker? = nil) {
        let preserve = provider == .automatic && source != .demo
        stop()
        smartFallback = false
        attachBroker(session)
        reload(preserve: preserve)
    }

    private func disconnected(_ reason: String?) {
        stop()
        connection = .offline
        connectionError = reason ?? "No connection. Check the local socket port and signed-in session."
    }

    func refreshProvider(replaced: Bool = false, refresh: Bool = false) {
        let next = providers?.provider(for: instrument) ?? .automatic
        guard refresh || replaced || next != provider else { return }
        if source == .connected { broker?.cancel(id: requestID) }
        comparison.cancel()
        reload(preserve: refresh, refresh: refresh)
    }

    private func reload(preserve: Bool = false, demoPrice: Double? = nil, active: Bool = true, refresh: Bool = false) {
        cancelHistory()
        rollTask?.cancel()
        lead = nil
        historySource = nil
        pendingSubscription?.cancel()
        requestID = Self.allocateID()
        requested = Date()
        demoTimer?.cancel()
        let previousProvider = provider
        resetMidpoint()
        candleChecked = nil
        refreshingCandles = false
        candleRefreshError = nil
        provider = providers?.provider(for: instrument) ?? .automatic
        historicalFeed = providers?.history(for: instrument)
        let next = plan(instrument, interval)
        wavePending = source != .demo && !practiceFeed && next.waveSessions != nil
        showingCache = false
        if preserve, previousProvider == provider, builder.splitSession == next.splitSession, builder.days == next.days, let price, let timestamp {
            retainedQuote = (price, timestamp)
        } else {
            builder = next
            series = Series()
            lastBarUpdate = nil
            retainedQuote = nil
            previousClose = nil
            contract = ""
        }
        lastPrice = nil
        bid = nil
        ask = nil
        marketHours = MarketHours()
        tradeTime = nil
        tradeTimeAdvanced = false
        quoteReceived = nil
        bidAskChanged = nil
        historyReceived = false
        recentHistoryDelayed = false
        feedType = 0
        quoteError = nil
        if source != .offline { connectionError = nil }
        historyStatus = "Waiting"
        // A linked tile hidden by a smaller layout starts its feed when shown again.
        guard active else { return }
        if midpointOnly && provider == .marketData { return }
        if let historicalFeed {
            loadHistory(historicalFeed, refresh: refresh)
        } else if source == .demo {
            var demo = Demo(instrument, builder.source)
            let warmup = !instrument.isFuture && simulateHull ? 5 * 1440 / builder.source.minutes : 0
            let count = interval == .month ? 5200 : max(warmup, builder.waveHistory, builder.waveReplay ? 16 * 1440 / builder.source.minutes : 0, min(36000, 650 * interval.minutes / builder.source.minutes))
            let bars = demo.history(at: requested, close: demoPrice ?? instrument.demoPrice, minimumCount: count)
            series = builder.history(bars)
            historySource = Demo.olderSource(instrument, interval: interval, source: builder.source)
            warmChartStudies()
            previousClose = demo.reference
            lastBarUpdate = requested
            demoTimer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, !Task.isCancelled, let last = self.builder.latest else { return }
                    let now = Date()
                    if let bar = self.builder.put(demo.tick(at: now, last: last)) { self.series.put(bar) }
                    self.lastBarUpdate = now
                    self.demoTick?(self, now)
                    self.alertTick?(self, now)
                }
            }
        } else if let broker {
            if !quotesOnly {
                historySource = broker.historySource(parent: requestID, instrument: instrument, contract: instrument.symbol,
                                                     interval: builder.source, smart: smartFallback, cache: historyCache)
            }
            if source == .connected { subscribe() }
        }
    }

    private func loadHistory(_ feed: HistoricalFeed, refresh: Bool) {
        let frame = interval, plan = builder
        if feed.provider == .marketData { candleChecked = .now }
        pendingSubscription = Task { [weak self, requestID] in
            do {
                let step = try feed.resolution(for: frame, preferred: plan.source, split: plan.splitSession)
                try Task.checkCancellation()
                let bars = try await feed.fetch(step, nil, refresh)
                guard !Task.isCancelled, let self, self.requestID == requestID else { return }
                guard !bars.isEmpty else { throw HistoryError(message: "No candles available for this ticker.") }
                if feed.provider == .marketData {
                    self.historySource = HistorySource(key: nil) { first in
                        try await feed.fetch(step, first.time, false)
                    }
                }
                self.historyReceived = true
                self.retainedQuote = nil
                self.series = self.builder.history(self.checkWaveHistory(bars))
                self.historyStatus = "\(self.series.candles.count) bars"
                self.updateHistoricalClose()
                if feed.provider == .csv && self.wavePending { self.paging = .end }
            } catch {
                guard !Task.isCancelled, let self, self.requestID == requestID else { return }
                if error is CancellationError && feed.provider == .marketData {
                    self.candleChecked = nil
                    self.historyStatus = "Load interrupted. Refresh to try again."
                } else {
                    self.historyStatus = error.localizedDescription
                }
            }
        }
    }

    // Replace the overlapping tail without dropping scrolled history or restarting a study.
    func refreshCandles(at now: Date) async -> String? {
        guard canRefreshCandles, let feed = historicalFeed else { return nil }
        let selection = requestID
        let step = builder.source
        refreshingCandles = true
        defer { if selection == requestID { refreshingCandles = false } }
        do {
            let page = try await feed.fetch(step, nil, true)
            guard selection == requestID, !Task.isCancelled else { return nil }
            guard let first = page.first, let last = page.last else {
                throw HistoryError(message: "No new candles available for \(instrument.symbol).")
            }
            let old = sourceBars
            if let newest = old.last, last.time < newest.time {
                throw HistoryError(message: "Older snapshot received. Kept the newer chart.")
            }
            var bars = page
            if let newest = old.last, first.time <= newest.time {
                bars = Array(old.prefix { $0.time < first.time }) + page
            }
            historySource = HistorySource(key: nil) { first in try await feed.fetch(step, first.time, false) }
            historyReceived = true
            candleChecked = now
            retainedQuote = nil
            candleRefreshError = nil
            series = builder.history(checkWaveHistory(bars))
            historyStatus = "\(series.candles.count) bars"
            updateHistoricalClose()
            return nil
        } catch {
            guard selection == requestID else { return nil }
            let interrupted = error is CancellationError
            if !interrupted { candleChecked = now }
            let reason = interrupted ? "Candle refresh interrupted." : error.localizedDescription
            candleRefreshError = reason
            if !historyReceived { historyStatus = reason }
            return reason
        }
    }

    private func updateHistoricalClose() {
        let bars = sourceBars
        previousClose = nil
        if builder.source == .day {
            previousClose = bars.dropLast().last?.close
        } else if !instrument.isFuture, let latest = bars.last {
            // Avoid using after-hours trades or a partial session as yesterday’s close.
            let day = instrument.historyDay(latest.time)
            guard let prior = bars.last(where: { instrument.historyDay($0.time) < day }) else { return }
            if instrument.isForex { previousClose = prior.close; return }
            let end = instrument.market?.close ?? TradingPeriods.equityClose(Date(timeIntervalSince1970: Double(prior.time)))
            let offset = instrument.zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(prior.time)))
            let close = instrument.historyDay(prior.time) * 86400 + end * 60 - offset
            previousClose = bars.last { $0.time + builder.source.seconds == close }?.close
        }
    }

    private func preview(_ key: HistorySource.Key) {
        previewTask = Task { [weak self, requestID, historyCache] in
            guard let bars = await historyCache.read(key), !Task.isCancelled,
                  let self, self.requestID == requestID, !self.historyReceived,
                  self.series.candles.isEmpty else { return }
            self.showingCache = true
            self.series = self.builder.history(bars)
        }
    }

    private func subscribe() {
        guard let broker else { return }
        let incremental = wavePending && (builder.source == .minute || builder.source == .five)
        if isOverview || incremental {
            pendingSubscription = Task { [weak self, requestID, historyCache, instrument, isOverview, key = historySource?.key] in
                if isOverview {
                    do { try await broker.waitForOverviewSlot() } catch { return }
                }
                var days: Int?
                if incremental, let key {
                    // Bound the initial request. Fill longer gaps on the paging feed.
                    days = await historyCache.overlapDays(key, instrument: instrument,
                                                          until: Int(Date.now.timeIntervalSince1970), limit: 3)
                }
                guard let self, self.requestID == requestID, !Task.isCancelled else { return }
                self.requested = Date()
                self.startSubscription(broker, overlap: days)
            }
        } else {
            startSubscription(broker)
        }
    }

    private func startSubscription(_ broker: Broker, overlap: Int? = nil) {
        do {
            if instrument.isFuture {
                let quarter = MESRoll(at: Int(Date.now.timeIntervalSince1970))
                lead = quarter
                rollTask = Task { [weak self, requestID] in
                    let delay = Double(quarter.end) - Date.now.timeIntervalSince1970
                    try? await Task.sleep(for: .seconds(max(0, delay)))
                    guard !Task.isCancelled, let self, self.requestID == requestID else { return }
                    self.loadInstrument(self.instrument, active: true)
                }
            }
            let days = scannerHistory ? 120 : overlap ?? (builder.waveReplay && !practiceFeed ? nil : builder.days)
            try broker.subscribe(id: requestID, instrument: instrument, interval: builder.source, days: days,
                                 expiry: lead.map { String($0.expiry) }, smart: smartFallback, preload: preload, quotesOnly: quotesOnly)
        } catch {
            disconnected(nil)
        }
    }

    func receive(_ event: BrokerEvent, now: Date = Date()) {
        if provider != .automatic {
            if event.kind == "disconnect" { connection = .offline; broker = nil }
            if event.kind == "ready" && connection == .connecting { connection = .connected }
            return
        }
        if event.kind == "disconnect" { disconnected(event.detail); return }
        if event.kind == "ready" && source == .connecting {
            connection = .connected
            requested = now
            subscribe()
            return
        }
        guard source == .connected else { return }
        if event.id == comparison.pageID { comparison.receive(event); return }
        guard event.id == requestID else { return }
        defer {
            switch event.kind {
            case "type", "previous", "tradeTime", "last", "fxBid", "fxAsk": alertTick?(self, now)
            default: break
            }
        }
        switch event.kind {
        case "marketHours":
            if let detail = event.detail, let zone = event.zone.flatMap(TimeZone.init(identifier:)),
               let hours = MarketHours(detail, zone: zone) {
                marketHours = hours
            }
        case "fxBid", "fxAsk":
            guard instrument.isForex else { return }
            if event.detail == "delayed" && feedType != 3 && feedType != 4 {
                bid = nil
                ask = nil
                feedType = 3
            }
            let side = event.value.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            if event.kind == "fxBid" {
                bid = side
                bidTime = now
            } else {
                ask = side
                askTime = now
            }
            guard let bid, let ask, bid <= ask else {
                quoteReceived = nil
                lastPrice = nil
                return
            }
            retainedQuote = nil
            lastPrice = (bid + ask) / 2
            bidAskChanged = now
            quoteReceived = now
            quoteError = nil
        case "contract":
            let next = event.detail ?? ""
            if comparison.result != nil && comparison.contract != next { comparison.cancel() }
            if quotesOnly { contract = next; return }
            let differentListing = contract.isEmpty && !instrument.isFuture && !next.isEmpty && next != instrument.symbol
            if differentListing || (!contract.isEmpty && contract != next) {
                showingCache = false
                cancelHistory()
                historyReceived = false
                builder = plan(instrument, interval)
                series = Series()
                lastBarUpdate = nil
                retainedQuote = nil
                previousClose = nil
                historySource = broker?.historySource(parent: requestID, instrument: instrument, contract: next,
                                                      interval: builder.source, smart: smartFallback, cache: historyCache)
            }
            contract = next
        case "history", "snapshot":
            guard let raw = event.bars, !raw.isEmpty else { historyStatus = "Unavailable"; return }
            previewTask?.cancel()
            showingCache = false
            let bars = lead?.slice(raw) ?? raw
            cancelHistory()
            wavePending = !practiceFeed && builder.waveSessions != nil
            let initial = checkWaveHistory(bars)
            series = builder.history(initial)
            if let key = historySource?.key, let last = bars.last, bars.count > 1 {
                // Exclude the open candle even if the market appears closed.
                Task { [historyCache] in await historyCache.write(Array(bars.dropLast()), for: key, before: last.time) }
            }
            retainedQuote = nil
            historyReceived = true
            lastBarUpdate = nil
            historyStatus = event.kind == "snapshot" ? "Snapshot" : "\(series.candles.count) bars"
            // Replace the thin pre-roll tail of the live contract with the previous leads.
            if let lead, let first = raw.first, first.time < lead.start {
                loadOlder(through: first.time, minimumBars: interval == .month ? 24 : 0)
            } else if wavePending || (!practiceFeed && !preload && !signalOnly && (chartBars.displayed.isEmpty || interval == .week || interval == .month)) {
                loadOlder()
            }
            warmChartStudies()
        case "bar":
            guard historyReceived, var raw = event.bars?.last else { return }
            if let lead {
                guard (lead.start..<lead.end).contains(raw.time) else { return }
                raw.mesExpiry = lead.expiry
            }
            let wasEmpty = series.candles.isEmpty
            let previous = builder.latest?.time
            if let closed = builder.latest, closed.time < raw.time, let key = historySource?.key {
                let before = raw.time
                Task { [historyCache] in await historyCache.closed(closed, for: key, before: before) }
            }
            guard let bar = builder.put(raw) else { return }
            series.put(bar)
            lastBarUpdate = now
            // A new listing can reach the required count after paging has ended.
            if wavePending, let previous, previous != raw.time,
               instrument.historyDay(previous) != instrument.historyDay(raw.time) {
                _ = checkWaveHistory(sourceBars)
                if !wavePending { replay() }
            }
            if wasEmpty && (lead != nil || wavePending) { loadOlder() }
        case "type":
            let type = Int(event.value ?? 0)
            if feedType != type { bidAskChanged = nil }
            if feedType != 0 && feedType != type {
                bid = nil
                ask = nil
                lastPrice = nil
                quoteReceived = nil
                tradeTime = nil
                tradeTimeAdvanced = false
            }
            feedType = type
        case "bidAsk":
            if feedType == 1 { bidAskChanged = now }
        case "previous": previousClose = event.value
        case "tradeTime":
            guard !instrument.isForex else { return }
            if let time = event.value {
                let stamp = Date(timeIntervalSince1970: time)
                if let tradeTime, stamp > tradeTime { tradeTimeAdvanced = true }
                tradeTime = stamp
            }
        case "last", "delayed":
            guard !instrument.isForex else { return }
            if event.kind == "delayed" && feedType != 4 { feedType = 3 }
            retainedQuote = nil
            lastPrice = event.value
            quoteReceived = now
            quoteError = nil
        case "historyPermission" where instrument.market != nil && !smartFallback:
            // Same primary listing and currency, with consolidated quotes and history.
            // A new ID keeps late errors and ticks from the direct request off this chart.
            broker?.cancel(id: requestID)
            smartFallback = true
            reload(preserve: true)
        case "historyError", "historyPermission":
            if event.detail == "IBKR 2188" {
                recentHistoryDelayed = true
            } else {
                historyStatus = "Unavailable · \(event.detail ?? "")"
            }
        case "quoteError":
            bid = nil
            ask = nil
            bidAskChanged = nil
            quoteError = event.detail ?? "Unavailable"
        case "contractError":
            historyStatus = "Unavailable · \(event.detail ?? "")"
            quoteError = event.detail
        default: break
        }
    }

    // Keep source bars until after the merge. The page boundary can bisect
    // an hourly or custom candle and live revisions can arrive while waiting.
    private var sourceBars: [Candle] {
        builder.components.candles.isEmpty ? series.candles : builder.components.candles
    }

    // Count exchange sessions, including the current one. A weekly page can
    // overshoot the original window. Keep its extra bars in cache for scrolling.
    private func checkWaveHistory(_ bars: [Candle], trim: Bool = false) -> [Candle] {
        guard wavePending, let needed = builder.waveSessions else { return bars }
        // Avoid building chart shading and high/low levels on background feeds.
        // Supported exchanges change trading dates on whole UTC hours.
        var hour: Int?, day: Int?, count = 0
        for i in bars.indices.reversed() where bars[i].time / 3600 != hour {
            hour = bars[i].time / 3600
            let session = instrument.historyDay(bars[i].time)
            guard session != day else { continue }
            if count == needed { return trim ? Array(bars[(i + 1)...]) : bars }
            day = session
            count += 1
            if count == needed { wavePending = false }
        }
        return bars
    }

    @ObservationIgnored private var studyPages = 0
    @ObservationIgnored private var studyTarget = 0

    private func warmChartStudies() {
        guard !signalOnly, !practiceFeed, !preload else { return }
        let minutes = presets.current.studies.compactMap { study -> Int? in
            guard study.enabled, study.visibility == nil || study.visibility == interval else { return nil }
            return study.program?.warmupMinutes
        }.max() ?? 0
        warmStudy(minutes: minutes)
    }

    // Only the host can page the active feed. Limit a package hint to a small, cached prefix
    // and never turn it into requests against credit-metered providers.
    @discardableResult
    func warmStudy(minutes: Int) -> Bool {
        guard minutes > 0, interval.isIntraday, source == .demo || source == .connected,
              provider != .marketData, canLoadOlder, paging == .ready, !wavePending,
              studyPages < (source == .demo ? 10 : 3) else { return false }
        let target = min(6000, (minutes + interval.minutes - 1) / interval.minutes + 1)
        guard series.candles.count < target else { return false }
        studyTarget = target
        studyPages += 1
        loadOlder(minimumBars: target)
        return true
    }

    func cancelHistory() {
        studyPages = 0
        studyTarget = 0
        pageTask?.cancel()
        pageTask = nil
        requestedBars = 0
        paging = .ready
    }

    func loadOlder(reload: Bool = false, through: Int? = nil, minimumBars: Int = 0, warmWave: Bool = false) {
        guard canLoadOlder, !refreshingCandles else { return }
        // A daily quarter contains only about 63 candles. A single zoom gesture
        // can widen the viewport further while the first page is in flight.
        if paging == .loading {
            requestedBars = max(requestedBars, minimumBars)
            return
        }
        guard !paging.busy, reload || paging == .ready, let historySource,
              let first = sourceBars.first, let last = sourceBars.last else { return }
        requestedBars = minimumBars
        let selection = requestID
        paging = reload ? .reloading : .loading
        pageTask = Task { [weak self, historyCache] in
            do {
                let bars: [Candle]
                if reload {
                    bars = try await historySource.reload(from: first.time, before: last, cache: historyCache)
                } else {
                    bars = try await historySource.page(before: first, cache: historyCache)
                }
                guard !Task.isCancelled, let self, self.requestID == selection else { return }
                if bars.isEmpty && !reload {
                    self.paging = .end
                    return
                }
                let boundary = reload ? last.time : first.time
                let tail = self.sourceBars.drop { $0.time < boundary }
                let merged = self.checkWaveHistory(bars + tail, trim: !reload && self.requestedBars == 0 && through == nil)
                self.series = self.builder.history(merged)
                if self.source == .historical { self.updateHistoricalClose() }
                if self.historyStatus.hasSuffix(" bars") { self.historyStatus = "\(self.series.candles.count) bars" }
                self.paging = .ready
                if self.wavePending && (self.provider != .marketData || warmWave) {
                    self.loadOlder(through: through, minimumBars: self.requestedBars, warmWave: warmWave)
                    return
                }
                guard let oldest = bars.first, !reload else { return }
                let available = self.signalOnly ? self.series.candles.count : self.chartBars.displayed.count
                let needsQuarter = self.continuousMES && self.builder.source.minutes >= 30 && available < self.requestedBars
                if needsQuarter || oldest.time > (through ?? oldest.time) {
                    self.loadOlder(through: through, minimumBars: self.requestedBars)
                } else if self.studyTarget > self.series.candles.count {
                    self.warmStudy(minutes: (self.studyTarget - 1) * self.interval.minutes)
                } else {
                    self.warmChartStudies()
                }
            } catch {
                guard !Task.isCancelled, let self, self.requestID == selection else { return }
                self.paging = .failed(error.localizedDescription, reload: reload)
            }
        }
    }

    func history(at now: Date) -> String {
        if recentHistoryDelayed && historyReceived { return "\(historyStatus) · Recent history delayed" }
        return historyStatus
    }

    func connectionStale(at now: Date) -> Bool {
        guard source == .connected, let broker else { return false }
        return now.timeIntervalSince(broker.lastResponse) > Self.freshness
    }

    func quotes(at now: Date) -> String {
        if let quoteError { return "Unavailable · \(quoteError)" }
        if feedType == 4 { return "Delayed frozen" }
        if feedType == 3 { return "Delayed" }
        if feedType == 2 { return "Frozen" }
        if source == .connected && !connectionStale(at: now) && marketHours.isClosed(now, for: instrument) {
            return "Market closed"
        }
        guard let quoteReceived, lastPrice != nil else {
            return now.timeIntervalSince(requested) > 20 ? "Unavailable" : "Waiting"
        }
        if instrument.isForex {
            if connectionStale(at: now) || now.timeIntervalSince(quoteReceived) > Self.freshness { return "Stale" }
            return feedType == 1 ? "Live" : "Unverified"
        }
        guard let tradeTime else { return "Unverified" }
        let age = now.timeIntervalSince(tradeTime)
        if age < -5 || connectionStale(at: now) { return "Stale" }
        if age > Self.freshness {
            if feedType == 1, let bidAskChanged, now.timeIntervalSince(bidAskChanged) <= Self.freshness {
                return "Quiet"
            }
            return "Stale"
        }
        if now.timeIntervalSince(quoteReceived) > Self.freshness { return "Stale" }
        if feedType == 1 { return "Live" }
        // TWS can stream regular last trades without an explicit marketDataType callback.
        return tradeTimeAdvanced ? "Streaming" : "Unverified"
    }

    func activity(at now: Date) -> (trade: String?, price: String?, book: String?, bar: String?) {
        func age(_ date: Date) -> String {
            let seconds = max(0, Int(now.timeIntervalSince(date)))
            // Whole minutes hide which side of the 90-second freshness cutoff an update falls on.
            if seconds < 120 { return "\(seconds)s ago" }
            if seconds < 3600 { return "\(seconds / 60)m ago" }
            if seconds < 86400 { return "\(seconds / 3600)h ago" }
            return "\(seconds / 86400)d ago"
        }
        return (tradeTime.map(age), quoteReceived.map(age), bidAskChanged.map(age), historyReceived ? lastBarUpdate.map(age) : nil)
    }

    func freshnessNote(at now: Date, timeZone: TimeZone = .current) -> String? {
        if provider == .marketData {
            let format = Date.FormatStyle(date: .abbreviated, time: .standard, timeZone: timeZone)
                .timeZone(.specificName(.short))
            var notes = [String]()
            if let midpoint { notes.append("MarketData.app midpoint as of \(midpoint.updated.formatted(format)).") }
            if let latest = builder.latest {
                let bar = Date(timeIntervalSince1970: Double(latest.time))
                notes.append("Latest delayed candle starts at \(bar.formatted(format)).")
            }
            if let candleRefreshError { notes.append(candleRefreshError) }
            return notes.isEmpty ? nil : notes.joined(separator: " ")
        }
        guard source == .connected else { return nil }
        if connectionStale(at: now) { return "No response from the broker for over 90 seconds." }
        if quotes(at: now) == "Market closed" {
            guard let next = marketHours.nextOpen(after: now) else { return "Market closed. Showing the last available price." }
            let format = Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: timeZone).timeZone(.specificName(.short))
            return "Market closed. Next session opens \(next.formatted(format))."
        }
        if instrument.isForex {
            return "IDEALPRO midpoint · \(instrument.sessionHours)."
        }
        switch quotes(at: now) {
        case "Quiet":
            let times = activity(at: now)
            return "Bid or ask changed \(times.book ?? "recently"). Last trade \(times.trade ?? "unknown")."
        case "Stale":
            // IBKR can advance the trade timestamp without sending a last price.
            if let tradeTime, (-5...Self.freshness).contains(now.timeIntervalSince(tradeTime)) {
                let times = activity(at: now)
                if let trade = times.trade, let price = times.price {
                    return "IBKR reported a trade \(trade). The last price update arrived \(price)."
                }
            }
            return "The broker is responding. This ticker’s last price is unconfirmed. Trading may be quiet or quote updates may have stopped."
        case "Streaming": return "Trades are updating. IBKR hasn’t confirmed the feed type."
        default: return nil
        }
    }

    // A cached candle or a delayed snapshot may still be useful on the chart.
    // Only confirmed, fresh observations can trigger an alert.
    func alertQuote(at now: Date) -> AlertQuote? {
        switch source {
        case .connected:
            guard let lastPrice, let stamp = instrument.isForex ? quoteReceived : tradeTime,
                  ["Live", "Streaming"].contains(quotes(at: now)) else { return nil }
            return AlertQuote(source: .broker, price: lastPrice, previous: previousClose, time: stamp)
        case .historical:
            guard let midpoint, midpoint.status(at: now) == "Live mid" else { return nil }
            return AlertQuote(source: .midpoint, price: midpoint.price, previous: midpoint.previousClose, time: midpoint.updated)
        case .demo:
            guard let price, let lastBarUpdate else { return nil }
            return AlertQuote(source: .demo, price: price, previous: previousClose, time: lastBarUpdate)
        default: return nil
        }
    }

    func scanSample(at now: Date, hours: [Candle]) -> ScanSample {
        let label = status(at: now)
        let updated = lastBarUpdate.map { (-5...Self.freshness).contains(now.timeIntervalSince($0)) } == true
        let fresh = updated && (source == .demo || (hasFreshHistory(at: now) && (label == "Live" || label == "Streaming")))
        let origin = fresh ? alertQuote(at: now)?.source : nil
        // IBKR can revise the last component just after the boundary. Keep all
        // study timeframes on the prior close until the next bar arrives. Allow
        // a short settling period instead at session breaks without a successor.
        var studyTime = now
        if source == .connected, let last = series.candles.last {
            let end = candleCloseTime(at: last.time, hours: .extended)
            let clock = Int(now.timeIntervalSince1970)
            if clock >= end, clock < end + 8 {
                studyTime = Date(timeIntervalSince1970: Double(end - 1))
            }
        }
        return ScanSample(item: instrument, request: requestID, source: interval, bars: series.candles,
                          hours: hours, price: price, previous: previousClose,
                          status: !updated && (label == "Live" || label == "Streaming") ? "Waiting for live bars" : label,
                          origin: origin, now: studyTime)
    }

    func watchQuote(at now: Date) -> WatchQuote {
        WatchQuote(instrument: instrument, price: price, previous: previousClose, bars: sourceBars,
                   interval: builder.source, status: status(at: now))
    }

    func menuBarQuote(at now: Date) -> (price: Double?, status: String?) {
        switch source {
        case .historical: return (price, midpoint?.status(at: now) ?? (provider == .csv ? "CSV" : "History"))
        case .demo: return (price, "Demo")
        case .connecting: return (nil, "Connecting")
        case .offline: return (nil, "Offline")
        case .connected:
            if connectionStale(at: now) { return (lastPrice, "No response") }
            if quoteError != nil { return (nil, "Unavailable") }
            let status = quotes(at: now)
            if status == "Market closed" { return (price, status) }
            guard let lastPrice else { return (nil, nil) }
            return (lastPrice, status == "Live" ? nil : status)
        }
    }

    func status(at now: Date) -> String {
        switch source {
        case .historical:
            if let midpoint {
                let bars = candleRefreshError != nil ? "Stale bars" : historyReceived ? "Delayed bars" : "No bars"
                return midpoint.status(at: now) + " · " + bars
            }
            if candleRefreshError != nil { return historyReceived ? "Refresh failed · Previous snapshot" : "MarketData.app · Unavailable" }
            if provider == .marketData && providers?.refresh.hybrid == true && priceChecked != nil {
                return historyReceived ? "Mid unavailable · Delayed bars" : "MarketData.app · Unavailable"
            }
            if retainedQuote != nil { return historyStatus == "Waiting" ? "Refreshing…" : "Refresh failed · Previous snapshot" }
            if !historyReceived { return sourceName + (historyStatus == "Waiting" ? " · Loading…" : " · Unavailable") }
            return provider == .csv ? "CSV · Historical" : "MarketData.app · Delayed snapshot"
        case .demo: return "Simulated data"
        case .connecting:
            if showingCache { return "Cached · Connecting…" }
            return series.candles.isEmpty ? "Connecting…" : "Reconnecting · Stale"
        case .offline: return series.candles.isEmpty ? "Disconnected" : "Disconnected · Stale"
        case .connected:
            if connectionStale(at: now) { return "No response" }
            let quote = quotes(at: now)
            if quote == "Market closed", !historyStatus.contains("Unavailable"), !recentHistoryDelayed,
               historyReceived || quotesOnly { return quote }
            if !historyReceived {
                let loading = now.timeIntervalSince(requested) > 20 ? "Still loading bars…" : "Loading bars…"
                let bars = history(at: now) == "Waiting" ? loading : "History unavailable"
                if showingCache { return "Cached · \(bars) · \(quote)" }
                return "\(bars) · \(quote)" + (series.candles.isEmpty ? "" : " · Stale chart")
            }
            guard let last = series.candles.last else { return quote }
            let end = Double(instrument.isForex ? candleCloseTime(at: last.time) : interval.offset(last.time, by: 1, zone: instrument.zone))
            let paused = now.timeIntervalSince(lastBarUpdate ?? requested) > Self.freshness
            if historyStatus.contains("Unavailable") || recentHistoryDelayed {
                return "\(quote) · Stale chart"
            }
            if historyStatus == "Snapshot" { return "\(quote) · Historical snapshot" }
            if now.timeIntervalSince1970 > end + Self.freshness || paused {
                if quote == "Quiet", let tradeTime, tradeTime.timeIntervalSince1970 < end {
                    return "Quiet · No new bars"
                }
                return "\(quote) · Stale chart"
            }
            return quote == "Waiting" ? "History ready · Waiting for quote" : quote
        }
    }
}
