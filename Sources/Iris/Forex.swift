import Foundation

// IDEALPRO's near-term calendar includes holiday changes. Outside the supplied
// window we use normal New York hours, also used to generate offline candles.
struct ForexHours {
    let sessions: [Range<Int>]

    init(_ detail: String = "") {
        guard !detail.isEmpty else { sessions = []; return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TradingPeriods.eastern.timeZone
        formatter.dateFormat = "yyyyMMdd:HHmm"
        sessions = detail.split(separator: ";").compactMap { part in
            let pair = part.split(separator: "-")
            guard pair.count == 2, let from = formatter.date(from: String(pair[0])),
                  let to = formatter.date(from: String(pair[1])), from < to else { return nil }
            return Int(from.timeIntervalSince1970)..<Int(to.timeIntervalSince1970)
        }
    }

    func isOpen(_ now: Date, for instrument: Instrument) -> Bool {
        let stamp = Int(now.timeIntervalSince1970)
        if let first = sessions.first, let last = sessions.last, stamp >= first.lowerBound && stamp < last.upperBound {
            return sessions.contains { $0.contains(stamp) }
        }
        let parts = TradingPeriods.eastern.dateComponents([.weekday, .hour, .minute], from: now)
        let minute = parts.hour! * 60 + parts.minute!
        let close = instrument.sessionEndHour * 60
        switch parts.weekday {
        case 7: return false
        case 1: return minute >= 17 * 60 + 15
        case 6: return minute < close
        default: return !(close..<(close + 15)).contains(minute)
        }
    }
}
