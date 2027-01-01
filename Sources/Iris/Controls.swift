import SwiftUI

// Keep the tooltip above the chart hosts, outside the toolbar's clipping bounds.
private struct IconHint: PreferenceKey {
    struct Tip {
        let text: String
        let bounds: Anchor<CGRect>
    }
    static var defaultValue: Tip? { nil }
    static func reduce(value: inout Tip?, nextValue: () -> Tip?) { value = nextValue() ?? value }
}

private struct IconHelp: ViewModifier {
    let text: String
    @State private var hovering = false
    @State private var visible = false

    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .accessibilityHint(text)
            .onHover { hovering = $0 }
            .onDisappear { hovering = false; visible = false }
            .task(id: hovering) {
                guard hovering else { visible = false; return }
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                visible = true
            }
            .anchorPreference(key: IconHint.self, value: .bounds) { visible ? .init(text: text, bounds: $0) : nil }
    }
}

extension View {
    // A tall popover must still fit below the menu bar and Studio toolbar on a laptop.
    func fittingPanel(width: CGFloat) -> some View {
        ScrollView { self }
            .onHover { if $0 { CandlePlot.releasePointer() } }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: width)
            .frame(maxHeight: max(360, (NSScreen.main?.visibleFrame.height ?? 900) - 108))
            .fixedSize(horizontal: false, vertical: true)
    }

    func iconTarget(_ width: CGFloat = 24, _ height: CGFloat = 24) -> some View {
        frame(width: width, height: height).contentShape(Rectangle())
    }

    func iconHelp(_ text: String) -> some View { modifier(IconHelp(text: text)) }

    func showIconHints() -> some View {
        overlayPreferenceValue(IconHint.self) { tip in
            if let tip {
                GeometryReader { area in
                    let rect = area[tip.bounds]
                    Text(tip.text)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(.secondary.opacity(0.25)))
                        .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                        .frame(width: 248)
                        .position(x: min(area.size.width - 130, max(130, rect.midX)),
                                  y: rect.maxY + 60 < area.size.height ? rect.maxY + 29 : rect.minY - 29)
                }
                .allowsHitTesting(false)
            }
        }
    }
}

struct SymbolPicker: View {
    let store: MarketStore
    let settings: AppSettings
    var picks: Binding<[Instrument]>?
    var excluded = Set<String>()
    let dismiss: () -> Void
    @State private var query = ""
    @State private var highlighted: String?
    @State private var completed = ""
    @State private var response: [SymbolMatch]?
    @State private var submitWhenReady = false
    @FocusState private var focused: Bool
    private var lookup: String {
        let text = Instrument.searchTerms(query).text
        if Instrument.find(text)?.isForex == true { return "" }
        return store.source == .connected && (1...80).contains(text.count) && text.contains(where: \.isLetter) ? text : ""
    }
    private var searching: Bool { !lookup.isEmpty && completed != lookup }
    private var remote: [SymbolMatch] { !lookup.isEmpty && completed == lookup ? response ?? [] : [] }
    private var matches: [Instrument] {
        Instrument.matches(query, favorites: settings.favorites, names: settings.symbolNames,
                           remote: remote, allowDirect: !searching)
    }

