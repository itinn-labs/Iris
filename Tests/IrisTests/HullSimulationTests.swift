import Foundation
import Testing
@testable import Iris

private let mes = Instrument.catalog[0]

// Overnight decline, then a reversal below the volume-weighted close.
private func session(_ anchor: String = "2026-01-05T23:00:00Z") -> [Candle] {
    let start = Int(ISO8601DateFormatter().date(from: anchor)!.timeIntervalSince1970)
    return (0..<264).map { i in
        let close = 200 - Double(min(i, 190)) * 0.25 + Double(max(0, i - 190)) * 0.25
        return Candle(time: start + i * 300, open: close, high: close + 1, low: close - 0.25, close: close, volume: 1)
    }
}

private func simulate(_ bars: [Candle], now: Date = .distantFuture) -> HullSimulation {
    HullSimulation(bars, instrument: mes, interval: .five, now: now)
}

@Test func bothReversalsRequireStrictSlopesAndVWAP() {
    #expect(HullSimulation.signal(previous: 3, pivot: 2, current: 3, close: 1, reference: 2) == .long)
    #expect(HullSimulation.signal(previous: 1, pivot: 2, current: 1, close: 3, reference: 2) == .short)
    #expect(HullSimulation.signal(previous: 2, pivot: 2, current: 3, close: 1, reference: 2) == nil)
    #expect(HullSimulation.signal(previous: 1, pivot: 2, current: 2, close: 3, reference: 2) == nil)
    #expect(HullSimulation.signal(previous: 3, pivot: 2, current: 3, close: 2, reference: 2) == nil)
    #expect(HullSimulation.signal(previous: 1, pivot: 2, current: 1, close: 1, reference: 2) == nil)
}

@Test(arguments: ["2026-01-05T23:00:00Z", "2026-06-07T22:00:00Z"])
func confirmedReversalsUseNextOpenAndRealSessionEnd(_ anchor: String) throws {
    var bars = session(anchor)
    let replay = simulate(bars)
    #expect(replay.vwap.values[0] == bars[0].close)
    #expect(replay.vwap.values[1] == (bars[0].close + bars[1].close) / 2)
    #expect(replay.sessions == 1 && replay.skipped == 0)
    #expect(replay.turns >= 1)
    let t = try #require(replay.trades.first)
    let i = t.position.entry
    #expect(t.position.side == .long && i > 190)
    #expect(t.reason == .target && t.points == 14)
    #expect(t.position.price == bars[i].open && t.position.price != bars[i - 1].close)
    let signalBars = Array(bars.prefix(i))
    let entryTime = Date(timeIntervalSince1970: Double(bars[i].time))
    #expect(simulate(signalBars, now: entryTime.addingTimeInterval(-1)).pending == nil)
    #expect(simulate(signalBars, now: entryTime).pending == .long)
    bars[i].high += 50
    let forming = simulate(Array(bars.prefix(i + 1)), now: entryTime.addingTimeInterval(10))
    #expect(forming.trades.isEmpty && forming.open?.price == bars[i].open)
    let closed = simulate(Array(bars.prefix(i + 1)), now: entryTime.addingTimeInterval(300))
    #expect(closed.trades.first?.reason == .target && closed.open == nil)
    for j in i..<bars.count {
        let price = t.position.price
        bars[j] = Candle(time: bars[j].time, open: price, high: price + 2, low: price - 1, close: price + 1, volume: 1)
    }
    let flat = simulate(bars)
    #expect(flat.trades.count == 1 && flat.open == nil)
    #expect(flat.trades.first?.exit == 263 && flat.trades.first?.reason == .close)
    #expect(flat.trades.first?.points == 1)
}

@Test func stopsTargetsGapsAndRoundTripCosts() throws {
    let long = HullSimulation.Position(side: .long, entry: 1, price: 100)
    let short = HullSimulation.Position(side: .short, entry: 2, price: 100)
    let both = Candle(time: 0, open: 100, high: 115, low: 85, close: 100, volume: 100)
    let a = try #require(long.exit(on: both, index: 1, sessionEnd: true))
    let b = try #require(short.exit(on: both, index: 2, sessionEnd: false))
    #expect(a.ambiguous && b.ambiguous && a.points == -10 && b.points == -10)
    let gap = Candle(time: 0, open: 84, high: 116, low: 83, close: 100, volume: 100)
    let c = try #require(short.exit(on: gap, index: 3, sessionEnd: false))
    let d = try #require(long.exit(on: gap, index: 4, sessionEnd: false))
    #expect(!c.ambiguous && !d.ambiguous && c.points == 14 && d.points == -16)
    let stats = HullSimulation.Results([a, b, c, d], cost: 1)
    #expect(stats.equity == [0, -11, -22, -9, -26])
    #expect(stats.drawdown == 26 && stats.net == -26 && stats.wins == 1)
}

