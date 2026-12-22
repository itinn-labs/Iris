import Foundation
import Testing
@testable import Iris

@Test func researchCalendarMatchesAllEightLeadContracts() {
    let study = ComparisonPeriod(choice: .study)
    let quarters = study.quarters
    #expect(quarters.map(\.expiry) == ["202503", "202506", "202509", "202512", "202603", "202606", "202609", "202612"])
    #expect(quarters.map(\.days.count) == [49, 63, 61, 63, 60, 63, 62, 63])
    #expect(Set(quarters.flatMap(\.days)).count == 484)
    #expect(quarters.first?.before == 1742155200)
    #expect(quarters.last?.before == Int(MESQuarter.date(20261216).timeIntervalSince1970) + 72000)
    let aroundRoll = ComparisonPeriod(choice: .custom, from: MESQuarter.date(20250314), through: MESQuarter.date(20250317))
    #expect(aroundRoll.quarters.map(\.days.count) == [1, 1])
    let holiday = ComparisonPeriod(choice: .custom, from: MESQuarter.date(20251127), through: MESQuarter.date(20251130))
    #expect(holiday.quarters.isEmpty)
    func source(_ intervals: [Interval]) -> Interval {
        study.source(for: intervals.map { StrategyTrial(interval: $0, strategy: StrategyConfiguration()) })
    }
    #expect(source([.fifteen, .hour, .fourHours]) == .fifteen)
    #expect(source([.five, .fifteen, .hour]) == .five)
    #expect(source([Interval(rawValue: "7m")!, .hour]) == .minute)
}

@Test func researchWarmsEachContractSeparatelyAndIncludesOnlyCommonDates() throws {
    let mes = Instrument.catalog[0]
    let start = Int(ISO8601DateFormatter().date(from: "2025-03-16T22:00:00Z")!.timeIntervalSince1970)
    let all = (0..<(5 * 92)).map { i in
        let price = 100.0 + Double(i % 12)
        return Candle(time: start + (i / 92) * 86400 + (i % 92) * 900, open: price, high: price + 1,
                      low: price - 1, close: price, volume: 1)
    }
    let opens = (0..<5).map { start + 930 * 60 + $0 * 86400 }
    let first = TimeframeComparison.History(bars: all, days: [opens[1] / 86400])
    let second = TimeframeComparison.History(bars: Array(all.dropFirst(2 * 92)), days: Set(opens.dropFirst(2).map { $0 / 86400 }))
    let trials = [Interval.fifteen, .thirty].map { StrategyTrial(interval: $0, strategy: StrategyConfiguration()) }
    let result = try TimeframeComparison(history: [first, second], source: .fifteen, instrument: mes,
                                         trials: trials, now: .distantFuture, latest: nil)
    #expect(result.sessions == [opens[1], opens[3], opens[4]])
    var missing = all
    missing.remove(at: 3 * 92 + 68)
    let partial = TimeframeComparison.History(bars: missing, days: second.days)
    let fewer = try TimeframeComparison(history: [first, partial], source: .fifteen, instrument: mes,
                                        trials: trials, now: .distantFuture, latest: nil)
    #expect(fewer.sessions == [opens[1], opens[2], opens[4]])
}

@Test @MainActor func researchAndRecentPeriodsUseIndependentSnapshots() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    store.select(.catalog[0], .fifteen)
    let run = store.comparison
    let names = StrategyConfiguration.builtIns.map(\.name)
    func finish() async throws -> TimeframeComparison {
        for _ in 0..<400 where run.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
        return try #require(run.result)
    }
    run.period.choice = .study
    store.comparePresets(names)
    let full = try await finish()
    #expect(full.sessions.count == 484 && full.ranked(cost: 1).count == names.count)
    #expect(full.sessions.map { $0 / 86400 } == MESQuarter.study.flatMap { $0.days.sorted() })
    let request = store.requestID
    run.period = ComparisonPeriod(choice: .custom, from: MESQuarter.date(20250317), through: MESQuarter.date(20250613))
    store.comparePresets(names)
    let subset = try await finish()
    #expect(subset.sessions == Array(full.sessions.dropFirst(49).prefix(63)))
    #expect(run.activePeriod == run.period && store.requestID == request)
    store.comparePresets(names, favorites: [.fifteen, .hour])
    let combined = try await finish()
    #expect(combined.ranked(cost: 1).count == names.count * 2 && combined.sessions == subset.sessions)
    for row in subset.ranked(cost: 1) {
        #expect(combined.ranked(cost: 1).first { $0.trial == row.trial }?.stats.equity == row.stats.equity)
    }
    run.period = ComparisonPeriod(choice: .custom, from: MESQuarter.date(20251127), through: MESQuarter.date(20251130))
    store.comparePresets(names)
    #expect(run.result == nil && run.progress == nil && run.error != nil)
    run.period.choice = .five
    store.compare([.five, .fifteen])
    let recent = try await finish()
    #expect(recent.sessions.count == 5 && run.source == .minute)
    run.period.choice = .twenty
    store.comparePresets(names)
    let usual = try await finish()
    #expect(usual.sessions.count == 20 && run.activePeriod.choice == .twenty)
}
