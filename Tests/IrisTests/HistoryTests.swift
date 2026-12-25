import Foundation
import Testing
@testable import Iris

private func sample(_ stamp: Int, volume: Double = 10) -> Candle {
    Candle(time: stamp, open: 100, high: 102, low: 99, close: 101, volume: volume)
}

@MainActor private func waitForPage(_ store: MarketStore) async throws {
    for _ in 0..<500 {
        if !store.paging.busy { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("History page did not finish")
}

@MainActor private func fixture(_ defaults: UserDefaults, _ frame: Interval, _ bars: [Candle]) -> MarketStore {
    let store = MarketStore(defaults: defaults)
    store.beginConnection()
    store.select(.catalog[1], frame)
    store.receive(BrokerEvent(kind: "ready"))
    store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: bars))
    return store
}

@Test @MainActor func pagesRebuildEveryIntervalAndKeepLiveRevisions() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for interval in Interval.allCases + ["7m", "65m", "1439m"].compactMap(Interval.init(rawValue:)) {
        var builder = BarBuilder(.catalog[1], interval, simulate: false)
        let step = builder.source.seconds
        let bars = (0..<83).map { sample(1767704400 + $0 * step) }
        let store = fixture(defaults, interval, Array(bars[39...80]))
        defer { store.stop() }
        var calls = 0
        store.historySource = HistorySource(key: nil) { boundary in
            calls += 1
            #expect(boundary == bars[39])
            return Array(bars[0...38].reversed()) + [bars[38], sample(boundary.time, volume: 999)]
        }
        let request = store.requestID
        store.loadOlder()
        store.loadOlder()
        let live = sample(bars[81].time, volume: 105)
        for bar in [bars[81], live] { store.receive(BrokerEvent(id: request, kind: "bar", bars: [bar])) }
        try await waitForPage(store)
        #expect(calls == 1 && store.requestID == request && store.paging == .ready)
        #expect(store.series.candles == builder.history(Array(bars[0...80]) + [live]).candles)
        store.receive(BrokerEvent(id: request, kind: "bar", bars: [bars[82]]))
        #expect(store.series.candles == builder.history(Array(bars[0...80]) + [live, bars[82]]).candles)
    }
}

@Test @MainActor func premarketOnlyHistoryFetchesAPreviousRegularSession() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let early = sample(1767690000) // Tuesday at 04:00 in New York
    let previous = sample(early.time - 18 * 3600)
    let store = fixture(defaults, .minute, [early])
    defer { store.stop() }
    store.historySource = HistorySource(key: nil) { _ in [previous] }
    store.chartHours = .regular
    try await waitForPage(store)
    #expect(store.chartBars.displayed == [previous])
    #expect(store.series.candles == [previous, early])
}

@Test(arguments: [false, true]) @MainActor func zoomingDuringADailyPageFillsTheRequestedWidth(signalOnly: Bool) async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    store.signalOnly = signalOnly
    store.beginConnection()
    store.select(.catalog[0], .day)
    store.receive(BrokerEvent(kind: "ready"))
    let current = MESRoll(at: 1797642000, daily: true)
    let first = current.slice([sample(current.start)])
    store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: first))
    var requests = 0
    store.historySource = HistorySource(key: nil) { boundary in
        requests += 1
        guard requests <= 4 else { Issue.record("Requested history beyond the required candles"); return [] }
        let quarter = MESRoll(at: boundary.time - 1, daily: true)
        return quarter.slice([sample(quarter.start)])
    }
    store.loadOlder(minimumBars: 2)
    store.loadOlder(minimumBars: 5)
    try await waitForPage(store)
    #expect(requests == 4 && store.paging == .ready)
    #expect(store.series.candles.map(\.mesExpiry) == [202603, 202606, 202609, 202612, 202703])
}

@Test @MainActor func historicalCacheReusesOverlapsAndExpires() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = HistoryCache(directory: root)
    func key(_ provider: String = "fixture", _ symbol: String = "MES", _ contract: String = "H7",
             _ interval: Interval = .hour) -> HistorySource.Key {
        HistorySource.Key(provider: provider, listing: symbol, contract: contract, interval: interval)
    }
    let bars = (1...6).map { sample(3600 * $0) }
    var calls = 0
    let source = HistorySource(key: key()) { _ in
        calls += 1
        return bars
    }
    let loaded = try await source.page(before: bars[5], cache: cache)
    #expect(loaded == Array(bars.prefix(5)))
    let reopened = HistoryCache(directory: root)
    let cached = try await source.page(before: bars[4], cache: reopened)
    #expect(cached == Array(bars.prefix(4)) && calls == 1)
    for other in [key("another"), key("fixture", "QQQ"), key("fixture", "MES", "Z6"),
                  key("fixture", "MES", "H7", .minute)] {
        #expect(await cache.read(other, before: bars[4].time) == nil)
    }
    #expect(await cache.read(key(), before: bars[5].time + 1) == nil)
    let file = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
    try Data("damaged".utf8).write(to: file)
    _ = try await source.page(before: bars[5], cache: cache)
    #expect(calls == 2)
    try JSONEncoder().encode(Array(bars.dropFirst())).write(to: file)
    _ = try await source.page(before: bars[5], cache: cache)
    #expect(calls == 3)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -29 * 86400)], ofItemAtPath: file.path)
    #expect(await cache.read(key(), before: bars[5].time) == loaded)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -31 * 86400)], ofItemAtPath: file.path)
    #expect(await cache.read(key(), before: bars[5].time) == nil)
}

