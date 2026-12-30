import Foundation

struct Demo {
    private var seed: UInt64
    private var calendar = Calendar(identifier: .gregorian)
    let instrument: Instrument
    let interval: Interval

    init(_ instrument: Instrument, _ interval: Interval) {
        self.instrument = instrument
        self.interval = interval
        calendar.timeZone = instrument.zone
        seed = instrument.id.utf8.reduce(17) { $0 &* 31 &+ UInt64($1) }
    }

    private mutating func random() -> Double {
        seed = 6364136223846793005 &* seed &+ 1442695040888963407
        return Double(seed >> 11) / 9_007_199_254_740_992
    }

    private func rounded(_ price: Double) -> Double {
        (price / instrument.tick).rounded() * instrument.tick
    }

    private func bucket(_ now: Date, for interval: Interval) -> Int {
        let stamp = Int(now.timeIntervalSince1970)
        if !interval.isIntraday {
            return interval.calendarStart(stamp + (instrument.isForex ? instrument.tradingDayShift : 0), zone: instrument.zone)
        }
        let start = stamp / interval.seconds * interval.seconds
        if instrument.isForex {
            let midnight = stamp - (stamp + instrument.zone.secondsFromGMT(for: now)) % 86400
            let hour = calendar.component(.weekday, from: now) == 1 ? 17 : instrument.sessionEndHour
            let open = midnight + hour * 3600 + 900
            return stamp >= open ? max(start, open) : start
        }
        guard interval == .fourHours else { return start }
        if !instrument.isFuture {
            let midnight = Int(calendar.startOfDay(for: now).timeIntervalSince1970)
            return midnight + (stamp - midnight) / interval.seconds * interval.seconds
        }
        // The first MES bar after the break can start inside a four-hour UTC bucket.
        let open = calendar.date(bySettingHour: 17, minute: 0, second: 0, of: now)!
        return now >= open ? max(start, Int(open.timeIntervalSince1970)) : start
    }

    private(set) var reference: Double?

    static func olderSource(_ instrument: Instrument, interval: Interval, source: Interval) -> HistorySource {
        HistorySource(key: nil) { first in
            let count = min(12000, 300 * interval.minutes / source.minutes)
            return await Task.detached {
                var demo = Demo(instrument, source)
                let end = Date(timeIntervalSince1970: Double(first.time))
                return demo.history(at: end, close: first.open, minimumCount: count, before: true)
            }.value
        }
    }

    mutating func history(at now: Date, close: Double, minimumCount: Int = 0, before: Bool = false) -> [Candle] {
        let midnight = calendar.startOfDay(for: now)
        func skipHistoricalBar(_ date: Date) -> Bool {
            if instrument.isForex {
                return interval.isIntraday ? !ForexHours().isOpen(date, for: instrument) :
                    interval == .day && calendar.isDateInWeekend(date)
            }
            guard instrument.isFuture && interval.isIntraday else {
                return interval != .month && date < midnight && calendar.isDateInWeekend(date)
            }
            // In Chicago, Sunday evening belongs to Monday. Friday evening is closed.
            let parts = calendar.dateComponents([.weekday, .hour], from: date)
            let hour = parts.hour!
            return hour == 16 || parts.weekday == 7 || (parts.weekday == 6 && hour >= 17)
                || (parts.weekday == 1 && hour < 17)
        }
        // Build 4h candles an hour at a time to skip closed hours at session boundaries.
        let unit: Interval = interval == .fourHours ? .hour : interval
        var date = Date(timeIntervalSince1970: Double(bucket(now, for: unit)))
        func previous(_ date: Date) -> Date {
            var earlier = date
            repeat {
                if !interval.isIntraday {
                    earlier = calendar.date(byAdding: interval.calendarUnit, value: -1, to: earlier)!
                } else if instrument.isForex {
                    let stamp = Int(earlier.timeIntervalSince1970)
                    let priorEnd = Date(timeIntervalSince1970: Double(stamp / unit.seconds * unit.seconds - 1))
                    earlier = Date(timeIntervalSince1970: Double(bucket(priorEnd, for: unit)))
                } else {
                    earlier.addTimeInterval(-Double(unit.seconds))
                }
            } while skipHistoricalBar(earlier)
            return earlier
        }
        if before {
            seed &+= UInt64(bitPattern: Int64(date.timeIntervalSince1970))
            date = previous(date)
        } else if instrument.isForex && skipHistoricalBar(date) {
            date = previous(date)
        }
        let currentDay = instrument.historyDay(Int(date.timeIntervalSince1970))
        var price = before ? close : instrument.demoPrice
        var result = [Candle]()
        // Keep at least a full trading day available for intraday highs and lows.
        let count = max(minimumCount, interval == .minute ? 1440 : 650)
        var drift = 0.0
        var sample = 0
        // Build every intraday interval from the same sequence of one-minute trades.
        // Older daily bars use one scaled step per day.
        while true {
            let stamp = interval == .fourHours ? bucket(date, for: interval) : Int(date.timeIntervalSince1970)
            if result.count >= count && date < midnight && result.last?.time != stamp { break }
            let daily = !interval.isIntraday && date < midnight
            let step = max(instrument.tick, instrument.demoPrice * (daily ? 0.015 : 0.00028))
            let minutes = sample == 0 ? max(1, min(unit.minutes, Int(now.timeIntervalSince(date)) / 60 + 1)) : unit.minutes
            let end = sample == 0 ? close : price
            var high = max(price, end), low = min(price, end), volume = 0.0
            for _ in 0..<(daily ? 1 : minutes) {
                if sample % 18 == 0 { drift = (random() - 0.46) * 0.54 }
                let move = (random() + random() + random() - 1.5 + (daily ? 0.012 : drift)) * step
                let open = max(instrument.tick, rounded(price - move))
                high = max(high, max(open, price) + rounded(random() * step * 0.55))
                low = min(low, max(instrument.tick, min(open, price) - rounded(random() * step * 0.55)))
                let activity = 0.2 + pow(random(), 4) + abs(move / step)
                volume += (activity * (daily ? 1_240_000 : 860)).rounded()
                price = open
                sample += 1
            }
            if instrument.isForex { volume = 0 }
            if instrument.isForex && interval.isIntraday ? instrument.historyDay(stamp) == currentDay : date >= midnight { reference = price }
            if let newer = result.last, newer.time == stamp {
                result[result.count - 1] = Candle(time: stamp, open: price, high: max(high, newer.high),
                                                  low: min(low, newer.low), close: newer.close, volume: volume + newer.volume)
            } else if result.count < count {
                result.append(Candle(time: stamp, open: price, high: high, low: low, close: end, volume: volume))
            }
            date = previous(date)
        }
        return result.reversed()
    }

    mutating func tick(at now: Date, last: Candle) -> Candle {
        if instrument.isForex && !ForexHours().isOpen(now, for: instrument) { return last }
        let time = bucket(now, for: interval)
        var bar = time == last.time ? last : Candle(time: time, open: last.close, high: last.close,
                                                   low: last.close, close: last.close, volume: 0)
        let move = (random() - 0.5) * 3 * instrument.tick + (instrument.demoPrice - last.close) * 0.04
        bar.close = max(instrument.tick, rounded(last.close + move))
        bar.high = max(bar.high, bar.close)
        bar.low = min(bar.low, bar.close)
        if !instrument.isForex { bar.volume += (1 + random() * 35).rounded() }
        return bar
    }
}
