import SwiftUI

struct WorkspaceSetup: View {
    let model: StudioModel
    let creating: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind = 0
    @State private var listID: UUID?
    private var overview: Bool { kind == 1 }
    private var scanner: Bool { kind == 2 }
    private var linked: Watchlist? { model.watchlists.lists.first { $0.id == listID } }
    private var selected: [Instrument] {
        if scanner, let linked { return linked.symbols.compactMap { Instrument.find($0, names: model.settings.symbolNames) } }
        return picks
    }
    @State private var picks: [Instrument] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(creating ? "New workspace" : "Add tickers to \(model.current.name)").font(.headline)
            if creating {
                Picker("Workspace type", selection: $kind) {
                    Text("Analysis").tag(0)
                    Text("Overview").tag(1)
                    Text("Scanner").tag(2)
                }.labelsHidden().pickerStyle(.segmented)
                TextField("Workspace name", text: $name).textFieldStyle(.roundedBorder)
                if !name.isEmpty && !model.canName(name, renaming: false) {
                    Text("Choose a unique workspace name.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if scanner {
                Picker("Source", selection: $listID) {
                    Text("Choose tickers").tag(UUID?.none)
                    ForEach(model.watchlists.lists) { list in Text(list.name).tag(Optional(list.id)) }
                }
                Text("Follow a watchlist or pick individual listings. MarketData.app snapshots can use credits. Delayed prices never trigger matches.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if overview || !creating || (scanner && linked == nil) {
                if creating && overview {
                    Text("Choose tickers to share a timeframe, session and indicators.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                let lists = model.watchlists.lists.filter { !$0.symbols.isEmpty }
                if !lists.isEmpty {
                    Menu("Add from watchlist") {
                        ForEach(lists) { list in
                            let excluded = Set(picks.map(\.id) + (creating ? [] : model.current.panes.map { $0.store.instrument.id }))
                            let items = list.symbols.filter { !excluded.contains($0) }
                            Button("\(list.name) · \(items.count)") {
                                picks += items.compactMap { Instrument.find($0, names: model.settings.symbolNames) }
                                if creating && name.isEmpty { name = list.name }
                            }.disabled(items.isEmpty)
                        }
                    }
                }
                SymbolPicker(store: model.store, settings: model.settings, picks: $picks,
                             excluded: creating ? [] : Set(model.current.panes.map { $0.store.instrument.id })) { dismiss() }
            }
            HStack {
                if overview || scanner || !creating {
                    Text(selected.isEmpty ? "Select at least one ticker" : "\(selected.count) selected").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(creating ? "Create" : "Add tickers") {
                    if !creating { model.addTickers(picks) }
                    else if scanner { model.createScanner(name, items: selected, list: linked?.id) }
                    else if overview { model.createOverview(name, instruments: picks) }
                    else { model.nameWorkspace(name, renaming: false) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled((creating && !model.canName(name, renaming: false)) || ((overview || scanner || !creating) && selected.isEmpty))
            }
        }
        .buttonStyle(.automatic).padding(20).frame(width: 420)
    }
}

struct OverviewLayout {
    let columns: Int
    let height: CGFloat
    let width: CGFloat

    init(count: Int, size: CGSize) {
        let capacity = max(1, Int(size.width / 225))
        columns = min(capacity, max(1, Int(ceil(sqrt(Double(count))))))
        let rows = max(1, (count + columns - 1) / columns)
        width = (size.width + 1) / CGFloat(columns)
        height = max(136, floor((size.height - CGFloat(rows - 1)) / CGFloat(rows)))
    }

    func destination(_ point: CGPoint, count: Int) -> Int? {
        guard point.x >= 0, point.x < width * CGFloat(columns), point.y >= 0 else { return nil }
        let index = Int(point.y / (height + 1)) * columns + Int(point.x / width)
        return index < count ? index : nil
    }
}

struct OverviewGrid: View {
    let model: StudioModel
    let workspace: Workspace
    let options: OverviewOptions
    @Binding var search: Bool
    @Binding var settings: Bool
    @GestureState private var drag: (source: ChartPane.ID, target: Int?)?

    var body: some View {
        let tiles = workspace.maximized ? [workspace.selected] : workspace.panes
        GeometryReader { area in
            let layout = OverviewLayout(count: tiles.count, size: area.size)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 1), count: layout.columns)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 1) {
                        ForEach(Array(tiles.enumerated()), id: \.element.id) { index, pane in
                            let reorder = DragGesture(minimumDistance: 6, coordinateSpace: .named("overviewGrid"))
                                .updating($drag) { value, state, _ in
                                    guard tiles.count > 1 else { return }
                                    state = (pane.id, layout.destination(value.location, count: tiles.count))
                                }
                                .onEnded { value in
                                    if tiles.count > 1, let to = layout.destination(value.location, count: tiles.count) {
                                        model.moveTile(pane, to: to)
                                    }
                                }
                            OverviewTile(model: model, pane: pane, options: options, search: $search, settings: $settings,
                                         reorder: reorder)
                                .frame(height: layout.height)
                                .opacity(drag?.source == pane.id ? 0.55 : 1)
                                .overlay {
                                    if drag?.target == index {
                                        Rectangle().strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
                                    }
                                }
                        }
                    }
                    .coordinateSpace(name: "overviewGrid")
                }
                .onChange(of: workspace.selected.id) {
                    reader.scrollTo(workspace.selected.id)
                }
            }
            .background(Color.secondary.opacity(0.16))
        }
    }
}

private struct OverviewTile<Reorder: Gesture>: View {
    let model: StudioModel
    let pane: ChartPane
    let options: OverviewOptions
    @Binding var search: Bool
    @Binding var settings: Bool
    let reorder: Reorder
    @Environment(\.colorScheme) private var scheme

