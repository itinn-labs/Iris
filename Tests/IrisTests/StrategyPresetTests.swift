import Foundation
import Testing
@testable import Iris

@Test @MainActor func retiredVWAPDefaultPreservesActiveAndNamedReplays() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var chart = ChartSetup(symbol: "MES", interval: .fifteen, indicators: Indicators(),
                           strategyIndicators: StrategyIndicators(), strategyExits: .standard)
    #expect(MarketStore(defaults: defaults, chart: chart).strategy == .adaptive)
    chart.simulateHull = true
    let active = MarketStore(defaults: defaults, chart: chart)
    #expect(active.strategy == StrategyConfiguration())
    active.saveStrategy("My VWAP")
    chart.simulateHull = false
    let restored = MarketStore(defaults: defaults, chart: chart)
    #expect(restored.strategy == StrategyConfiguration())
    #expect(restored.strategyPresets["My VWAP"] == restored.strategy)
    #expect(restored.strategyChoices.last?.name == "My VWAP")
}

@Test @MainActor func strategyPresetsRoundTripAndStayIndependent() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let store = model.store
    let old = ChartSetup(symbol: "MES", interval: .five, indicators: Indicators(), simulateHull: true,
                         strategyIndicators: StrategyIndicators(showHull: false))
    let setup = try JSONDecoder().decode(ChartSetup.self, from: JSONEncoder().encode(old))
    let legacy = MarketStore(defaults: defaults, chart: setup)
    #expect(legacy.strategy.exits == .standard && !legacy.strategyIndicators.showHull)
    store.simulateHull = true
    let request = store.requestID
    store.saveStrategy("  ")
    #expect(store.strategyPresets.isEmpty)
    store.saveStrategy("  Base ")
    store.presets.save("Base")
    store.strategy.exits = try #require(StrategyExits(stop: 7.25, target: 13))
    store.strategyIndicators.hull.length = 21
    store.strategyIndicators.ema = nil
    store.strategyIndicators.vwapSource = .hlc3
    store.strategyIndicators.showHull = false
    store.saveStrategy("Fast")
    let fast = store.strategy
    #expect(store.strategyPresets["Base"] == .adaptive)
    #expect(store.strategyPresets["Fast"] == fast && store.requestID == request)
    model.setLayout(.columns)
    let other = model.current.panes[1].store
    #expect(other.strategy == .adaptive && other.strategyPresets["Fast"] == fast)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.store.strategy == fast && restored.store.strategyPresets == store.strategyPresets)
    restored.store.strategy = try #require(restored.store.strategyPresets["Base"])
    #expect(restored.store.strategy.exits == .adaptive)
    restored.store.saveStrategy("Fast")
    #expect(restored.store.strategyPresets["Fast"] == .adaptive)
    restored.store.removeStrategy("Base")
    #expect(restored.store.presets.saved["Base"] != nil)
    #expect(PresetLibrary(defaults: defaults).strategies.keys.sorted() == ["Fast"])
}

