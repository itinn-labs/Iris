import Foundation
import Testing
@testable import Iris

private let mes = Instrument.catalog[0]

@Test @MainActor func displayZoneIsPersistentAndFollowsDaylightSaving() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    #expect(settings.timeZone(for: mes) == mes.zone)
    #expect(settings.timeZone(for: .catalog[1]) == Instrument.catalog[1].zone)
    settings.displayZone = "local"
    #expect(settings.timeZone(for: mes) == .current)
    settings.displayZone = "UTC"
    #expect(settings.timeZone(for: mes).secondsFromGMT() == 0)
    #expect(settings.zoneName(for: mes) == "UTC")
    settings.displayZone = "Europe/Bratislava"
    let restored = AppSettings(defaults: defaults)
    let zone = restored.timeZone(for: mes)
    #expect(restored.zoneName(for: mes) == "Bratislava")
    #expect(zone.secondsFromGMT(for: ISO8601DateFormatter().date(from: "2026-03-16T13:30:00Z")!) == 3600)
    #expect(zone.secondsFromGMT(for: ISO8601DateFormatter().date(from: "2026-04-01T13:30:00Z")!) == 7200)
    #expect(mes.zone.identifier == "America/Chicago")
}

@Test func comparisonUsesOnlySharedCompleteSessions() throws {
    let start = Int(ISO8601DateFormatter().date(from: "2026-01-04T23:00:00Z")!.timeIntervalSince1970)
    var minutes: [Candle] = []
    for day in 0..<5 {
        for minute in 0..<1380 {
            if day == 2 && minute == 1001 { continue }
            let price = 1000 + Double(abs(minute / 5 - 190)) * 0.25
            minutes.append(Candle(time: start + day * 86400 + minute * 60, open: price, high: price + 1,
                                  low: price - 0.25, close: price, volume: 1))
        }
    }
    // The first day cannot warm 15m Hull, the third has a gap and the fifth is in progress.
    let now = Date(timeIntervalSince1970: Double(start + 4 * 86400 + 1250 * 60))
    let comparison = try TimeframeComparison(minutes: minutes, instrument: mes,
                                              frames: [.five, .fifteen, .hour, .day], now: now)
    // 1h needs an additional warm-up day. Only Thursday remains.
    #expect(comparison.sessions == [start + 3 * 86400 + 930 * 60])
    let two = try TimeframeComparison(minutes: minutes, instrument: mes, frames: [.five, .fifteen], now: now)
    #expect(two.sessions == [1, 3].map { start + $0 * 86400 + 930 * 60 })
    let gross = try #require(two.ranked(cost: 0).first { $0.interval == .five })
    let net = try #require(two.ranked(cost: 1).first { $0.interval == .five })
    #expect(gross.count == 2 && gross.stats.net == 28)
    #expect(net.stats.net == 26 && net.recent == 26)
    #expect(comparison.ranked(cost: 1).count == 3)
    #expect(comparison.ranked(cost: 1).last?.count == 0)
    #expect(try TimeframeComparison(minutes: [], instrument: mes, frames: [.five, .hour], now: now).sessions.isEmpty)
}

@Test func favoriteComparisonMatchesReplayAndRepricesWithoutReload() throws {
    let now = ISO8601DateFormatter().date(from: "2026-03-16T21:15:00Z")!
    var demo = Demo(mes, .minute)
    let bars = demo.history(at: now, close: 6000, minimumCount: 35 * 1380)
    let custom = try #require(Interval(rawValue: "7m"))
    let comparison = try TimeframeComparison(minutes: bars, instrument: mes,
                                             frames: [.minute, custom, .hour, .fourHours, .day], now: now)
    #expect(comparison.sessions.count == 20)
    let rows = comparison.ranked(cost: 1)
    #expect(rows.count == 4)
    for (a, b) in zip(rows, rows.dropFirst()) {
        #expect(b.count == 0 || (a.count > 0 && a.stats.net >= b.stats.net))
    }
    var builder = BarBuilder(mes, custom, simulate: true)
    let replay = HullSimulation(builder.history(bars).candles, instrument: mes, interval: custom, now: now)
    let trades = comparison.sessions.flatMap { replay.trades[replay.sessionTrades[$0]!] }
    let row = try #require(rows.first { $0.interval == custom })
    #expect(row.stats.equity == HullSimulation.Results(trades, cost: 1).equity)
    let repriced = try #require(comparison.ranked(cost: 1.25).first { $0.interval == custom })
    #expect(repriced.stats.net == row.stats.net - Double(row.count) * 0.25)
}

@Test @MainActor func comparisonReusesHistoryWhenStrategyInputsChange() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let run = store.comparison
    let frames = [Interval.five, .fifteen]
    func compare() async throws -> TimeframeComparison {
        store.compare(frames)
        for _ in 0..<120 where run.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
        return try #require(run.result)
    }
    store.strategy = StrategyConfiguration() // Exercise custom VWAP input changes.
    let first = try await compare()
    let started = run.started
    store.strategyIndicators.showHull = false
    store.strategyIndicators.vwapColor = 0xabcdef
    #expect(run.result != nil && run.progress == nil)
    store.strategyIndicators.hull.length = 10
    #expect(run.result == nil)
    store.strategyIndicators.hull.source = .low
    store.strategyIndicators.vwapSource = .hlc3
    let updated = try await compare()
    #expect(run.started == started && updated.sessions == first.sessions)
    var demo = Demo(mes, .minute)
    let bars = demo.history(at: started, close: mes.demoPrice, minimumCount: 35 * 1380)
    let expected = try TimeframeComparison(minutes: bars, instrument: mes, frames: frames, now: started,
                                          indicators: store.strategyIndicators)
    #expect(updated.ranked(cost: 1).map(\.stats.equity) == expected.ranked(cost: 1).map(\.stats.equity))
    #expect(updated.ranked(cost: 1).map(\.stats.equity) != first.ranked(cost: 1).map(\.stats.equity))
    store.strategyIndicators.vwapSource = .close
    #expect(run.result == nil)
}

@Test @MainActor func comparisonCancellationAndIsolation() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let request = store.requestID
    store.compare([.hour, .day])
    #expect(store.comparison.error != nil && store.comparison.progress == nil)
    store.compare(Interval.defaults)
    #expect(store.comparison.progress != nil)
    #expect(store.requestID == request && !store.simulateHull)
    store.select(.catalog[1], .hour)
    try await Task.sleep(for: .milliseconds(350))
    #expect(store.comparison.progress == nil && store.comparison.result == nil)
    store.select(mes, .five)
    store.beginConnection()
    store.receive(BrokerEvent(kind: "ready"))
    store.compare([.minute, .five])
    #expect(store.comparison.error != nil && store.comparison.result == nil)
}
