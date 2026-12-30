import Foundation

struct WaveTrend: Codable, Equatable {
    var session = SessionChoice.chart
    var channel = 10
    var average = 21
    var signal = 4
    var threshold = 50
    var fastColor = 0x2962ff
    var slowColor = 0xe58a27
    var showCrosses = true
    var priceMarkers = false
    var hourly = true
    var fourHours = false
    var weekly = false
    var recentRSI = false
    var avoidEvents = false

    // The existing switches remain hard requirements for saved presets and strategies.
    var confirmations: Set<Filter>?
    static let indicatorDefaults = WaveTrend(hourly: false, confirmations: [.hourly, .fourHours, .weekly, .recentRSI])

    enum Mode: String, CaseIterable {
        case off = "Off", confirm = "Confirm", require = "Require"
    }

    enum Filter: String, Codable, CaseIterable {
        case hourly, fourHours, weekly, recentRSI, avoidEvents

        var requirement: WritableKeyPath<WaveTrend, Bool> {
            switch self {
            case .hourly: \.hourly
            case .fourHours: \.fourHours
            case .weekly: \.weekly
            case .recentRSI: \.recentRSI
            case .avoidEvents: \.avoidEvents
            }
        }

        func supports(_ interval: Interval) -> Bool {
            switch self {
            case .hourly: 60.isMultiple(of: interval.minutes)
            case .fourHours: 240.isMultiple(of: interval.minutes)
            case .avoidEvents: interval.isIntraday
            case .weekly: interval != .month
            case .recentRSI: true
            }
        }

        var label: String {
            switch self {
            case .hourly: "1h"
            case .fourHours: "4h"
            case .weekly: "Week"
            case .recentRSI: "RSI"
            case .avoidEvents: "Events"
            }
        }
    }

    func mode(_ filter: Filter, on interval: Interval) -> Mode {
        guard filter.supports(interval) else { return .off }
        if self[keyPath: filter.requirement] { return .require }
        return confirmations?.contains(filter) == true ? .confirm : .off
    }

    mutating func setMode(_ mode: Mode, for filter: Filter) {
        self[keyPath: filter.requirement] = mode == .require
        var selected = confirmations ?? []
        if mode == .confirm { selected.insert(filter) } else { selected.remove(filter) }
        confirmations = selected.isEmpty ? nil : selected
    }

    struct Check {
        let filter: Filter
        let mode: Mode
        let failure: String?
        let available: Bool

        var mark: String { !available ? "–" : failure == nil ? "✓" : "×" }
    }

    struct Point {
        let fast: Double
        let slow: Double
        let cross: Int
        let reason: String?
        let rsi: Double?
        let four: Int?
        let week: Int?
        var checks: [Check] = []
        var score: (passed: Int, total: Int) {
            var passed = 0, total = 0
            for check in checks where check.mode == .confirm && check.available {
                total += 1
                if check.failure == nil { passed += 1 }
            }
            return (passed, total)
        }
        var setup: Bool { cross != 0 && reason == nil }
        var details: String? {
            guard !checks.isEmpty else { return nil }
            let rows = checks.map { check in
                let result = check.failure ?? "Passed"
                return "\(check.mark) \(check.filter.label) · \(check.mode.rawValue) · \(result)"
            }
            return ([status] + rows).joined(separator: "\n")
        }

        var status: String {
            if let reason { return reason }
            guard cross != 0 else { return "" }
            let direction = cross == 1 ? "Long" : "Short"
            let (passed, total) = score
            return total > 0 ? "\(direction) \(passed)/\(total)" : "\(direction) setup"
        }
    }

    // Consume a higher candle only when the next bucket begins. Never use a
    // partially formed hour to decide an earlier signal within that hour.
    private struct Trend {
        var bucket: Int?
        var close = 0.0
        var ema: Double?
        var slope: Int?
        var count = 0

        mutating func update(_ key: Int, close value: Double, length: Int) {
            if let bucket, key != bucket {
                let prior = ema ?? close
                let next = prior + 2 / Double(length + 1) * (close - prior)
                ema = next
                count += 1
                if count >= length { slope = next > prior ? 1 : next < prior ? -1 : 0 }
            }
            bucket = key
            close = value
        }
    }

