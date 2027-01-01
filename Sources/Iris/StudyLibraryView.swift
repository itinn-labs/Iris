import SwiftUI

struct StudyOutputMenu: View {
    let model: StudioModel
    let label: String
    var signals = false
    let choose: (StudyReference) -> Void

    var body: some View {
        Menu(label) {
            Section("On charts") {
                ForEach(model.workspaces, id: \.name) { tab in
                    let studies = (tab.panes + tab.windows).flatMap { pane in
                        pane.store.presets.current.studies.map { $0.pinned(to: pane.store.chartHours) }
                    }
                    if !studies.isEmpty { Menu(tab.name) { choices(studies) } }
                }
            }
            Section("Installed") { choices(model.library.shelf.installed) }
            Section("Built-in") { choices(model.store.presets.current.libraryDefaults) }
        }
    }

    private func choices(_ studies: [StudyInstance]) -> some View {
        ForEach(studies.indices, id: \.self) { i in
            let instance = studies[i]
            let outputs = instance.references.filter { !signals || $0.signal }
            if !outputs.isEmpty {
                let session = instance.session == .chart ? "" : " · " + instance.session.rawValue
                Menu(instance.title + " · v\(instance.program?.version ?? 0)" + session) {
                    ForEach(outputs) { ref in
                        Button(ref.output) {
                            var copy = ref
                            copy.instance.id = UUID()
                            choose(copy)
                        }.disabled(ref.withdrawn)
                    }
                }
            }
        }
    }
}

struct StudyLibraryView: View {
    @Bindable var presets: ChartPresets
    let shelf: StudyShelf
    let model: StudioModel?
    let compact: Bool
    let instrument: Instrument
    let interval: Interval
    let chartHours: TradingHours
    let overview: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var nativeEditor: NativeIndicator?

    enum SectionName: String, CaseIterable {
        case chart = "On This Chart"
        case builtIn = "Built-in"
        case favorites = "Favorites"
        case installed = "Installed"
        case mine = "My Indicators"
        case discover = "Discover"
    }
    @State var section = SectionName.chart
    @State private var search = ""
    @State var expanded: UUID?
    @State private var removal: StudyInstance?
    @State private var message = ""
    @State private var source: String?
    @State private var previewOnly = false

    private var entries: [StudyInstance] {
        let builtIn = presets.current.libraryDefaults
        let installed = shelf.installed
        let discover = shelf.available.map { StudyInstance(source: $0.source, managed: true) }
        let list: [StudyInstance]
        switch section {
        case .chart: list = presets.current.studies
        case .builtIn: list = builtIn
        case .mine: list = installed.filter { !$0.managed }
        case .installed: list = installed.filter(\.managed)
        case .discover: list = discover
        case .favorites:
            let missing = discover.filter { shelf.state.selected[$0.libraryKey] == nil }
            list = (builtIn + installed + missing).filter { shelf.state.favorites.contains($0.libraryKey) }
        }
        return list.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
    }

    private var nativeItems: [NativeIndicator] {
        NativeIndicator.allCases.filter { item in
            if !search.isEmpty && !item.title.localizedCaseInsensitiveContains(search) { return false }
            if instrument.isForex && (item == .volume || item == .vwap) { return false }
            switch section {
            case .chart: return presets.current.contains(item)
            case .builtIn: return item != .rsi
            case .favorites: return item != .rsi && shelf.state.favorites.contains("native." + item.rawValue)
            default: return false
            }
        }
    }