@Test func historyMaintenanceOnlyRemovesOwnedPageFiles() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    let cache = HistoryCache(directory: root)
    let key = HistorySource.Key(provider: "fixture", listing: "MES", contract: "lead", interval: .minute)
    await cache.write([sample(60)], for: key, before: 120)
    let oldPage = root.appendingPathComponent(key.prefix + "60.120")
    let unrelated = root.appendingPathComponent("notes.txt")
    let folder = root.appendingPathComponent(key.prefix + "180.240")
    try Data().write(to: unrelated)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    for file in [oldPage, unrelated] {
        try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -31 * 86400)], ofItemAtPath: file.path)
    }
    await cache.write([sample(300)], for: key, before: 360)
    #expect(!files.fileExists(atPath: oldPage.path))
    #expect(files.fileExists(atPath: unrelated.path))
    await cache.clear(key)
    #expect(await cache.read(key, before: 360) == nil)
    #expect(files.fileExists(atPath: folder.path))
}

@Test func incrementalCachePreservesUncoveredHistoryAndExpiresFragments() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    let cache = HistoryCache(directory: root)
    let key = HistorySource.Key(provider: "fixture", listing: "MES", contract: "lead", interval: .minute)
    let bars = (0..<11).map { sample(1797613200 + $0 * 60) }
    await cache.write(Array(bars[0..<7]), for: key, before: bars[7].time)
    let original = try #require(files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
    let prior = Date(timeIntervalSinceNow: -12 * 86400)
    try files.setAttributes([.modificationDate: prior], ofItemAtPath: original.path)
    let corrected = sample(bars[4].time, volume: 235)
    await cache.write([bars[3], corrected, bars[5]], for: key, before: bars[6].time)
    #expect(await cache.read(key, before: bars[7].time) == [bars[6]])
    #expect(await cache.read(key, before: bars[6].time) == [bars[3], corrected, bars[5]])
    #expect(await cache.read(key, before: bars[3].time) == Array(bars.prefix(3)))
    let fragments = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
    let old = try fragments.filter { abs(try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!.timeIntervalSince(prior)) < 1 }
    #expect(old.count == 2)
    await cache.write(Array(bars[..<8]), for: key, before: bars[8].time)
    await cache.closed(bars[8], for: key, before: bars[9].time)
    await cache.closed(bars[9], for: key, before: bars[10].time)
    #expect(await cache.read(key, before: bars[10].time) == Array(bars[..<10]))
    #expect(try files.contentsOfDirectory(atPath: root.path).count == 1)
    await cache.closed(bars[10], for: key, before: bars[10].time + 180)
    #expect(await cache.read(key, before: bars[10].time + 60) == bars)
    #expect(await cache.read(key, before: bars[10].time + 180) == nil)
}

@Test func holidayAndWeekendRefreshReachesPreviousSession() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = HistoryCache(directory: root)
    let friday = 1797613200 // Friday 11:00 Chicago
    let sunday = friday + 54 * 3600 // Sunday 17:00 Chicago
    for symbol in [Instrument.catalog[0], .catalog[1]] {
        let key = HistorySource.Key(provider: "fixture", listing: symbol.id, contract: symbol.id, interval: .minute)
        #expect(await cache.overlapDays(key, instrument: symbol, until: friday, limit: 3) == nil)
        await cache.write([sample(friday - 60)], for: key, before: friday)
        #expect(await cache.overlapDays(key, instrument: symbol, until: friday + 60, limit: 3) == 1)
        #expect(await cache.overlapDays(key, instrument: symbol, until: sunday - 1, limit: 3) == 1)
        #expect(await cache.overlapDays(key, instrument: symbol, until: sunday, limit: 3) == (symbol.isFuture ? 2 : 1))
        #expect(await cache.overlapDays(key, instrument: symbol, until: friday + 3 * 86400, limit: 3) == 2)
        #expect(await cache.overlapDays(key, instrument: symbol, until: friday + 14 * 86400, limit: 3) == nil)
    }
}

