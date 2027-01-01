import SwiftUI

enum ChartLayout: String, Codable, CaseIterable {
    case single = "Single", columns = "Side by side", rows = "Stacked", grid = "Four charts"
    var columns: Int { self == .columns || self == .grid ? 2 : 1 }
    var rows: Int { self == .rows || self == .grid ? 2 : 1 }
    var count: Int { rows * columns }
    var icon: String {
        switch self {
        case .single: "rectangle"
        case .columns: "rectangle.split.2x1"
        case .rows: "rectangle.split.1x2"
        case .grid: "square.grid.2x2"
        }
    }
}

struct OverviewOptions: Codable, Equatable {
    var line = false
    var bars = 52
    var showDrawings: Bool?
    var sync: Bool?
}

enum LinkGroup: String, Codable, CaseIterable {
    case purple = "Purple", blue = "Blue", orange = "Orange", green = "Green"
}

struct ChartSetup: Codable {
    let symbol: String
    let interval: Interval
    let indicators: Indicators
    var windowFrame: String?
    var linkGroup: LinkGroup?
    var linked: Bool? // Older workspaces stored a single on/off link.
    var simulateHull: Bool?
    var strategyIndicators: StrategyIndicators?
    var strategyExits: StrategyExits?
    var chartHours: TradingHours?
}

@MainActor @Observable
final class ChartPane: Identifiable {
    let store: MarketStore
    @ObservationIgnored lazy var plot = CandlePlot()
    var windowFrame: String?
    fileprivate(set) var linkGroup: LinkGroup?
    var setup: ChartSetup {
        ChartSetup(symbol: store.instrument.id, interval: store.interval, indicators: store.presets.current,
                   windowFrame: windowFrame, linkGroup: linkGroup, simulateHull: store.simulateHull,
                   strategyIndicators: store.strategyIndicators, strategyExits: store.strategy.exits,
                   chartHours: store.chartHours)
    }

    init(store: MarketStore, windowFrame: String? = nil, linkGroup: LinkGroup? = nil) {
        self.store = store
        self.windowFrame = windowFrame
        self.linkGroup = linkGroup
    }
}

@MainActor @Observable
final class Workspace: Identifiable {
    struct Configuration: Codable {
        let name: String
        let layout: ChartLayout
        let focus: Int
        let charts: [ChartSetup]
        let windows: [ChartSetup]
        var overview: OverviewOptions?
        var scan: ScanSpec?
        var drawingID: UUID?
        var crosshairSync: Bool?
    }

    var scan: ScanSpec?
    var readings: [ScanRow] = []
    var matches: [ScanRow] { scan?.layout.ordered(readings.filter { $0.matches == true }) ?? [] }
    @ObservationIgnored var scanBaseline = [String: ScanRow]()
    @ObservationIgnored var scanEngine = ScanEngine()
    private(set) var drawingID = UUID()
    var name: String
    var layout: ChartLayout
    var focus: Int
    var panes: [ChartPane]
    var windows: [ChartPane] = []
    var overview: OverviewOptions?
    var crosshairSync: Bool?
    var syncEnabled: Bool { overview.map { $0.sync == true } ?? (layout.count > 1 && crosshairSync == true) }
    var maximized = false
    @ObservationIgnored lazy var timeline = OverviewTimeline(self)
    var visible: ArraySlice<ChartPane> { panes.prefix(overview == nil ? layout.count : panes.count) }
    var active: [ChartPane] { Array(visible) + windows }
    var selected: ChartPane { panes[focus] }

    // Selecting an FX tile must leave hours and volume controls available to the other markets.
    var overviewControls: MarketStore {
        guard overview != nil, selected.store.instrument.isForex else { return selected.store }
        return panes.first { !$0.store.instrument.isForex }?.store ?? selected.store
    }

    func instrument(for group: LinkGroup) -> Instrument? {
        (panes + windows).first { $0.linkGroup == group }?.store.instrument
    }

    var configuration: Configuration {
        Configuration(name: name, layout: layout, focus: focus, charts: panes.map(\.setup), windows: windows.map(\.setup),
                      overview: overview, scan: scan, drawingID: drawingID, crosshairSync: crosshairSync)
    }

    init(name: String, layout: ChartLayout = .single, focus: Int = 0, panes: [ChartPane]) {
        self.name = name
        self.layout = layout
        self.focus = focus
        self.panes = panes
    }

    convenience init(_ config: Configuration, defaults: UserDefaults, library: PresetLibrary, copy: Bool = false) {
        func restore(_ chart: ChartSetup) -> ChartPane {
            ChartPane(store: MarketStore(defaults: defaults, library: library, chart: chart),
                      windowFrame: chart.windowFrame, linkGroup: chart.linkGroup ?? (chart.linked == true ? .purple : nil))
        }
        self.init(name: config.name, layout: config.layout, focus: config.focus, panes: config.charts.map(restore))
        if !copy, let id = config.drawingID { drawingID = id }
        scan = config.scan
        if copy {
            scan?.notifyEntry = false
            scan?.notifyTrend = false
            scan?.badge = false
        }
        overview = config.overview
        crosshairSync = config.crosshairSync
        windows = config.windows.map(restore)
    }
}

@MainActor @Observable
final class StudioModel {
    private struct Saved: Codable {
        let selected: Int
        let workspaces: [Workspace.Configuration]
    }
    private let defaults: UserDefaults
    let library: PresetLibrary
    let settings: AppSettings
    private(set) var reviewFeed: MarketStore?
    private(set) var signalFeeds = [SignalFeedKey: MarketStore]()
    private(set) var signalStores = [UUID: MarketStore]()
    @ObservationIgnored private var signalCursors = [UUID: SignalCursor]()
    @ObservationIgnored private var signalLoop: Task<Void, Never>?
    let alerts: AlertBook
    let watchlists: Watchlists
    private(set) var scanPresets: [ScanPreset]
    @ObservationIgnored private var scanLoop: Task<Void, Never>?
    @ObservationIgnored private var scanWarmup: MarketStore?
    @ObservationIgnored private var scanHours = [Int: [Candle]]()
    @ObservationIgnored private var scanGeneration = 0
    var smartList: UUID? { didSet { syncWatchFeeds() } }
    var menuMatches: Int? {
        let pinned = workspaces.filter { $0.scan?.badge == true }
        return pinned.isEmpty ? nil : Set(pinned.flatMap { $0.matches.map(\.id) }).count
    }
    private(set) var watchFeeds: [String: MarketStore] = [:]
    let providers: DataProviders
    let marketRefresh = MarketRefresh()
    let drawings: DrawingBook
    let portfolio = PortfolioStore()
    let paper: PaperSession
    let practice: IrisPaper
    var practiceOrder: PracticeOrder?
    enum PortfolioMode: String { case readOnly, brokerPaper, irisPaper }
    var portfolioMode: PortfolioMode {
        get { practice.visible ? .irisPaper : (paper.selected ? .brokerPaper : .readOnly) }
        set {
            practice.visible = newValue == .irisPaper
            paper.selected = newValue == .brokerPaper
            defaults.set(newValue.rawValue, forKey: "portfolioMode")
        }
    }
    var tradesHidden: Bool {
        didSet { defaults.set(tradesHidden, forKey: "hideChartTrades") }
    }
    @ObservationIgnored private var practiceFeeds: [PracticeFeedKey: MarketStore] = [:]
    @ObservationIgnored private var practiceUsers: [PracticeFeedKey: [UUID]] = [:]
    @ObservationIgnored private var preloadTask: Task<Void, Never>?
    @ObservationIgnored private(set) var preloading: MarketStore?
    @ObservationIgnored private var warmed = [Preload: Date]()

