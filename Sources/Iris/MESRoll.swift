import Foundation

/// Unadjusted CME lead contract. The Monday roll session opens Sunday
/// at 17:00 Chicago. IBKR daily timestamps use the Monday trading date.
struct MESRoll {
    let expiry: Int
    let start: Int
    let end: Int

    private static let chicago: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }()

    init(at stamp: Int, daily: Bool = false) {
        let calendar = Self.chicago
        let date = Date(timeIntervalSince1970: Double(stamp))
        let year = calendar.component(.year, from: date)
        let month = calendar.component(.month, from: date)
        // Number quarters monotonically so the December/March step crosses years.
        func cutoff(_ quarter: Int) -> Int {
            let thirdFriday = calendar.date(from: DateComponents(year: quarter / 4, month: (quarter % 4 + 1) * 3,
                                                                  weekday: 6, weekdayOrdinal: 3))!
            let monday = calendar.date(byAdding: .day, value: -4, to: thirdFriday)!
            return Int(monday.timeIntervalSince1970) - (daily ? 0 : 7 * 3600)
        }
        var quarter = year * 4 + (month - 1) / 3
        if stamp >= cutoff(quarter) { quarter += 1 }
        expiry = quarter / 4 * 100 + (quarter % 4 + 1) * 3
        start = cutoff(quarter - 1)
        end = cutoff(quarter)
    }

    static func symbol(_ expiry: Int) -> String {
        let code = [3: "H", 6: "M", 9: "U", 12: "Z"][expiry % 100] ?? "?"
        return "MES\(code)\(String(expiry / 100).suffix(2))"
    }

    func slice(_ bars: [Candle]) -> [Candle] {
        bars.compactMap { bar in
            guard start <= bar.time, bar.time < end else { return nil }
            var result = bar
            result.mesExpiry = expiry
            return result
        }
    }

    @MainActor
    static func older(before stamp: Int, interval: Interval,
                      fetch: (Int, Int) async throws -> [Candle]) async throws -> [Candle] {
        let daily = interval == .day
        let lead = MESRoll(at: stamp - 1, daily: daily)
        let page = try await fetch(lead.expiry, stamp)
        let bars = lead.slice(page).filter { $0.time < stamp }
        // The first trade can come after the scheduled open. Only cross an
        // empty stub at that open, never jump over a missing contract.
        if bars.isEmpty, stamp - lead.start < 86400 {
            let previous = MESRoll(at: lead.start - 1, daily: daily)
            return previous.slice(try await fetch(previous.expiry, lead.start))
        }
        return bars
    }
}
