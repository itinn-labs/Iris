import Foundation
import Observation

// Manual actions are scoped to one paper process. No account number or pending
// action is persisted, and there is no replay queue across connections.
struct PaperRequest: Encodable {
    let paper: String
    var id = Int.random(in: 1...Int(Int32.max))
    var account: String?
    var ticket: PaperTicket?
    var token: String?
}

struct PaperTicket: Encodable, Equatable {
    let symbol: String
    let exchange, expiry: String?
    var side = "BUY", type = "LMT"
    var quantity = 1
    var price = 0.0, stop = 0.0, target = 0.0
    var closeID: Int?
    var orderID: Int?
    var stopID, targetID: Int?
    var oldStop, oldTarget: Double?
    var cancel = false

    init(_ instrument: Instrument, close: Holding? = nil, order: BrokerOrder? = nil, cancel: Bool = false) {
        symbol = instrument.symbol
        exchange = instrument.market?.rawValue
        let listing = close?.contract ?? order?.contract
        expiry = instrument.isFuture ? listing?.expiry ?? String(MESRoll(at: Int(Date.now.timeIntervalSince1970)).expiry) : nil
        if let close {
            closeID = close.contract.contractID
            side = close.quantity > 0 ? "SELL" : "BUY"
            quantity = Int(min(abs(close.quantity), 1_000_000))
        }
        if let order {
            orderID = order.paperID
            side = order.side
            type = order.type
            quantity = Int(min(order.quantity ?? 0, 1_000_000))
            price = order.limit ?? order.stop ?? 0
            self.cancel = cancel
        }
    }

    var title: String {
        if cancel { return "Cancel paper order" }
        if type == "EXIT" { return "Protect paper position" }
        if orderID != nil { return "Edit paper price" }
        return closeID != nil ? "Reduce paper position" : "New paper order"
    }

    func problem(for instrument: Instrument, bracket: Bool, maximum: Double?) -> String? {
        if instrument.isForex { return "Use Iris Paper to simulate Forex. IBKR Paper does not support currency pairs in Iris." }
        guard (1...1_000_000).contains(quantity), Double(quantity) <= (maximum ?? .infinity) else {
            return "Enter a whole quantity within the available size."
        }
        if cancel { return nil }
        if type == "EXIT" {
            guard closeID != nil, orderID == nil, maximum == Double(quantity) else {
                return "Protect the full position in whole shares or contracts."
            }
            guard stop != 0 || target != 0 else { return "Enter a take profit, a stop loss or both." }
            guard instrument.validExits(long: side == "SELL", mark: price,
                                       stop: stop == 0 ? nil : stop, target: target == 0 ? nil : target) else {
                return PracticeAccount.Failure.levels.rawValue
            }
            return nil
        }
        func valid(_ value: Double) -> Bool {
            let ticks = value / instrument.tick
            return value > 0 && value < 1e9 && abs(ticks - ticks.rounded()) < 0.000001
        }
        guard type == "MKT" || valid(price) else { return "Enter a positive price in increments of \(instrument.tick)." }
        if bracket {
            guard type == "LMT", valid(stop), valid(target) else { return "Enter both exit prices on valid ticks." }
            if side == "BUY" ? !(stop < price && price < target) : !(target < price && price < stop) {
                return side == "BUY" ? "Place the stop below entry and the target above." : "Place the stop above entry and the target below."
            }
        }
        return nil
    }
}

@MainActor @Observable
final class PaperSession {
    let portfolio = PortfolioStore(paper: true)
    var draft: PaperDraft? {
        didSet {
            if let previous = oldValue, previous.id != draft?.id { discard() }
        }
    }
    var selected = false
    private(set) var port: Int?
    private(set) var connected = false
    private(set) var armed = false
    private(set) var message = ""
    private var broker: Broker?
    private var pending: PaperRequest?
    private(set) var review: BrokerListing?
    private(set) var expires = Date.distantPast
    private let sendRequest: (Broker, PaperRequest) throws -> Void
    var checking: Bool { pending != nil && review == nil }
    var ready: Bool {
        guard connected, let snapshot = portfolio.snapshot else { return false }
        return portfolio.accounts.count == 1 && snapshot.balancesAt > 0 && snapshot.workingAt > 0
    }

    init(send: @escaping (Broker, PaperRequest) throws -> Void = { try $0.paper($1) }) {
        sendRequest = send
    }

