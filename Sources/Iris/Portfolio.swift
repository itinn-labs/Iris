import Foundation
import Observation

struct BrokerListing: Decodable, Equatable {
    let contractID: Int
    let symbol, local, kind, currency, venue, expiry: String

    var practiceSource: PracticeSource?
    var title: String { local.isEmpty ? symbol : local }

    var instrument: Instrument? {
        if kind == "FUT", symbol == "MES", currency == "USD", Int(expiry) != nil { return .find("MES") }
        guard kind == "STK" else { return nil }
        if let market = EuropeanMarket(rawValue: venue), market.currency == currency {
            return .find("\(venue):\(symbol)")
        }
        guard currency == "USD", symbol != "MES", EuropeanMarket(rawValue: venue) == nil else { return nil }
        return .find(symbol)
    }

    func matches(_ chart: Instrument, expiry month: Int?) -> Bool {
        guard instrument?.id == chart.id else { return false }
        return !chart.isFuture || (practiceSource == .demo && month == nil) || (month != nil && Int(expiry) == month)
    }
}

struct PositionPnL: Decodable, Equatable {
    let at: Int
    let daily, unrealized, realized: Double?
}

struct Holding: Decodable, Equatable {
    let contract: BrokerListing
    let quantity: Double
    let average, price, value, unrealized, realized: Double?
    var stream: PositionPnL?
    var displayedUnrealized: Double? { stream?.unrealized ?? unrealized }
    var displayedRealized: Double? { stream?.realized ?? realized }
    var paper: Bool?
}

struct BrokerOrder: Decodable, Equatable {
    let contract: BrokerListing
    let side, type, status, tif: String
    let quantity, filled, limit, stop: Double?
    var paperID: Int?
    var editable: Bool?
    var exitLink: String?
    var paper: Bool?
}

struct BrokerFill: Decodable, Equatable {
    let contract: BrokerListing
    let time: Int
    let reported, side, exchange: String
    let quantity, price: Double
    let fee: Double?
    let feeCurrency: String
    var paper: Bool?

    var buy: Bool { side == "BOT" || side == "BUY" }
    var action: String { buy ? "Buy" : (side == "SLD" || side == "SELL" ? "Sell" : side) }

    // Only attach a fill to a candle that includes its execution time and contract.
    func index(in bars: [Candle], instrument: Instrument, interval: Interval) -> Int? {
        guard time > 0 else { return nil }
        var stamp = time
        if !interval.isIntraday {
            stamp = interval.calendarStart(time, zone: instrument.zone, cmeSession: instrument.isFuture)
        }
        var lo = 0, hi = bars.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if bars[mid].time <= stamp { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let bar = bars[lo - 1]
        // One monthly candle can span the front-contract change.
        let expiry = interval == .month && bar.mesExpiry != nil ? MESRoll(at: time).expiry : bar.mesExpiry
        guard contract.matches(instrument, expiry: expiry),
              interval.isIntraday ? stamp < (bar.coveredUntil ?? (bar.time + interval.seconds)) : stamp == bar.time
        else { return nil }
        return lo - 1
    }
}

struct PortfolioSnapshot: Decodable {
    var currency = ""
    var values: [String: Double] = [:]
    var cash: [String: Double] = [:]
    var holdings: [String: Holding] = [:]
    var working, completed: [BrokerOrder]?
    var trades: [String: BrokerFill] = [:]
    var balancesAt = 0, workingAt = 0, completedAt = 0, tradesAt = 0
    var warning = ""

    var positions: [Holding] { holdings.values.sorted { $0.contract.title < $1.contract.title } }
    var fills: [BrokerFill] { trades.sorted { ($0.value.time, $0.key) > ($1.value.time, $1.key) }.map(\.value) }
}

struct AccountOverlay: Equatable {
    var holdings: [Holding] = []
    var orders: [BrokerOrder] = []
    var fills: [BrokerFill] = []
    var focus: BrokerFill?
    var editable: ChartExitPosition?
    var practiceTrades: [PracticeTrade] = []
}

@MainActor @Observable
final class PortfolioStore {
    enum Tab: String, CaseIterable { case balances = "Balances", positions = "Positions", orders = "Orders", trades = "Trades" }
    let isPaper: Bool
    init(paper: Bool = false) { isPaper = paper }
    var tab = Tab.balances
    var expanded = false
    var showPositions = true
    var showOrders = true
    var showTrades = true
    private(set) var accounts: [String] = []
    private(set) var slot = 0
    private(set) var snapshot: PortfolioSnapshot?
    private(set) var error: String?
    private(set) var monitoring = false
    private(set) var since = Date()
    private(set) var requestID = 0
    private(set) var focus: BrokerFill?
    private var fillsByListing: [String: [BrokerFill]] = [:]
    private var broker: Broker?

    func connect(_ session: Broker?) {
        broker = session
        clear()
        if expanded && session != nil { start() }
    }

    func toggle() {
        expanded.toggle()
        if expanded && !monitoring && broker != nil { start() }
    }

    private func clear() {
        monitoring = false
        accounts = []
        slot = 0
        focus = nil
        snapshot = nil
        fillsByListing = [:]
        error = nil
    }

    func stop() {
        request("stop")
        expanded = false
        clear()
    }

    func start() {
        clear()
        monitoring = true
        request("list")
    }

    func reload() {
        if slot > 0 { select(slot) }
        else { start() }
    }

    func select(_ index: Int) {
        guard accounts.indices.contains(index - 1) else { return }
        slot = index
        snapshot = nil
        fillsByListing = [:]
        focus = nil
        request("select")
    }

    private func request(_ action: String) {
        requestID = MarketStore.allocateID()
        since = Date()
        error = nil
        do { try broker?.portfolio(action, id: requestID, slot: slot) }
        catch { self.error = "Unable to request account data. Check IBKR." }
    }

    func receive(_ event: BrokerEvent) {
        guard monitoring else { return }
        if event.kind == "accounts" {
            accounts = event.accounts ?? []
            if accounts.isEmpty { error = "No accessible accounts reported by IBKR." }
            else if slot == 0 { select(1) }
        } else if event.id == requestID, slot > 0, var data = event.portfolio {
            if isPaper {
                for key in data.holdings.keys { data.holdings[key]?.paper = true }
                for i in data.working?.indices ?? 0..<0 { data.working?[i].paper = true }
                for key in data.trades.keys { data.trades[key]?.paper = true }
            }
            if snapshot?.trades != data.trades {
                fillsByListing = Dictionary(grouping: data.fills) { $0.contract.instrument?.id ?? "" }
            }
            snapshot = data
        }
    }

    func overlay(for instrument: Instrument) -> AccountOverlay {
        guard let data = snapshot else { return AccountOverlay() }
        let month = instrument.isFuture ? MESRoll(at: Int(Date.now.timeIntervalSince1970)).expiry : nil
        return AccountOverlay(
            holdings: showPositions ? data.positions.filter { $0.contract.matches(instrument, expiry: month) } : [],
            orders: showOrders ? (data.working ?? []).filter { $0.contract.matches(instrument, expiry: month) } : [],
            fills: showTrades ? fillsByListing[instrument.id] ?? [] : [],
            focus: showTrades && focus?.contract.instrument?.id == instrument.id ? focus : nil)
    }

    func reveal(_ fill: BrokerFill?) {
        if fill != nil { showTrades = true }
        focus = fill
    }
}