    var body: some View {
        let rows = matches
        let index = rows.firstIndex { $0.id == highlighted } ?? 0
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search company, ticker or FX pair", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onChange(of: query) { highlighted = nil; submitWhenReady = false }
                    .onSubmit(submit)
                    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                        guard !rows.isEmpty else { return .ignored }
                        submitWhenReady = false
                        let next = press.key == .downArrow ? index + 1 : index - 1
                        highlighted = rows[min(max(0, next), rows.count - 1)].id
                        return .handled
                    }
                if searching { ProgressView().controlSize(.small).accessibilityLabel("Searching IBKR") }
                if !query.isEmpty {
                    Button { query = ""; focused = true } label: { Image(systemName: "xmark.circle.fill").iconTarget() }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                }
            }
            .padding(9)
            Divider()
            if searching && rows.isEmpty {
                Text("Searching IBKR…").foregroundStyle(.secondary)
            } else if !lookup.isEmpty && !searching && response == nil {
                Text("IBKR search unavailable · Local results only").font(.callout).foregroundStyle(.secondary)
            } else if rows.isEmpty {
                Text("No matching listing. Try a ticker or a shorter company name.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let picks {
                let favorites = settings.favorites.compactMap { Instrument.find($0, names: settings.symbolNames) }
                    .filter { !excluded.contains($0.id) }
                HStack {
                    Label("Favorites", systemImage: "star.fill").foregroundStyle(.secondary)
                    Spacer()
                    if !favorites.isEmpty {
                        let selected = Set(picks.wrappedValue.map(\.id))
                        let all = favorites.allSatisfy { selected.contains($0.id) }
                        Button(all ? "Deselect favorites" : "Select all favorites") {
                            if all { picks.wrappedValue.removeAll { settings.favorites.contains($0.id) } }
                            else { picks.wrappedValue += favorites.filter { !selected.contains($0.id) } }
                        }.buttonStyle(.borderless)
                    } else {
                        Text(settings.favorites.isEmpty ? "Star a ticker to save it" : "All added").foregroundStyle(.secondary)
                    }
                }.font(.callout).padding(.horizontal, 6)
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, selection in
                            row(selection, selected: index == i).id(i)
                        }
                    }
                }
                .frame(height: min(picks == nil ? 7 : 6, CGFloat(rows.count)) * 36)
                .onChange(of: index) { reader.scrollTo(index) }
                .onChange(of: query) { reader.scrollTo(0) }
            }
        }
        .frame(width: 364)
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
        .shadow(color: .black.opacity(picks == nil ? 0.15 : 0), radius: 15, y: 5)
        .task { focused = true }
        .task(id: lookup) {
            let pattern = lookup
            guard !pattern.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(230))
            guard !Task.isCancelled else { return }
            let hits = await store.searchSymbols(pattern)
            guard !Task.isCancelled, pattern == lookup else { return }
            response = hits
            completed = pattern
            if submitWhenReady {
                submitWhenReady = false
                // Don't silently turn an unmatched company name into a chart ticker.
                if let first = matches.first, first.hasName || !remote.isEmpty { choose(first) }
            }
        }
        .onExitCommand { dismiss() }
    }

    private func row(_ selection: Instrument, selected: Bool) -> some View {
        let favorite = settings.favorites.contains(selection.id)
        let venue = selection.market?.name ?? remote.first { $0.id == selection.id }?.exchange ?? selection.venue
        let listing = "\(venue) · \(selection.currency)"
        let name = selection.hasName || query.isEmpty ? selection.name : "Try ticker directly"
        let action = favorite ? "Remove \(selection.symbol) from favorites" : "Add \(selection.symbol) to favorites"
        return HStack(spacing: 4) {
            Button {
                settings.remember(selection)
                settings.toggleFavorite(selection.id)
                highlighted = selection.id
                focused = true
            } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .foregroundStyle(favorite ? Color.orange : Color.secondary)
                    .frame(width: 29, height: 30).contentShape(Rectangle())
            }
            .accessibilityLabel("\(action), \(listing)").help(action)
            Button { choose(selection) } label: {
                HStack {
                    if let picks {
                        let checked = excluded.contains(selection.id) || picks.wrappedValue.contains { $0.id == selection.id }
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                    }
                    Text(selection.displaySymbol).bold().fixedSize().frame(minWidth: 56, alignment: .leading)
                    Text(name).lineLimit(1).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(listing).foregroundStyle(.secondary).font(.caption.weight(.medium)).fixedSize()
                }
                .padding(.trailing, 8).frame(height: 34).contentShape(Rectangle())
            }
            .disabled(excluded.contains(selection.id))
            .accessibilityValue(excluded.contains(selection.id) ? "Already added" :
                (picks?.wrappedValue.contains { $0.id == selection.id } == true ? "Checked" : ""))
            .accessibilityLabel("Select \(selection.symbol), \(name), \(listing)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help("\(selection.symbol) · \(name) · \(listing)")
        }
        .buttonStyle(.plain)
        .background(selected ? Color.accentColor.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { if $0 { highlighted = selection.id } }
    }

    private func submit() {
        // The text field can retain its submit action while the highlighted row changes.
        let rows = matches
        if let highlighted, let selection = rows.first(where: { $0.id == highlighted }) {
            choose(selection)
        } else if searching && rows.first?.symbol != lookup {
            submitWhenReady = true
        } else if let first = rows.first {
            choose(first)
        }
    }

    private func choose(_ instrument: Instrument) {
        guard !excluded.contains(instrument.id) else { return }
        if let picks {
            if let index = picks.wrappedValue.firstIndex(where: { $0.id == instrument.id }) {
                picks.wrappedValue.remove(at: index)
            } else { picks.wrappedValue.append(instrument) }
            focused = true
            return
        }
        settings.remember(instrument)
        store.select(instrument, store.interval)
        dismiss()
    }
}

