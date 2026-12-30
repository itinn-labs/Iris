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

// A modeless ticket keeps the original chart, account and position while the user picks a price.
struct PracticeOrder: Identifiable {
    let id = UUID()
    let pane: ChartPane
    let instrument: Instrument
    let account: PracticeAccount
    let action: PracticeSheet
    var limit: Double?
    var buy = true

    @MainActor func matches(_ model: StudioModel) -> Bool {
        model.practice.visible && model.practice.selected?.id == account.id &&
        model.current.selected === pane && pane.store.instrument.id == instrument.id
    }
}

extension StudioModel {
    func limitAction(for pane: ChartPane) -> ((Double, Bool) -> Void)? {
        let item = pane.store.instrument
        guard practice.visible, practiceOrder == nil, let account = practice.selected,
              practice.failure == nil, item.isForex || account.currency == item.currency, account.limits?[item.id] == nil,
              practice.runs[account.id]?.plan.symbol != item.id,
              pane.store.source == (account.source == .demo ? .demo : .connected) else { return nil }
        let accountID = account.id
        return { [weak self, weak pane] price, buy in
            guard let self, let pane, item.validTick(price), let selected = practice.selected,
                  selected.id == accountID, practiceOrder == nil else { return }
            let order = PracticeOrder(pane: pane, instrument: item, account: selected, action: .trade,
                                      limit: price, buy: buy)
            if order.matches(self) { practiceOrder = order }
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
    private let order: PracticeOrder?
    @Environment(\.dismiss) private var dismissSheet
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

    init(model: StudioModel, action: PracticeSheet, order: PracticeOrder? = nil) {
        self.model = model
        self.action = action
        self.order = order
        let store = model.store
        account = order?.account ?? model.practice.selected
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
            instrument = order?.instrument ?? store.instrument
            previous = account?.positions[instrument.id]
            _buy = State(initialValue: order?.buy ?? true)
            _size = State(initialValue: instrument.isForex ? "1000" : "1")
        }
        if let price = order?.limit {
            _useLimit = State(initialValue: true)
            _limit = State(initialValue: String(format: "%.*f", instrument.decimals, price))
        }
        let label = store.strategyChoices.first { $0.config.sameInputs(as: store.strategy) }?.name ?? store.strategyIndicators.name
        choices = [("Chart · " + label, store.strategy)] + store.strategyChoices
        _frame = State(initialValue: store.interval)
        _currency = State(initialValue: store.instrument.isForex ? "USD" : store.instrument.currency)
        _source = State(initialValue: store.source == .demo || store.source == .historical ? .demo : .live)
    }

    private func dismiss() {
        if order != nil { model.practiceOrder = nil }
        else { dismissSheet() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: order == nil ? 13 : 10) {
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
                    Text(account.name).bold().lineLimit(1).help(account.name)
                    Text("·  \(account.source.rawValue)").foregroundStyle(.secondary).fixedSize()
                    Spacer()
                    Text("\(instrument.isForex ? instrument.displaySymbol : instrument.id)  ·  \(account.currency)").fontWeight(.semibold)
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let now = Date.now
                    VStack(alignment: .leading, spacing: order == nil ? 12 : 8) {
                        if case .test = action { forward(account, now: now) }
                        else if case .exits(let position) = action { exits(account, position, now: now) }
                        else if let previous, let expiry = previous.expiry,
                                expiry < MESRoll(at: Int(now.timeIntervalSince1970)).expiry {
                            settle(account, previous)
                        } else { ticket(account, now: now) }
                    }
                }
            }
            if let error = practice.failure ?? (issue.isEmpty ? nil : issue) {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        }
        .lineLimit(nil).controlSize(.regular).monospacedDigit().padding(order == nil ? 22 : 16)
        .frame(width: order == nil ? 465 : nil)
        .fixedSize(horizontal: false, vertical: order == nil)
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
        let valid = instrument.validExits(long: p.size > 0, mark: mark?.execution(-p.size) ?? 0, stop: stopPrice, target: targetPrice)
        let current = practice.selected?.positions[p.symbol] == p && practice.selected?.id == account.id
        HStack {
            Text("\(p.size > 0 ? "Long" : "Short") \(abs(p.size)) \(p.title) @ \(instrument.formatPrice(p.average))")
            Spacer()
            Text("Exit  " + (mark.map { instrument.formatPrice($0.execution(-p.size)) } ?? "—")).fontWeight(.medium)
        }
        HStack {
            field("Take profit", $target, hint: "None")
            field("Stop loss", $stop, hint: "None")
        }
        if !current { Text("Position changed. Reopen TP / SL.").foregroundStyle(.orange) }
        else if mark == nil { Text("Waiting for a fresh matching price.").foregroundStyle(.secondary) }
        else if !valid { Text(PracticeAccount.Failure.levels.rawValue).foregroundStyle(.orange) }
        else {
            estimates(entry: p.average, size: p.size, account: account, now: now)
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

    @ViewBuilder private func estimates(entry: Double, size: Int, account: PracticeAccount, now: Date) -> some View {
        let usd = practice.usdRate(instrument, account: account, now: Int(now.timeIntervalSince1970))
        let estimate = ChartExitEstimate(instrument, entry: entry, size: size, account: account, usdRate: usd)
        if instrument.isForex, previous == nil, let rate = instrument.quoteRate(to: account.currency, price: entry, usdRate: usd) {
            LabeledContent("Est. reserved", value: priceText(Double(abs(size)) * entry * rate) + " " + account.currency)
        }
        ForEach([ChartExit.target, .stop], id: \.self) { exit in
            if let price = exit == .target ? targetPrice : stopPrice, instrument.validTick(price) {
                HStack {
                    Text(exit == .target ? "Net at target" : "Net at stop")
                    Spacer()
                    if instrument.isForex { Text(instrument.pipText(entry: entry, exit: price, size: size)) }
                    if let money = estimate.money(at: price) {
                        Text(money).fontWeight(.semibold)
                    } else { Text("Awaiting FX rate").foregroundStyle(.secondary) }
                }
            }
        }
    }

    @ViewBuilder private func orderFields(_ account: PracticeAccount, price: PracticeQuote?, now: Date) -> some View {
        let fee = Double(abs(signedSize)) * account.fee(instrument.id)
        HStack(alignment: .bottom) {
            Picker("Order type", selection: $useLimit) {
                Text("Market").tag(false)
                Text("Limit").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            if useLimit {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Limit price").font(.callout).foregroundStyle(.secondary)
                    PracticeLimitField(plot: order?.pane.plot, text: $limit)
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
        if useLimit, order != nil {
            Text("Click the limit field, then pick a price on the chart.").font(.callout).foregroundStyle(.secondary)
        }
        HStack(alignment: .bottom) {
            Picker("Direction", selection: $buy) { Text("Buy").tag(true); Text("Sell").tag(false) }
                .labelsHidden().pickerStyle(.segmented).disabled(reducing)
            field(instrument.isForex ? "Units (\(instrument.symbol.prefix(3)))" : (instrument.isFuture ? "Contracts" : "Shares"), $size)
        }
        if let previous {
            Text("Open  \(previous.size) \(previous.title)  @  \(instrument.formatPrice(previous.average))")
        } else {
            HStack {
                field("Stop loss", $stop, hint: "Optional")
                field("Take profit", $target, hint: "Optional")
            }
        }
        if let price, instrument.isForex {
            Text(price.displayPrices).fontWeight(.medium)
            let spread = (price.execution(1) - price.execution(-1)) / instrument.pip
            LabeledContent(buy ? "Buy at ask" : "Sell at bid", value: String(format: "Spread  %.1f pip%@", spread, abs(spread - 1) < 0.05 ? "" : "s"))
            if previous == nil, signedSize != 0 {
                let entry = useLimit ? Double(limit) ?? 0 : price.execution(signedSize)
                if instrument.validTick(entry) {
                    estimates(entry: entry, size: signedSize, account: account, now: now)
                }
            }
        } else if let price {
            LabeledContent("Last trade", value: priceText(price.price))
            LabeledContent("Estimated fee", value: "\(priceText(fee)) \(account.currency)")
        } else { Text("Waiting for a fresh matching \(account.source.rawValue.lowercased()) quote.").foregroundStyle(.secondary) }
        if instrument.isFuture { Text("MES uses $5 per point. Iris does not model futures margin.").font(.callout) }
        if instrument.isForex {
            Text("Full value reserved · No leverage or share fees. Long exits use the bid, short exits use the ask. Limits and exits need fresh quotes while Iris runs.")
                .font(.callout).foregroundStyle(.secondary)
        } else if useLimit {
            Text("Buy at or below the limit, sell at or above. Fills need fresh trades while Iris runs. Drag the pending line to adjust it or click × to cancel.")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            Text("Simulates a market fill at the latest observed trade. Stops and targets use observed prices while Iris is running. Gaps can change the fill.")
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func ticket(_ account: PracticeAccount, now: Date) -> some View {
        let price = quote(account, at: now)
        let limitPrice = useLimit ? Double(limit) ?? -1 : nil
        if order == nil {
            orderFields(account, price: price, now: now)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) { orderFields(account, price: price, now: now) }
                    .padding(4)
            }
        }
        if let limitPrice, !limit.isEmpty {
            if !instrument.validTick(limitPrice) {
                Text(PracticeAccount.Failure.limit.rawValue).foregroundStyle(.orange)
            } else if let price, buy ? price.execution(1) <= limitPrice : price.execution(-1) >= limitPrice {
                Text("This limit can fill immediately.").foregroundStyle(.orange)
            }
        }
        let rate = practice.usdRate(instrument, account: account, now: Int(now.timeIntervalSince1970))
        if rate == nil { Text(PracticeAccount.Failure.conversion.rawValue).foregroundStyle(.orange) }
        buttons(useLimit ? (buy ? "Place buy limit" : "Place sell limit") : (buy ? "Simulate buy" : "Simulate sell"),
                enabled: price != nil && rate != nil && signedSize != 0 && (limitPrice.map(instrument.validTick) ?? true)) {
            guard order?.matches(model) != false else { issue = "Chart or account changed."; return }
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
            field(instrument.isForex ? "Units (\(instrument.symbol.prefix(3)))" : (instrument.isFuture ? "Contracts" : "Shares"), $size)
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
