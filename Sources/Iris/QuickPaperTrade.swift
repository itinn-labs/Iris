import SwiftUI

extension StudioModel {
    func quickTrade(account: PracticeAccount, instrument: Instrument, size: Int, limit: Double?, now: Date) throws {
        guard settings.oneClickPaper, practice.visible, practice.quickUnlocked, practice.selected?.id == account.id,
              current.overview == nil,
              store.instrument.id == instrument.id else { throw PracticeAccount.Failure.changed }
        guard let quote = store.practiceQuote(at: now) else { throw PracticeAccount.Failure.quote }
        try practice.manual(account: account.id, quote: quote, size: size, expected: account.positions[instrument.id],
                            limit: limit, at: Int(now.timeIntervalSince1970))
    }
}

struct PracticeLimitField: View {
    let plot: CandlePlot?
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Limit price", text: $text)
            .focused($focused)
            .help(plot == nil ? "Enter the limit price" : "Type a price or click the chart or price axis to pick a limit.")
            .onChange(of: focused) {
                if focused { plot?.drawing.cancel() }
                plot?.limitField = focused ? $text : nil
            }
            .onSubmit { focused = false }
            .onExitCommand { focused = false }
            .onDisappear { plot?.limitField = nil }
    }
}

struct QuickPaperTrade: View {
    let model: StudioModel
    let account: PracticeAccount
    let instrument: Instrument
    @State private var quantity: String

    init(model: StudioModel, account: PracticeAccount, instrument: Instrument) {
        self.model = model
        self.account = account
        self.instrument = instrument
        _quantity = State(initialValue: instrument.isForex ? "1000" : "1")
    }
    @State private var limit = ""
    @State private var useLimit = false
    @State private var message = ""
    @State private var confirmUnlock = false
    private var unlocked: Bool { model.settings.oneClickPaper && model.practice.quickUnlocked }
    private var size: Int { Int(quantity).flatMap { (1...1_000_000).contains($0) ? $0 : nil } ?? 0 }
    private var price: Double? { useLimit ? Double(limit) ?? -1 : nil }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            // A quote can redraw the view between ticks, after the timeline's scheduled date.
            let quote = model.store.practiceQuote(at: .now)
            let blocked = blockReason(quote)
            HStack(spacing: 6) {
                Text("Iris Paper").foregroundStyle(.tint).bold().fixedSize()
                Picker("Virtual account", selection: Binding(get: { account.id }, set: model.practice.select)) {
                    ForEach(model.practice.accounts) { row in Text(row.name).tag(row.id) }
                }.labelsHidden().frame(minWidth: 80, idealWidth: 105, maxWidth: useLimit ? 100 : 130).help(account.name)
                Divider().frame(height: 17)
                Text(instrument.displaySymbol).bold().fixedSize()
                Picker("Order", selection: $useLimit) {
                    Text("Market").tag(false)
                    Text("Limit").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                if useLimit {
                    PracticeLimitField(plot: model.current.selected.plot, text: $limit).frame(width: 84)
                }
                Text(instrument.isForex ? "Units" : "Qty").foregroundStyle(.secondary)
                TextField("Quantity", text: $quantity).frame(width: 50)
                Button {
                    if unlocked { model.practice.quickUnlocked = false }
                    else if model.settings.oneClickPaper { model.practice.quickUnlocked = true }
                    else { confirmUnlock = true }
                    message = ""
                } label: {
                    Label(unlocked ? "Lock" : "Unlock", systemImage: unlocked ? "lock.open.fill" : "lock.fill")
                        .foregroundStyle(unlocked ? Color.orange : Color.primary)
                }
                .fixedSize()
                .help(unlocked ? "Lock one-click orders for this virtual account" : "Unlock simulated Buy and Sell without further confirmation")
                .alert("Enable one-click Iris Paper trading?", isPresented: $confirmUnlock) {
                    Button("Enable and unlock") {
                        guard model.practice.visible, model.practice.selected?.id == account.id else { return }
                        model.settings.oneClickPaper = true
                        model.practice.quickUnlocked = true
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Buy and Sell immediately simulate orders in \(account.name). This enables one-click trading in Settings. Switching accounts or restarting locks the bar again. No orders go to IBKR.")
                }
                Group {
                    button(buy: false)
                    button(buy: true)
                }.disabled(!unlocked || blocked != nil)
                let market = quote.map { $0.displayPrices } ?? "—"
                let status = !unlocked ? "Locked" : blocked ?? (message.isEmpty ? market : message)
                Text(status).foregroundStyle(.secondary).help(status).truncationMode(.tail).layoutPriority(-1)
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).frame(height: 36)
                .lineLimit(1).monospacedDigit().controlSize(.regular).textFieldStyle(.roundedBorder)
        }
        .onChange(of: account.limits?[instrument.id]) { message = "" }
        .onChange(of: quantity) { message = "" }
        .onChange(of: limit) { message = "" }
        .onChange(of: useLimit) { message = "" }
    }

    private func blockReason(_ quote: PracticeQuote?) -> String? {
        if let failure = model.practice.failure { return failure }
        if model.practice.runs[account.id]?.plan.symbol == instrument.id { return "Forward test active" }
        if let order = account.limits?[instrument.id] {
            if let expiry = order.expiry, expiry != MESRoll(at: Int(Date.now.timeIntervalSince1970)).expiry {
                return "Rolled · Clear limit in Positions"
            }
            return order.rejection ?? "Limit \(instrument.formatPrice(order.price)) · See Positions"
        }
        guard instrument.isForex || account.currency == instrument.currency else { return "Requires \(instrument.currency)" }
        guard let quote, quote.source == account.source else { return "Needs fresh " + account.source.rawValue.lowercased() }
        if model.practice.usdRate(instrument, account: account, now: Int(Date.now.timeIntervalSince1970)) == nil {
            return PracticeAccount.Failure.conversion.rawValue
        }
        if size == 0 { return "Check quantity" }
        if let price, !instrument.validTick(price) { return "Enter limit · tick " + String(instrument.tick) }
        return nil
    }

    private func button(buy: Bool) -> some View {
        Button(buy ? "Buy" : "Sell") {
            do {
                try model.quickTrade(account: account, instrument: instrument, size: buy ? size : -size, limit: price, now: .now)
                if let updated = model.practice.selected, updated.fills.count > account.fills.count, let fill = updated.fills.last {
                    message = "Last fill  \(buy ? "+" : "-")\(size) @ \(instrument.formatPrice(fill.price))"
                }
            } catch let error as PracticeAccount.Failure { message = error.rawValue }
            catch { message = "Couldn’t save order" }
        }.buttonStyle(.borderedProminent).tint(Color(nsColor: Ink.color(buy ? 0x00715f : 0xbc2344))).fixedSize()
            .help("Simulate \(buy ? "buying" : "selling") \(size) \(instrument.symbol) in \(account.name) without confirmation.")
    }
}
