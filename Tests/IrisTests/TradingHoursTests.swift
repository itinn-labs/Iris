import Foundation
import Testing
@testable import Iris

private let qqq = Instrument.catalog[1]

@Test @MainActor func onlyVisibleIndicatorsCanSplitExtendedHoursCandles() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    store.select(qqq, .hour)
    store.presets.current.clear()
    let original = store.requestID
    store.presets.current.hours.hull = .regular
    #expect(store.requestID == original)
    store.presets.current.hull = true
    let enabled = store.requestID
    #expect(enabled != original && store.presets.current.needsRegular)
    store.presets.current.clear()
    #expect(store.requestID != enabled && !store.presets.current.needsRegular)
    #expect(store.presets.current.hours.hull == .regular)
    store.presets.current.hours.ribbon = .regular
    store.presets.current.averages = []
    store.presets.current.ribbon = true
    #expect(!store.presets.current.needsRegular)
}

// Five complete days, with a large pre-market move and a second reversal after the close.
private func sample() -> [Candle] {
    let open = Int(ISO8601DateFormatter().date(from: "2026-03-09T13:30:00Z")!.timeIntervalSince1970)
    var bars = [Candle]()
    for day in 0..<5 {
        for i in -66..<126 {
            let time = open + day * 86400 + i * 300
            let price = 100 + Double(abs(i - (i < 78 ? 6 : 92))) / 4
            bars.append(Candle(time: time, open: price, high: price + 0.25, low: price - 0.25, close: price, volume: 1))
        }
    }
    return bars
}

@Test(arguments: TradingHours.allCases)
func extendedInputsCanChangeSignalsButNeverTradeOutsideRegularHours(_ hours: TradingHours) throws {
    let all = sample()
    let chart = SessionBars(all, instrument: qqq, interval: .five, hours: hours)
    let extended = StrategyIndicators(session: .extended)
    let sim = HullSimulation(chart, instrument: qqq, interval: .five, now: .distantFuture,
                             indicators: extended, exits: .standard)
    #expect(chart.regular.count == 390 && sim.sessions == 5)
    #expect(sim.hull.values == HullSettings().calculate(all))
    #expect(sim.trades.count == 5)
    #expect(sim.open == nil && sim.pending == nil)
    #expect(sim.overlays.allSatisfy { $0.values.count == chart.displayed.count })
    let open = hours == .extended ? 66 : 0
    #expect(sim.overlays[1].values[open] == sim.vwap.values[66])
    #expect(sim.overlays[1].breaks.count == 5 && sim.overlays[1].breaks.contains(0))
    let start = all[66].time
    for (day, trade) in sim.trades.enumerated() {
        let cashOpen = start + day * 86400
        #expect(chart.displayed[trade.position.entry].time > cashOpen)
        #expect(chart.displayed[trade.exit].time < cashOpen + 390 * 60)
        #expect(trade.position.price == chart.displayed[trade.position.entry].open)
    }
    let cash = HullSimulation(chart, instrument: qqq, interval: .five, now: .distantFuture,
                              indicators: StrategyIndicators(), exits: .standard)
    #expect(cash.inputHours == .regular && cash.sessions == 4)
    #expect(cash.hull.values == HullSettings().calculate(chart.regular))
    #expect(cash.overlays[1].values[open] == all[66].close)
    #expect(sim.overlays[1].values[open] != cash.overlays[1].values[open])
    let follow = HullSimulation(chart, instrument: qqq, interval: .five, now: .distantFuture,
                                indicators: StrategyIndicators(session: .chart), exits: .standard)
    #expect(follow.inputHours == hours)
    #expect(follow.trades.map(\.position.entry) == (hours == .regular ? cash : sim).trades.map(\.position.entry))
    let beforeOpen = HullSimulation(all, instrument: qqq, interval: .five,
                                    now: Date(timeIntervalSince1970: Double(start - 60)), indicators: extended)
    #expect(beforeOpen.pending == nil && beforeOpen.trades.isEmpty && beforeOpen.open == nil)
}

@Test(arguments: TradingHours.allCases)
func indicatorOverridesMatchTheSameStrategyInputs(_ hours: TradingHours) throws {
    let chart = SessionBars(sample(), instrument: qqq, interval: .five, hours: hours)
    var indicators = Indicators()
    indicators.hull = true
    indicators.averages = [StrategyIndicators.defaultEMA]
    for choice in SessionChoice.allCases {
        indicators.hours.hull = choice
        indicators.hours.ribbon = choice
        indicators.hours.vwap = choice
        let config = StrategyIndicators(ema: StrategyIndicators.defaultEMA, session: choice)
        let sim = HullSimulation(chart, instrument: qqq, interval: .five, now: .distantFuture,
                                 indicators: config, exits: .adaptive)
        let source = chart.bars(choice.hours(on: hours))
        let lines = indicators.priceLines(chart.displayed, periods: TradingPeriods(source, instrument: qqq, interval: .five),
                                          sessions: chart)
        #expect(lines.count == 3)
        #expect(lines[0].values == sim.overlays[0].values)
        #expect(lines[1].values == sim.overlays[1].values)
        #expect(lines[2].breaks.count == 5)
        let rsi = chart.project(indicators.settings.calculate(source), from: choice.hours(on: hours))
        #expect(rsi.count == chart.displayed.count)
        if hours == .extended && choice == .regular {
            #expect(lines[0].values[192] == nil && lines[1].values[192] == nil && rsi[192] == nil)
        }
    }
}

