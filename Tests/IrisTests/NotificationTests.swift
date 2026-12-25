import Foundation
import Testing
import UserNotifications
@testable import Iris

@Test @MainActor func alertActionsFinishBeforeAcknowledgement() {
    let notifications = AlertNotifications()
    let callback = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:))
    #expect(notifications.responds(to: callback))
    let event = UUID()
    var actions = [AlertNotifications.Action]()
    notifications.respond = { id, action in
        #expect(id == event)
        actions.append(action)
        return true
    }
    for action in ["snooze", "mute", UNNotificationDismissActionIdentifier, UNNotificationDefaultActionIdentifier] {
        notifications.handle(id: event.uuidString, actionIdentifier: action)
    }
    #expect(actions == [.snooze, .mute, .open])
}

@Test @MainActor func alertDeliverySilencePersistsWithoutResettingCrossings() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var book = AlertBook(defaults: defaults)
    let mes = Instrument.catalog[0]
    let start = Date()
    let repeatRule = AlertRule(symbol: mes.id, source: .broker, threshold: 100, repeating: true)
    book.save(repeatRule)
    var sent = [UUID]()
    book.deliver = { sent.append($0.id) }
    func tick(_ price: Double, _ delta: Double) {
        let now = start.addingTimeInterval(delta)
        book.observe(AlertQuote(source: .broker, price: price, previous: 100, time: now), for: mes, now: now)
    }

    tick(101, 0)
    let first = try #require(book.history.first)
    #expect(AlertNotifications.request(for: first).content.categoryIdentifier == "recurringAlert")
    #expect(book.respond(to: first.id, action: .snooze, now: start))
    book.markRead()
    tick(98, 1)
    tick(100, 899)
    #expect(book.history.first?.silenced == true && book.unreadCount == 0 && !book.unread)
    book = AlertBook(defaults: defaults)
    book.deliver = { sent.append($0.id) }
    #expect(book.rules.first?.silence?.until == start.addingTimeInterval(900))
    tick(110, 900)
    #expect(sent == [first.id])
    tick(95, 901)
    tick(102, 902)
    #expect(sent.count == 2 && book.unreadCount == 1)
    #expect(book.respond(to: first.id, action: .mute))
    tick(95, 905)
    tick(105, 906)
    #expect(sent.count == 2 && book.history.count == 4)
    book.silence(nil, ruleID: repeatRule.id)
    book.silence(AlertSilence())
    book.save(AlertRule(symbol: mes.id, source: .broker, threshold: 110))
    tick(111, 907)
    #expect(book.history.count == 5 && book.rules.first?.status(at: start) == .triggered)
    book = AlertBook(defaults: defaults)
    #expect(book.silence?.active(at: .distantFuture) == true && book.unreadCount == 1)
    #expect(book.rules.last?.silence == nil)
    var opened: UUID?
    book.openHit = { opened = $0.id }
    #expect(book.respond(to: sent[1], action: .open))
    #expect(opened == sent[1] && !book.unread)
    book.clearHistory()
    #expect(book.history.isEmpty && book.rules.count == 2)
    #expect(!book.respond(to: sent[1], action: .mute))
    #expect(AlertBook(defaults: defaults).history.isEmpty)
}

@Test @MainActor func alertExpiryReleasesMonitorsAndRearmingIsExplicit() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let book = model.alerts
    let old = AlertRule(symbol: "AAPL", source: .demo, threshold: 1, expiresAt: .distantPast)
    book.save(old)
    #expect(book.rules.first?.status(at: .now) == .expired && book.history.isEmpty)
    #expect(model.watchFeeds.isEmpty)
    book.remove(old)
    let end = Date().addingTimeInterval(3600)
    let qqq = try #require(Instrument.find("QQQ"))
    let rule = AlertRule(symbol: qqq.id, source: .demo, threshold: 9999, repeating: true, expiresAt: end)
    book.save(rule)
    var spec = SignalAlert.snapshot(model.store)
    spec.interval = .minute
    let candle = AlertRule(symbol: qqq.id, source: .demo, metric: .indicator, threshold: 0, signal: spec, expiresAt: end)
    book.save(candle)
    #expect(model.signalStores[candle.id] === model.alertStore(qqq.id))
    #expect(model.watchFeeds.isEmpty && model.signalFeeds.count == 1)
    book.observe(AlertQuote(source: .demo, price: 11000, previous: 1000, time: end), for: qqq, now: end)
    book.expire(at: end)
    #expect(book.history.isEmpty && book.rules.allSatisfy { !$0.enabled && $0.status(at: end) == .expired })
    #expect(model.signalFeeds.isEmpty && model.watchFeeds.isEmpty)
    let restored = AlertBook(defaults: defaults)
    let saved = try #require(restored.rules.last)
    #expect(saved.status(at: end) == .expired)
    restored.toggle(saved)
    #expect(restored.rules.last?.status(at: .now) == .active)
    restored.toggle(try #require(restored.rules.last))
    #expect(restored.rules.last?.status(at: .now) == .paused)
}

