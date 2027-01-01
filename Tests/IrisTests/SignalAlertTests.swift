import Foundation
import Testing
@testable import Iris

private let mes = Instrument.catalog[0]
private let start = Int(ISO8601DateFormatter().date(from: "2026-03-01T23:00:00Z")!.timeIntervalSince1970)
private func sample(_ prices: [Double], from time: Int = start, item: Instrument = mes) -> SignalInput {
    let bars = prices.enumerated().map { i, price in
        Candle(time: time + i * 300, open: price, high: price + 1, low: price - 1, close: price, volume: 1)
    }
    return SignalInput(item: item, bars: bars, source: .five, end: time + prices.count * 300)
}

private func signal(_ kind: SignalAlert.Kind) -> SignalAlert {
    SignalAlert(kind: kind, interval: .five, hours: .extended, indicators: Indicators(),
                strategy: StrategyConfiguration(), preset: "Test")
}

@Test func signalAlertZonesCrossesAndSessionBoundaries() {
    var rule = signal(.rsiHigh)
    rule.indicators.settings.length = 2
    #expect(rule.result(sample([10, 9, 10, 12]))?.contains("Entered overbought") == true)
    #expect(rule.result(sample([10, 9, 10, 12, 13])) == nil)
    #expect(rule.result(sample([10, 9, 10, 12, 8]))?.contains("Left overbought") == true)
    rule.kind = .rsiLow
    rule.direction = .down
    #expect(rule.result(sample([10, 9, 10, 8]))?.contains("Entered oversold") == true)
    #expect(rule.result(sample([10, 9, 10, 8, 11])) == nil)
    rule.direction = .up
    #expect(rule.result(sample([10, 9, 10, 8, 11]))?.contains("Left oversold") == true)

    // A short history uses the same first-close EMA seed as the displayed chart.
    rule.kind = .priceEMA
    #expect(rule.result(sample([12, 11, 10, 14])) == "Crossed above")
    rule.indicators.averages = [MovingAverage(id: 1, kind: .ema, length: 2, color: 0),
                                MovingAverage(id: 2, kind: .ema, length: 3, color: 0)]
    for kind in [SignalAlert.Kind.priceEMA, .emaPair, .vwap] {
        rule.kind = kind
        #expect(rule.result(sample([12, 11, 10, 14])) == "Crossed above")
        #expect(rule.result(sample([10, 11, 12, 7])) == nil)
    }
    rule.direction = .either
    #expect(rule.result(sample([10, 11, 12, 7])) == "Crossed below")
    #expect(rule.result(sample([10, 11, 12, 7], from: start + 86400 - 900)) == nil)
    rule.hours = .regular
    #expect(rule.result(sample([10, 11, 12, 7])) == nil)
    rule.kind = .emaPair
    rule.indicators.averages[1].length = 2
    #expect(rule.issue(for: mes) != nil)
}

@Test func signalAlertWaveStrengthAndStrategyLifecycle() throws {
    let prices = (0..<90).map { 100 + sin(Double($0) / 8) * 10 }
    let entry = sample(Array(prices.prefix(63)))
    var rule = signal(.waveCross)
    rule.indicators.wave = WaveTrend(hourly: false, confirmations: [.recentRSI])
    #expect(rule.result(entry) == "Bearish cross")
    rule.kind = .waveSetup
    let event = try #require(rule.result(entry))
    #expect(event.contains("bearish setup") && event.contains("/1"))
    rule.minimum = 1
    #expect((rule.result(entry) != nil) == event.contains("1/1"))
    rule.indicators.wave = WaveTrend(hourly: true)
    rule.minimum = 0
    #expect(rule.result(entry) == nil)
    rule.kind = .entry
    rule.strategy.indicators.wave = WaveStrategy(interval: .five, settings: WaveTrend(hourly: false), schedule: .all)
    #expect(rule.result(entry)?.contains("short") == true)
    rule.direction = .up
    #expect(rule.result(entry) == nil)
    rule.direction = .down
    rule.kind = .invalidation
    #expect(rule.result(sample(Array(prices.prefix(88)))) == nil)
    #expect(rule.result(sample(Array(prices.prefix(89))))?.contains("invalidated") == true)
    rule.kind = .exit
    #expect(rule.result(sample(Array(prices.prefix(89)))) == nil)
    #expect(rule.result(sample(prices))?.contains("short exit") == true)
    rule.interval = .day
    #expect(rule.issue(for: mes) != nil)
}

