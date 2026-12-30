import Foundation

struct TradingPeriods {
    static let eastern: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    // Scheduled 13:00 ET closes on trading days. Unscheduled gaps still fail replay's coverage check.
    static func equityClose(_ date: Date) -> Int {
        let parts = eastern.dateComponents([.month, .day, .weekday], from: date)
        let afterThanksgiving = parts.month == 11 && parts.weekday == 6 && (23...29).contains(parts.day!)
        let beforeHoliday = (parts.month == 7 && parts.day == 3) || (parts.month == 12 && parts.day == 24)
        return afterThanksgiving || beforeHoliday ? 780 : 960
    }

    enum Session: String {
        case overnight = "Overnight", pre = "Pre-market", regular = "US session", post = "Post-market"

        var shortName: String {
            switch self {
            case .overnight: "Night"
            case .pre: "Pre"
            case .regular: "US"
            case .post: "Post"
            }
        }

        func label(for instrument: Instrument, short: Bool = false) -> String {
            if instrument.isForex { return short ? "FX" : "Forex" }
            if self == .regular, let market = instrument.market { return short ? "Reg" : market.name }
            return short ? shortName : rawValue
        }

        static func at(_ minute: Int, close: Int = 960, market: EuropeanMarket? = nil) -> (session: Session, end: Int) {
            if let market {
                if minute < market.open { return (.pre, market.open) }
                if minute < market.close { return (.regular, market.close) }
                return (.post, 1440)
            }
            return switch minute {
            case ..<240: (.overnight, 240)
            case ..<570: (.pre, 570)
            case ..<close: (.regular, close)
            case ..<1200: (.post, 1200)
            default: (.overnight, 1440)
            }
        }
    }

    struct Span {
        let session: Session
        let start: Double
        var end: Double
    }

    struct Period {
        let date: Date
        let first: Int
        var high: Int
        var low: Int
    }

    private(set) var spans = [Span]()
    private(set) var periods = [Period]()

    init(_ bars: [Candle], instrument: Instrument, interval: Interval, dailySessions: Bool = false) {
        var exchange = Calendar(identifier: .iso8601)
        exchange.timeZone = instrument.zone
        let sessionClock = instrument.market == nil ? Self.eastern : exchange
        var close = 960
        let grouped = interval.weeklyLevels && !dailySessions
        // Group several candles per period, including on weekly and monthly charts.
        let period: Calendar.Component = interval == .month ? .year : interval == .week ? .month : .weekOfYear
        // A multi-year MES chart can contain hundreds of thousands of minute bars.
        // In Chicago and New York, dates, DST offsets and the 17:00 cut change on whole hours.
        var hour = Int.min
        var date = Date.distantPast
        var weekend = false
        var minuteOffset = 0
        for (i, bar) in bars.enumerated() {
            if instrument.tradingDayShift == 0 || bar.time / 3600 != hour {
                hour = bar.time / 3600
                let time = Date(timeIntervalSince1970: Double(bar.time))
                // Sunday evening belongs to Monday's trading week. Daily bars already carry their trading date.
                let nextDay = interval.isIntraday && instrument.tradingDayShift > 0 && exchange.component(.hour, from: time) >= instrument.sessionEndHour
                let tradingDate = nextDay ? exchange.date(byAdding: .day, value: 1, to: time)! : time
                date = grouped ? exchange.dateInterval(of: period, for: tradingDate)!.start
                               : exchange.startOfDay(for: tradingDate)
                if !grouped && !instrument.isForex {
                    let parts = sessionClock.dateComponents([.weekday, .hour, .minute], from: time)
                    weekend = parts.weekday == 1 || parts.weekday == 7
                    minuteOffset = parts.hour! * 60 + parts.minute! - bar.time / 60
                    if !instrument.isFuture && instrument.market == nil && periods.last?.date != date {
                        close = Self.equityClose(time)
                    }
                }
            }
            if periods.last?.date != date {
                periods.append(Period(date: date, first: i, high: i, low: i))
            } else {
                let p = periods.count - 1
                if bar.high > bars[periods[p].high].high { periods[p].high = i }
                if bar.low < bars[periods[p].low].low { periods[p].low = i }
            }
            guard !grouped else { continue }
            if instrument.isForex {
                if periods.last?.first == i {
                    spans.append(Span(session: .regular, start: Double(i) - 0.5, end: Double(i) + 0.5))
                } else {
                    spans[spans.count - 1].end = Double(i) + 0.5
                }
                continue
            }
            let minute = bar.time / 60 + minuteOffset
            let duration = max(1, ((bar.coveredUntil ?? (bar.time + interval.seconds)) - bar.time) / 60)
            // A 09:00 hourly candle straddles the 09:30 cash open. Split its shading, not its OHLC.
            var elapsed = 0
            while elapsed < duration {
                let clock = (minute + elapsed) % 1440
                let (session, end) = Session.at(clock, close: close, market: instrument.market)
                let start = Double(i) - 0.5 + Double(elapsed) / Double(duration)
                elapsed = min(duration, elapsed + end - clock)
                let finish = Double(i) - 0.5 + Double(elapsed) / Double(duration)
                let kind = weekend ? Session.overnight : session
                if spans.last?.session == kind && periods.last?.first != i {
                    spans[spans.count - 1].end = finish
                } else {
                    spans.append(Span(session: kind, start: start, end: finish))
                }
            }
        }
    }
}