@Test func customExitDistancesApplyToFillsAndGaps() throws {
    for bad in [0.0, -0.25, 1.1, Double.infinity, Double.nan] {
        #expect(StrategyExits(stop: bad, target: 2) == nil)
        #expect(StrategyExits(stop: 2, target: bad) == nil)
    }
    let exits = try #require(StrategyExits(stop: 3.25, target: 6.5))
    for side in [HullSimulation.Side.long, .short] {
        let p = HullSimulation.Position(side: side, entry: 0, price: 100, exits: exits)
        #expect(p.stop == 100 - side.sign * 3.25 && p.target == 100 + side.sign * 6.5)
        func bar(_ open: Double) -> Candle {
            Candle(time: 0, open: open, high: 107, low: 93, close: 100, volume: 1)
        }
        let both = try #require(p.exit(on: bar(100), index: 1, sessionEnd: false))
        #expect(both.ambiguous && both.points == -3.25)
        let stop = try #require(p.exit(on: bar(100 - side.sign * 4), index: 1, sessionEnd: false))
        #expect(!stop.ambiguous && stop.points == -4)
        let target = try #require(p.exit(on: bar(100 + side.sign * 7), index: 1, sessionEnd: false))
        #expect(!target.ambiguous && target.points == 6.5)
    }
    let replay = HullSimulation(session(), instrument: mes, interval: .five, now: .distantFuture, exits: exits)
    #expect(replay.trades.first?.points == 6.5)
    #expect(replay.trades.first?.position.exits == exits)
}

@Test func noTradesOnPartialHistoryMissingAnchorsOrGaps() {
    var bars = session()
    #expect(simulate([]).trades.isEmpty)
    #expect(simulate(Array(bars.dropFirst())).skipped == 1)
    #expect(simulate(Array(bars.dropLast())).skipped == 1)
    var missingOvernight = bars
    missingOvernight.remove(at: 50)
    #expect(simulate(missingOvernight).skipped == 1)
    bars.remove(at: 231)
    let gap = simulate(bars)
    #expect(gap.skipped == 1 && gap.trades.isEmpty && gap.open == nil)
    #expect(HullSimulation.supports(mes, .hour))
    #expect(HullSimulation.supports(mes, .fourHours))
    #expect(!HullSimulation.supports(mes, .day))
    #expect(HullSimulation.supports(Instrument.catalog[1], .five))
}

@Test func strategyLinesAndCalculationInputsAreIndependent() throws {
    let bars = session()
    let original = simulate(bars)
    let entry = try #require(original.trades.first?.position.entry)
    var inputs = StrategyIndicators(showHull: false, showVWAP: false)
    let hidden = HullSimulation(bars, instrument: mes, interval: .five, now: .distantFuture, indicators: inputs)
    #expect(hidden.overlays.isEmpty && hidden.trades.first?.position.entry == entry)
    #expect(hidden.trades.map(\.points) == original.trades.map(\.points))

    inputs.hull = HullSettings(length: 12, source: .high, rising: 0xff9800, falling: 0x673ab7)
    inputs.vwapSource = .hlc3
    inputs.vwapColor = 0xffca28
    let custom = HullSimulation(bars, instrument: mes, interval: .five, now: .distantFuture, indicators: inputs)
    #expect(custom.hull.values == inputs.hull.calculate(bars))
    #expect(custom.vwap.values.first! == bars[0].close + 0.25)
    #expect(custom.trades.first?.position.entry != entry)
    #expect(custom.overlays.isEmpty)
    inputs.showHull = true
    inputs.showVWAP = true
    let shown = HullSimulation(bars, instrument: mes, interval: .five, now: .distantFuture, indicators: inputs)
    #expect(shown.overlays.map(\.color) == [0x673ab7, 0xffca28])
    #expect(shown.overlays.first?.risingColor == 0xff9800)
    #expect(shown.trades.map(\.position.entry) == custom.trades.map(\.position.entry))
}

@Test @MainActor func simulationIsLocalToChartAndIndependentOfPresets() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let store = model.store
    #expect(!store.simulateHull && store.simulation == nil)
    store.simulateHull = true
    store.presets.current.hullSettings.length = 5
    store.presets.current.clear()
    #expect(store.simulation?.hull.title == "HMA 56")
    let request = store.requestID
    store.strategyIndicators.hull.length = 21
    store.strategyIndicators.hull.source = .high
    store.strategyIndicators.hull.rising = 0x123456
    store.strategyIndicators.showHull = false
    store.strategyIndicators.ema = nil
    store.strategyIndicators.vwapSource = .hlc3
    store.strategyIndicators.vwapColor = 0xff00ff
    #expect(store.requestID == request)
    #expect(store.simulation?.hull.title == "HMA 21")
    #expect(store.simulation?.overlays.map(\.color) == [0xff00ff])
    model.setLayout(.columns)
    #expect(!model.current.panes[1].store.simulateHull)
    #expect(model.current.panes[1].store.strategy == .adaptive)
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.store.simulateHull && restored.store.simulation != nil)
    #expect(restored.store.strategyIndicators == store.strategyIndicators)
    #expect(restored.store.simulation?.overlays.map(\.title) == ["SIM VWAP HLC3"])
    restored.store.select(mes, .fourHours)
    #expect(restored.store.simulation != nil)
    restored.store.select(mes, .day)
    #expect(restored.store.simulateHull && restored.store.simulation == nil)
    restored.store.select(mes, .five)
    #expect(restored.store.simulation != nil)
    restored.store.simulateHull = false
    #expect(restored.store.simulation == nil && restored.store.presets.current.hullSettings.length == 5)
}