@Test func signalAlertHullMatchesChart() throws {
    let prices = (0..<264).map { i in
        152.5 + Double(abs(i - 190)) * 0.25
    }
    let input = sample(prices)
    let replay = HullSimulation(input.bars, instrument: mes, interval: .five, now: input.closed)
    let trade = try #require(replay.trades.first)
    let turn = sample(Array(prices.prefix(trade.position.entry)))
    var rule = signal(.hull)
    #expect(rule.result(turn) == "Turned up")
    rule.kind = .entry
    #expect(rule.result(turn)?.contains("long") == true)
    rule.kind = .exit
    #expect(rule.result(sample(Array(prices.prefix(trade.exit + 1))))?.contains("long exit") == true)
}

@Test @MainActor func signalAlertSnapshotPersistenceAndDelivery() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let store = model.store
    store.presets.current.settings.length = 9
    let saved = SignalAlert.snapshot(store)
    var rule = AlertRule(symbol: mes.id, source: .demo, metric: .indicator, threshold: 0, repeating: true, signal: saved)
    store.presets.current.settings.length = 21
    let book = model.alerts
    book.save(rule)
    #expect(model.signalStores[rule.id] === store)
    #expect(book.rules.first?.signal?.indicators.settings.length == 9)
    #expect(rule.level(previous: 123) == nil)
    let input = sample([100, 103, 110])
    book.observe(AlertQuote(source: .demo, price: 110, previous: 100, time: input.closed), for: mes, now: input.closed)
    #expect(book.history.isEmpty)
    book.recordSignal(rule, input: input, event: "Entered overbought")
    let restored = AlertBook(defaults: defaults)
    let reloaded = try #require(restored.rules.first)
    #expect(reloaded.signal == saved && reloaded.enabled)
    restored.recordSignal(reloaded, input: input, event: "Duplicate")
    #expect(restored.history.count == 1)
    let hit = try #require(restored.history.first)
    let request = AlertNotifications.request(for: hit)
    #expect(request.content.title.contains(saved.interval.rawValue))
    #expect(request.content.body.contains("Entered overbought") && request.content.body.contains("110.00"))
    rule.source = .midpoint
    #expect(!rule.valid)
    rule.source = .demo
    rule.metric = .strategy
    #expect(!rule.valid)
    let price = AlertRule(symbol: mes.id, source: .demo, threshold: 5000)
    #expect(try JSONDecoder().decode(AlertRule.self, from: JSONEncoder().encode(price)) == price)
}

