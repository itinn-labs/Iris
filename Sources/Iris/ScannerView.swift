import SwiftUI

struct ScannerView: View {
    let model: StudioModel
    let tab: Workspace
    let scan: ScanSpec
    let accent: Color
    @State private var showAll = false
    @State private var editing: Editor?
    @State private var naming = false
    @State private var preset = ""
    @State private var deleting: ScanPreset?
    @State private var choosing = false
    @State private var picks = [Instrument]()

    enum Editor: String, Identifiable {
        case columns = "Columns", filters = "Filters", trend = "Trends", alerts = "Alerts"
        var id: String { rawValue }
        var image: String {
            switch self {
            case .columns: "tablecells"
            case .filters: "line.3.horizontal.decrease.circle"
            case .trend: "chart.line.uptrend.xyaxis"
            case .alerts: "bell"
            }
        }
    }

    private var layout: ScanLayout { scan.layout }
    private var source: String {
        guard let id = scan.list else { return "Selected tickers" }
        return model.watchlists.lists.first { $0.id == id }?.name ?? "Watchlist removed"
    }
    private var rows: [ScanRow] {
        let all = showAll || layout.filters.isEmpty
        return all && !scan.overview ? layout.ordered(tab.readings) : tab.matches
    }

    private var sourceMenu: some View {
        Menu {
            ForEach(model.watchlists.lists) { list in
                Button {
                    model.editScan(tab) { $0.list = list.id }
                } label: {
                    if list.id == scan.list { Label(list.name, systemImage: "checkmark") }
                    else { Text(list.name) }
                }
            }
            Divider()
            Button("Choose tickers…") {
                picks = model.scanItems(tab)
                choosing = true
            }
        } label: {
            Label(source, systemImage: "list.bullet").fontWeight(.semibold)
        }
        .frame(minWidth: 75, maxWidth: 195)
        .help("Follow a watchlist or use a custom selection")
        .popover(isPresented: $choosing) {
            VStack {
                SymbolPicker(store: model.store, settings: model.settings, picks: $picks, excluded: []) { choosing = false }
                HStack {
                    Button("Cancel") { choosing = false }
                    Spacer()
                    Button("Use \(picks.count) tickers") {
                        for item in picks { model.settings.remember(item) }
                        model.editScan(tab) { $0.list = nil; $0.symbols = picks.map(\.id) }
                        choosing = false
                    }.disabled(picks.isEmpty).buttonStyle(.borderedProminent)
                }
            }.padding(16).frame(width: 420).buttonStyle(.automatic)
        }
    }

