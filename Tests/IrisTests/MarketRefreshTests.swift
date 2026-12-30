import SwiftUI
import Testing
@testable import Iris

private let stocks = "AAPL MSFT NVDA AMZN META GOOGL AMD TSLA NFLX JPM DIS AVGO QQQ SPY TSM COST"
    .split(separator: " ").compactMap { Instrument.find(String($0)) }
private func utc(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

@Test func refreshSessionTimesAndMidpointAges() {
    #expect(RefreshSettings().estimatedCredits(symbols: 16) == 16)
    #expect(RefreshSettings(candles: .five, hybrid: true).estimatedCredits(symbols: 16) == 7488)
    let open = utc("2026-03-09T13:30:00Z")
    #expect(RefreshRate.minute.due(since: nil, at: open, extended: false))
    #expect(!RefreshRate.minute.due(since: open, at: open.addingTimeInterval(59), extended: false))
    #expect(RefreshRate.minute.due(since: open, at: open.addingTimeInterval(60), extended: false))
    #expect(!RefreshRate.minute.due(since: nil, at: open.addingTimeInterval(-60), extended: false))
    #expect(RefreshRate.minute.due(since: nil, at: open.addingTimeInterval(-60), extended: true))
    #expect(!RefreshRate.minute.due(since: nil, at: utc("2026-03-08T14:00:00Z"), extended: true))
    #expect(!RefreshRate.hour.due(since: nil, at: utc("2026-12-25T17:00:00Z"), extended: true))
    #expect(!RefreshRate.five.due(since: nil, at: utc("2026-11-27T18:00:00Z"), extended: false))
    let roll = utc("2026-11-27T18:16:00Z")
    #expect(RefreshRate.daily.due(since: nil, at: roll, extended: false))
    #expect(!RefreshRate.daily.due(since: roll, at: roll.addingTimeInterval(60), extended: false))
    #expect(!RefreshRate.off.due(since: nil, at: open, extended: true))
    let mid = MarketMidpoint(price: 123, previousClose: 120, updated: open)
    #expect(mid.status(at: open) == "Live mid")
    #expect(mid.status(at: open.addingTimeInterval(90)) == "Live mid")
    #expect(mid.status(at: open.addingTimeInterval(91)) == "Stale mid")
    #expect(mid.status(at: open.addingTimeInterval(150)) == "Stale mid")
    #expect(mid.status(at: open.addingTimeInterval(900)) == "Delayed mid")
    let close = utc("2026-11-27T18:00:00Z")
    let closingMid = MarketMidpoint(price: 125, previousClose: 120, updated: close.addingTimeInterval(-1))
    #expect(closingMid.status(at: close) == "Stale mid")
}

@Test @MainActor func marketCreditsProtectInflightAndIgnoreLateHeaders() throws {
    let credits = MarketCredits()
    let now = Date()
    let reset = Int(now.timeIntervalSince1970) + 3600
    let http = try #require(HTTPURLResponse(url: URL(string: "https://api.marketdata.app/")!, statusCode: 203,
        httpVersion: nil, headerFields: ["x-api-ratelimit-limit":"100", "X-Api-Ratelimit-Remaining":"28",
                                        "X-Api-Ratelimit-Reset":String(reset)]))
    let parsed = try #require(CreditWindow(http))
    #expect(parsed.remaining == 28 && parsed.limit == 100)
    credits.finish(0, response: MarketResponse(Data(), 203, credits: parsed))
    try credits.begin(16)
    try credits.begin(2)
    #expect(throws: HistoryError.self) { try credits.begin(1) }
    var lower = parsed
    lower.remaining = 10
    credits.finish(2, response: MarketResponse(Data(), 203, credits: lower))
    credits.finish(16, response: MarketResponse(Data(), 200, credits: parsed))
    #expect(credits.pending == 0 && credits.window?.remaining == 10)
    #expect(throws: HistoryError.self) { try credits.check(1) }
    credits.reserve = 0
    try credits.begin(1)
    credits.finish(1, response: MarketResponse(Data(), 429, credits: lower))
    #expect(throws: HistoryError.self) { try credits.check(1) }
    #expect(credits.balance(at: parsed.reset) == nil)
    let next = CreditWindow(limit: 100, remaining: 97, reset: parsed.reset.addingTimeInterval(86400))
    credits.finish(0, response: MarketResponse(Data(), 200, credits: next), now: parsed.reset)
    credits.finish(0, response: MarketResponse(Data(), 200, credits: lower), now: parsed.reset)
    try credits.check(80, now: parsed.reset)
    #expect(credits.window == next)
}

