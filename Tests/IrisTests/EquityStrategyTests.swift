import Foundation
import Testing
@testable import Iris

private let qqq = Instrument.catalog[1]

// Thursday and Friday before, then Monday and Tuesday after the spring DST change.
private func stocks(extended: Bool) -> [Candle] {
    var bars: [Candle] = []
    let dates = ["2026-03-05T14:30:00Z", "2026-03-06T14:30:00Z", "2026-03-09T13:30:00Z", "2026-03-10T13:30:00Z"]
    for (day, date) in dates.enumerated() {
        let start = Int(ISO8601DateFormatter().date(from: date)!.timeIntervalSince1970)
        for i in (extended ? -1...26 : 0...25) {
            let time = start + i * 900
            let lastDay = [100.0, 100.25, 100, 100.25, 100, 99.75, 100, 99.75]
            let price = i < 0 || i == 26 ? 500 : day < 3 ? 100 + Double(78 - day * 26 - i) / 4 : lastDay[min(i, 7)]
            bars.append(Candle(time: time, open: price, high: price + 0.20, low: price - 0.20, close: price, volume: 1))
        }
    }
    return bars
}

@Test func stockVWAPAndMarkersUseTheCashSessionOnAnExtendedHoursChart() throws {
    let chart = stocks(extended: true)
    let regular = stocks(extended: false)
    let inputs = StrategyIndicators(hull: HullSettings(length: 2), ema: StrategyIndicators.defaultEMA)
    var exits = StrategyExits.adaptive
    exits.turnExit = TurnExit(cooldown: .minutes)
    func replay(_ bars: [Candle]) -> HullSimulation {
        HullSimulation(bars, instrument: qqq, interval: .fifteen, now: .distantFuture, indicators: inputs, exits: exits)
    }
    let full = replay(chart)
    let cash = replay(regular)
    #expect(full.sessions == 1 && full.sessionTrades.keys.sorted() == cash.sessionTrades.keys.sorted())
    #expect(full.trades.map(\.points) == cash.trades.map(\.points))
    #expect(full.trades.map { chart[$0.position.entry].time } == cash.trades.map { regular[$0.position.entry].time })
    #expect(full.trades.map { chart[$0.exit].time } == cash.trades.map { regular[$0.exit].time })
    let first = try #require(full.trades.first)
    #expect(first.position.entry == 87 && first.exit == 88 && first.reason == .turn)
    #expect(full.trades.map(\.position.entry) == [87, 92])
    for line in full.overlays {
        #expect(line.values.count == chart.count)
        #expect(line.values[84] == nil && line.values[85] != nil && line.values[111] == nil)
    }
    let vwap = HullSimulation(chart, instrument: qqq, interval: .fifteen, now: .distantFuture)
    let line = try #require(vwap.overlays.last)
    #expect(line.breaks == [1, 29, 57, 85])
    #expect(line.values[85] == 100 && line.values[86] == 100.125 && line.values[84] == nil)
    #expect(vwap.sessions == 1 && vwap.skipped == 3)
    var missing = chart
    missing.remove(at: 94)
    #expect(replay(missing).sessions == 0)
    #expect(replay(Array(chart.dropLast(10))).trades.isEmpty)
    #expect(!HullSimulation.supports(qqq, .day))
}

@Test func stockTicksAndPositionSizePreserveMESDefaults() throws {
    let levels = try #require(StrategyExits(stop: 0.11, target: 0.29, tick: qqq.tick))
    #expect(StrategyExits(stop: 0.111, target: 0.29, tick: qqq.tick) == nil)
    #expect(StrategyExits(stop: 0.11, target: 0.29) == nil)
    #expect(levels.aligned(to: .catalog[0]) == StrategyExits(stop: 0.25, target: 0.25))
    #expect(StrategyExits.adaptive.distances(atr: 0.01, tick: qqq.tick)?.stop == 0.02)
    #expect(StrategyExits.adaptive.distances(atr: 0, tick: qqq.tick)?.target == 0.01)
    let long = HullSimulation.Position(side: .long, entry: 0, price: 100, exits: levels)
    let trades = [HullSimulation.Trade(long, 1, long.target, .target), HullSimulation.Trade(long, 2, long.stop, .stop)]
    let results = HullSimulation.Results(trades, cost: 0.02, quantity: 100)
    #expect(abs(results.net - 14) < 0.00001 && abs(results.drawdown - 13) < 0.00001 && results.wins == 1)
    let flat = HullSimulation.Results([HullSimulation.Trade(long, 1, 100.02, .close)], cost: 0.02, quantity: 100)
    #expect(flat.net == 0 && flat.wins == 0)
    let exact = Candle(time: 0, open: 100.29, high: 100.29, low: 99.87, close: 100, volume: 1)
    #expect(long.exit(on: exact, index: 1, sessionEnd: false)?.reason == .target)
}

