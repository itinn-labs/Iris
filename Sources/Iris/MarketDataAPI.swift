import Foundation
import Security

enum MarketDataKey {
    // Keep this service and account stable across bundle IDs. Reuse the original item
    // with macOS permission, without copying a token through preferences.
    private static var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Edition.tokenService,
        kSecAttrAccount as String: "personal-token"
    ] }

    static func read() throws -> String {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, let key = String(data: data, encoding: .utf8) else {
            throw HistoryError(message: "Enter your MarketData.app token in Settings → Market Data or allow Keychain access.")
        }
        return key
    }

    static func save(_ token: String?) throws {
        let status: OSStatus
        if let token {
            let attributes: [String: Any] = [kSecValueData as String: Data(token.utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
            let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            status = update == errSecItemNotFound
                ? SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil) : update
        } else {
            status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
        }
        guard status == errSecSuccess else { throw HistoryError(message: "Couldn’t update the token in Keychain.") }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// One client per Studio. Identical panes share a request and a bounded, device-only cache.
actor MarketDataAPI {
    typealias Transport = @Sendable (URLRequest) async throws -> MarketResponse
    nonisolated let credits = MarketCredits()
    private var checking: Task<Void, Error>?
    private let key: @Sendable () throws -> String
    private let transport: Transport
    private var cache: [URL: (expires: Date, bars: [Candle])] = [:]
    private var pending: [URL: Task<[Candle], Error>] = [:]

    init(key: @escaping @Sendable () throws -> String = { try MarketDataKey.read() },
         transport: @escaping Transport = MarketDataAPI.download) {
        self.key = key
        self.transport = transport
    }

    static func download(_ request: URLRequest) async throws -> MarketResponse {
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let consumed = http.value(forHTTPHeaderField: "X-Api-Ratelimit-Consumed").flatMap(Int.init)
        return MarketResponse(data, http.statusCode, credits: CreditWindow(http), consumed: consumed)
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config)
    }()

    func checkBalance(for cost: Int, force: Bool = false) async throws {
        let known = await credits.balance(at: .now) != nil
        if let checking {
            try await checking.value
        } else if force || !known {
            let task = Task {
                do {
                    let response = try await request(URL(string: "https://api.marketdata.app/user/")!, cost: 0)
                    guard let reported = response.credits, reported.reset > .now else {
                        throw HistoryError(message: "MarketData.app did not report a current credit balance.")
                    }
                } catch {
                    // A failed recheck must not authorize requests against a previous balance.
                    await credits.discardBalance()
                    throw error
                }
            }
            checking = task
            defer { checking = nil }
            try await task.value
        }
        try await credits.check(cost)
    }

    private func request(_ url: URL, cost: Int) async throws -> MarketResponse {
        if cost > 0 { try await checkBalance(for: cost) }
        try Task.checkCancellation()
        var req = URLRequest(url: url)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        req.setValue("Iris-macOS/\(version)", forHTTPHeaderField: "User-Agent")
        req.setValue("Bearer \(try key())", forHTTPHeaderField: "Authorization")
        let started = try await credits.begin(cost)
        let response: MarketResponse
        do { response = try await transport(req) }
        catch {
            guard await credits.finish(cost, response: nil, started: started) else { throw CancellationError() }
            throw HistoryError(message: "MarketData.app connection failed. Check your network and retry.")
        }
        guard await credits.finish(cost, response: response, started: started) else { throw CancellationError() }
        if [401, 403, 429].contains(response.status) { try await credits.check(0) }
        try Self.validate(status: response.status)
        return response
    }

    func candles(_ instrument: Instrument, resolution: Interval, before: Int?, refresh: Bool) async throws -> [Candle] {
        guard instrument.supportsMarketData else {
            throw HistoryError(message: "MarketData.app supports US stocks and ETFs in Iris.")
        }
        let symbol = instrument.marketSymbol
        let size = resolution == .day ? "D" : String(resolution.minutes)
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.marketdata.app"
        parts.path = "/v1/stocks/candles/\(size)/\(symbol)/"
        var items = [URLQueryItem(name: "countback", value: "1000"),
                     URLQueryItem(name: "adjustsplits", value: "true"),
                     URLQueryItem(name: "adjustdividends", value: "false")]
        if resolution.isIntraday {
            items += [URLQueryItem(name: "premarket", value: "true"), URLQueryItem(name: "postmarket", value: "true")]
        }
        if let before { items.append(URLQueryItem(name: "to", value: String(before - 1))) }
        parts.queryItems = items
        guard let url = parts.url else { throw HistoryError(message: "Invalid ticker.") }
        if !refresh, let hit = cache[url], hit.expires > Date() { return hit.bars }
        if let task = pending[url] { return try await task.value }
        try Task.checkCancellation()
        let task = Task {
            let response = try await request(url, cost: 1)
            let rows = try Self.decode(response.data, status: response.status, before: before)
            // Validate before publishing to other panes waiting on this same request.
            if before == nil, let latest = cache[url]?.bars.last, (rows.last?.time ?? 0) < latest.time {
                throw HistoryError(message: "Older snapshot received. Kept the newer chart.")
            }
            return rows
        }
        pending[url] = task
        defer { pending[url] = nil }
        let rows = try await task.value
        if cache.count >= 64, let oldest = cache.min(by: { $0.value.expires < $1.value.expires }) { cache[oldest.key] = nil }
        cache[url] = (Date().addingTimeInterval(before == nil ? 300 : 3600), rows)
        return rows
    }

    private struct Reply: Decodable {
        let s: String
        let t: [Int]?
        let o, h, l, c, v: [Double]?
    }

    func prices(_ symbols: Set<String>, extended: Bool) async throws -> [String: MarketMidpoint] {
        guard !symbols.isEmpty else { return [:] }
        var parts = URLComponents(string: "https://api.marketdata.app/v1/stocks/prices/")!
        parts.queryItems = [URLQueryItem(name: "symbols", value: symbols.sorted().joined(separator: ",")),
                            URLQueryItem(name: "extended", value: String(extended))]
        guard let url = parts.url, url.absoluteString.utf8.count < 4094 else {
            throw HistoryError(message: "Too many symbols for a single price request.")
        }
        let response = try await request(url, cost: symbols.count)
        struct Prices: Decodable {
            let s: String
            let symbol: [String]?
            let mid, change: [Double?]?
            let updated: [Int?]?
        }
        let invalid = HistoryError(message: "Invalid MarketData.app price response.")
        guard let reply = try? JSONDecoder().decode(Prices.self, from: response.data) else { throw invalid }
        if reply.s == "no_data" { return [:] }
        guard reply.s == "ok", let names = reply.symbol, let mid = reply.mid, let updated = reply.updated,
              names.count == mid.count, mid.count == updated.count,
              reply.change == nil || reply.change?.count == names.count else { throw invalid }
        var result = [String: MarketMidpoint]()
        for i in names.indices where symbols.contains(names[i]) {
            guard let price = mid[i], price > 0, price < 1e12, let stamp = updated[i],
                  stamp > 0, stamp <= Int(Date.now.timeIntervalSince1970) + 60 else { continue }
            let previous = reply.change?[i].map { price - $0 }
            result[names[i]] = MarketMidpoint(price: price, previousClose: previous,
                                             updated: Date(timeIntervalSince1970: Double(stamp)))
        }
        return result
    }

    private static func validate(status: Int) throws {
        switch status {
        case 401: throw HistoryError(message: "Invalid MarketData.app token. Update it in Settings.")
        case 402: throw HistoryError(message: "Your MarketData.app plan does not include this history.")
        case 403: throw HistoryError(message: "MarketData.app denied access. Check your account and other devices.")
        case 429: throw HistoryError(message: "MarketData.app credit limit reached. Retry after your credits reset.")
        case 200...299: break
        default: throw HistoryError(message: "MarketData.app request failed (HTTP \(status)).")
        }
    }

    static func decode(_ data: Data, status: Int, before: Int?) throws -> [Candle] {
        try validate(status: status)
        if status == 204 { return [] }
        let invalid = HistoryError(message: "Invalid MarketData.app candle response.")
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw invalid }
        if reply.s == "no_data" { return [] }
        guard reply.s == "ok", let t = reply.t, let o = reply.o, let h = reply.h, let l = reply.l,
              let c = reply.c, let v = reply.v, [o,h,l,c,v].allSatisfy({ $0.count == t.count }) else { throw invalid }
        var result = [Candle]()
        for i in t.indices {
            let bar = Candle(time: t[i], open: o[i], high: h[i], low: l[i], close: c[i], volume: v[i])
            guard bar.validHistory, i == 0 || t[i] > t[i-1] else { throw invalid }
            if t[i] < (before ?? Int.max) { result.append(bar) }
        }
        return result
    }
}