    func calculate(_ bars: [Candle], instrument: Instrument, interval: Interval,
                   hours: TradingHours, now: Date = .now, confirmation: WaveConfirmations = .init(),
                   pending: Bool = false, lastClose: Int? = nil) -> [Point?] {
        var result = [Point?](repeating: nil, count: bars.count)
        guard !bars.isEmpty, signal > 0 else { return result }
        let strength = RSISettings(length: confirmation.rsiLength).calculate(bars)
        let zone = instrument.zone
        let clock = Int(now.timeIntervalSince1970)
        let hourlyAvailable = Filter.hourly.supports(interval)
        let fourAvailable = Filter.fourHours.supports(interval)
        let active = Filter.allCases.map { ($0, mode($0, on: interval)) }.filter { $0.1 != .off }
        let alpha = 2 / Double(channel + 1)
        let beta = 2 / Double(average + 1)
        var center: Double?, wave: Double?, deviation = 0.0
        var recent = [Double]()
        var hour = Trend(), four = Trend()
        var week: Int?, priorWeek: Int?
        var firstOpen = 0.0
        var weekStartKnown = false
        let anchor = instrument.market?.open ?? (hours == .regular ? (instrument.isFuture ? 510 : 570) : (instrument.isFuture ? -420 : 0))
        for (i, bar) in bars.enumerated() {
            let time = Date(timeIntervalSince1970: Double(bar.time))
            let local = (bar.time + zone.secondsFromGMT(for: time)) / 60
            let minute = instrument.isForex ? bar.time / 60 : local - anchor
            // Native bars can start with a short session fragment. At the chart's own
            // interval each candle is already a bucket, even if two starts share a clock bucket.
            if hourlyAvailable {
                hour.update(interval == .hour ? bar.time : minute / 60, close: bar.close, length: confirmation.hourLength)
            }
            if fourAvailable {
                four.update(interval == .fourHours ? bar.time : minute / 240, close: bar.close, length: confirmation.fourLength)
            }

            // The Unix epoch was a Thursday. MES Sunday evening belongs to Monday.
            let tradingMinute = local + (interval.isIntraday ? instrument.tradingDayShift / 60 : 0)
            let key = (tradingMinute / 1440 + 3) / 7
            if key != week {
                if weekStartKnown, let week, key == week + 1 {
                    let change = bars[i - 1].close - firstOpen
                    priorWeek = change > 0 ? 1 : change < 0 ? -1 : 0
                } else { priorWeek = nil }
                weekStartKnown = week != nil || ((tradingMinute / 1440 + 3) % 7 == 0 &&
                    (!interval.isIntraday || (instrument.isForex ? local % 1440 == 1035 :
                        minute % 1440 == (hours == .extended && !instrument.isFuture && instrument.market == nil ? 240 : 0))))
                week = key
                firstOpen = bar.open
            }

            let typical = (bar.high + bar.low + bar.close) / 3
            let base = center ?? typical
            let next = base + alpha * (typical - base)
            center = next
            deviation += alpha * (abs(typical - next) - deviation)
            guard deviation > 0 else { continue }
            let normalized = (typical - next) / (0.015 * deviation)
            let previous = wave ?? normalized
            let fast = previous + beta * (normalized - previous)
            wave = fast
            recent.append(fast)
            if recent.count > signal { recent.removeFirst() }
            guard recent.count == signal else { continue }
            let slow = recent.reduce(0, +) / Double(signal)
            // Coverage of a partial aggregate is not its scheduled close.
            var end: Int
            if i + 1 < bars.count {
                end = min(bar.time + interval.seconds, bars[i + 1].time)
                if let through = bar.coveredUntil, through < end {
                    // A later bar can't fill a gap. Allow a scheduled short session candle.
                    let schedule = BarBuilder(instrument, interval, simulate: false, historySource: .minute,
                                              sessionAligned: hours == .regular)
                    end = min(end, schedule.closeTime(for: bar.time, hours: hours, demo: false))
                }
            } else {
                end = lastClose ?? BarBuilder(instrument, interval, simulate: false, sessionAligned: hours == .regular)
                    .closeTime(for: bar.time, hours: hours, demo: false)
            }
            var side = 0
            let confirmed = (i + 1 < bars.count || end <= clock) && (bar.coveredUntil ?? end) >= end
            if !pending, confirmed, i > 0, let last = result[i - 1] {
                if fast > slow && last.fast <= last.slow { side = 1 }
                if fast < slow && last.fast >= last.slow { side = -1 }
            }
            var reason: String?
            var checks = [Check]()
            if side != 0 {
                let long = side == 1
                if -slow * Double(side) <= Double(threshold) {
                    reason = long ? "WT2 must be below −\(threshold)" : "WT2 must be above +\(threshold)"
                } else {
                    for (filter, mode) in active {
                        var failure: String?
                        var available = true
                        switch filter {
                        case .hourly:
                            if hour.count >= confirmation.hourLength, let ema = hour.ema {
                                if (bar.close - ema) * Double(side) <= 0 {
                                    failure = long ? "Close ≤ 1h EMA" : "Close ≥ 1h EMA"
                                }
                            } else {
                                available = false
                                failure = "Waiting for \(confirmation.hourLength) hourly bars"
                            }
                        case .fourHours:
                            available = four.slope != nil
                            if four.slope != side { failure = available ? "Against 4h trend" : "4h trend unavailable" }
                        case .weekly:
                            available = priorWeek != nil
                            if priorWeek != side { failure = available ? "Against previous week" : "Previous week unavailable" }
                        case .recentRSI:
                            available = strength[i] != nil
                            let recentRSI = strength[max(0, i + 1 - confirmation.lookback)...i]
                            if !recentRSI.contains(where: {
                                guard let value = $0?.value else { return false }
                                return long ? value <= Double(confirmation.lower) : value >= Double(confirmation.upper)
                            }) {
                                let limit = long ? "≤ \(confirmation.lower)" : "≥ \(confirmation.upper)"
                                failure = available ? "No recent RSI \(limit)" : "RSI unavailable"
                            }
                        case .avoidEvents:
                            failure = Self.event(at: end)
                            available = failure != "Calendar unavailable"
                        }
                        checks.append(Check(filter: filter, mode: mode, failure: failure, available: available))
                        if mode == .require && reason == nil { reason = failure }
                    }
                }
            }
            result[i] = Point(fast: fast, slow: slow, cross: side, reason: reason,
                              rsi: strength[i]?.value, four: four.slope, week: priorWeek, checks: checks)
        }
        return result
    }