    var body: some View {
        let width: CGFloat = compact ? 416 : 520
        if let source {
            VStack(alignment: .leading, spacing: 12) {
                StudyEditor(shelf: shelf, text: source, readOnly: previewOnly) { saved in
                    self.source = nil
                    if saved {
                        section = .mine
                        search = ""
                        message = "Saved on this Mac. Existing charts keep their version."
                    }
                }
            }.padding(16).fittingPanel(width: width)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(overview ? "Indicators · All charts" : "Indicator Library").font(.headline)
                    Spacer()
                    Button("New script") { edit(Studies.channel, copy: true) }
                    Button("Import…") { readFile() }
                    Button("Done") { dismiss() }.controlSize(.small)
                }
                HStack {
                    Picker("Collection", selection: $section) {
                        ForEach(SectionName.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 149)
                    TextField("Search \(section.rawValue)", text: $search).textFieldStyle(.roundedBorder)
                    if section == .chart {
                        Button("Add", systemImage: "plus") { section = .builtIn }.buttonStyle(.borderedProminent)
                    } else {
                        Button("On This Chart") { section = .chart }
                    }
                }.onChange(of: section) {
                    search = ""
                    message = ""
                }
                Divider()
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) { content }.id(section)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 2)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: min(600, max(240, (NSScreen.main?.visibleFrame.height ?? 900) - 226)))
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: section) { _, section in
                        if section != .chart || (expanded == nil && nativeEditor == nil) { reader.scrollTo(section, anchor: .top) }
                    }
                    .onChange(of: expanded) { _, id in
                        if let id { reader.scrollTo(id, anchor: .top) }
                    }
                    .onChange(of: nativeEditor) { _, item in
                        if let item { reader.scrollTo(item, anchor: .top) }
                    }
                }
            }
            .lineLimit(nil).padding(16).frame(width: width)
            .onHover { if $0 { CandlePlot.releasePointer() } }
        }
    }

    @ViewBuilder private var content: some View {
        if section == .discover {
            HStack {
                Text(
                    shelf.state.catalog == nil
                        ? "Included examples · Works offline"
                        : "Verified catalog · Revision \(shelf.state.catalog?.revision ?? 0)")
                Spacer()
                if let encoded = Bundle.main.object(forInfoDictionaryKey: "IrisCatalogKey") as? String,
                   let key = Data(base64Encoded: encoded), key.count == 32 {
                    Button("Load catalog…") { readFile(catalogKey: key) }.buttonStyle(.borderless)
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
        if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary) }
        let items = entries
        let native = nativeItems
        if items.isEmpty && native.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "books.vertical").font(.title2).foregroundStyle(.secondary)
                Text(search.isEmpty ? "No indicators here yet" : "No results").font(.headline)
                HStack {
                    Button("Browse built-ins") { section = .builtIn; search = "" }
                    Button("Discover") { section = .discover; search = "" }
                }
            }.frame(maxWidth: .infinity).padding(.vertical, 28)
        } else if section == .chart {
            chartItems(items, native: native)
        } else {
            ForEach(native, id: \.self) { item in
                Divider()
                nativePackage(item)
            }
            ForEach(items.indices, id: \.self) { i in
                Divider()
                packageRow(items[i])
            }
        }
        if instrument.isForex && (section == .builtIn || section == .chart) {
            Text("Forex midpoint candles have no traded volume or VWAP.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Divider()
        if section == .chart {
            IndicatorPresets(presets: presets)
        }
        Text("Scans and alerts keep independent copies of their settings.")
            .font(.caption).foregroundStyle(.secondary)
            .confirmationDialog(
                "Remove from your library?",
                isPresented: Binding(
                    get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal
            ) { entry in
                Button("Remove \(entry.name)", role: .destructive) { shelf.remove(entry.libraryKey) }
                Button("Cancel", role: .cancel) {}
            } message: { entry in
                Text(dependencies(entry))
            }
    }

    private func dependencies(_ entry: StudyInstance) -> String {
        func matches(_ s: StudyInstance) -> Bool { s.libraryKey == entry.libraryKey }
        func uses(_ scan: ScanLayout) -> Bool { scan.references.contains { matches($0.instance) } }
        let tabs = model?.workspaces ?? []
        let charts = tabs.filter {
            ($0.panes + $0.windows).contains { $0.store.presets.current.studies.contains(where: matches) }
        }
        let saved = presets.saved.filter { $0.value.studies.contains(where: matches) }
        let alerts = model?.alerts.rules.filter { $0.signal?.reference.map { matches($0.instance) } == true } ?? []
        let scans =
            tabs.filter { $0.scan.map { uses($0.layout) } == true }.map(\.name)
            + (model?.scanPresets.filter { uses($0.layout) }.map(\.name) ?? [])
        let names = charts.map(\.name) + saved.keys.sorted() + scans + alerts.map(\.symbol)
        let detail = names.isEmpty ? "" : "\nPinned copies stay active in " + names.joined(separator: ", ") + "."
        return "Removes all library versions from this Mac. Export personal work first.\(detail)"
    }

    @ViewBuilder private func chartItems(_ items: [StudyInstance], native: [NativeIndicator]) -> some View {
        let overlays = items.filter { !$0.inPane }
        let fixed = native.filter { $0.pane == nil }
        if !overlays.isEmpty || !fixed.isEmpty {
            Text("Price chart").font(.headline)
            ForEach(fixed, id: \.self) { item in
                Divider()
                nativeRow(item).id(item)
            }
            ForEach(overlays) { entry in
                Divider()
                chartRow(entry).id(entry.id)
            }
        }
        if items.contains(where: \.inPane) || native.contains(where: { $0.pane != nil }) {
            Text("Panes").font(.headline)
            ForEach(presets.current.chartPanes, id: \.self) { pane in
                if case .study(let id) = pane, let entry = items.first(where: { $0.id == id }) {
                    Divider()
                    chartRow(entry).id(entry.id)
                } else if let item = native.first(where: { $0.pane == pane }) {
                    Divider()
                    nativeRow(item).id(item)
                }
            }
        }
    }

    private func nativePackage(_ item: NativeIndicator) -> some View {
        let key = "native." + item.rawValue
        let visible = presets.current[keyPath: item.enabled]
        return HStack {
            favoriteButton(key)
            nativeHeading(item)
            Spacer()
            Button(visible ? "Configure" : presets.current.contains(item) ? "Show" : "Add") {
                if !visible { presets.current.setVisible(item, true) }
                expanded = nil
                nativeEditor = item
                section = .chart
                search = ""
            }
        }
    }

    private func nativeHeading(_ item: NativeIndicator) -> some View {
        let current = presets.current
        let detail: String
        switch item {
        case .sessions: detail = instrument.isForex ? "Trading day" : "Trading day and market hours"
        case .highLow: detail = interval.weeklyLevels ? "High and low by period" : "Daily high and low"
        case .volume: detail = "Height \(current.volumeSettings.heightPercent(compact: compact))% · Overlay"
        case .ribbon: detail = current.averages.filter(\.enabled).map(\.title).joined(separator: " · ")
        case .hull: detail = "HMA \(current.hullSettings.length) · \(current.hullSettings.source.rawValue)"
        case .vwap: detail = "Volume-weighted average price"
        case .rsi: detail = "\(current.settings.source.rawValue) · \(current.settings.lower) / \(current.settings.upper)"
        case .wave: detail = "\(current.wave.channel) · \(current.wave.average) · \(current.wave.signal) · ±\(current.wave.threshold)"
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text(item == .rsi ? "RSI \(current.settings.length)" : item.title).fontWeight(.medium)
            Text(detail.isEmpty ? "Configure averages" : detail).foregroundStyle(.secondary).font(.caption).lineLimit(1)
        }
    }

    private func nativeRow(_ item: NativeIndicator) -> some View {
        let visible = presets.current[keyPath: item.enabled]
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                disclosure(item.title, open: nativeEditor == item) {
                    expanded = nil
                    nativeEditor = nativeEditor == item ? nil : item
                } label: { nativeHeading(item) }
                if let pane = item.pane { paneButtons(pane) }
                visibilityButton(visible) { presets.current.setVisible(item, !visible) }
                Menu {
                    if item == .rsi {
                        Button("Duplicate") {
                            if let copy = presets.current.libraryDefaults.first(where: \.isRSI) { add(copy) }
                        }
                    }
                    if let pane = item.pane { paneMenu(pane) }
                    Button("Remove from chart") {
                        if nativeEditor == item { nativeEditor = nil }
                        presets.current.remove(item)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").iconTarget()
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Manage \(item.title)")
            }.buttonStyle(.plain)
            if nativeEditor == item {
                NativeIndicatorSettings(item: item, presets: presets, instrument: instrument, interval: interval,
                                        chartHours: chartHours, compact: compact)
            }
        }
    }

    private func disclosure(_ title: String, open: Bool, action: @escaping () -> Void,
                            @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 13)
                label()
                Spacer()
            }.contentShape(Rectangle())
        }.help("Configure \(title)")
    }

    private func visibilityButton(_ visible: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: visible ? "eye" : "eye.slash").iconTarget()
        }.help(visible ? "Hide indicator" : "Show indicator")
    }

    @ViewBuilder private func paneButtons(_ pane: OscillatorPane) -> some View {
        if presets.current.chartPanes.count > 1 {
            HStack(spacing: 0) {
                Button { presets.current.movePane(pane, by: -1) } label: {
                    Image(systemName: "arrow.up").iconTarget()
                }.disabled(presets.current.chartPanes.first == pane).help("Move pane up").accessibilityLabel("Move pane up")
                Button { presets.current.movePane(pane, by: 1) } label: {
                    Image(systemName: "arrow.down").iconTarget()
                }.disabled(presets.current.chartPanes.last == pane).help("Move pane down").accessibilityLabel("Move pane down")
            }
        }
    }

    @ViewBuilder private func paneMenu(_ pane: OscillatorPane) -> some View {
        Button("Move up") { presets.current.movePane(pane, by: -1) }.disabled(presets.current.chartPanes.first == pane)
        Button("Move down") { presets.current.movePane(pane, by: 1) }.disabled(presets.current.chartPanes.last == pane)
    }

    private func chartRow(_ entry: StudyInstance) -> some View {
        let id = entry.id
        let binding = Binding(
            get: { presets.current.studies.first { $0.id == id } ?? entry },
            set: { value in
                if let i = presets.current.studies.firstIndex(where: { $0.id == id }) {
                    presets.current.studies[i] = value
                }
            })
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                disclosure(entry.name, open: expanded == id) {
                    nativeEditor = nil
                    expanded = expanded == id ? nil : id
                } label: { heading(entry) }
                if entry.inPane { paneButtons(.study(id)) }
                visibilityButton(entry.enabled) { binding.wrappedValue.enabled.toggle() }
                Menu {
                    Button("Duplicate") { add(entry) }
                    if entry.inPane {
                        paneMenu(.study(id))
                    } else {
                        let overlays = presets.current.studies.filter { !$0.inPane }
                        Button("Move up") { moveOverlay(id, -1) }.disabled(overlays.first?.id == id)
                        Button("Move down") { moveOverlay(id, 1) }.disabled(overlays.last?.id == id)
                    }
                    Button("Make editable copy") { edit(entry.source, copy: true) }
                    versions(entry) { binding.wrappedValue = try entry.adopting($0) }
                    Divider()
                    Button("Remove from chart") {
                        presets.current.studies.removeAll { $0.id == id }
                        presets.current.paneOrder.removeAll { $0 == .study(id) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").iconTarget()
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Manage this instance")
            }.buttonStyle(.plain)
            if shelf.state.withdrawn.contains(entry.source) && entry.managed {
                Text("Withdrawn by publisher. Choose another version.").foregroundStyle(.orange)
            } else if expanded == id, let program = entry.program {
                StudySettings(
                    instance: binding, program: program, intervals: model?.settings.timeframes ?? ScanLayout.available
                )
                .id(id)
            }
        }
    }

    private func moveOverlay(_ id: UUID, _ offset: Int) {
        let studies = presets.current.studies
        let indices = studies.indices.filter { !studies[$0].inPane }
        guard let i = indices.firstIndex(where: { studies[$0].id == id }), indices.indices.contains(i + offset) else { return }
        presets.current.studies.swapAt(indices[i], indices[i + offset])
    }

    private func favoriteButton(_ key: String) -> some View {
        let favorite = shelf.state.favorites.contains(key)
        return Button {
            shelf.favorite(key)
        } label: {
            Image(systemName: favorite ? "star.fill" : "star").iconTarget()
                .foregroundStyle(favorite ? Color.orange : Color.secondary)
        }.buttonStyle(.plain).help(favorite ? "Remove favorite" : "Favorite")
    }

    private func heading(_ entry: StudyInstance) -> some View {
        let origin = entry.managed ? "Catalog" : entry.libraryKey.hasPrefix("builtin.") ? "Built-in" : "Personal"
        return VStack(alignment: .leading, spacing: 2) {
            Text(section == .chart ? entry.title : entry.name).fontWeight(.medium).lineLimit(1)
            let bands = entry.isRSI ? " · \(entry.rsiSettings.lower) / \(entry.rsiSettings.upper)" : ""
            Text("\(origin) · v\(entry.program?.version ?? 0)" + bands).foregroundStyle(.secondary).font(.caption)
        }
    }

    private func packageRow(_ entry: StudyInstance) -> some View {
        let key = entry.libraryKey
        let selected = shelf.state.selected[key]
        let installed = !entry.managed || selected == entry.program?.version
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                favoriteButton(key)
                heading(entry)
                Spacer()
                Button(installed ? "Add" : selected == nil ? "Install" : "Switch") {
                    if installed { add(entry) } else { install(entry.source, managed: true) }
                }
                Menu {
                    Button("Preview and inspect") {
                        previewOnly = true
                        source = entry.source
                    }
                    Button("Make editable copy") { edit(entry.source, copy: true) }
                    if key.hasPrefix("mine.") {
                        Button("Edit as new version") { edit(entry.source, copy: false) }
                        Button("Export…") { export(entry) }
                    }
                    if selected != nil {
                        versions(entry) { install($0, managed: entry.managed) }
                        Divider()
                        Button("Remove from library…") { removal = entry }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").iconTarget()
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Preview and manage versions")
            }
            if section == .discover, let item = shelf.available.first(where: { $0.source == entry.source }) {
                Text("\(item.author) · \(item.license) · \(item.notes)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func versions(_ entry: StudyInstance, apply: @escaping (String) throws -> Void) -> some View {
        if entry.source == Studies.rsiV1 {
            Button("Use version 2 · Editable levels") {
                do { try apply(Studies.rsi) } catch { message = error.localizedDescription }
            }
        }
        ForEach(shelf.state.versions[entry.libraryKey] ?? [], id: \.self) { source in
            if entry.source != source, let v = try? StudyProgram.compile(source).version {
                Button("Use version \(v)") {
                    do { try apply(source) } catch { message = error.localizedDescription }
                }
            }
        }
    }

    private func add(_ entry: StudyInstance) {
        var next = entry
        next.id = UUID()
        next.enabled = true
        presets.current.studies.append(next)
        section = .chart
        search = ""
        nativeEditor = nil
        expanded = next.id
    }

    private func install(_ text: String, managed: Bool) {
        do {
            try shelf.install(text, managed: managed)
            message = "Selected version saved locally."
        } catch {
            message = error.localizedDescription
        }
    }

    private func edit(_ text: String, copy: Bool) {
        guard let p = try? StudyProgram.compile(text) else { return }
        let id = copy ? "my" + UUID().uuidString.prefix(8) : p.id
        let latest = shelf.state.versions["mine." + id]?.compactMap { try? StudyProgram.compile($0).version }.max() ?? 0
        let title = copy ? String(("My " + p.title).prefix(80)) : p.title
        source =
            "iris 1 \(id) \(latest + 1) \(title)\n" + text.split(separator: "\n", maxSplits: 1).dropFirst().joined()
        previewOnly = false
    }

    private func export(_ entry: StudyInstance) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (entry.program?.id ?? "study") + ".iris"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try entry.source.write(to: url, atomically: true, encoding: .utf8) } catch {
            message = error.localizedDescription
        }
    }

    private func readFile(catalogKey: Data? = nil) {
        let catalog = catalogKey != nil
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.message = catalog ? "Choose a signed Iris catalog" : "Choose an .iris indicator to review"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: catalog ? 1_048_577 : 32769) ?? Data()
            if let key = catalogKey {
                Task {
                    do {
                        try await shelf.refresh(data, key: key)
                        message = "Verified catalog loaded."
                    } catch {
                        message = error.localizedDescription
                    }
                }
            } else {
                guard data.count <= 32768, let text = String(data: data, encoding: .utf8) else {
                    throw StudyError("Use UTF-8 text up to 32 KB.")
                }
                previewOnly = false
                source = text
            }
        } catch { message = error.localizedDescription }
    }
}

