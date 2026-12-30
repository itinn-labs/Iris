import SwiftUI

struct PracticeHeader: View {
    let model: StudioModel
    @Binding var sheet: PracticeSheet?
    private var practice: IrisPaper { model.practice }

    var body: some View {
        if let account = practice.selected {
            Picker("Virtual account", selection: Binding(get: { account.id }, set: practice.select)) {
                ForEach(practice.accounts) { row in
                    Text(row.name + (practice.runs[row.id] == nil ? "" : " •")).tag(row.id)
                }
            }.labelsHidden().frame(minWidth: 90, maxWidth: 175)
            Button { sheet = .create } label: { Image(systemName: "plus.circle").iconTarget() }
                .buttonStyle(.plain).accessibilityLabel("New virtual account").help("New virtual account")
            Spacer(minLength: 0)
            Button { practice.showChart.toggle() } label: { Image(systemName: practice.showChart ? "eye" : "eye.slash").iconTarget() }
                .buttonStyle(.plain).help("Show Iris Paper trades and positions on matching charts")
                .accessibilityLabel("Show Iris Paper on chart")
            let compatible = (model.store.instrument.isForex || account.currency == model.store.instrument.currency) &&
                (account.source == .demo ? model.store.source == .demo : model.store.source == .connected)
            if let run = practice.runs[account.id] {
                Button("Stop test") { practice.stop(account.id) }
                    .help("Stop \(run.plan.title). Positions and price exits remain in this account.")
            } else {
                Button("Forward test…") { sheet = .test }
                    .disabled(!compatible || model.store.instrument.isForex || model.store.instrument.market != nil || account.positions[model.store.instrument.id] != nil
                              || account.limits?[model.store.instrument.id] != nil)
                    .help("Start with a flat MES or US equity position")
            }
            Button("Trade · \(model.store.instrument.displaySymbol)") {
                model.practiceOrder = PracticeOrder(pane: model.current.selected, instrument: model.store.instrument,
                                                    account: account, action: .trade)
            }
                .buttonStyle(.borderedProminent)
                .disabled(!compatible || practice.runs[account.id]?.plan.symbol == model.store.instrument.id)
        } else { Spacer() }
    }
}

struct PracticePanel: View {
    enum Tab: String, CaseIterable {
        case positions = "Positions", history = "History", performance = "Performance", tests = "Tests"
    }
    let model: StudioModel
    @Binding var sheet: PracticeSheet?
    @State var tab = Tab.positions
    @State private var testID: UUID?
    @Environment(\.colorScheme) private var scheme
    private var practice: IrisPaper { model.practice }
    private func amount(_ value: Double?) -> String { value.map(priceText) ?? "—" }
    private func tint(_ value: Double) -> Color {
        if value == 0 { return .primary }
        let dark = scheme == .dark
        return Color(nsColor: Ink.color(value > 0 ? (dark ? 0x4fe0be : 0x00715f) : (dark ? 0xff8795 : 0xc42244)))
    }