    private var presets: some View {
        Menu {
            Button("Save preset…", systemImage: "bookmark") {
                preset = ""
                naming = true
            }
            Button("Default layout") { model.editScan(tab) { $0.layout = ScanLayout() } }
            if !model.scanPresets.isEmpty {
                Divider()
                ForEach(model.scanPresets) { saved in
                    Button { model.editScan(tab) { $0.layout = saved.layout } } label: {
                        if layout == saved.layout { Label(saved.name, systemImage: "checkmark") }
                        else { Text(saved.name) }
                    }
                }
                Menu("Delete preset") {
                    ForEach(model.scanPresets) { saved in Button(saved.name) { deleting = saved } }
                }
            }
        } label: { Label("Presets", systemImage: "bookmark") }
        .fixedSize().help("Save columns, widths, sort order, filters and trends")
        .alert("Save scanner preset", isPresented: $naming) {
            TextField("Preset name", text: $preset)
            Button("Cancel", role: .cancel) {}
            let name = preset.trimmingCharacters(in: .whitespacesAndNewlines)
            Button(model.scanPresets.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame } ? "Replace" : "Save") {
                model.saveScanPreset(name, layout: layout)
            }.disabled(name.isEmpty)
        }
        .confirmationDialog("Delete this preset?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete “\(item.name)”", role: .destructive) { model.deleteScanPreset(item.id) }
        }
    }

    private func control(_ kind: Editor, active: Bool = false) -> some View {
        Button { editing = kind } label: {
            ViewThatFits(in: .horizontal) {
                Label(kind.rawValue, systemImage: kind.image).fixedSize()
                Image(systemName: kind.image)
            }
            .foregroundStyle(active ? accent : .primary)
            .padding(.horizontal, 7).frame(height: 27)
            .background(accent.opacity(active ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Scanner " + kind.rawValue)
        .iconHelp("Configure " + kind.rawValue.lowercased())
        .popover(isPresented: Binding(get: { editing == kind }, set: { if !$0 { editing = nil } })) {
            ScanEditor(model: model, tab: tab, kind: kind, initial: scan)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                sourceMenu
                Menu(layout.frame.rawValue) {
                    ForEach(ScanLayout.available, id: \.self) { frame in
                        Button(frame.rawValue) { model.editScan(tab) { $0.layout.frame = frame } }
                    }
                }.fixedSize().help("Indicator timeframe and chart to open")
                Divider().frame(height: 17)
                control(.filters, active: !layout.filters.isEmpty)
                control(.trend)
                control(.columns)
                control(.alerts, active: scan.monitor)
                Spacer(minLength: 0)
                presets
                Picker("Scanner view", selection: Binding(get: { scan.overview }, set: { value in
                    model.editScan(tab) { $0.overview = value }
                })) {
                    Image(systemName: "tablecells").tag(false).help("Scanner table")
                    Image(systemName: "square.grid.2x2").tag(true).help("Follow matches in Overview")
                }.pickerStyle(.segmented).labelsHidden().frame(width: 74).help("Table or live Overview of matching tickers")
            }
            .font(.system(size: 12, weight: .medium)).menuStyle(.borderlessButton)
            .lineLimit(1).padding(.horizontal, 14).frame(height: 43)
            HStack(spacing: 10) {
                Text("\(tab.matches.count) of \(model.scanItems(tab).count) match").fontWeight(.semibold).foregroundStyle(accent)
                Text(layout.filters.isEmpty ? "All fresh readings" : layout.filters.map(\.description).joined(separator: layout.any ? "  or  " : "  and  "))
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if !scan.overview && !layout.filters.isEmpty {
                    Toggle("Show all", isOn: $showAll).toggleStyle(.checkbox).fixedSize()
                }
                let waiting = tab.readings.filter { $0.matches == nil }.count
                if waiting > 0 { Text("\(waiting) unavailable").foregroundStyle(.secondary) }
            }
            .font(.system(size: 11)).padding(.horizontal, 16).padding(.bottom, 10)
            Divider()
            if rows.isEmpty {
                ContentUnavailableView(model.scanItems(tab).isEmpty ? "Choose tickers" : tab.readings.isEmpty ? "Loading candles" : "No fresh matches",
                                       systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("Check the source, remove a filter or show all rows to inspect missing data."))
            } else if scan.overview {
                ScanGrid(model: model, rows: rows, frame: layout.frame)
            } else {
                ScannerTable(model: model, tab: tab, layout: layout, rows: rows)
            }
        }
    }
}

private struct ScanGrid: View {
    let model: StudioModel
    let rows: [ScanRow]
    let frame: Interval
    var body: some View {
        GeometryReader { area in
            let layout = OverviewLayout(count: rows.count, size: area.size)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: layout.columns), spacing: 1) {
                    ForEach(rows) { row in
                        ScanTile(model: model, row: row, frame: frame)
                            .id(row.id + frame.rawValue).frame(height: layout.height)
                    }
                }
            }.background(Color.secondary.opacity(0.13))
        }
    }
}