private actor SampleServer {
    let reset = Date(timeIntervalSinceNow: 3600)
    private(set) var candles = 0
    private(set) var batches: [[String]] = []
    private(set) var checks = 0
    let limit: Int
    private var left: Int
    private let latency: Duration
    init(limit: Int = 100, latency: Duration = .milliseconds(15)) {
        self.limit = limit
        left = limit
        self.latency = latency
    }
    var partial = false
    var fail = false
    func configure(partial: Bool = false, fail: Bool = false) { self.partial = partial; self.fail = fail }

    func respond(_ request: URLRequest) async throws -> MarketResponse {
        let url = try #require(request.url)
        let data: Data
        if url.path == "/user" {
            checks += 1
            data = Data()
        } else if url.path == "/v1/stocks/prices" {
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let raw = try #require(params?.first(where: { $0.name == "symbols" })?.value)
            var symbols = raw.components(separatedBy: ",").reversed().map { $0 }
            batches.append(symbols)
            if partial { symbols.removeLast() }
            left -= symbols.count
            let mids = symbols.map { $0 == "QQQ" ? 205.5 : 99.0 }
            let changes = symbols.map { _ in 5.5 }
            let times = symbols.map { _ in Int(utc("2025-03-10T14:00:00Z").timeIntervalSince1970) }
            let fields: [String:Any] = ["s":"ok","symbol":symbols,"mid":mids,"change":changes,"updated":times]
            data = try JSONSerialization.data(withJSONObject: fields)
        } else {
            if fail { throw URLError(.notConnectedToInternet) }
            candles += 1
            left -= 1
            let count = 80
            let times = (0..<count).map { 1741348800 + $0 * 900 }
            let values = (0..<count).map { $0 == count - 1 ? 100.0 : 99.5 + sin(Double($0) * 0.3) }
            let opens = [99.0] + values.dropLast()
            let fields: [String:Any] = ["s":"ok","t":times,"o":opens,
                "h":zip(opens, values).map { max($0, $1) + 0.12 },
                "l":zip(opens, values).map { min($0, $1) - 0.12 },"c":values,"v":values]
            data = try JSONSerialization.data(withJSONObject: fields)
        }
        let budget = CreditWindow(limit: limit, remaining: left, reset: reset)
        try await Task.sleep(for: latency)
        return MarketResponse(data, 203, credits: budget)
    }
}

@MainActor private func grid(_ defaults: UserDefaults, server: SampleServer, symbols: [Instrument]) async throws -> StudioModel {
    let api = MarketDataAPI(key: { "test" }) { try await server.respond($0) }
    let providers = DataProviders(defaults: defaults, api: api)
    providers.setUS(.marketData)
    providers.refresh = RefreshSettings(candles: .five, hybrid: true)
    let model = StudioModel(defaults: defaults, providers: providers)
    model.createOverview("Stocks", instruments: symbols)
    for _ in 0..<400 where model.current.panes.contains(where: { $0.store.history(at: .now) == "Waiting" }) {
        try await Task.sleep(for: .milliseconds(10))
    }
    return model
}

