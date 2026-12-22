import Foundation

/// A session is keyed by the UTC day containing its 09:30 New York open.
/// This keeps the research calendar independent of the display time zone.
struct MESQuarter {
    let expiry: String
    let before: Int
    var days: Set<Int>

    static func date(_ ymd: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: ymd / 10000, month: ymd / 100 % 100, day: ymd % 100))!
    }

    private init(_ expiry: String, _ from: Int, _ through: Int, excluding: [Int]) {
        self.expiry = expiry
        let first = Int(Self.date(from).timeIntervalSince1970) / 86400
        let last = Int(Self.date(through).timeIntervalSince1970) / 86400
        let skipped = Set(excluding.map { Int(Self.date($0).timeIntervalSince1970) / 86400 })
        // The study requested 15 weeks ending Sunday at 20:00 UTC, with a later final snapshot.
        before = (last + (expiry == "202612" ? 5 : 2)) * 86400 + 20 * 3600
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        days = Set((first...last).filter { day in
            !skipped.contains(day) && !calendar.isDateInWeekend(Date(timeIntervalSince1970: Double(day * 86400)))
        })
    }

    // Frozen lead-contract dates and closed or shortened sessions from the MES study.
    static let study = [
        MESQuarter("202503", 20250102, 20250314, excluding: [20250109, 20250120, 20250217]),
        MESQuarter("202506", 20250317, 20250613, excluding: [20250418, 20250526]),
        MESQuarter("202509", 20250616, 20250912, excluding: [20250619, 20250703, 20250704, 20250901]),
        MESQuarter("202512", 20250915, 20251212, excluding: [20251127, 20251128]),
        MESQuarter("202603", 20251215, 20260313, excluding: [20251224, 20251225, 20260101, 20260119, 20260216]),
        MESQuarter("202606", 20260316, 20260612, excluding: [20260403, 20260525]),
        MESQuarter("202609", 20260615, 20260911, excluding: [20260619, 20260703, 20260907]),
        MESQuarter("202612", 20260914, 20261211, excluding: [20261126, 20261127])
    ]
}

struct ComparisonPeriod: Equatable {
    enum Choice: String, CaseIterable {
        case five = "Latest 5 sessions"
        case twenty = "Latest 20 sessions"
        case study = "Research · 484 sessions"
        case custom = "Custom research dates"
    }

    static let bounds = MESQuarter.date(20250102)...MESQuarter.date(20261211)
    var choice: Choice = .twenty
    var from = bounds.lowerBound
    var through = bounds.upperBound

    var latest: Int? {
        switch choice {
        case .five: 5
        case .twenty: 20
        case .study, .custom: nil
        }
    }

    var quarters: [MESQuarter] {
        switch choice {
        case .five, .twenty: return []
        case .study: return MESQuarter.study
        case .custom:
            let first = Int(from.timeIntervalSince1970) / 86400
            let last = Int(through.timeIntervalSince1970) / 86400
            return MESQuarter.study.compactMap { quarter in
                let days = quarter.days.filter { $0 >= first && $0 <= last }
                guard !days.isEmpty else { return nil }
                var selected = quarter
                selected.days = days
                return selected
            }
        }
    }

    func source(for trials: [StrategyTrial], equity: Bool = false) -> Interval {
        guard equity || latest == nil else { return .minute }
        // Every source candle must fit inside both cash-session cuts and every selected interval.
        if !trials.contains(where: { $0.strategy.indicators.wave != nil }), trials.allSatisfy({ $0.interval.minutes.isMultiple(of: 15) }) { return .fifteen }
        if trials.allSatisfy({ $0.interval.minutes.isMultiple(of: 5) }) { return .five }
        return .minute
    }
}

/// Stocks use the study's US dates on one continuous ticker. A 4h chart has only
/// two regular candles per day, so allow eight extra weeks for indicator warm-up.
struct EquityHistory {
    let days: Set<Int>?
    let before: Int?
    let weeks: Int

    init(period: ComparisonPeriod, trials: [StrategyTrial]) {
        let dates = Set(period.quarters.flatMap(\.days))
        if let first = dates.min(), let last = dates.max() {
            days = dates
            before = (last + 1) * 86400
            weeks = (last - first) / 7 + 1 + 8
        } else {
            days = nil
            before = nil
            weeks = trials.contains { $0.interval.minutes > 60 } ? 14 : 7
        }
    }

    func pages(source: Interval) -> Int { source == .minute ? weeks : (weeks + 14) / 15 }
}
