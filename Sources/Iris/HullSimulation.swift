import Foundation

struct TurnExit: Codable, Equatable {
    enum Cooldown: String, Codable, CaseIterable {
        case none = "No wait", minutes = "Minutes", session = "Rest of day"
    }

    var cooldown: Cooldown = .none
    var minutes = 60

    var summary: String {
        switch cooldown {
        case .none: "Hull exit · No wait"
        case .minutes: "Hull exit · \(minutes) min wait"
        case .session: "Hull exit · Rest of day"
        }
    }
}

struct StrategyExits: Codable, Equatable {
    let stop: Double
    let target: Double
    var atrLength: Int?
    var turnExit: TurnExit?

    static let standard = StrategyExits(stop: 10, target: 14)!
    static let adaptive = StrategyExits(stop: 1.5, target: 2.25, atrLength: 14)!

    init?(stop: Double, target: Double, atrLength: Int? = nil, turnExit: TurnExit? = nil, tick: Double = 0.25) {
        guard (atrLength ?? 1) > 0, [stop, target].allSatisfy({
            $0.isFinite && $0 > 0 && (atrLength != nil || ($0 >= tick && abs($0 / tick - ($0 / tick).rounded()) < 1e-8))
        }) else { return nil }
        self.stop = stop
        self.target = target
        self.atrLength = atrLength
        self.turnExit = turnExit
    }

    func summary(for instrument: Instrument) -> String {
        if let atrLength { return "SL \(stop)× · TP \(target)× ATR \(atrLength)" }
        if !instrument.isFuture { return "SL $\(priceText(stop)) · TP $\(priceText(target))" }
        return "SL \(priceText(stop)) · TP \(priceText(target)) pt"
    }

    // Seed Wilder's average with the first full window of the instrument's replay bars.
    func atr(_ bars: [Candle]) -> [Double] {
        guard let length = atrLength, length > 0, let first = bars.first else { return [] }
        var previous = first.open, average = 0.0
        return bars.enumerated().map { i, bar in
            let range = max(previous, bar.high) - min(previous, bar.low)
            average += (range - average) / Double(min(i + 1, length))
            previous = bar.close
            return average
        }
    }

    func distances(atr: Double, tick: Double = 0.25) -> StrategyExits? {
        func points(_ multiple: Double) -> Double { max(tick, (multiple * atr / tick).rounded() * tick) }
        return StrategyExits(stop: points(stop), target: points(target), tick: tick)
    }

    // A personal preset saved on a stock may specify distances smaller than a futures tick.
    func aligned(to instrument: Instrument) -> Self {
        guard atrLength == nil, instrument.isFuture else { return self }
        var result = distances(atr: 1, tick: instrument.tick) ?? self
        result.turnExit = turnExit
        return result
    }
}

struct StrategyConfiguration: Codable, Equatable {
    var indicators = StrategyIndicators()
    var exits = StrategyExits.standard

    static let adaptive = Self(indicators: StrategyIndicators(ema: StrategyIndicators.defaultEMA), exits: .adaptive)

    static let builtIns: [(name: String, config: Self)] = {
        var adaptive = Self.adaptive
        var presets = [("Adaptive", adaptive)]
        adaptive.exits.turnExit = TurnExit(cooldown: .minutes)
        presets.append(("Adaptive · 60 min", adaptive))
        adaptive.exits.turnExit = TurnExit(cooldown: .session)
        presets.append(("Adaptive · Rest of day", adaptive))
        adaptive.indicators.session = .extended
        adaptive.indicators.emaDistanceATR = 1
        presets.append(("Adaptive · Near EMA", adaptive))
        presets.append(("WaveTrend · Pullback 5m", Self(indicators: StrategyIndicators(wave: .pullback))))
        presets.append(("WaveTrend · Intraday 15m", Self(indicators: StrategyIndicators(wave: .intraday))))
        presets.append(("WaveTrend · Swing 1h", Self(indicators: StrategyIndicators(wave: .swing))))
        return presets
    }()

