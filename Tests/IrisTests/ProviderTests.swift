import SwiftUI
import Testing
@testable import Iris

private let qqq = Instrument.catalog[1], mes = Instrument.catalog[0]
private let payload = Data(#"{"s":"ok","t":[1767709800,1767710100],"o":[99,100],"h":[104,105],"l":[98,99],"c":[100,104],"v":[12,18]}"#.utf8)
private let csvHeader = "time,open,high,low,close,volume\n"

@MainActor private func waitForHistory(_ store: MarketStore) async throws {
    for _ in 0..<500 {
        if store.history(at: .now) != "Waiting", !store.paging.busy { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("History didn't finish")
}

@Test func csvDatesOrderingAndValidation() throws {
    let file = "\u{feff}Date,High,Open,Close,Low,Volume\r\n2026-03-09,104,99,100,98,12\r\n2026-03-06,101,97,99,97,10\r\n"
    let bars = try CandleCSV.parse(file, instrument: qqq, interval: .day)
    #expect(bars.count == 2 && bars.first?.open == 97 && bars.last?.close == 100)
    #expect(bars[1].time - bars[0].time == 71 * 3600)
    let split = try CandleCSV.parse("Date,Time,Open,High,Low,Close\n2026-03-09,09:30,99,104,98,100", instrument: qqq, interval: .five)
    #expect(split.first?.time == bars[1].time + 570 * 60)
    let daily = try CandleCSV.parse(csvHeader + "2026-03-09T00:00:00.000Z,99,104,98,100,12", instrument: qqq, interval: .day)
    #expect(daily.last == bars.last)
    for date in ["2026-03-09 09:30", "2026-03-09T13:30:00Z", "2026-03-09T09:30:00-04:00"] {
        let row = try CandleCSV.parse("timestamp,open,high,low,close\n\"\(date)\",99,104,98,100", instrument: qqq, interval: .five)
        #expect(row.first?.time == bars[1].time + 570 * 60 && row.first?.volume == 0)
    }
    for bad in ["", "not a csv", csvHeader, csvHeader + "2026-02-31,1,1,1,1,1",
                csvHeader + "2026-03-09,1,0,1,1,1", csvHeader + "2026-03-09,1,1,1,1,-1",
                csvHeader + "2026-03-09,1,1,1,1,1\n2026-03-09,1,1,1,1,1",
                csvHeader + "2026-03-10,NaN,1,1,1,1"] {
        #expect(throws: HistoryError.self) { try CandleCSV.parse(bad, instrument: qqq, interval: .day) }
    }
}

@Test func marketDataRejectsBadResponses() throws {
    for code in [401,402,403,429,500] {
        #expect(throws: HistoryError.self) { try MarketDataAPI.decode(payload, status: code, before: nil) }
    }
    for raw in [#"{"s":"ok","t":[100],"o":[],"c":[],"h":[],"l":[],"v":[]}"#,
                #"{"s":"error","errmsg":"sensitive vendor response"}"#, "not json"] {
        #expect(throws: HistoryError.self) { try MarketDataAPI.decode(Data(raw.utf8), status: 200, before: nil) }
    }
    #expect(try MarketDataAPI.decode(Data(#"{"s":"no_data"}"#.utf8), status: 200, before: nil).isEmpty)
    #expect(try MarketDataAPI.decode(payload, status: 203, before: 1767710100).count == 1)
}

private let testBalance = MarketResponse(Data(), 200, credits: CreditWindow(limit: 100, remaining: 100, reset: .distantFuture))

@Test(arguments: [nil, MarketResponse(Data(), 200), MarketResponse(Data(), 203,
    credits: CreditWindow(limit: 100, remaining: 100, reset: .distantPast))])
@MainActor func missingBalanceOnRecheckStopsSpending(_ response: MarketResponse?) async throws {
    let api = MarketDataAPI(key: { "test" }) { request in
        #expect(request.url?.path == "/user")
        guard let response else { throw URLError(.timedOut) }
        return response
    }
    api.credits.finish(0, response: testBalance)
    await #expect(throws: HistoryError.self) { try await api.checkBalance(for: 0, force: true) }
    #expect(api.credits.balance(at: .now) == nil)
    await #expect(throws: HistoryError.self) { _ = try await api.prices(["QQQ"], extended: false) }
    #expect(api.credits.pending == 0)
}

@Test @MainActor func simultaneousPriceRequestWaitsForBalanceRecheck() async throws {
    actor Check {
        var checking = false
        func respond(_ request: URLRequest) async throws -> MarketResponse {
            #expect(request.url?.path == "/user")
            checking = true
            try await Task.sleep(for: .milliseconds(50))
            return MarketResponse(Data(), 200, credits: CreditWindow(limit: 100, remaining: 10, reset: .distantFuture))
        }
    }
    let check = Check()
    let api = MarketDataAPI(key: { "test" }) { try await check.respond($0) }
    api.credits.finish(0, response: testBalance)
    let balance = Task { try await api.checkBalance(for: 0, force: true) }
    for _ in 0..<100 where await !check.checking { try await Task.sleep(for: .milliseconds(1)) }
    try #require(await check.checking)
    await #expect(throws: HistoryError.self) { _ = try await api.prices(["QQQ"], extended: false) }
    try await balance.value
    #expect(api.credits.window?.remaining == 10 && api.credits.pending == 0)
}

@Test func outdatedRefreshCannotReplaceRecentCandleCache() async throws {
    actor Snapshots {
        var calls = 0
        func next() -> MarketResponse {
            calls += 1
            let older = Data(#"{"s":"ok","t":[1767709800],"o":[99],"h":[104],"l":[98],"c":[100],"v":[12]}"#.utf8)
            return MarketResponse(calls == 1 ? payload : older, 203)
        }
    }
    let snapshots = Snapshots()
    let api = MarketDataAPI(key: { "test" }) { request in
        if request.url?.path == "/user" { return testBalance }
        return await snapshots.next()
    }
    let fresh = try await api.candles(qqq, resolution: .five, before: nil, refresh: false)
    await #expect(throws: HistoryError.self) {
        _ = try await api.candles(qqq, resolution: .five, before: nil, refresh: true)
    }
    let reopened = try await api.candles(qqq, resolution: .five, before: nil, refresh: false)
    #expect(reopened == fresh)
    #expect(await snapshots.calls == 2)
}

private actor Recorder {
    var urls = [URL]()
    func respond(_ request: URLRequest) async throws -> MarketResponse {
        let url = try #require(request.url)
        #expect(url.host == "api.marketdata.app" && !url.absoluteString.contains("fixture-key"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        #expect(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Iris-macOS/") == true)
        if url.path == "/user" { return testBalance }
        urls.append(url)
        try await Task.sleep(for: .milliseconds(20))
        if url.query?.contains("to=") == true {
            return MarketResponse(Data(#"{"s":"ok","t":[1767709500],"o":[98],"h":[99],"l":[97],"c":[98],"v":[10]}"#.utf8), 200)
        }
        return MarketResponse(payload, 200)
    }
}

@Test func marketDataSharesPagesAndHonorsExplicitRefresh() async throws {
    let recorder = Recorder()
    let api = MarketDataAPI(key: { "fixture-key" }, transport: { try await recorder.respond($0) })
    async let a = api.candles(qqq, resolution: .five, before: nil, refresh: false)
    async let b = api.candles(qqq, resolution: .five, before: nil, refresh: false)
    let pair = try await (a,b)
    #expect(pair.0 == pair.1 && pair.0.last?.close == 104)
    _ = try await api.candles(qqq, resolution: .five, before: nil, refresh: false)
    #expect(await recorder.urls.count == 1)
    _ = try await api.candles(qqq, resolution: .five, before: nil, refresh: true)
    _ = try await api.candles(qqq, resolution: .day, before: 1767709800, refresh: false)
    let urls = await recorder.urls
    #expect(urls.count == 3)
    #expect(urls[0].path.contains("/candles/5/QQQ") && urls[0].query?.contains("postmarket=true") == true)
    #expect(urls[2].path.contains("/candles/D/QQQ") && urls[2].query?.contains("to=1767709799") == true)
    await #expect(throws: HistoryError.self) { try await api.candles(mes, resolution: .day, before: nil, refresh: false) }
}

@Test @MainActor func providerRoutingKeepsMESAndHistorySeparate() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let recorder = Recorder()
    let api = MarketDataAPI(key: { "fixture-key" }, transport: { try await recorder.respond($0) })
    let providers = DataProviders(defaults: defaults, api: api)
    let model = StudioModel(defaults: defaults, providers: providers) { _,_,_ in }
    defer { model.stop() }
    model.setLayout(.columns)
    let root = URL.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: root) }
    for pane in model.current.active { pane.store.historyCache = HistoryCache(directory: root) }
    model.connect(host: .tws, port: 7496)
    model.receive(BrokerEvent(kind: "ready"))
    let left = model.store, right = model.current.panes[1].store
    let request = left.requestID
    providers.setUS(.marketData)
    #expect(left.requestID == request && left.source == .connected)
    let vw = try #require(Instrument.find("IBIS:VOW3"))
    #expect(providers.provider(for: vw) == .automatic)
    right.select(qqq, .five)
    try await waitForHistory(right)
    #expect(right.source == .historical && right.price == 104)
    #expect(right.status(at: .now).contains("Delayed") && right.menuBarQuote(at: .now).status == "History")
    let candle = try #require(right.timestamp)
    #expect(right.freshnessNote(at: .now)?.contains(candle.formatted(date: .abbreviated, time: .standard)) == true)
    #expect(right.forwardBars == nil && right.practiceQuote(at: .now) == nil && right.candleSecondsLeft(at: .now) == nil)
    right.presets.current.waveTrend = true
    #expect(right.wavePending && !right.paging.busy)
    right.loadOlder()
    try await waitForHistory(right)
    #expect(right.series.candles.count == 3 && right.series.candles.first?.close == 98)
    #expect(await recorder.urls.count == 2)
    right.presets.current.waveTrend = false
    let beforeRefresh = right.series.candles
    await model.marketRefresh.run([right], providers: providers, manual: true)
    #expect(right.series.candles == beforeRefresh && right.canLoadOlder)
    model.receive(BrokerEvent(id: right.requestID, kind: "last", value: 999))
    #expect(right.price == 104)
    right.select(mes, .five)
    #expect(right.source == .connected && right.price == nil)
    right.select(qqq, .minute)
    right.select(mes, .minute)
    try await Task.sleep(for: .milliseconds(60))
    #expect(right.source == .connected && right.price == nil)
    right.select(qqq, .five)
    try await waitForHistory(right)
    model.disconnect()
    #expect(left.source == .offline && right.source == .historical && right.price == 104)
    let saved = right.requestID
    providers.set(.demo, for: vw)
    model.connect(host: .tws, port: 7496)
    model.receive(BrokerEvent(kind: "ready"))
    #expect(right.requestID == saved && right.canLoadOlder && right.price == 104)
    #expect(left.source == .connected && right.connection == .connected)
    right.select(qqq, .fourHours)
    try await waitForHistory(right)
    let url = await recorder.urls.last
    #expect(url?.path.contains("/candles/60/QQQ") == true)
    providers.set(.demo, for: qqq)
    #expect(right.source == .demo && right.practiceQuote(at: .now)?.source == .demo)
    let restored = DataProviders(defaults: defaults)
    #expect(restored.us == .marketData && restored.provider(for: qqq) == .demo)
    #expect(restored.provider(for: mes) == .automatic)
    #expect(!defaults.dictionaryRepresentation().description.contains("fixture-key"))
}

@Test @MainActor func providerCSVSurvivesRestartAndNeverSuppliesLiveFills() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let root = URL.temporaryDirectory.appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("input.csv")
    try (csvHeader + "2026-03-09 09:30,101,102,100,101,12\n2026-03-09 09:35,101,104,100,103,10")
        .write(to: url, atomically: true, encoding: .utf8)
    let providers = DataProviders(defaults: defaults, directory: root)
    let model = StudioModel(defaults: defaults, providers: providers)
    defer { model.stop() }
    model.store.select(qqq, .fifteen)
    try await providers.importCSV(url, instrument: qqq, interval: .five)
    try await waitForHistory(model.store)
    #expect(model.store.source == .historical && model.store.provider == .csv)
    #expect(model.store.series.candles.count == 1 && model.store.series.candles.first?.volume == 22)
    try "invalid".write(to: url, atomically: true, encoding: .utf8)
    await #expect(throws: HistoryError.self) { try await providers.importCSV(url, instrument: qqq, interval: .five) }
    try FileManager.default.removeItem(at: url)
    let restored = StudioModel(defaults: defaults, providers: DataProviders(defaults: defaults, directory: root))
    defer { restored.stop() }
    try await waitForHistory(restored.store)
    #expect(restored.store.price == 103 && restored.store.forwardBars == nil && restored.store.practiceQuote(at: .now) == nil)
    restored.store.select(qqq,.minute)
    try await waitForHistory(restored.store)
    #expect(restored.store.price == nil && restored.store.history(at: .now).contains("5m"))
    restored.store.select(qqq,.month)
    try await waitForHistory(restored.store)
    #expect(restored.store.price == 103 && restored.store.series.candles.first?.volume == 22)
    try restored.providers.removeCSV(for: qqq)
    #expect(restored.store.source == .demo)
    #expect(restored.providers.imports.isEmpty)
}

@Test @MainActor func providerCSVComparisonReadsOnlyImportedSessions() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let root = URL.temporaryDirectory.appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("trial.csv")
    let providers = DataProviders(defaults: defaults, directory: root)
    let model = StudioModel(defaults: defaults, providers: providers)
    defer { model.stop() }
    var demo = Demo(qqq, .five)
    let end = Date(timeIntervalSince1970: 1759955400)
    let bars = demo.history(at: end, close: 475, minimumCount: 9500)
    let rows = bars.map { "\($0.time),\($0.open),\($0.high),\($0.low),\($0.close),\($0.volume)" }
    try (csvHeader + rows.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
    try await providers.importCSV(url, instrument: qqq, interval: .five)
    let store = model.store
    store.select(qqq, .five)
    try await waitForHistory(store)
    #expect(store.previousClose != nil)
    store.compare([.five, .fifteen])
    for _ in 0..<500 where store.comparison.progress != nil { try await Task.sleep(for: .milliseconds(10)) }
    let result = try #require(store.comparison.result)
    #expect(result.sessions.count == 20 && result.sessions.allSatisfy { $0 < Int(end.timeIntervalSince1970) })
    store.compare([.minute, .five])
    #expect(store.comparison.error?.contains("finer CSV") == true && store.comparison.result == nil)
}

@Test @MainActor func marketDataFailsClosedAndRetainsLastSnapshotOnNetworkError() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = StudioModel(defaults: defaults)
    first.providers.setUS(.marketData)
    first.store.select(qqq, .five)
    try await waitForHistory(first.store)
    #expect(first.store.source == .historical && first.store.price == nil)
    #expect(first.store.history(at: .now).contains("token"))
    first.stop()
    actor Retry {
        var calls = 0
        func run() throws -> MarketResponse {
            calls += 1
            if calls == 1 { return MarketResponse(payload, 200) }
            throw URLError(.notConnectedToInternet)
        }
    }
    let retry = Retry()
    let api = MarketDataAPI(key: { "test" }, transport: { request in
        if request.url?.path == "/user" { return testBalance }
        return try await retry.run()
    })
    let model = StudioModel(defaults: defaults, providers: DataProviders(defaults: defaults, api: api))
    defer { model.stop() }
    let store = model.store
    try await waitForHistory(store)
    #expect(store.price == 104)
    store.refreshProvider(refresh: true)
    try await waitForHistory(store)
    #expect(store.price == 104 && store.status(at: .now).contains("failed") && store.practiceQuote(at: .now) == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_MD_CHECK"] == "1"))
func marketDataPublicAppleSmoke() async throws {
    // The vendor explicitly unlocks historical AAPL data for token-free API testing.
    let api = MarketDataAPI(key: { "unused" }) { request in
        if request.url?.path == "/user" { return testBalance }
        var sample = request
        sample.setValue(nil, forHTTPHeaderField: "Authorization")
        return try await MarketDataAPI.download(sample)
    }
    let apple = try #require(Instrument.find("AAPL"))
    let midpoint = try await api.prices(["AAPL"], extended: true)
    #expect((midpoint["AAPL"]?.price ?? 0) > 0)
    for frame in [Interval.day, .hour, .five, .minute] {
        let bars = try await api.candles(apple, resolution: frame, before: nil, refresh: false)
        let first = try #require(bars.first)
        let older = try await api.candles(apple, resolution: frame, before: first.time, refresh: false)
        #expect(!older.isEmpty && older.allSatisfy { $0.time < first.time })
        print("AAPL \(frame.rawValue) · \(bars.count) historical bars, \(older.count) older bars")
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func providerSettingsPreview() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    model.settings.page = .market
    let host = NSHostingView(rootView: SettingsView(settings: model.settings, model: model))
    host.frame.size = host.fittingSize
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let path = try #require(ProcessInfo.processInfo.environment["IRIS_UI_DIR"])
    try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent("providers.png"))
}
