import Foundation

/// Uses the same time buckets for historical bars, live replacements and Demo.
struct BarBuilder {
    let interval: Interval
    let source: Interval
    let splitSession: Bool
    private let replay: Bool
    let waveReplay: Bool
    private let zone: TimeZone
    private let future: Bool
    private let forexEnd: Int?
    private let market: EuropeanMarket?
    private(set) var latest: Candle?
    private(set) var components = Series()
    private var prefix: Candle?
    private var current: Candle?

    var usesHalfHourHistory: Bool { replay && source == .thirty }

    var waveTrend = false
    // Reconstruct extended-hours charts from smaller components without
    // changing the session cuts used for strategy replays or custom bars.
    var nativeExtended = false
    var waveHistory: Int { waveTrend && interval.minutes < 60 ? 12 * 1440 / source.minutes : 0 }
    // Let the live subscription start with its normal short window. Load the
    // extra sessions for the previous week and hourly EMA on the paging feed.
    var waveSessions: Int? {
        let minimum = waveHistory > 0 ? 16 : 0
        if waveReplay { return max(minimum, days ?? 0) }
        return minimum > (days ?? 0) ? minimum : nil
    }

    var days: Int? {
        if waveReplay { return source == .minute ? 10 : 30 }
        // Slow Hull reversals are rare. A 120-day request is about 5,500 half-hour bars.
        if usesHalfHourHistory { return 120 }
        if replay && !future { return min(60, max(5, interval.minutes * 2)) }
        guard interval != source, interval.isIntraday else { return nil }
        return max(3, min(120, interval.minutes / 2, source.minutes * 30))
    }

    init(_ instrument: Instrument, _ interval: Interval, simulate: Bool, historySource: Interval? = nil,
         sessionAligned: Bool = false, wave: Bool = false) {
        self.interval = interval
        zone = instrument.zone
        future = instrument.isFuture
        forexEnd = instrument.isForex ? instrument.sessionEndHour * 3600 : nil
        market = instrument.market
        replay = simulate && HullSimulation.supports(instrument, interval)
        waveReplay = replay && wave
        splitSession = !instrument.isForex && (market != nil || (replay && !wave) || sessionAligned) && interval.isIntraday && 30 % interval.minutes != 0
        if let historySource {
            source = historySource
        } else if !interval.isIntraday {
            source = .day
        } else if waveReplay {
            source = interval.minutes.isMultiple(of: 5) ? .five : .minute
        } else if !splitSession && Interval.defaults.contains(interval) {
            source = interval
        } else {
            // Every component bar must fit between the session cuts.
            let sizes = splitSession ? [30, 15, 10, 5, 3, 2, 1] : [60, 30, 15, 10, 5, 3, 2, 1]
            let size = sizes.first { interval.minutes.isMultiple(of: $0) }!
            source = Interval(rawValue: "\(size)m")!
        }
    }

    private func stockSessionEnd(_ date: Date) -> Int {
        market?.close ?? (TradingPeriods.equityClose(date) + 240)
    }

    private func start(_ stamp: Int) -> Int? {
        if !interval.isIntraday {
            let shift = source.isIntraday ? forexEnd.map { 86400 - $0 } ?? 0 : 0
            let day = interval.calendarStart(stamp + shift, zone: zone, cmeSession: future && source.isIntraday)
            if nativeExtended, interval == .day, !future, forexEnd == nil,
               stamp >= day + stockSessionEnd(Date(timeIntervalSince1970: Double(stamp))) * 60 {
                // US overnight trades belong to the next session. European
                // post-market prints are intraday only after the exchange close.
                guard market == nil else { return nil }
                var next = interval.offset(day, by: 1, zone: zone)
                while USRefreshSession(Date(timeIntervalSince1970: Double(next))) == nil {
                    next = interval.offset(next, by: 1, zone: zone)
                }
                return next
            }
            return day
        }
        let date = Date(timeIntervalSince1970: Double(stamp))
        let local = stamp + zone.secondsFromGMT(for: date)
        let midnight = stamp - local % 86400
        var anchor = midnight
        if nativeExtended && interval == .fourHours && market == nil {
            let utc = stamp / interval.seconds * interval.seconds
            if let forexEnd {
                let cut = midnight + forexEnd
                return max(utc, (stamp >= cut ? cut : cut - 86400) + 900)
            }
            if !future {
                // IBKR can resume an hour after the close inside the same UTC
                // bucket. A late first trade still belongs to the opening slot.
                let cut = midnight + stockSessionEnd(date) * 60
                if utc <= cut && stamp >= cut {
                    let reopen = cut + 3600
                    return stamp < reopen || current?.time == cut ? cut : reopen
                }
                // Keep a 03:00 bar intact when premarket opens at 04:00.
                if current?.time == utc { return utc }
            }
            let open = midnight + (future ? 17 : 4) * 3600
            return stamp >= open ? max(utc, open) : utc
        }
        if let forexEnd {
            let cut = midnight + forexEnd
            anchor = stamp >= cut ? cut : cut - 86400
            return max(anchor + 900, anchor + (stamp - anchor) / interval.seconds * interval.seconds)
        }
        if future {
            // Chicago times. Cut the replay at the cash open and close, including short final candles.
            let minute = (stamp - midnight) / 60
            if minute >= 1020 { anchor += 1020 * 60 }
            else if splitSession && minute >= 900 { anchor += 900 * 60 }
            else if splitSession && minute >= 510 { anchor += 510 * 60 }
            else { anchor -= 420 * 60 }
        } else if splitSession {
            let minute = (stamp - midnight) / 60
            let open = market?.open ?? 570
            let close = market?.close ?? TradingPeriods.equityClose(Date(timeIntervalSince1970: Double(stamp)))
            if minute >= close { anchor += close * 60 }
            else if minute >= open { anchor += open * 60 }
        }
        return anchor + (stamp - anchor) / interval.seconds * interval.seconds
    }

