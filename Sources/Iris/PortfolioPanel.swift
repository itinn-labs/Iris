import SwiftUI

struct PortfolioPanel: View {
    let model: StudioModel
    @Bindable var portfolio: PortfolioStore
    let maxHeight: CGFloat
    let accent: Color
    let connect: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var paper: PaperSession { model.paper }
    private var inPaper: Bool { portfolio.isPaper }
    @State private var practiceSheet: PracticeSheet?
    private var practice: IrisPaper { model.practice }
    private var mode: Binding<Int> {
        Binding(get: { practice.visible ? 2 : (paper.selected ? 1 : 0) }, set: { choice in
            practice.visible = choice == 2
            paper.selected = choice == 1
        })
    }
    @State private var height: CGFloat = 218
    @GestureState private var lift: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Divider()
                Capsule().fill(.secondary.opacity(0.55)).frame(width: 42, height: 3)
            }
            .frame(height: 8).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($lift) { event, value, _ in value = -event.translation.height }
                .onEnded { height = min(maxHeight, max(145, min(height, maxHeight) - $0.translation.height)) })
            .help("Drag to resize the portfolio")
            HStack(spacing: 8) {
                Picker("Connection", selection: mode) {
                    Text("Read only").tag(0)
                    Text(paper.armed ? "IBKR Paper •" : "IBKR Paper").tag(1)
                    Text(practice.runs.isEmpty ? "Iris Paper" : "Iris Paper •").tag(2)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                if practice.visible {
                    PracticeHeader(model: model, sheet: $practiceSheet)
                } else {
                    if inPaper, let name = portfolio.accounts.first {
                        Text(name).foregroundStyle(.secondary)
                    } else if !portfolio.accounts.isEmpty {
                        Picker("IBKR account", selection: Binding(get: { portfolio.slot }, set: portfolio.select)) {
                            ForEach(portfolio.accounts.indices, id: \.self) { i in
                                Text(portfolio.accounts[i]).tag(i + 1)
                            }
                        }.labelsHidden().fixedSize()
                    }
                    if portfolio.snapshot != nil {
                        Divider().frame(height: 16)
                        Picker("Portfolio", selection: $portfolio.tab) {
                            ForEach(PortfolioStore.Tab.allCases, id: \.self) { tab in Text(tab.rawValue).tag(tab) }
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                    Spacer(minLength: 0)
                    if portfolio.monitoring {
                        Menu {
                            Toggle("Position and P&L", isOn: $portfolio.showPositions)
                            Toggle("Working orders", isOn: $portfolio.showOrders)
                            Toggle("Trade markers", isOn: $portfolio.showTrades)
                            if !inPaper {
                                Divider()
                                Button("Stop monitoring and clear data") { portfolio.stop() }
                            }
                        } label: { Label("On chart", systemImage: "eye") }
                        .menuStyle(.borderlessButton).fixedSize()
                        Button { if inPaper { paper.lock() }; portfolio.reload() } label: { Image(systemName: "arrow.clockwise").iconTarget() }
                            .buttonStyle(.plain).help("Reload account data").accessibilityLabel("Reload account data")
                    }
                }
                Button { model.portfolio.toggle() } label: { Image(systemName: "chevron.down").iconTarget() }
                    .buttonStyle(.plain).help("Collapse and keep monitoring").accessibilityLabel("Collapse portfolio")
            }
            .padding(.horizontal, 16).frame(height: 32)
            Divider()
            if practice.visible {
                PracticePanel(model: model, sheet: $practiceSheet)
            } else if let data = portfolio.snapshot {
                if inPaper {
                    PaperBar(model: model) { paper.draft = PaperDraft(instrument: model.store.instrument) }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        switch portfolio.tab {
                        case .balances: balances(data)
                        case .positions: positions(data)
                        case .orders: orders(data)
                        case .trades: trades(data)
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 6)
                }
                Divider()
                TimelineView(.periodic(from: .now, by: 5)) { tick in
                    status(data, now: tick.date)
                }
            } else if inPaper {
                PaperConnection(model: model)
            } else {
                HStack {
                    if model.store.connection == .demo || model.store.connection == .offline {
                        VStack(spacing: 8) {
                            Label("IBKR portfolio · Read only", systemImage: "briefcase").font(.headline).foregroundStyle(.primary)
                            Text("Connect to view balances, positions and recent trades.")
                            HStack {
                                Button("Connect to IBKR…", action: connect)
                                Button("Use Iris Paper") { mode.wrappedValue = 2 }
                                    .help("Practice locally on this Mac without a broker login")
                            }
                        }
                    } else {
                        TimelineView(.periodic(from: .now, by: 2)) { tick in
                            if portfolio.error != nil || tick.date.timeIntervalSince(portfolio.since) > 15 {
                                Text(portfolio.error ?? "No account data received. Check IBKR access.").lineLimit(2)
                                Button("Reload") { portfolio.reload() }
                            } else {
                                ProgressView().controlSize(.small)
                                Text("Requesting IBKR account data…")
                            }
                        }
                    }
                }.foregroundStyle(.secondary).frame(maxHeight: .infinity)
            }
        }
        .controlSize(.small).font(.system(size: 12)).monospacedDigit().lineLimit(1)
        .disabled(paper.draft != nil)
        .frame(height: min(maxHeight, max(145, min(maxHeight, height) + lift)))
        .background(Color.secondary.opacity(0.035))
        .sheet(item: $practiceSheet) { item in
            PracticeEditor(model: model, action: item)
        }
    }

    private func status(_ data: PortfolioSnapshot, now: Date) -> some View {
        let age: Int = switch portfolio.tab {
        case .positions: data.positions.compactMap { $0.stream?.at }.max() ?? data.balancesAt
        case .balances: data.balancesAt
        case .trades: data.tradesAt
        case .orders: min(data.workingAt, data.completedAt)
        }
        let recent = portfolio.tab == .trades || portfolio.tab == .orders
        let date = Date(timeIntervalSince1970: Double(age))
        let stale = (!inPaper && model.store.connectionStale(at: now)) || (age > 0 && now.timeIntervalSince(date) > (recent ? 90 : 360))
        return HStack {
            if stale { Label("Stale", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if !data.warning.isEmpty { Text(data.warning).foregroundStyle(.orange) }
            if age > 0 {
                Text("IBKR · Updated \(date.formatted(date: .omitted, time: .standard)) local")
            } else {
                Text(now.timeIntervalSince(portfolio.since) > 15 ? "Incomplete IBKR response" : "Waiting for IBKR…")
            }
            Spacer()
            if portfolio.tab == .trades, let focus = portfolio.focus, model.current.overview == nil,
               focus.contract.instrument?.id == model.store.instrument.id,
               focus.index(in: model.store.chartBars.displayed, instrument: model.store.instrument, interval: model.store.interval) == nil {
                Text("Outside loaded candles, session or MES expiry").foregroundStyle(.orange)
            } else if recent {
                Text("Current session · Coverage depends on IBKR client access")
            } else {
                Text(portfolio.tab == .positions ? "• Streaming P&L · Marks can lag by 3 min" :
                     "Balances can lag by 3 min · Account currency")
            }
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 24)
    }

    private func amount(_ value: Double?) -> String { value.map(priceText) ?? "—" }
    private func quantity(_ value: Double?) -> String { value?.formatted(.number.precision(.fractionLength(0...6))) ?? "—" }
    private func pnl(_ value: Double?) -> Color {
        guard let value, value != 0 else { return .primary }
        let dark = scheme == .dark
        return Color(nsColor: Ink.color(value > 0 ? (dark ? 0x4fe0be : 0x00715f) : (dark ? 0xff8795 : 0xc42244)))
    }

    private func balances(_ data: PortfolioSnapshot) -> some View {
        let fields = [("Net liquidation", "NetLiquidation"), ("Total cash", "TotalCashValue"),
                      ("Daily P&L", "Daily"), ("Unrealized P&L", "Unrealized"), ("Realized P&L", "Realized"),
                      ("Available funds", "AvailableFunds"), ("Buying power", "BuyingPower"),
                      ("Initial margin", "InitMarginReq"), ("Maintenance margin", "MaintMarginReq"),
                      ("Excess liquidity", "ExcessLiquidity")]
        return VStack(alignment: .leading, spacing: 9) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 5), spacing: 12) {
                ForEach(fields.indices, id: \.self) { i in
                    let field = fields[i]
                    let value = data.values[field.1]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field.0).foregroundStyle(.secondary)
                        Text(amount(value)).font(.system(size: 15, weight: .semibold)).minimumScaleFactor(0.75)
                            .foregroundStyle(field.0.contains("P&L") ? pnl(value) : .primary)
                    }
                }
            }
            Divider()
            HStack {
                Text("Base · \(data.currency)").fontWeight(.medium)
                ForEach(data.cash.keys.sorted(), id: \.self) { currency in
                    Text("Cash · \(currency)  \(amount(data.cash[currency]))").foregroundStyle(.secondary)
                }
            }
        }.padding(.vertical, 3)
    }

    private func heading(_ labels: [String]) -> some View {
        HStack(spacing: 5) {
            ForEach(labels, id: \.self) { label in
                Text(label).frame(maxWidth: .infinity, alignment: label == labels.first ? .leading : .trailing)
            }
        }.foregroundStyle(.secondary).font(.caption.weight(.medium)).frame(height: 23)
    }

    private func row(_ listing: BrokerListing, _ cells: [String], fill: BrokerFill? = nil, tint: Color = .primary) -> some View {
        let instrument = listing.instrument
        let enabled = instrument != nil && model.current.overview == nil
        let selected = fill != nil && portfolio.focus == fill
        return Button {
            guard let instrument else { return }
            model.store.select(instrument, model.store.interval)
            portfolio.reveal(fill)
            model.current.selected.plot.revealAccountTrade(fill)
        } label: {
            HStack(spacing: 5) {
                Text(listing.title).fontWeight(.semibold).foregroundStyle(enabled ? accent : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(cells.indices, id: \.self) { i in
                    Text(cells[i]).foregroundStyle(i == cells.count - 1 ? tint : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .minimumScaleFactor(0.8).frame(height: 27)
            .background(accent.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
        .help("\(listing.title) · \(listing.kind) · \(listing.venue) · \(listing.currency) · " +
              (enabled ? "Open in selected chart" : "Chart unavailable here"))
    }

    @ViewBuilder private func positions(_ data: PortfolioSnapshot) -> some View {
        let actions = inPaper && paper.armed
        heading(["Position", "Quote CCY", "Size", "Avg price", "Mark", "Value", "Daily P&L", "Realized", "Unrealized"])
            .padding(.trailing, actions ? 140 : 0)
        let rows = data.positions
        ForEach(rows.indices, id: \.self) { i in
            let p = rows[i]
            HStack(spacing: 5) {
                row(p.contract, [p.contract.currency, quantity(p.quantity), amount(p.average), amount(p.price),
                                 amount(p.value), (p.stream == nil ? "" : "• ") + amount(p.stream?.daily),
                                 amount(p.displayedRealized), amount(p.displayedUnrealized)], tint: pnl(p.displayedUnrealized))
                if actions {
                    Button("TP / SL…") {
                        if let instrument = p.contract.instrument { paper.draft = PaperDraft(instrument: instrument, close: p, protect: true) }
                    }.frame(width: 70).disabled(p.contract.instrument == nil || abs(p.quantity) < 1)
                        .help("Add exits here or drag TP and SL on the matching chart. Show positions and orders to use chart controls. Every change requires confirmation.")
                    Button("Close…") {
                        if let instrument = p.contract.instrument { paper.draft = PaperDraft(instrument: instrument, close: p) }
                    }.frame(width: 60).disabled(p.contract.instrument == nil || abs(p.quantity) < 1)
                }
            }
        }
        if rows.isEmpty { empty("No open positions", at: data.balancesAt) }
    }

    @ViewBuilder private func orders(_ data: PortfolioSnapshot) -> some View {
        let actions = inPaper && paper.armed
        heading(["Contract", "Side", "Type", "Size", "Filled", "Limit", "Stop", "Duration", "Status"])
            .padding(.trailing, actions ? 36 : 0)
        ForEach([false, true], id: \.self) { done in
            let rows = (done ? data.completed : data.working) ?? []
            Text(done ? "Completed" : "Working").font(.caption.bold()).foregroundStyle(.secondary).padding(.vertical, 4)
            ForEach(rows.indices, id: \.self) { i in
                let o = rows[i]
                HStack(spacing: 5) {
                    row(o.contract, [o.side, o.type, quantity(o.quantity), quantity(o.filled), amount(o.limit), amount(o.stop), o.tif, o.status])
                    if actions {
                        Menu {
                            if let instrument = o.contract.instrument {
                                if o.type != "MKT", o.editable == true {
                                    Button("Edit price…") { paper.draft = PaperDraft(instrument: instrument, order: o) }
                                }
                                Button("Cancel order…") { paper.draft = PaperDraft(instrument: instrument, order: o, cancel: true) }
                            }
                        } label: { Image(systemName: "ellipsis.circle").iconTarget() }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 31)
                        .accessibilityLabel("Paper order actions").help("Review actions for this paper order")
                        .disabled(done || o.paperID == nil || o.contract.instrument == nil || !["Submitted","PreSubmitted"].contains(o.status))
                    }
                }
            }
            if rows.isEmpty { empty(done ? "No completed orders reported" : "No working orders", at: done ? data.completedAt : data.workingAt) }
        }
    }

    @ViewBuilder private func trades(_ data: PortfolioSnapshot) -> some View {
        heading(["Contract", "Date", "Time", "Side", "Size", "Price", "Currency", "Venue", "Fees"])
        let rows = data.fills
        LazyVStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { i in
                let f = rows[i]
                let zone = model.settings.timeZone(for: f.contract.instrument ?? model.store.instrument)
                let date = Date(timeIntervalSince1970: Double(f.time))
                let stamp = Date.FormatStyle(date: .omitted, time: .standard, timeZone: zone)
                let day = Date.FormatStyle(timeZone: zone).month(.abbreviated).day()
                row(f.contract, [f.time > 0 ? date.formatted(day) : "—", f.time > 0 ? date.formatted(stamp) : f.reported,
                                 f.action, quantity(f.quantity), amount(f.price), f.contract.currency, f.exchange,
                                 f.fee.map { priceText($0) + " " + f.feeCurrency } ?? "—"], fill: f)
                    .help("\(f.reported) · \(f.action) \(quantity(f.quantity)) at \(amount(f.price)) · \(zone.identifier)")
            }
        }
        if rows.isEmpty { empty("No executions reported in the IBKR session", at: data.tradesAt) }
    }

    private func empty(_ message: String, at stamp: Int) -> some View {
        Text(stamp == 0 ? "Awaiting IBKR response…" : message).foregroundStyle(.secondary).padding(.vertical, 8)
    }
}
