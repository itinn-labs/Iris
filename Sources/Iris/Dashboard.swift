import SwiftUI

struct CandleCountdown: View {
    let store: MarketStore
    // Both labels tick at whole seconds, even if they appeared at different times.
    static let schedule = PeriodicTimelineSchedule(from: Date(timeIntervalSince1970: 0), by: 1)

    static func label(_ seconds: Int) -> String {
        if seconds >= 86400 {
            return String(format: "%dd %02d:%02d", seconds / 86400, seconds / 3600 % 24, seconds / 60 % 60)
        }
        let minutes = String(format: "%02d:%02d", seconds / 60 % 60, seconds % 60)
        return seconds >= 3600 ? "\(seconds / 3600):" + minutes : minutes
    }

    var body: some View {
        TimelineView(Self.schedule) { context in
            if let seconds = store.candleSecondsLeft(at: context.date) {
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                    Text(Self.label(seconds)).monospacedDigit()
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary).fixedSize()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Candle closes in \(Self.label(seconds))")
                .help("Time remaining in the current \(store.interval.rawValue) candle")
            }
        }
    }
}

struct Dashboard: View {
    let model: StudioModel
    var windowPane: ChartPane? = nil
    private var store: MarketStore { windowPane?.store ?? model.store }
    let compact: Bool
    let openSettings: () -> Void
    let openStudio: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var quickPlot = CandlePlot()
    private var plot: CandlePlot { compact ? quickPlot : (windowPane ?? model.current.selected).plot }
    @State private var inspected: Candle?
    private var overview: Bool { windowPane == nil && model.current.overview != nil }
    private var scanning: Bool { !compact && windowPane == nil && model.current.scan != nil }
    private var order: PracticeOrder? { compact || windowPane != nil ? nil : model.practiceOrder }
    @State private var adding = false
    @State private var studioHeight: CGFloat = 735
    @State private var search = false
    @State private var settings = false
    @State private var indicators = false
    @State private var strategies = false
    @State private var help = false

    private var dark: Bool { scheme == .dark }
    private var accent: Color { Color(nsColor: Ink.accent(dark)) }
    private var chrome: Color { Color(nsColor: Ink.color(dark ? 0x1b202b : 0xf6f7fa)) }
    private var pane: Color { Color(nsColor: Ink.surface(dark)) }
    private var instrument: Instrument { store.instrument }