@Test @MainActor func overviewRefresh16CreditBudgetAndHybridIsolation() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = SampleServer()
    let model = try await grid(defaults, server: server, symbols: stocks)
    defer { model.stop() }
    let providers = model.providers, run = model.marketRefresh
    let stores = model.current.panes.map(\.store)
    let qqq = try #require(stores.first { $0.instrument.id == "QQQ" })
    let original = qqq.series.candles, originalClose = qqq.previousClose
    #expect(await server.checks == 1)
    #expect(providers.credits.window?.remaining == 84 && stores.allSatisfy { $0.price == 100 })
    let now = utc("2025-03-10T14:00:00Z")
    await run.run(stores, providers: providers, manual: true, now: now)
    #expect(await server.candles == 32)
    let batch = await server.batches
    #expect(batch.count == 1 && batch.first?.count == 16)
    #expect(providers.credits.window?.remaining == 52)
    #expect(qqq.price == 205.5 && qqq.previousClose == 200 && qqq.chartPrice == 205.5)
    #expect(qqq.series.candles == original && qqq.chartBars.displayed.last?.close == 100)
    #expect(qqq.status(at: now) == "Live mid · Delayed bars")
    let zone = TradingPeriods.eastern.timeZone
    let note = try #require(qqq.freshnessNote(at: now, timeZone: zone))
    let format = Date.FormatStyle(date: .abbreviated, time: .standard, timeZone: zone)
    #expect(note.contains(now.formatted(format)))
    let bar = try #require(qqq.timestamp)
    #expect(note.contains(bar.formatted(format)))
    #expect(qqq.practiceQuote(at: now) == nil && qqq.forwardBars == nil && qqq.candleSecondsLeft(at: now) == nil)
    #expect(qqq.menuBarTitle(at: now, showChange: true).string.contains("+2.75%"))
    await run.run(stores, providers: providers, manual: false, now: now.addingTimeInterval(59))
    #expect(await server.batches.count == 1)
    await run.run(stores, providers: providers, manual: false, now: now.addingTimeInterval(60))
    #expect(await server.batches.count == 2)
    #expect(providers.credits.window?.remaining == 36)
    await run.run(stores, providers: providers, manual: true, now: now.addingTimeInterval(61))
    #expect(run.message?.contains("reserved") == true)
    #expect(await server.candles == 32)
    #expect(await server.batches.count == 2)
    providers.refresh.hybrid = false
    #expect(qqq.price == 100 && qqq.previousClose == originalClose)
    await run.run(stores, providers: providers, manual: false, now: now.addingTimeInterval(301))
    #expect(await server.candles == 48)
    #expect(await server.batches.count == 2)
    #expect(providers.credits.window?.remaining == 20)
    providers.refresh.hybrid = true
    #expect(qqq.midpoint == nil && qqq.priceChecked == nil)
    providers.refresh.extended = true
    providers.refresh.reserve = 20
    #expect(DataProviders(defaults: defaults).refresh == providers.refresh)
}

@Test @MainActor func fullSessionAcrossSixteenHybridCharts() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = SampleServer(limit: 10_000, latency: .milliseconds(1))
    let model = try await grid(defaults, server: server, symbols: stocks)
    defer { model.stop() }
    let stores = model.current.active.map(\.store)
    let start = utc("2026-03-09T13:30:00Z")
    let run = model.marketRefresh
    for minute in 0...390 {
        let now = start.addingTimeInterval(Double(minute * 60))
        await run.run(stores, providers: model.providers, manual: minute == 0, now: now)
        await run.run(stores, providers: model.providers, manual: false, now: now.addingTimeInterval(10))
        try #require(run.message == nil && !run.busy && model.providers.credits.pending == 0)
    }
    let batches = await server.batches
    #expect(batches.count == 390 && batches.allSatisfy { Set($0).count == 16 })
    #expect(await server.candles == 16 + 78 * 16)
    #expect(model.providers.credits.window?.remaining == 10_000 - 16 - 7_488)
    #expect(stores.allSatisfy { !$0.chartBars.displayed.isEmpty && $0.midpoint != nil })
}

@Test @MainActor func overviewRefreshMixedSourcesMissingPricesAndLateResponses() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = SampleServer()
    let model = try await grid(defaults, server: server, symbols: [stocks[0], stocks[1], .catalog[0]])
    defer { model.stop() }
    let stores = model.current.panes.map(\.store)
    let mes = stores[2].requestID
    let refresh = model.marketRefresh
    let now = utc("2025-03-10T14:00:00Z")
    await server.configure(partial: true, fail: true)
    await refresh.run(stores, providers: model.providers, manual: true, now: now)
    #expect(stores[0].price == 100 && stores[0].midpoint == nil && stores[0].candleRefreshError != nil)
    #expect(stores[1].price == 99 && stores[1].status(at: now).contains("Stale bars"))
    #expect(stores[2].requestID == mes && stores[2].source == .demo)
    await server.configure()
    let job = Task { await refresh.run(stores, providers: model.providers, manual: true) }
    for _ in 0..<100 where await server.batches.count < 2 { try await Task.sleep(for: .milliseconds(1)) }
    stores[0].select(.catalog[0], .five)
    await job.value
    #expect(stores[0].source == .demo && stores[0].midpoint == nil)
    #expect(stores[0].series.candles.last?.close != 100 && stores[0].midpoint == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func overviewRefreshPreview() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = try await grid(defaults, server: SampleServer(), symbols: stocks)
    defer { model.stop() }
    await model.marketRefresh.run(model.current.panes.map(\.store), providers: model.providers, manual: true)
    let path = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRIS_UI_DIR"]))
    func render<V: View>(_ root: V, _ name: String) throws {
        let host = NSHostingView(rootView: root)
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: path.appendingPathComponent(name + ".png"))
    }
    try render(Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}).frame(width: 940,height: 660), "hybrid-grid")
    try render(Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}).frame(width: 825,height: 490), "hybrid-small")
    try render(RefreshSettingsView(model: model).frame(width: 490, height: 650), "refresh-settings")
}