    func sameInputs(as other: Self) -> Bool {
        exits == other.exits && indicators.sameInputs(as: other.indicators)
    }
}

struct StrategyIndicators: Codable, Equatable {
    enum VWAPSource: String, Codable, CaseIterable {
        case close = "Close", hlc3 = "HLC3"
    }

    var showHull = true
    var showVWAP = true
    var hull = HullSettings()
    var vwapSource = VWAPSource.close
    var vwapColor = 0x2962ff
    // An absent EMA keeps older charts and presets on session VWAP.
    var ema: MovingAverage?
    // Older presets have no distance limit. The limit is exclusive, in signal-bar ATRs.
    var emaDistanceATR: Double?
    // Older presets used extended MES bars and regular US stock bars.
    var session: SessionChoice?
    var wave: WaveStrategy?

    var name: String { wave == nil ? "Hull + \(reference)" : "WaveTrend" }

    func sessionChoice(for instrument: Instrument) -> SessionChoice {
        wave?.settings.session ?? session ?? (instrument.isFuture ? .extended : .regular)
    }
    static let defaultEMA = MovingAverage(id: 1, kind: .ema, length: 55, color: 0x673ab7)

    var filter: String { ema == nil ? "VWAP" : "EMA" }
    var reference: String { ema?.title ?? "VWAP" }
    var entrySummary: String {
        guard ema != nil, let emaDistanceATR else { return reference }
        return "\(reference) · <\(emaDistanceATR.formatted()) ATR"
    }
    var summary: String { wave?.summary ?? "HMA \(hull.length) · \(hull.source.rawValue)   /   \(entrySummary) · \(ema?.source.rawValue ?? vwapSource.rawValue)" }
    var showReference: Bool {
        get { ema?.enabled ?? showVWAP }
        set {
            if ema != nil { ema?.enabled = newValue } else { showVWAP = newValue }
        }
    }

    func sameInputs(as other: Self) -> Bool {
        hull.length == other.hull.length && hull.source == other.hull.source && vwapSource == other.vwapSource
            && ema?.length == other.ema?.length && ema?.source == other.ema?.source
            && emaDistanceATR == other.emaDistanceATR && session == other.session && wave == other.wave
    }
}

/// Simulated fills per share or MES contract. No broker, balances or order API.
struct HullSimulation {
    enum Side: String {
        case long = "Long", short = "Short"
        var sign: Double { self == .long ? 1 : -1 }
    }

    struct Position {
        let side: Side
        let entry: Int
        let price: Double
        var exits = StrategyExits.standard
        var hasTarget = true
        // Avoid missing an exact cent touch because a computed price landed one ULP away.
        var stop: Double { ((price - exits.stop * side.sign) * 1e8).rounded() / 1e8 }
        var target: Double { ((price + exits.target * side.sign) * 1e8).rounded() / 1e8 }

        func exit(on bar: Candle, index: Int, sessionEnd: Bool) -> Trade? {
            let buy = side == .long
            let stopped = buy ? bar.low <= stop : bar.high >= stop
            let reached = hasTarget && (buy ? bar.high >= target : bar.low <= target)
            // The open is known. When both levels are touched later, OHLC cannot tell which came first.
            if hasTarget && (buy ? bar.open >= target : bar.open <= target) { return Trade(self, index, target, .target) }
            if buy ? bar.open <= stop : bar.open >= stop { return Trade(self, index, bar.open, .stop) }
            if stopped { return Trade(self, index, stop, .stop, ambiguous: reached) }
            if reached { return Trade(self, index, target, .target) }
            return sessionEnd ? Trade(self, index, bar.close, .close) : nil
        }
    }