    // One review per paper session, presented by the originating window.
    private var paperDraft: Binding<PaperDraft?> {
        guard !compact, let draft = model.paper.draft, draft.chart?.windowID == windowPane?.id else { return .constant(nil) }
        return Binding(get: { model.paper.draft?.id == draft.id ? draft : nil }, set: { value in
            if model.paper.draft?.id == draft.id { model.paper.draft = value }
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            if scanning {
                HStack(spacing: 10) {
                    Image(systemName: "camera.aperture").font(.title2).foregroundStyle(accent)
                    Text("Iris Studio").font(.system(size: 14, weight: .semibold))
                    Divider().frame(height: 20)
                    Label("Market Scanner", systemImage: "tablecells").fontWeight(.semibold)
                    Text("·  Closed candles  ·  Extended hours").foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    sourceButton.fixedSize()
                }.padding(.leading, 88).padding(.trailing, 20).frame(height: 54).background(chrome)
            } else { toolbar }
            Divider()
            if !compact && windowPane == nil {
                WorkspaceBar(model: model, accent: accent)
                Divider()
            }
            if compact || windowPane != nil || (!scanning && !overview && model.current.layout == .single) {
                if !compact && windowPane == nil && (model.portfolio.expanded || order != nil) && studioHeight < 640 {
                    HStack(spacing: 10) {
                        Text(store.price.map(instrument.formatPrice) ?? "—").font(.title3.bold())
                        if model.settings.countdown.inHeader { CandleCountdown(store: store) }
                        ChartHoursMenu(store: store, compact: true)
                        TickerLinkButton(model: model, pane: model.current.selected).labelStyle(.iconOnly)
                        Spacer()
                        metrics
                    }
                    .monospacedDigit().lineLimit(1).padding(.horizontal, 16).frame(height: 44)
                } else {
                    header
                }
            }
            if compact || windowPane != nil {
                chart
            } else {
                if !scanning, !overview, model.practice.visible, let account = model.practice.selected {
                    QuickPaperTrade(model: model, account: account, instrument: instrument)
                        .id(account.id.uuidString + instrument.id).id(model.current.selected.id)
                        .frame(height: order == nil ? nil : 0).clipped()
                        .disabled(order != nil).accessibilityHidden(order != nil)
                    if order == nil { Divider() }
                }
                HStack(spacing: 0) {
                    if model.watchlists.sidebar && order == nil {
                        WatchlistPanel(model: model, accent: accent)
                            .frame(width: 304).background(chrome)
                        Divider()
                    }
                    if let scan = model.current.scan {
                        ScannerView(model: model, tab: model.current, scan: scan, accent: accent).id(model.current.id)
                    } else if let options = model.current.overview {
                        OverviewGrid(model: model, workspace: model.current, options: options, search: $search, settings: $settings)
                            .id(model.current.id)
                    } else {
                        analysisGrid
                    }
                    if let order {
                        Divider()
                        PracticeEditor(model: model, action: order.action, order: order)
                            .id(order.id).frame(width: 350).background(chrome)
                    }
                }
            }
            if !compact && windowPane == nil && model.portfolio.expanded && order == nil {
                PortfolioPanel(model: model, portfolio: model.paper.selected ? model.paper.portfolio : model.portfolio, maxHeight: max(145, studioHeight * 0.48 - 72),
                               accent: accent) { settings = true }
            }
            Divider()
            footer
        }
        .background(pane)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { studioHeight = $0 }
        .tint(accent)
        .frame(width: compact ? 470 : nil, height: compact ? quickHeight : nil)
        .showIconHints()
        .overlay {
            if compact && model.watchlists.quickOpen {
                WatchlistPanel(model: model, accent: accent, manage: openStudio)
                    .background(chrome)
            } else if search {
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { search = false }
                    SymbolPicker(store: store, settings: model.settings, excluded: overview ?
                        Set(model.current.panes.filter { $0.store !== store }.map { $0.store.instrument.id }) : []) { search = false }
                        .padding(.leading, compact ? 10 : 110)
                        .padding(.top, compact ? 44 : 48)
                }
            }
        }
        .ignoresSafeArea()
        .sheet(item: paperDraft) { item in PaperOrderSheet(model: model, draft: item) }
        .onChange(of: order?.matches(model)) {
            if order?.matches(model) == false { model.practiceOrder = nil }
        }
        .onChange(of: model.current.id) { search = false; inspected = nil }
        .onChange(of: store.requestID) { inspected = nil }
        .onChange(of: store.interval) { inspected = nil }
        .onChange(of: store.chartHours) { inspected = nil }
        .onDisappear { inspected = nil; search = false }
    }

    private var analysisGrid: some View {
        let layout = model.current.layout
        return GeometryReader { area in
            let width = area.size.width / CGFloat(layout.columns)
            let available = area.size.height / CGFloat(layout.rows)
            let height = model.portfolio.expanded && order == nil ? max(layout.rows == 2 ? 190 : 150, available) : available
            let grid = ForEach(Array(model.current.visible.enumerated()), id: \.element.id) { index, pane in
                let active = index == model.current.focus
                ChartTile(model: model, pane: pane, index: index, single: layout == .single,
                          search: $search, settings: $settings, inspection: $inspected, openSettings: openSettings)
                    .frame(width: width, height: height)
                    .clipped()
                    .overlay {
                        if layout != .single {
                            Rectangle().strokeBorder(active ? accent : Color.secondary.opacity(0.25), lineWidth: active ? 2 : 0.5)
                                .allowsHitTesting(false)
                        }
                    }
                    .position(x: width * (CGFloat(index % layout.columns) + 0.5),
                              y: height * (CGFloat(index / layout.columns) + 0.5))
            }
            if height > available {
                ScrollView {
                    ZStack(alignment: .topLeading) { grid }
                        .frame(width: area.size.width, height: height * CGFloat(layout.rows))
                }
            } else {
                grid
            }
        }
    }