@Test @MainActor func welcomeLoadsOnlyOneMarketDataChart() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = SampleServer()
    let api = MarketDataAPI(key: { "test" }) { try await server.respond($0) }
    let providers = DataProviders(defaults: defaults, api: api)
    let model = StudioModel(defaults: defaults, providers: providers)
    defer { model.stop() }
    model.startMarketData()
    for _ in 0..<120 where model.store.history(at: .now) == "Waiting" {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.store.interval == .day && model.store.instrument.id == "QQQ")
    #expect(model.store.source == .historical && !model.store.chartBars.displayed.isEmpty)
    let expected: DataProvider = .automatic
    #expect(providers.us == expected && providers.provider(for: Instrument.catalog[0]) == expected)
    #expect(await server.candles == 1)
    #expect(await server.batches.isEmpty)
}

@Test @MainActor func creditProtectionSurvivesLostAndLateResponses() throws {
    let credits = MarketCredits()
    let now = Date()
    let reset = now.addingTimeInterval(3600)
    func reply(_ left: Int) -> MarketResponse {
        MarketResponse(Data(), 200, credits: CreditWindow(limit: 100, remaining: left, reset: reset))
    }
    credits.finish(0, response: reply(12))
    try credits.begin(1)
    try credits.begin(1)
    credits.finish(1, response: nil)
    credits.finish(1, response: reply(11))
    #expect(credits.pending == 0)
    #expect(throws: HistoryError.self) { try credits.begin(1) }
}

@Test @MainActor func temporaryProviderBlocksExpireIndependentlyOfDailyReset() throws {
    let credits = MarketCredits()
    let now = Date()
    let balance = CreditWindow(limit: 100, remaining: 45, reset: now.addingTimeInterval(3600))
    let error = Data(#"{"s":"error","errmsg":"Too many concurrent requests. Please reduce parallel requests and retry."}"#.utf8)
    credits.finish(0, response: MarketResponse(error, 429, credits: balance), now: now)
    #expect(throws: HistoryError.self) { try credits.check(1, now: now) }
    try credits.check(1, now: now.addingTimeInterval(61))
    let denied = MarketCredits()
    denied.finish(0, response: MarketResponse(Data(), 403, credits: balance), now: now)
    #expect(throws: HistoryError.self) { try denied.check(0, now: now.addingTimeInterval(299)) }
    try denied.check(1, now: now.addingTimeInterval(301))
}

@Test @MainActor func sleepDiscardsLateHeadersAndRechecksTheGridBudget() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = SampleServer()
    let model = try await grid(defaults, server: server, symbols: stocks)
    defer { model.stop() }
    let credits = model.providers.credits
    let stores = model.current.active.map(\.store)
    try #require(credits.window?.remaining == 84)
    let reply = MarketResponse(Data(), 203, credits: credits.window)
    let old = try credits.begin(1)
    model.willSleep()
    #expect(throws: CancellationError.self) { try credits.begin(0) }
    model.didWake()
    #expect(!credits.finish(1, response: reply, started: old))
    #expect(credits.pending == 0 && credits.window == nil)
    #expect(stores.allSatisfy { $0.price == 100 && $0.provider == .marketData })
    model.providers.refresh.reserve = 53
    await model.marketRefresh.run(stores, providers: model.providers, manual: true)
    #expect(await server.checks == 2)
    #expect(await server.candles == 16)
    #expect(await server.batches.isEmpty)
    #expect(model.marketRefresh.message?.contains("reserved") == true)
    model.providers.refresh.reserve = 52
    await model.marketRefresh.run(stores, providers: model.providers, manual: true)
    #expect(await server.candles == 32)
    #expect(await server.batches.count == 1)
    #expect(credits.pending == 0 && credits.window?.remaining == 52)
}

