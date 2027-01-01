import Foundation

struct SymbolMatch: Decodable, Equatable, Sendable {
    let symbol: String
    let name: String
    let exchange: String
    var id: String { EuropeanMarket(rawValue: exchange) == nil ? symbol : "\(exchange):\(symbol)" }
}

struct BrokerEvent: Decodable, Sendable {
    var id = 0
    var kind: String
    var detail: String?
    var zone: String?
    var value: Double?
    var bars: [Candle]?
    var symbols: [SymbolMatch]?
    var accounts: [String]?
    var portfolio: PortfolioSnapshot?
    var token: String?
    var listing: BrokerListing?
}

@MainActor
final class Broker {
    enum Role: String { case readOnly = "iris-ib", paper = "iris-ib-paper" }
    let role: Role
    init(_ role: Role = .readOnly) { self.role = role }

    private(set) var lastResponse = Date()
    private let helper = Process()
    private let input = Pipe()
    private var reader: Task<Void, Never>?
    private var searches: [Int: AsyncStream<[SymbolMatch]>.Continuation] = [:]
    private var nextSearch = ContinuousClock.now
    private var pages: [Int: AsyncStream<BrokerEvent>.Continuation] = [:]
    private var nextPage = ContinuousClock.now

    func connect(port: Int, onEvent: @escaping @MainActor (BrokerEvent) -> Void) throws {
        let output = Pipe()
        helper.executableURL = Bundle.main.executableURL!.deletingLastPathComponent()
            .appendingPathComponent(role.rawValue)
        helper.arguments = role == .paper ? [String(port), "--paper"] : [String(port)]
        helper.standardInput = input
        helper.standardOutput = output
        helper.standardError = FileHandle.nullDevice
        try helper.run()
        let deliver: @MainActor @Sendable (BrokerEvent) -> Void = { [weak self] event in
            self?.lastResponse = Date()
            if event.kind == "heartbeat" { return }
            if event.kind == "older" || event.kind == "olderError" {
                self?.pages[event.id]?.yield(event)
            } else if event.kind == "symbols" || event.kind == "symbolError" {
                let search = self?.searches[event.id]
                if event.kind == "symbols" { search?.yield(event.symbols ?? []) }
                search?.finish()
            } else {
                onEvent(event)
            }
        }
        reader = Task.detached {
            let decoder = JSONDecoder()
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    if Task.isCancelled { return }
                    let message = try decoder.decode(BrokerEvent.self, from: Data(line.utf8))
                    await deliver(message)
                }
            } catch { /* Treat a broken pipe or malformed stream as a disconnect. */ }
            if !Task.isCancelled { await onEvent(BrokerEvent(kind: "disconnect")) }
        }
    }

    private var nextOverview = ContinuousClock.now

    // Each new tile requests history and quotes. Space starts out across the shared socket.
    func waitForOverviewSlot() async throws {
        while ContinuousClock.now < nextOverview { try await Task.sleep(until: nextOverview, clock: .continuous) }
        try Task.checkCancellation()
        nextOverview = .now + .milliseconds(150)
    }

    func subscribe(id: Int, instrument: Instrument, interval: Interval, days: Int?,
                   compareTo: Int? = nil, before: Int? = nil, expiry: String? = nil, extended: Bool = false,
                   smart: Bool = false, preload: Bool = false, quotesOnly: Bool = false) throws {
        guard !preload || role == .readOnly else { throw CancellationError() }
        struct Request: Encodable {
            let id: Int
            let symbol: String
            let exchange: String?
            let smart: Bool
            let interval: String
            let days: Int?
            let compareTo: Int?
            let before: Int?
            let expiry: String?
            let extended: Bool
            let preload: Bool
            let quotesOnly: Bool
        }
        let query = Request(id: id, symbol: instrument.symbol, exchange: instrument.isForex ? "IDEALPRO" : instrument.market?.rawValue, smart: smart,
                            interval: interval.rawValue, days: days,
                            compareTo: compareTo, before: before, expiry: expiry, extended: extended, preload: preload, quotesOnly: quotesOnly)
        try send(query)
    }

    func portfolio(_ action: String, id: Int, slot: Int) throws {
        struct Request: Encodable { let portfolio: String; let id, slot: Int }
        try send(Request(portfolio: action, id: id, slot: slot))
    }

    func paper(_ request: PaperRequest) throws {
        guard role == .paper else { throw CancellationError() }
        try send(request)
    }

    private func send(_ query: some Encodable) throws {
        var data = try JSONEncoder().encode(query)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func historySource(parent: Int, instrument: Instrument, contract: String, interval: Interval,
                       smart: Bool, cache: HistoryCache) -> HistorySource {
        // A separate namespace keeps old single-expiry pages out of the continuous series.
        let key = HistorySource.Key(provider: instrument.isForex ? "ibkr-idealpro-midpoint" : "ibkr-trades", listing: instrument.id + (smart ? "@SMART" : ""),
                                    contract: instrument.isFuture ? "MES-CME-lead-raw-v1" : contract, interval: interval)
        return HistorySource(key: key) { [weak self] first in
            guard let self else { throw CancellationError() }
            // A partial cache can end between two normal history pages.
            let limit = interval == .minute ? 5 : interval.minutes <= 5 ? 10 : 20
            let days = await cache.overlapDays(key, instrument: instrument, until: first.time - 1, limit: limit)
            if instrument.isFuture {
                return try await MESRoll.older(before: first.time, interval: interval) { expiry, before in
                    try await self.older(parent: parent, before: before, days: days, expiry: String(expiry))
                }
            }
            return try await self.older(parent: parent, before: first.time, days: days)
        }
    }

    func exitHistory(parent: Int, side: String, stamp: Int, days: Int?) async throws -> [Candle] {
        guard role == .readOnly else { throw CancellationError() }
        return try await older(parent: parent, before: stamp, days: days, replay: side)
    }

    private func older(parent: Int, before: Int, days: Int?, expiry: String? = nil, replay: String? = nil) async throws -> [Candle] {
        // Share the request rate across all charts on this connection.
        while ContinuousClock.now < nextPage { try await Task.sleep(until: nextPage, clock: .continuous) }
        try Task.checkCancellation()
        struct Page: Encodable {
            let id, olderFor, before: Int
            let days: Int?
            let expiry, replay: String?
            let ticks: Bool
        }
        let id = MarketStore.allocateID()
        let (stream, continuation) = AsyncStream<BrokerEvent>.makeStream()
        pages[id] = continuation
        let timeout = Task {
            try await Task.sleep(for: .seconds(replay != nil ? 12 : (expiry == nil ? 60 : 120)))
            continuation.finish()
        }
        defer { timeout.cancel(); pages[id] = nil; continuation.finish() }
        try send(Page(id: id, olderFor: parent, before: before, days: days, expiry: expiry, replay: replay,
                      ticks: replay != nil && days == nil))
        nextPage = .now + .milliseconds(500)
        for await event in stream {
            if event.kind == "olderError" { throw HistoryError(message: event.detail ?? "History unavailable") }
            return event.bars ?? []
        }
        cancel(id: id)
        try Task.checkCancellation()
        throw HistoryError(message: "History request timed out")
    }

    func search(_ pattern: String) async throws -> [SymbolMatch]? {
        // TWS requires a full second between symbol requests across all windows.
        while ContinuousClock.now < nextSearch { try await Task.sleep(until: nextSearch, clock: .continuous) }
        try Task.checkCancellation()
        struct Request: Encodable { let id: Int; let search: String }
        let id = MarketStore.allocateID()
        let (stream, continuation) = AsyncStream<[SymbolMatch]>.makeStream()
        searches[id] = continuation
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            continuation.finish()
        }
        defer { timeout.cancel(); searches[id] = nil }
        try send(Request(id: id, search: pattern))
        nextSearch = .now + .milliseconds(1050)
        for await rows in stream { return rows }
        return nil
    }

    func cancel(id: Int) {
        let line = "{\"id\":\(id),\"cancel\":true}\n"
        try? input.fileHandleForWriting.write(contentsOf: Data(line.utf8))
    }

    func stop() {
        reader?.cancel()
        for page in pages.values { page.finish() }
        for search in searches.values { search.finish() }
        try? input.fileHandleForWriting.close()
        if helper.isRunning { helper.terminate() }
    }
}
