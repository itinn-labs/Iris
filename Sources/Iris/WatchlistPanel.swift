import SwiftUI

struct WatchlistPanel: View {
    let model: StudioModel
    let accent: Color
    var manage: (() -> Void)?
    private var compact: Bool { manage != nil }
    private var book: Watchlists { model.watchlists }
    private var smart: Workspace? { model.workspaces.first { $0.drawingID == model.smartList && $0.scan != nil } }
    private var list: Watchlist { book.current }
    @Environment(\.colorScheme) private var scheme
    @State private var quotes: [WatchQuote] = []
    @State private var adding = false
    @State private var naming = false
    @State private var renaming = false
    @State private var deleting = false
    @State private var name = ""
    @State private var dropTarget: String?

    private func editName(rename: Bool) {
        renaming = rename
        name = rename ? list.name : ""
        naming = true
    }

    private func close() {
        if compact { book.quickOpen = false }
        else { book.sidebar = false }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let smart {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if smart.matches.isEmpty { Text("No fresh matches").foregroundStyle(.secondary).padding() }
                        ForEach(smart.matches) { row in
                            Button {
                                if model.current.scan != nil && !compact {
                                    model.openScanChart(row.item, frame: smart.scan?.layout.frame ?? .fifteen)
                                } else { model.chooseWatchItem(row.item) }
                                if compact { close() }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(row.item.displaySymbol).bold()
                                        Text(row.status).font(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                        Text(row.values[.price].map(row.item.formatPrice) ?? "—").monospacedDigit()
                                    }
                                    Text(row.reason).font(.caption).foregroundStyle(.secondary)
                                }.foregroundStyle(Color.primary).padding(10).contentShape(Rectangle())
                            }.help(row.reason)
                        }
                    }
                }
            } else if list.symbols.isEmpty {
                empty
            } else {
                columns
                let stores = model.watchStores
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(list.ordered(quotes)) { row in
                                quote(row)
                            }
                        }.padding(.horizontal, 6)
                    }
                    .onChange(of: model.store.instrument.id) { reader.scrollTo(model.store.instrument.id) }
                    .id(list.id)
                }
                // Sample once per second instead of sorting and redrawing every row on every tick.
                .task(id: stores.map(\.requestID)) {
                    while !Task.isCancelled {
                        let now = Date()
                        quotes = stores.map { $0.watchQuote(at: now) }
                        if stores.isEmpty { return }
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    }
                }
            }
            Divider()
            if let smart {
                Button {
                    model.select(smart)
                    if compact { close(); manage?() }
                } label: {
                    Label("Open scanner", systemImage: "tablecells").frame(maxWidth: .infinity, minHeight: 36).contentShape(Rectangle())
                }
            } else if let manage {
                Button {
                    book.sidebar = true
                    close()
                    manage()
                } label: {
                    Label("Manage in Studio", systemImage: "arrow.up.right.square")
                        .frame(maxWidth: .infinity, minHeight: 38).contentShape(Rectangle())
                }
            } else if !list.symbols.isEmpty {
                HStack(spacing: 0) {
                    Button {
                        var name = list.name + " scan", n = 2
                        while !model.canName(name, renaming: false) { name = list.name + " scan " + String(n); n += 1 }
                        model.createScanner(name, items: book.items, list: list.id)
                    } label: {
                        Label("Scan list", systemImage: "tablecells").frame(maxWidth: .infinity, minHeight: 36).contentShape(Rectangle())
                    }.help("Create a scanner that follows this watchlist")
                    Button { model.overviewFromWatchlist() } label: {
                        Label("Create Overview", systemImage: "square.grid.2x2")
                            .frame(maxWidth: .infinity, minHeight: 36).contentShape(Rectangle())
                    }
                    .help("Create an independent Overview with these tickers in manual order")
                }
            }
        }
        .font(.system(size: 12, weight: .medium)).buttonStyle(.plain)
        .foregroundStyle(accent)
        .lineLimit(1)
        .alert(renaming ? "Rename Watchlist" : "New Watchlist", isPresented: $naming) {
            TextField("Watchlist name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button(renaming ? "Rename" : "Create") { book.name(name, rename: renaming) }
                .disabled(!book.canName(name, rename: renaming))
                .keyboardShortcut(.defaultAction)
        }
        .confirmationDialog("Delete “\(list.name)”? Your charts and favorites will stay unchanged.",
                            isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete Watchlist", role: .destructive) { book.deleteCurrent() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(book.lists) { entry in
                    Button { model.smartList = nil; book.select(entry.id) } label: {
                        if smart == nil && entry.id == list.id { Label(entry.name, systemImage: "checkmark") }
                        else { Text(entry.name) }
                    }
                }
                let scans = model.workspaces.filter { $0.scan != nil }
                if !scans.isEmpty {
                    Section("Smart watchlists") {
                        ForEach(scans) { tab in
                            Button { model.smartList = tab.drawingID } label: {
                                Label(tab.name, systemImage: tab === smart ? "checkmark" : "tablecells")
                            }
                        }
                    }
                }
                if !compact {
                    Divider()
                    Button("New Watchlist…", systemImage: "plus") { model.smartList = nil; editName(rename: false) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(smart?.name ?? list.name).font(.system(size: 13, weight: .semibold))
                    Text("\(smart?.matches.count ?? list.symbols.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }.foregroundStyle(Color.primary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .help("Switch watchlists")
            Spacer(minLength: 0)
            Button { model.alerts.present(model.store.instrument, nil, false) } label: {
                Image(systemName: model.alerts.unread ? "bell.badge.fill" : "bell").iconTarget(26, 26)
            }
            .accessibilityLabel("Manage alerts").help("Manage alerts · Right-click any ticker to add an alert")
            if !compact && smart == nil {
                Button { adding = true } label: { Image(systemName: "plus").iconTarget(26, 26) }
                    .accessibilityLabel("Add tickers to watchlist").help("Search or add favorites")
                    .popover(isPresented: $adding) {
                        WatchlistPicker(model: model).id(list.id)
                    }
                Menu {
                    Button("Add \(model.store.instrument.symbol)", systemImage: "plus") { book.add([model.store.instrument]) }
                        .disabled(list.symbols.contains(model.store.instrument.id))
                    Button("Import Favorites", systemImage: "star") { book.importFavorites() }
                        .disabled(model.settings.favorites.allSatisfy(list.symbols.contains))
                    if model.current.overview != nil {
                        Button("Import Overview", systemImage: "square.grid.2x2") {
                            book.add(model.current.panes.map { $0.store.instrument })
                        }
                    }
                    let paid = model.watchStores.filter { $0.provider == .marketData }
                    if !paid.isEmpty {
                        let cost = paid.count * (model.providers.refresh.hybrid ? 2 : 1)
                        Button("Refresh MarketData.app · Up to \(cost) credits", systemImage: "arrow.clockwise") {
                            Task { await model.marketRefresh.run(paid, providers: model.providers, manual: true) }
                        }.disabled(model.marketRefresh.busy || !model.providers.hasKey)
                    }
                    Divider()
                    Button("New Watchlist…") { editName(rename: false) }
                    Button("Rename Watchlist…") { editName(rename: true) }
                    Button("Delete Watchlist…", role: .destructive) { deleting = true }
                } label: { Image(systemName: "ellipsis.circle").iconTarget(26, 26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Watchlist options").help("Import, rename or delete watchlists")
            }
            Button(action: close) { Image(systemName: "xmark").iconTarget(26, 26) }
                .accessibilityLabel("Close watchlists").help("Close watchlists")
                .keyboardShortcut(compact ? .cancelAction : nil)
        }
        .foregroundStyle(Color.secondary)
        .padding(.leading, 14).padding(.trailing, 7).frame(height: 40)
    }

    private var empty: some View {
        VStack(spacing: 9) {
            Image(systemName: "list.bullet").font(.title2)
            Text("No tickers yet").font(.headline).foregroundStyle(Color.primary)
            if !model.settings.favorites.isEmpty {
                Button("Import Favorites") { book.importFavorites() }.buttonStyle(.bordered)
            } else {
                Button("Add \(model.store.instrument.symbol)") { book.add([model.store.instrument]) }
                    .buttonStyle(.bordered)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var columns: some View {
        HStack(spacing: 3) {
            Button { book.sort(by: nil) } label: {
                Text("Symbol").frame(maxWidth: .infinity, minHeight: 26, alignment: .leading).contentShape(Rectangle())
            }
            .help("Restore manual order, then drag tickers to reorder")
            ForEach(Watchlist.Sort.allCases, id: \.self) { column in
                Button { book.sort(by: column) } label: {
                    HStack(spacing: 2) {
                        if column == list.sort {
                            Image(systemName: list.ascending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                        }
                        Text(column.rawValue)
                    }
                    .foregroundStyle(column == list.sort ? accent : Color.secondary)
                    .frame(width: width(column), height: 26, alignment: .trailing).contentShape(Rectangle())
                }.help("Sort by \(column.rawValue) · descending, ascending, manual")
            }
        }
        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.secondary)
        .padding(.horizontal, 14)
    }

    private func width(_ column: Watchlist.Sort) -> CGFloat {
        switch column {
        case .price: compact ? 93 : 69
        case .change: compact ? 84 : 62
        case .volume: compact ? 82 : 58
        }
    }

    @ViewBuilder private func alertActions(_ row: WatchQuote) -> some View {
        Button("Add Alert…", systemImage: "bell.badge") { model.alerts.present(row.instrument, nil, true) }
        Button("Manage Alerts…", systemImage: "bell") { model.alerts.present(row.instrument, nil, false) }
    }

    @ViewBuilder private func removeAction(_ row: WatchQuote) -> some View {
        alertActions(row)
        Divider()
        Button("Remove \(row.instrument.symbol) from Watchlist", systemImage: "minus.circle") { book.remove(row.id) }
    }

    @ViewBuilder private func quote(_ row: WatchQuote) -> some View {
        let active = row.id == model.store.instrument.id
        let color = Ink.movement(row.change ?? 0, dark: scheme == .dark)
        let change = row.change.map { ($0 > 0 ? "+" : $0 < 0 ? "−" : "") + priceText(abs($0)) + "%" } ?? "—"
        let button = Button {
            if compact { close() }
            if !compact, let scan = model.current.scan {
                model.openScanChart(row.instrument, frame: scan.layout.frame)
            } else { model.chooseWatchItem(row.instrument) }
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 3) {
                    Text(row.instrument.displaySymbol).fontWeight(.bold).frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.price.map(row.instrument.formatPrice) ?? "—").frame(width: width(.price), alignment: .trailing)
                    Text(change).foregroundStyle(row.change == nil ? Color.secondary : color)
                        .frame(width: width(.change), alignment: .trailing)
                    Text(row.volume.map(volumeText) ?? "—").foregroundStyle(.secondary)
                        .frame(width: width(.volume), alignment: .trailing)
                }.monospacedDigit().minimumScaleFactor(0.78)
                HStack(spacing: 5) {
                    Circle().fill(row.status == "Live" ? Color.green : row.status.contains("Stale") ? .orange : .secondary)
                        .frame(width: 5, height: 5)
                    if !model.alerts.active(for: row.id).isEmpty {
                        Image(systemName: "bell.fill").foregroundStyle(accent)
                            .accessibilityLabel("Alert enabled")
                    }
                    Text(row.instrument.listing)
                    Text("·")
                    Text(row.status == "Simulated data" ? "Demo" : String(row.status.trimmingPrefix("MarketData.app · ")))
                    Spacer(minLength: 0)
                    if row.closes.count > 1 {
                        Sparkline(points: row.closes)
                            .stroke(color, style: StrokeStyle(lineWidth: 1.25, lineJoin: .round))
                            .frame(width: compact ? 152 : 98, height: 13)
                    }
                }.font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).frame(height: compact ? 44 : 47)
            .background(active ? accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .foregroundStyle(Color.primary)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help("\(row.instrument.name) · \(row.instrument.listing)\n\(row.status) · Volume and trend from the latest loaded session")
        if compact {
            button.contextMenu { alertActions(row) }
        } else if list.sort != nil {
            button.contextMenu {
                Button("Restore Manual Order") { book.sort(by: nil) }
                removeAction(row)
            }
        } else {
            button
                .contextMenu {
                    if let index = list.symbols.firstIndex(of: row.id) {
                        Button("Move Up", systemImage: "arrow.up") { book.move(row.id, to: index - 1) }.disabled(index == 0)
                        Button("Move Down", systemImage: "arrow.down") { book.move(row.id, to: index + 1) }
                            .disabled(index == list.symbols.count - 1)
                    }
                    removeAction(row)
                }
                .draggable(list.id.uuidString + "/" + row.id)
                .dropDestination(for: String.self) { values, _ in
                    guard list.sort == nil, let index = list.symbols.firstIndex(of: row.id),
                          let source = list.symbols.first(where: { values.first == list.id.uuidString + "/" + $0 }) else { return false }
                    book.move(source, to: index)
                    return true
                } isTargeted: { dropTarget = $0 ? row.id : nil }
                .overlay {
                    if dropTarget == row.id {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(accent, lineWidth: 1.5).allowsHitTesting(false)
                    }
                }
        }
    }
}

private struct Sparkline: Shape {
    let points: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let low = points.min(), let high = points.max(), points.count > 1 else { return path }
        for (index, price) in points.enumerated() {
            let x = rect.width * Double(index) / Double(points.count - 1)
            let y = high == low ? rect.midY : rect.height * (high - price) / (high - low)
            let point = CGPoint(x: x, y: y)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

private struct WatchlistPicker: View {
    let model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var picks: [Instrument] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add to \(model.watchlists.current.name)").font(.headline)
            SymbolPicker(store: model.store, settings: model.settings, picks: $picks,
                         excluded: Set(model.watchlists.current.symbols)) { dismiss() }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(picks.count == 1 ? "Add ticker" : "Add \(picks.count) tickers") {
                    model.watchlists.add(picks)
                    dismiss()
                }.disabled(picks.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.buttonStyle(.automatic).padding(18).frame(width: 420)
    }
}