@Test @MainActor func invalidTokenStopsPollingAndFreeSymbolsUseReportedCost() throws {
    let credits = MarketCredits()
    let balance = CreditWindow(limit: 100, remaining: 11, reset: Date(timeIntervalSinceNow: 300))
    credits.finish(0, response: MarketResponse(Data(), 200, credits: balance))
    try credits.begin(1)
    credits.finish(1, response: MarketResponse(Data(), 203, credits: balance, consumed: 0))
    #expect(credits.window == balance)
    try credits.begin(1)
    credits.finish(1, response: MarketResponse(Data(), 401))
    #expect(throws: HistoryError.self) { try credits.begin(0) }
    #expect(throws: HistoryError.self) { try credits.check(1, now: balance.reset) }
}

@Test func dailyRefreshCatchesOneMissedCloseAfterSleep() {
    let beforeEarlyClose = utc("2026-11-27T18:15:00Z")
    let afterEarlyClose = utc("2026-11-27T18:16:00Z")
    let monday = utc("2026-11-30T14:00:00Z")
    #expect(RefreshRate.daily.due(since: beforeEarlyClose, at: monday, extended: false))
    #expect(!RefreshRate.daily.due(since: afterEarlyClose, at: monday, extended: false))
    #expect(!RefreshRate.daily.due(since: monday, at: monday.addingTimeInterval(10), extended: false))
    #expect(!RefreshRate.daily.due(since: beforeEarlyClose, at: utc("2026-11-28T15:00:00Z"), extended: false))
    #expect(RefreshRate.daily.due(since: monday, at: utc("2026-11-30T21:16:00Z"), extended: false))
    #expect(!RefreshRate.daily.due(since: utc("2026-11-25T21:17:00Z"), at: beforeEarlyClose, extended: false))
}

@Test @MainActor func interruptedRefreshIsDueAgainAfterWake() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = SampleServer()
    let model = try await grid(defaults, server: server, symbols: [stocks[0]])
    defer { model.stop() }
    let store = model.store
    let previous = store.candleChecked
    let job = Task { await model.marketRefresh.run([store], providers: model.providers, manual: true) }
    for _ in 0..<100 where await server.candles < 2 { try await Task.sleep(for: .milliseconds(1)) }
    model.willSleep()
    model.didWake()
    await job.value
    #expect(store.candleChecked == previous && store.price == 100)
    #expect(model.marketRefresh.lastSuccess == nil && !model.marketRefresh.busy)
    #expect(model.providers.credits.pending == 0 && model.providers.credits.window == nil)
    await model.marketRefresh.run([store], providers: model.providers, manual: true)
    #expect(model.marketRefresh.message == nil && model.marketRefresh.lastSuccess != nil)
    #expect(await server.checks == 2)
}

@Test @MainActor func firstDownloadInterruptedBySleepRecoversWithoutRepeatingManualRequests() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = SampleServer(latency: .milliseconds(50))
    let api = MarketDataAPI(key: { "test" }) { try await server.respond($0) }
    let providers = DataProviders(defaults: defaults, api: api)
    providers.setUS(.marketData)
    let model = StudioModel(defaults: defaults, providers: providers)
    defer { model.stop() }
    model.createOverview("Stocks", instruments: [stocks[0]])
    for _ in 0..<300 where await server.candles == 0 { try await Task.sleep(for: .milliseconds(1)) }
    try #require(await server.candles == 1)
    model.willSleep()
    model.didWake()
    for _ in 0..<300 where !model.store.canRefreshCandles { try await Task.sleep(for: .milliseconds(1)) }
    #expect(model.store.candleChecked == nil && model.store.series.candles.isEmpty)
    providers.refresh.candles = .off
    let noon = utc("2026-03-09T16:00:00Z")
    await model.marketRefresh.run([model.store], providers: providers, manual: false, now: noon)
    #expect(await server.candles == 1)
    providers.refresh.candles = .daily
    await model.marketRefresh.run([model.store], providers: providers, manual: false, now: noon)
    #expect(model.store.price == 100)
    #expect(await server.candles == 2)
}