private struct ScanTile: View {
    let model: StudioModel
    let row: ScanRow
    let frame: Interval
    @State private var plot = CandlePlot()
    private static let studies: Indicators = {
        var indicators = Indicators()
        indicators.clear()
        return indicators
    }()
    @Environment(\.colorScheme) var scheme
    var body: some View {
        VStack(spacing: 0) {
            Button { model.openScanChart(row.item, frame: frame) } label: {
                HStack {
                    Text(row.item.displaySymbol).fontWeight(.bold)
                    Text(frame.rawValue).foregroundStyle(.secondary)
                    Spacer()
                    Text(row.values[.price].map(row.item.formatPrice) ?? "—")
                    if let day = row.values[.day] {
                        Text((day > 0 ? "+" : "") + priceText(day) + "%").foregroundStyle(Ink.movement(day, dark: scheme == .dark))
                    }
                }.font(.system(size: 12)).monospacedDigit().frame(height: 30).contentShape(Rectangle())
            }.buttonStyle(.plain).help(row.reason + " · Open " + frame.rawValue + " chart")
            if row.chart.isEmpty {
                Text("Waiting for \(frame.rawValue) bars").foregroundStyle(.secondary).frame(maxHeight: .infinity)
            } else {
                let plan = BarBuilder(row.item, frame, simulate: false)
                Chart(plot: plot, sessions: SessionBars(row.chart, instrument: row.item, interval: frame), price: row.values[.price],
                      instrument: row.item, interval: frame, compact: true, timeZone: model.settings.timeZone(for: row.item),
                      indicators: Self.studies, simulation: nil, inspected: .constant(nil), requestOlder: { _ in },
                      overview: OverviewOptions(), candleEnd: { plan.closeTime(for: $0, hours: .extended, demo: row.origin == .demo) })
                    .onTapGesture(count: 2) { model.openScanChart(row.item, frame: frame) }
            }
        }.padding(.horizontal, 7).background(Color(nsColor: Ink.surface(scheme == .dark)))
    }
}

struct ScanEditor: View {
    let model: StudioModel
    let tab: Workspace
    let kind: ScannerView.Editor
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ScanSpec

    init(model: StudioModel, tab: Workspace, kind: ScannerView.Editor, initial: ScanSpec) {
        self.model = model
        self.tab = tab
        self.kind = kind
        _draft = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(kind.rawValue, systemImage: kind.image).font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    if draft.layout.filters.isEmpty { draft.notifyEntry = false }
                    model.editScan(tab) { $0 = draft }
                    if (draft.notifyEntry || draft.notifyTrend) && model.alerts.notifications.permission == .undecided {
                        Task { await model.alerts.notifications.enable() }
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(draft.layout.fields.isEmpty || draft.layout.frames.isEmpty ||
                    draft.layout.filters.contains {
                        !$0.threshold.isFinite || ($0.test == .magnitude && $0.threshold < 0) ||
                            ($0.test == .outside && (!$0.upper.isFinite || $0.threshold >= $0.upper))
                    })
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: kind == .columns ? 6 : 10) {
                    switch kind {
                    case .columns: columns
                    case .trend: trend
                    case .filters: filters
                    case .alerts: alerts
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
            }.frame(maxHeight: 370)
        }
        .lineLimit(nil).buttonStyle(.automatic).font(.callout).padding(16).frame(width: kind == .filters ? 478 : 364)
    }

