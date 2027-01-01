import Foundation

enum TradingHours: String, Codable, CaseIterable {
    case regular = "Regular hours"
    case extended = "Extended hours"

    var short: String { self == .regular ? "RTH" : "EXT" }
}

enum SessionChoice: String, Codable, CaseIterable {
    case chart = "Follow chart"
    case regular = "Regular hours"
    case extended = "Extended hours"

    func hours(on chart: TradingHours) -> TradingHours {
        switch self {
        case .chart: chart
        case .regular: .regular
        case .extended: .extended
        }
    }
}

/// Keep both inputs on the same timeline. Only regular candles can contain simulated fills.
struct SessionBars {
    let extended: [Candle]
    let regular: [Candle]
    let hours: TradingHours
    private let regularIndices: [Int]
    var displayed: [Candle] { bars(hours) }

    init(_ bars: [Candle], instrument: Instrument, interval: Interval, hours: TradingHours = .extended) {
        self.hours = hours
        extended = bars
        guard interval.isIntraday, !instrument.isForex else {
            regular = bars
            regularIndices = []
            return
        }
        // Each regular session falls on one UTC date, even across daylight-saving changes.
        // Resolve its bounds once per day, including for large historical comparisons.
        var calendar = TradingPeriods.eastern
        if let market = instrument.market { calendar.timeZone = market.zone }
        var day = Int.min
        var open = 0, close = 0
        var indices = [Int]()
        for (i, bar) in bars.enumerated() {
            let midnight = bar.time / 86400 * 86400
            if midnight != day {
                day = midnight
                let noon = Date(timeIntervalSince1970: Double(day + 12 * 3600))
                let localStart = day - calendar.timeZone.secondsFromGMT(for: noon)
                open = localStart + (instrument.market?.open ?? 570) * 60
                let end = instrument.market?.close ?? (instrument.isFuture ? 960 : TradingPeriods.equityClose(noon))
                close = calendar.isDateInWeekend(noon) ? open : localStart + end * 60
            }
            if bar.time >= open, bar.time < close, (bar.coveredUntil ?? (bar.time + interval.seconds)) <= close {
                indices.append(i)
            }
        }
        regularIndices = indices
        regular = indices.count == bars.count ? bars : indices.map { bars[$0] }
    }

    func bars(_ input: TradingHours) -> [Candle] { input == .regular ? regular : extended }

    func chartIndices(from input: TradingHours) -> [Int]? {
        guard hours != input, regular.count != extended.count else { return nil }
        if input == .regular { return regularIndices }
        var indices = Array(repeating: -1, count: extended.count)
        for (i, index) in regularIndices.enumerated() { indices[index] = i }
        return indices
    }

    func project<T>(_ values: [T?], from input: TradingHours) -> [T?] {
        guard input != hours, regular.count != extended.count else { return values }
        if hours == .regular { return regularIndices.map { values[$0] } }
        var result = [T?](repeating: nil, count: extended.count)
        for (i, index) in regularIndices.enumerated() { result[index] = values[i] }
        return result
    }

    func project(_ line: PriceLine, from input: TradingHours) -> PriceLine {
        guard input != hours, regular.count != extended.count else { return line }
        var breaks = Set<Int>()
        if !line.breaks.isEmpty {
            if hours == .extended {
                breaks = Set(line.breaks.map { regularIndices[$0] })
            } else {
                // VWAP may reset before the first visible candle of the day.
                var i = 0
                for start in line.breaks.sorted() {
                    while i < regular.count && regularIndices[i] < start { i += 1 }
                    if i < regular.count { breaks.insert(i) }
                }
            }
        }
        let colors = line.risingColor != nil && hours == .regular ? regularIndices.map { line.color(at: $0) } : nil
        return PriceLine(title: line.title, color: line.color, values: project(line.values, from: input),
                         breaks: breaks, risingColor: line.risingColor, projectedColors: colors)
    }
}

// IBKR TradingHours uses exchange-local dates. A futures session can start the
// evening before its trading day. Explicit CLOSED days can precede every session.
struct MarketHours {
    private(set) var sessions: [Range<Int>] = []
    private var coverage: Range<Int>?

    init() {}

    init?(_ detail: String, zone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyyMMdd:HHmm"
        var start: Date?
        var end: Date?
        for part in detail.split(whereSeparator: { $0 == ";" || $0 == "," }) {
            let from: Date
            if part.hasSuffix(":CLOSED") {
                guard part.count == 15, let day = formatter.date(from: part.prefix(8) + ":0000") else { return nil }
                from = day
            } else {
                let pair = part.split(separator: "-")
                guard pair.count == 2, pair.allSatisfy({ $0.count == 13 }),
                      let open = formatter.date(from: String(pair[0])), let close = formatter.date(from: String(pair[1])),
                      open < close else { return nil }
                // A leading overnight record can omit the prior evening's still-active session.
                if start == nil, !calendar.isDate(open, inSameDayAs: close), calendar.component(.weekday, from: open) != 1 {
                    start = open
                }
                from = open
                sessions.append(Int(open.timeIntervalSince1970)..<Int(close.timeIntervalSince1970))
            }
            let day = calendar.startOfDay(for: from)
            if start == nil { start = day }
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            if let end, tomorrow < end { return nil }
            end = tomorrow
        }
        guard let start, let end else { return nil }
        coverage = Int(start.timeIntervalSince1970)..<Int(end.timeIntervalSince1970)
    }

    func isClosed(_ now: Date, for instrument: Instrument) -> Bool {
        let stamp = Int(now.timeIntervalSince1970)
        if sessions.contains(where: { $0.contains(stamp) }) { return false }
        if coverage?.contains(stamp) == true { return true }
        return instrument.isForex && !ForexHours().isOpen(now, for: instrument)
    }

    func nextOpen(after now: Date) -> Date? {
        let stamp = Int(now.timeIntervalSince1970)
        guard coverage?.contains(stamp) == true, let next = sessions.first(where: { $0.lowerBound > stamp }) else { return nil }
        return Date(timeIntervalSince1970: Double(next.lowerBound))
    }
}