@Test func alertCandleNavigationChoosesExactOpenAndRejectsGaps() throws {
    let item = try #require(Instrument.find("QQQ"))
    let base = Int(ISO8601DateFormatter().date(from: "2026-03-02T15:00:00Z")!.timeIntervalSince1970)
    var bars = [0, 300, 900].map { n in
        Candle(time: base + n, open: 100, high: 102, low: 99, close: 101, volume: 10)
    }
    let price = AlertRule(symbol: item.id, source: .broker, threshold: 100, priceInterval: .five)
    let time = Date(timeIntervalSince1970: Double(base + 300))
    let hit = AlertHit(rule: price, price: 101, change: nil, time: time)
    #expect(hit.candle(in: bars, item: item) == base + 300)
    #expect(hit.candle(in: [], item: item) == nil)
    #expect(hit.candle(in: [bars[0]], item: item) == nil)
    var rule = price
    rule.metric = .indicator
    rule.signal = SignalAlert(interval: .five, hours: .extended, indicators: Indicators(), strategy: .adaptive, preset: "Adaptive")
    var signal = AlertHit(rule: rule, price: 101, change: nil, time: time)
    #expect(signal.candle(in: bars, item: item) == base)
    signal.candleStart = base + 600
    #expect(signal.candle(in: bars, item: item) == nil)
    let intrabar = AlertHit(rule: price, price: 101, change: nil, time: time.addingTimeInterval(200))
    bars[1].coveredUntil = base + 420
    #expect(intrabar.candle(in: bars, item: item) == nil)
    var weekly = price
    weekly.priceInterval = .week
    let monday = Interval.week.calendarStart(base, zone: item.zone)
    let week = Candle(time: monday, open: 100, high: 102, low: 99, close: 101, volume: 10)
    #expect(AlertHit(rule: weekly, price: 101, change: nil, time: time).candle(in: [week], item: item) == monday)
}

@Test @MainActor func alertDelayedReviewUsesNoWrongSourceAndStopsOnClose() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults) { broker, _, callback in
        #expect(broker.role == .readOnly)
        callback(BrokerEvent(kind: "ready"))
    }
    defer { model.stop() }
    let item = try #require(Instrument.find("QQQ"))
    let rule = AlertRule(symbol: item.id, source: .broker, threshold: 100, priceInterval: .hour)
    model.alerts.save(rule)
    let event = AlertHit(rule: rule, price: 101, change: nil, time: .now)
    model.beginReview(event, item: item)
    #expect(model.reviewFeed == nil)
    model.connect(host: .gateway, port: 4001)
    let hidden = try #require(model.watchFeeds[item.id])
    #expect(hidden.quotesOnly && hidden.historySource == nil)
    model.watchlists.quickOpen = true
    model.watchlists.add([item])
    #expect(model.watchStores.first === hidden && !hidden.quotesOnly)
    model.watchlists.quickOpen = false
    #expect(hidden.quotesOnly)
    model.beginReview(event, item: item)
    let review = try #require(model.reviewFeed)
    #expect(review.interval == .hour && review.instrument.id == item.id && !review.quotesOnly)
    let bar = Candle(time: Int(event.time.timeIntervalSince1970) - 600, open: 100, high: 102, low: 99, close: 101, volume: 10)
    review.historySource = nil
    model.receive(BrokerEvent(id: review.requestID, kind: "history", bars: [bar]))
    #expect(event.candle(in: review.series.candles, item: item) == bar.time)
    model.endReview()
    #expect(model.reviewFeed == nil && model.watchFeeds[item.id] === hidden)
}
