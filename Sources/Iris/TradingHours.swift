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
