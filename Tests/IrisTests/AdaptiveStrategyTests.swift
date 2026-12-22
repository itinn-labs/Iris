import Foundation
import Testing
@testable import Iris

// A falling overnight market followed by alternating turns below EMA 55.
// Mirror the prices around 100 to exercise the exact same timing for shorts.
private func reversals(short: Bool = false, day: Int = 0) -> [Candle] {
    let start = Int(ISO8601DateFormatter().date(from: "2026-01-05T23:00:00Z")!.timeIntervalSince1970)
    let cash = [100, 100.25, 100, 100.25, 100, 99.75, 100, 99.75]
    return (0..<88).map { i in
        let price = i < 62 ? 100 + Double(62 - i) / 4 : cash[min(i - 62, cash.count - 1)]
        let close = short ? 200 - price : price
        return Candle(time: start + day * 86400 + i * 900, open: close, high: close + 1,
                      low: close - 1, close: close, volume: 1)
    }
}

private func replay(_ bars: [Candle], turn: TurnExit? = TurnExit(), now: Date = .distantFuture,
                    emaLength: Int = 55) -> HullSimulation {
    var config = StrategyConfiguration.adaptive
    config.indicators.hull.length = 2
    config.indicators.ema?.length = emaLength
    config.exits.turnExit = turn
    return HullSimulation(bars, instrument: .catalog[0], interval: .fifteen, now: now,
                          indicators: config.indicators, exits: config.exits)
}

@Test func wilderATRUsesGapsAndRoundsTheDistancesToTicks() throws {
    let exits = try #require(StrategyExits(stop: 1.5, target: 2.25, atrLength: 2))
    let bars = [100.0, 105, 105].map { Candle(time: 0, open: $0, high: $0 + 1, low: $0 - 1, close: $0, volume: 1) }
    #expect(exits.atr(bars) == [2, 4, 3])
    #expect(exits.distances(atr: 1.25) == StrategyExits(stop: 2, target: 2.75))
    #expect(exits.distances(atr: 0) == StrategyExits(stop: 0.25, target: 0.25))
    #expect(StrategyExits(stop: 1.5, target: 2.25, atrLength: 0) == nil)
    #expect(StrategyExits(stop: 0, target: 2.25, atrLength: 14) == nil)
    #expect(replay(reversals(), emaLength: 1).trades.isEmpty)
    #expect(replay(reversals(), emaLength: 100).skipped == 1)
}

@Test(arguments: [false, true])
func emaDistanceIsStrictAtSignalCloseForBothExitModes(short: Bool) throws {
    let bars = reversals(short: short)
    var config = try #require(StrategyConfiguration.builtIns.first { $0.name == "Adaptive · Near EMA" }?.config)
    config.indicators.hull.length = 2
    let average = try #require(config.indicators.ema?.calculate(bars)[63])
    let distance = abs(bars[63].close - average) / 2 // Every bar so far has a true range of 2.
    let now = Date(timeIntervalSince1970: Double(bars[64].time))
    func signal(_ limit: Double?, exits: StrategyExits) -> HullSimulation.Side? {
        var inputs = config.indicators
        inputs.emaDistanceATR = limit
        return HullSimulation(Array(bars.prefix(64)), instrument: .catalog[0], interval: .fifteen,
                              now: now, indicators: inputs, exits: exits).pending
    }
    let side: HullSimulation.Side = short ? .short : .long
    for exits in [config.exits, .standard] {
        #expect(signal(nil, exits: exits) == side)
        #expect(signal(distance, exits: exits) == nil)
        #expect(signal(distance - 0.01, exits: exits) == nil)
        #expect(signal(distance + 0.01, exits: exits) == side)
    }
}

@Test func emaDistanceUsesTheSameSignalATRAsTheBracket() throws {
    var bars = reversals()
    bars[63].high += 10
    var config = try #require(StrategyConfiguration.builtIns.first { $0.name == "Adaptive · Near EMA" }?.config)
    config.indicators.hull.length = 2
    let now = Date(timeIntervalSince1970: Double(bars[64].time + 1))
    func replay(_ exits: StrategyExits) -> HullSimulation {
        HullSimulation(Array(bars.prefix(65)), instrument: .catalog[0], interval: .fifteen,
                       now: now, indicators: config.indicators, exits: exits)
    }
    #expect(replay(config.exits).open == nil)
    let fast = try #require(StrategyExits(stop: 1.5, target: 2.25, atrLength: 1))
    let fill = try #require(replay(fast).open)
    #expect(fill.entry == 64 && fill.exits.stop == 18 && fill.exits.target == 27)
}

