import Foundation

// IBKR primary exchange codes. The chart uses local civil time for intraday
// boundaries, regardless of the user's chosen display time zone.
enum EuropeanMarket: String, CaseIterable {
    case xetra = "IBIS", xetra2 = "IBIS2", amsterdam = "AEB", paris = "SBF"
    case brussels = "ENEXT.BE", milan = "BVME", madrid = "BM", lisbon = "BVL"
    case helsinki = "HEX", vienna = "VSE", zurich = "EBS"

    var city: String {
        switch self {
        case .xetra, .xetra2: "Berlin"
        case .milan: "Rome"
        case .amsterdam: "Amsterdam"
        case .paris: "Paris"
        case .brussels: "Brussels"
        case .madrid: "Madrid"
        case .lisbon: "Lisbon"
        case .helsinki: "Helsinki"
        case .vienna: "Vienna"
        case .zurich: "Zurich"
        }
    }

    var name: String {
        switch self {
        case .xetra, .xetra2: "Xetra"
        case .milan: "Milan"
        case .zurich: "SIX"
        default: city
        }
    }

    var currency: String { self == .zurich ? "CHF" : "EUR" }
    var zone: TimeZone { TimeZone(identifier: "Europe/" + city)! }
    var open: Int {
        switch self {
        case .lisbon: 480
        case .helsinki: 600
        default: 540
        }
    }
    var close: Int { open + 510 }
    var hours: String { String(format: "%02d:00–%02d:30", open / 60, close / 60) }
}
