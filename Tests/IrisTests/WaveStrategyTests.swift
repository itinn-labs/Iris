import Foundation
import Testing
@testable import Iris

private let mes = Instrument.catalog[0]
private let start = Int(ISO8601DateFormatter().date(from: "2026-03-01T23:00:00Z")!.timeIntervalSince1970)
private func bars(_ count: Int, from first: Int = start) -> [Candle] {
    (0..<count).map { i in
        let price = 100 + sin(Double(i) / 8) * 10
        return Candle(time: first + i * 300, open: price, high: price + 1, low: price - 1, close: price, volume: 1)
    }
}

private func run(_ raw: [Candle], _ strategy: WaveStrategy, sample: [Int]? = nil) -> WaveReplay {
    WaveReplay(chart: SessionBars(raw, instrument: mes, interval: .five), raw: raw, source: .five,
               instrument: mes, frame: .five, input: .extended, strategy: strategy, now: .distantFuture, sample: sample)
}

@Test func waveEntryFillsNextOpenAndReversesOnlyOnce() throws {
    let rules = WaveStrategy(interval: .five, settings: WaveTrend(hourly: false), schedule: .all)
    let raw = bars(90)
    let pending = run(Array(raw.prefix(63)), rules)
    #expect(pending.pending == .short && pending.open == nil)
    let result = run(raw, rules)
    let trade = try #require(result.trades.first)
    #expect(result.trades.count == 1 && trade.reason == .wave)
    #expect(trade.position.entry == 63 && trade.position.price == raw[63].open)
    #expect(trade.exit == 89 && trade.price == raw[89].open)
    #expect(result.open?.entry == 89 && result.open?.side == .long)
}

@Test func waveTickDistancesAndNoTarget() {
    var rules = WaveStrategy.pullback
    let buy = rules.position(.long, at: 0, price: 100, tick: 0.25)
    #expect(buy.stop == 37.5 && buy.target == 162.5)
    let sell = rules.position(.short, at: 0, price: 100, tick: 0.25)
    #expect(sell.stop == 137.5 && sell.target == 62.5)
    rules.reward = 1.5
    rules.longTicks = 5
    let stock = rules.position(.long, at: 0, price: 100, tick: 0.01)
    #expect(stock.stop == 99.95 && stock.target == 100.08)
    let swing = WaveStrategy.swing.position(.long, at: 0, price: 100, tick: 0.25)
    let spike = Candle(time: start, open: 100, high: 180, low: 99, close: 176, volume: 1)
    #expect(buy.exit(on: spike, index: 0, sessionEnd: false)?.reason == .target)
    #expect(!swing.hasTarget && swing.exit(on: spike, index: 0, sessionEnd: false) == nil)
}

@Test func waveCashEntryAndOvernightBoundary() throws {
    let raw = bars(276)
    var rules = WaveStrategy(interval: .five, settings: WaveTrend(hourly: false), schedule: .intraday, useTarget: false)
    let daily = run(raw, rules)
    #expect(daily.trades.allSatisfy { (186..<264).contains($0.position.entry) })
    let last = try #require(daily.trades.last)
    #expect(last.reason == .close && last.exit == 263 && daily.open == nil)
    rules.schedule = .swing
    let swing = run(raw, rules)
    #expect(swing.trades.allSatisfy { $0.reason != .close })
    // Suppress the post-close cross to force a position through the sample boundary.
    rules.exitLevel = 500
    rules.rsiExit = false
    #expect(run(raw, rules).open != nil)
    let end = run(raw, rules, sample: [raw[186].time])
    #expect(end.open == nil && end.sessions.count == 1)
    #expect(end.trades.last?.reason == .end && end.trades.last?.exit == 275)
    var missing = raw
    missing.remove(at: 201)
    #expect(run(missing, rules).trades.isEmpty)
}

@Test(arguments: ["2026-03-05T23:00:00Z", "2027-01-07T23:00:00Z"])
func waveEventFlattensAndBlocksNewFills(_ evening: String) throws {
    let first = Int(ISO8601DateFormatter().date(from: evening)!.timeIntervalSince1970)
    let raw = bars(186, from: first)
    let rules = WaveStrategy(interval: .five, settings: WaveTrend(hourly: false, avoidEvents: true), schedule: .all)
    let result = run(raw, rules)
    let last = try #require(result.trades.last)
    #expect(last.reason == .event && last.exit == 168 && last.price == raw[168].open)
    #expect(result.open == nil)
}

@Test func waveFiltersAndIntervalSelection() throws {
    var rules = WaveStrategy.swing
    let cross = WaveTrend.Point(fast: 9, slow: 10, cross: -1, reason: "Filtered", rsi: 71, four: nil, week: nil)
    #expect(rules.closes(.long, on: cross))
    rules.confirmation.upper = 75
    #expect(!rules.closes(.long, on: cross))
    rules.exitLevel = 9
    #expect(rules.closes(.long, on: cross))
    #expect(!WaveStrategy.pullback.supports(.fourHours) && rules.supports(.fourHours))
    let custom = try #require(Interval(rawValue: "45m"))
    #expect(!WaveStrategy.intraday.supports(custom))
    let trials = StrategyConfiguration.builtIns.map { StrategyTrial(interval: .fifteen, strategy: $0.config) }
    #expect(ComparisonPeriod(choice: .study).source(for: trials) == .five)
    #expect(ComparisonPeriod(choice: .study).source(for: Array(trials.prefix(4))) == .fifteen)
}

@Test @MainActor func waveUserPresetAndChartSurviveRelaunch() throws {
    let suite = UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: prefs)
    defer { model.stop() }
    let store = model.store
    store.strategy = store.strategyChoices[4].config
    store.simulateHull = true
    store.strategyIndicators.wave?.longTicks = 77
    store.strategyIndicators.wave?.reward = 1.25
    store.strategyIndicators.wave?.confirmation.hourLength = 21
    store.strategyIndicators.wave?.settings.threshold = 55
    store.strategyIndicators.wave?.showPane = false
    store.saveStrategy("My WT")
    let restored = StudioModel(defaults: prefs)
    defer { restored.stop() }
    #expect(restored.store.strategyPresets["My WT"] == store.strategy)
    #expect(restored.store.strategy == store.strategy && restored.store.simulateHull)
    #expect(restored.store.strategyChoices[4].config.indicators.wave == .pullback)
    #expect(restored.store.strategy != restored.store.strategyChoices[4].config)
}

@Test func waveClosesBeforeRollAndDoesNotTradeTheContractGap() throws {
    let rules = WaveStrategy(interval: .five, settings: WaveTrend(hourly: false), schedule: .all)
    var raw = bars(90)
    for i in raw.indices { raw[i].mesExpiry = i < 75 ? 202603 : 202606 }
    let trade = try #require(run(raw, rules).trades.first)
    #expect(trade.reason == .roll && trade.exit == 74 && trade.price == raw[74].close)
    for i in 63..<75 { raw[i].mesExpiry = 202606 }
    let rerun = run(raw, rules)
    #expect(rerun.open?.entry != 63 && rerun.trades.allSatisfy { $0.position.entry != 63 })
}