struct HistoryNotice: View {
    let store: MarketStore

    var body: some View {
        if store.paging != .ready || (store.wavePending && store.canLoadOlder) {
            notice
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .padding(8)
        }
    }

    private var notice: some View {
        Group {
            switch store.paging {
            case .ready:
                Button { store.loadOlder(warmWave: true) } label: {
                    Label(store.provider == .marketData ? "Load WaveTrend history · Uses credits" : "Resume WaveTrend history", systemImage: "play.circle")
                }
            case .loading, .reloading:
                let loading = store.wavePending ? "Loading WaveTrend history…" : "Loading older bars…"
                Label(store.paging == .loading ? loading : "Reloading history…",
                      systemImage: "clock.arrow.circlepath")
                    .allowsHitTesting(false)
            case .end:
                Button { store.cancelHistory() } label: {
                    if let needed = store.requiredWaveSessions {
                        Label("No older bars · WaveTrend needs \(needed) sessions", systemImage: "xmark.circle")
                    } else {
                        Label("Start of available history", systemImage: "xmark.circle")
                    }
                }
            case .failed(let reason, let reload):
                Button {
                    store.cancelHistory()
                    store.loadOlder(reload: reload)
                } label: {
                    Label("\(reason) · Retry", systemImage: "arrow.clockwise")
                }
            }
        }
    }
}

struct BrokerSetup: View {
    let model: StudioModel
    let store: MarketStore
    let onConnect: (() -> Void)?
    @State private var host: IBKRHost
    @State private var port: String

    init(model: StudioModel, store: MarketStore, onConnect: (() -> Void)? = nil) {
        self.model = model
        self.store = store
        self.onConnect = onConnect
        _host = State(initialValue: model.host)
        _port = State(initialValue: String(model.port))
    }

    private var sameConnection: Bool { host == model.host && Int(port) == model.port }

    private var connectTitle: String {
        if host == .gateway && !IBGateway.running { return "Open & connect" }
        return sameConnection && store.connection == .connected ? "Reconnect" : "Connect"
    }

    private var portLabel: String {
        switch Int(port) {
        case host.livePort: "Live"
        case host.paperPort: "Paper"
        default: "Custom"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Interactive Brokers · Read only").fontWeight(.semibold)
            Picker("IBKR app", selection: $host) {
                ForEach(IBKRHost.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented)
            .onChange(of: host) { _, app in port = String(model.savedPort(for: app)) }
            Text(host == .gateway
                 ? "Choose IB API in Gateway and sign in there. Sign out of other IBKR apps using this username first. Keep Read-Only API on."
                 : "Sign in to Trader Workstation and enable socket clients. Keep Read-Only API on.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Menu(portLabel) {
                    Button("Live · \(String(host.livePort))") { port = String(host.livePort) }
                    Button("Paper · \(String(host.paperPort))") { port = String(host.paperPort) }
                }
                .fixedSize().accessibilityLabel("Socket preset · " + portLabel)
                .help("Use the default live or paper port, or type the socket port configured in \(host.rawValue).")
                Text("Port").foregroundStyle(.secondary)
                TextField("Port", text: $port).labelsHidden().frame(width: 60).accessibilityLabel("Local port")
                Spacer()
                Button(connectTitle) {
                    if let value = Int(port) {
                        model.connect(host: host, port: value, openGateway: true)
                        onConnect?()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!(1...65535).contains(Int(port) ?? 0) || Int(port) == model.paper.port || (store.connection == .connecting && sameConnection))
            }
            if !(1...65535).contains(Int(port) ?? 0) {
                Text("Enter a port between 1 and 65535.").foregroundStyle(.red)
            } else if let paper = model.paper.port, Int(port) == paper {
                Text("That port is reserved by the paper connection.").foregroundStyle(.orange)
            }
        }
    }
}

struct ConnectionPanel: View {
    let model: StudioModel
    let store: MarketStore
    @Environment(\.dismiss) private var dismiss