    private var store: MarketStore { pane.store }
    private var workspace: Workspace { model.current }
    private var symbol: Instrument { store.instrument }
    private var dark: Bool { scheme == .dark }

    private func select() {
        if let index = workspace.panes.firstIndex(where: { $0 === pane }) { model.focus(index) }
    }

    private func openChart() {
        select()
        model.addWindow()
    }

    @ViewBuilder private var actions: some View {
        Button("Open in Chart Window", systemImage: "macwindow.badge.plus", action: openChart)
        Button(workspace.maximized ? "Show All Charts" : "Enlarge Chart") {
            select()
            workspace.maximized.toggle()
        }
        Button(options.sync == true ? "Reset All Charts" : "Reset Chart") { pane.plot.reset() }
        Divider()
        Button("Add Alert…", systemImage: "bell") { model.alerts.present(symbol, nil, true, from: store) }
        Button("Replace Ticker…") { select(); search = true }
        Button("Remove \(symbol.symbol)", systemImage: "minus.circle", role: .destructive) {
            model.removeTile(pane)
        }.disabled(workspace.panes.count == 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button { select(); search = true } label: {
                    HStack(spacing: 4) {
                        Text(symbol.displaySymbol).fontWeight(.bold)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(symbol.name) · \(store.listing) · Replace ticker")
                .accessibilityLabel("Replace \(symbol.symbol)")
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        if model.settings.countdown.inHeader { CandleCountdown(store: store) }
                        quote
                    }.fixedSize()
                    HStack(spacing: 5) {
                        if model.settings.countdown.inHeader { CandleCountdown(store: store) }
                        quote.font(.system(size: 11))
                    }.fixedSize()
                    quote
                }
                status
                Menu { actions } label: { Image(systemName: "ellipsis").iconTarget(20, 26) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Actions for \(symbol.symbol)")
                    .iconHelp("Open, resize, reset, replace or remove \(symbol.symbol)")
            }
            .lineLimit(1).font(.system(size: 12.5)).monospacedDigit()
            .padding(.horizontal, 8).frame(height: 32)
            .contentShape(Rectangle()).onTapGesture { select() }
            .highPriorityGesture(reorder)
            ZStack {
                Chart(plot: pane.plot, sessions: store.chartBars, price: store.chartPrice, instrument: symbol,
                      interval: store.interval, compact: true, timeZone: model.settings.timeZone(for: symbol),
                      indicators: store.presets.current, simulation: nil, inspected: .constant(nil),
                      requestOlder: { [weak store] in store?.loadOlder(minimumBars: $0) },
                      activate: { [weak model, weak pane] in
                          model?.settings.usage.record(.studio)
                          if let pane, let index = model?.current.panes.firstIndex(where: { $0 === pane }) { model?.focus(index) }
                      }, overview: options, timeline: options.sync == true ? workspace.timeline : nil,
                      candleEnd: { [weak store] in store?.candleCloseTime(at: $0) ?? $0 },
                      alerts: model.alertLayer(for: store),
                      limitOrder: model.limitAction(for: pane),
                      drawings: options.showDrawings == true ? model.drawingLayer(symbol, editable: false) : nil,
                      account: model.accountOverlay(for: symbol, limitsOnly: true), practice: model.practice)
                    .priceCountdown(store: store, enabled: model.settings.countdown.onAxis)
                if store.chartBars.displayed.isEmpty {
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        let missingToken = store.provider == .marketData && !model.providers.hasKey
                        Text(missingToken ? "Token required · See Market Data" :
                                store.series.candles.isEmpty ? store.status(at: context.date) : "No regular-hours bars")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { tap in
                switch tap {
                case .first(let event):
                    if pane.plot.containsPlot(event.location) { openChart() }
                case .second(let event):
                    if pane.plot.containsPlot(event.location) { select(); workspace.maximized.toggle() }
                }
            })
            .padding(.leading, 7).padding(.trailing, 3).padding(.bottom, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(symbol.symbol) \(store.interval.rawValue) chart")
            .accessibilityValue(store.price.map(symbol.formatPrice) ?? store.status(at: .now))
            .accessibilityHint("Toggle between one chart and the full Overview")
            .accessibilityAction { select(); workspace.maximized.toggle() }
        }
        .background(Color(nsColor: Ink.surface(dark)))
        .overlay {
            if workspace.selected === pane {
                Rectangle().strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .contextMenu { actions }
    }

    private var quote: some View {
        let prefix = symbol.isForex || symbol.currency == "USD" ? "" : symbol.currency == "EUR" ? "€" : "\(symbol.currency) "
        return HStack(spacing: 6) {
            Text(store.price.map { prefix + symbol.formatPrice($0) } ?? "—").fontWeight(.medium)
            if let price = store.price, let base = store.previousClose, base > 0 {
                let delta = (price / base - 1) * 100
                Text((delta > 0 ? "+" : delta < 0 ? "−" : "") + priceText(abs(delta)) + "%")
                    .foregroundStyle(Ink.movement(delta, dark: dark))
                    .fontWeight(.semibold)
            }
        }
        .minimumScaleFactor(0.8)
        .help("\(store.listing) · Change from previous close")
    }

    private var status: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let value = store.status(at: context.date)
            let note = store.freshnessNote(at: context.date, timeZone: model.settings.timeZone(for: symbol))
            let warning = value != "Live" && store.source != .demo
            Button { select(); settings = true } label: {
                ZStack {
                    if let midpoint = store.midpoint {
                        Text("MID").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(midpoint.status(at: context.date) == "Live mid" && store.candleRefreshError == nil ? Color.green : .orange)
                    } else if value == "Market closed" || value == "Quiet" || value == "Quiet · No new bars" {
                        Image(systemName: "clock").foregroundStyle(.secondary)
                    } else if symbol.isForex && store.source == .connected {
                        Text("MID").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(warning ? Color.orange : Color.green)
                    } else if warning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(store.source == .offline ? Color.red : Color.orange)
                    } else {
                        Circle().fill(store.source == .demo ? Color.secondary : Color.green).frame(width: 6, height: 6)
                    }
                }
                .iconTarget(store.midpoint == nil && !symbol.isForex ? 16 : 24, 26)
            }
            .buttonStyle(.plain).help("\(symbol.symbol) · \(value) · \(store.history(at: context.date))" + (note.map { "\n\($0)" } ?? ""))
            .accessibilityLabel("\(symbol.symbol) · \(value)" + (note.map { ". \($0)" } ?? ""))
        }
    }
}
