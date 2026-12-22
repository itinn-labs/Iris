import SwiftUI
import Testing
@testable import Iris

// Exercise actual SwiftUI/AppKit layout on a Mac with synthetic stores and isolated preferences.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func experiencePreviews() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRIS_UI_DIR"]))
    let savedIcon = NSApp.applicationIconImage
    if let icon = NSImage(contentsOf: output.appendingPathComponent("icon.png")) { NSApp.applicationIconImage = icon }
    defer { NSApp.applicationIconImage = savedIcon }
    func render<V: View>(_ root: V, _ name: String, dark: Bool = false) async throws {
        let view = NSHostingView(rootView: root)
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.frame.size = view.fittingSize
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        try await Task.sleep(for: .milliseconds(90))
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
    }
    for page in [WelcomeView.Page.home, .broker, .market, .csv] {
        let welcome = WelcomeView(model: model, firstLaunch: true, openStudio: {}, openSettings: { _ in }, page: page)
        try await render(welcome, "welcome-\(page)")
        if page == .home { try await render(welcome, "welcome-dark", dark: true) }
    }
    for page in AppSettings.Page.allCases {
        model.settings.page = page
        try await render(SettingsView(settings: model.settings, model: model), "settings-\(page)")
    }
    let studio = Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}).frame(width: 825, height: 490)
    let quick = Dashboard(model: model, compact: true, openSettings: {}, openStudio: {})
    try await render(Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}).frame(width: 1160, height: 735),
                     "studio-indicators", dark: true)
    model.store.simulateHull = true
    try await render(StrategyPanel(store: model.store, plot: model.current.selected.plot,
                                   accent: .indigo, settings: model.settings).padding(), "strategy", dark: true)
    model.store.simulateHull = false
    model.prepareFirstChart()
    try await render(studio, "first-studio")
    try await render(quick, "first-quick", dark: true)
    try await render(ConnectionPanel(model: model, store: model.store, openSettings: {}).padding(), "connection")
    try await render(IndicatorPanel(presets: model.store.presets, instrument: model.store.instrument,
                                    interval: model.store.interval).padding(), "indicators")
    try await render(WorkspaceSetup(model: model, creating: false).padding(), "add-symbols")
    try await render(GestureHelp().padding(), "help")
    model.portfolio.toggle()
    try await render(studio, "no-portfolio")
    model.portfolio.toggle()
    model.explore()
    try await render(Dashboard(model: model, compact: false, openSettings: {}, openStudio: {}).frame(width: 1440, height: 900), "sample-wide")
    try await render(studio, "sample", dark: true)
    model.select(model.workspaces[0])
    model.disconnect()
    try await render(studio, "offline")
    model.providers.setUS(.marketData)
    model.store.select(Instrument.catalog[1], .day)
    try await Task.sleep(for: .milliseconds(50))
    try await render(studio, "missing-key")
    try await render(quick, "missing-quick", dark: true)
    try await render(ConnectionPanel(model: model, store: model.store, openSettings: {}).padding(), "missing-connection")
}

@Test @MainActor func freshProfileAndSampleOverview() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(StudioModel.needsWelcome(defaults))
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    #expect(!StudioModel.needsWelcome(defaults))
    #expect(model.canExplore)
    model.explore()
    model.explore()
    #expect(model.workspaces.map(\.name) == ["Main", "Stocks"])
    #expect(model.current.overview != nil)
    #expect(model.current.panes.map { $0.store.instrument.id } == ["AAPL", "MSFT", "NVDA", "QQQ"])
    #expect(model.current.panes.allSatisfy { $0.store.source == .demo && !$0.store.series.candles.isEmpty })
    #expect(model.workspaces[0].selected.store.instrument.symbol == "MES")
    let reopened = StudioModel(defaults: defaults)
    defer { reopened.stop() }
    #expect(reopened.current.name == "Stocks" && !reopened.canExplore)
    #expect(reopened.providers.us == .automatic && !reopened.settings.connectAtLaunch)
}

@Test @MainActor func existingUsersKeepTheirSources() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("SPY", forKey: "symbol")
    #expect(!StudioModel.needsWelcome(defaults))
    let model = StudioModel(defaults: defaults)
    defer { model.stop() }
    model.providers.set(.marketData, for: Instrument.catalog[1])
    #expect(!model.canExplore)
    model.explore()
    model.startMarketData()
    #expect(model.store.instrument.symbol == "SPY" && model.workspaces.count == 1)
    #expect(model.providers.provider(for: Instrument.catalog[1]) == .marketData)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func welcomeNavigation() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let app = AppDelegate(defaults: defaults)
    let savedMenu = NSApp.mainMenu
    let policy = NSApp.activationPolicy()
    defer {
        app.welcomeWindow?.close()
        app.studio?.close()
        NSStatusBar.system.removeStatusItem(app.item)
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        NSApp.mainMenu = savedMenu
        NSApp.setActivationPolicy(policy)
    }
    app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    let menu = try #require(NSApp.mainMenu?.items.first?.submenu)
    #expect(menu.item(withTitle: "Check for Updates…")?.action == #selector(AppDelegate.checkForUpdates))
    #expect(IrisVersion.releases.host == "iris.itinn.eu" && IrisVersion.releases.path == "/releases")
    let window = try #require(app.welcomeWindow)
    try await Task.sleep(for: .milliseconds(175))
    #expect(window.isVisible)
    #expect(app.store.presets.current.count == 2 && app.store.presets.current.volume)
    let content = try #require(window.contentView)
    #expect(content.bounds.size == CGSize(width: 544, height: 594))
    func banner() throws -> Data {
        let area = CGRect(x: 105, y: content.isFlipped ? 40 : content.bounds.height - 130, width: 265, height: 90)
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: area))
        content.cacheDisplay(in: area, to: bitmap)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }
    let home = try banner()
    var pages = Set<Data>()
    // Send clicks only to this test window. Exercise the padding outside the text and icons.
    func click(x: CGFloat, top: CGFloat) async throws {
        let point = CGPoint(x: x, y: window.frame.height - top)
        for event in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let mouse = try #require(NSEvent.mouseEvent(with: event, location: point, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(mouse)
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(110))
    }
    for top in [285, 351, 417] {
        try await click(x: 438, top: CGFloat(top))
        #expect(content.bounds.size == CGSize(width: 544, height: 594))
        let detail = try banner()
        #expect(detail != home)
        pages.insert(detail)
        try await click(x: 63, top: window.frame.height - 26)
        #expect(try banner() == home)
        #expect(app.model.workspaces.count == 1 && app.store.source == .demo)
        #expect(!app.model.providers.hasKey)
    }
    #expect(pages.count == 3)
    try await click(x: 438, top: 202)
    #expect(app.welcomeWindow == nil && app.studio?.isVisible == true)
    #expect(app.model.current.panes.count == 4)
}

@Test @MainActor func cancelledImportDoesNotReplaceSavedCandles() async throws {
    let suite = UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("demo.csv")
    try "time,open,high,low,close,volume\n2026-03-09,10,12,9,11,100".write(to: url, atomically: true, encoding: .utf8)
    let providers = DataProviders(defaults: defaults, directory: directory)
    let item = Instrument.catalog[1]
    try await providers.importCSV(url, instrument: item, interval: .day)
    let first = try #require(providers.imports[item.id])
    let job = Task { try await providers.importCSV(url, instrument: item, interval: .day) }
    job.cancel()
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(providers.imports[item.id] == first)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)
}