    var body: some View {
        if let error = practice.failure {
            Text(error).lineLimit(3).foregroundStyle(.red).padding().frame(maxHeight: .infinity)
        } else if let account = practice.selected {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Picker("Iris Paper view", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    if (tab == .history || tab == .performance) && !account.tests.isEmpty {
                        Picker("Test", selection: $testID) {
                            Text("All trades").tag(UUID?.none)
                            ForEach(account.tests.reversed()) { test in
                                Text(test.title + " · " + date(test.started)).tag(Optional(test.id))
                            }
                        }.labelsHidden().frame(maxWidth: 195)
                    }
                    Spacer(minLength: 0)
                    Text(account.source.rawValue).foregroundStyle(.secondary)
                    Text("\(priceText(account.balance)) \(account.currency)").fontWeight(.semibold)
                        .help("Balance after fees, before open P&L")
                }.padding(.horizontal, 16).frame(height: 32).background(Color.accentColor.opacity(0.055))
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        switch tab {
                        case .positions:
                            TimelineView(.periodic(from: .now, by: 2)) { _ in
                                positions(account, now: Int(Date.now.timeIntervalSince1970))
                            }
                        case .history: history(account)
                        case .performance: performance(account)
                        case .tests: tests(account)
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    HStack {
                        if let run = practice.runs[account.id] {
                            Label(run.plan.title, systemImage: "play.circle.fill").foregroundStyle(.tint)
                            Text(model.practiceStatus(account, at: .now))
                        } else if model.store.instrument.isForex {
                            if model.store.practiceQuote(at: .now)?.source != account.source {
                                Text("Waiting for fresh bid and ask · \(account.source.rawValue)")
                            } else if practice.usdRate(model.store.instrument, account: account, now: Int(Date.now.timeIntervalSince1970)) == nil {
                                Text(PracticeAccount.Failure.conversion.rawValue)
                            } else {
                                Text(account.source == .demo ? "Selected chart only · Simulated 1 pip spread" : "Buy at ask · Sell at bid · Local fills only")
                            }
                        } else if model.store.source == .historical {
                            Text("History only. Choose Demo for offline practice or IBKR for live prices.")
                        } else if account.currency != model.store.instrument.currency {
                            Text("Choose a chart priced in \(account.currency).")
                        } else if account.source == .demo {
                            Text("Demo fills follow only the selected demo chart.")
                        } else {
                            Text(model.store.source == .connected ? "Local fills at the last trade · No broker orders" :
                                    "Connect live data to update positions and simulate fills.")
                        }
                        Spacer(minLength: 0)
                        Text(practice.runs.isEmpty ? "Forward tests off" : "\(practice.runs.count) active · Iris Paper")
                    }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 24)
                }
            }
            .onChange(of: account.id) { testID = nil }
        } else {
            VStack(spacing: 8) {
                Label("Practice on this Mac", systemImage: "chart.line.uptrend.xyaxis").font(.headline)
                Text("Create a virtual account for manual trades or strategy tests. Fills are simulated on this Mac.")
                    .foregroundStyle(.secondary)
                Button("New virtual account…") { sheet = .create }.buttonStyle(.borderedProminent)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func metric(_ label: String, _ value: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).foregroundStyle(.secondary).font(.caption)
            Text(value).font(.system(size: 14, weight: .semibold)).foregroundStyle(color).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func date(_ stamp: Int) -> String {
        Date(timeIntervalSince1970: Double(stamp)).formatted(date: .numeric, time: .standard)
    }

    @ViewBuilder private func positions(_ account: PracticeAccount, now: Int) -> some View {
        let open = account.positions.values.sorted { $0.symbol < $1.symbol }
        let marks = account.positions.compactMapValues { practice.price($0, source: account.source, now: now) }
        let results = account.positions.compactMapValues { p in
            marks[p.symbol].flatMap { practice.profit(p, at: $0.execution(-p.size), account: account, now: now) }
        }
        let pnl = results.count == open.count ? results.values.reduce(0, +) : nil
        HStack {
            metric("Starting balance", priceText(account.startingBalance))
            metric("Available", priceText(account.available))
            metric("Closed net", priceText(PracticeStats(account.fills).net))
            metric("Open P&L", amount(pnl), color: tint(pnl ?? 0))
            metric("Equity", amount(pnl.map { account.balance + $0 }))
        }
        Divider()
        ForEach((account.limits ?? [:]).values.sorted { $0.symbol < $1.symbol }) { order in
            let expired = order.expiry.map { $0 != MESRoll(at: now).expiry } ?? false
            let item = Instrument.find(order.symbol)
            let format = item?.formatPrice ?? priceText
            let legacy = item?.isForex == true && order.forex != true
            let error = order.rejection ?? (expired ? "Contract rolled" : (legacy ? "Legacy demo stock" : nil))
            HStack(spacing: 10) {
                Text(order.expiry.map(MESRoll.symbol) ?? order.symbol).bold()
                Text("\(order.size > 0 ? "Buy" : "Sell") \(abs(order.size)) limit  \(format(order.price))")
                if let error { Text(error).foregroundStyle(.orange).help(error) }
                else {
                    if let stop = order.stop { Text("SL  " + format(stop)) }
                    if let target = order.target { Text("TP  " + format(target)) }
                    if let status = practice.recoveryStatus[order.id] {
                        Text(status.rawValue).foregroundStyle(.secondary)
                            .help("Iris checks for a missed limit fill and any later TP or SL. Live monitoring resumes even if history is incomplete.")
                    } else if let item, practice.usdRate(item, account: account, now: now) == nil {
                        Text("Waiting for FX rate").foregroundStyle(.orange)
                    } else { Text("Pending").foregroundStyle(.secondary) }
                }
                Spacer()
                Button(error == nil ? "Cancel limit" : "Clear") { practice.cancel(order, account: account.id) }
            }.frame(height: 24)
        }
        if open.isEmpty { Text("No open positions").foregroundStyle(.secondary).padding(.vertical, 4) }
        ForEach(open) { p in
            let rolled = p.expiry.map { $0 < MESRoll(at: now).expiry } ?? false
            let mark = marks[p.symbol]?.execution(-p.size)
            let result = results[p.symbol]
            let item = Instrument.find(p.symbol)
            let format = item?.formatPrice ?? priceText
            let legacy = item?.isForex == true && p.forexReserve == nil
            HStack(spacing: 12) {
                Button(p.forexReserve != nil ? item?.displaySymbol ?? p.title : p.title) {
                    if let instrument = Instrument.find(p.symbol) { model.store.select(instrument, model.store.interval) }
                }.buttonStyle(.link).disabled(model.current.overview != nil)
                Text("\(p.size) @ \(format(p.average))")
                let label = p.forexReserve == nil ? "Mark" : (p.size > 0 ? "Bid" : "Ask")
                Text(label + "  " + (mark.map(format) ?? "—")).foregroundStyle(.secondary)
                if let stop = p.stop { Text("SL  " + format(stop)) }
                if let target = p.target { Text("TP  " + format(target)) }
                Spacer(minLength: 0)
                if let mark, let pips = p.pips(at: mark) { Text(pips).foregroundStyle(tint(result ?? 0)) }
                Text(amount(result) + (p.forexReserve == nil ? "" : " " + account.currency))
                    .foregroundStyle(tint(result ?? 0)).fontWeight(.semibold)
                if legacy { Text("Legacy demo stock").foregroundStyle(.secondary) }
                if !rolled && !legacy {
                    Button("TP / SL…") { sheet = .exits(p) }
                        .disabled(practice.runs[account.id]?.plan.symbol == p.symbol)
                        .help("Set or move exits by dragging TP and SL on the chart. Open here to enter prices or remove exits. Stop a running test first.")
                }
                Button(rolled ? "Settle…" : "Close…") {
                    if !rolled, p.symbol == model.store.instrument.id {
                        model.practiceOrder = PracticeOrder(pane: model.current.selected, instrument: model.store.instrument,
                                                            account: account, action: .reduce(p))
                    } else { sheet = .reduce(p) }
                }
                    .disabled(legacy || practice.runs[account.id]?.plan.symbol == p.symbol)
                    .help("Stop the test before closing a managed position manually")
            }.frame(height: 24)
            if let status = practice.recoveryStatus[p.id] {
                Label(status.rawValue, systemImage: status == .checking ? "clock.arrow.circlepath" : "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .help("Iris checks for missed TP and SL exits after reconnecting. Incomplete history leaves live monitoring active.")
            }
        }
    }

    private func filtered(_ account: PracticeAccount) -> [PracticeFill] {
        guard let testID else { return account.fills }
        return account.fills.filter { $0.test == testID }
    }

    @ViewBuilder private func history(_ account: PracticeAccount) -> some View {
        let fills = filtered(account)
        if fills.isEmpty { Text("No simulated fills yet").foregroundStyle(.secondary) }
        else {
            LazyVStack(spacing: 3) {
                HStack {
                    Text("Local time").frame(width: 158, alignment: .leading)
                    Text("Symbol").frame(width: 78, alignment: .leading)
                    Text("Side / size").frame(width: 92, alignment: .leading)
                    Text("Price").frame(width: 80, alignment: .trailing)
                    Text("Fee").frame(width: 58, alignment: .trailing)
                    Text("Realized net · \(account.currency)").frame(width: 162, alignment: .trailing)
                    Text("Source · Reason").frame(maxWidth: .infinity, alignment: .leading)
                }.font(.caption).foregroundStyle(.secondary)
                ForEach(fills.reversed()) { fill in
                    let test = account.tests.first { $0.id == fill.test }
                    HStack {
                        Text(date(fill.time)).frame(width: 158, alignment: .leading)
                        Text(fill.title).fontWeight(.medium).frame(width: 78, alignment: .leading)
                        Text("\(fill.size > 0 ? "Buy" : "Sell")  \(abs(fill.size))").frame(width: 92, alignment: .leading)
                        Text(Instrument.find(fill.symbol)?.formatPrice(fill.price) ?? priceText(fill.price)).frame(width: 80, alignment: .trailing)
                        Text(priceText(fill.fee)).frame(width: 58, alignment: .trailing)
                        let move = fill.closed?.pips(at: fill.price).map { $0 + "  ·  " } ?? ""
                        Text(move + amount(fill.net)).foregroundStyle(tint(fill.net ?? 0)).frame(width: 162, alignment: .trailing)
                        Text(fill.reason + (test.map { " · " + $0.name } ?? "")).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: 22).help(test?.title ?? fill.reason)
                }
            }
        }
    }

    @ViewBuilder private func performance(_ account: PracticeAccount) -> some View {
        let stats = PracticeStats(filtered(account))
        let factor = stats.loss > 0 ? priceText(stats.gain / stats.loss) : stats.gain > 0 ? "∞" : "—"
        HStack {
            metric("Net after costs", priceText(stats.net), color: tint(stats.net))
            metric("Return", priceText(100 * stats.net / account.startingBalance) + "%")
            metric("Exits", "\(stats.exits)")
            metric("Win rate", stats.exits > 0 ? priceText(100 * Double(stats.wins) / Double(stats.exits)) + "%" : "—")
            metric("Profit factor", factor)
            metric("Max drawdown", priceText(stats.drawdown))
            metric("Fees paid", priceText(stats.fees))
        }
        if stats.exits > 0 {
            Canvas { context, size in
                let low = stats.curve.min() ?? 0, high = stats.curve.max() ?? 0
                func y(_ v: Double) -> CGFloat { 3 + (high - v) / max(high - low, 0.0001) * (size.height - 6) }
                var path = Path()
                path.move(to: CGPoint(x: 0, y: y(0)))
                path.addLine(to: CGPoint(x: size.width, y: y(0)))
                context.stroke(path, with: .color(.secondary.opacity(0.45)), style: StrokeStyle(dash: [4, 3]))
                path = Path()
                path.move(to: CGPoint(x: 0, y: y(0)))
                for (i, value) in stats.curve.enumerated() {
                    path.addLine(to: CGPoint(x: size.width * Double(i) / Double(stats.exits), y: y(value)))
                }
                context.stroke(path, with: .color(.accentColor), lineWidth: 1.8)
            }.frame(height: 44)
        }
        Text("Cumulative realized P&L · Partial exits count separately · Return uses starting balance · Fees include open trades")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func tests(_ account: PracticeAccount) -> some View {
        if account.tests.isEmpty { Text("Start a forward test to track new trades for a preset.").foregroundStyle(.secondary) }
        ForEach(account.tests.reversed()) { test in
            let active = practice.runs[account.id]?.plan.id == test.id
            let stats = PracticeStats(account.fills.filter { $0.test == test.id })
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(test.title).fontWeight(.semibold)
                    Text("\(date(test.started)) · \(test.hours.short) · Size \(test.quantity) · \(active ? "Active" : "Stopped")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(stats.exits) exits")
                Text(priceText(stats.net)).foregroundStyle(tint(stats.net)).frame(width: 80, alignment: .trailing)
                Button("History") { testID = test.id; tab = .history }
                Button("Performance") { testID = test.id; tab = .performance }
            }.padding(.vertical, 3)
            Divider()
        }
    }
}