@Test func regularMESUsesCashPricesWithoutRequiringAnOvernightAnchor() {
    let mes = Instrument.catalog[0]
    let bars = sample()
    let cash = HullSimulation(bars, instrument: mes, interval: .five, now: .distantFuture,
                              indicators: StrategyIndicators(session: .regular))
    let original = HullSimulation(bars, instrument: mes, interval: .five, now: .distantFuture)
    #expect(cash.inputHours == .regular && cash.sessions == 4)
    #expect(original.inputHours == .extended && original.sessions == 0)
    #expect(cash.overlays[1].values[66] == bars[66].close)
}

@Test(arguments: ["7m", "1h", "4h"])
func regularChartsKeepTheShortLastCandleWithoutSimulation(_ raw: String) throws {
    let interval = try #require(Interval(rawValue: raw))
    var builder = BarBuilder(qqq, interval, simulate: false, sessionAligned: true)
    let start = sample()[66].time
    let step = builder.source.seconds
    let bars = stride(from: start - 60 * 60, to: start + 450 * 60, by: step).map {
        Candle(time: $0, open: 100, high: 101, low: 99, close: 100, volume: Double(step / 60))
    }
    let chart = SessionBars(builder.history(bars).candles, instrument: qqq, interval: interval, hours: .regular)
    #expect(chart.displayed.first?.time == start)
    #expect(chart.displayed.last?.coveredUntil == start + 390 * 60)
    #expect(chart.displayed.reduce(0) { $0 + $1.volume } == 390)
}

@Test func mixedStrategyHoursUseOneHistoryAndSharedDates() throws {
    let bars = sample()
    let trials = SessionChoice.allCases.map { choice in
        StrategyTrial(interval: .five, strategy: .init(indicators: .init(session: choice)), preset: choice.rawValue)
    }
    for hours in TradingHours.allCases {
        let result = try TimeframeComparison(history: [.init(bars: bars)], source: .five, instrument: qqq,
                                             trials: trials, now: .distantFuture, latest: nil, chartHours: hours)
        #expect(result.sessions.count == 4)
        let rows = result.ranked(cost: 0.02)
        #expect(rows.count == 3)
        for row in rows {
            let sim = HullSimulation(bars, instrument: qqq, interval: .five, now: .distantFuture,
                                     indicators: row.trial.strategy.indicators, chartHours: hours)
            let trades = result.sessions.flatMap { sim.trades[sim.sessionTrades[$0]!] }
            #expect(row.stats.equity == HullSimulation.Results(trades, cost: 0.02).equity)
        }
    }
}

@Test @MainActor func chartAndPresetHoursPersistIndependentlyAndInvalidateFollowChart() async throws {
    let key = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: key))
    defer { defaults.removePersistentDomain(forName: key) }
    let studio = StudioModel(defaults: defaults)
    defer { studio.stop() }
    let store = studio.store
    store.select(qqq, .fifteen)
    store.simulateHull = true
    #expect(store.chartHours == .extended && store.strategyHours == .regular)
    store.presets.current.hours.hull = .regular
    store.presets.current.hours.vwap = .extended
    store.presets.save("Cash Hull")
    store.strategyIndicators.session = .extended
    store.saveStrategy("Extended")
    store.strategyIndicators.session = .chart
    store.saveStrategy("Follow")
    store.comparePresets(["Extended", "Follow"])
    let run = store.comparison
    for _ in 0..<120 where run.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect(run.result?.sessions.count == 20)
    let id = store.requestID
    store.chartHours = .regular
    #expect(run.result == nil && store.strategyHours == .regular && store.requestID == id)
    #expect(store.chartBars.displayed.count < store.series.candles.count)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.store.chartHours == .regular && restored.store.simulation?.inputHours == .regular)
    #expect(restored.store.presets.saved["Cash Hull"]?.hours.hull == .regular)
    #expect(restored.store.presets.current.hours.vwap == .extended)
    #expect(restored.store.strategyPresets["Extended"]?.indicators.session == .extended)
    #expect(restored.store.strategyPresets["Follow"]?.indicators.session == .chart)
    restored.store.chartHours = .extended
    #expect(restored.store.simulation?.inputHours == .extended)
}