    struct Trade {
        enum Reason: String { case target = "Target", stop = "Stop", close = "EOD", turn = "Hull", wave = "WT", event = "Event", roll = "Roll", end = "End" }
        let position: Position
        let exit: Int
        let price: Double
        let reason: Reason
        let ambiguous: Bool
        var fillTime: Int?
        var points: Double { (price - position.price) * position.side.sign }

        init(_ position: Position, _ exit: Int, _ price: Double, _ reason: Reason, ambiguous: Bool = false, fillTime: Int? = nil) {
            self.position = position
            self.exit = exit
            self.price = price
            self.reason = reason
            self.ambiguous = ambiguous
            self.fillTime = fillTime
        }
    }

    struct Results {
        var equity = [0.0]
        var wins = 0
        var drawdown = 0.0
        var net: Double { equity.last! }

        init(_ trades: [Trade], cost: Double, quantity: Int = 1) {
            var peak = 0.0
            for trade in trades {
                let change = ((trade.points - cost) * 1e8).rounded() / 1e8 * Double(quantity)
                if change > 0 { wins += 1 }
                let balance = ((equity.last! + change) * 1e8).rounded() / 1e8
                equity.append(balance)
                peak = max(peak, balance)
                drawdown = max(drawdown, peak - balance)
            }
        }
    }

    var indicators: StrategyIndicators
    let periods: TradingPeriods
    let hull: PriceLine
    let vwap: PriceLine
    private let ema: [Double?]?
    private let chart: SessionBars
    let inputHours: TradingHours
    private(set) var wavePoints: [WaveTrend.Point?] = []
    var overlays: [PriceLine] {
        if indicators.wave != nil { return [] }
        var lines: [PriceLine] = []
        if indicators.showHull {
            lines.append(PriceLine(title: "SIM \(hull.title)", color: indicators.hull.falling,
                                   values: hull.values, risingColor: indicators.hull.rising))
        }
        if let average = indicators.ema, let ema {
            if average.enabled {
                lines.append(PriceLine(title: "SIM \(average.title) \(average.source.rawValue)", color: average.color, values: ema))
            }
        } else if indicators.showVWAP {
            lines.append(PriceLine(title: "SIM VWAP \(indicators.vwapSource.rawValue)", color: indicators.vwapColor,
                                   values: vwap.values, breaks: vwap.breaks))
        }
        return lines.map {
            var line = chart.project($0, from: inputHours)
            line.session = inputHours
            return line
        }
    }
    private(set) var trades: [Trade] = []
    private(set) var open: Position?
    private(set) var pending: Side?
    private(set) var pendingTurnExit = false
    private(set) var signalExits: StrategyExits?
    private(set) var signalTurn: Side?
    // Include empty ranges so a valid session with no trades still counts in comparisons.
    private(set) var sessionTrades: [Int: Range<Int>] = [:]
    var sessions: Int { sessionTrades.count }
    private(set) var skipped = 0
    private(set) var turns = 0
    private(set) var status = "Outside the US session"

    var summary: String {
        if pendingTurnExit { return indicators.wave == nil ? "Hull exit · Next open (sim)" : "WaveTrend exit · Next open (sim)" }
        if let open { return "Simulated \(open.side.rawValue.lowercased()) · \(priceText(open.price))" }
        if let pending { return "\(pending.rawValue) setup · Next open (sim)" }
        return "\(indicators.name) · \(status)"
    }

    func positions(in indices: ClosedRange<Int>) -> [Position] {
        var result = trades.filter { $0.position.entry <= indices.upperBound && $0.exit >= indices.lowerBound }.map(\.position)
        if let open, open.entry <= indices.upperBound { result.append(open) }
        return result
    }

    static func supports(_ instrument: Instrument, _ interval: Interval) -> Bool {
        !instrument.isForex && instrument.market == nil && interval.minutes < 390
    }

    static func turn(previous: Double, pivot: Double, current: Double) -> Side? {
        if previous > pivot && current > pivot { return .long }
        if previous < pivot && current < pivot { return .short }
        return nil
    }