    // New York release dates from the BLS and Federal Reserve calendars.
    // Unknown dates must never be treated as approved trading windows.
    private static let morning: Set<Int> = [
        20250110, 20250115, 20250207, 20250212, 20250307, 20250312, 20250404, 20250410,
        20250502, 20250513, 20250606, 20250611, 20250703, 20250715, 20250801, 20250812,
        20250905, 20250911, 20251024, 20251120, 20251216, 20251218,
        20260109, 20260113, 20260211, 20260213, 20260306, 20260311, 20260403, 20260410,
        20260508, 20260512, 20260605, 20260610, 20260702, 20260714, 20260807, 20260812,
        20260904, 20260911, 20261002, 20261014, 20261106, 20261110, 20261204, 20261210,
        20270108, 20270113, 20270205, 20270211, 20270305, 20270310, 20270402, 20270413,
        20270507, 20270512, 20270604, 20270610, 20270702, 20270714, 20270806, 20270811,
        20270903, 20270914, 20271008, 20271014, 20271105, 20271110, 20271203, 20271210
    ]
    private static let decisions: Set<Int> = [
        20250129, 20250319, 20250507, 20250618, 20250730, 20250917, 20251029, 20251210,
        20260128, 20260318, 20260429, 20260617, 20260729, 20260916, 20261028, 20261209,
        // The revised Fed schedule designates October 2027 as a strategy meeting only.
        20270127, 20270317, 20270428, 20270609, 20270728, 20270915, 20271117
    ]

    static func eventWindow(on date: Date) -> (range: Range<Int>, title: String)? {
        let calendar = TradingPeriods.eastern
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let day = parts.year! * 10000 + parts.month! * 100 + parts.day!
        let start = Int(calendar.startOfDay(for: date).timeIntervalSince1970)
        func window(_ from: Int, _ to: Int) -> Range<Int> {
            (start + from * 60)..<(start + to * 60)
        }
        if morning.contains(day) { return (window(480, 570), "CPI / jobs window") }
        if decisions.contains(day) { return (window(810, 930), "Fed decision window") }
        return nil
    }

    static func event(at stamp: Int) -> String? {
        let date = Date(timeIntervalSince1970: Double(stamp))
        let year = TradingPeriods.eastern.component(.year, from: date)
        guard (2025...2027).contains(year) else { return "Calendar unavailable" }
        guard let event = eventWindow(on: date), event.range.contains(stamp) else { return nil }
        return event.title
    }
}
