import Foundation
import Observation

enum RefreshRate: Int, Codable, CaseIterable {
    case off = 0, minute = 1, five = 5, fifteen = 15, thirty = 30, hour = 60, twoHours = 120, daily = 1440

    var title: String {
        switch self {
        case .off: "Manual only"
        case .daily: "Daily after close"
        case .minute: "Every minute"
        case .hour: "Hourly"
        case .twoHours: "Every 2 hours"
        default: "Every \(rawValue) minutes"
        }
    }

    func updatesPerSession(extended: Bool) -> Int {
        if self == .off { return 0 }
        if self == .daily { return 1 }
        let minutes = extended ? 960 : 390
        return (minutes + rawValue - 1) / rawValue
    }

    func due(since last: Date?, at date: Date, extended: Bool) -> Bool {
        guard self != .off, let session = USRefreshSession(date) else { return false }
        if self == .daily {
            // The provider rolls completed stock sessions to historical after 15 minutes.
            if date >= session.roll { return (last ?? .distantPast) < session.roll }
            // The Mac may have slept through the close. Catch up once, even
            // across a weekend or early close, without replaying missed polls.
            guard let last, last < session.start else { return false }
            var day = session.start
            while day > last {
                guard let previous = TradingPeriods.eastern.date(byAdding: .day, value: -1, to: day) else { break }
                if let session = USRefreshSession(previous) { return last < session.roll }
                day = previous
            }
            return false
        }
        let hours = extended ? 240..<(session.close == 780 ? 1020 : 1200) : 570..<session.close
        guard hours.contains(session.minute) else { return false }
        guard let last else { return true }
        return date.timeIntervalSince(last) >= Double(rawValue * 60)
    }
}

struct RefreshSettings: Codable, Equatable {
    var candles = RefreshRate.daily
    var hybrid = false
    var prices = RefreshRate.minute
    var extended = false
    var reserve = 10

    func estimatedCredits(symbols: Int) -> Int {
        symbols * (candles.updatesPerSession(extended: extended) + (hybrid ? prices.updatesPerSession(extended: extended) : 0))
    }
}

struct USRefreshSession {
    let start: Date
    let close: Int
    let minute: Int
    var roll: Date { start.addingTimeInterval(Double(close + 16) * 60) }
    // Published NYSE full closures, in New York time.
    private static let closed: Set<Int> = [
        20260101, 20260119, 20260216, 20260403, 20260525, 20260619, 20260703, 20260907, 20261126, 20261225,
        20270101, 20270118, 20270215, 20270326, 20270531, 20270618, 20270705, 20270906, 20271125, 20271224,
        20280117, 20280221, 20280414, 20280529, 20280619, 20280704, 20280904, 20281123, 20281225
    ]

    init?(_ date: Date) {
        let calendar = TradingPeriods.eastern
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let day = parts.year! * 10000 + parts.month! * 100 + parts.day!
        guard !calendar.isDateInWeekend(date), !Self.closed.contains(day) else { return nil }
        start = calendar.startOfDay(for: date)
        close = TradingPeriods.equityClose(date)
        minute = parts.hour! * 60 + parts.minute!
    }

    static func regular(at date: Date) -> Bool {
        guard let session = Self(date) else { return false }
        return (570..<session.close).contains(session.minute)
    }
}

@MainActor @Observable
final class MarketRefresh {
    private(set) var busy = false
    private(set) var message: String?
    private(set) var lastSuccess: Date?
    private var retryAfter: Date?

    func run(_ stores: [MarketStore], providers: DataProviders, manual: Bool, now: Date = .now, alertPrices: [MarketStore] = []) async {
        guard !busy, !providers.credits.sleeping, manual || (retryAfter ?? .distantPast) <= now else { return }
        let options = providers.refresh
        let charts = stores.filter { $0.provider == .marketData }
        let visible = Set(charts.map(ObjectIdentifier.init))
        // The midpoint feed is only considered live during the US regular session.
        // Never spend background alert credits on snapshots we would discard.
        let extra = USRefreshSession.regular(at: now) ? alertPrices : []
        let targets = charts + extra.filter { $0.provider == .marketData && !visible.contains(ObjectIdentifier($0)) }
        guard !targets.isEmpty else { return }
        guard providers.hasKey else {
            if manual { message = "Add your MarketData.app token in Settings." }
            return
        }
        let candles = charts.filter {
            $0.canRefreshCandles && (manual || ($0.candleChecked == nil && options.candles != .off) ||
                options.candles.due(since: $0.candleChecked, at: now, extended: options.extended))
        }
        let quotes = targets.filter {
            options.hybrid && (manual || options.prices.due(since: $0.priceChecked, at: now, extended: options.extended))
        }
        guard !candles.isEmpty || !quotes.isEmpty else {
            if manual { message = "Charts are already loading." }
            return
        }
        busy = true
        defer { busy = false }
        let api = providers.api
        let selections = targets.map { ($0, $0.requestID) }
        let symbols = Set(quotes.map { $0.instrument.marketSymbol })
        let pages = Set(candles.map { $0.marketPage })
        do {
            // Check the whole grid before dispatch, then also guard each actual HTTP request.
            try await api.checkBalance(for: pages.count + symbols.count)
            guard !Task.isCancelled, api === providers.api, options == providers.refresh,
                  selections.allSatisfy({ $0.requestID == $1 }) else { return }
            retryAfter = nil
            message = nil
            let jobs = candles.map { store in
                Task { [id = store.requestID] in
                    guard id == store.requestID else { return nil as String? }
                    return await store.refreshCandles(at: now)
                }
            }
            var errors = [String]()
            if !symbols.isEmpty {
                do {
                    let prices = try await api.prices(symbols, extended: options.extended)
                    if api === providers.api && options == providers.refresh {
                        for (store, id) in selections where store.requestID == id && symbols.contains(store.instrument.marketSymbol) {
                            store.priceChecked = now
                            store.receiveMidpoint(prices[store.instrument.marketSymbol], now: now)
                        }
                        if prices.count < symbols.count { errors.append("Missing \(symbols.count - prices.count) midpoint prices.") }
                    }
                } catch is CancellationError {
                    errors.append("Price refresh interrupted.")
                } catch {
                    if api === providers.api && options == providers.refresh {
                        for (store, id) in selections where store.requestID == id && symbols.contains(store.instrument.marketSymbol) {
                            store.priceChecked = now
                            store.receiveMidpoint(nil)
                        }
                        errors.append(error.localizedDescription)
                    }
                }
            }
            for job in jobs {
                if let error = await job.value { errors.append(error) }
            }
            guard api === providers.api, options == providers.refresh, selections.contains(where: { $0.requestID == $1 }) else { return }
            message = errors.first
            if errors.isEmpty { lastSuccess = now }
        } catch {
            if !Task.isCancelled && api === providers.api && options == providers.refresh {
                message = error.localizedDescription
                retryAfter = min(now.addingTimeInterval(60), providers.credits.balance(at: now)?.reset ?? .distantFuture)
            }
        }
    }
}