    static func signal(previous: Double, pivot: Double, current: Double, close: Double, reference: Double) -> Side? {
        guard let side = turn(previous: previous, pivot: pivot, current: current),
              side.sign * (close - reference) < 0 else { return nil }
        return side
    }

    init(_ chart: [Candle], instrument: Instrument, interval: Interval, now: Date = .now,
         indicators: StrategyIndicators = StrategyIndicators(), exits: StrategyExits = .standard,
         chartHours: TradingHours = .extended) {
        let bars = SessionBars(chart, instrument: instrument, interval: interval, hours: chartHours)
        self.init(bars, instrument: instrument, interval: interval, now: now, indicators: indicators, exits: exits)
    }

    init(_ chart: SessionBars, instrument: Instrument, interval: Interval, now: Date = .now,
         indicators: StrategyIndicators, exits: StrategyExits, components: [Candle] = [], source: Interval? = nil, decisionAt: Int? = nil) {
        self.indicators = indicators
        let exits = exits.aligned(to: instrument)
        self.chart = chart
        inputHours = indicators.sessionChoice(for: instrument).hours(on: chart.hours)
        let indices = chart.chartIndices(from: inputHours)
        let bars = chart.bars(inputHours)
        periods = TradingPeriods(bars, instrument: instrument, interval: interval, dailySessions: true)
        if let wave = indicators.wave {
            hull = PriceLine(title: "", color: 0, values: [])
            vwap = hull
            ema = nil
            let raw = components.isEmpty ? chart.extended : components
            let replay = WaveReplay(chart: chart, raw: raw, source: source ?? interval, instrument: instrument,
                                    frame: interval, input: inputHours, strategy: wave, now: now)
            trades = replay.trades
            open = replay.open
            pending = replay.pending
            pendingTurnExit = replay.exitQueued
            sessionTrades = replay.sessions
            status = replay.status
            wavePoints = replay.points
            return
        }
        hull = indicators.hull.line(bars)
        vwap = .vwap(bars, periods: periods, color: indicators.vwapColor, useClose: indicators.vwapSource == .close)
        ema = indicators.ema?.calculate(bars)
        let distanceLimit = indicators.ema == nil ? nil : indicators.emaDistanceATR
        // Fixed brackets still need ATR 14 when the entry filter is enabled.
        let atrSettings = exits.atrLength == nil && distanceLimit != nil ? StrategyExits.adaptive : exits
        let atr = atrSettings.atr(bars)
        guard Self.supports(instrument, interval), let last = bars.indices.last else { return }
        let step = interval.seconds
        let clock = Int(now.timeIntervalSince1970)
        let overnightSeconds = instrument.isFuture && inputHours == .extended ? 930 * 60 : 0
        let overnight = (overnightSeconds + step - 1) / step
        for span in periods.spans where span.session == .regular {
            let start = Int(span.start + 0.5)
            let end = Int(span.end + 0.5) - 1
            if let decisionAt, !(bars[start].time..<bars[start].time + 390 * 60).contains(decisionAt) { continue }
            let date = Date(timeIntervalSince1970: Double(bars[start].time))
            let parts = TradingPeriods.eastern.dateComponents([.hour, .minute], from: date)
            if !instrument.isFuture && TradingPeriods.equityClose(date) != 960 {
                skipped += 1
                if end == last { status = "Shortened session excluded" }
                continue
            }
            let closeTime = bars[start].time + 390 * 60
            let inProgress = end == last && clock < closeTime
            // Extended stock VWAP includes the day's available pre-market trades.
            let anchor = start - overnight
            guard parts.hour == 9, parts.minute == 30,
                  anchor >= 0, (!instrument.isFuture && inputHours == .extended) || vwap.breaks.contains(anchor),
                  bars[start].time - bars[anchor].time == overnightSeconds,
                  start >= 2, hull.values[start - 2] != nil,
                  start + 1 >= max(indicators.ema?.length ?? 0, atrSettings.atrLength ?? 0),
                  (anchor...end).allSatisfy({ i in
                      if i >= start, indices?[i] == -1 { return false }
                      let boundary = i < start ? bars[start].time : closeTime
                      let expected = min(bars[i].time + step, boundary)
                      let through = bars[i].coveredUntil ?? (bars[i].time + step)
                      if i == end && inProgress { return through >= min(clock, expected) }
                      return through == expected && (i == end ? expected == closeTime : bars[i + 1].time == expected)
                  }) else {
                skipped += 1
                if end == last { status = "Incomplete session or insufficient history" }
                continue
            }
            let firstTrade = trades.count
            var nextEntry = bars[start].time
            var distances = exits
            status = "Waiting for a closed US candle"
            for i in start...end {
                let bar = bars[i]
                // Forward tests start flat. Earlier bars warm indicators but cannot open a historical trade.
                if let decisionAt, bar.time + step != decisionAt { continue }
                let index = indices?[i] ?? i
                guard bar.time <= clock else { break }
                if pendingTurnExit, let position = open, let rule = exits.turnExit {
                    trades.append(Trade(position, index, bar.open, .turn))
                    open = nil
                    pendingTurnExit = false
                    switch rule.cooldown {
                    case .none: nextEntry = bar.time
                    case .minutes: nextEntry = bar.time + rule.minutes * 60
                    case .session: nextEntry = closeTime
                    }
                    status = nextEntry >= closeTime ? "Paused until next session" : "Hull exit filled"
                } else if let side = pending {
                    open = Position(side: side, entry: index, price: bar.open, exits: distances)
                    pending = nil
                }
                // Queued fills use the open. New decisions require the completed candle.
                let barEnd = min(bar.time + step, closeTime)
                if barEnd > clock { break }
                let final = barEnd == closeTime
                guard let a = hull.values[i - 2], let b = hull.values[i - 1], let c = hull.values[i] else { continue }
                if decisionAt != nil { signalTurn = Self.turn(previous: a, pivot: b, current: c) }
                if let position = open {
                    if let trade = position.exit(on: bar, index: index, sessionEnd: final) {
                        trades.append(trade)
                        open = nil
                    } else {
                        if exits.turnExit != nil, let turn = Self.turn(previous: a, pivot: b, current: c) {
                            pendingTurnExit = turn != position.side
                        }
                        continue
                    }
                }
                if final { status = "US session closed"; continue }
                // The next potential fill is at barEnd, including shortened session bars.
                if barEnd < nextEntry {
                    status = nextEntry >= closeTime ? "Paused until next session" : "Hull exit cooldown"
                    continue
                }
                guard let average = (ema ?? vwap.values)[i] else {
                    status = "Waiting for \(indicators.reference)"
                    continue
                }
                if Self.turn(previous: a, pivot: b, current: c) != nil { turns += 1 }
                pending = Self.signal(previous: a, pivot: b, current: c, close: bar.close, reference: average)
                if pending != nil, let distanceLimit, abs(bar.close - average) >= distanceLimit * atr[i] {
                    pending = nil
                    status = "Outside EMA distance limit"
                    continue
                }
                if pending != nil, exits.atrLength != nil {
                    guard let resolved = exits.distances(atr: atr[i], tick: instrument.tick) else { pending = nil; continue }
                    distances = resolved
                }
                if decisionAt != nil, pending != nil { signalExits = distances }
                let slope = c > b ? "rising" : c < b ? "falling" : "flat"
                let location = bar.close < average ? "below" : bar.close > average ? "above" : "at"
                status = "Hull \(slope) · Close \(location) \(indicators.reference)"
            }
            if clock >= closeTime { sessionTrades[bars[start].time] = firstTrade..<trades.count }
            if bars[end].time < (chart.extended.last?.time ?? 0) { status = "Outside the US session" }
        }
    }
}
