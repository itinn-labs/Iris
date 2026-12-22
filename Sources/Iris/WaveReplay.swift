import Foundation

/// Signal bars follow the exchange clock. Fill checks use the smaller source
/// candles so that an hourly position can still exit at an event or cash close.
struct WaveReplay {
    typealias Trade = HullSimulation.Trade
    typealias Side = HullSimulation.Side

    struct Day {
        let open: Int
        let close: Int
        let range: Range<Int>
        let complete: Bool
        let event: Range<Int>?
    }

    static func calendar(_ raw: [Candle], instrument: Instrument, source: Interval, now: Date) -> [Day] {
        let eastern = TradingPeriods.eastern
        var days = [Day]()
        var start = 0
        while start < raw.count {
            let time = raw[start].time
            let noon = time / 86400 * 86400 + 43200
            let offset = eastern.timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(noon)))
            var midnight = (time + offset) / 86400 * 86400 - offset
            if instrument.isFuture && time >= midnight + 18 * 3600 { midnight += 86400 }
            let date = Date(timeIntervalSince1970: Double(midnight + 43200))
            let open = midnight + 570 * 60
            let close = midnight + (instrument.isFuture ? 960 : TradingPeriods.equityClose(date)) * 60
            let boundary = midnight + (instrument.isFuture ? 18 : 24) * 3600
            var end = start, expected = open
            while end < raw.count, raw[end].time < boundary {
                if raw[end].time == expected && expected < close { expected += source.seconds }
                end += 1
            }
            let full = !eastern.isDateInWeekend(date) && close - open == 390 * 60 &&
                expected == close && close <= Int(now.timeIntervalSince1970)
            let event = WaveTrend.eventWindow(on: date)?.range
            days.append(Day(open: open, close: close, range: start..<end, complete: full, event: event))
            start = end
        }
        return days
    }

    var trades: [Trade] = []
    var open: HullSimulation.Position?
    var pending: Side?
    var exitQueued = false
    var sessions: [Int: Range<Int>] = [:]
    var status = "Waiting for a WaveTrend cross"
    var points: [WaveTrend.Point?] = []

    init(chart: SessionBars, raw: [Candle], source: Interval, instrument: Instrument, frame: Interval,
         input: TradingHours, strategy: WaveStrategy, now: Date, calendar: [Day]? = nil, sample: [Int]? = nil) {
        let bars = chart.extended
        let clock = Int(now.timeIntervalSince1970)
        guard !bars.isEmpty, sample?.isEmpty != true else { return }
        guard strategy.supports(frame) else { status = "Check higher timeframe settings"; return }
        let values = strategy.settings.calculate(chart.bars(input), instrument: instrument, interval: frame,
            hours: input, now: now, confirmation: strategy.confirmation)
        // The live chart needs all entry and exit candles, including overnight ones.
        guard chart.hours == .extended else { status = "Show extended hours to see all fills"; return }
        points = chart.project(values, from: input)
        let days = calendar ?? Self.calendar(raw, instrument: instrument, source: source, now: now)
        let selected = sample.map(Set.init)
        var index = 0, firstSignal = 0, firstTrade = 0
        var started = false
        for day in days {
            if let sample, day.open < sample[0] || day.open > sample[sample.count - 1] { continue }
            let eligible = selected?.contains(day.open) ?? (day.complete || (day.close > clock && day.open <= clock))
            let lastDay = sample?.last == day.open
            let lastClosed = lastDay ? day.range.last(where: { raw[$0].time + source.seconds <= clock }) : nil
            for i in day.range {
                let b = raw[i]
                if b.time > clock || (lastDay && i > (lastClosed ?? -1)) { break }
                while index + 1 < bars.count, bars[index + 1].time <= b.time { index += 1 }
                if !started || (i > 0 && b.mesExpiry != raw[i - 1].mesExpiry) {
                    firstSignal = index
                    started = true
                }
                let blocked = strategy.settings.avoidEvents && day.event?.contains(b.time) == true
                let inCash = eligible && b.time >= day.open && b.time < day.close
                if blocked, let position = open {
                    trades.append(Trade(position, index, b.open, .event, fillTime: b.time))
                    status = "Event exit"
                    open = nil
                }
                if b.time == bars[index].time, index > firstSignal, let p = points[index - 1], p.cross != 0 {
                    let allowed = !blocked && (strategy.schedule == .all || inCash)
                    let enter = p.setup && allowed
                    let side: Side = p.cross == 1 ? .long : .short
                    if let position = open, position.side != side, enter || strategy.closes(position.side, on: p) {
                        trades.append(Trade(position, index, b.open, .wave))
                        open = nil
                    }
                    if open == nil && enter {
                        open = strategy.position(side, at: index, price: b.open, tick: instrument.tick)
                    }
                    status = p.reason ?? (allowed ? p.status : "Outside entry hours")
                }
                guard let position = open, b.time + source.seconds <= clock else { continue }
                let flat = strategy.schedule == .intraday && b.time + source.seconds == day.close
                if var trade = position.exit(on: b, index: index, sessionEnd: flat) {
                    if flat && trade.reason == .close { trade.fillTime = b.time + source.seconds }
                    trades.append(trade)
                    open = nil
                    status = "\(trade.reason.rawValue) exit"
                } else if i + 1 < raw.count && b.mesExpiry != raw[i + 1].mesExpiry {
                    // A change of underlying contract is never a simulated fill at the new price.
                    trades.append(Trade(position, index, b.close, .roll, fillTime: b.time + source.seconds))
                    open = nil
                } else if i == lastClosed {
                    trades.append(Trade(position, index, b.close, .end))
                    open = nil
                }
            }
            // Assign holiday and overnight exits to the next shared cash date.
            if eligible && day.complete {
                sessions[day.open] = firstTrade..<trades.count
                firstTrade = trades.count
            }
        }
        guard sample == nil, let last = bars.last else { return }
        let end = last.coveredUntil ?? (last.time + frame.seconds)
        if strategy.settings.avoidEvents, WaveTrend.event(at: end) == "Calendar unavailable" {
            status = "Event calendar unavailable"
        }
        if let p = points.last ?? nil, p.cross != 0 {
            let cash = days.last.map { end >= $0.open && end < $0.close } ?? false
            let enter = p.setup && (strategy.schedule == .all || cash)
            let side: Side = p.cross == 1 ? .long : .short
            if let open, open.side != side { exitQueued = enter || strategy.closes(open.side, on: p) }
            if enter && open?.side != side { pending = side }
        }
    }
}
