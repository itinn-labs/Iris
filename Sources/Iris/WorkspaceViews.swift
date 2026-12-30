import SwiftUI

struct WorkspaceBar: View {
    let model: StudioModel
    let accent: Color
    @State private var naming = false
    @State private var creating = false
    @State private var deleting = false
    @State private var name = ""
    @State private var tabFrames: [Workspace.ID: CGRect] = [:]
    @GestureState private var drag: (id: Workspace.ID, location: CGPoint)?

    private func destination(at point: CGPoint) -> Int? {
        model.workspaces.firstIndex { tabFrames[$0.id]?.insetBy(dx: -1.5, dy: -6).contains(point) == true }
    }

    @ViewBuilder private func tabActions(_ workspace: Workspace) -> some View {
        if let index = model.workspaces.firstIndex(where: { $0 === workspace }) {
            Button("Duplicate Tab", systemImage: "plus.square.on.square") { model.duplicate(workspace) }
            Button("Move Tab Left", systemImage: "arrow.left") { model.move(workspace, to: index - 1) }
                .disabled(index == 0)
            Button("Move Tab Right", systemImage: "arrow.right") { model.move(workspace, to: index + 1) }
                .disabled(index == model.workspaces.count - 1)
        }
    }

    private func tab(_ workspace: Workspace) -> some View {
        let active = workspace === model.current
        return Button { model.select(workspace) } label: {
            HStack(spacing: 5) {
                if workspace.scan != nil { Image(systemName: "tablecells").font(.caption) }
                if workspace.overview != nil { Image(systemName: "square.grid.3x3").font(.caption) }
                Text(workspace.name).lineLimit(1).fontWeight(active ? .semibold : .medium)
            }
                .foregroundStyle(active ? accent : Color.secondary)
                .padding(.horizontal, 12).frame(height: 26)
                .background(active ? accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(active ? .isSelected : [])
        .help("Drag to reorder or right-click for tab options")
        .contextMenu { tabActions(workspace) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("workspaceTabs")) } action: {
            tabFrames[workspace.id] = $0
        }
        .onDisappear { tabFrames[workspace.id] = nil }
        .opacity(drag?.id == workspace.id ? 0.5 : 1)
        .overlay {
            if let drag, let index = destination(at: drag.location), model.workspaces[index] === workspace,
               let source = model.workspaces.firstIndex(where: { $0.id == drag.id }), source != index {
                Capsule().fill(accent).frame(width: 2, height: 22)
                    .frame(maxWidth: .infinity, alignment: source < index ? .trailing : .leading)
                    .allowsHitTesting(false)
            }
        }
        .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("workspaceTabs"))
            .updating($drag) { value, state, _ in state = (workspace.id, value.location) }
            .onEnded { value in
                guard let index = destination(at: value.location) else { return }
                withAnimation(.easeInOut(duration: 0.15)) { model.move(workspace, to: index) }
            })
        .id(workspace.id)
    }

    private func syncButton(overview: Bool) -> some View {
        let synced = model.current.syncEnabled
        let action = overview ? "zoom, pan and crosshair" : "crosshair"
        return Button { model.setCrosshairSync(!synced) } label: {
            Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                .fontWeight(.medium)
                .foregroundStyle(synced ? accent : Color.secondary)
                .padding(.horizontal, 8).frame(height: 26)
                .background(accent.opacity(synced ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .fixedSize()
        .accessibilityLabel(overview ? "Sync Overview charts" : "Sync workspace crosshairs")
        .accessibilityAddTraits(synced ? .isSelected : [])
        .iconHelp(synced ? "Stop syncing \(action) in this workspace" :
                    "Sync \(action) across this workspace by candle time")
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { model.watchlists.sidebar.toggle() } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(model.watchlists.sidebar ? accent : .secondary)
                    .iconTarget(30, 26)
                    .background(model.watchlists.sidebar ? accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .accessibilityLabel("Watchlists")
            .accessibilityAddTraits(model.watchlists.sidebar ? .isSelected : [])
            .iconHelp("Show or hide watchlists (⌃⌘S)")
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(model.workspaces) { workspace in tab(workspace) }
                        Button {
                            creating = true
                        } label: { Image(systemName: "plus").frame(width: 26, height: 26).contentShape(Rectangle()) }
                        .keyboardShortcut("t")
                        .accessibilityLabel("New workspace").iconHelp("Create a workspace (⌘T)")
                        .popover(isPresented: $creating, arrowEdge: .bottom) {
                            WorkspaceSetup(model: model, creating: true)
                        }
                        Menu {
                            tabActions(model.current)
                            Divider()
                            Button("Rename Workspace…") {
                                name = model.current.name
                                naming = true
                            }
                            Button("Delete Workspace…", role: .destructive) { deleting = true }
                                .disabled(model.workspaces.count == 1)
                        } label: { Image(systemName: "ellipsis.circle").iconTarget() }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Workspace options").iconHelp("Duplicate, move, rename or delete this workspace")
                    }
                    .coordinateSpace(name: "workspaceTabs")
                }
                .onChange(of: model.current.id, initial: true) { reader.scrollTo(model.current.id) }
                .onChange(of: model.workspaces.map(\.id)) { reader.scrollTo(model.current.id) }
            }
            if model.current.overview == nil && model.current.scan == nil {
                Button {
                    if model.practice.visible {
                        model.portfolioMode = .readOnly
                    } else {
                        model.portfolioMode = .irisPaper
                        if model.practice.selected == nil && !model.portfolio.expanded { model.portfolio.toggle() }
                    }
                } label: {
                    Label("Iris Paper", systemImage: "banknote")
                        .foregroundStyle(model.practice.visible ? accent : Color.secondary)
                        .padding(.horizontal, 7).frame(height: 26)
                        .background(accent.opacity(model.practice.visible ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .fixedSize().accessibilityAddTraits(model.practice.visible ? .isSelected : [])
                .iconHelp(model.practice.visible ? "Close Iris Paper and lock quick trading" : "Show the local Iris Paper trading bar")
                Button { model.tradesHidden.toggle() } label: {
                    Label(model.tradesHidden ? "Show trades" : "Hide trades",
                          systemImage: model.tradesHidden ? "eye.slash" : "eye")
                        .foregroundStyle(model.tradesHidden ? accent : Color.secondary)
                        .frame(height: 26).contentShape(Rectangle())
                }
                .fixedSize()
                .iconHelp("Toggle trade markers, positions, order lines and strategy trades on all charts. Orders keep working.")
            }
            Button { model.portfolio.toggle() } label: {
                Label(model.paper.armed ? "IBKR unlocked" : model.practice.runs.isEmpty ? "Portfolio" : "Portfolio • \(model.practice.runs.count)", systemImage: model.paper.armed ? "lock.open.fill" : model.portfolio.monitoring || model.paper.connected ? "briefcase.fill" : "briefcase")
                    .fontWeight(.medium)
                    .padding(.horizontal, 8).frame(height: 26)
                    .foregroundStyle(model.paper.armed ? Color.orange : model.portfolio.expanded || model.portfolio.monitoring || model.paper.connected ? accent : Color.secondary)
                    .background(accent.opacity(model.portfolio.expanded ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .fixedSize()
            .accessibilityAddTraits(model.portfolio.expanded ? .isSelected : [])
            .iconHelp("Read-only portfolio, IBKR Paper and local Iris Paper")
            if model.current.scan == nil { Divider().frame(height: 17) }
            if let overview = model.current.overview {
                if model.current.maximized {
                    Button { model.current.maximized = false } label: {
                        Label("All charts", systemImage: "arrow.down.right.and.arrow.up.left")
                    }.keyboardShortcut(.cancelAction)
                }
                Text(model.current.panes.count == 1 ? "1 chart" : "\(model.current.panes.count) charts").foregroundStyle(.secondary)
                syncButton(overview: true)
                Button { model.updateOverview(showDrawings: overview.showDrawings != true) } label: {
                    Image(systemName: "pencil")
                        .foregroundStyle(overview.showDrawings == true ? accent : Color.secondary)
                        .iconTarget(29, 26)
                        .background(accent.opacity(overview.showDrawings == true ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
                }
                .accessibilityLabel("Show drawings in Overview")
                .accessibilityAddTraits(overview.showDrawings == true ? .isSelected : [])
                .iconHelp(overview.showDrawings == true ? "Hide saved drawings on all tiles" :
                            "Show saved drawings on matching tiles. Edit them in a chart window.")
                ChartHoursMenu(store: model.current.overviewControls, compact: true)
                ForEach([false, true], id: \.self) { line in
                    Button { model.updateOverview(line: line) } label: {
                        Image(systemName: line ? "chart.xyaxis.line" : "chart.bar.xaxis")
                            .foregroundStyle(overview.line == line ? accent : Color.secondary)
                            .iconTarget(29, 26)
                            .background(accent.opacity(overview.line == line ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .accessibilityLabel(line ? "Line charts" : "Candlestick charts")
                    .accessibilityAddTraits(overview.line == line ? .isSelected : [])
                    .iconHelp(line ? "Show closing prices as lines on all tiles" : "Show candlesticks on all tiles")
                }
            } else if model.current.scan == nil {
                Text("Layout").foregroundStyle(.secondary)
                HStack(spacing: 2) {
                    ForEach(ChartLayout.allCases, id: \.self) { layout in
                        let active = model.current.layout == layout
                        Button { model.setLayout(layout) } label: {
                            Image(systemName: layout.icon).font(.system(size: 15))
                                .foregroundStyle(active ? accent : Color.secondary)
                                .frame(width: 33, height: 26)
                                .background(active ? accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityLabel(layout.rawValue).iconHelp(layout.rawValue + " layout")
                    }
                }
                if model.current.layout.count > 1 { syncButton(overview: false) }
            }
            Divider().frame(height: 17)
            Button { model.addWindow() } label: {
                Image(systemName: "macwindow.badge.plus").font(.system(size: 15))
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .accessibilityLabel("New chart window").iconHelp("Open the selected ticker in a new chart window (⌘N)")
        }
        .font(.system(size: 12))
        .buttonStyle(.plain)
        .padding(.horizontal, 16).frame(height: 38)
        .alert("Rename Workspace", isPresented: $naming) {
            TextField("Workspace name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { model.nameWorkspace(name, renaming: true) }
                .disabled(!model.canName(name, renaming: true))
                .keyboardShortcut(.defaultAction)
        }
        .confirmationDialog("Delete “\(model.current.name)” and its charts?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete Workspace", role: .destructive) { model.removeCurrent() }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct TickerLinkButton: View {
    let model: StudioModel
    let pane: ChartPane
    @State private var choosing = false
    @Environment(\.colorScheme) private var scheme

    private func color(_ group: LinkGroup?) -> Color {
        let dark = scheme == .dark
        switch group {
        case .purple: return Color(nsColor: Ink.color(dark ? 0xb99cff : 0x7041c3))
        case .blue: return Color(nsColor: Ink.color(dark ? 0x62c5ff : 0x006cb8))
        case .orange: return Color(nsColor: Ink.color(dark ? 0xffb358 : 0xb14d00))
        case .green: return Color(nsColor: Ink.color(dark ? 0x58dc96 : 0x087445))
        case nil: return .secondary
        }
    }

    var body: some View {
        let group = pane.linkGroup
        let tint = color(group)
        let chart = "\(pane.store.instrument.displaySymbol) \(pane.store.interval.rawValue)"
        Button { choosing.toggle() } label: {
            Label {
                Text(group?.rawValue ?? "Link ticker").font(.system(size: 12, weight: .medium))
            } icon: {
                Image(systemName: group == nil ? "link" : "link.circle.fill").font(.system(size: 15))
            }
                .foregroundStyle(tint)
                .padding(.horizontal, 6).frame(minWidth: 24, minHeight: 24)
                .background(tint.opacity(group == nil ? 0 : 0.13), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ticker link for \(chart)")
        .accessibilityValue(group?.rawValue ?? "Unlinked")
        .help(group.map { "\($0.rawValue) group · Change or unlink ticker" } ?? "Link tickers by color in this workspace")
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Ticker link").font(.headline).padding(.horizontal, 8).padding(.vertical, 4)
                option(nil)
                Divider()
                ForEach(LinkGroup.allCases, id: \.self) { option($0) }
            }
            .padding(9).frame(width: 212)
        }
    }

    private func option(_ group: LinkGroup?) -> some View {
        let selected = pane.linkGroup == group
        let tint = color(group)
        let symbol = group.flatMap { model.current.instrument(for: $0) }.map {
            $0.market == nil ? $0.displaySymbol : "\($0.symbol) · \($0.venue)"
        }
        return Button {
            model.setLinkGroup(group, for: pane)
            choosing = false
        } label: {
            HStack(spacing: 8) {
                Image(systemName: group == nil ? "circle.slash" : "circle.fill")
                    .foregroundStyle(tint).frame(width: 14)
                Text(group?.rawValue ?? "Unlinked")
                Spacer(minLength: 0)
                if let symbol { Text(symbol).font(.caption).foregroundStyle(.secondary) }
                if selected { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(tint) }
            }
            .font(.system(size: 13)).padding(.horizontal, 8).frame(height: 28)
            .background(tint.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(group?.rawValue ?? "Unlinked")
        .accessibilityValue(symbol ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ChartTile: View {
    let model: StudioModel
    let pane: ChartPane
    let index: Int
    let single: Bool
    @Binding var search: Bool
    @Binding var settings: Bool
    @Binding var inspection: Candle?
    let openSettings: () -> Void
    @State private var inspected: Candle?
    @Environment(\.colorScheme) private var scheme
    private var store: MarketStore { pane.store }

    var body: some View {
        VStack(spacing: 0) {
            if !single { header }
            Chart(plot: pane.plot, sessions: store.chartBars, price: store.chartPrice,
                  instrument: store.instrument, interval: store.interval, compact: !single,
                  timeZone: model.settings.timeZone(for: store.instrument),
                  indicators: store.presets.current, simulation: store.simulation, inspected: single ? $inspection : $inspected,
                  requestOlder: { [weak store] in store?.loadOlder(minimumBars: $0) },
                  wavePending: store.wavePending || store.showingCache, waveClose: store.waveClose,
                  activate: { [weak model] in model?.focus(index) },
                  timeline: model.current.syncEnabled ? model.current.timeline : nil,
                  candleEnd: { [weak store] in store?.candleCloseTime(at: $0) ?? $0 },
                  alerts: model.alertLayer(for: store),
                  limitOrder: model.limitAction(for: pane),
                  drawings: model.drawingLayer(store.instrument), account: model.accountOverlay(for: store.instrument),
                  practice: model.practice, paperChart: PaperChart(session: model.paper, store: store))
                .priceCountdown(store: store, enabled: model.settings.countdown.onAxis)
                .overlay(alignment: .topLeading) { HistoryNotice(store: store) }
                .overlay {
                    ChartPlaceholder(model: model, store: store, openSettings: openSettings) {
                        model.focus(index)
                        settings = true
                    }
                }
        }
        .onChange(of: store.requestID) { inspected = nil }
        .onChange(of: store.interval) { inspected = nil }
        .onChange(of: store.chartHours) { inspected = nil }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { model.focus(index); search = true } label: {
                HStack(spacing: 4) {
                    Text(store.instrument.displaySymbol).bold().fixedSize()
                    if store.instrument.market != nil {
                        Text(store.listing).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Image(systemName: "chevron.down").font(.caption2)
                }.frame(minHeight: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(store.instrument.name) · \(store.contract) \(store.listing) · \(model.settings.timeZone(for: store.instrument).identifier)")
            TickerLinkButton(model: model, pane: pane).labelStyle(.iconOnly)
            TimeframeButton(settings: model.settings, store: store, showCurrent: true) { model.focus(index) }
            ChartHoursMenu(store: store, compact: true)
            if model.settings.countdown.inHeader { CandleCountdown(store: store).fixedSize() }
            ViewThatFits(in: .horizontal) {
                if let bar = inspected {
                    Text("O \(store.instrument.formatPrice(bar.open))  H \(store.instrument.formatPrice(bar.high))  L \(store.instrument.formatPrice(bar.low))  C \(store.instrument.formatPrice(bar.close))")
                        .font(.system(size: 11)).fixedSize()
                }
                if let price = store.price {
                    HStack(spacing: 6) {
                        Text(store.instrument.formatPrice(price)).fontWeight(.semibold)
                        if let base = store.previousClose, base > 0 {
                            let change = (price - base) / base * 100
                            Text("\(change > 0 ? "+" : change < 0 ? "−" : "")\(priceText(abs(change)))%")
                                .foregroundStyle(Ink.movement(change, dark: scheme == .dark))
                        }
                    }.fixedSize()
                    Text(store.instrument.formatPrice(price)).fixedSize()
                }
                Color.clear.frame(width: 0)
            }
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 5)) { context in
                let status = store.status(at: context.date)
                Text(status).foregroundStyle(.secondary).font(.system(size: 11))
                    .help(store.freshnessNote(at: context.date, timeZone: model.settings.timeZone(for: store.instrument)) ?? status)
            }
            .layoutPriority(1)
        }
        .font(.system(size: 12)).lineLimit(1).monospacedDigit()
        .padding(.horizontal, 12).frame(height: 34)
        .contentShape(Rectangle()).onTapGesture { model.focus(index) }
    }
}