    // coveredUntil is the end of the last received component, which can be
    // well before this candle's scheduled close.
    func closeTime(for stamp: Int, hours: TradingHours, demo: Bool) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let date = Date(timeIntervalSince1970: Double(stamp))
        if !interval.isIntraday && demo && forexEnd == nil {
            return interval.offset(stamp, by: 1, zone: zone)
        }
        if interval == .week || interval == .month {
            // Start with the last weekday, then account for scheduled market
            // closures and shorter sessions. See the calendars in the README.
            var end = calendar.date(byAdding: interval.calendarUnit, value: 1, to: date)!
            repeat { end = calendar.date(byAdding: .day, value: -1, to: end)! } while calendar.isDateInWeekend(end)
            if let forexEnd { return Int(end.timeIntervalSince1970) + forexEnd }
            let parts = calendar.dateComponents([.year, .month, .day], from: end)
            let key = parts.year! * 10000 + parts.month! * 100 + parts.day!
            var daysBack = 0
            var minutes = market?.close ?? (future ? 960 : TradingPeriods.equityClose(end))
            if market == .xetra || market == .xetra2 {
                switch key {
                case 20261225: daysBack = 2
                case 20270101: (daysBack, minutes) = (2, 14 * 60)
                case 20261231: (daysBack, minutes) = (1, 14 * 60)
                case 20260403, 20260501, 20270326, 20271224, 20271231: daysBack = 1
                default: break
                }
            } else if market == nil {
                switch key {
                case 20261225: (daysBack, minutes) = (1, future ? 12 * 60 + 15 : 13 * 60)
                case 20270101, 20270326, 20271224: daysBack = 1
                case 20270531: daysBack = 3
                case 20260403, 20260619, 20260703, 20270618: if !future { daysBack = 1 }
                default: break
                }
            }
            let last = calendar.date(byAdding: .day, value: -daysBack, to: end)!
            return Int(last.timeIntervalSince1970) + minutes * 60
        }
        let midnight = Int(calendar.startOfDay(for: date).timeIntervalSince1970)
        if let forexEnd {
            if interval == .day { return midnight + forexEnd }
            let cut = stamp - (stamp + zone.secondsFromGMT(for: date)) % 86400 + forexEnd
            let anchor = stamp >= cut ? cut : cut - 86400
            // IBKR's native 4h bars follow UTC. Its opening bar can be short.
            let origin = source == interval || nativeExtended ? 0 : anchor
            return min(anchor + 86400, origin + ((stamp - origin) / interval.seconds + 1) * interval.seconds)
        }
        let open = market?.open ?? (future ? 510 : 570)
        let close = market?.close ?? (future ? 900 : TradingPeriods.equityClose(date))
        if interval == .day {
            if nativeExtended && !future { return midnight + stockSessionEnd(date) * 60 }
            return midnight + (future ? 960 : close) * 60
        }
        var end = stamp + interval.seconds
        if interval == .fourHours && (source == interval || nativeExtended && market == nil) && (future || !demo) {
            // IBKR's first 4h bar after a session break can start inside a UTC bucket.
            end = (stamp / interval.seconds + 1) * interval.seconds
        }
        let minute = (stamp - midnight) / 60
        if splitSession && minute < open { end = min(end, midnight + open * 60) }
        if (splitSession || hours == .regular || market != nil) && minute < close {
            end = min(end, midnight + close * 60)
        }
        if !demo {
            if future && minute < 960 { end = min(end, midnight + 960 * 60) }
            if !future && market == nil {
                let extendedClose = nativeExtended ? stockSessionEnd(date) : 1200
                if minute < extendedClose { end = min(end, midnight + extendedClose * 60) }
            }
        }
        return end
    }

    mutating func put(_ bar: Candle) -> Candle? {
        guard latest == nil || bar.time >= latest!.time else { return nil }
        if source != interval || usesHalfHourHistory || waveReplay { components.put(bar) }
        defer { latest = bar }
        guard source != interval else { return bar }
        guard let time = start(bar.time) else { return nil }
        if current?.time != time {
            prefix = nil
        } else if latest?.time != bar.time {
            // Save everything before the newest component. IBKR sends its cumulative volume repeatedly.
            prefix = current
        }
        // A zero-volume carry counts for coverage. Use the first trade
        // for the stock candle's open and range when one arrives.
        let carry = nativeExtended && !future && forexEnd == nil && (interval == .fourHours || interval == .day)
            && bar.volume > 0 && prefix?.volume == 0
        let coverage = interval.isIntraday ? (prefix?.coveredUntil ?? time) : nil
        var result = (carry ? nil : prefix) ?? Candle(time: time, open: bar.open, high: bar.high, low: bar.low,
                                                       close: bar.close, volume: 0, coveredUntil: coverage, mesExpiry: bar.mesExpiry)
        result.high = max(result.high, bar.high)
        result.low = min(result.low, bar.low)
        result.close = bar.close
        result.mesExpiry = bar.mesExpiry
        result.volume += bar.volume
        if result.coveredUntil == bar.time {
            result.coveredUntil = forexEnd == nil ? bar.time + source.seconds : (bar.time / source.seconds + 1) * source.seconds
        }
        current = result
        return result
    }

    mutating func history(_ bars: [Candle]) -> Series {
        components = Series()
        latest = nil
        current = nil
        prefix = nil
        var result = Series()
        for bar in bars {
            if let candle = put(bar) { result.put(candle) }
        }
        return result
    }
}