@Test @MainActor func presetsAndFavoritesUseOneSnapshotAndSharedDates() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let run = store.comparison
    func finish() async throws -> TimeframeComparison {
        for _ in 0..<120 where run.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
        return try #require(run.result)
    }
    store.saveStrategy("Base")
    store.comparePresets(["Base"])
    #expect(run.error != nil && run.progress == nil)
    store.strategy.exits = try #require(StrategyExits(stop: 2, target: 4.25))
    store.strategyIndicators.hull.length = 14
    store.saveStrategy("Fast")
    store.saveStrategy("Other")
    store.compare([.five, .fifteen])
    let favorites = try await finish()
    let started = run.started
    store.comparePresets(["Base", "Fast"])
    let comparison = try await finish()
    #expect(run.comparingPresets && run.started == started && comparison.sessions == favorites.sessions)
    #expect(!store.simulateHull && store.interval == .five)
    let rows = comparison.ranked(cost: 1.25)
    #expect(rows.count == 2 && Set(rows.map(\.trial.title)) == ["Base", "Fast"])
    #expect(rows[0].stats.equity != rows[1].stats.equity)
    let current = try #require(rows.first { $0.trial.title == "Fast" })
    #expect(current.stats.equity == favorites.ranked(cost: 1.25).first { $0.interval == .five }?.stats.equity)
    var demo = Demo(store.instrument, .minute)
    let raw = demo.history(at: started, close: store.instrument.demoPrice, minimumCount: 35 * 1380)
    var builder = BarBuilder(store.instrument, .five, simulate: true, historySource: .minute)
    let bars = builder.history(raw).candles
    for row in rows {
        let config = try #require(store.strategyPresets[row.trial.title])
        let replay = HullSimulation(bars, instrument: store.instrument, interval: .five, now: started,
                                    indicators: config.indicators, exits: config.exits)
        let trades = comparison.sessions.flatMap { replay.trades[replay.sessionTrades[$0]!] }
        #expect(row.stats.equity == HullSimulation.Results(trades, cost: 1.25).equity)
    }
    store.strategy.exits = try #require(StrategyExits(stop: 6, target: 8))
    store.saveStrategy("Fast")
    store.comparePresets(["Base", "Fast"])
    let edited = try await finish()
    #expect(run.started == started && edited.sessions == comparison.sessions)
    #expect(edited.ranked(cost: 1.25).first { $0.trial.title == "Fast" }?.trial.strategy == store.strategy)
}

@Test @MainActor func presetCombinationsMatchIndividualReplaysAndApplyBothSettings() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let run = store.comparison
    let custom = try #require(Interval(rawValue: "7m"))
    let favorites: [Interval] = [.five, custom, .fourHours, .day]
    let names = ["Adaptive · 60 min", "Original", "Short"]
    store.saveStrategy("Original")
    store.strategyIndicators.hull.length = 21
    store.strategy.exits = try #require(StrategyExits(stop: 6.25, target: 9))
    store.saveStrategy("Short")
    store.saveStrategy("Excluded")
    store.comparePresets(names, favorites: [.day])
    #expect(run.mode == .combinations && run.progress == nil && run.error != nil)
    store.comparePresets(names, favorites: favorites)
    for _ in 0..<120 where run.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
    let comparison = try #require(run.result)
    let rows = comparison.ranked(cost: 1.25)
    #expect(comparison.sessions.count == 20 && run.presetNames == names)
    #expect(rows.count == 9 && Set(rows.map(\.trial.id)).count == 9)
    #expect(store.interval == .five && store.strategy == store.strategyPresets["Short"])
    let started = run.started
    var demo = Demo(store.instrument, .minute)
    let raw = demo.history(at: started, close: store.instrument.demoPrice, minimumCount: 35 * 1380)
    for interval in [Interval.five, custom, .fourHours] {
        var builder = BarBuilder(store.instrument, interval, simulate: true, historySource: .minute)
        let bars = builder.history(raw).candles
        for name in names {
            let config = try #require(store.strategyChoices.first { $0.name == name }?.config)
            let row = try #require(rows.first { $0.interval == interval && $0.trial.preset == name })
            let replay = HullSimulation(bars, instrument: store.instrument, interval: interval, now: started,
                                        indicators: config.indicators, exits: config.exits)
            let trades = comparison.sessions.flatMap { replay.trades[replay.sessionTrades[$0]!] }
            #expect(row.stats.equity == HullSimulation.Results(trades, cost: 1.25).equity)
        }
    }
    for cost in [0.0, 1.25, 5.0] {
        let ranked = comparison.ranked(cost: cost)
        for (a, b) in zip(ranked, ranked.dropFirst()) {
            #expect(b.count == 0 || (a.count > 0 && a.stats.net >= b.stats.net))
        }
    }
    let trial = try #require(rows.first { $0.interval == custom && $0.trial.preset == "Original" }?.trial)
    store.apply(trial)
    #expect(store.interval == custom && store.strategy == .adaptive && !store.simulateHull)
    store.comparePresets(names, favorites: favorites)
    #expect(run.result != nil && run.started == started && run.progress == nil)
    store.comparePresets(run.presetNames, favorites: favorites, refresh: true)
    #expect(run.trials.count == 9 && run.started > started && run.progress != nil)
}
