import Foundation
import Observation

enum DataProvider: String, Codable, CaseIterable {
    case automatic = "IBKR / Demo"
    case marketData = "MarketData.app"
    case csv = "CSV"
    case demo = "Demo"

    static let fallback: DataProvider = .automatic
    static let available = allCases
}

extension Instrument {
    var supportsMarketData: Bool { !isFuture && !isForex && market == nil }
    var marketSymbol: String { symbol.replacingOccurrences(of: " ", with: ".") }
}

/// A history-only provider cannot supply trades, order prices or forward-test events.
struct HistoricalFeed: Sendable {
    let provider: DataProvider
    let interval: Interval?
    let fetch: @Sendable (_ resolution: Interval, _ before: Int?, _ refresh: Bool) async throws -> [Candle]

    func resolution(for frame: Interval, preferred: Interval, split: Bool) throws -> Interval {
        guard let interval else { return preferred }
        guard !frame.isIntraday || (interval.isIntraday && frame.minutes.isMultiple(of: interval.minutes)
              && (!split || 30.isMultiple(of: interval.minutes))) else {
            throw HistoryError(message: "This CSV contains \(interval.rawValue) bars. Choose a compatible timeframe or import finer bars.")
        }
        return interval
    }
}

@Observable @MainActor
final class DataProviders {
    private let defaults: UserDefaults
    private let directory: URL
    private var overrides: [String: DataProvider]
    private(set) var imports: [String: CandleCSV]
    private(set) var us: DataProvider
    private(set) var hasKey: Bool
    private(set) var api: MarketDataAPI
    var credits: MarketCredits { api.credits }
    var refresh: RefreshSettings {
        didSet {
            credits.reserve = refresh.reserve
            defaults.set(try? JSONEncoder().encode(refresh), forKey: "marketDataRefresh")
            if oldValue.hybrid != refresh.hybrid || oldValue.extended != refresh.extended {
                priceModeChanged?()
            }
        }
    }
    // Invalidate only the affected feed when replacing a token or importing a new file.
    @ObservationIgnored var changed: ((_ replaced: DataProvider?, _ ticker: String?) -> Void)?
    @ObservationIgnored var priceModeChanged: (() -> Void)?
    var offlineDemo = false

    init(defaults: UserDefaults, directory: URL = URL.applicationSupportDirectory.appending(path: Edition.directory + "/Imports"),
         api: MarketDataAPI? = nil) {
        self.defaults = defaults
        self.directory = directory
        self.api = api ?? MarketDataAPI()
        refresh = defaults.data(forKey: "marketDataRefresh").flatMap {
            try? JSONDecoder().decode(RefreshSettings.self, from: $0)
        } ?? RefreshSettings()
        hasKey = api != nil || defaults.bool(forKey: "marketDataKeySaved")
        let saved = DataProvider(rawValue: defaults.string(forKey: "usDataProvider") ?? "")
        us = saved.flatMap { $0 != .csv && DataProvider.available.contains($0) ? $0 : nil } ?? .fallback
        overrides = defaults.data(forKey: "providerOverrides").flatMap {
            try? JSONDecoder().decode([String: DataProvider].self, from: $0)
        }?.filter { DataProvider.available.contains($0.value) } ?? [:]
        imports = defaults.data(forKey: "csvImports").flatMap {
            try? JSONDecoder().decode([String: CandleCSV].self, from: $0)
        } ?? [:]
        credits.reserve = max(0, refresh.reserve)
    }

    func choice(for instrument: Instrument) -> DataProvider? { overrides[instrument.id] }

    func provider(for instrument: Instrument) -> DataProvider {
        if offlineDemo { return .demo }
        let selected = overrides[instrument.id] ?? (instrument.supportsMarketData ? us : .fallback)
        if selected == .marketData && !instrument.supportsMarketData { return .fallback }
        return selected
    }

    func setUS(_ provider: DataProvider) {
        guard provider != .csv, DataProvider.available.contains(provider) else { return }
        us = provider
        defaults.set(us.rawValue, forKey: "usDataProvider")
        resume()
    }

    func set(_ provider: DataProvider?, for instrument: Instrument) {
        if let provider, !DataProvider.available.contains(provider) { return }
        guard provider != .marketData || instrument.supportsMarketData,
              provider != .csv || imports[instrument.id] != nil else { return }
        overrides[instrument.id] = provider
        defaults.set(try? JSONEncoder().encode(overrides), forKey: "providerOverrides")
        resume()
    }

    func resume() {
        offlineDemo = false
        changed?(nil, nil)
    }

    func updateToken(_ token: String?) throws {
        if let token, token.isEmpty || token.contains(where: \.isWhitespace) {
            throw HistoryError(message: "Paste the token without spaces or a Bearer prefix.")
        }
        try MarketDataKey.save(token)
        hasKey = token != nil
        defaults.set(hasKey, forKey: "marketDataKeySaved")
        credits.invalidated = true
        api = MarketDataAPI()
        credits.reserve = refresh.reserve
        changed?(.marketData, nil)
    }

    func importCSV(_ url: URL, instrument: Instrument, interval: Interval) async throws {
        let entry = try await CandleCSV.save(url, instrument: instrument, interval: interval, directory: directory)
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: entry.file(in: directory))
            throw CancellationError()
        }
        let old = imports.updateValue(entry, forKey: instrument.id)
        defaults.set(try? JSONEncoder().encode(imports), forKey: "csvImports")
        if let old { try? FileManager.default.removeItem(at: old.file(in: directory)) }
        if overrides[instrument.id] == .csv {
            offlineDemo = false
            changed?(.csv, instrument.id)
        } else {
            set(.csv, for: instrument)
        }
    }

    func removeCSV(for instrument: Instrument) throws {
        guard let entry = imports[instrument.id] else { return }
        let file = entry.file(in: directory)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        imports[instrument.id] = nil
        defaults.set(try? JSONEncoder().encode(imports), forKey: "csvImports")
        if overrides[instrument.id] == .csv { set(nil, for: instrument) }
    }

    func history(for instrument: Instrument) -> HistoricalFeed? {
        switch provider(for: instrument) {
        case .marketData:
            return HistoricalFeed(provider: .marketData, interval: nil) { [api, hasKey] frame, before, refresh in
                guard hasKey else { throw HistoryError(message: "Add your MarketData.app token in Settings → Market Data.") }
                return try await api.candles(instrument, resolution: frame, before: before, refresh: refresh)
            }
        case .csv:
            let entry = imports[instrument.id]
            return HistoricalFeed(provider: .csv, interval: entry?.interval) { [directory] _, _, _ in
                guard let entry else { throw HistoryError(message: "Import a CSV in Settings → Market Data.") }
                return try await entry.read(in: directory)
            }
        case .automatic, .demo: return nil
        }
    }
}