    static func allowed(_ port: Int, primary: Int) -> Bool {
        (1...65535).contains(port) && port != primary && !IBKRHost.allCases.contains(where: { $0.livePort == port })
    }

    func connect(port: Int, primary: Int, start: StudioModel.StartBroker = { try $0.connect(port: $1, onEvent: $2) }) {
        guard self.port == nil, Self.allowed(port, primary: primary) else {
            message = "Use a separate paper port."
            return
        }
        self.port = port
        message = "Connecting to paper…"
        let session = Broker(.paper)
        broker = session
        do {
            try start(session, port) { [weak self, weak session] event in
                guard let self, let session, self.broker === session else { return }
                self.receive(event)
            }
        } catch { disconnect("Paper helper unavailable. Launch the bundled Iris.app.") }
    }

    func disconnect(_ reason: String = "") {
        armed = false
        clearReview()
        draft = nil
        portfolio.connect(nil)
        broker?.stop()
        broker = nil
        port = nil
        connected = false
        message = reason
    }

    private func receive(_ event: BrokerEvent) {
        switch event.kind {
        case "ready":
            connected = true
            message = "Paper orders locked."
            portfolio.connect(broker)
            portfolio.start()
        case "accounts", "portfolio":
            portfolio.receive(event)
        case "disconnect":
            disconnect(event.detail ?? "Paper disconnected. Check the paper login, port and any working orders in IBKR.")
        case "armed":
            armed = true
            message = "Manual paper orders unlocked."
        case "locked":
            armed = false
            clearReview()
            draft = nil
            message = event.detail ?? "Paper orders locked."
        case "review":
            guard armed, event.id == pending?.id, let ticket = pending?.ticket else { return }
            guard let contract = event.listing,
                  let token = event.token, !token.isEmpty, contract.contractID > 0,
                  contract.symbol == ticket.symbol, contract.instrument?.market?.rawValue == ticket.exchange,
                  contract.instrument != nil, contract.expiry == (ticket.expiry ?? ""),
                  ticket.closeID == nil || ticket.closeID == contract.contractID else {
                discard()
                message = "Paper contract did not match the ticket."
                return
            }
            pending?.token = token
            review = contract
            message = ""
        case "rejected":
            guard pending == nil || pending?.id == event.id else { return }
            clearReview()
            message = event.detail ?? "Paper request rejected."
        case "paperStatus":
            message = event.detail ?? ""
        default: break
        }
    }

    private func send(_ request: PaperRequest) {
        guard let broker, broker.role == .paper, connected else { return }
        do { try sendRequest(broker, request) }
        catch { disconnect("Paper connection lost. Check order status in IBKR.") }
    }

    func unlock(_ number: String) {
        guard ready, !armed else { return }
        send(PaperRequest(paper: "unlock", account: number.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()))
    }

    func lock() {
        armed = false
        clearReview()
        draft = nil
        send(PaperRequest(paper: "lock"))
    }

    private func clearReview() {
        pending = nil
        review = nil
        expires = .distantPast
    }

    func discard() {
        guard pending != nil else { return }
        clearReview()
        message = ""
        send(PaperRequest(paper: "discard"))
    }

    func preview(_ ticket: PaperTicket) {
        guard ready, armed, pending == nil else { return }
        let request = PaperRequest(paper: "preview", ticket: ticket)
        pending = request
        expires = Date.now.addingTimeInterval(30)
        message = "Verifying paper contract…"
        send(request)
    }

    func confirm(_ ticket: PaperTicket, now: Date = .now) {
        guard armed, ready, let request = pending, request.ticket == ticket,
              review != nil, let token = request.token, now < expires else { return }
        if let change = draft?.chart {
            guard let quote = PaperChart(session: self, store: change.store).quote(for: change.position, at: now),
                  change.ticket(mark: ticket.price) == ticket,
                  change.ticket(mark: quote.price).problem(for: quote.instrument, bracket: false,
                      maximum: Double(abs(change.position.quantity))) == nil else {
                discard()
                message = "Paper position or price changed. Review the exits again."
                return
            }
        }
        clearReview()
        message = "Paper request sent. Check Orders in IBKR for acceptance."
        portfolio.tab = .orders
        send(PaperRequest(paper: "confirm", id: request.id, token: token))
    }
}
