import SwiftUI

enum PracticeSheet: Identifiable {
    case create, trade, reduce(PracticePosition), exits(PracticePosition), test
    var id: String {
        switch self {
        case .create: "New virtual account"
        case .trade: "Simulate a trade"
        case .reduce: "Reduce position"
        case .exits: "Take profit & stop loss"
        case .test: "Start a forward test"
        }
    }
}

struct PracticeEditor: View {
    let model: StudioModel
    let action: PracticeSheet
    private let account: PracticeAccount?
    private let instrument: Instrument
    private let previous: PracticePosition?
    private let choices: [(name: String, config: StrategyConfiguration)]
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var balance = "100000"
    @State private var shareFee = "0.01"
    @State private var contractFee = "2.50"
    @State private var currency: String
    @State private var source: PracticeSource
    @State private var buy: Bool
    @State private var size: String
    @State private var settlement = ""
    @State private var useLimit = false
    @State private var limit = ""
    @State private var stop = ""
    @State private var target = ""
    @State private var selected = 0
    @State private var frame: Interval
    @State private var issue = ""
    private var practice: IrisPaper { model.practice }

    init(model: StudioModel, action: PracticeSheet) {
        self.model = model
        self.action = action
        let store = model.store
        account = model.practice.selected
        switch action {
        case .reduce(let position), .exits(let position):
            previous = position
            instrument = Instrument.find(position.symbol) ?? store.instrument
            _buy = State(initialValue: position.size < 0)
            _size = State(initialValue: String(abs(position.size)))
            if case .exits = action {
                _stop = State(initialValue: position.stop.map { String($0) } ?? "")
                _target = State(initialValue: position.target.map { String($0) } ?? "")
            }
        default:
            instrument = store.instrument
            previous = account?.positions[store.instrument.id]
            _buy = State(initialValue: true)
            _size = State(initialValue: "1")
        }
        let label = store.strategyChoices.first { $0.config.sameInputs(as: store.strategy) }?.name ?? store.strategyIndicators.name
        choices = [("Chart · " + label, store.strategy)] + store.strategyChoices
        _frame = State(initialValue: store.interval)
        _currency = State(initialValue: store.instrument.currency)
        _source = State(initialValue: store.source == .demo || store.source == .historical ? .demo : .live)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(action.id).font(.title3.bold())
                Spacer()
                Label("Iris Paper", systemImage: "desktopcomputer").foregroundStyle(.tint).fontWeight(.semibold)
            }
            Divider()
            if case .create = action {
                create
            } else if let account {
                HStack {
                    Text(account.name).bold()
                    Text("·  \(account.source.rawValue)").foregroundStyle(.secondary)
                    Spacer()
                    Text("\(instrument.id)  ·  \(account.currency)").fontWeight(.semibold)
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(alignment: .leading, spacing: 12) {
                        if case .test = action { forward(account, now: context.date) }
                        else if case .exits(let position) = action { exits(account, position, now: context.date) }
                        else if let previous, let expiry = previous.expiry,
                                expiry < MESRoll(at: Int(context.date.timeIntervalSince1970)).expiry {
                            settle(account, previous)
                        } else { ticket(account, now: context.date) }
                    }
                }
            }
            if let error = practice.failure ?? (issue.isEmpty ? nil : issue) {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        }
        .lineLimit(nil).controlSize(.regular).monospacedDigit().padding(22).frame(width: 465)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ label: String, _ text: Binding<String>, hint: String = "") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            TextField(label, text: text, prompt: Text(hint)).labelsHidden().textFieldStyle(.roundedBorder)
        }
    }

    private func buttons(_ title: String, enabled: Bool, perform: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(title, action: perform).buttonStyle(.borderedProminent).disabled(!enabled || practice.failure != nil)
            }
        }
    }

    @ViewBuilder private var create: some View {
        let candidate = PracticeAccount(name: name.trimmingCharacters(in: .whitespacesAndNewlines), source: source,
            currency: currency, startingBalance: Double(balance) ?? 0, shareFee: Double(shareFee) ?? -1,
            contractFee: currency == "USD" ? Double(contractFee) ?? -1 : 0)
        let duplicate = practice.accounts.contains { $0.name.localizedCaseInsensitiveCompare(candidate.name) == .orderedSame }
        field("Account name", $name, hint: "e.g. Index practice")
        Picker("Prices", selection: $source) {
            ForEach(PracticeSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        HStack(alignment: .bottom) {
            field("Starting balance", $balance)
            Picker("Currency", selection: $currency) {
                ForEach(["USD", "EUR", "CHF"], id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(width: 85)
        }
        HStack {
            field("Fee per share · each side", $shareFee)
            if currency == "USD" { field("Fee per MES · each side", $contractFee) }
        }
        if duplicate { Text("Choose a different account name.").foregroundStyle(.red) }
        Text("Prices, currency and fees are fixed for this account. Use a decimal point without grouping. All fills stay on this Mac.")
            .foregroundStyle(.secondary)
        buttons("Create account", enabled: candidate.valid && !duplicate) {
            if practice.create(candidate) { dismiss() }
        }
    }

    private func quote(_ account: PracticeAccount, at date: Date) -> PracticeQuote? {
        let mark = previous.flatMap { practice.price($0, source: account.source, now: Int(date.timeIntervalSince1970)) }
        guard let value = model.store.practiceQuote(at: date), value.source == account.source,
              value.instrument.id == instrument.id, previous == nil || value.expiry == previous?.expiry,
              value.time > (mark?.time ?? 0) else { return mark }
        return value
    }

    @ViewBuilder private func settle(_ account: PracticeAccount, _ position: PracticePosition) -> some View {
        Text("The MES lead contract changed. To close all \(abs(position.size)) \(position.title) locally, enter the old contract’s exit price. Iris records this as a manual settlement.")
        field("Exit price for \(position.title)", $settlement)
        let price = Double(settlement) ?? 0
        buttons("Settle \(position.title)", enabled: price > 0 && price < 1e9 && (price * 4).rounded() == price * 4) {
            do {
                try practice.settle(account: account.id, position: position, price: price, at: Int(Date.now.timeIntervalSince1970))
                dismiss()
            } catch { issue = "Stop the test and check the position before settling." }
        }
    }

    private var reducing: Bool { if case .reduce = action { return true }; return false }
    private var signedSize: Int { (Int(size).flatMap { (1...1_000_000).contains($0) ? $0 : nil } ?? 0) * (buy ? 1 : -1) }
    private var stopPrice: Double? { stop.isEmpty ? nil : Double(stop) ?? -1 }
    private var targetPrice: Double? { target.isEmpty ? nil : Double(target) ?? -1 }

    @ViewBuilder private func exits(_ account: PracticeAccount, _ p: PracticePosition, now: Date) -> some View {
        let mark = quote(account, at: now)
        let changed = p.stop != stopPrice || p.target != targetPrice
        let valid = instrument.validExits(long: p.size > 0, mark: mark?.price ?? 0, stop: stopPrice, target: targetPrice)
        let current = practice.selected?.positions[p.symbol] == p && practice.selected?.id == account.id
        HStack {
            Text("\(p.size > 0 ? "Long" : "Short") \(abs(p.size)) \(p.title) @ \(priceText(p.average))")
            Spacer()
            Text("Last  " + (mark.map { priceText($0.price) } ?? "—")).fontWeight(.medium)
        }
        HStack {
            field("Take profit", $target, hint: "None")
            field("Stop loss", $stop, hint: "None")
        }
        if !current { Text("Position changed. Reopen TP / SL.").foregroundStyle(.orange) }
        else if mark == nil { Text("Waiting for a fresh matching price.").foregroundStyle(.secondary) }
        else if !valid { Text(PracticeAccount.Failure.levels.rawValue).foregroundStyle(.orange) }
        else {
            let fees = 2 * Double(abs(p.size)) * account.fee(p.symbol)
            if let targetPrice { estimate("Net at target", p.profit(at: targetPrice) - fees, account.currency) }
            if let stopPrice { estimate("Net at stop", p.profit(at: stopPrice) - fees, account.currency) }
        }
        Text("Clear a field to remove that exit. The first level reached closes the remaining position at the observed price while Iris runs. Estimates include fees. Gaps can change the fill.")
            .font(.callout).foregroundStyle(.secondary)
        buttons(stopPrice == nil && targetPrice == nil ? "Remove exits" : "Save exits", enabled: current && changed && valid) {
            guard let fresh = quote(account, at: .now) else { issue = "Quote is no longer fresh."; return }
            do {
                try practice.updateExits(account: account.id, position: p, quote: fresh, stop: stopPrice, target: targetPrice,
                                         at: Int(Date.now.timeIntervalSince1970))
                dismiss()
            } catch let error as PracticeAccount.Failure { issue = error.rawValue }
            catch { issue = "Couldn’t save exits." }
        }
    }

    private func estimate(_ label: String, _ amount: Double, _ currency: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text((amount > 0 ? "+" : "") + priceText(amount) + " " + currency).fontWeight(.semibold)
        }
    }

    @ViewBuilder private func ticket(_ account: PracticeAccount, now: Date) -> some View {
        let price = quote(account, at: now)
        let fee = Double(abs(signedSize)) * account.fee(instrument.id)
        let limitPrice = useLimit ? Double(limit) ?? -1 : nil
        HStack {
            Picker("Order type", selection: $useLimit) {
                Text("Market").tag(false)
                Text("Limit").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            if useLimit { field("Limit price", $limit) }
        }
        HStack {
            Picker("Direction", selection: $buy) { Text("Buy").tag(true); Text("Sell").tag(false) }
                .labelsHidden().pickerStyle(.segmented).disabled(reducing)
            field(instrument.isFuture ? "Contracts" : "Shares", $size)
        }
        if let previous {
            Text("Open  \(previous.size) \(previous.title)  @  \(priceText(previous.average))")
        } else {
            HStack {
                field("Stop loss", $stop, hint: "Optional")
                field("Take profit", $target, hint: "Optional")
            }
        }
        if let price {
            LabeledContent("Last trade", value: priceText(price.price))
            LabeledContent("Estimated fee", value: "\(priceText(fee)) \(account.currency)")
        } else { Text("Waiting for a fresh matching \(account.source.rawValue.lowercased()) quote.").foregroundStyle(.secondary) }
        if instrument.isFuture { Text("MES uses $5 per point. Iris does not model futures margin.").font(.callout) }
        if useLimit {
            Text("Buy at or below your limit, sell at or above. Fills use fresh trades while Iris runs. Limits persist until filled or canceled in Positions. Funds are checked again at fill.")
                .font(.callout).foregroundStyle(.secondary)
            if let limitPrice, !limit.isEmpty && !instrument.validTick(limitPrice) {
                Text(PracticeAccount.Failure.limit.rawValue).foregroundStyle(.orange)
            } else if let limitPrice, !limit.isEmpty, let price, buy ? price.price <= limitPrice : price.price >= limitPrice {
                Text("This limit can fill immediately.").foregroundStyle(.orange)
            }
        } else {
            Text("Simulates a market fill at the latest observed trade. Stops and targets use observed prices while Iris is running. Gaps can change the fill.")
            .font(.callout).foregroundStyle(.secondary)
        }
        buttons(useLimit ? (buy ? "Place buy limit" : "Place sell limit") : (buy ? "Simulate buy" : "Simulate sell"),
                enabled: price != nil && signedSize != 0 && (limitPrice.map(instrument.validTick) ?? true)) {
            guard let fresh = quote(account, at: .now) else { issue = "Quote is no longer fresh."; return }
            do {
                try practice.manual(account: account.id, quote: fresh, size: signedSize, expected: previous,
                                    stop: stopPrice, target: targetPrice, limit: limitPrice, at: Int(Date.now.timeIntervalSince1970))
                dismiss()
            } catch let error as PracticeAccount.Failure { issue = error.rawValue }
            catch { issue = "Trade was not saved." }
        }
    }

    private func plan(at time: Int, quote: PracticeQuote) -> ForwardPlan {
        let choice = choices[selected]
        let hours = choice.config.indicators.sessionChoice(for: instrument).hours(on: model.store.chartHours)
        return ForwardPlan(name: choice.name, symbol: instrument.id, expiry: quote.expiry, interval: frame,
                           hours: hours, strategy: choice.config, quantity: signedSize, started: time)
    }

    @ViewBuilder private func forward(_ account: PracticeAccount, now: Date) -> some View {
        let config = choices[selected].config
        let wave = config.indicators.wave
        let current = quote(account, at: now)
        let canRun = HullSimulation.supports(instrument, frame) && (wave?.supports(frame) ?? true)
        Picker("Strategy", selection: $selected) {
            ForEach(choices.indices, id: \.self) { i in Text(choices[i].name).tag(i) }
        }
        HStack(alignment: .bottom) {
            Picker("Interval", selection: $frame) {
                ForEach(Array(Set(Interval.allCases + [model.store.interval])).sorted { $0.minutes < $1.minutes }, id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }.disabled(account.source == .demo)
            field(instrument.isFuture ? "Contracts" : "Shares", $size)
        }
        Text(config.indicators.summary)
        Text((wave?.riskSummary ?? config.exits.summary(for: instrument)) + " · " +
            config.indicators.sessionChoice(for: instrument).hours(on: model.store.chartHours).short + " inputs")
            .foregroundStyle(.secondary)
        if !canRun { Text("Choose a supported intraday timeframe for this preset.").foregroundStyle(.orange) }
        if current == nil { Text("Select a chart with fresh \(account.source.rawValue.lowercased()).").foregroundStyle(.secondary) }
        Text("Estimated round trip  \(priceText(account.fee(instrument.id) * Double(abs(signedSize)) * 2)) \(account.currency)")
            .font(.callout).foregroundStyle(.secondary)
        Text("Only new signals can create virtual trades. This test keeps its own copy of the strategy. It stops when you quit Iris. Existing positions stay open.")
        Text(account.source == .live ? "Runs across workspaces while fresh prices and bars arrive. No orders go to IBKR."
             : "Demo testing follows the selected chart. Keep this ticker and interval selected for updates.")
            .font(.callout).foregroundStyle(.secondary)
        buttons("Start local test", enabled: current != nil && canRun && signedSize > 0) {
            let time = Int(Date.now.timeIntervalSince1970)
            guard let fresh = quote(account, at: .now), practice.start(plan(at: time, quote: fresh), account: account.id,
                                                                      quote: fresh, at: time) else {
                issue = "Check your balance, price feed and open positions."
                return
            }
            dismiss()
        }
    }
}
