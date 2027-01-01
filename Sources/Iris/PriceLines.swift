import Foundation

struct MovingAverage: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case sma = "SMA", ema = "EMA"
    }

    let id: Int
    var kind: Kind
    var length: Int
    var color: Int
    var source = PriceSource.close
    var enabled = true

    static let defaults = [
        MovingAverage(id: 1, kind: .sma, length: 10, color: 0x000000),
        MovingAverage(id: 2, kind: .ema, length: 55, color: 0x673ab7),
        MovingAverage(id: 3, kind: .ema, length: 113, color: 0x2962ff),
        MovingAverage(id: 4, kind: .sma, length: 144, color: 0x4caf50)
    ]

    var title: String { "\(kind.rawValue) \(length)" }

    func calculate(_ bars: [Candle]) -> [Double?] {
        var result = [Double?](repeating: nil, count: bars.count)
        guard length > 0, let first = bars.first else { return result }
        switch kind {
        case .ema:
            let alpha = 2 / (Double(length) + 1)
            var value = source.value(first)
            for i in bars.indices {
                value += alpha * (source.value(bars[i]) - value)
                result[i] = value
            }
        case .sma:
            var sum = 0.0
            for i in bars.indices {
                sum += source.value(bars[i])
                if i >= length { sum -= source.value(bars[i - length]) }
                if i >= length - 1 { result[i] = sum / Double(length) }
            }
        }
        return result
    }
}

struct HullSettings: Codable, Equatable {
    var length = 56
    var source = PriceSource.close
    var rising = 0x16a34a
    var falling = 0xef4444

    func calculate(_ bars: [Candle]) -> [Double?] {
        guard length >= 2, bars.count >= length else { return Array(repeating: nil, count: bars.count) }
        let prices = bars.map(source.value)
        let full = weighted(prices, length)
        let half = weighted(prices, length / 2)
        let difference = zip(half.suffix(full.count), full).map { 2 * $0 - $1 }
        let hull = weighted(difference, Int(Double(length).squareRoot().rounded()))
        return Array(repeating: nil, count: bars.count - hull.count) + hull.map(Optional.some)
    }

    // Keep rolling sums for weights 1...period, newest sample weighted most.
    private func weighted(_ input: [Double], _ period: Int) -> [Double] {
        guard input.count >= period else { return [] }
        let divisor = Double(period * (period + 1)) / 2
        var result = [Double]()
        result.reserveCapacity(input.count - period + 1)
        var sum = 0.0, total = 0.0
        for i in input.indices {
            if i >= period {
                total -= sum
                sum -= input[i - period]
            }
            sum += input[i]
            total += Double(min(i + 1, period)) * input[i]
            if i >= period - 1 { result.append(total / divisor) }
        }
        return result
    }

    func line(_ bars: [Candle]) -> PriceLine {
        PriceLine(title: "HMA \(length)", color: falling, values: calculate(bars), risingColor: rising)
    }
}

struct PriceLine {
    let title: String
    let color: Int
    let values: [Double?]
    var breaks = Set<Int>()
    var risingColor: Int?
    var projectedColors: [Int]?
    var session: TradingHours?
    var dashed = false

    func color(at i: Int) -> Int {
        if let projectedColors { return projectedColors[i] }
        guard let risingColor, i > 0, let now = values[i], let previous = values[i - 1], now > previous else { return color }
        return risingColor
    }

    static func vwap(_ bars: [Candle], periods: TradingPeriods, color: Int, useClose: Bool = false) -> PriceLine {
        let starts = Set(periods.periods.map(\.first))
        var weighted = 0.0, volume = 0.0
        var values = [Double?](repeating: nil, count: bars.count)
        for (i, bar) in bars.enumerated() {
            if starts.contains(i) { weighted = 0; volume = 0 }
            if bar.volume > 0 {
                let price = useClose ? bar.close : (bar.high + bar.low + bar.close) / 3
                weighted += price * bar.volume
                volume += bar.volume
            }
            if volume > 0 { values[i] = weighted / volume }
        }
        return PriceLine(title: useClose ? "VWAP Close" : "VWAP", color: color, values: values, breaks: starts)
    }
}

extension Indicators {
    func priceLines(_ bars: [Candle], periods: TradingPeriods?, sessions: SessionBars? = nil) -> [PriceLine] {
        var lines = [PriceLine]()
        func add(_ choice: SessionChoice, _ calculate: ([Candle]) -> PriceLine) {
            guard let sessions else { lines.append(calculate(bars)); return }
            let input = choice.hours(on: sessions.hours)
            var line = sessions.project(calculate(sessions.bars(input)), from: input)
            line.session = input
            lines.append(line)
        }
        if hull { add(hours.hull, hullSettings.line) }
        if ribbon {
            for average in averages where average.enabled {
                add(hours.ribbon) { PriceLine(title: average.title, color: average.color, values: StudyEngine.average(average, $0)) }
            }
        }
        if vwap, let periods {
            add(hours.vwap) { .vwap($0, periods: periods, color: vwapColor) }
        }
        return lines
    }
}
