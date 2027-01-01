import Foundation

/// A value copy. Calculations never look up a mutable chart or preset by name.
struct SignalAlert: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case custom = "Indicator output"
        case rsiHigh = "RSI · Overbought", rsiLow = "RSI · Oversold"
        case priceEMA = "Price crosses EMA", emaPair = "EMA crosses EMA"
        case vwap = "Price crosses VWAP", hull = "Hull reversal"
        case waveCross = "WaveTrend cross", waveSetup = "WaveTrend setup"
        case entry = "Entry signal", exit = "Simulated exit", invalidation = "Invalidation"

        var strategy: Bool { self == .entry || self == .exit || self == .invalidation }
        var wave: Bool { self == .waveCross || self == .waveSetup }
    }
    enum Direction: String, Codable, CaseIterable {
        case either = "Either", up = "Up", down = "Down"
    }

    var kind: Kind = .rsiHigh
    var direction: Direction = .either
    var interval: Interval
    var hours: TradingHours
    var indicators: Indicators
    var strategy: StrategyConfiguration
    var preset: String
    var minimum = 0
    var reference: StudyReference?

    var averages: [MovingAverage] { indicators.averages.filter { $0.kind == .ema } }
    var availableChecks: Int {
        WaveTrend.Filter.allCases.filter { indicators.wave.mode($0, on: interval) == .confirm }.count
    }

    var title: String {
        let detail: String
        switch kind {
        case .custom: detail = reference?.title ?? "Select an indicator"
        case .rsiHigh: detail = "RSI \(indicators.settings.length) · OB \(indicators.settings.upper)"
        case .rsiLow: detail = "RSI \(indicators.settings.length) · OS \(indicators.settings.lower)"
        case .priceEMA: detail = "Price × EMA \(averages.first?.length ?? 0)"
        case .emaPair: detail = "EMA \(averages.prefix(2).map { String($0.length) }.joined(separator: " × "))"
        case .vwap: detail = "Price × VWAP"
        case .hull: detail = "Hull \(indicators.hullSettings.length) reversal"
        case .waveCross, .waveSetup: detail = kind.rawValue + (kind == .waveSetup && minimum > 0 ? " ≥\(minimum)" : "")
        case .entry, .exit, .invalidation: detail = "\(preset) · \(kind.rawValue)"
        }
        let side = direction == .either ? "" : " · \(directionLabel(direction))"
        return "\(interval.rawValue) · \(detail)\(side)"
    }

    func issue(for item: Instrument) -> String? {
        if kind == .custom {
            guard let reference, reference.signal else { return "Choose a flag, marker or event from the library." }
            if reference.withdrawn { return "This version was withdrawn. Select a replacement." }
            for minutes in reference.instance.program?.steps.compactMap(\.minutes) ?? [] {
                if !interval.isIntraday || !minutes.isMultiple(of: interval.minutes) { return "Choose a compatible timeframe." }
            }
        }
        if item.isForex && kind == .vwap { return "Forex midpoint candles have no traded volume for VWAP." }
        if kind.strategy {
            if !HullSimulation.supports(item, interval) { return "Strategies require MES or a US listing and a timeframe under 390 minutes." }
            if let wave = strategy.indicators.wave, !wave.supports(interval) { return "Choose a timeframe compatible with the higher-timeframe filters." }
        }
        if kind == .priceEMA || kind == .emaPair {
            if averages.prefix(kind == .emaPair ? 2 : 1).contains(where: { !(1...10000).contains($0.length) }) {
                return "Use EMA lengths from 1 to 10,000."
            }
        }
        if kind == .priceEMA && averages.isEmpty { return "Add an EMA to the chart first." }
        if kind == .emaPair && (averages.count < 2 || (averages[0].length == averages[1].length && averages[0].source == averages[1].source)) {
            return "Choose two different EMAs."
        }
        if kind == .waveSetup && !(0...availableChecks).contains(minimum) { return "Choose an available confirmation count." }
        return nil
    }

    var inputDescription: String {
        switch kind {
        case .custom: return reference?.title ?? "Choose output"
        case .rsiHigh, .rsiLow:
            return "RSI \(indicators.settings.length) · \(indicators.settings.source.rawValue) · \(kind == .rsiHigh ? indicators.settings.upper : indicators.settings.lower)"
        case .priceEMA, .emaPair: return averages.prefix(kind == .emaPair ? 2 : 1).map { "\($0.title) \($0.source.rawValue)" }.joined(separator: " × ")
        case .vwap: return "VWAP · (High + Low + Close) / 3 · Chart reset periods"
        case .hull: return "Hull \(indicators.hullSettings.length) · \(indicators.hullSettings.source.rawValue)"
        case .waveCross, .waveSetup:
            let wave = indicators.wave
            let checks = WaveTrend.Filter.allCases.filter { wave.mode($0, on: interval) == .require }.map(\.label)
            return "WT \(wave.channel)/\(wave.average)/\(wave.signal) · ±\(wave.threshold)" +
                (checks.isEmpty ? "" : " · Require \(checks.joined(separator: ", "))")
        case .entry, .exit, .invalidation: return strategy.indicators.summary
        }
    }

    func directionLabel(_ side: Direction) -> String {
        guard side != .either else { return "Either" }
        let up = side == .up
        switch kind {
        case .rsiHigh: return up ? "Enter" : "Leave"
        case .rsiLow: return up ? "Leave" : "Enter"
        case .entry, .exit, .invalidation: return up ? "Long" : "Short"
        default: return up ? "Bullish" : "Bearish"
        }
    }

    func result(_ input: SignalInput) -> String? {
        guard issue(for: input.item) == nil, let last = input.bars.last else { return nil }
        if kind.strategy { return strategyResult(input) }
        let bars = SessionBars(input.bars, instrument: input.item, interval: interval, hours: hours).displayed
        guard bars.last?.time == last.time, bars.count >= 2 else { return nil }
        let i = bars.count - 1
        func match(_ up: Bool, _ description: String) -> String? {
            guard direction == .either || (direction == .up) == up else { return nil }
            return description
        }
        func crossing(_ before: Double, _ now: Double) -> String? {
            if before <= 0 && now > 0 { return match(true, "Crossed above") }
            if before >= 0 && now < 0 { return match(false, "Crossed below") }
            return nil
        }
        switch kind {
        case .custom:
            guard let reference else { return nil }
            let result = StudyEngine.run(reference.instance, bars: bars, item: input.item, frame: interval, hours: hours)
            guard let readings = result.values[reference.output], readings[i] == 1,
                  reference.kind != .flag || readings[i-1] == 0 else { return nil }
            return "\(reference.title) · v\(reference.instance.program?.version ?? 0) · \(hours.rawValue)"
        case .rsiHigh, .rsiLow:
            let settings = indicators.settings
            let values = StudyEngine.rsi(settings, bars)
            guard let prior = values[i - 1]?.value, let value = values[i]?.value else { return nil }
            let high = kind == .rsiHigh
            let band = Double(high ? settings.upper : settings.lower)
            let inside = high ? value >= band : value <= band
            guard (high ? prior >= band : prior <= band) != inside else { return nil }
            return match(inside == high, "\(inside ? "Entered" : "Left") \(high ? "overbought" : "oversold") · RSI \(priceText(value))")
        case .priceEMA, .emaPair:
            let first = averages[0]
            let a = StudyEngine.average(first, bars)
            guard let a0 = a[i - 1], let a1 = a[i] else { return nil }
            if kind == .priceEMA { return crossing(bars[i - 1].close - a0, last.close - a1) }
            let second = averages[1]
            let b = StudyEngine.average(second, bars)
            guard let b0 = b[i - 1], let b1 = b[i] else { return nil }
            return crossing(a0 - b0, a1 - b1)
        case .vwap:
            let periods = TradingPeriods(bars, instrument: input.item, interval: interval)
            let line = PriceLine.vwap(bars, periods: periods, color: indicators.vwapColor)
            guard !line.breaks.contains(i), let prior = line.values[i - 1], let value = line.values[i] else { return nil }
            return crossing(bars[i - 1].close - prior, last.close - value)
        case .hull:
            let values = indicators.hullSettings.calculate(bars)
            guard i >= 2, let a = values[i - 2], let b = values[i - 1], let c = values[i],
                  let turn = HullSimulation.turn(previous: a, pivot: b, current: c) else { return nil }
            return match(turn == .long, turn == .long ? "Turned up" : "Turned down")
        case .waveCross, .waveSetup:
            let points = indicators.wave.calculate(bars, instrument: input.item, interval: interval,
                hours: hours, now: input.closed, lastClose: input.end)
            guard let point = points[i], point.cross != 0 else { return nil }
            let label = point.cross > 0 ? "Bullish" : "Bearish"
            if kind == .waveCross { return match(point.cross > 0, "\(label) cross") }
            let score = point.score
            guard point.setup, score.passed >= minimum else { return nil }
            let strength = score.total > 0 ? " · Strength \(score.passed)/\(score.total)" : ""
            return match(point.cross > 0, "Confirmed \(label.lowercased()) setup\(strength)")
        case .entry, .exit, .invalidation: return nil
        }
    }

    private func strategyResult(_ input: SignalInput) -> String? {
        let chart = SessionBars(input.bars, instrument: input.item, interval: interval, hours: .extended)
        let settings = resolvedStrategy
        if settings.wave == nil && chart.regular.last?.time != input.bars.last?.time { return nil }
        let sim = HullSimulation(chart, instrument: input.item, interval: interval, now: input.closed,
                                 indicators: settings, exits: strategy.exits, components: input.components, source: input.source)
        let i = input.bars.count - 1
        func matches(_ side: HullSimulation.Side) -> Bool {
            direction == .either || (direction == .up) == (side == .long)
        }
        switch kind {
        case .entry:
            guard let side = sim.pending, matches(side) else { return nil }
            return "Simulated \(side.rawValue.lowercased()) signal · Next open"
        case .exit:
            guard let trade = sim.trades.last(where: { $0.exit == i && matches($0.position.side) }) else { return nil }
            return "Simulated \(trade.position.side.rawValue.lowercased()) exit · \(trade.reason.rawValue) at \(priceText(trade.price))"
        case .invalidation:
            guard let position = sim.open, matches(position.side) else { return nil }
            if settings.wave != nil {
                guard sim.pendingTurnExit else { return nil }
            } else {
                let bars = chart.bars(hours)
                guard bars.last?.time == input.bars.last?.time, sim.hull.values.count >= 3 else { return nil }
                let n = sim.hull.values.count
                guard let a = sim.hull.values[n - 3], let b = sim.hull.values[n - 2], let c = sim.hull.values[n - 1],
                      let turn = HullSimulation.turn(previous: a, pivot: b, current: c), turn != position.side else { return nil }
            }
            return "Simulated \(position.side.rawValue.lowercased()) invalidated · Opposite \(settings.wave == nil ? "Hull turn" : "WaveTrend signal")"
        default: return nil
        }
    }
}