    private var columns: some View {
        Group {
            Text("Resize by dragging a column divider in the table. Symbol and feed always stay visible.").foregroundStyle(.secondary)
            ForEach(draft.layout.fields, id: \.self) { field in
                if let i = draft.layout.fields.firstIndex(of: field) {
                    HStack {
                        Text(field.rawValue)
                        Spacer()
                        Button { draft.layout.fields.swapAt(i, i-1) } label: { Image(systemName: "chevron.up").iconTarget(24,22) }
                            .disabled(i == 0).help("Move column left")
                        Button { draft.layout.fields.swapAt(i, i+1) } label: { Image(systemName: "chevron.down").iconTarget(24,22) }
                            .disabled(i+1 == draft.layout.fields.count).help("Move column right")
                        Button {
                            if draft.layout.columns.contains(where: { $0.field == field && $0.id == draft.layout.sort }) { draft.layout.sort = nil }
                            draft.layout.fields.removeAll { $0 == field }
                        } label: { Image(systemName: "minus.circle").iconTarget(24,22) }.help("Remove column")
                    }.buttonStyle(.plain)
                }
            }
            ForEach(draft.layout.extra ?? []) { ref in
                HStack {
                    Text(ref.detail).lineLimit(1).help(ref.detail)
                    Spacer()
                    Button {
                        if draft.layout.sort == ref.id { draft.layout.sort = nil }
                        draft.layout.extra?.removeAll { $0.id == ref.id }
                    } label: { Image(systemName: "minus.circle").iconTarget(24,22) }
                        .buttonStyle(.plain).help("Remove column")
                }
            }
            HStack {
                Menu("Add column") {
                    ForEach(ScanField.allCases.filter { $0 != .custom && !draft.layout.fields.contains($0) }, id: \.self) { field in
                        Button(field.rawValue) { draft.layout.fields.append(field) }
                    }
                }.disabled(draft.layout.fields.count == ScanField.allCases.count - 1)
                StudyOutputMenu(model: model, label: "Indicator column") { ref in
                    draft.layout.extra = (draft.layout.extra ?? []) + [ref]
                }
                Spacer()
                Button("Reset widths") { draft.layout.widths = [:] }
            }
            Text("Rel vol compares the last closed bar with the preceding 20. Weekly and monthly returns use 5 and 21 sessions. Last setup shows the latest WaveTrend setup.").foregroundStyle(.secondary)
        }
    }

