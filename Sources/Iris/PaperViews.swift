import SwiftUI

struct PaperConnection: View {
    let model: StudioModel
    private var paper: PaperSession { model.paper }
    @State private var host = IBKRHost.gateway
    @State private var port = "4002"

    var body: some View {
        VStack(spacing: 8) {
            if paper.port == nil {
                HStack {
                    Picker("Paper login", selection: $host) {
                        ForEach(IBKRHost.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).fixedSize()
                    .onChange(of: host) { _, value in port = String(value.paperPort) }
                    Text("Local port").foregroundStyle(.secondary)
                    TextField("Port", text: $port).frame(width: 62).accessibilityLabel("Paper socket port")
                    Button("Connect paper") { paper.connect(port: Int(port) ?? 0, primary: model.port) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!PaperSession.allowed(Int(port) ?? 0, primary: model.port))
                }
                Text(PaperSession.allowed(Int(port) ?? 0, primary: model.port)
                     ? "Sign in to a separate IBKR paper session. Live stays read only. Paper orders start locked."
                     : "Choose a separate port. Live defaults and the primary port are blocked.")
                    .foregroundStyle(.secondary)
                if !paper.message.isEmpty { Text(paper.message).foregroundStyle(.orange).help(paper.message) }
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    TimelineView(.periodic(from: .now, by: 2)) { tick in
                        Text(paper.connected && tick.date.timeIntervalSince(paper.portfolio.since) > 15 ?
                             "Waiting for paper account data. Check IBKR access." : "Connecting to paper…")
                    }
                    Button("Disconnect") { paper.disconnect() }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension Color {
    static func paperInk(_ scheme: ColorScheme) -> Color {
        Color(nsColor: Ink.color(scheme == .dark ? 0xffc277 : 0x984a00))
    }
}

struct PaperBar: View {
    @Environment(\.colorScheme) private var scheme
    let model: StudioModel
    let trade: () -> Void
    private var paper: PaperSession { model.paper }
    @State private var unlocking = false
    @State private var number = ""

    var body: some View {
        HStack(spacing: 10) {
            Label("Paper · \(String(paper.port ?? 0))", systemImage: paper.armed ? "lock.open.fill" : "lock.fill")
                .fontWeight(.semibold).foregroundStyle(Color.paperInk(scheme))
            Text(paper.message).foregroundStyle(.secondary).help(paper.message).truncationMode(.tail)
            Spacer(minLength: 0)
            if paper.armed {
                Button("Lock") { paper.lock() }
                Button("Order · \(model.store.instrument.symbol)", action: trade)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.store.instrument.isForex || model.store.source != .connected || model.current.overview != nil)
                    .help("Use the selected connected Studio chart to open a manual paper ticket.")
            } else {
                Button("Unlock paper…") { unlocking = true }
                    .disabled(!paper.ready)
                    .popover(isPresented: $unlocking) {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Unlock manual paper orders", systemImage: "lock.open").font(.headline)
                            Text("Check the Paper Trading banner in IBKR. Enter the full DU account number shown there. Iris checks it locally for this connection only.")
                            SecureField("Paper account number", text: $number)
                            Text("Keep the live API read only. Only the separate paper login needs permission to submit orders.")
                                .foregroundStyle(.secondary)
                            if !paper.message.isEmpty { Text(paper.message).font(.caption) }
                            HStack {
                                Spacer()
                                Button("Cancel") { unlocking = false }
                                Button("Unlock paper") {
                                    paper.unlock(number)
                                    number = ""
                                }.disabled(!number.uppercased().hasPrefix("DU"))
                            }
                        }
                        .lineLimit(nil).controlSize(.regular).padding(18).frame(width: 350).fixedSize(horizontal: false, vertical: true)
                        .onChange(of: paper.armed) { _, value in if value { unlocking = false } }
                        .onDisappear { number = "" }
                    }
            }
            Button("Disconnect") { paper.disconnect("Disconnected. Working paper orders can remain active in IBKR.") }
                .help("Disconnect without cancelling any working paper orders")
        }
        .padding(.horizontal, 16).frame(height: 32).background(Color.orange.opacity(0.08))
    }
}

struct PaperDraft: Identifiable {
    let id = UUID()
    let instrument: Instrument
    var close: Holding?
    var order: BrokerOrder?
    var cancel = false
    var protect = false
    var chart: PaperChartChange?
}

struct PaperOrderSheet: View {
    @Environment(\.colorScheme) private var scheme
    let model: StudioModel
    let draft: PaperDraft
    @Environment(\.dismiss) private var dismiss
    @State private var ticket: PaperTicket
    @State private var quantity: String
    @State private var price: String
    @State private var bracket = false
    @State private var stop = ""
    @State private var target = ""
    private var paper: PaperSession { model.paper }
    private var instrument: Instrument { draft.instrument }
    private var exits: Bool { bracket && ticket.type == "LMT" }
    private var editing: Bool { ticket.orderID != nil }
    private var store: MarketStore { draft.chart?.store ?? model.store }

    init(model: StudioModel, draft: PaperDraft) {
        self.model = model
        self.draft = draft
        var t = PaperTicket(draft.instrument, close: draft.close, order: draft.order, cancel: draft.cancel)
        if draft.protect { t.type = "EXIT" }
        if let chart = draft.chart { t = chart.ticket(mark: 0) }
        _ticket = State(initialValue: t)
        _quantity = State(initialValue: String(t.quantity))
        _price = State(initialValue: t.price > 0 ? String(t.price) : "")
    }

    private var order: PaperTicket {
        if draft.chart != nil { return ticket }
        var t = ticket
        t.quantity = Int(quantity) ?? 0
        if draft.protect {
            // A blank field omits a leg. Invalid input must never silently omit one.
            t.stop = stop.isEmpty ? 0 : Double(stop).flatMap { $0 > 0 ? $0 : nil } ?? -1
            t.target = target.isEmpty ? 0 : Double(target).flatMap { $0 > 0 ? $0 : nil } ?? -1
        } else {
            t.price = t.type == "MKT" ? 0 : Double(price) ?? 0
            t.stop = exits ? Double(stop) ?? 0 : 0
            t.target = exits ? Double(target) ?? 0 : 0
        }
        return t
    }

    private func fresh(_ now: Date) -> Bool {
        guard store.instrument.id == instrument.id, store.source == .connected,
              !store.connectionStale(at: now), ["Live","Streaming"].contains(store.quotes(at: now)) else { return false }
        return !instrument.isFuture || ticket.expiry == String(MESRoll(at: Int(now.timeIntervalSince1970)).expiry)
    }

    private func problem(_ t: PaperTicket, at now: Date) -> String? {
        var check = t
        if let change = draft.chart {
            let chart = PaperChart(session: paper, store: store)
            guard !model.practice.visible, fresh(now), let quote = chart.quote(for: change.position, at: now) else {
                return "Paper position, orders or quote changed. Close this review and check the chart."
            }
            check.price = quote.price
            return check.problem(for: instrument, bracket: false, maximum: Double(abs(change.position.quantity)))
        }
        if draft.protect {
            guard let close = draft.close, let snapshot = paper.portfolio.snapshot,
                  snapshot.holdings[String(close.contract.contractID)]?.quantity == close.quantity else {
                return "Position changed. Reopen TP / SL."
            }
            if snapshot.working?.contains(where: {
                $0.contract.contractID == close.contract.contractID && !["Filled","Cancelled","ApiCancelled","Inactive"].contains($0.status)
            }) == true { return "A working order exists for this contract. Check Orders before adding exits." }
            guard fresh(now), let mark = model.store.price else {
                return "Select this position’s live chart and wait for a fresh quote before adding exits."
            }
            check.price = mark
        } else if t.type == "MKT" && !t.cancel && !fresh(now) {
            return "Market orders need a fresh live quote on the matching chart."
        }
        return check.problem(for: instrument, bracket: exits, maximum: draft.close.map { abs($0.quantity) })
    }

    private func requestReview() {
        var reviewed = order
        let now = Date.now
        guard problem(reviewed, at: now) == nil else { return }
        if draft.protect {
            reviewed.price = draft.chart == nil ? store.price ?? 0 : store.practiceQuote(at: now)?.price ?? 0
            ticket.price = reviewed.price
        }
        paper.preview(reviewed)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            let t = order
            let verified = paper.review != nil
            let expired = tick.date >= paper.expires
            let busy = verified || paper.checking
            let problem = problem(t, at: tick.date)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(verified || draft.chart != nil ? "Review paper request" : t.title).font(.title3.bold())
                    Spacer()
                    Label("PAPER  \(paper.portfolio.accounts.first ?? "")", systemImage: "lock.open")
                        .foregroundStyle(Color.paperInk(scheme)).fontWeight(.semibold)
                }
                Divider()
                HStack {
                    Text(instrument.symbol).font(.title2.bold())
                    if let expiry = ticket.expiry { Text(expiry) }
                    Text(instrument.listing).foregroundStyle(.secondary)
                    Spacer()
                    if fresh(tick.date), let value = store.price {
                        Text("Chart  \(priceText(value))").fontWeight(.medium)
                    } else { Text("No fresh chart quote").foregroundStyle(.secondary) }
                }
                if verified, let listing = paper.review {
                    Text("\(listing.title) · \(listing.venue) · Contract \(String(listing.contractID))").foregroundStyle(.secondary)
                    summary(t)
                } else if t.cancel || draft.chart != nil {
                    summary(t)
                } else if draft.protect {
                    Text("\(t.side) \(t.quantity) to close · Enter either or both prices.").fontWeight(.medium)
                    HStack {
                        field("Take profit · Limit", $target)
                        field("Stop loss · Stop market", $stop)
                    }.disabled(busy)
                } else {
                    editor
                }
                if exits, problem == nil {
                    let scale = Double(t.quantity) * (instrument.contractDollarsPerPoint ?? 1)
                    HStack {
                        Text("Risk  \(priceText(abs(t.price - t.stop) * scale))")
                        Spacer()
                        Text("Reward  \(priceText(abs(t.price - t.target) * scale)) \(instrument.currency)")
                    }.fontWeight(.medium)
                }
                if draft.protect && t.stop > 0 && t.target > 0 {
                    if draft.chart?.position.bracket == true {
                        Text("Bracket exits · The other price stays unchanged. Check both orders in IBKR.")
                    } else {
                        Text("Linked exits (OCA) · A full fill cancels the other order. A partial fill reduces its size. Verify both orders in IBKR.")
                    }
                }
                Text(t.cancel ? "Cancelling can remove attached protection. Check any remaining orders in IBKR." :
                    "DAY · Regular hours. \(exits ? "Both exits expire with the trading day. Estimates exclude fees and slippage." : "Fills and stop prices can differ from the chart.")")
                    .foregroundStyle(.secondary)
                if busy && expired { Text("Review expired. Go back and review again.").foregroundStyle(.orange) }
                else if let problem { Text(problem).foregroundStyle(.secondary) }
                else if !paper.message.isEmpty { Text(paper.message).foregroundStyle(.secondary) }
                Divider()
                HStack {
                    Button(draft.chart == nil ? "Dismiss" : "Cancel") {
                        paper.discard()
                        dismiss()
                    }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if busy && draft.chart == nil { Button("Back") { paper.discard() } }
                    if verified {
                        Button(confirmTitle) {
                            guard self.problem(t, at: .now) == nil else { return }
                            paper.confirm(t)
                            dismiss()
                        }.buttonStyle(.borderedProminent).tint(Color(nsColor: Ink.color(0xa34b00)))
                        .disabled(expired || problem != nil || !paper.armed)
                    } else {
                        Button(paper.checking ? "Checking…" : "Review…") {
                            requestReview()
                        }.disabled(busy || problem != nil || !paper.armed)
                    }
                }
            }
            .monospacedDigit().controlSize(.regular).lineLimit(nil).padding(22).frame(width: 455)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { if draft.chart != nil { requestReview() } }
        .onChange(of: paper.armed) { _, active in if !active { dismiss() } }
        .onDisappear { if paper.draft?.id == draft.id { paper.draft = nil } }
    }

    private var confirmTitle: String {
        if let change = draft.chart {
            return (change.orderID == nil ? "Submit paper " : "Modify paper ") + change.exit.rawValue
        }
        if ticket.cancel { return "Confirm cancellation" }
        if editing { return "Confirm price change" }
        return draft.protect ? "Send paper exits" : "Send paper order"
    }

    private func summary(_ t: PaperTicket) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let id = t.orderID { Text("\(t.title) #\(String(id))").fontWeight(.semibold) }
            if !t.cancel, let previous = draft.order?.limit ?? draft.order?.stop {
                Text("Previous price  \(priceText(previous))")
            }
            if draft.protect {
                Text("\(t.side) \(t.quantity) to close · DAY").font(.headline)
                if let change = draft.chart {
                    let name = change.exit == .target ? "Take profit · Limit" : "Stop loss · Stop market"
                    let action = change.orderID.map { "Modify #\(String($0))" } ?? "New"
                    Text("\(action)  ·  \(name)")
                    Text((change.previous.map { priceText($0) + "  →  " } ?? "") + priceText(change.price))
                        .font(.title3.bold())
                    if change.exit == .target && t.stop > 0 { Text("Stop loss unchanged  \(priceText(t.stop))") }
                    if change.exit == .stop && t.target > 0 { Text("Take profit unchanged  \(priceText(t.target))") }
                } else {
                    if t.target > 0 { Text("Take profit · Limit  \(priceText(t.target))") }
                    if t.stop > 0 { Text("Stop loss · Stop market  \(priceText(t.stop))") }
                }
            } else {
                Text("\(t.side)  \(t.quantity)  ·  \(t.type)" + (t.price > 0 ? "  \(priceText(t.price))" : "")).font(.headline)
                if exits { Text("Stop  \(priceText(t.stop))     Target  \(priceText(t.target))") }
            }
            if draft.close != nil { Text("Reduce position · Check for other working exits before confirming.") }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
    }

    private var editor: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("Side", selection: $ticket.side) {
                    Text("Buy").tag("BUY")
                    Text("Sell").tag("SELL")
                }.disabled(editing || draft.close != nil)
                Picker("Order type", selection: $ticket.type) {
                    Text("Market").tag("MKT")
                    Text("Limit").tag("LMT")
                    Text("Stop").tag("STP")
                }.disabled(editing)
            }.labelsHidden().pickerStyle(.segmented)
            HStack {
                field(instrument.isFuture ? "Contracts" : "Shares", $quantity).disabled(editing)
                if ticket.type != "MKT" { field(ticket.type == "LMT" ? "Limit price" : "Stop trigger", $price) }
            }
            if !editing && draft.close == nil && ticket.type == "LMT" {
                Toggle("Attach stop loss and take profit", isOn: $bracket).frame(maxWidth: .infinity, alignment: .leading)
                if bracket {
                    HStack {
                        field("Stop loss", $stop)
                        field("Take profit", $target)
                    }
                }
            }
        }.disabled(paper.checking)
    }

    private func field(_ label: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            TextField(label, text: value).textFieldStyle(.roundedBorder)
        }
    }
}
