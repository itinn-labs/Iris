import Foundation
import Observation

struct AlertQuote {
    enum Source: String, Codable, CaseIterable {
        case broker = "IBKR"
        case midpoint = "MarketData.app mid"
        case demo = "Demo"
    }

    let source: Source
    let price: Double
    let previous: Double?
    let time: Date

    var change: Double? {
        guard let previous, previous.isFinite, previous > 0 else { return nil }
        return (price - previous) / previous * 100
    }
}

struct AlertSilence: Codable, Equatable {
    var until: Date?
    func active(at date: Date) -> Bool { until.map { date < $0 } ?? true }
    var description: String {
        guard let until else { return "Muted" }
        return "Snoozed until " + until.formatted(date: .omitted, time: .shortened)
    }
}

struct AlertRule: Codable, Identifiable, Equatable {
    enum Metric: String, Codable, CaseIterable {
        case price = "Price", movement = "Day %", indicator = "Indicator", strategy = "Strategy"
        var usesBars: Bool { self == .indicator || self == .strategy }
    }

    var id = UUID()
    let symbol: String
    var source: AlertQuote.Source
    var metric: Metric = .price
    var upward = true
    var threshold: Double
    var repeating = false
    var enabled = true
    var matchedAt: Date?
    var signal: SignalAlert?
    var priceInterval: Interval?
    var expiresAt: Date?
    var silence: AlertSilence?

    enum Status: String, CaseIterable {
        case active = "Active", paused = "Paused", triggered = "Triggered", expired = "Expired"
    }

    func status(at now: Date) -> Status {
        if !enabled && matchedAt != nil { return .triggered }
        if let expiresAt, expiresAt <= now { return .expired }
        return enabled ? .active : .paused
    }

    var valid: Bool {
        if metric.usesBars {
            guard source != .midpoint, let signal, signal.kind.strategy == (metric == .strategy),
                  let item = Instrument.find(symbol) else { return false }
            return signal.issue(for: item) == nil
        }
        guard signal == nil, threshold.isFinite, threshold > 0 else { return false }
        return metric != .movement || upward || threshold <= 100
    }

    var condition: String {
        switch metric {
        case .indicator, .strategy: signal?.title ?? "Candle alert"
        case .price: "Price \(upward ? "≥" : "≤") \(Instrument.find(symbol)?.formatPrice(threshold) ?? priceText(threshold))"
        case .movement: "Day \(upward ? "≥ +" : "≤ −")\(priceText(threshold))%"
        }
    }

    func level(previous: Double?) -> Double? {
        guard !metric.usesBars else { return nil }
        guard metric == .movement else { return threshold }
        guard let previous, previous.isFinite, previous > 0 else { return nil }
        return previous * (1 + (upward ? threshold : -threshold) / 100)
    }
}

struct AlertHit: Identifiable, Codable {
    var id = UUID()
    let rule: AlertRule
    let price: Double
    let change: Double?
    let time: Date
    var event: String?
    var candleStart: Int?
    var demoBars: [Candle]?
    var compressedBars: Data?
    var demoInterval: Interval?
    var silenced: Bool?
    var read: Bool?
    var interval: Interval { rule.signal?.interval ?? demoInterval ?? rule.priceInterval ?? .five }

    // Encode the immutable demo chart once. A busy History can hold 8,000 bars.
    // Earlier previews stored the candle array directly.
    mutating func packSnapshot() {
        guard let demoBars, let data = try? JSONEncoder().encode(demoBars),
              let packed = try? (data as NSData).compressed(using: .lzfse) else { return }
        compressedBars = packed as Data
        self.demoBars = nil
    }

    var reviewBars: [Candle]? {
        if let demoBars { return demoBars }
        guard let compressedBars, let data = try? (compressedBars as NSData).decompressed(using: .lzfse) else { return nil }
        return try? JSONDecoder().decode([Candle].self, from: data as Data)
    }

    var detail: String {
        let formatted = Instrument.find(rule.symbol)?.formatPrice(price) ?? priceText(price)
        if let event { return "\(event) · \(formatted) · \(rule.source.rawValue)" }
        let movement = change.map { "  (\($0 > 0 ? "+" : "")\(priceText($0))%)" } ?? ""
        return "\(formatted)\(movement) · \(rule.source.rawValue)"
    }
}