@Test @MainActor func watchlistCreditProtectionAndSharedRefresh() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = SampleServer(limit: 15)
    let model = try await grid(defaults, server: server, symbols: Array(stocks.prefix(2)))
    defer { model.stop() }
    let charts = model.current.panes.map(\.store)
    model.watchlists.add(Array(stocks.prefix(3)))
    #expect(model.includingWatchlist(charts).count == 2)
    model.watchlists.quickOpen = true
    let combined = model.includingWatchlist(charts)
    #expect(combined.count == 3 && model.watchFeeds.count == 1)
    let extra = try #require(combined.last)
    for _ in 0..<200 where extra.price == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(extra.price == 100)
    #expect(await server.candles == 3)
    #expect(extra.watchQuote(at: .now).status.contains("Delayed"))
    await model.marketRefresh.run(combined, providers: model.providers, manual: true)
    #expect(await server.candles == 3)
    #expect(await server.batches.isEmpty)
    #expect(model.marketRefresh.message != nil)
    model.watchlists.quickOpen = false
    #expect(model.includingWatchlist(charts).count == 2)
}

@Test @MainActor func alertMidpointOnlyRefreshAndReserve() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = SampleServer(limit: 13)
    let model = try await grid(defaults, server: server, symbols: [stocks[0]])
    defer { model.stop() }
    let rule = AlertRule(symbol: "QQQ", source: .midpoint, metric: .movement, threshold: 2.5)
    model.alerts.save(rule)
    let background = try #require(model.alertPrices.first)
    let now = utc("2025-03-10T14:00:00Z")
    background.receiveMidpoint(MarketMidpoint(price: 210, previousClose: 200, updated: now.addingTimeInterval(-900)), now: now)
    #expect(model.alerts.history.isEmpty)
    model.providers.refresh.extended = true
    let early = utc("2025-03-10T12:00:00Z")
    await model.marketRefresh.run([], providers: model.providers, manual: false, now: early, alertPrices: model.alertPrices)
    #expect(await server.batches.isEmpty)
    model.providers.refresh.reserve = 12
    await model.marketRefresh.run([], providers: model.providers, manual: true, now: now, alertPrices: model.alertPrices)
    #expect(await server.batches.isEmpty)
    #expect(model.alertStatus(rule, at: early) == "Waiting for US session")
    #expect(model.alertStatus(rule, at: now) == "Credit reserve reached")
    model.providers.refresh.reserve = 10
    await model.marketRefresh.run([], providers: model.providers, manual: true, now: now, alertPrices: model.alertPrices)
    #expect(await server.batches == [["QQQ"]])
    #expect(await server.candles == 1)
    #expect(model.alerts.history.first?.price == 205.5 && model.alertPrices.isEmpty)
    #expect(model.watchFeeds.isEmpty)
    model.alerts.save(rule)
    model.providers.refresh.hybrid = false
    #expect(model.watchFeeds.isEmpty)
}

@Test @MainActor func scannerRespectsCreditsAndHistoricalBoundary() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = SampleServer(limit: 15)
    let model = try await grid(defaults, server: server, symbols: Array(stocks.prefix(2)))
    defer { model.stop() }
    model.watchlists.add(Array(stocks.prefix(16)))
    model.watchlists.studioVisible = true
    model.createScanner("Delayed", items: model.watchlists.items, list: model.watchlists.current.id)
    let tab = model.current
    model.editScan(tab) { $0.badge = true; $0.notifyTrend = true }
    let stores = model.includingWatchlist([model.store])
    #expect(stores.count == 16 && Set(stores.map(\.requestID)).count == 16)
    for _ in 0..<200 where stores.contains(where: { $0.history(at: .now) == "Waiting" }) {
        try await Task.sleep(for: .milliseconds(10))
    }
    await model.checkScans(at: .now)
    #expect(tab.readings.count == 16 && tab.matches.isEmpty)
    #expect(await server.candles <= 5)
    let before = await server.candles
    await model.marketRefresh.run(stores, providers: model.providers, manual: true)
    #expect(await server.candles == before && model.alerts.history.isEmpty)
    #expect(await server.batches.isEmpty)
}