@Test @MainActor func refreshReplacesOnlyClosedBarsAndFailureKeepsTheChart() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let bars = (1...9).map { sample(1767704400 + 3600 * $0) }
    let store = fixture(defaults, .hour, bars)
    defer { store.stop() }
    let id = store.requestID
    store.historySource = HistorySource(key: nil) { boundary in
        if boundary == bars.last { return [sample(bars[7].time, volume: 50)] }
        throw HistoryError(message: "Test error")
    }
    store.loadOlder(reload: true)
    try await waitForPage(store)
    #expect(store.paging == .failed("Test error", reload: true))
    #expect(store.series.candles == bars)
    store.historySource = HistorySource(key: nil) { boundary in
        bars.filter { $0.time < boundary.time }.suffix(3).map { sample($0.time, volume: 50) }
    }
    store.loadOlder(reload: true)
    let last = sample(bars[8].time, volume: 87)
    store.receive(BrokerEvent(id: id, kind: "bar", bars: [last]))
    try await waitForPage(store)
    #expect(store.series.candles.map(\.time) == bars.map(\.time))
    #expect(store.series.candles.last == last && store.series.candles.dropLast().allSatisfy { $0.volume == 50 })
    #expect(store.requestID == id)
    store.loadOlder()
    try await waitForPage(store)
    #expect(store.paging == .end)
}

@Test @MainActor func switchedChartDiscardsOutstandingHistory() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = fixture(defaults, .hour, [sample(1767704400)])
    defer { store.stop() }
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    store.historySource = HistorySource(key: nil) { first in
        continuation.yield()
        try? await Task.sleep(for: .seconds(2))
        return [sample(first.time - 3600)]
    }
    store.loadOlder()
    for await _ in stream { break }
    store.select(.catalog[2], .minute)
    let newer = sample(1767708000)
    store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: [newer]))
    try await Task.sleep(for: .milliseconds(20))
    #expect(store.paging == .ready && store.series.candles == [newer])
}

@Test @MainActor func offlinePagesJoinAtTheOpenAndKeepTradingDates() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    for frame in [Interval.minute, .hour, .fourHours, .day, Interval(rawValue: "7m")!] {
        store.select(.catalog[0], frame)
        let first = try #require(store.series.candles.first)
        let count = store.series.candles.count
        store.loadOlder()
        try await waitForPage(store)
        let updated = store.series.candles
        #expect(updated.count > count)
        #expect(zip(updated, updated.dropFirst()).allSatisfy { $0.time < $1.time })
        let join = try #require(updated.firstIndex(where: { $0.time == first.time }))
        if frame != Interval(rawValue: "7m") {
            #expect(updated[join - 1].close == first.open)
        }
    }
}

@Test @MainActor func cachedPreviewIsNeverALiveQuoteAndYieldsToFreshHistory() async throws {
    let suite = UUID().uuidString
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = MarketStore(defaults: defaults)
    defer {
        store.stop()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
    let key = HistorySource.Key(provider: "fixture", listing: "QQQ", contract: "QQQ", interval: .minute)
    let now = Int(Date.now.timeIntervalSince1970)
    let cached = [sample(now - 120), sample(now - 60)]
    store.historyCache = HistoryCache(directory: root)
    await store.historyCache.write(cached, for: key, before: now)
    // A subsequently downloaded scroll page is older than the preview.
    await store.historyCache.write([sample(now - 180)], for: key, before: now - 120)
    store.beginConnection()
    store.select(.catalog[1], .minute)
    store.historySource = HistorySource(key: key) { _ in Issue.record("Unexpected paging"); return [] }
    for _ in 0..<100 where !store.showingCache { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.series.candles == cached && store.showingCache)
    #expect(store.status(at: .now) == "Cached · Connecting…")
    store.receive(BrokerEvent(kind: "ready"))
    #expect(!store.canLoadOlder && store.forwardBars == nil && store.practiceQuote(at: .now) == nil)
    #expect(store.menuBarQuote(at: .now).price == nil)
    let later = Date.now.addingTimeInterval(30)
    #expect(store.status(at: later).contains("Cached · Still loading"))
    #expect(store.history(at: later) == "Waiting")
    let live = [sample(now - 60, volume: 420), sample(now, volume: 2)]
    store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: live))
    #expect(!store.showingCache && store.canLoadOlder && store.series.candles == live)
    for _ in 0..<100 {
        if await store.historyCache.read(key) == [live[0]] { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await store.historyCache.read(key) == [live[0]])
    store.select(.catalog[2], .minute)
    #expect(!store.showingCache && store.series.candles.isEmpty)
}

