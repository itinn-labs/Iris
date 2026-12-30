import Foundation

struct Interval: RawRepresentable, Hashable, Codable {
    let minutes: Int
    var seconds: Int { minutes * 60 }
    var isIntraday: Bool { minutes < 1440 }
    var weeklyLevels: Bool { minutes > 60 }
    var calendarUnit: Calendar.Component { self == .month ? .month : self == .week ? .weekOfYear : .day }
    var rawValue: String {
        if minutes == Self.month.minutes { return "1M" }
        if minutes == Self.week.minutes { return "1W" }
        if minutes == 1440 { return "1D" }
        return minutes.isMultiple(of: 60) ? "\(minutes / 60)h" : "\(minutes)m"
    }

    static let minute = Interval(1), five = Interval(5), fifteen = Interval(15), thirty = Interval(30)
    static let hour = Interval(60), fourHours = Interval(240), day = Interval(1440), week = Interval(7 * 1440)
    // Nominal length for sorting and sizing history requests. Boundaries use the exchange calendar.
    static let month = Interval(30 * 1440)
    static let defaults: [Interval] = [.minute, .five, .fifteen, .hour, .fourHours, .day, .week, .month]
    static let allCases = [1, 2, 3, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, 360, 480, 720, 1440].map(Interval.init) + [.week, .month]

    private init(_ minutes: Int) { self.minutes = minutes }

    init?(rawValue: String) {
        if rawValue == "1M" { self = .month; return }
        if rawValue == "1W" { self = .week; return }
        if rawValue == "1D" { self = .day; return }
        guard let n = Int(rawValue.dropLast()), (1...1439).contains(n) else { return nil }
        switch rawValue.last {
        case "m": self.init(n)
        case "h" where n < 24: self.init(n * 60)
        default: return nil
        }
    }

    // Daily source bars already carry their trading date. Only intraday
    // events such as fills need the evening CME session rolled forward.
    func calendarStart(_ stamp: Int, zone: TimeZone, cmeSession: Bool = false) -> Int {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = zone
        let date = Date(timeIntervalSince1970: Double(stamp + (cmeSession ? 7 * 3600 : 0)))
        let start = calendar.dateInterval(of: calendarUnit, for: date)!.start
        return Int(start.timeIntervalSince1970)
    }

    func offset(_ stamp: Int, by count: Int, zone: TimeZone) -> Int {
        guard !isIntraday, count != 0 else { return stamp + count * seconds }
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = zone
        let date = Date(timeIntervalSince1970: Double(stamp))
        return Int(calendar.date(byAdding: calendarUnit, value: count, to: date)!.timeIntervalSince1970)
    }
}

struct Instrument: Equatable, Identifiable {
    let symbol: String
    let name: String
    let demoPrice: Double
    var market: EuropeanMarket?
    var isForex = false
    // Keep existing US workspace keys and qualify overseas listings, e.g. IBIS:SAP.
    var id: String { market.map { "\($0.rawValue):\(symbol)" } ?? symbol }
    var hasName: Bool { name != "\(market?.name ?? "US") stock · \(symbol)" }
    var isFuture: Bool { market == nil && symbol == "MES" }
    var displaySymbol: String { isForex ? "\(symbol.prefix(3))/\(symbol.suffix(3))" : symbol }
    var pip: Double { currency == "JPY" ? 0.01 : 0.0001 }
    var tick: Double { isForex ? pip / 10 : (isFuture ? 0.25 : 0.01) }
    var decimals: Int { isForex ? (currency == "JPY" ? 3 : 5) : 2 }
    func formatPrice(_ price: Double) -> String {
        isForex ? String(format: "%.*f", decimals, price) : priceText(price)
    }
    // IDEALPRO reports an earlier daily break for NZD. Native daily bars
    // already carry their trading date, including during the evening.
    var sessionEndHour: Int { isForex && symbol == "NZDUSD" ? 13 : 17 }
    var tradingDayShift: Int { isFuture || isForex ? (24 - sessionEndHour) * 3600 : 0 }
    var contractDollarsPerPoint: Double? { id == "MES" ? 5 : nil }
    var zone: TimeZone { market?.zone ?? TimeZone(identifier: isFuture ? "America/Chicago" : "America/New_York")! }
    var venue: String { isForex ? "IDEALPRO" : market?.name ?? (isFuture ? "CME" : "SMART") }
    var currency: String { isForex ? String(symbol.suffix(3)) : market?.currency ?? "USD" }
    var sessionHours: String {
        if isForex { return "Sun–Fri · Daily break \(sessionEndHour):00–\(sessionEndHour):15 New York · Check IBKR for exceptions" }
        return market.map { "\($0.hours) \($0.city)" } ?? "09:30–16:00 New York"
    }
    var listing: String { "\(venue) · \(currency)" }