    private var quickHeight: CGFloat {
        let indicators = store.presets.current
        let extra = indicators.studies.filter {
            $0.enabled && ($0.visibility == nil || $0.visibility == store.interval) && $0.inPane
        }.count
        let wave = indicators.waveTrend || store.simulation?.indicators.wave?.showPane == true
        let height: CGFloat = 412 + (indicators.rsi ? 68 : 0) + (wave ? 80 : 0) + 68 * CGFloat(extra)
        return min(height, max(412, (NSScreen.main?.visibleFrame.height ?? 900) - 96))
    }

    private var chart: some View {
        ZStack {
            Chart(plot: plot, sessions: store.chartBars, price: store.chartPrice,
                  instrument: instrument, interval: store.interval, compact: compact,
                  timeZone: model.settings.timeZone(for: instrument),
                  indicators: store.presets.current, simulation: store.simulation, inspected: $inspected,
                  requestOlder: { [weak store] in store?.loadOlder(minimumBars: $0) },
                  wavePending: store.wavePending || store.showingCache, waveClose: store.waveClose,
                  activate: { [weak model, compact] in
                      model?.settings.usage.record(compact ? .quick : .studio)
                  },
                  alerts: model.alertLayer(for: store),
                  drawings: model.drawingLayer(instrument, editable: !compact),
                  account: compact ? AccountOverlay(hidden: model.tradesHidden) : model.accountOverlay(for: instrument),
                  practice: compact ? nil : model.practice,
                  paperChart: compact ? nil : PaperChart(session: model.paper, store: store, windowID: windowPane?.id))
                .priceCountdown(store: store, enabled: model.settings.countdown.onAxis)
                .overlay(alignment: .topLeading) { HistoryNotice(store: store) }
            ChartPlaceholder(model: model, store: store, openSettings: openSettings) { settings = true }
        }
    }