@Test @MainActor func waveTrendBackfillsSessionsWithoutReplacingLiveUpdates() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let mes = Instrument.catalog[0]
    for frame in [Interval.minute, .five] {
        var plan = BarBuilder(mes, frame, simulate: false)
        plan.waveTrend = true
        #expect(plan.days == nil && plan.waveSessions == 16)
        var indicators = Indicators()
        indicators.waveTrend = true
        let store = MarketStore(defaults: defaults, chart: ChartSetup(symbol: "MES", interval: frame, indicators: indicators))
        defer { store.stop() }
        // The evening open and the following cash session count as one day.
        let open = 1797202800
        let bars = (0..<18).flatMap { day in
            [sample(open + day * 86400), sample(open + day * 86400 + 18 * 3600)]
        }
        store.beginConnection()
        var pages = 0
        store.historySource = HistorySource(key: nil) { first in
            pages += 1
            return Array(bars.filter { $0.time < first.time }.suffix(12))
        }
        store.receive(BrokerEvent(kind: "ready"))
        let request = store.requestID
        store.receive(BrokerEvent(id: request, kind: "history", bars: Array(bars.suffix(2))))
        #expect(store.wavePending && store.paging.busy && store.series.candles.count == 2)
        let revised = sample(bars.last!.time, volume: 123)
        store.receive(BrokerEvent(id: request, kind: "bar", bars: [revised]))
        try await waitForPage(store)
        #expect(pages == 3 && !store.wavePending && store.requestID == request)
        #expect(store.series.candles == Array(bars.suffix(32).dropLast()) + [revised])
        store.presets.current.waveTrend = false
        store.presets.current.waveTrend = true
        #expect(!store.wavePending && store.paging == .ready && store.requestID == request)
    }
}

@Test @MainActor func waveHistoryCanFinishOnANewSessionAfterPagingEnds() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = 1767704400
    let bars = (0..<15).map { sample(first + $0 * 86400) }
    let store = fixture(defaults, .minute, bars)
    defer { store.stop() }
    store.historySource = HistorySource(key: nil) { _ in [] }
    store.presets.current.waveTrend = true
    try await waitForPage(store)
    #expect(store.paging == .end && store.requiredWaveSessions == 16)
    let next = sample(first + 15 * 86400)
    store.receive(BrokerEvent(id: store.requestID, kind: "bar", bars: [next]))
    #expect(!store.wavePending && store.series.candles == bars + [next])
}

@Test @MainActor func waveToggleReusesSubscriptionAndRecoversFromPageError() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let latest = sample(1767704400)
    let store = fixture(defaults, .minute, [latest])
    defer { store.stop() }
    let request = store.requestID
    store.historySource = HistorySource(key: nil) { _ in throw HistoryError(message: "Test failure") }
    store.presets.current.waveTrend = true
    try await waitForPage(store)
    #expect(store.wavePending && store.series.candles == [latest])
    #expect(store.paging == .failed("Test failure", reload: false))
    store.historySource = HistorySource(key: nil) { first in
        (1...15).map { sample(first.time - 86400 * $0) }
    }
    store.cancelHistory()
    store.loadOlder()
    try await waitForPage(store)
    #expect(store.requestID == request && store.series.candles.count == 16 && !store.wavePending)
}

@Test @MainActor func waveHistoryUsesOnlyContiguousCachePagesAndKeepsNewerBars() async throws {
    let suite = UUID().uuidString
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let defaults = try #require(UserDefaults(suiteName: suite))
    let key = HistorySource.Key(provider: "fixture", listing: "QQQ", contract: "QQQ", interval: .five)
    let cache = HistoryCache(directory: root)
    var config = Indicators()
    config.waveTrend = true
    let store = MarketStore(defaults: defaults, chart: ChartSetup(symbol: "QQQ", interval: .five, indicators: config))
    defer {
        store.stop()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
    let bars = (0..<16).map { sample(1767704400 + $0 * 86400) }
    // Older coverage stops before bar 8. The provider must fill the gap up to bar 11.
    await cache.write(Array(bars[..<8]), for: key, before: bars[8].time)
    await cache.write(Array(bars[11..<15]), for: key, before: bars[15].time)
    store.historyCache = cache
    var requests = 0
    for _ in 0..<2 {
        store.beginConnection()
        store.historySource = HistorySource(key: key) { first in
            requests += 1
            #expect(first == bars[11])
            return Array(bars[8..<12])
        }
        store.receive(BrokerEvent(kind: "ready"))
        let fresh = [sample(bars[14].time, volume: 44), bars[15]]
        store.receive(BrokerEvent(id: store.requestID, kind: "history", bars: fresh))
        try await waitForPage(store)
        #expect(requests == 1 && !store.wavePending && !store.showingCache)
        #expect(store.series.candles == Array(bars[..<14]) + fresh)
    }
}