    func accountOverlay(for instrument: Instrument, limitsOnly: Bool = false) -> AccountOverlay {
        if tradesHidden { return AccountOverlay(hidden: true) }
        if limitsOnly && !practice.visible { return AccountOverlay() }
        let provider = providers.provider(for: instrument)
        if provider == .csv || provider == .marketData { return AccountOverlay() }
        let simulated = provider == .demo || store.connection == .demo
        switch portfolioMode {
        case .readOnly:
            return simulated ? AccountOverlay() : portfolio.overlay(for: instrument)
        case .brokerPaper:
            guard paper.connected, !simulated else { return AccountOverlay() }
            var result = paper.portfolio.overlay(for: instrument)
            if let position = paper.chartPosition(for: instrument, at: .now) {
                result.editable = .ibkr(position)
                result.exitEstimate = ChartExitEstimate(instrument, broker: position)
            }
            return result
        case .irisPaper:
            var result = AccountOverlay()
            if practice.showChart {
                practice.addOverlay(to: &result, instrument: instrument, source: simulated ? .demo : .live, limitsOnly: limitsOnly)
            }
            return result
        }
    }

    private(set) var workspaces: [Workspace]
    private(set) var current: Workspace
    var store: MarketStore { current.selected.store }
    @ObservationIgnored var windowsChanged: (() -> Void)?
    private var broker: Broker?
    private var ready = false
    private var offline = false
    private var established = false
    private(set) var sleeping = false
    private var resumeBroker = false
    private(set) var port: Int
    private(set) var host: IBKRHost
    private(set) var retryDelay = 0
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var launchTask: Task<Void, Never>?
    private(set) var gatewayUnavailable = false
    typealias StartBroker = @MainActor (Broker, Int, @escaping @MainActor (BrokerEvent) -> Void) throws -> Void
    private let startBroker: StartBroker

    init(defaults: UserDefaults, practiceURL: URL? = nil, paper: PaperSession = PaperSession(), providers: DataProviders? = nil,
         startBroker: @escaping StartBroker = { try $0.connect(port: $1, onEvent: $2) }) {
        self.defaults = defaults
        scanPresets = defaults.data(forKey: "scannerPresets").flatMap { try? JSONDecoder().decode([ScanPreset].self, from: $0) } ?? []
        self.paper = paper
        self.startBroker = startBroker
        tradesHidden = defaults.bool(forKey: "hideChartTrades")
        let mode = PortfolioMode(rawValue: defaults.string(forKey: "portfolioMode") ?? "")
        let desk = IrisPaper(url: practiceURL ?? (defaults === UserDefaults.standard ? IrisPaper.file : nil), defaults: defaults)
        // Earlier builds saved the opt-in and account but not the selected tab.
        desk.visible = mode == .irisPaper || (mode == nil && defaults.bool(forKey: "oneClickPaper") && desk.selected != nil)
        paper.selected = mode == .brokerPaper
        practice = desk
        settings = AppSettings(defaults: defaults)
        alerts = AlertBook(defaults: defaults)
        watchlists = Watchlists(defaults: defaults, settings: settings)
        self.providers = providers ?? DataProviders(defaults: defaults)
        drawings = DrawingBook(defaults: defaults)
        let library = PresetLibrary(defaults: defaults)
        self.library = library
        let savedHost = IBKRHost.saved(in: defaults)
        host = savedHost
        port = defaults.object(forKey: "port") as? Int ?? savedHost.livePort
        if let data = defaults.data(forKey: "workspaces"),
           let saved = try? JSONDecoder().decode(Saved.self, from: data),
           !saved.workspaces.isEmpty,
           saved.workspaces.allSatisfy({ config in
               config.charts.count >= (config.overview == nil ? config.layout.count : 1)
           }) {
            let restored = saved.workspaces.map { Workspace($0, defaults: defaults, library: library) }
            // A stale tab or pane index should never discard otherwise usable charts and drawing IDs.
            let selected = restored.indices.contains(saved.selected) ? saved.selected : 0
            var repair = selected != saved.selected || saved.workspaces.contains { $0.drawingID == nil }
            for workspace in restored where !workspace.visible.indices.contains(workspace.focus) {
                workspace.focus = 0
                repair = true
            }
            workspaces = restored
            current = restored[selected]
            if repair { save() }
        } else {
            let first = ChartPane(store: MarketStore(defaults: defaults, library: library))
            let workspace = Workspace(name: "Main", panes: [first])
            workspaces = [workspace]
            current = workspace
            if defaults.data(forKey: "workspaces") == nil { save() }
        }
        alerts.changed = { [weak self] added in
            guard let self else { return }
            if let added { signalCursors[added.id] = nil }
            syncWatchFeeds()
            if let added, !added.metric.usesBars, let feed = alertStore(added.symbol) { checkAlert(feed, at: .now) }
        }
        watchlists.changed = { [weak self] in self?.syncWatchFeeds() }
        settings.favoritesChanged = { [weak self] in self?.schedulePreload() }
        self.providers.priceModeChanged = { [weak self] in
            for store in self?.activeStores ?? [] where store.provider == .marketData {
                store.resetMidpoint()
            }
            self?.syncWatchFeeds()
        }
        self.providers.changed = { [weak self] replaced, ticker in
            guard let self else { return }
            self.endReview()
            self.syncWatchFeeds()
            for store in self.activeStores {
                let affected = store.provider == replaced && (ticker == nil || ticker == store.instrument.id)
                store.refreshProvider(replaced: affected)
            }
            self.schedulePreload()
        }
        practice.subscriptionsChanged = { [weak self] in
            self?.syncPracticeFeeds()
            self?.schedulePreload()
        }
        for workspace in workspaces {
            for pane in workspace.panes + workspace.windows { observe(pane) }
        }
        for pane in current.active where pane.store.series.candles.isEmpty || self.providers.provider(for: pane.store.instrument) != .automatic {
            start(pane)
        }
        syncWatchFeeds()
    }

    @ObservationIgnored private var syncingOverview = false

    private func syncOverview(from pane: ChartPane) {
        guard !syncingOverview else { return }
        if current.overview != nil, current.panes.contains(where: { $0 === pane }) {
            syncingOverview = true
            let source = pane.store
            for other in current.panes where other !== pane {
                let target = other.store
                if target.interval != source.interval { target.select(target.instrument, source.interval) }
                if target.chartHours != source.chartHours { target.chartHours = source.chartHours }
                if target.presets.current != source.presets.current { target.presets.current = source.presets.current }
            }
            syncingOverview = false
        }
        save()
    }