struct SignalInput: Sendable {
    let item: Instrument
    let bars: [Candle]
    var components: [Candle] = []
    let source: Interval
    let end: Int
    var closed: Date { Date(timeIntervalSince1970: Double(end)) }
}

/// Share the same bar stream even when the rules use different indicator settings.
struct SignalFeedKey: Hashable {
    let symbol: String
    let frame: Interval
    let source: Interval
    let split: Bool
    let waveReplay: Bool
    let warmup: Int
    let days: Int

    init(_ item: Instrument, builder: BarBuilder) {
        symbol = item.id
        frame = builder.interval
        source = builder.source
        split = builder.splitSession
        waveReplay = builder.waveReplay
        warmup = builder.waveSessions ?? 0
        days = builder.days ?? 0
    }

    func covers(_ key: Self) -> Bool {
        symbol == key.symbol && frame == key.frame && source == key.source && split == key.split &&
            (!key.waveReplay || waveReplay) && warmup >= key.warmup && days >= key.days
    }
}

extension SignalAlert {
    func feedKey(_ item: Instrument) -> SignalFeedKey {
        var builder = BarBuilder(item, interval, simulate: kind.strategy, sessionAligned: hours == .regular,
                                 wave: kind.strategy && strategy.indicators.wave != nil)
        builder.waveTrend = kind.wave
        return SignalFeedKey(item, builder: builder)
    }

    private var resolvedStrategy: StrategyIndicators {
        var config = strategy.indicators
        let input: SessionChoice = hours == .regular ? .regular : .extended
        if config.wave != nil { config.wave?.settings.session = input }
        else { config.session = input }
        return config
    }

    func setup(_ item: Instrument) -> ChartSetup {
        var studies = Indicators()
        studies.clear()
        studies.waveTrend = kind.wave
        return ChartSetup(symbol: item.id, interval: interval, indicators: studies,
                          simulateHull: kind.strategy, strategyIndicators: resolvedStrategy,
                          strategyExits: strategy.exits, chartHours: hours)
    }
}

/// Each attachment starts at the current time. History warms the indicator,
/// but never emits an alert from before the live observation window.
struct SignalCursor {
    let request: Int
    var through: Int
}
