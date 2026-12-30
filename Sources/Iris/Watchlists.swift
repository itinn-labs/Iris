import Foundation
import Observation

struct Watchlist: Codable, Identifiable {
    enum Sort: String, Codable, CaseIterable {
        case price = "Price", change = "Day %", volume = "Volume"
    }

    var id = UUID()
    var name: String
    var symbols = [String]()
    var sort: Sort?
    var ascending = false

    func ordered(_ rows: [WatchQuote]) -> [WatchQuote] {
        guard let sort else { return rows }
        // Swift's stable sort preserves manual order for ties. Missing values always go last.
        return rows.sorted { a, b in
            guard let x = a.value(sort) else { return false }
            guard let y = b.value(sort) else { return true }
            return ascending ? x < y : x > y
        }
    }
}

@MainActor @Observable
final class Watchlists {
    private let defaults: UserDefaults
    private let settings: AppSettings
    private(set) var lists: [Watchlist]
    private var index: Int
    var current: Watchlist { lists[index] }
    var items: [Instrument] { current.symbols.compactMap { Instrument.find($0, names: settings.symbolNames) } }
    var sidebar: Bool {
        didSet { defaults.set(sidebar, forKey: "watchlistSidebar"); changed?() }
    }
    var studioVisible = false { didSet { changed?() } }
    var quickOpen = false { didSet { changed?() } }
    var visible: Bool { (sidebar && studioVisible) || quickOpen }
    @ObservationIgnored var changed: (() -> Void)?

    init(defaults: UserDefaults, settings: AppSettings) {
        self.defaults = defaults
        self.settings = settings
        let saved = defaults.data(forKey: "watchlists").flatMap { try? JSONDecoder().decode([Watchlist].self, from: $0) }
        let lists = saved.flatMap { $0.isEmpty ? nil : $0 } ?? [Watchlist(name: "My Watchlist")]
        self.lists = lists
        index = lists.firstIndex { $0.id.uuidString == defaults.string(forKey: "selectedWatchlist") } ?? 0
        sidebar = defaults.bool(forKey: "watchlistSidebar")
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(lists), forKey: "watchlists")
        defaults.set(current.id.uuidString, forKey: "selectedWatchlist")
        changed?()
    }

    func select(_ id: UUID) {
        guard let next = lists.firstIndex(where: { $0.id == id }), next != index else { return }
        index = next
        save()
    }

    func canName(_ name: String, rename: Bool) -> Bool {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !title.isEmpty && !lists.contains {
            (!rename || $0.id != current.id) && $0.name.caseInsensitiveCompare(title) == .orderedSame
        }
    }

    func name(_ name: String, rename: Bool) {
        guard canName(name, rename: rename) else { return }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if rename {
            lists[index].name = title
        } else {
            lists.append(Watchlist(name: title))
            index = lists.count - 1
        }
        save()
    }

    func deleteCurrent() {
        lists.remove(at: index)
        if lists.isEmpty { lists = [Watchlist(name: "My Watchlist")] }
        index = min(index, lists.count - 1)
        save()
    }

    func add(_ instruments: [Instrument]) {
        var ids = Set(current.symbols)
        for item in instruments where ids.insert(item.id).inserted {
            settings.remember(item)
            lists[index].symbols.append(item.id)
        }
        save()
    }

    func importFavorites() {
        add(settings.favorites.compactMap { Instrument.find($0, names: settings.symbolNames) })
    }

    func remove(_ symbol: String) {
        lists[index].symbols.removeAll { $0 == symbol }
        save()
    }

    func move(_ symbol: String, to position: Int) {
        guard current.sort == nil, current.symbols.indices.contains(position),
              let from = current.symbols.firstIndex(of: symbol), from != position else { return }
        lists[index].symbols.remove(at: from)
        lists[index].symbols.insert(symbol, at: position)
        save()
    }

    func sort(by column: Watchlist.Sort?) {
        let same = current.sort == column
        lists[index].sort = same && current.ascending ? nil : column
        lists[index].ascending = same && !current.ascending && column != nil
        save()
    }
}

struct WatchQuote: Identifiable {
    let instrument: Instrument
    var id: String { instrument.id }
    let price: Double?
    let change: Double?
    let volume: Double?
    let closes: [Double]
    let status: String

    init(instrument: Instrument, price: Double?, previous: Double?, bars: [Candle], interval: Interval, status: String) {
        self.instrument = instrument
        self.price = price
        self.status = status
        if let price, let previous, previous > 0 { change = (price - previous) / previous * 100 }
        else { change = nil }
        guard let last = bars.last, interval.isIntraday else {
            volume = !instrument.isForex && interval == .day ? bars.last?.volume : nil
            closes = []
            return
        }
        let day = instrument.historyDay(last.time)
        let session = bars.reversed().prefix { instrument.historyDay($0.time) == day }
        volume = instrument.isForex ? nil : session.reduce(0) { $0 + $1.volume }
        closes = session.reversed().map(\.close)
    }

    func value(_ column: Watchlist.Sort) -> Double? {
        switch column {
        case .price: price
        case .change: change
        case .volume: volume
        }
    }
}