@MainActor @Observable
final class AlertBook {
    private struct Saved: Codable {
        var rules = [AlertRule]()
        var history = [AlertHit]()
        var unread = false
        var silence: AlertSilence?
    }
    private let defaults: UserDefaults
    private var state: Saved
    private var indexed = [String: [(offset: Int, element: AlertRule)]]()
    @ObservationIgnored private var lastSeen = [UUID: Date]()
    @ObservationIgnored var changed: ((AlertRule?) -> Void)?
    @ObservationIgnored var deliver: ((AlertHit) -> Void)?
    @ObservationIgnored var openHit: ((AlertHit) -> Void)?
    @ObservationIgnored var showPanel: ((Instrument, Double?, Bool, MarketStore?) -> Void)?

    func present(_ item: Instrument, _ price: Double?, _ create: Bool, from store: MarketStore? = nil) {
        showPanel?(item, price, create, store)
    }
    let notifications = AlertNotifications()

    var rules: [AlertRule] { state.rules }
    var history: [AlertHit] { state.history }
    var unread: Bool { state.unread }
    var unreadCount: Int { history.filter { $0.read == false }.count }
    var silence: AlertSilence? { state.silence }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        state = defaults.data(forKey: "priceAlerts").flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        // Pre-0.3 previews tracked unread history with one flag.
        for i in state.history.indices {
            state.history[i].packSnapshot()
            if state.history[i].read == nil { state.history[i].read = !state.unread || i != 0 }
        }
        indexRules()
        expire(at: .now)
    }

    // Chart levels and watchlist bells only depend on enabled definitions.
    // Keep repeating crossings and history changes from redrawing every tile.
    private func indexRules() {
        indexed = Dictionary(grouping: state.rules.enumerated().filter { $0.element.enabled }) { $0.element.symbol }
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(state), forKey: "priceAlerts")
    }

    func markRead() {
        guard unread else { return }
        for i in state.history.indices { state.history[i].read = true }
        state.unread = false
        persist()
    }

    func open(_ hit: AlertHit) {
        if let i = state.history.firstIndex(where: { $0.id == hit.id }), state.history[i].read == false {
            state.history[i].read = true
            state.unread = unreadCount > 0
            persist()
        }
        openHit?(hit)
    }

    func respond(to id: UUID, action: AlertNotifications.Action, now: Date = .now) -> Bool {
        guard let hit = history.first(where: { $0.id == id }) else { return false }
        switch action {
        case .open: open(hit)
        case .mute, .snooze:
            guard hit.rule.repeating, let current = rules.first(where: { $0.id == hit.rule.id }),
                  current.repeating, current.condition == hit.rule.condition, current.source == hit.rule.source,
                  current.signal == hit.rule.signal else { return false }
            silence(AlertSilence(until: action == .mute ? nil : now.addingTimeInterval(900)), ruleID: current.id)
        }
        return true
    }

    func clearHistory() {
        notifications.remove(history)
        state.history = []
        state.unread = false
        persist()
    }

    // Muting affects delivery only. Keep the crossing latch and candle cursor intact.
    func silence(_ value: AlertSilence?, ruleID: UUID? = nil) {
        if let ruleID {
            guard let index = state.rules.firstIndex(where: { $0.id == ruleID }) else { return }
            state.rules[index].silence = value
        } else {
            state.silence = value
        }
        persist()
    }

    func expire(at now: Date) {
        var changedRules = false
        for i in state.rules.indices where state.rules[i].enabled && state.rules[i].status(at: now) == .expired {
            state.rules[i].enabled = false
            state.rules[i].matchedAt = nil
            changedRules = true
        }
        if changedRules {
            indexRules()
            persist()
            changed?(nil)
        }
    }

    func active(for symbol: String) -> [AlertRule] {
        let now = Date()
        return (indexed[symbol] ?? []).compactMap { _, rule in
            rule.status(at: now) == .active ? rule : nil
        }
    }

    func save(_ rule: AlertRule) {
        guard rule.valid else { return }
        var fresh = rule
        fresh.matchedAt = nil
        if fresh.status(at: .now) == .expired { fresh.enabled = false }
        lastSeen[rule.id] = nil
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            state.rules[index] = fresh
        } else {
            state.rules.insert(fresh, at: 0)
        }
        indexRules()
        persist()
        changed?(fresh.enabled ? fresh : nil)
    }

    func toggle(_ rule: AlertRule) {
        var next = rule
        if next.status(at: .now) == .expired {
            next.expiresAt = nil
            next.enabled = true
        } else {
            next.enabled.toggle()
        }
        save(next)
    }

    func remove(_ rule: AlertRule) {
        state.rules.removeAll { $0.id == rule.id }
        indexRules()
        lastSeen[rule.id] = nil
        persist()
        changed?(nil)
    }

    // Only transitions change disk state. A repeat stays latched across reconnects and restarts.
    func observe(_ quote: AlertQuote, for item: Instrument, now: Date, chart: MarketStore? = nil) {
        guard quote.price.isFinite, quote.price > 0,
              (-5...MarketStore.freshness).contains(now.timeIntervalSince(quote.time)) else { return }
        var hits = [AlertHit]()
        var modified = false
        for (index, _) in indexed[item.id] ?? [] {
            let rule = state.rules[index]
            guard rule.status(at: now) == .active, rule.source == quote.source,
                  let level = rule.level(previous: quote.previous), level.isFinite,
                  quote.time >= (lastSeen[rule.id] ?? rule.matchedAt ?? .distantPast) else { continue }
            lastSeen[rule.id] = quote.time
            // Treat a price exactly on a percentage boundary as a match despite binary rounding.
            let matches = rule.upward ? quote.price >= level.nextDown : quote.price <= level.nextUp
            if !matches {
                if rule.matchedAt != nil {
                    state.rules[index].matchedAt = nil
                    modified = true
                }
                continue
            }
            if let last = rule.matchedAt,
               rule.metric == .price || item.historyDay(Int(last.timeIntervalSince1970)) == item.historyDay(Int(quote.time.timeIntervalSince1970)) {
                continue
            }
            state.rules[index].matchedAt = quote.time
            state.rules[index].enabled = rule.repeating
            var hit = AlertHit(rule: rule, price: quote.price, change: quote.change, time: quote.time)
            if quote.source == .demo, let chart, chart.source == .demo, chart.instrument.id == item.id {
                hit.demoBars = Array(chart.series.candles.suffix(80))
                hit.demoInterval = chart.interval
                hit.candleStart = hit.demoBars?.last?.time
            }
            hits.append(hit)
            modified = true
        }
        guard modified else { return }
        record(hits, at: now)
    }

    func recordSignal(_ rule: AlertRule, input: SignalInput, event: String, now: Date = .now) {
        guard rule.metric.usesBars, input.item.id == rule.symbol,
              let index = rules.firstIndex(where: { $0.id == rule.id }),
              input.closed > (rule.matchedAt ?? .distantPast), let bar = input.bars.last else { return }
        let current = rules[index]
        guard current.status(at: now) == .active, current.signal == rule.signal,
              current.source == rule.source, current.matchedAt == rule.matchedAt else { return }
        state.rules[index].matchedAt = input.closed
        state.rules[index].enabled = current.repeating
        record([AlertHit(rule: current, price: bar.close, change: nil, time: input.closed,
                         event: event, candleStart: bar.time,
                         demoBars: current.source == .demo ? Array(input.bars.suffix(80)) : nil)], at: now)
    }

    private func record(_ events: [AlertHit], at date: Date) {
        let hits = events.map { hit in
            var saved = hit
            saved.packSnapshot()
            let quiet = silence?.active(at: date) == true || hit.rule.silence?.active(at: date) == true
            saved.silenced = quiet
            saved.read = quiet
            return saved
        }
        if !hits.isEmpty {
            state.history = Array((hits + state.history).prefix(100))
            state.unread = unreadCount > 0
        }
        let completed = hits.contains { !$0.rule.repeating }
        if completed { indexRules() }
        persist()
        for hit in hits where hit.silenced != true { deliver?(hit) }
        if completed { changed?(nil) }
    }
}

struct AlertLayer {
    let levels: [Double]
    let present: (Double?) -> Void
}

extension StudioModel {
    func alertLayer(for store: MarketStore) -> AlertLayer {
        let item = store.instrument
        let source = alertSource(for: item)
        let levels = alerts.active(for: item.id).compactMap { rule in
            rule.source == source ? rule.level(previous: store.previousClose) : nil
        }
        return AlertLayer(levels: levels) { [weak alerts, weak store] price in
            alerts?.present(item, price, price != nil, from: store)
        }
    }
}