@Test(arguments: [false, true]) @MainActor func signalAlertBrokerBarLifecycle(custom: Bool) async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults) { broker, _, callback in
        #expect(broker.role == .readOnly)
        callback(BrokerEvent(kind: "ready"))
    }
    defer { model.stop() }
    let qqq = try #require(Instrument.find("QQQ"))
    var spec = signal(.vwap)
    if custom {
        let study = StudyInstance(source: "iris 1 jump 1 Jump\nevent bounce = crossUp(close, 12)")
        spec.kind = .custom
        spec.reference = study.references.first
    }
    let rule = AlertRule(symbol: qqq.id, source: .broker, metric: .indicator, threshold: 0, repeating: true, signal: spec)
    model.alerts.save(rule)
    #expect(model.signalStores.isEmpty)
    model.connect(host: .gateway, port: 4001)
    let feed = try #require(model.signalStores[rule.id])
    feed.historySource = nil
    spec.kind = .hull
    let second = AlertRule(symbol: qqq.id, source: .broker, metric: .indicator, threshold: 0, signal: spec)
    model.alerts.save(second)
    #expect(model.signalStores[second.id] === feed && model.signalFeeds.count == 1 && model.watchFeeds.isEmpty)
    await Task.yield()
    let input = sample([12, 11, 10, 14, 9], from: start + 16 * 3600, item: qqq)
    let end = input.end - 300
    let before = Date(timeIntervalSince1970: Double(end - 3))
    let after = before.addingTimeInterval(4)
    let id = feed.requestID
    func tick(_ kind: String, _ value: Double? = nil, bars: [Candle]? = nil, at date: Date) {
        feed.receive(BrokerEvent(id: id, kind: kind, value: value, bars: bars), now: date)
    }
    tick("history", bars: Array(input.bars.prefix(4)), at: before)
    tick("type", 3, at: before)
    tick("tradeTime", before.timeIntervalSince1970, at: before)
    tick("last", 14, at: before)
    tick("bar", bars: [input.bars[3]], at: before)
    #expect(!feed.signalReady(spec, source: .broker, now: before))
    tick("type", 1, at: before)
    #expect(!feed.signalReady(spec, source: .broker, now: before))
    tick("tradeTime", before.timeIntervalSince1970, at: before)
    tick("last", 14, at: before)
    try #require(feed.signalReady(spec, source: .broker, now: before))
    #expect(!feed.signalReady(spec, source: .demo, now: before))
    #expect(!feed.signalReady(spec, source: .broker, now: after.addingTimeInterval(100)))
    await model.checkSignals(at: before)
    #expect(feed.signalInput(spec, after: end - 10, now: before) == nil)
    #expect(model.alerts.history.isEmpty)
    tick("bar", bars: [input.bars[4]], at: after)
    await model.checkSignals(at: after)
    await model.checkSignals(at: after.addingTimeInterval(2))
    let hit = try #require(model.alerts.history.first)
    if custom {
        #expect(hit.event?.contains("bounce") == true && hit.candleStart == input.bars[3].time)
        #expect(hit.rule.signal?.reference == rule.signal?.reference)
    } else {
        #expect(hit.event == "Crossed above")
    }
    #expect(hit.price == 14 && Int(hit.time.timeIntervalSince1970) == end)
    #expect(model.alerts.history.count == 1)
    model.willSleep()
    model.didWake()
    #expect(feed.requestID != id)
    tick("last", 8, at: after)
    await model.checkSignals(at: after)
    #expect(model.alerts.history.count == 1)
    model.alerts.remove(second)
    model.alerts.remove(rule)
    #expect(model.signalFeeds.isEmpty && model.signalStores.isEmpty)
}

@Test @MainActor func signalAlertPinnedTimeframeAndOneShot() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let chart = model.store
    let book = model.alerts
    var spec = SignalAlert.snapshot(chart)
    spec.select(.hull, item: mes, chartHours: .extended)
    let rule = AlertRule(symbol: mes.id, source: .demo, metric: .indicator, threshold: 0, signal: spec)
    book.save(rule)
    #expect(model.signalStores[rule.id] === chart)
    chart.select(mes, .hour)
    let feed = try #require(model.signalStores[rule.id])
    #expect(feed !== chart && feed.interval == spec.interval)
    chart.select(try #require(Instrument.find("QQQ")), .fifteen)
    #expect(model.signalStores[rule.id] === feed)
    chart.select(mes, spec.interval)
    #expect(model.signalStores[rule.id] === chart && model.signalFeeds.isEmpty)
    book.recordSignal(rule, input: sample([100, 103, 110]), event: "Turned up")
    #expect(book.rules.first?.enabled == false && model.signalStores.isEmpty)
    book.recordSignal(rule, input: sample([100, 103, 110, 108]), event: "Turned down")
    #expect(book.history.count == 1)
    for kind in [SignalAlert.Kind.waveSetup, .entry] {
        spec.select(kind, item: mes, chartHours: .extended)
        spec.interval = .hour
        if kind.strategy { spec.strategy.indicators.wave = .swing }
        let hidden = MarketStore(defaults: defaults, chart: spec.setup(mes))
        hidden.signalOnly = true
        hidden.useDemo()
        defer { hidden.stop() }
        #expect(hidden.signalKey.covers(spec.feedKey(mes)))
    }
}