    private func observe(_ pane: ChartPane) {
        pane.store.providers = providers
        pane.store.alertTick = { [weak self] store, now in self?.checkAlert(store, at: now) }
        pane.store.demoTick = { [weak self] store, date in
            guard let self, self.store === store, let quote = store.practiceQuote(at: date) else { return }
            for account in self.practice.accounts where account.source == .demo {
                let plan = self.practice.runs[account.id]?.plan
                self.practice.observe(quote, now: Int(date.timeIntervalSince1970), account: account.id,
                                      bars: plan?.interval == store.interval ? store.forwardBars : nil)
            }
        }
        pane.store.onSelection = { [weak self, weak pane] symbolChanged in
            guard let self, let pane else { return }
            if symbolChanged, let group = pane.linkGroup, current.active.contains(where: { $0 === pane }) {
                for other in current.panes + current.windows where other.linkGroup == group && other !== pane {
                    let active = current.active.contains { $0 === other }
                    other.store.loadInstrument(pane.store.instrument, active: active)
                }
            }
            syncOverview(from: pane)
        }
        pane.store.presets.onChange = { [weak self, weak pane] in
            if let pane { self?.syncOverview(from: pane) }
        }
    }

    func setLinkGroup(_ group: LinkGroup?, for pane: ChartPane) {
        guard pane.linkGroup != group, current.active.contains(where: { $0 === pane }) else { return }
        if let group, let instrument = current.instrument(for: group), instrument != pane.store.instrument {
            pane.store.loadInstrument(instrument, active: true)
        }
        pane.linkGroup = group
        save()
    }

    private func save() {
        syncWatchFeeds()
        if practice.visible { syncPracticeFeeds() }
        guard let index = workspaces.firstIndex(where: { $0 === current }) else { return }
        let state = Saved(selected: index, workspaces: workspaces.map(\.configuration))
        defaults.set(try? JSONEncoder().encode(state), forKey: "workspaces")
    }

    private func newPane(_ setup: ChartSetup) -> ChartPane {
        let pane = ChartPane(store: MarketStore(defaults: defaults, library: library, chart: setup))
        observe(pane)
        return pane
    }

    func focus(_ index: Int) {
        guard current.visible.indices.contains(index), index != current.focus else { return }
        current.focus = index
        save()
    }

    func setLayout(_ layout: ChartLayout) {
        let before = current.layout.count
        guard current.overview == nil, layout != current.layout else { return }
        while current.panes.count < layout.count {
            current.panes.append(additionalPane())
        }
        if layout.count < before {
            for pane in current.panes[layout.count..<before] { pane.store.stop() }
            current.focus = min(current.focus, layout.count - 1)
        }
        current.layout = layout
        for pane in current.visible.dropFirst(before) { start(pane) }
        if current.crosshairSync == true { current.timeline.setEnabled(current.syncEnabled) }
        save()
    }

    private func additionalPane() -> ChartPane {
        let chosen = current.selected.setup
        if current.overview != nil { return newPane(chosen) }
        let used = (current.panes + current.windows).filter { $0.setup.symbol == chosen.symbol }.map { $0.setup.interval }
        let interval = [Interval.fifteen, .hour, .day, .five, .fourHours, .minute].first { !used.contains($0) }
        return newPane(ChartSetup(symbol: chosen.symbol, interval: interval ?? chosen.interval,
                                  indicators: chosen.indicators, chartHours: chosen.chartHours))
    }

    func addWindow() {
        let pane = additionalPane()
        current.windows.append(pane)
        start(pane)
        save()
        windowsChanged?()
    }

    func positionWindow(_ pane: ChartPane, frame: String) {
        guard pane.windowFrame != frame else { return }
        pane.windowFrame = frame
        save()
    }

    func closeWindow(_ pane: ChartPane) {
        pane.store.stop()
        current.windows.removeAll { $0 === pane }
        save()
    }