    private var toolbar: some View {
        HStack(spacing: overview && !compact ? 11 : 7) {
            if !compact {
                let logo = Image(systemName: "camera.aperture").font(.system(size: 20, weight: .semibold)).foregroundStyle(accent)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) {
                        logo
                        Text("Iris Studio").font(.system(size: 14, weight: .semibold))
                    }.fixedSize()
                    logo
                }
                Divider().frame(height: 21)
            }
            if overview && !compact {
                Button { adding = true } label: {
                    Label("Add tickers", systemImage: "plus").fontWeight(.semibold)
                        .padding(.horizontal, 8).frame(height: 27)
                        .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .fixedSize().foregroundStyle(accent).keyboardShortcut("f")
                .help("Add tickers from favorites or search (⌘F)")
                .popover(isPresented: $adding, arrowEdge: .bottom) {
                    WorkspaceSetup(model: model, creating: false)
                }
            } else {
                Button { search = true } label: {
                    HStack(spacing: 7) {
                        if !compact || !instrument.isForex { Image(systemName: "magnifyingglass").foregroundStyle(.secondary) }
                        Text(instrument.displaySymbol).font(.system(size: 14, weight: .semibold))
                        Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                    }.padding(.vertical, 7).contentShape(Rectangle())
                }
                .help("Search symbols (⌘F)")
                .layoutPriority(1)
                .keyboardShortcut("f", modifiers: .command)
            }
            Divider().frame(height: 21)
            TimeframeStrip(settings: model.settings, store: store, compact: compact, accent: accent)
                .layoutPriority(compact ? 0 : 0.9)
            Spacer(minLength: 0)
            if !compact && !overview {
                DrawingButton(drawing: plot.drawing, book: model.drawings, workspace: model.current.drawingID,
                              instrument: instrument, accent: accent)
                    .id(ObjectIdentifier(plot))
            }
            Button { indicators.toggle() } label: {
                ViewThatFits(in: .horizontal) {
                    if !compact {
                        Label("Indicators", systemImage: "function").fixedSize()
                    }
                    Image(systemName: "function")
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(store.presets.current.count > 0 ? accent : .secondary)
                .padding(.horizontal, 8).frame(height: 27)
                .background(accent.opacity(store.presets.current.count > 0 ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .fixedSize(horizontal: compact, vertical: false)
            .accessibilityLabel("Indicators and presets")
            .iconHelp("Add or configure chart indicators and presets")
            .popover(isPresented: $indicators, arrowEdge: .bottom) {
                IndicatorPanel(presets: store.presets, instrument: overview ? model.current.overviewControls.instrument : instrument,
                               interval: store.interval,
                               chartHours: store.chartHours, compact: compact || overview || (windowPane == nil && model.current.layout != .single), overview: overview, model: model)
            }
            if !compact && !overview {
                Button { strategies.toggle() } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("Strategies", systemImage: "chart.xyaxis.line").fixedSize()
                        Image(systemName: "chart.xyaxis.line")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(store.simulateHull && instrument.market == nil && !instrument.isForex ? accent : .secondary)
                    .padding(.horizontal, 8).frame(height: 27)
                    .background(accent.opacity(store.simulateHull && instrument.market == nil && !instrument.isForex ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Strategies")
                .disabled(instrument.market != nil || instrument.isForex)
                .iconHelp(instrument.market == nil && !instrument.isForex ? "Strategies · Simulation only" : "Strategies use US session hours and USD costs. Choose a US listing or MES.")
                .popover(isPresented: $strategies, arrowEdge: .bottom) {
                    StrategyPanel(store: store, plot: plot, accent: accent, settings: model.settings)
                }
            }
            if compact {
                Button(action: openStudio) {
                    Label("Studio", systemImage: "arrow.up.right.square").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(minHeight: 27).contentShape(Rectangle())
                }
                .fixedSize().iconHelp("Open Iris Studio (⌘O)")
            } else {
                HStack(spacing: 1) {
                    if windowPane == nil, let options = model.current.overview {
                        tool("minus.magnifyingglass", "Zoom out all charts") {
                            model.updateOverview(bars: Int((Double(options.bars) * 1.25).rounded()))
                        }.disabled(options.bars >= 160)
                        tool("plus.magnifyingglass", "Zoom in all charts") {
                            model.updateOverview(bars: Int((Double(options.bars) * 0.8).rounded()))
                        }.disabled(options.bars <= 16)
                        tool("arrow.counterclockwise", "Reset chart zoom") { model.updateOverview(bars: OverviewOptions().bars) }
                    } else {
                        tool("minus.magnifyingglass", "Zoom out") { plot.zoom(0.8) }
                        tool("plus.magnifyingglass", "Zoom in") { plot.zoom(1.25) }
                        tool("arrow.counterclockwise", "Reset chart") { plot.reset() }
                    }
                }
                Divider().frame(height: 21)
                sourceButton.fixedSize()
            }
        }
        .buttonStyle(.plain)
        .lineLimit(1)
        .padding(.leading, compact ? 15 : 88)
        .padding(.trailing, compact ? 15 : 20)
        .frame(height: compact ? 49 : 54)
        .background(chrome)
    }

    private func tool(_ symbol: String, _ hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 30, height: 29).contentShape(Rectangle())
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel(hint).iconHelp(hint)
    }

    private var sourceButton: some View {
        Button { settings = true } label: {
            HStack(spacing: 6) {
                Image(systemName: store.source == .demo ? "waveform.path" : "antenna.radiowaves.left.and.right")
                Text(store.source == .historical && compact && store.provider == .marketData ? "MD" : store.sourceName).fontWeight(.medium)
                Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).frame(height: 27)
            .background(.primary.opacity(0.055), in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Market data · " + store.sourceName)
        .help("Market data connection")
        .popover(isPresented: $settings) { ConnectionPanel(model: model, store: store, openSettings: openSettings).lineLimit(nil) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 10) {
            HStack(spacing: 8) {
                Text(instrument.name).font(.system(size: compact ? 13 : 15, weight: .semibold)).lineLimit(1)
                    .help("\(instrument.name) · \(store.listing)")
                if !store.contract.isEmpty && !instrument.isForex { Text(store.contract).fontWeight(.medium) }
                Text(store.listing).foregroundStyle(.secondary).font(.system(size: compact ? 11 : 12)).fixedSize()
                Spacer()
                ChartHoursMenu(store: overview ? model.current.overviewControls : store, compact: compact)
                if overview {
                    Text("All charts").font(.caption).foregroundStyle(.secondary)
                } else if compact {
                    TickerLinkButton(model: model, pane: model.current.selected).labelStyle(.iconOnly)
                } else {
                    TickerLinkButton(model: model, pane: windowPane ?? model.current.selected)
                }
            }
            HStack(alignment: .center, spacing: 10) {
                Text(store.price.map(instrument.formatPrice) ?? "—")
                    .font(.system(size: compact ? 26 : 34, weight: .semibold, design: .rounded))
                if let price = store.price, let base = store.previousClose, base > 0 {
                    let change = price - base
                    let sign = change > 0 ? "+" : change < 0 ? "−" : ""
                    HStack(spacing: 3) {
                        Image(systemName: change > 0 ? "arrow.up.right" : change < 0 ? "arrow.down.right" : "arrow.right")
                        Text("\(sign)\(instrument.formatPrice(abs(change))) (\(sign)\(priceText(abs(change / base * 100)))%)")
                    }
                    .font(.system(size: compact ? 12 : 14, weight: .semibold))
                    .foregroundStyle(Ink.movement(change, dark: dark))
                    .help("Change from previous close")
                }
                if model.settings.countdown.inHeader { CandleCountdown(store: store) }
                Spacer(minLength: 0)
                if !compact { metrics }
            }
            if compact { metrics }
        }
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, compact ? 16 : 24)
        .padding(.top, compact ? 12 : (studioHeight < 620 ? 9 : 20))
        .padding(.bottom, compact ? 9 : (studioHeight < 620 ? 6 : 12))
    }

    @ViewBuilder private var metrics: some View {
        if let latest = store.chartBars.displayed.last {
            let bar = inspected ?? latest
            HStack(spacing: compact ? 0 : 22) {
                metric("Open", instrument.formatPrice(bar.open))
                metric("High", instrument.formatPrice(bar.high))
                metric("Low", instrument.formatPrice(bar.low))
                metric("Close", instrument.formatPrice(bar.close))
                if !instrument.isForex {
                    metric("Volume", volumeText(bar.volume))
                } else if store.source == .connected {
                    metric("Bid", store.bid.map(instrument.formatPrice) ?? "—")
                    metric("Ask", store.ask.map(instrument.formatPrice) ?? "—")
                }
            }
        }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).foregroundStyle(.secondary).font(.system(size: compact ? 10 : 11.5, weight: .medium))
            Text(value).font(.system(size: compact ? 11.5 : 13, weight: .medium))
                .foregroundStyle(inspected == nil ? Color.primary : accent)
        }
        .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
    }

    private var footer: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let fullStatus = store.status(at: context.date)
            let status = compact ? String(fullStatus.trimmingPrefix("MarketData.app · ")) : fullStatus
            HStack(spacing: compact ? 7 : 10) {
                if status == "Market closed" || status == "Quiet" || status == "Quiet · No new bars" {
                    Image(systemName: "clock").foregroundStyle(.secondary)
                } else {
                    Circle().fill(status == "Live" ? Color.green : store.source == .offline ? .red : .orange)
                        .frame(width: 7, height: 7)
                }
                if (overview || scanning) && !compact { Text(instrument.displaySymbol).bold() }
                Text(status).fontWeight(.medium).layoutPriority(1)
                    .help(store.freshnessNote(at: context.date, timeZone: model.settings.timeZone(for: instrument)) ?? fullStatus)
                if let date = store.midpoint?.updated ?? store.timestamp {
                    ViewThatFits(in: .horizontal) {
                        Text("·  " + timestamp(date)).fixedSize()
                        Text("·  " + timestamp(date, short: true)).fixedSize()
                        Color.clear.frame(width: 0)
                    }
                    .monospacedDigit().help(timestamp(date))
                }
                Spacer(minLength: 0)
                VersionButton()
                if !compact {
                    if overview {
                        OverviewRefresh(model: model, now: context.date, openSettings: openSettings)
                    }
                    if store.simulateHull && instrument.market == nil && !instrument.isForex {
                        Button { strategies.toggle() } label: {
                            Label(store.simulation?.summary ?? "Simulation paused", systemImage: "chart.xyaxis.line")
                        }
                        .buttonStyle(.plain).foregroundStyle(accent).help("\(store.strategyIndicators.name) · Simulation only")
                        Spacer(minLength: 0)
                    }
                    Button { model.alerts.present(instrument, nil, false, from: store) } label: {
                        Image(systemName: model.alerts.unread ? "bell.badge.fill" : "bell")
                            .font(.system(size: 14)).foregroundStyle(model.alerts.unread ? accent : .secondary).iconTarget()
                    }
                    .buttonStyle(.plain).iconHelp("Manage alerts and notification history (⌘2)").accessibilityLabel("Alerts")
                    TimeZoneButton(settings: model.settings, instrument: instrument, compact: true)
                    Divider().frame(height: 14).padding(.horizontal, 4)
                    Button(action: openSettings) { Image(systemName: "gearshape").font(.system(size: 14)).iconTarget() }
                        .buttonStyle(.plain).iconHelp("Settings (⌘,)").accessibilityLabel("Settings")
                    if overview {
                        Button { help.toggle() } label: { Image(systemName: "questionmark.circle").font(.system(size: 14)).iconTarget() }
                            .buttonStyle(.plain).iconHelp("Overview controls")
                            .popover(isPresented: $help) {
                                Text("Sync links pan, zoom and crosshairs. The vertical line tracks time. The horizontal line follows the same relative height on different tickers. A dot marks the candle’s close. No bar means the ticker has no candle at that time.\n\nDrag a chart to pan, scroll or pinch to zoom, or drag either axis. Toolbar zoom always affects all charts.\n\nClick to enlarge, double-click to open a window or drag a header to reorder. Option-scroll to move through the grid.")
                                    .fixedSize(horizontal: false, vertical: true).frame(width: 275).padding()
                            }
                    } else {
                        Button { help.toggle() } label: { Image(systemName: "questionmark.circle").font(.system(size: 14)).iconTarget() }
                            .buttonStyle(.plain).iconHelp("Chart controls")
                            .popover(isPresented: $help) { GestureHelp() }
                    }
                } else {
                    if model.alerts.unread {
                        Button { model.alerts.present(instrument, nil, false, from: store) } label: {
                            Image(systemName: "bell.badge.fill").foregroundStyle(accent).iconTarget(27, 27)
                        }.buttonStyle(.plain).accessibilityLabel("Unread alerts").iconHelp("Open alerts and history")
                    }
                    Button { model.watchlists.quickOpen = true } label: {
                        Image(systemName: "list.bullet").font(.system(size: 14, weight: .medium)).iconTarget(27, 27)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Watchlists")
                    .iconHelp("Open watchlists and switch the quick chart")
                    sourceButton.fixedSize()
                    Menu {
                        Button("Alerts…", systemImage: "bell") { model.alerts.present(instrument, nil, false, from: store) }
                        Button("Settings…", action: openSettings)
                        Button("Reset chart") { plot.reset() }
                        Divider()
                        Button("Welcome to Iris…") { (NSApp.delegate as? AppDelegate)?.showWelcome() }
                        Button("About Iris") { (NSApp.delegate as? AppDelegate)?.about() }
                        Button("Check for Updates…") { (NSApp.delegate as? AppDelegate)?.checkForUpdates() }
                        Divider()
                        Button("Quit Iris") { NSApp.terminate(nil) }
                    } label: { Image(systemName: "ellipsis.circle").iconTarget() }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Quick chart options").iconHelp("Settings, welcome, reset chart or quit Iris")
                }
            }
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .font(.system(size: compact ? 11 : 12))
            .padding(.horizontal, compact ? 14 : 20)
            .frame(height: compact ? 42 : 36)
            .background(chrome)
        }
    }

    private func timestamp(_ date: Date, short: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = model.settings.timeZone(for: instrument)
        formatter.dateFormat = short ? "HH:mm:ss" : "MMM d, HH:mm:ss z"
        return formatter.string(from: date)
    }
}