@Test func stockReplayExcludesTheAfternoonAfterAnEarlyClose() throws {
    let start = Int(ISO8601DateFormatter().date(from: "2026-11-27T14:30:00Z")!.timeIntervalSince1970)
    let bars = (0..<26).map { Candle(time: start + $0 * 900, open: 100, high: 101, low: 99, close: 100, volume: 1) }
    let sim = HullSimulation(bars, instrument: qqq, interval: .fifteen, now: .distantFuture)
    let vwap = try #require(sim.overlays.last)
    #expect(vwap.values[13] == 100 && vwap.values[14] == nil)
    #expect(sim.sessions == 0 && sim.status == "Shortened session excluded")
    var builder = BarBuilder(qqq, .fourHours, simulate: true, historySource: .fifteen)
    let hourly = builder.history(bars).candles
    #expect(hourly.first?.coveredUntil == start + 210 * 60 && hourly[1].time == start + 210 * 60)
}

@Test(arguments: ["7m", "15m", "1h", "4h"])
func stockReplayAnchorsCustomAndHourlyBarsAtTheOpen(_ raw: String) throws {
    let frame = try #require(Interval(rawValue: raw))
    let start = Int(ISO8601DateFormatter().date(from: "2026-03-16T13:30:00Z")!.timeIntervalSince1970)
    let minutes = (-60..<450).map { Candle(time: start + $0 * 60, open: 100, high: 101, low: 99, close: 100, volume: 1) }
    var builder = BarBuilder(qqq, frame, simulate: true, historySource: .minute)
    let bars = builder.history(minutes).candles
    let cash = bars.filter { $0.time >= start && $0.time < start + 390 * 60 }
    #expect(cash.first?.time == start)
    #expect(cash.count == (390 + frame.minutes - 1) / frame.minutes)
    #expect(cash.last?.coveredUntil == start + 390 * 60)
    #expect(cash.reduce(0) { $0 + $1.volume } == 390)
}

@Test @MainActor func stocksCompareAllPeriodsAndKeepSymbolsSeparate() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let run = store.comparison
    func finish() async throws -> TimeframeComparison {
        for _ in 0..<400 where run.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
        return try #require(run.result)
    }
    store.select(qqq, .fifteen)
    store.simulateHull = true
    #expect(store.simulation != nil)
    let names = StrategyConfiguration.builtIns.map(\.name)
    let request = store.requestID
    run.period.choice = .study
    store.comparePresets(names)
    let study = try await finish()
    #expect(study.sessions.count == 484 && study.ranked(cost: 0.02).count == names.count)
    #expect(study.ranked(cost: 0.02).contains { $0.count > 0 })
    run.period = ComparisonPeriod(choice: .custom, from: MESQuarter.date(20250314), through: MESQuarter.date(20250613))
    store.comparePresets(names, favorites: [.fifteen, .hour, .day])
    let subset = try await finish()
    #expect(subset.sessions.count == 64 && subset.ranked(cost: 0.02).count == names.count * 2)
    let sized = subset.ranked(cost: 0.02, quantity: 100)
    for row in subset.ranked(cost: 0.02) {
        let scaled = try #require(sized.first { $0.trial == row.trial })
        #expect(row.count == scaled.count && abs(row.stats.net * 100 - scaled.stats.net) < 0.00001)
    }
    #expect(store.requestID == request && store.instrument == qqq)
    run.period.choice = .twenty
    store.compare([.five, .fifteen, .fourHours])
    let recent = try await finish()
    #expect(recent.sessions.count == 20 && run.source == .five)
    let custom = try #require(Instrument.find("AMD"))
    store.select(custom, .five)
    #expect(store.simulation != nil && run.result == nil && run.progress == nil)
    store.strategy.exits = try #require(StrategyExits(stop: 0.19, target: 0.33, tick: custom.tick))
    store.saveStrategy("Cents")
    store.comparePresets(["Cents", "Adaptive"])
    let other = try await finish()
    #expect(other.sessions.count == 20)
    store.select(.catalog[0], .five)
    #expect(run.result == nil && store.strategy.exits.stop == 0.25)
    #expect(store.strategyPresets["Cents"]?.exits.stop == 0.19)
}