    func canName(_ name: String, renaming: Bool) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !workspaces.contains {
            (!renaming || $0 !== current) && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    func nameWorkspace(_ name: String, renaming: Bool) {
        guard canName(name, renaming: renaming) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if renaming {
            current.name = trimmed
            save()
        } else {
            let workspace = Workspace(name: trimmed, panes: [newPane(current.selected.setup)])
            workspaces.append(workspace)
            select(workspace)
        }
    }

    func createOverview(_ name: String, instruments: [Instrument]) {
        guard canName(name, renaming: false), let first = instruments.first else { return }
        var indicators = Indicators()
        indicators.clear()
        indicators.ribbon = true
        indicators.averages = [MovingAverage(id: 1, kind: .ema, length: 20, color: 0x7055dd)]
        settings.remember(first)
        let setup = ChartSetup(symbol: first.id, interval: .fifteen, indicators: indicators, chartHours: .extended)
        let workspace = Workspace(name: name.trimmingCharacters(in: .whitespacesAndNewlines), panes: [newPane(setup)])
        workspace.overview = OverviewOptions()
        workspaces.append(workspace)
        select(workspace)
        addTickers(Array(instruments.dropFirst()))
    }

    func addTickers(_ instruments: [Instrument]) {
        guard current.overview != nil, !instruments.isEmpty else { return }
        var ids = Set(current.panes.map { $0.store.instrument.id })
        let template = current.selected.setup
        for instrument in instruments where ids.insert(instrument.id).inserted {
            settings.remember(instrument)
            let pane = newPane(ChartSetup(symbol: instrument.id, interval: template.interval,
                                          indicators: template.indicators, chartHours: template.chartHours))
            current.panes.append(pane)
            start(pane)
        }
        current.maximized = false
        save()
    }

    func removeTile(_ pane: ChartPane) {
        guard current.overview != nil, current.panes.count > 1,
              let index = current.panes.firstIndex(where: { $0 === pane }) else { return }
        let selected = current.selected
        pane.store.stop()
        pane.plot.link(nil)
        current.panes.remove(at: index)
        current.focus = current.panes.firstIndex { $0 === selected } ?? min(index, current.panes.count - 1)
        if selected === pane { current.maximized = false }
        save()
    }

    func moveTile(_ pane: ChartPane, to index: Int) {
        guard current.overview != nil, current.panes.indices.contains(index),
              let from = current.panes.firstIndex(where: { $0 === pane }), from != index else { return }
        let selected = current.selected
        current.panes.remove(at: from)
        current.panes.insert(pane, at: index)
        current.focus = current.panes.firstIndex { $0 === selected }!
        save()
    }

    func setCrosshairSync(_ enabled: Bool) {
        if current.overview != nil {
            updateOverview(sync: enabled)
        } else {
            current.crosshairSync = enabled
            current.timeline.setEnabled(current.syncEnabled)
            save()
        }
    }

    func updateOverview(line: Bool? = nil, bars: Int? = nil, showDrawings: Bool? = nil, sync: Bool? = nil) {
        guard var options = current.overview else { return }
        if let line { options.line = line }
        if let showDrawings { options.showDrawings = showDrawings }
        if let sync {
            options.sync = sync
            current.timeline.setEnabled(sync)
        }
        if let bars {
            options.bars = min(160, max(16, bars))
            for pane in current.panes { pane.plot.reset() }
        }
        current.overview = options
        save()
    }

    func duplicate(_ workspace: Workspace) {
        guard let index = workspaces.firstIndex(where: { $0 === workspace }) else { return }
        let copy = Workspace(workspace.configuration, defaults: defaults, library: library, copy: true)
        drawings.duplicateWorkspace(workspace.drawingID, as: copy.drawingID)
        let base = "\(workspace.name) Copy"
        copy.name = base
        var suffix = 2
        while !canName(copy.name, renaming: false) {
            copy.name = "\(base) \(suffix)"
            suffix += 1
        }
        for pane in copy.panes + copy.windows { observe(pane) }
        workspaces.insert(copy, at: index + 1)
        select(copy)
    }

    func move(_ workspace: Workspace, to index: Int) {
        guard workspaces.indices.contains(index),
              let from = workspaces.firstIndex(where: { $0 === workspace }), from != index else { return }
        workspaces.remove(at: from)
        workspaces.insert(workspace, at: index)
        save()
    }

    func select(_ workspace: Workspace) {
        guard current !== workspace else { return }
        if current.syncEnabled { current.timeline.clear() }
        for pane in current.active { pane.store.stop() }
        current = workspace
        for pane in current.active { start(pane) }
        save()
        windowsChanged?()
    }

    func cycle(_ step: Int) {
        guard let index = workspaces.firstIndex(where: { $0 === current }) else { return }
        select(workspaces[(index + step + workspaces.count) % workspaces.count])
    }

    func removeCurrent() {
        guard workspaces.count > 1, let index = workspaces.firstIndex(where: { $0 === current }) else { return }
        if current.drawingID == smartList { smartList = nil }
        drawings.removeWorkspace(current.drawingID)
        workspaces.remove(at: index)
        select(workspaces[min(index, workspaces.count - 1)])
    }

    private func start(_ pane: ChartPane) {
        pane.store.isOverview = current.overview != nil && current.panes.contains { $0 === pane }
        start(pane.store)
    }

    private func start(_ store: MarketStore) {
        if let broker {
            store.beginConnection(broker)
            if ready { store.receive(BrokerEvent(kind: "ready")) }
        } else if offline {
            store.beginConnection()
            store.receive(BrokerEvent(kind: "disconnect"))
        } else {
            store.useDemo()
        }
    }

    func savedPort(for app: IBKRHost) -> Int {
        if app == host { return port }
        return defaults.object(forKey: app.portKey) as? Int ?? app.livePort
    }

    func connect(host: IBKRHost, port: Int, openGateway: Bool = false) {
        guard !sleeping, (1...65535).contains(port), port != paper.port else { return }
        providers.offlineDemo = false
        stopPrimary()
        defaults.set(self.port, forKey: self.host.portKey)
        self.host = host
        self.port = port
        defaults.set(host.rawValue, forKey: "ibkrHost")
        defaults.set(port, forKey: host.portKey)
        defaults.set(port, forKey: "port")
        gatewayUnavailable = false
        if openGateway && host == .gateway && !IBGateway.running {
            launchTask = Task { [weak self] in
                let app = await IBGateway.installedApp()
                guard !Task.isCancelled, let self, !self.ready, !IBGateway.running else { return }
                self.gatewayUnavailable = app.map { NSWorkspace.shared.open($0) } != true
            }
        }
        beginSession()
    }

    private func beginSession() {
        offline = false
        let session = Broker()
        broker = session
        for store in activeStores {
            if store.provider != .automatic && providers.provider(for: store.instrument) == store.provider {
                store.attachBroker(session)
            } else {
                start(store)
            }
        }
        syncWatchFeeds()
        do {
            try startBroker(session, port) { [weak self, weak session] message in
                guard let self, let session, self.broker === session else { return }
                self.receive(message)
            }
        } catch {
            disconnect("Broker helper missing. Run the bundled Iris.app.")
        }
    }

    func receive(_ event: BrokerEvent) {
        if event.kind == "ready" {
            established = true
            ready = true
            portfolio.connect(broker)
            syncPracticeFeeds()
            schedulePreload()
            retryDelay = 0
        }
        if event.kind == "accounts" || event.kind == "portfolio" {
            portfolio.receive(event)
            return
        }
        if event.id > 0, let scanWarmup, scanWarmup.requestID == event.id {
            scanWarmup.receive(event)
            return
        }
        if event.id > 0, let preloading, preloading.requestID == event.id {
            preloading.receive(event)
            return
        }
        if event.id > 0, let pair = practiceFeeds.first(where: { $0.value.requestID == event.id }) {
            receivePractice(event, key: pair.key, feed: pair.value)
            return
        }
        if event.id > 0, let reviewFeed, reviewFeed.requestID == event.id {
            reviewFeed.receive(event)
            return
        }
        if event.kind == "ready" || event.kind == "disconnect" {
            reviewFeed?.receive(event)
            for feed in signalFeeds.values { feed.receive(event) }
            for feed in watchFeeds.values { feed.receive(event) }
        } else if event.id > 0, let feed = signalFeeds.values.first(where: { $0.requestID == event.id }) {
            feed.receive(event)
            return
        } else if event.id > 0, let feed = watchFeeds.values.first(where: { $0.requestID == event.id }) {
            feed.receive(event)
            return
        }
        for pane in current.active { pane.store.receive(event) }
        if event.kind == "disconnect" {
            let retry = (host == .gateway || established) && broker != nil
            let delay = retryDelay == 0 ? 3 : min(30, retryDelay * 2)
            offline = true
            endSession()
            guard retry else { return }
            retryDelay = delay
            retryTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled, self?.sleeping == false else { return }
                self?.beginSession()
            }
        }
    }

    // The helper receives a broker heartbeat even when no instrument trades.
    func checkConnection(at now: Date) {
        guard let broker, now.timeIntervalSince(broker.lastResponse) > MarketStore.freshness else { return }
        receive(BrokerEvent(kind: "disconnect", detail: "No response from the broker for over 90 seconds."))
    }

    func willSleep() {
        guard !sleeping else { return }
        sleeping = true
        resetScans()
        signalCursors.removeAll()
        providers.credits.sleeping = true
        if paper.port != nil { paper.disconnect("Mac went to sleep. Reconnect paper trading manually.") }
        resumeBroker = broker != nil || retryDelay > 0
        guard resumeBroker else { return }
        offline = true
        cancelPendingConnection()
        endSession()
        for store in activeStores { store.receive(BrokerEvent(kind: "disconnect", detail: "Mac asleep")) }
    }

    func didWake() {
        guard sleeping else { return }
        alerts.expire(at: .now)
        sleeping = false
        providers.credits.sleeping = false
        guard resumeBroker else { return }
        resumeBroker = false
        beginSession()
    }

    func disconnect(_ reason: String = "Disconnected") {
        offline = true
        stopPrimary()
        for store in activeStores { store.receive(BrokerEvent(kind: "disconnect", detail: reason)) }
    }

    func useDemo() {
        stopPrimary()
        providers.offlineDemo = true
        offline = false
        for store in activeStores { store.useDemo() }
        syncWatchFeeds()
    }