    private var trend: some View {
        Group {
            Picker("Direction", selection: $draft.layout.trend) {
                ForEach(ScanLayout.Trend.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Stepper("EMA length   \(draft.layout.emaLength)", value: $draft.layout.emaLength, in: 2...200)
            Stepper("Hull length   \(draft.layout.hullLength)", value: $draft.layout.hullLength, in: 2...200)
            Divider()
            Text("Trend columns").fontWeight(.semibold)
            ForEach(ScanLayout.available, id: \.self) { frame in
                Toggle(frame.rawValue, isOn: Binding(get: { draft.layout.frames.contains(frame) }, set: { enabled in
                    draft.layout.frames.removeAll { $0 == frame }
                    if enabled { draft.layout.frames.append(frame) }
                    draft.layout.frames.sort { $0.minutes < $1.minutes }
                }))
            }
            Text("Use completed extended-hours candles. With EMA + Hull, opposing directions are neutral. Alignment needs all selected intervals. A dash means not enough data.").foregroundStyle(.secondary)
        }
    }

    private var filters: some View {
        Group {
            Picker("Match", selection: $draft.layout.any) {
                Text("All conditions").tag(false)
                Text("Any condition").tag(true)
            }.pickerStyle(.segmented)
            ForEach($draft.layout.filters) { $rule in
                HStack(spacing: 5) {
                    if let ref = rule.reference {
                        Text(ref.title).lineLimit(1).frame(width: 108).help(ref.detail)
                    } else {
                        Picker("Metric", selection: $rule.field) {
                            ForEach(ScanField.allCases.filter { $0 != .signal && $0 != .custom }, id: \.self) { Text($0.rawValue).tag($0) }
                        }.frame(width: 108)
                        .onChange(of: rule.field) {
                            rule.test = rule.field.directional ? .equal : .above
                            rule.threshold = rule.field.directional ? 1 : 0
                        }
                    }
                    if rule.field.study {
                        Picker("Interval", selection: $rule.frame) {
                            ForEach(ScanLayout.available, id: \.self) { Text($0.rawValue).tag($0) }
                        }.frame(width: 67)
                    }
                    if rule.field.directional {
                        Picker("Direction", selection: Binding(get: { rule.test == .magnitude ? 2 : rule.threshold }, set: { value in
                            rule.test = value == 2 ? .magnitude : .equal
                            rule.threshold = value == 2 ? 1 : value
                        })) {
                            ForEach([1.0,0,-1], id: \.self) { value in
                                Text(ScanFilter.direction(value, rule.field)).tag(value)
                            }
                            Text("Either direction").tag(2.0)
                        }
                    } else {
                        Picker("Comparison", selection: $rule.test) {
                            ForEach(ScanFilter.Test.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.frame(width: 99)
                        TextField("Value", value: $rule.threshold, format: .number.precision(.fractionLength(0...6)))
                            .textFieldStyle(.roundedBorder)
                        if rule.test == .outside {
                            Text("–")
                            TextField("Upper", value: $rule.upper, format: .number.precision(.fractionLength(0...6)))
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    Button { draft.layout.filters.removeAll { $0.id == rule.id } } label: {
                        Image(systemName: "minus.circle").iconTarget(22,24)
                    }.buttonStyle(.plain).help("Remove condition")
                }.labelsHidden()
            }
            HStack {
                Button("Add condition", systemImage: "plus") {
                    draft.layout.filters.append(ScanFilter(frame: draft.layout.frame))
                }
                StudyOutputMenu(model: model, label: "Indicator condition") { ref in
                    draft.layout.filters.append(ScanFilter(field: .custom, frame: draft.layout.frame, test: .above,
                                                           threshold: 1, reference: ref))
                }
                Spacer()
                Button("Clear filters") { draft.layout.filters = [] }.disabled(draft.layout.filters.isEmpty)
            }
            Divider()
            Text("Start with an example").fontWeight(.semibold)
            HStack {
                Button("Pullbacks") {
                    draft.layout.any = false
                    draft.layout.filters = [
                        ScanFilter(field: .ema, frame: .hour, test: .above, threshold: 0),
                        ScanFilter(field: .hull, frame: .fourHours, test: .equal, threshold: 1),
                        ScanFilter(field: .rsi, test: .below, threshold: 40),
                        ScanFilter(field: .wave, test: .equal, threshold: 1)
                    ]
                }
                Button("Strong movers") {
                    draft.layout.any = false
                    draft.layout.filters = [ScanFilter(), ScanFilter(field: .relative, test: .above, threshold: 1.5)]
                }
                Button("Reversals") {
                    draft.layout.any = false
                    draft.layout.filters = ScanFilter.reversals
                }
                Button("Aligned") {
                    draft.layout.any = true
                    draft.layout.filters = [ScanField.up, .down].map {
                        ScanFilter(field: $0, test: .above, threshold: Double(min(4, draft.layout.frames.count)))
                    }
                }
            }
            Text("Examples replace the draft conditions. Only fresh rows with all inputs qualify. WaveTrend requires a setup on the last closed bar. WT cross includes every crossover.").foregroundStyle(.secondary)
        }
    }

    private var alerts: some View {
        Group {
            Toggle("Notify when a ticker enters this list", isOn: $draft.notifyEntry)
                .disabled(draft.layout.filters.isEmpty)
            if draft.layout.filters.isEmpty { Text("Add at least one filter to monitor entries.").foregroundStyle(.secondary) }
            Toggle("Notify when trend alignment changes", isOn: $draft.notifyTrend)
            Toggle("Include matches in the menu bar count", isOn: $draft.badge)
            Divider()
            Text("These options keep the list active while Iris runs. The count includes each matching listing once across pinned lists.").foregroundStyle(.secondary)
            Text("The first reading sets a baseline. Each batch produces one notification. Open Alerts for individual candles or to mute delivery.").foregroundStyle(.secondary)
            Text("Only live IBKR and clearly marked Demo feeds can trigger. Delayed snapshots and CSV are for inspection.").foregroundStyle(.secondary)
        }
    }
}