private struct StudySettings: View {
    @Binding var instance: StudyInstance
    let program: StudyProgram
    let intervals: [Interval]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(instance.editableInputs) { input in
                let value = Binding(
                    get: { instance.parameters[input.id] ?? input.initial },
                    set: { instance.setInput(input, to: $0) })
                if input.toggle {
                    Toggle(
                        input.id,
                        isOn: Binding(
                            get: { value.wrappedValue == 1 },
                            set: { value.wrappedValue = $0 ? 1 : 0 }))
                } else {
                    HStack {
                        Text(inputName(input.id))
                        Spacer()
                        Text("\(input.low.formatted())–\(input.high.formatted())").font(.caption).foregroundStyle(
                            .secondary)
                        TextField(
                            inputName(input.id), value: value, format: .number.grouping(.never).precision(.fractionLength(0...8))
                        )
                        .textFieldStyle(.roundedBorder).frame(width: 84)
                        Stepper(
                            inputName(input.id), value: value, in: input.low...input.high,
                            step: input.whole || input.initial.rounded() == input.initial ? 1 : 0.01
                        ).labelsHidden()
                    }
                }
            }
            HStack {
                Picker("Session", selection: $instance.session) {
                    ForEach(SessionChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker(
                    "View",
                    selection: Binding(
                        get: { instance.placement ?? program.placement }, set: { instance.placement = $0 })
                ) {
                    Text("On price").tag(StudyProgram.Placement.overlay)
                    Text("Pane").tag(StudyProgram.Placement.pane)
                }
            }
            HStack {
                Picker("Show on", selection: $instance.visibility) {
                    Text("All intervals").tag(Interval?.none)
                    ForEach(intervals, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }
                if Studies.builtIn(instance.source) {
                    Picker(
                        "Source",
                        selection: Binding(get: { instance.priceSource ?? .close }, set: { instance.priceSource = $0 })
                    ) {
                        ForEach(PriceSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
            }
            if instance.isRSI {
                rsiStyle
            } else {
                ForEach(program.outputs.indices, id: \.self) { i in
                    let output = program.outputs[i]
                    if output.kind != .flag {
                        style(output.id, name: output.id.prefix(1).uppercased() + output.id.dropFirst(),
                              index: i, line: output.kind == .line)
                    }
                }
            }
        }.controlSize(.small).padding(10).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    private func inputName(_ key: String) -> String {
        if instance.isRSI {
            switch key {
            case "length": return "RSI length"
            case "smoothing": return "EMA length"
            case "upperLevel": return "Overbought level"
            case "lowerLevel": return "Oversold level"
            default: break
            }
        }
        return key.prefix(1).uppercased() + key.dropFirst()
    }

    @ViewBuilder private var rsiStyle: some View {
        let rsi = instance.rsiSettings
        let pane = (instance.placement ?? program.placement) == .pane
        Divider()
        style("strength", name: "RSI line", line: true)
        style("signal", name: "EMA of RSI", line: true)
        style("upper", name: "Upper band · \(rsi.upper)")
        if pane || instance.source == Studies.rsi { style("middle", name: "Middle band · 50") }
        style("lower", name: "Lower band · \(rsi.lower)")
        if pane {
            Divider()
            style("background", name: "Background between bands")
            style("highFill", name: "Overbought gradient")
            style("lowFill", name: "Oversold gradient")
        }
        Divider()
        style("overbought", name: "Dot on crossing above \(rsi.upper)")
        style("oversold", name: "Dot on crossing below \(rsi.lower)")
        Text("Dots mark confirmed crosses. Hiding them keeps your alerts active.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func style(_ key: String, name: String, index: Int = 0, line: Bool = false) -> some View {
        HStack {
            Toggle(name, isOn: Binding(
                get: { !instance.hidden.contains(key) },
                set: { shown in
                    if shown { instance.hidden.remove(key) } else { instance.hidden.insert(key) }
                }))
            Spacer()
            if line {
                Toggle("Dashed", isOn: Binding(
                    get: { instance.dashed?.contains(key) == true },
                    set: { dashed in
                        var keys = instance.dashed ?? []
                        if dashed { keys.insert(key) } else { keys.remove(key) }
                        instance.dashed = keys
                    }))
            }
            LineColor(color: Binding(get: { instance.color(key, at: index, dark: scheme == .dark) }, set: { instance.colors[key] = $0 }),
                      name: name)
        }
    }
}

private struct StudyEditor: View {
    let shelf: StudyShelf
    @State var text: String
    let readOnly: Bool
    let finish: (Bool) -> Void
    @State private var preview: StudyResult?
    @State private var error = ""
    @State private var work: Task<Void, Never>?

    var body: some View {
        HStack {
            Button("Back") { finish(false) }
            Spacer()
            Text(readOnly ? "Source and preview" : "Personal indicator").font(.headline)
            Spacer()
            if !readOnly {
                Button("Save") {
                    do {
                        try shelf.install(text, managed: false)
                        finish(true)
                    } catch {
                        self.error = error.localizedDescription
                    }
                }.disabled(preview == nil)
            }
        }
        TextEditor(text: $text).font(.system(.callout, design: .monospaced))
            .frame(height: 214).disabled(readOnly)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.quaternary))
            .onDisappear { cancel() }
            .onChange(of: text) {
                cancel()
                preview = nil
                error = ""
            }
        HStack {
            Button(work == nil ? "Validate & preview" : "Cancel") { if work == nil { run() } else { cancel() } }
                .keyboardShortcut(.return, modifiers: .command)
            if work != nil { ProgressView().controlSize(.small) }
            Spacer()
            Text("1,200 synthetic candles").font(.caption).foregroundStyle(.secondary)
        }
        if !error.isEmpty { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
        if let preview {
            ForEach(preview.values.keys.sorted(), id: \.self) { key in
                let series = preview.values[key] ?? []
                HStack {
                    Text(key).frame(maxWidth: 130, alignment: .leading).lineLimit(1)
                    Canvas { context, size in
                        let tail = Array(series.suffix(120))
                        let values = tail.compactMap { $0 }
                        guard let lo = values.min(), let hi = values.max() else { return }
                        var path = Path()
                        var start = true
                        for (i, v) in tail.enumerated() {
                            guard let v else {
                                start = true
                                continue
                            }
                            let p = CGPoint(
                                x: Double(i) * size.width / 119,
                                y: 1 + (hi - v) * (size.height - 2) / max(1e-10, hi - lo))
                            if start { path.move(to: p) } else { path.addLine(to: p) }
                            start = false
                        }
                        context.stroke(path, with: .color(.accentColor), lineWidth: 1.3)
                    }.frame(height: 26)
                    Text(preview.latest(key).map { priceText($0) } ?? "Unavailable").monospacedDigit()
                }
                Text(
                    "\(series.prefix(while: { $0 == nil }).count) warm-up · \(series.compactMap { $0 }.count) available"
                )
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func cancel() {
        work?.cancel()
        work = nil
    }

    private func run() {
        let input = text
        error = ""
        work = Task {
            let job = Task.detached { try StudyCatalog.preview(input) }
            let result = await withTaskCancellationHandler {
                await job.result
            } onCancel: {
                job.cancel()
            }
            guard !Task.isCancelled else { return }
            work = nil
            switch result {
            case .success(let value): preview = value
            case .failure(let cause): error = cause.localizedDescription
            }
        }
    }
}