    let openSettings: (() -> Void)?

    init(model: StudioModel, store: MarketStore, openSettings: (() -> Void)? = nil) {
        self.model = model
        self.store = store
        self.openSettings = openSettings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Market data", systemImage: "waveform.path.ecg").font(.headline)
                Spacer()
                if let openSettings {
                    Button("Providers…") {
                        dismiss()
                        model.settings.page = .market
                        openSettings()
                    }
                }
            }
            TickerProviderPicker(providers: model.providers, instrument: store.instrument)
            if model.providers.offlineDemo {
                Button("Resume saved providers") { model.providers.resume() }
            }
            if store.provider == .marketData && !model.providers.hasKey {
                if let openSettings {
                    Button("Add MarketData.app token…") {
                        dismiss()
                        model.settings.page = .market
                        openSettings()
                    }
                }
            } else if store.source == .historical {
                HStack {
                    Text(store.status(at: .now)).fontWeight(.medium)
                    Spacer()
                    Button(store.provider == .csv ? "Reload" : "Refresh") {
                        if store.provider == .csv { store.refreshProvider(refresh: true) }
                        else { Task { await model.marketRefresh.run([store], providers: model.providers, manual: true) } }
                    }
                    .disabled(store.history(at: .now) == "Waiting" || model.marketRefresh.busy)
                }
                Text(store.history(at: .now)).font(.callout).foregroundStyle(.secondary)
                if store.provider == .marketData {
                    CreditBalanceView(providers: model.providers)
                    if store.candleRefreshError == nil, let message = model.marketRefresh.message {
                        Text(message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    let note = store.freshnessNote(at: .now, timeZone: model.settings.timeZone(for: store.instrument))
                    Text(note ?? "Candles are delayed by 15 minutes or one day. Refresh and older pages use API credits.")
                        .font(.callout).foregroundStyle(store.candleRefreshError == nil ? Color.secondary : .orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                model.useDemo()
                dismiss()
            } label: {
                HStack {
                    Label("Offline demo · All charts", systemImage: "chart.xyaxis.line")
                    Spacer()
                    if model.providers.offlineDemo { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider()
            BrokerSetup(model: model, store: store)
            if store.connection != .demo && store.provider != .automatic {
                LabeledContent(model.host.rawValue, value: store.connection == .connected ? "Connected" :
                    store.connection == .connecting ? "Connecting…" : "Offline").font(.callout)
                if model.retryDelay > 0 {
                    Button("Stop retrying") { model.disconnect() }
                }
            }
            if store.source != .demo && store.source != .historical {
                Divider()
                HStack {
                    Text("\(model.host.rawValue) · \(String(model.port))").fontWeight(.medium)
                    Spacer()
                    if model.retryDelay > 0 {
                        Button("Stop retrying") { model.disconnect() }
                    } else if store.source == .connected {
                        TimelineView(.periodic(from: .now, by: 2)) { context in
                            if store.connectionStale(at: context.date) {
                                Label("No response", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            } else {
                                Label("Connected", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                            }
                        }
                    }
                }.font(.callout)
                TimelineView(.periodic(from: .now, by: 2)) { context in
                    VStack(alignment: .leading, spacing: 7) {
                        if store.source == .connected {
                            if store.smartFallback {
                                Text("SMART data for the \(store.instrument.venue) listing in \(store.instrument.currency). Direct exchange history requires a subscription.")
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            LabeledContent("History", value: store.history(at: context.date))
                            if store.continuousMES {
                                Text("MES rolls at the start of CME’s quarterly roll session. Prices are unadjusted. Hover over a candle to see its contract.")
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            if let first = store.chartBars.displayed.first {
                                let zone = !store.interval.isIntraday ? store.instrument.zone : model.settings.timeZone(for: store.instrument)
                                let date = Date(timeIntervalSince1970: Double(first.time))
                                LabeledContent("Earliest candle", value: date.formatted(Date.FormatStyle(date: .abbreviated, timeZone: zone)))
                            }
                            if store.paging.busy {
                                Button("Cancel history request") { store.cancelHistory() }
                            } else if store.canLoadOlder {
                                Button("Reload history") { store.loadOlder(reload: true) }
                                    .help("Fetch the loaded history again, bypassing cached bars. The live candle stays connected.")
                            }
                            let times = store.activity(at: context.date)
                            let quote = store.quotes(at: context.date)
                            LabeledContent(store.instrument.isForex ? "Midpoint" : "Last trade", value: quote + ((store.instrument.isForex ? times.price : times.trade).map { " · \($0)" } ?? ""))
                            if store.instrument.isForex, let bid = store.bid, let ask = store.ask, bid <= ask {
                                LabeledContent("Bid / ask", value: "\(store.instrument.formatPrice(bid)) / \(store.instrument.formatPrice(ask))")
                            } else if let book = times.book { LabeledContent("Bid/ask change", value: book) }
                            if let bar = times.bar { LabeledContent("Candle update", value: bar) }
                            if let note = store.freshnessNote(at: context.date, timeZone: model.settings.timeZone(for: store.instrument)) {
                                Text(note)
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                            if model.retryDelay > 0 {
                                if model.gatewayUnavailable {
                                    Text("Open IB Gateway manually or install it from IBKR.")
                                    Link("Download IB Gateway", destination: IBGateway.download)
                                }
                                Text("Waiting for \(model.host.rawValue). Check sign-in and the socket port. Retry interval \(model.retryDelay)s.")
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text(store.connectionError ?? "Connecting…").foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }.font(.callout)
                }
            }
        }
        .padding(18)
        .fittingPanel(width: 370)
    }
}

struct GestureHelp: View {
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
            ForEach([("Inspect a candle", "Hover"), ("Pan time", "Drag or swipe sideways"),
                     ("Measure a move", "Shift-drag over candles · Esc to clear"),
                     ("Drawing shortcuts", "See Draw in the menu bar"),
                     ("Load older bars", "Pan to the oldest candles or zoom out"),
                     ("Inspect a simulated trade", "Click its marker, line or label"),
                     ("Leave space on the right", "Drag the chart left past the latest candle"),
                     ("Pan both axes", "Zoom price, then drag in the candle area"),
                     ("Zoom time", "Drag time labels right to zoom in, left to zoom out"),
                     ("Zoom price", "Drag prices up to zoom in, down to zoom out"),
                     ("Scroll or pinch", "Zoom over the chart or either axis"),
                     ("Fit price", "Double-click the price axis"),
                     ("Reset chart", "Double-click the chart"),
                     ("Select ticker", "⌘ F")], id: \.0) { item in
                GridRow {
                    Text(item.0).fontWeight(.medium)
                    Text(item.1).foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout).padding(16)
    }
}

struct ChartHoursMenu: View {
    @Bindable var store: MarketStore
    let compact: Bool

    var body: some View {
        if store.instrument.isForex {
            Text("FX").font(.caption.bold()).foregroundStyle(.secondary).help(store.instrument.sessionHours)
        } else if store.interval.isIntraday {
            Menu {
                Picker("Chart session", selection: $store.chartHours) {
                    Text("Regular hours · \(store.instrument.sessionHours)").tag(TradingHours.regular)
                    Text("Extended hours · All available bars").tag(TradingHours.extended)
                }.pickerStyle(.inline)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: store.chartHours == .regular ? "sun.max" : "moon.stars")
                    Text(compact ? store.chartHours.short : store.chartHours.rawValue)
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }
                .font(.system(size: compact ? 11 : 12, weight: .medium))
                .frame(minHeight: 24).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Chart session").accessibilityValue(store.chartHours.rawValue)
            .help("Chart session · Regular hours use \(store.instrument.sessionHours). Extended hours show all available candles.")
        }
    }
}
