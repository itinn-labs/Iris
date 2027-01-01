import SwiftUI

extension StudioModel {
    func newAlert(for item: Instrument, price: Double? = nil) -> AlertRule {
        let last = alertStore(item.id)?.price
        let amount = price ?? last.map { max($0 + item.tick, $0 * 1.01) } ?? 0
        return AlertRule(symbol: item.id, source: alertSource(for: item) ?? .midpoint,
                         upward: amount >= (last ?? 0), threshold: (amount / item.tick).rounded() * item.tick)
    }

    func alertStatus(_ rule: AlertRule, at now: Date) -> String {
        let status = rule.status(at: now)
        guard status == .active else { return status.rawValue }
        guard let item = Instrument.find(rule.symbol, names: settings.symbolNames),
              alertSource(for: item) == rule.source else { return "Waiting for \(rule.source.rawValue)" }
        if let signal = rule.signal {
            if signal.kind == .custom, let issue = signal.issue(for: item) { return issue }
            guard !sleeping, let feed = signalStores[rule.id] else { return "Waiting for connection" }
            guard feed.signalReady(signal, source: rule.source, now: now) else {
                guard feed.source == .connected else { return "Waiting for connection" }
                let history = feed.history(at: now)
                if history.contains("Unavailable") || history == "Snapshot" { return "Streaming bars unavailable" }
                if feed.wavePending {
                    if case .failed = feed.paging { return "WaveTrend history unavailable" }
                    if feed.paging == .end { return "Insufficient WaveTrend history" }
                    return "Loading WaveTrend history"
                }
                if feed.alertQuote(at: now) == nil { return "Waiting · \(feed.quotes(at: now))" }
                return "Waiting for fresh bars"
            }
            return item.isForex ? "Monitoring · FX" : "Monitoring · \(signal.hours.short)"
        }
        guard !sleeping, let feed = alertStore(rule.symbol) else { return "Waiting for a quote" }
        if rule.source == .midpoint {
            guard USRefreshSession.regular(at: now) else { return "Waiting for US session" }
            let credits = providers.credits
            if (credits.blockedUntil ?? .distantPast) > now { return "Provider rate limit" }
            if let balance = credits.balance(at: now), balance.remaining - credits.pending <= credits.reserve {
                return "Credit reserve reached"
            }
            if providers.refresh.prices == .off { return "Manual refresh only" }
        }
        guard let quote = feed.alertQuote(at: now), quote.source == rule.source else {
            if rule.source == .midpoint { return "Waiting for live mid" }
            return feed.source == .connected ? "Waiting · \(feed.quotes(at: now))" : "Waiting for connection"
        }
        guard rule.level(previous: quote.previous) != nil else { return "Waiting for prior close" }
        return rule.matchedAt == nil ? "Monitoring" : "Waiting for reset"
    }
}

struct AlertPanel: View {
    enum Selection { case edit(AlertRule), delete(AlertRule) }
    let selection: Selection?
    let model: StudioModel
    let item: Instrument
    let origin: MarketStore
    private var book: AlertBook { model.alerts }
    @Environment(\.controlActiveState) private var activity
    @State private var draft: AlertRule?
    @State private var history = false
    @State private var removing: AlertRule?
    @State private var filter: AlertRule.Status?
    @State private var clearing = false
    private var filtered: [AlertRule] {
        guard let filter else { return book.rules }
        return book.rules.filter { $0.status(at: .now) == filter }
    }