    func stop() {
        endReview()
        scanLoop?.cancel()
        scanLoop = nil
        resetScans()
        signalLoop?.cancel()
        signalLoop = nil
        for feed in signalFeeds.values { feed.stop() }
        signalFeeds.removeAll()
        signalStores.removeAll()
        alerts.changed = nil
        watchlists.changed = nil
        for feed in watchFeeds.values { feed.stop() }
        watchFeeds.removeAll()
        practice.subscriptionsChanged = nil
        settings.favoritesChanged = nil
        for id in Array(practice.runs.keys) { practice.stop(id) }
        paper.disconnect()
        stopPrimary()
        for pane in current.active where pane.store.provider != .automatic { pane.store.stop() }
    }

    private func stopPrimary() {
        established = false
        resumeBroker = false
        cancelPendingConnection()
        endSession()
    }

    private func cancelPendingConnection() {
        launchTask?.cancel()
        launchTask = nil
        retryTask?.cancel()
        retryTask = nil
        retryDelay = 0
    }

    private func endSession() {
        resetScans()
        stopPreload()
        practice.suspendPrices()
        for feed in practiceFeeds.values { feed.stop() }
        practiceFeeds.removeAll()
        practiceUsers.removeAll()
        portfolio.connect(nil)
        for store in activeStores where store.provider == .automatic { store.stop() }
        broker?.stop()
        broker = nil
        ready = false
    }
}

// Charts, watchlists and alerts share feeds. An enabled alert can keep a
// listing subscribed after both the sidebar and the quick chart close.
extension StudioModel {
    private var activeStores: [MarketStore] {
        var stores = current.active.map(\.store) + watchFeeds.values + signalFeeds.values
        if let reviewFeed { stores.append(reviewFeed) }
        return stores
    }

    func beginReview(_ hit: AlertHit, item: Instrument) {
        endReview()
        guard alertSource(for: item) == hit.rule.source else { return }
        var studies = Indicators()
        studies.clear()
        let setup = hit.rule.signal?.setup(item) ?? ChartSetup(symbol: item.id, interval: hit.interval, indicators: studies)
        let feed = MarketStore(defaults: defaults, library: library, chart: setup)
        feed.providers = providers
        feed.signalOnly = true
        reviewFeed = feed
        start(feed)
    }

    func endReview() {
        reviewFeed?.stop()
        reviewFeed = nil
    }

    private var watchedCharts: [String: MarketStore] {
        var charts = [String: MarketStore]()
        for pane in current.active {
            let candidate = pane.store
            let id = candidate.instrument.id
            // Prefer intraday bars for the sparkline. Reuse an existing paid page or CSV at any interval.
            if !candidate.interval.isIntraday {
                let provider = providers.provider(for: candidate.instrument)
                guard provider == .marketData || provider == .csv else { continue }
            }
            if let existing = charts[id] {
                if existing.interval.isIntraday != candidate.interval.isIntraday {
                    if existing.interval.isIntraday { continue }
                } else if candidate !== store { continue }
            }
            charts[id] = candidate
        }
        return charts
    }

    var watchStores: [MarketStore] {
        guard watchlists.visible else { return [] }
        if let tab = workspaces.first(where: { $0.drawingID == smartList }) { return scanStores(tab) }
        let charts = watchedCharts
        return watchlists.current.symbols.compactMap { charts[$0] ?? watchFeeds[$0] }
    }

