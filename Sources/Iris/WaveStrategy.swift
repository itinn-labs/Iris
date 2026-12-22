import Foundation

struct WaveConfirmations: Codable, Equatable {
    var hourLength = 48
    var fourLength = 21
    var rsiLength = 14
    var lookback = 3
    var lower = 30
    var upper = 70
}

struct WaveStrategy: Codable, Equatable {
    enum Schedule: String, Codable, CaseIterable {
        case all = "All hours · hold overnight"
        case intraday = "US entries · flat by 16:00"
        case swing = "US entries · hold overnight"

        var short: String {
            switch self {
            case .all: "All hours"
            case .intraday: "US intraday"
            case .swing: "US swing"
            }
        }
    }

    var interval: Interval
    var settings: WaveTrend
    var schedule: Schedule
    var confirmation = WaveConfirmations()
    var longTicks = 250
    var shortTicks = 150
    var useTarget = true
    var reward = 1.0
    var exitLevel = 50
    var rsiExit = true
    var showPane = true

    static let pullback = Self(interval: .five,
        settings: WaveTrend(session: .extended, fourHours: true, weekly: true, recentRSI: true, avoidEvents: true),
        schedule: .all)
    static let intraday = Self(interval: .fifteen,
        settings: WaveTrend(session: .extended, fourHours: true, avoidEvents: true), schedule: .intraday)
    static let swing = Self(interval: .hour, settings: WaveTrend(session: .extended, hourly: false, recentRSI: true),
                            schedule: .swing, useTarget: false)

    var summary: String { "WT \(settings.channel)/\(settings.average)/\(settings.signal) · ±\(settings.threshold) · \(schedule.short)" }
    var riskSummary: String {
        "SL \(longTicks)/\(shortTicks) ticks · " + (useTarget ? "TP \(reward.formatted())R" : "No target")
    }
    func supports(_ frame: Interval) -> Bool {
        (!settings.hourly || WaveTrend.Filter.hourly.supports(frame)) &&
        (!settings.fourHours || WaveTrend.Filter.fourHours.supports(frame))
    }

    func position(_ side: HullSimulation.Side, at index: Int, price: Double, tick: Double) -> HullSimulation.Position {
        let ticks = side == .long ? longTicks : shortTicks
        let target = max(1, (Double(ticks) * reward).rounded())
        let exits = StrategyExits(stop: Double(ticks) * tick, target: target * tick, tick: tick)!
        return .init(side: side, entry: index, price: price, exits: exits, hasTarget: useTarget)
    }

    func closes(_ side: HullSimulation.Side, on point: WaveTrend.Point) -> Bool {
        guard Double(point.cross) == -side.sign else { return false }
        let level = side.sign * point.slow
        if level > Double(exitLevel) { return true }
        guard rsiExit, level > 0, let rsi = point.rsi else { return false }
        return side == .long ? rsi > Double(confirmation.upper) : rsi < Double(confirmation.lower)
    }
}