    static let catalog = [
        Instrument(symbol: "MES", name: "Micro E-mini S&P 500", demoPrice: 6248.75),
        Instrument(symbol: "QQQ", name: "Invesco QQQ Trust", demoPrice: 548.32),
        Instrument(symbol: "SPY", name: "SPDR S&P 500 ETF", demoPrice: 619.84),
        Instrument(symbol: "AAPL", name: "Apple", demoPrice: 210.14),
        Instrument(symbol: "NVDA", name: "NVIDIA", demoPrice: 158.46),
        Instrument(symbol: "MSFT", name: "Microsoft", demoPrice: 492.52),
        Instrument(symbol: "TSLA", name: "Tesla", demoPrice: 311.20),
        Instrument(symbol: "AMZN", name: "Amazon", demoPrice: 100),
        Instrument(symbol: "AMD", name: "Advanced Micro Devices", demoPrice: 100),
        Instrument(symbol: "GOOGL", name: "Alphabet · Class A", demoPrice: 100),
        Instrument(symbol: "GOOG", name: "Alphabet · Class C", demoPrice: 100),
        Instrument(symbol: "META", name: "Meta Platforms", demoPrice: 100),
        Instrument(symbol: "NFLX", name: "Netflix", demoPrice: 100),
        Instrument(symbol: "INTC", name: "Intel", demoPrice: 100),
        Instrument(symbol: "AVGO", name: "Broadcom", demoPrice: 100),
        Instrument(symbol: "TSM", name: "Taiwan Semiconductor ADR", demoPrice: 100),
        Instrument(symbol: "BRK B", name: "Berkshire Hathaway · Class B", demoPrice: 100),
        Instrument(symbol: "BRK A", name: "Berkshire Hathaway · Class A", demoPrice: 100),
        Instrument(symbol: "JPM", name: "JPMorgan Chase", demoPrice: 100),
        Instrument(symbol: "BAC", name: "Bank of America", demoPrice: 100),
        Instrument(symbol: "KO", name: "Coca-Cola", demoPrice: 100),
        Instrument(symbol: "VOW", name: "Volkswagen · Ordinary", demoPrice: 100, market: .xetra),
        Instrument(symbol: "VOW3", name: "Volkswagen · Preferred", demoPrice: 100, market: .xetra),
        Instrument(symbol: "VWAGY", name: "Volkswagen · Ordinary ADR", demoPrice: 100),
        Instrument(symbol: "VWAPY", name: "Volkswagen · Preferred ADR", demoPrice: 100),
        Instrument(symbol: "SAP", name: "SAP SE", demoPrice: 100, market: .xetra),
        Instrument(symbol: "SAP", name: "SAP SE · ADR", demoPrice: 100),
        Instrument(symbol: "SIE", name: "Siemens", demoPrice: 100, market: .xetra),
        Instrument(symbol: "BMW", name: "BMW", demoPrice: 100, market: .xetra),
        Instrument(symbol: "ASML", name: "ASML Holding", demoPrice: 100, market: .amsterdam),
        Instrument(symbol: "ASML", name: "ASML · NY Registry", demoPrice: 100),
        Instrument(symbol: "MC", name: "LVMH", demoPrice: 100, market: .paris),
        Instrument(symbol: "NESN", name: "Nestlé", demoPrice: 100, market: .zurich),
        Instrument(symbol: "VOO", name: "Vanguard S&P 500 ETF", demoPrice: 100),
        Instrument(symbol: "VTI", name: "Vanguard Total Stock Market ETF", demoPrice: 100),
        Instrument(symbol: "EURUSD", name: "Euro / US dollar", demoPrice: 1.08235, isForex: true),
        Instrument(symbol: "GBPUSD", name: "British pound / US dollar", demoPrice: 1.27132, isForex: true),
        Instrument(symbol: "USDJPY", name: "US dollar / Japanese yen", demoPrice: 149.385, isForex: true),
        Instrument(symbol: "USDCHF", name: "US dollar / Swiss franc", demoPrice: 0.89328, isForex: true),
        Instrument(symbol: "USDCAD", name: "US dollar / Canadian dollar", demoPrice: 1.36485, isForex: true),
        Instrument(symbol: "AUDUSD", name: "Australian dollar / US dollar", demoPrice: 0.65214, isForex: true),
        Instrument(symbol: "NZDUSD", name: "New Zealand dollar / US dollar", demoPrice: 0.61248, isForex: true)
    ]

    private static let aliases = [
        "IBIS:VOW": "VW", "IBIS:VOW3": "VW", "VWAGY": "VW", "VWAPY": "VW",
        "GOOGL": "GOOGLE", "GOOG": "GOOGLE",
        "META": "FACEBOOK", "TSM": "TSMC", "QQQ": "NASDAQ100"
    ]