    init(model: StudioModel, item: Instrument, price: Double? = nil, create: Bool = false,
         origin: MarketStore? = nil, selection: Selection? = nil) {
        self.selection = selection
        self.model = model
        self.item = item
        self.origin = origin ?? model.current.active.first { $0.store.instrument.id == item.id }?.store ?? model.store
        if case .edit(let rule) = selection {
            _draft = State(initialValue: rule)
        } else {
            _draft = State(initialValue: create ? model.newAlert(for: item, price: price) : nil)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let draft, let listing = Instrument.find(draft.symbol, names: model.settings.symbolNames) {
                AlertEditor(model: model, item: listing, initial: draft, origin: origin) { self.draft = nil; filter = nil }
                    .id(draft.id)
            } else {
                HStack {
                    Picker("View", selection: $history) {
                        Text("Alerts · \(book.rules.count)").tag(false)
                        Text(book.unread ? "History · \(book.unreadCount)" : "History").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 194)
                    .onChange(of: history) { if history { book.markRead() } }
                    Spacer()
                    if history {
                        Button("Clear…") { clearing = true }.disabled(book.history.isEmpty)
                    } else {
                        Menu {
                            Picker("Filter alerts", selection: $filter) {
                                Text("All alerts").tag(AlertRule.Status?.none)
                                ForEach(AlertRule.Status.allCases, id: \.self) { state in
                                    Text(state.rawValue).tag(Optional(state))
                                }
                            }.pickerStyle(.inline)
                        } label: {
                            Label(filter?.rawValue ?? "All", systemImage: "line.3.horizontal.decrease")
                        }.menuStyle(.borderlessButton).fixedSize().help("Filter by monitoring status")
                    }
                    Button("Add \(item.symbol)", systemImage: "plus") {
                        history = false
                        draft = model.newAlert(for: item)
                    }.buttonStyle(.borderedProminent).lineLimit(1).help("Add an alert for \(item.id)")
                }.padding(16)
                Divider()
                if history && book.history.isEmpty {
                    ContentUnavailableView("No alerts yet", systemImage: "clock",
                        description: Text("The last 100 triggers will appear here."))
                } else if !history && book.rules.isEmpty {
                    ContentUnavailableView("Create your first alert", systemImage: "bell",
                        description: Text("Add an alert here, from a watchlist, or by right-clicking a chart at a price."))
                } else if !history && filtered.isEmpty {
                    ContentUnavailableView("No matching alerts", systemImage: "line.3.horizontal.decrease",
                        description: Text("Choose All to see every alert."))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if history {
                                ForEach(book.history) { hit in
                                    Button { book.open(hit) } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text("\(hit.rule.symbol) · \(hit.title)").fontWeight(.semibold)
                                                Text(hit.detail).foregroundStyle(.secondary)
                                                HStack {
                                                    Text(hit.time, format: .dateTime.month().day().hour().minute().second())
                                                    if hit.rule.signal == nil { Text("· \(hit.interval.rawValue)") }
                                                    if hit.silenced == true { Label("Silent", systemImage: "bell.slash") }
                                                }.font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chart.xyaxis.line").foregroundStyle(Color.accentColor)
                                        }.padding(.horizontal, 16).padding(.vertical, 11).contentShape(Rectangle())
                                    }.buttonStyle(.plain).help("Show the triggering candle in a separate chart")
                                        .accessibilityHint("Show the triggering candle")
                                    Divider()
                                }
                            } else {
                                ForEach(filtered) { rule in
                                    row(rule)
                                    Divider()
                                }
                            }
                        }
                    }
                }
            }
            Divider()
            notificationFooter.background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(width: 458, height: 456)
        .onAppear { if case .delete(let rule) = selection { removing = rule } }
        .background(Color(nsColor: .controlBackgroundColor))
        .onChange(of: book.unread) { if history && activity == .key { book.markRead() } }
        .onChange(of: activity) { if history && activity == .key { book.markRead() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            book.notifications.refresh()
        }
        .alert("Clear alert history?", isPresented: $clearing) {
            Button("Clear History", role: .destructive) { book.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes saved events and their notifications. Your alert rules stay in place.") }
        .alert("Delete this alert?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { rule in
            Button("Delete", role: .destructive) { book.remove(rule) }
            Button("Cancel", role: .cancel) {}
        } message: { rule in Text("\(rule.symbol) · \(rule.condition)") }
    }

    private func row(_ rule: AlertRule) -> some View {
        HStack(spacing: 6) {
            Image(systemName: rule.metric.usesBars ? "waveform.path.ecg" : rule.upward ? "arrow.up.right" : "arrow.down.right")
                .foregroundStyle(rule.enabled ? Color.accentColor : Color.secondary)
                .font(.system(size: 14, weight: .semibold)).frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(rule.symbol) · \(rule.condition)").fontWeight(.semibold).monospacedDigit()
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(rule.source.rawValue) · \(rule.repeating ? "Repeat" : "Once") · \(model.alertStatus(rule, at: context.date))")
                        if let quiet = rule.silence, quiet.active(at: context.date) {
                            Text(quiet.description).foregroundStyle(.orange)
                        }
                        if let expiry = rule.expiresAt, expiry > context.date {
                            Text("Expires \(expiry.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 2)
            TimelineView(.periodic(from: .now, by: 5)) { context in
                let quiet = rule.silence?.active(at: context.date) == true
                Menu {
                    SilenceActions(current: rule.silence) { book.silence($0, ruleID: rule.id) }
                } label: {
                    Image(systemName: quiet ? "bell.slash.fill" : "bell").iconTarget(26, 28)
                        .foregroundStyle(quiet ? Color.orange : .secondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Alert notifications").help("Snooze or mute this alert. History keeps recording.")
            }
            Button { book.toggle(rule) } label: {
                Image(systemName: rule.enabled ? "pause.fill" : "play.fill").iconTarget(26, 28)
            }.help(rule.enabled ? "Pause alert" : rule.status(at: .now) == .expired ? "Rearm without an expiry" : "Rearm alert").accessibilityLabel(rule.enabled ? "Pause alert" : "Rearm alert")
            Button { draft = rule } label: { Image(systemName: "pencil").iconTarget(26, 28) }
                .help("Edit alert").accessibilityLabel("Edit alert")
            Button { removing = rule } label: { Image(systemName: "trash").iconTarget(26, 28) }
                .help("Delete alert").accessibilityLabel("Delete alert")
        }
        .buttonStyle(.plain).padding(.horizontal, 13).padding(.vertical, 12)
    }

    private var notificationFooter: some View {
        let notifications = book.notifications
        return HStack(spacing: 9) {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                let quiet = book.silence?.active(at: context.date) == true
                Menu {
                    SilenceActions(current: book.silence) { book.silence($0) }
                } label: {
                    Label(quiet ? book.silence?.description ?? "Muted" : "All alerts", systemImage: quiet ? "bell.slash.fill" : "bell")
                        .foregroundStyle(quiet ? Color.orange : .primary)
                }.fixedSize().help("Snooze or mute all notifications. History keeps recording.")
            }
            if let failure = notifications.failure {
                Text(failure)
            } else {
                switch notifications.permission {
                case .allowed: Text("Banners allowed · Keep Iris running and your Mac awake.")
                case .unavailable: Text("Local history only · Open the Iris app for macOS notifications.")
                case .undecided: Text("Allow macOS notifications to receive banners.")
                case .denied: Text("Notifications off · Triggers still appear in History.")
                }
            }
            Spacer(minLength: 0)
            if notifications.permission == .denied {
                Button("Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
            } else if notifications.permission == .undecided {
                Button("Enable") { Task { await notifications.enable() } }
            }
        }
        .controlSize(.small).font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 16).frame(height: 48)
    }
}

private struct SilenceActions: View {
    let current: AlertSilence?
    let apply: (AlertSilence?) -> Void

    var body: some View {
        if current?.active(at: .now) == true {
            Button("Resume notifications", systemImage: "bell") { apply(nil) }
            Divider()
        }
        ForEach([15, 60, 240], id: \.self) { minutes in
            let length = minutes == 15 ? "15 minutes" : minutes == 60 ? "1 hour" : "4 hours"
            Button("Snooze for \(length)") { apply(AlertSilence(until: Date().addingTimeInterval(Double(minutes * 60)))) }
        }
        Divider()
        Button("Mute until resumed", systemImage: "bell.slash") { apply(AlertSilence()) }
        Text("Events still go to History")
    }
}

private struct AlertEditor: View {
    let model: StudioModel
    let item: Instrument
    let initial: AlertRule
    let done: () -> Void
    @State private var signal: SignalAlert
    let snapshot: SignalAlert
    let chartHours: TradingHours
    @State private var rule: AlertRule
    @State private var price: String
    @State private var percent: String
    @State private var saving = false
    @State private var batch = [AlertRule]()

    init(model: StudioModel, item: Instrument, initial: AlertRule, origin: MarketStore, done: @escaping () -> Void) {
        self.model = model
        self.item = item
        self.initial = initial
        self.done = done
        chartHours = origin.chartHours
        snapshot = SignalAlert.snapshot(origin)
        _signal = State(initialValue: initial.signal ?? snapshot)
        var draft = initial
        draft.priceInterval = draft.priceInterval ?? origin.interval
        if let expiry = draft.expiresAt, expiry <= Date() { draft.expiresAt = nil }
        _rule = State(initialValue: draft)
        let base = model.newAlert(for: item).threshold
        let value = initial.metric == .price ? initial.threshold : base
        _price = State(initialValue: value > 0 ? String(format: "%.*f", item.decimals, value) : "")
        _percent = State(initialValue: initial.metric == .movement ? String(format: "%.2f", initial.threshold) : "1.00")
    }

    private var isPrice: Bool { rule.metric == .price }
    private var source: AlertQuote.Source? { model.alertSource(for: item) }
    private var ready: AlertRule? {
        var result = rule
        result.enabled = true
        result.signal = rule.metric.usesBars ? signal : nil
        if rule.metric.usesBars { return result.valid ? result : nil }
        let raw = (isPrice ? price : percent).trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard let number = Double(raw), number.isFinite, number < 1e12, number > 0 else { return nil }
        let step = isPrice ? item.tick : 0.01
        let rounded = (number / step).rounded() * step
        guard abs(rounded - number) < 0.000001 else { return nil }
        result.threshold = rounded
        return result.valid ? result : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: rule.metric.usesBars ? 9 : 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displaySymbol).font(.title2.bold())
                    Text(item.listing).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(model.alertStore(item.id)?.price.map(item.formatPrice) ?? "—")
                    .font(.title2.weight(.medium)).monospacedDigit()
            }
            Divider()
            Grid(horizontalSpacing: 12, verticalSpacing: rule.metric.usesBars ? 8 : 12) {
                GridRow {
                    Text("Measure").gridColumnAlignment(.leading)
                    Picker("Measure", selection: $rule.metric) {
                        Text("Price").tag(AlertRule.Metric.price)
                        Text("Day %").tag(AlertRule.Metric.movement)
                        Text("Indicator").tag(AlertRule.Metric.indicator)
                        Text("Strategy").tag(AlertRule.Metric.strategy)
                    }.labelsHidden().pickerStyle(.segmented).gridColumnAlignment(.leading)
                }
                if rule.metric.usesBars {
                    SignalEditor(model: model, item: item, snapshot: snapshot, chartHours: chartHours,
                                 signal: $signal, repeating: $rule.repeating)
                } else {
                    GridRow {
                        Text("Trigger")
                        HStack {
                            Picker("Direction", selection: $rule.upward) {
                                Text(isPrice ? "At or above" : "Up at least").tag(true)
                                Text(isPrice ? "At or below" : "Down at least").tag(false)
                            }.labelsHidden().frame(width: 133)
                            TextField("Amount", text: isPrice ? $price : $percent)
                                .textFieldStyle(.roundedBorder).monospacedDigit()
                            Text(isPrice ? item.currency : "%").foregroundStyle(.secondary).frame(width: 30)
                        }
                    }
                    GridRow {
                        Text("Frequency")
                        Picker("Frequency", selection: $rule.repeating) {
                            Text("Once").tag(false)
                            Text("Every crossing").tag(true)
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                }
                GridRow {
                    Text("Source")
                    if model.providers.provider(for: item) == .csv {
                        Text("CSV · Historical only").frame(maxWidth: .infinity, alignment: .leading)
                    } else if model.providers.provider(for: item) == .automatic && source == .demo && rule.source != .midpoint {
                        Picker("Source", selection: $rule.source) {
                            Text("Demo").tag(AlertQuote.Source.demo)
                            Text("IBKR when connected").tag(AlertQuote.Source.broker)
                        }.labelsHidden()
                    } else {
                        Text(rule.source.rawValue).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .onChange(of: rule.metric) {
                guard rule.metric.usesBars else { return }
                if signal.kind.strategy != (rule.metric == .strategy) {
                    signal.select(rule.metric == .strategy ? .entry : .rsiHigh, item: item, chartHours: chartHours)
                }
            }
            if rule.metric.usesBars {
                VStack(alignment: .leading, spacing: 4) {
                    if rule.source == .midpoint || source == nil {
                        Text("Candle alerts require live IBKR bars or Demo. Snapshots and CSV cannot confirm closes.").foregroundStyle(.orange)
                    } else if let issue = signal.issue(for: item) {
                        Text(issue).foregroundStyle(.orange)
                    } else {
                        Text(signal.inputDescription).fontWeight(.medium).foregroundStyle(.primary)
                            .lineLimit(1).help(signal.inputDescription)
                        Text(signal.explanation).fixedSize(horizontal: false, vertical: true)
                    }
                }.font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    if let ready, let store = model.alertStore(item.id), source == ready.source {
                        if isPrice, let last = store.price, last > 0 {
                            let distance = (ready.threshold - last) / last * 100
                            Text("\(ready.condition) · \(distance > 0 ? "+" : "")\(priceText(distance))% from current price")
                                .fontWeight(.medium).foregroundStyle(.primary).monospacedDigit()
                        } else if let previous = store.previousClose, let level = ready.level(previous: previous) {
                            Text("Previous close \(item.formatPrice(previous)) · Alert at \(item.formatPrice(level))")
                                .fontWeight(.medium).foregroundStyle(.primary).monospacedDigit()
                        }
                    }
                    if ready == nil {
                        Text(isPrice ? "Enter a positive price in steps of \(item.formatPrice(item.tick))." :
                            "Enter a positive percentage with up to two decimals. A drop can’t exceed 100%.").foregroundStyle(.orange)
                    }
                    if source == nil {
                        Text(model.providers.provider(for: item) == .csv ? "CSV is historical. Choose a live provider or Demo for alerts." :
                            "Enable hybrid prices and add a MarketData.app token to use alerts.").foregroundStyle(.orange)
                    } else if source != rule.source {
                        Text("Monitoring waits for \(rule.source.rawValue). Other sources cannot trigger this alert.")
                    } else if source == .midpoint {
                        Text(model.providers.refresh.prices == .off ?
                             "Manual only. Refresh during the US session or enable scheduled price checks." :
                             "Live US session midpoints only. Background price checks can use credits.")
                    } else if source == .demo {
                        Text("Demo uses simulated prices only.")
                    }
                    Text(isPrice ? "Triggers on the first matching fresh price, even if already reached." :
                         "Measured from the previous close. A matching fresh quote can trigger immediately.")
                    if rule.repeating {
                        Text("Repeats after the condition clears\(isPrice ? "." : " or a new trading day begins.")")
                    }
                }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Spacer()
                Menu {
                    Button("Never expire") { rule.expiresAt = nil }
                    ForEach([1, 7, 30], id: \.self) { days in
                        Button(days == 1 ? "Expire tomorrow" : "Expire in \(days) days") {
                            rule.expiresAt = Calendar.current.date(byAdding: .day, value: days, to: .now)
                        }
                    }
                } label: {
                    Label(rule.expiresAt.map { "Until " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "No expiry",
                          systemImage: "calendar")
                }.menuStyle(.borderlessButton).fixedSize().help("Choose when monitoring ends")
                Spacer()
                if let ready, !isPrice, !model.alerts.rules.contains(where: { $0.id == initial.id }) {
                    Menu {
                        ForEach(model.watchlists.lists) { list in
                            let rules = model.templateRules(ready, list: list)
                            Button("\(list.name) · \(rules.count) of \(list.symbols.count)") { batch = rules }
                                .disabled(rules.isEmpty)
                        }
                    } label: { Image(systemName: "list.bullet.rectangle").iconTarget() }
                    .fixedSize().menuStyle(.borderlessButton)
                    .accessibilityLabel("Apply alert to watchlist")
                    .help("Apply this template to compatible tickers on the same source")
                }
                Button(!model.alerts.rules.contains(where: { $0.id == initial.id }) ? "Create Alert" : "Save & Arm") {
                    guard let ready else { return }
                    saving = true
                    Task {
                        if model.alerts.notifications.permission == .undecided { await model.alerts.notifications.enable() }
                        model.alerts.save(ready)
                        done()
                    }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(ready == nil || source == nil)
            }
        }
        .disabled(saving).padding(20)
        .confirmationDialog("Create \(batch.count) alerts?", isPresented: Binding(get: { !batch.isEmpty },
            set: { if !$0 { batch = [] } }), titleVisibility: .visible) {
            Button("Create alerts") {
                let rules = batch
                saving = true
                Task {
                    if model.alerts.notifications.permission == .undecided { await model.alerts.notifications.enable() }
                    for rule in rules { model.alerts.save(rule) }
                    done()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only compatible listings on this source are included. Existing active matches are skipped. These independent alerts may trigger immediately. " + batch.map(\.symbol).joined(separator: ", "))
        }
    }
}