    func includingWatchlist(_ stores: [MarketStore]) -> [MarketStore] {
        var seen = Set(stores.map(ObjectIdentifier.init))
        let visible = watchlists.studioVisible && current.scan != nil ? scanStores(current) : []
        return stores + (watchStores + visible).filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    private func syncWatchFeeds() {
        let scans = activeScans
        if !scans.isEmpty || scanLoop != nil { syncScans(scans) }
        guard !scans.isEmpty || watchlists.visible || !watchFeeds.isEmpty || !alerts.rules.isEmpty || !signalStores.isEmpty else { return }
        defer { syncSignalFeeds() }
        let charts = watchedCharts
        var needed = watchlists.visible && smartList == nil ? watchlists.items.filter { charts[$0.id] == nil } : []
        var scanIDs = Set<String>()
        for workspace in scans {
            for item in scanItems(workspace) {
                // A background badge or monitor cannot use delayed bars.
                if workspace !== current && !(watchlists.visible && workspace.drawingID == smartList) &&
                    providers.provider(for: item) == .marketData { continue }
                guard scanIDs.insert(item.id).inserted else { continue }
                if scanChart(item, preferred: charts[item.id]) != nil { continue }
                if !needed.contains(where: { $0.id == item.id }) { needed.append(item) }
            }
        }
        let visible = Set(needed.map(\.id))
        var ids = visible
        let active = Set(current.active.map { $0.store.instrument.id })
        for rule in alerts.rules where rule.enabled && !rule.metric.usesBars && !active.contains(rule.symbol) && !ids.contains(rule.symbol) {
            guard let item = Instrument.find(rule.symbol, names: settings.symbolNames),
                  alertSource(for: item) == rule.source else { continue }
            // The candle monitor already receives the same listing's last trades.
            if alerts.rules.contains(where: {
                $0.enabled && $0.metric.usesBars && $0.symbol == rule.symbol && $0.source == rule.source && $0.valid
            }) { continue }
            ids.insert(rule.symbol)
            needed.append(item)
        }
        for id in Array(watchFeeds.keys) where !ids.contains(id) {
            watchFeeds.removeValue(forKey: id)?.stop()
        }
        for item in needed {
            let interval = providers.provider(for: item) == .csv ? providers.imports[item.id]?.interval ?? .fifteen : scanIDs.contains(item.id) ? .five : .fifteen
            let pricesOnly = !visible.contains(item.id) && providers.provider(for: item) == .marketData
            let quotesOnly = !visible.contains(item.id) && alertSource(for: item) == .broker
            if let feed = watchFeeds[item.id], feed.interval == interval, feed.midpointOnly == pricesOnly {
                if feed.quotesOnly != quotesOnly {
                    feed.quotesOnly = quotesOnly
                    start(feed)
                }
                continue
            }
            watchFeeds[item.id]?.stop()
            var indicators = Indicators()
            indicators.clear()
            let setup = ChartSetup(symbol: item.id, interval: interval, indicators: indicators)
            let feed = MarketStore(defaults: defaults, library: library, chart: setup)
            feed.providers = providers
            feed.isOverview = true
            feed.midpointOnly = pricesOnly
            feed.quotesOnly = quotesOnly
            feed.alertTick = { [weak self] store, now in self?.checkAlert(store, at: now) }
            watchFeeds[item.id] = feed
            start(feed)
        }
    }

    private func syncSignalFeeds() {
        guard !signalStores.isEmpty || alerts.rules.contains(where: { $0.enabled && $0.metric.usesBars }) else { return }
        let charts = current.active.map(\.store) + watchFeeds.values
        var assigned = [UUID: MarketStore]()
        var needed = [SignalFeedKey: MarketStore]()
        for rule in alerts.rules where rule.enabled && rule.metric.usesBars {
            guard let spec = rule.signal, let item = Instrument.find(rule.symbol, names: settings.symbolNames),
                  rule.valid, alertSource(for: item) == rule.source else { continue }
            let key = spec.feedKey(item)
            if let visible = charts.first(where: { $0.signalKey.covers(key) }) {
                assigned[rule.id] = visible
            } else if let feed = needed[key] ?? signalFeeds[key] {
                assigned[rule.id] = feed
                needed[key] = feed
            } else {
                let feed = MarketStore(defaults: defaults, library: library, chart: spec.setup(item))
                feed.providers = providers
                feed.signalOnly = true
                feed.alertTick = { [weak self] store, now in self?.checkAlert(store, at: now) }
                feed.isOverview = true
                assigned[rule.id] = feed
                needed[key] = feed
                start(feed)
            }
        }
        for (key, feed) in signalFeeds where needed[key] == nil { feed.stop() }
        signalFeeds = needed
        signalStores = assigned
        signalCursors = signalCursors.filter { assigned[$0.key]?.requestID == $0.value.request }
        if assigned.isEmpty {
            signalLoop?.cancel()
            signalLoop = nil
        } else if signalLoop == nil {
            signalLoop = Task { [weak self] in
                while !Task.isCancelled, self != nil {
                    await self?.checkSignals(at: .now)
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
        }
    }

    func checkSignals(at now: Date) async {
        guard !sleeping else { return }
        for rule in alerts.rules where rule.enabled && rule.metric.usesBars {
            guard let spec = rule.signal, let feed = signalStores[rule.id],
                  feed.signalReady(spec, source: rule.source, now: now) else {
                signalCursors[rule.id] = nil
                continue
            }
            if spec.kind == .custom, let study = spec.reference?.instance {
                feed.warmStudy(minutes: study.program?.warmupMinutes ?? 0)
            }
            let request = feed.requestID
            guard let cursor = signalCursors[rule.id], cursor.request == request else {
                signalCursors[rule.id] = SignalCursor(request: request, through: Int(now.timeIntervalSince1970))
                continue
            }
            guard let input = feed.signalInput(spec, after: cursor.through, now: now) else { continue }
            signalCursors[rule.id]?.through = input.end
            let event = await Task.detached(priority: .utility) { spec.result(input) }.value
            guard !Task.isCancelled, !sleeping, signalStores[rule.id] === feed,
                  signalCursors[rule.id]?.through == input.end, request == feed.requestID,
                  feed.signalReady(spec, source: rule.source, now: now), let event else { continue }
            alerts.recordSignal(rule, input: input, event: event, now: now)
        }
    }

    func alertSource(for item: Instrument) -> AlertQuote.Source? {
        switch providers.provider(for: item) {
        case .csv: nil
        case .demo: .demo
        case .automatic: broker == nil && !offline ? .demo : .broker
        case .marketData: providers.hasKey && providers.refresh.hybrid ? .midpoint : nil
        }
    }

    func alertStore(_ symbol: String) -> MarketStore? {
        if let extra = watchFeeds[symbol] { return extra }
        if store.instrument.id == symbol { return store }
        if let chart = current.active.first(where: { $0.store.instrument.id == symbol }) { return chart.store }
        return signalFeeds.values.filter { $0.instrument.id == symbol }.min { $0.requestID < $1.requestID }
    }

    var alertPrices: [MarketStore] {
        let ids = Set(alerts.rules.filter { $0.enabled && $0.source == .midpoint }.map(\.symbol))
        return ids.compactMap { alertStore($0) }.filter { $0.provider == .marketData }
    }

    private func checkAlert(_ feed: MarketStore, at now: Date) {
        guard !sleeping, !alerts.rules.isEmpty, alertStore(feed.instrument.id) === feed,
              let quote = feed.alertQuote(at: now) else { return }
        alerts.observe(quote, for: feed.instrument, now: now, chart: feed)
    }

    func chooseWatchItem(_ item: Instrument) {
        if current.overview != nil {
            if let index = current.panes.firstIndex(where: { $0.store.instrument.id == item.id }) {
                focus(index)
            } else {
                addTickers([item])
                focus(current.panes.count - 1)
            }
        } else {
            store.select(item, store.interval)
        }
    }

    func overviewFromWatchlist() {
        let base = watchlists.current.name
        var name = base, n = 2
        while !canName(name, renaming: false) {
            name = "\(base) \(n)"
            n += 1
        }
        createOverview(name, instruments: watchlists.items)
    }
}

// One historical snapshot at a time. This store has no quote subscription,
// simulation, account or execution callbacks. Only its completed bars are shared.
extension StudioModel {
    struct Preload: Hashable {
        let symbol: String
        let interval: Interval
    }

    var preloadTargets: [Preload] {
        let positions = practice.accounts.filter { $0.source == .live }.flatMap { $0.positions.keys }.sorted()
        var seen = Set<String>()
        return (positions + settings.favorites).filter { symbol in
            guard seen.insert(symbol).inserted, let item = Instrument.find(symbol) else { return false }
            return positions.contains(symbol) || providers.provider(for: item) == .automatic
        }
            .flatMap { symbol in [Interval.minute, .five].map { Preload(symbol: symbol, interval: $0) } }
    }

    private func stopPreload() {
        preloadTask?.cancel()
        preloadTask = nil
        preloading?.stop()
        preloading = nil
    }

    private func schedulePreload() {
        guard ready, let broker, broker.role == .readOnly else { return }
        let targets = preloadTargets
        stopPreload()
        warmed = warmed.filter { targets.contains($0.key) }
        guard !targets.isEmpty else { return }
        preloadTask = Task(priority: .background) { [weak self, weak broker] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self, let broker, self.broker === broker else { return }
                guard !self.current.active.contains(where: { $0.store.awaitingHistory }) else { continue }
                guard let target = targets.first(where: { (self.warmed[$0] ?? .distantPast) <= .now }) else {
                    do { try await Task.sleep(for: .seconds(900)) } catch { return }
                    continue
                }
                if self.current.active.contains(where: {
                    $0.store.instrument.id == target.symbol && $0.store.interval == target.interval &&
                        $0.store.presets.current.waveTrend && !$0.store.wavePending
                }) {
                    self.warmed[target] = .now.addingTimeInterval(3600)
                    continue
                }
                var indicators = Indicators()
                indicators.waveTrend = true
                let chart = ChartSetup(symbol: target.symbol, interval: target.interval, indicators: indicators)
                let feed = MarketStore(defaults: self.defaults, library: self.library, chart: chart)
                feed.preload = true
                feed.historyCache = self.store.historyCache
                self.preloading = feed
                feed.beginConnection(broker)
                feed.receive(BrokerEvent(kind: "ready"))
                let deadline = ContinuousClock.now + .seconds(180)
                while feed.awaitingHistory && ContinuousClock.now < deadline {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    // Yield a newly opened chart's history to its own subscription.
                    if self.current.active.contains(where: {
                        $0.store.instrument.id == target.symbol && $0.store.interval == target.interval && $0.store.wavePending
                    }) { break }
                }
                guard !Task.isCancelled else { return }
                self.warmed[target] = .now.addingTimeInterval(feed.wavePending ? 900 : 6 * 3600)
                feed.stop()
                self.preloading = nil
            }
        }
    }
}

// These are chart subscriptions on the primary read-only feed. A live test
// keeps its original bars when Studio changes workspace, ticker or timeframe.
private struct PracticeFeedKey: Hashable {
    let symbol: String
    let interval: Interval
    let wave, regular, simulate: Bool

    init(_ symbol: String, plan: ForwardPlan?) {
        self.symbol = symbol
        interval = plan?.interval ?? .five
        wave = plan?.strategy.indicators.wave != nil
        regular = plan?.hours == .regular
        simulate = plan != nil
    }
}

extension StudioModel {
    private func syncPracticeFeeds() {
        guard ready, let broker, broker.role == .readOnly, practice.failure == nil else { return }
        var demand: [PracticeFeedKey: [UUID]] = [:]
        for account in practice.accounts where account.source == .live {
            let plan = practice.runs[account.id]?.plan
            if let plan { demand[PracticeFeedKey(plan.symbol, plan: plan), default: []].append(account.id) }
            let pending = (account.limits ?? [:]).values.filter { $0.rejection == nil }.map(\.symbol)
            let symbols = Set(account.positions.keys).union(pending)
            for symbol in symbols where plan?.symbol != symbol {
                demand[PracticeFeedKey(symbol, plan: nil), default: []].append(account.id)
            }
            var conversions = symbols
            if practice.visible, practice.selected?.id == account.id { conversions.insert(store.instrument.id) }
            for symbol in conversions {
                if let pair = Instrument.find(symbol)?.conversionPair(to: account.currency) {
                    let key = PracticeFeedKey(pair, plan: nil)
                    if demand[key] == nil { demand[key] = [] }
                }
            }
        }
        practiceUsers = demand
        for key in Array(practiceFeeds.keys) where demand[key] == nil {
            if practiceFeeds[key]?.instrument.isForex == true { practice.updateForexBook(key.symbol, quote: nil) }
            practiceFeeds.removeValue(forKey: key)?.stop()
        }
        for (key, ids) in demand where practiceFeeds[key] == nil {
            let plan = key.simulate ? ids.first.flatMap { practice.runs[$0]?.plan } : nil
            let setup = ChartSetup(symbol: key.symbol, interval: key.interval, indicators: Indicators(),
                                   simulateHull: key.simulate, strategyIndicators: plan?.strategy.indicators,
                                   strategyExits: plan?.strategy.exits, chartHours: key.regular ? .regular : .extended)
            let feed = MarketStore(defaults: defaults, library: library, chart: setup)
            feed.practiceFeed = true
            feed.quotesOnly = feed.instrument.isForex
            feed.isOverview = true
            practiceFeeds[key] = feed
            feed.beginConnection(broker)
            feed.receive(BrokerEvent(kind: "ready"))
        }
    }

    private func receivePractice(_ event: BrokerEvent, key: PracticeFeedKey, feed: MarketStore) {
        let now = Date()
        feed.receive(event, now: now)
        let users = practiceUsers[key] ?? []
        if event.kind == "contract", let broker {
            let parent = feed.requestID
            for id in users {
                practice.recoverExits(account: id, instrument: feed.instrument,
                                      until: Int(now.timeIntervalSince1970)) { [weak self, weak feed] symbol, side, stamp, days in
                    guard let self, self.broker === broker, let feed, feed.requestID == parent,
                          self.practiceFeeds[key] === feed else { throw CancellationError() }
                    let input = symbol == key.symbol ? feed : self.practiceInput(for: symbol)
                    guard let input else { throw CancellationError() }
                    return try await broker.exitHistory(parent: input.requestID, side: side, stamp: stamp, days: days)
                }
            }
        }
        if event.kind == "history" || event.kind == "snapshot" {
            if key.simulate {
                for id in users { practice.baseline(id, candle: feed.series.candles.last?.time) }
            }
            return
        }
        if feed.instrument.isForex {
            guard ["fxBid", "fxAsk", "type", "quoteError", "contractError", "marketHours"].contains(event.kind) else { return }
            if practice.updateForexBook(key.symbol, quote: feed.practiceQuote(at: now)) {
                for account in practice.accounts where account.source == .live {
                    let symbols = Set(account.positions.keys).union((account.limits ?? [:]).keys)
                    for symbol in symbols where Instrument.find(symbol)?.conversionPair(to: account.currency) == key.symbol {
                        if let current = practiceInput(for: symbol)?.practiceQuote(at: now) {
                            practice.observe(current, now: Int(now.timeIntervalSince1970), account: account.id)
                        }
                    }
                }
            }
        } else if !["last", "tradeTime", "bar"].contains(event.kind) { return }
        guard let quote = feed.practiceQuote(at: now) else { return }
        for id in users {
            practice.observe(quote, now: Int(now.timeIntervalSince1970), account: id, bars: key.simulate ? feed.forwardBars : nil)
        }
    }

    func practiceInput(for plan: ForwardPlan) -> MarketStore? {
        practiceFeeds[PracticeFeedKey(plan.symbol, plan: plan)]
    }

    func practiceInput(for symbol: String) -> MarketStore? {
        practiceFeeds[PracticeFeedKey(symbol, plan: nil)]
    }

    func practiceStatus(_ account: PracticeAccount, at now: Date) -> String {
        guard let run = practice.runs[account.id] else { return "Automation off" }
        if let expiry = run.plan.expiry, expiry != MESRoll(at: Int(now.timeIntervalSince1970)).expiry {
            return "Paused · MES contract rolled"
        }
        if account.source == .demo {
            guard store.source == .demo, store.instrument.id == run.plan.symbol, store.interval == run.plan.interval else {
                return "Paused · select the matching demo chart"
            }
        } else {
            guard let feed = practiceInput(for: run.plan) else { return "Paused · offline" }
            guard feed.practiceQuote(at: now) != nil else { return "Paused · \(feed.quotes(at: now))" }
            if feed.forwardBars == nil { return "Waiting for streaming bars · \(feed.history(at: now))" }
        }
        return run.status
    }
}

// Scanner tabs are also saved smart lists. The main chart remains available
// to the menu bar, even when the current filter has no matches.
extension StudioModel {
    private var activeScans: [Workspace] {
        workspaces.filter { workspace in
            guard let spec = workspace.scan else { return false }
            return spec.monitor || workspace === current || (watchlists.visible && smartList == workspace.drawingID)
        }
    }

    func scanItems(_ workspace: Workspace) -> [Instrument] {
        guard let scan = workspace.scan else { return [] }
        let symbols: [String]
        if let id = scan.list {
            symbols = watchlists.lists.first { $0.id == id }?.symbols ?? []
        } else { symbols = scan.symbols }
        return symbols.compactMap { Instrument.find($0, names: settings.symbolNames) }
    }

    private func canScan(_ store: MarketStore) -> Bool {
        let source = providers.provider(for: store.instrument)
        return source == .marketData || source == .csv || 5.isMultiple(of: store.interval.minutes)
    }

    private func scanChart(_ item: Instrument, preferred: MarketStore?) -> MarketStore? {
        guard let preferred else { return nil }
        if canScan(preferred) { return preferred }
        return current.active.first { $0.store.instrument.id == item.id && canScan($0.store) }?.store
    }

    func scanStores(_ workspace: Workspace) -> [MarketStore] {
        let charts = watchedCharts
        return scanItems(workspace).compactMap { item in
            if let chart = scanChart(item, preferred: charts[item.id]) { return chart }
            return watchFeeds[item.id]
        }
    }

    func createScanner(_ name: String, items: [Instrument], list: UUID? = nil) {
        guard canName(name, renaming: false), let first = items.first else { return }
        var unique = Set<String>()
        let ids = items.filter { unique.insert($0.id).inserted }.map { item in
            settings.remember(item)
            return item.id
        }
        var studies = Indicators()
        studies.clear()
        let chart = ChartSetup(symbol: first.id, interval: .five, indicators: studies)
        let tab = Workspace(name: name.trimmingCharacters(in: .whitespacesAndNewlines), panes: [newPane(chart)])
        tab.scan = ScanSpec(list: list, symbols: list == nil ? ids : [])
        workspaces.append(tab)
        select(tab)
    }

    func editScan(_ tab: Workspace, _ edit: (inout ScanSpec) -> Void) {
        guard var spec = tab.scan else { return }
        let before = spec
        edit(&spec)
        if spec.layout.filters.isEmpty { spec.notifyEntry = false }
        if let key = spec.layout.sort, key != "symbol", !spec.layout.columns.contains(where: { $0.id == key }) {
            spec.layout.sort = nil
        }
        guard spec != before else { return }
        if spec.list != before.list || spec.symbols != before.symbols || spec.layout.filters != before.layout.filters ||
            spec.layout.any != before.layout.any || spec.layout.frames != before.layout.frames ||
            spec.layout.frame != before.layout.frame || spec.layout.trend != before.layout.trend ||
            spec.layout.emaLength != before.layout.emaLength || spec.layout.hullLength != before.layout.hullLength ||
            spec.notifyEntry != before.notifyEntry || spec.notifyTrend != before.notifyTrend {
            tab.scanBaseline = [:]
            tab.readings = []
        }
        tab.scan = spec
        save()
    }

    func saveScanPreset(_ name: String, layout: ScanLayout) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        if let i = scanPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame }) {
            scanPresets[i].layout = layout
        } else {
            scanPresets.append(ScanPreset(name: title, layout: layout))
        }
        defaults.set(try? JSONEncoder().encode(scanPresets), forKey: "scannerPresets")
    }

    func deleteScanPreset(_ id: UUID) {
        scanPresets.removeAll { $0.id == id }
        defaults.set(try? JSONEncoder().encode(scanPresets), forKey: "scannerPresets")
    }

    func openScanChart(_ item: Instrument, frame: Interval) {
        let setup = ChartSetup(symbol: item.id, interval: frame, indicators: store.presets.current, chartHours: .extended)
        let pane = newPane(setup)
        current.windows.append(pane)
        start(pane)
        save()
        windowsChanged?()
    }

    private func resetScans() {
        scanGeneration += 1
        scanWarmup?.stop()
        scanWarmup = nil
        scanHours.removeAll()
        for tab in workspaces where tab.scan != nil {
            tab.readings = []
            tab.scanBaseline = [:]
        }
    }

    private func syncScans(_ scans: [Workspace]) {
        scanGeneration += 1
        for tab in workspaces where tab.scan != nil {
            let ids = Set(scanItems(tab).map(\.id))
            tab.readings.removeAll { !ids.contains($0.id) }
            tab.scanBaseline = tab.scanBaseline.filter { ids.contains($0.key) }
            if !scans.contains(where: { $0 === tab }) {
                tab.readings = []
                tab.scanBaseline = [:]
                tab.scanEngine = ScanEngine()
            }
        }
        if scans.isEmpty {
            scanLoop?.cancel()
            scanLoop = nil
            resetScans()
        } else if scanLoop == nil {
            scanLoop = Task { [weak self] in
                while !Task.isCancelled, self != nil {
                    await self?.checkScans(at: .now)
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
        }
    }

    // One paced, historical-only hourly snapshot per listing supplements the
    // short 5m feed for daily and 4h studies. Never spend extra API credits.
    private func warmScan(_ stores: [MarketStore], now: Date) async {
        guard ready, let broker else { return }
        if let warm = scanWarmup {
            if let feed = stores.first(where: { $0.instrument.id == warm.instrument.id }) {
                if warm.awaitingHistory && now.timeIntervalSince(warm.requested) < 65 { return }
                scanHours[feed.requestID] = warm.series.candles
            }
            warm.stop()
            scanWarmup = nil
        }
        let generation = scanGeneration
        var missing: MarketStore?
        for store in stores where store.source == .connected && !store.awaitingHistory &&
            !store.series.candles.isEmpty && scanHours[store.requestID] == nil {
            let request = store.requestID
            let cached = await store.cachedScanHours(at: now)
            guard !Task.isCancelled, generation == scanGeneration, request == store.requestID else { return }
            if let cached { scanHours[request] = cached }
            else { missing = store; break }
        }
        guard let next = missing else { return }
        var studies = Indicators()
        studies.clear()
        let chart = ChartSetup(symbol: next.instrument.id, interval: .hour, indicators: studies)
        let feed = MarketStore(defaults: defaults, library: library, chart: chart)
        feed.preload = true
        feed.scannerHistory = true
        feed.isOverview = true
        feed.historyCache = next.historyCache
        scanWarmup = feed
        feed.beginConnection(broker)
        feed.receive(BrokerEvent(kind: "ready"))
    }

    func checkScans(at now: Date) async {
        guard !sleeping else { return }
        let generation = scanGeneration
        let tabs = activeScans
        let long = tabs.filter { $0.scan?.layout.needsLongHistory == true }.flatMap { scanStores($0) }
        let requested = Set(long.map(\.requestID))
        scanHours = scanHours.filter { requested.contains($0.key) }
        await warmScan(long, now: now)
        guard !Task.isCancelled, generation == scanGeneration else { return }
        for tab in tabs {
            guard let spec = tab.scan else { continue }
            let stores = scanStores(tab)
            let minutes = spec.layout.references.compactMap { $0.instance.program?.warmupMinutes }.max() ?? 0
            if minutes > 0 {
                // Start at most one new symbol per scan cycle.
                for store in stores { if store.warmStudy(minutes: minutes) { break } }
            }
            let inputs = stores.map { $0.scanSample(at: now, hours: scanHours[$0.requestID] ?? []) }
            await tab.scanEngine.retain(Set(inputs.map(\.request)))
            let rows = await tab.scanEngine.rows(inputs, layout: spec.layout)
            guard !Task.isCancelled, !sleeping, generation == scanGeneration,
                  inputs.map(\.request) == stores.map(\.requestID) else { return }
            if tab.readings != rows { tab.readings = rows }
            let hits = tab.scanEvents(rows, at: now)
            if !hits.isEmpty { alerts.recordScan(hits, at: now) }
        }
    }
}