    static func find(_ text: String, names: [String: String] = [:]) -> Instrument? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let parts = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard let market = EuropeanMarket(rawValue: String(parts[0])),
                  parts[1].wholeMatch(of: /[A-Z0-9][A-Z0-9. &-]{0,15}/) != nil else { return nil }
            return catalog.first { $0.id == key } ??
                Instrument(symbol: String(parts[1]), name: names[key] ?? "\(market.name) stock · \(parts[1])",
                           demoPrice: 100, market: market)
        }
        if key.wholeMatch(of: /[A-Z]{3}[.\/][A-Z]{3}/) != nil {
            let pair = String(key.prefix(3) + key.suffix(3))
            if let fx = catalog.first(where: { $0.isForex && $0.symbol == pair }) { return fx }
        }
        let symbol = key
        // IBKR uses a space for share classes, for example BRK B.
        guard symbol.wholeMatch(of: /[A-Z][A-Z0-9.-]{0,9}( [A-Z])?/) != nil else { return nil }
        return catalog.first { $0.id == symbol } ??
            Instrument(symbol: symbol, name: names[symbol] ?? "US stock · \(symbol)", demoPrice: 100)
    }

    private static func searchKey(_ text: String) -> String {
        text.folding(options: .diacriticInsensitive, locale: nil).uppercased().filter { $0.isLetter || $0.isNumber }
    }

    static func searchTerms(_ text: String) -> (text: String, xetra: Bool) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if query.hasSuffix(".DE") { return (String(query.dropLast(3)), true) }
        for prefix in ["IBIS:", "XETRA:"] where query.hasPrefix(prefix) {
            return (String(query.dropFirst(prefix.count)), true)
        }
        return (query, false)
    }

    static func matches(_ text: String, favorites: [String] = [], names: [String: String] = [:],
                        remote: [SymbolMatch] = [], allowDirect: Bool = true) -> [Instrument] {
        let (query, xetra) = searchTerms(text)
        var labels = names
        for row in remote where !row.name.isEmpty { labels[row.id] = row.name }
        var seen = Set<String>()
        var symbols = favorites + catalog.map(\.id)
        if !query.isEmpty { symbols += remote.map(\.id) + names.keys.sorted() }
        var all = symbols.compactMap { seen.insert($0).inserted ? find($0, names: labels) : nil }
        if xetra { all.removeAll { $0.market != .xetra && $0.market != .xetra2 } }
        guard !query.isEmpty else { return all }
        let key = searchKey(query)
        guard !key.isEmpty else { return [] }
        let hits = Set(remote.map(\.id))
        func rank(_ item: Instrument) -> Int {
            let symbol = searchKey(item.symbol)
            let alias = aliases[item.id] ?? ""
            let name = item.hasName ? searchKey(item.name) : ""
            if symbol == key { return 0 }
            if item.isForex && (key == "FX" || key == "FOREX" || symbol.hasSuffix(key) && key.count == 3) { return 1 }
            if alias == key || name == key { return 1 }
            if symbol.hasPrefix(key) { return 2 }
            if name.hasPrefix(key) || alias.hasPrefix(key) { return 3 }
            if name.contains(key) || hits.contains(item.id) { return 4 }
            return 5
        }
        let ranked = all.map { ($0, rank($0)) }.filter { $0.1 < 5 }
        var result = ranked.sorted { $0.1 < $1.1 }.map(\.0)
        // Keep manual entry for unknown symbols even when they prefix another ticker.
        if allowDirect, !query.contains(" "), let typed = find((xetra ? "IBIS:" : "") + query, names: names),
           result.isEmpty || (remote.isEmpty && key.count <= 5 && ranked.allSatisfy({ $0.1 > 1 })) {
            result.append(typed)
        }
        return result
    }
}

struct Candle: Codable, Equatable {
    let time: Int
    let open: Double
    var high: Double
    var low: Double
    var close: Double
    var volume: Double
    // End of uninterrupted source coverage for locally combined candles.
    var coveredUntil: Int?
    // YYYYMM of the closing contract. A monthly candle can span the roll.
    var mesExpiry: Int?

    func openingExpiry(_ interval: Interval) -> Int? {
        interval == .month && mesExpiry != nil ? MESRoll(at: time, daily: true).expiry : mesExpiry
    }
}

struct Series {
    private(set) var candles: [Candle] = []

    // Both history and streaming bars carry cumulative volume, including corrections.
    mutating func put(_ bar: Candle) {
        if let last = candles.last {
            if bar.time < last.time { return }
            if bar.time == last.time {
                candles[candles.count - 1] = bar
                return
            }
        }
        candles.append(bar)
    }

    mutating func replace(_ history: [Candle]) {
        candles.removeAll(keepingCapacity: true)
        for bar in history { put(bar) }
    }
}

func priceText(_ price: Double) -> String {
    price.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(2)))
}

func volumeText(_ value: Double) -> String {
    if value >= 1_000_000 { return String(format: "%.2fM", value / 1_000_000) }
    if value >= 1_000 { return String(format: "%.1fK", value / 1_000) }
    return String(format: "%.0f", value)
}
