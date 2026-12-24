import Foundation
import Observation

struct CreditWindow: Equatable, Sendable {
    let limit: Int
    var remaining: Int
    let reset: Date

    init(limit: Int, remaining: Int, reset: Date) {
        self.limit = limit
        self.remaining = max(0, min(limit, remaining))
        self.reset = reset
    }

    init?(_ response: HTTPURLResponse) {
        func value(_ field: String) -> Int? {
            response.value(forHTTPHeaderField: "X-Api-Ratelimit-" + field).flatMap(Int.init)
        }
        guard let limit = value("Limit"), limit > 0, let left = value("Remaining"), let reset = value("Reset") else { return nil }
        self.init(limit: limit, remaining: left, reset: Date(timeIntervalSince1970: Double(reset)))
    }
}

struct MarketResponse: Sendable {
    let data: Data
    let status: Int
    let credits: CreditWindow?
    let consumed: Int?

    init(_ data: Data, _ status: Int, credits: CreditWindow? = nil, consumed: Int? = nil) {
        self.data = data
        self.status = status
        self.credits = credits
        self.consumed = consumed
    }

    var concurrencyLimit: Bool {
        guard status == 429, let body = try? JSONDecoder().decode([String: String].self, from: data) else { return false }
        return body["errmsg"]?.localizedCaseInsensitiveContains("concurrent") == true
    }
}

/// One budget for all requests using a token. Only the server can start a new window.
@MainActor @Observable
final class MarketCredits {
    nonisolated init() {}
    private(set) var window: CreditWindow?
    private(set) var pending = 0
    private(set) var blockedUntil: Date?
    private var blockedReason = ""
    private var projected: Int?
    private var generation = 0
    var sleeping = false {
        didSet {
            if sleeping {
                generation += 1
                discardBalance()
            }
        }
    }
    var reserve = 10
    var invalidated = false

    func balance(at now: Date) -> CreditWindow? {
        guard let window, window.reset > now else { return nil }
        return window
    }

    func discardBalance() {
        window = nil
        projected = nil
    }

    func check(_ cost: Int, now: Date = .now) throws {
        if invalidated || sleeping { throw CancellationError() }
        if let blockedUntil, blockedUntil > now {
            throw HistoryError(message: blockedReason)
        }
        guard cost > 0 else { return }
        guard let balance = balance(at: now) else {
            throw HistoryError(message: "Credit balance unavailable. Check your token and balance in Settings.")
        }
        guard balance.remaining - pending - max(0, reserve) >= cost else {
            throw HistoryError(message: "Refresh paused. Need \(cost) credits with \(reserve) reserved.")
        }
    }

    @discardableResult
    func begin(_ cost: Int) throws -> Int {
        try check(cost)
        if pending == 0 { projected = window?.remaining }
        pending += cost
        return generation
    }

    @discardableResult
    func finish(_ cost: Int, response: MarketResponse?, now: Date = .now, started: Int? = nil) -> Bool {
        pending -= cost
        guard !invalidated, !sleeping, started == nil || started == generation else { return false }
        // Bound the entire batch independently of server reply order. An earlier
        // header cannot account for another request whose response was lost.
        let charged = response == nil || response?.status == 200 || response?.status == 203
        let spent = charged ? max(0, response?.consumed ?? cost) : 0
        if let projected { self.projected = max(0, projected - spent) }
        if let updated = response?.credits, updated.reset > now {
            // HTTP/2 completions may arrive out of order. An older response must
            // never restore spent credits, even across a window boundary.
            if let current = window, current.reset > updated.reset { return true }
            if window?.reset != updated.reset { projected = nil }
            if window?.reset != updated.reset || updated.remaining <= (window?.remaining ?? 0) { window = updated }
        } else if let current = balance(at: now), charged {
            // A lost response may have reached the server.
            window?.remaining = max(0, current.remaining - spent)
        }
        if let projected, let current = window, projected < current.remaining { window?.remaining = projected }
        if let response, [401, 403, 429].contains(response.status) {
            let until: Date
            let reason: String
            switch response.status {
            case 401:
                until = .distantFuture
                reason = "Invalid MarketData.app token. Update it in Settings."
            case 403:
                until = now.addingTimeInterval(300)
                reason = "MarketData.app denied access. Check other devices. Requests paused for five minutes."
            case 429 where response.concurrencyLimit:
                until = now.addingTimeInterval(60)
                reason = "Too many concurrent requests. MarketData.app paused for one minute."
            default:
                until = balance(at: now)?.reset ?? now.addingTimeInterval(60)
                reason = "MarketData.app credit limit reached. Waiting for reset."
            }
            if until > (blockedUntil ?? .distantPast) {
                blockedUntil = until
                blockedReason = reason
            }
        }
        return true
    }
}

struct MarketMidpoint: Equatable, Sendable {
    let price: Double
    let previousClose: Double?
    let updated: Date

    func status(at now: Date) -> String {
        let age = now.timeIntervalSince(updated)
        if age >= 15 * 60 { return "Delayed mid" }
        guard age >= -5, age <= 90, USRefreshSession.regular(at: now), USRefreshSession.regular(at: updated) else {
            return "Stale mid"
        }
        return "Live mid"
    }
}
