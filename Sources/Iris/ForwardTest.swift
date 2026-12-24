import Foundation

// A plan is immutable. The observation cursor lives only for this launch.
struct ForwardTest {
    let plan: ForwardPlan
    var lastBar: Int?
    var lastForcedExit: Int?
    var nextEntry = 0
    var status = "Waiting for a new candle"

    struct Decision {
        var exit: String?
        var entry: HullSimulation.Position?
    }

    private func session(_ stamp: Int) -> (open: Int, close: Int) {
        let date = Date(timeIntervalSince1970: Double(stamp))
        let calendar = TradingPeriods.eastern
        let day = Int(calendar.startOfDay(for: date).timeIntervalSince1970)
        let close = day + (plan.expiry == nil ? TradingPeriods.equityClose(date) : 960) * 60
        return (calendar.isDateInWeekend(date) ? close : day + 570 * 60, close)
    }

    func timedExit(_ position: PracticePosition, at time: Int) -> String? {
        let wave = plan.strategy.indicators.wave
        if wave == nil || wave?.schedule == .intraday {
            if time >= session(position.opened).close { return "EOD" }
        }
        if wave?.settings.avoidEvents == true, WaveTrend.event(at: time) != nil { return "Event" }
        return nil
    }

    // Only the transition from an observed candle to its successor can trade.
    // Wait for a trade timestamp in the new candle. Never catch up via historical OHLC.
    mutating func observe(_ bars: [Candle], quote: PracticeQuote, now: Int, position: PracticePosition?) -> Decision {
        guard let current = bars.last else { return Decision() }
        guard let previous = lastBar else {
            lastBar = current.time
            status = "Watching for the next close"
            return Decision()
        }
        guard current.time > previous, quote.time >= current.time else { return Decision() }
        lastBar = current.time
        // A stop, target or scheduled exit can arrive before the corresponding bar.
        // That bar's opening signal must not reopen the position after the exit.
        guard current.time > (lastForcedExit ?? plan.started) else { return Decision() }
        guard now - current.time <= 30, bars.count >= 2 else {
            status = "Skipped late candle"
            return Decision()
        }
        let prior = bars[bars.count - 2]
        guard prior.time == previous, prior.time + plan.interval.seconds == current.time,
              prior.coveredUntil == nil || prior.coveredUntil == current.time,
              prior.mesExpiry == current.mesExpiry else {
            status = "Skipped gap or session boundary"
            return Decision()
        }
        let boundary = current.time
        let date = Date(timeIntervalSince1970: Double(boundary))
        let instrument = quote.instrument
        let input = plan.strategy.indicators
        let clock = session(boundary)
        let regular = (clock.open..<clock.close).contains(boundary)
        let chart = SessionBars(Array(bars.dropLast()), instrument: instrument, interval: plan.interval, hours: plan.hours)
        let side: HullSimulation.Side? = position.map { $0.size > 0 ? .long : .short }
        status = "Watching for a signal"
        if let wave = input.wave {
            let hours = input.sessionChoice(for: instrument).hours(on: plan.hours)
            let candles = chart.bars(hours)
            guard candles.last?.time == prior.time,
                  let point = wave.settings.calculate(candles, instrument: instrument, interval: plan.interval,
                      hours: hours, now: date, confirmation: wave.confirmation).last ?? nil,
                  point.cross != 0 else { return Decision() }
            let direction: HullSimulation.Side = point.cross == 1 ? .long : .short
            let blocked = wave.settings.avoidEvents && WaveTrend.event(at: boundary) != nil
            let enter = point.setup && !blocked && (regular || wave.schedule == .all)
            var decision = Decision()
            if let side, direction != side, enter || wave.closes(side, on: point) { decision.exit = "WT" }
            if enter && side != direction {
                decision.entry = wave.position(direction, at: bars.count - 1, price: quote.price, tick: instrument.tick)
            }
            return decision
        }

        guard regular, boundary >= nextEntry else {
            status = regular ? "Hull exit cooldown" : "Outside US hours"
            return Decision()
        }
        let signal = HullSimulation(chart, instrument: instrument, interval: plan.interval, now: date,
                                    indicators: input, exits: plan.strategy.exits, decisionAt: boundary)
        status = signal.status
        if let side {
            guard let rule = plan.strategy.exits.turnExit, let turn = signal.signalTurn, turn != side else { return Decision() }
            switch rule.cooldown {
            case .none: nextEntry = boundary
            case .minutes: nextEntry = boundary + rule.minutes * 60
            case .session: nextEntry = clock.close
            }
            return Decision(exit: "Hull")
        }
        guard let direction = signal.pending, let exits = signal.signalExits else { return Decision() }
        return Decision(entry: .init(side: direction, entry: bars.count - 1, price: quote.price, exits: exits))
    }
}