@Test(arguments: [false, true])
func oppositeTurnDoesNotRequireTheEntryFilterAndFillsAtNextOpen(short: Bool) throws {
    let bars = reversals(short: short)
    let fill = Date(timeIntervalSince1970: Double(bars[65].time))
    let before = Array(bars.prefix(65))
    #expect(!replay(before, now: fill.addingTimeInterval(-1)).pendingTurnExit)
    let queued = replay(before, now: fill)
    #expect(queued.pendingTurnExit && queued.trades.isEmpty && queued.open != nil)
    let filled = replay(Array(bars.prefix(66)), now: fill.addingTimeInterval(1))
    let trade = try #require(filled.trades.first)
    #expect(trade.position.side == (short ? .short : .long))
    #expect(trade.position.entry == 64 && trade.position.price == bars[64].open)
    #expect(trade.position.exits == StrategyExits(stop: 3, target: 4.5))
    #expect(trade.exit == 65 && trade.price == bars[65].open && trade.reason == .turn)
    #expect(trade.exitTime(on: bars[65], interval: .fifteen, format: { String($0) }) == "\(bars[65].time) open")
    #expect(filled.open == nil && !filled.pendingTurnExit)
    #expect(replay(bars, turn: nil).trades.map(\.reason) == [.close])
}

@Test func cooldownCountsFillToFillAndResetsAtTheNextSession() {
    let bars = reversals()
    let noWait = replay(bars)
    #expect(noWait.trades.prefix(3).map(\.position.entry) == [64, 66, 69])
    let hour = replay(bars, turn: TurnExit(cooldown: .minutes))
    #expect(hour.trades.map(\.position.entry) == [64, 69])
    let longer = replay(bars, turn: TurnExit(cooldown: .minutes, minutes: 61))
    #expect(!longer.trades.contains { $0.position.entry == 69 })
    let rest = replay(bars + reversals(day: 1), turn: TurnExit(cooldown: .session))
    #expect(rest.trades.map(\.position.entry) == [64, 152])
}

@Test(arguments: [false, true])
func bracketIsFrozenBeforeTheEntryAndHasPriorityWithoutCooldown(stop: Bool) throws {
    var bars = reversals()
    if stop { bars[64].low -= 50 } else { bars[64].high += 50 }
    let forming = replay(Array(bars.prefix(65)), now: Date(timeIntervalSince1970: Double(bars[64].time + 1)))
    #expect(forming.open?.stop == 97 && forming.open?.target == 104.5)
    let results = replay(bars, turn: TurnExit(cooldown: .session))
    #expect(results.trades.first?.reason == (stop ? .stop : .target))
    #expect(results.trades.prefix(2).map(\.position.entry) == [64, 66])
}

@Test @MainActor func builtInsKeepLegacyPresetsAndCustomAdaptiveSettings() throws {
    let old = #"{"indicators":{"showHull":true,"showVWAP":true,"hull":{"length":56,"source":"Close","rising":1,"falling":2},"vwapSource":"Close","vwapColor":3},"exits":{"stop":10,"target":14}}"#
    let legacy = try JSONDecoder().decode(StrategyConfiguration.self, from: Data(old.utf8))
    #expect(legacy.sameInputs(as: StrategyConfiguration()))
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let store = model.store
    #expect(store.strategyChoices.map(\.name) == ["Adaptive", "Adaptive · 60 min",
                                                "Adaptive · Rest of day", "Adaptive · Near EMA",
                                                "WaveTrend · Pullback 5m", "WaveTrend · Intraday 15m", "WaveTrend · Swing 1h"])
    #expect(store.strategyChoices.prefix(3).allSatisfy { $0.config.indicators.emaDistanceATR == nil })
    #expect(store.strategy == .adaptive && store.strategy == store.strategyChoices[0].config)
    let near = store.strategyChoices[3].config
    var expected = store.strategyChoices[2].config
    expected.indicators.session = .extended
    #expect(!near.sameInputs(as: expected))
    expected.indicators.emaDistanceATR = 1
    #expect(near == expected)
    store.saveStrategy("Adaptive")
    #expect(store.strategyPresets.isEmpty)
    store.presets.library.strategies["Adaptive"] = legacy
    #expect(store.strategyChoices[0].name == "Adaptive (Iris)")
    store.strategy = store.strategyChoices[1].config
    let original = store.strategy
    #expect(original.indicators.ema?.length == 55 && original.exits.atrLength == 14)
    #expect(original.exits.turnExit == TurnExit(cooldown: .minutes))
    store.strategyIndicators.showReference = false
    store.strategyIndicators.ema?.color = 123
    #expect(store.strategy.sameInputs(as: original))
    store.strategyIndicators.ema?.source = .high
    store.strategyIndicators.ema?.length = 34
    store.strategyIndicators.emaDistanceATR = 0.75
    store.strategy.exits = try #require(StrategyExits(stop: 1.125, target: 2.5, atrLength: 10,
                                                      turnExit: TurnExit(cooldown: .minutes, minutes: 45)))
    store.saveStrategy("Custom")
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.store.strategy == store.strategy)
    #expect(restored.store.strategyPresets == ["Adaptive": legacy, "Custom": store.strategy])
    #expect(restored.store.strategyChoices[1].config == original)
}
