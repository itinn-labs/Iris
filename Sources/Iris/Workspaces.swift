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
        var drawingID: UUID?
        var crosshairSync: Bool?
    }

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
    func instrument(for group: LinkGroup) -> Instrument? {
        (panes + windows).first { $0.linkGroup == group }?.store.instrument
    }

    var configuration: Configuration {
        Configuration(name: name, layout: layout, focus: focus, charts: panes.map(\.setup), windows: windows.map(\.setup),
                      overview: overview, drawingID: drawingID, crosshairSync: crosshairSync)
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
    private let library: PresetLibrary
    let settings: AppSettings
    let providers: DataProviders
    let marketRefresh = MarketRefresh()
    let drawings: DrawingBook
    let portfolio = PortfolioStore()
    let paper: PaperSession
    let practice: IrisPaper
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

    func accountOverlay(for instrument: Instrument) -> AccountOverlay {
        if tradesHidden { return AccountOverlay(hidden: true) }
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
            }
            return result
        case .irisPaper:
            var result = AccountOverlay()
            if practice.showChart {
                practice.addOverlay(to: &result, instrument: instrument, source: simulated ? .demo : .live)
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
        settings.favoritesChanged = { [weak self] in self?.schedulePreload() }
        self.providers.priceModeChanged = { [weak self] in
            for pane in self?.current.active ?? [] where pane.store.provider == .marketData {
                pane.store.resetMidpoint()
            }
        }
        self.providers.changed = { [weak self] replaced, ticker in
            guard let self else { return }
            for pane in self.current.active {
                let store = pane.store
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
        drawings.removeWorkspace(current.drawingID)
        workspaces.remove(at: index)
        select(workspaces[min(index, workspaces.count - 1)])
    }

    private func start(_ pane: ChartPane) {
        pane.store.isOverview = current.overview != nil && current.panes.contains { $0 === pane }
        if let broker {
            pane.store.beginConnection(broker)
            if ready { pane.store.receive(BrokerEvent(kind: "ready")) }
        } else if offline {
            pane.store.beginConnection()
            pane.store.receive(BrokerEvent(kind: "disconnect"))
        } else {
            pane.store.useDemo()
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
        for pane in current.active {
            let store = pane.store
            if store.provider != .automatic && providers.provider(for: store.instrument) == store.provider {
                store.attachBroker(session)
            } else {
                start(pane)
            }
        }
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
        if event.id > 0, let preloading, preloading.requestID == event.id {
            preloading.receive(event)
            return
        }
        if event.id > 0, let pair = practiceFeeds.first(where: { $0.value.requestID == event.id }) {
            receivePractice(event, key: pair.key, feed: pair.value)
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
        providers.credits.sleeping = true
        if paper.port != nil { paper.disconnect("Mac went to sleep. Reconnect paper trading manually.") }
        resumeBroker = broker != nil || retryDelay > 0
        guard resumeBroker else { return }
        offline = true
        cancelPendingConnection()
        endSession()
        for pane in current.active { pane.store.receive(BrokerEvent(kind: "disconnect", detail: "Mac asleep")) }
    }

    func didWake() {
        guard sleeping else { return }
        sleeping = false
        providers.credits.sleeping = false
        guard resumeBroker else { return }
        resumeBroker = false
        beginSession()
    }

    func disconnect(_ reason: String = "Disconnected") {
        offline = true
        stopPrimary()
        for pane in current.active { pane.store.receive(BrokerEvent(kind: "disconnect", detail: reason)) }
    }

    func useDemo() {
        stopPrimary()
        providers.offlineDemo = true
        offline = false
        for pane in current.active { pane.store.useDemo() }
    }

    func stop() {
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
        stopPreload()
        practice.suspendPrices()
        for feed in practiceFeeds.values { feed.stop() }
        practiceFeeds.removeAll()
        practiceUsers.removeAll()
        portfolio.connect(nil)
        for pane in current.active where pane.store.provider == .automatic { pane.store.stop() }
        broker?.stop()
        broker = nil
        ready = false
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
            for symbol in Set(account.positions.keys).union(pending) where plan?.symbol != symbol {
                demand[PracticeFeedKey(symbol, plan: nil), default: []].append(account.id)
            }
        }
        practiceUsers = demand
        for key in Array(practiceFeeds.keys) where demand[key] == nil {
            practiceFeeds.removeValue(forKey: key)?.stop()
        }
        for (key, ids) in demand where practiceFeeds[key] == nil {
            let plan = key.simulate ? ids.first.flatMap { practice.runs[$0]?.plan } : nil
            let setup = ChartSetup(symbol: key.symbol, interval: key.interval, indicators: Indicators(),
                                   simulateHull: key.simulate, strategyIndicators: plan?.strategy.indicators,
                                   strategyExits: plan?.strategy.exits, chartHours: key.regular ? .regular : .extended)
            let feed = MarketStore(defaults: defaults, library: library, chart: setup)
            feed.practiceFeed = true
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
        if event.kind == "history" || event.kind == "snapshot" {
            if key.simulate {
                for id in users { practice.baseline(id, candle: feed.series.candles.last?.time) }
            }
            return
        }
        guard ["last", "tradeTime", "bar"].contains(event.kind), let quote = feed.practiceQuote(at: now) else { return }
        for id in users {
            practice.observe(quote, now: Int(now.timeIntervalSince1970), account: id, bars: key.simulate ? feed.forwardBars : nil)
        }
    }

    func practiceInput(for plan: ForwardPlan) -> MarketStore? {
        practiceFeeds[PracticeFeedKey(plan.symbol, plan: plan)]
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
