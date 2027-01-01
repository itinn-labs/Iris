import Foundation

// Standard IDEALPRO week for offline candles and dates outside the broker calendar.
struct ForexHours {
    func isOpen(_ now: Date, for instrument: Instrument) -> Bool {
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
