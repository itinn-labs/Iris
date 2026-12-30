import AppKit
import SwiftUI

enum IrisVersion {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Dev"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"
    static var badge: String { "v\(version) (b\(build))" }
    static var releases: URL {
        let fragment = Int(build).map { "#build-\($0)" } ?? ""
        return URL(string: "https://iris.itinn.eu/releases" + fragment)!
    }
}

@main
struct Iris {
    @MainActor static func main() {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        if Bundle.main.bundleIdentifier == ProfileUpgrade.current {
            // Only the private edition shares a journal with the original prototype.
            let writers = !Edition.development ? [ProfileUpgrade.current] : [ProfileUpgrade.legacy, ProfileUpgrade.current]
            let other = writers.contains { id in
                NSRunningApplication.runningApplications(withBundleIdentifier: id).contains {
                    $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated
                }
            }
            if other {
                let alert = NSAlert()
                alert.messageText = "Iris is already running"
                alert.informativeText = "Both copies share your Iris Paper history. Quit the other copy from its menu bar when you’re ready, then reopen this one."
                alert.addButton(withTitle: "Close this copy")
                alert.runModal()
                return
            }
            if Edition.development { ProfileUpgrade.migrate(.standard) }
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate, NSMenuItemValidation {
    let model: StudioModel
    var store: MarketStore { model.store }
    var settings: AppSettings { model.settings }
    private(set) var item: NSStatusItem!
    let popover = NSPopover()
    private var refreshLoop: Task<Void, Never>?
    private(set) var studio: NSWindow?
    private var chartWindows: [ObjectIdentifier: NSWindow] = [:]
    private(set) var reviewWindow: NSWindow?
    private(set) var alertsWindow: NSWindow?
    private(set) var settingsWindow: NSWindow?
    private(set) var welcomeWindow: NSWindow?
    private var firstLaunch: Bool
    private var priceUpdates: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        firstLaunch = StudioModel.needsWelcome(defaults)
        model = StudioModel(defaults: defaults)
        super.init()
        model.alerts.showPanel = { [weak self] item, price, create, origin, selection in
            self?.showAlerts(for: item, price: price, create: create, origin: origin, selection: selection)
        }
        let notifications = model.alerts.notifications
        model.alerts.openHit = { [weak self] hit in self?.showEvent(hit) }
        notifications.respond = { [weak self] id, action in
            self?.model.alerts.respond(to: id, action: action) ?? false
        }
        notifications.missingEvent = { [weak self] in self?.openAlerts() }
        model.alerts.deliver = { [weak notifications] hit in notifications?.post(hit) }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        model.alerts.notifications.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        observePower(NSWorkspace.shared.notificationCenter)
        makeMenu()
        AppUpdates.shared.start(practice: model.practice)
        settings.usage.record(.launch)
        if firstLaunch { model.prepareFirstChart() }
        setupQuickChart()
        if settings.openStudio || CommandLine.arguments.contains("--studio") { presentStudio() }
        else if firstLaunch { showWelcome() }
        if settings.connectAtLaunch { model.connect(host: model.host, port: model.port, openGateway: true) }
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                self?.model.alerts.expire(at: .now)
                self?.model.checkConnection(at: .now)
                await self?.refreshVisibleCharts()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func observePower(_ notifications: NotificationCenter) {
        notifications.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        notifications.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func willSleep(_ notification: Notification) { model.willSleep() }
    @objc private func didWake(_ notification: Notification) { model.didWake() }

    private func refreshVisibleCharts() async {
        guard !model.sleeping, model.providers.hasKey else { return }
        let workspace = model.current
        var panes = workspace.windows.filter { chartWindows[$0.id]?.isVisible == true && chartWindows[$0.id]?.isMiniaturized == false }
        if let studio, studio.isVisible && !studio.isMiniaturized {
            panes += workspace.maximized ? [workspace.selected] : Array(workspace.visible)
        } else if popover.isShown || settings.showPrice {
            panes.append(workspace.selected)
        }
        let stores = model.includingWatchlist(panes.map(\.store))
        await model.marketRefresh.run(stores, providers: model.providers, manual: false, alertPrices: model.alertPrices)
    }

    func setupQuickChart() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover)
        }
        applySettings()
        popover.delegate = self
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(rootView:
            Dashboard(model: model, compact: true, openSettings: { [weak self] in self?.openSettings() }) {
                [weak self] in self?.openStudio()
            }
        )
    }

    private func applySettings() {
        let (appearance, showPrice, showChange, showSymbol, unseen, matches) = withObservationTracking {
            (settings.appearance, settings.showPrice, settings.showChange, settings.showSymbol, model.alerts.unreadCount, model.menuMatches)
        } onChange: { [weak self] in
            Task { @MainActor in self?.applySettings() }
        }
        NSApp.appearance = appearance.native
        priceUpdates?.cancel()
        guard let button = item.button else { return }
        item.length = showPrice || matches != nil ? NSStatusItem.variableLength : NSStatusItem.squareLength
        let count = matches.map { "  ◈ \($0)" } ?? ""
        let unreadTip = unseen == 0 ? "Iris" : "Iris · \(unseen) unread \(unseen == 1 ? "alert" : "alerts")"
        let tipBase = unreadTip + (matches.map { " · \($0) scanner matches" } ?? "")
        let badge = NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: tipBase)
        button.toolTip = tipBase
        if showPrice {
            button.imagePosition = .imageLeading
            button.image = unseen > 0 ? badge : nil
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            // Recheck freshness even when a feed stops sending ticks.
            priceUpdates = Task { [weak self] in
                while !Task.isCancelled, let store = self?.store {
                    let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    let title = NSMutableAttributedString(attributedString: store.menuBarTitle(at: Date(), showChange: showChange, showSymbol: showSymbol, dark: dark))
                    if !count.isEmpty { title.append(NSAttributedString(string: count)) }
                    let tip = "\(tipBase) · \(store.instrument.symbol) · \(store.listing)"
                    if !button.attributedTitle.isEqual(to: title) || button.toolTip != tip {
                        button.attributedTitle = title
                        button.toolTip = tip
                        button.setAccessibilityLabel("\(showSymbol ? tipBase : tip), \(title.string)")
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } else {
            button.title = count
            button.imagePosition = count.isEmpty ? .imageOnly : .imageLeading
            button.image = unseen > 0 ? badge : NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: "Iris")
            button.setAccessibilityLabel(tipBase)
        }
    }

    @objc func showWelcome() {
        popover.performClose(nil)
        if welcomeWindow == nil {
            NSApp.setActivationPolicy(.regular)
            let welcome = WelcomeView(model: model, firstLaunch: firstLaunch && studio == nil,
                                      openStudio: { [weak self] in self?.openStudio() }) { [weak self] page in
                self?.settings.page = page
                self?.openSettings()
            }
            let host = NSHostingController(rootView: welcome)
            // The welcome banner already makes room for the transparent title bar.
            host.safeAreaRegions = []
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.title = "Welcome to Iris"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.tabbingMode = .disallowed
            window.delegate = self
            window.center()
            welcomeWindow = window
        }
        welcomeWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func about() {
        popover.performClose(nil)
        let credits = NSMutableAttributedString(string: "Financial charts for Mac\n\nITINN Labs", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor
        ])
        for (resource, label) in [("LICENSE", "Iris license"), ("ThirdPartyNotices", "Third-party notices")] {
            guard let url = Bundle.main.url(forResource: resource, withExtension: "txt") else { continue }
            credits.append(NSAttributedString(string: "\n" + label, attributes: [
                .link: url, .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            ]))
        }
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
    }

    @objc func checkForUpdates() {
        popover.performClose(nil)
        AppUpdates.shared.check()
    }

    private func showEvent(_ hit: AlertHit) {
        guard let item = Instrument.find(hit.rule.symbol, names: settings.symbolNames) else { return }
        popover.performClose(nil)
        let window = reviewWindow ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 550),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Iris · \(item.id) · \(hit.interval.rawValue) · Alert history"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.acceptsMouseMovedEvents = true
        window.minSize = NSSize(width: 580, height: 380)
        model.endReview()
        window.contentView = NSHostingView(rootView: AlertReview(model: model, hit: hit, item: item))
        if reviewWindow == nil { window.center() }
        reviewWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func openAlerts() {
        showAlerts(for: store.instrument)
    }

    private func showAlerts(for item: Instrument, price: Double? = nil, create: Bool = false, origin: MarketStore? = nil,
                            selection: AlertPanel.Selection? = nil) {
        let panel = AlertPanel(model: model, item: item, price: price, create: create, origin: origin, selection: selection)
        popover.performClose(nil)
        model.alerts.notifications.refresh()
        let window = alertsWindow ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 458, height: 456),
                                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Iris Alerts"
        window.delegate = self
        window.contentView = NSHostingView(rootView: panel)
        window.isReleasedWhenClosed = false
        if alertsWindow == nil { window.center() }
        alertsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func openSettings() {
        welcomeWindow?.close()
        popover.performClose(nil)
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView:
                SettingsView(settings: settings, model: model)
            ))
            window.styleMask = [.titled, .closable]
            window.title = "Iris Settings"
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func popoverDidClose(_ notification: Notification) {
        model.watchlists.quickOpen = false
    }

    @objc func togglePopover() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if popover.isShown { settings.usage.record(.quick) }
        }
    }

    @objc func openStudio() {
        settings.usage.record(.studio)
        presentStudio()
    }

    private func presentStudio() {
        welcomeWindow?.close()
        popover.performClose(nil)
        if studio == nil {
            NSApp.setActivationPolicy(.regular)
            let window = chartWindow(pane: nil)
            window.setFrameAutosaveName("Iris Studio")
            studio = window
            window.delegate = self
            model.windowsChanged = { [weak self] in self?.syncChartWindows() }
            syncChartWindows()
        }
        model.watchlists.studioVisible = true
        studio?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func chartWindow(pane: ChartPane?) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 735),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Iris Studio"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(rootView:
            Dashboard(model: model, windowPane: pane, compact: false, openSettings: { [weak self] in self?.openSettings() }) {}
        )
        window.minSize = NSSize(width: 825, height: 490)
        window.center()
        return window
    }

    @objc private func newChartWindow() {
        if studio == nil { openStudio() }
        model.addWindow()
    }

    private func syncChartWindows() {
        for (id, window) in chartWindows where !model.current.windows.contains(where: { $0.id == id }) {
            window.delegate = nil
            // A retained hosting view can reclaim the pane's plot when its workspace reopens.
            window.contentView = nil
            window.close()
            chartWindows[id] = nil
        }
        var top = studio?.frame ?? .zero
        for pane in model.current.windows {
            if let window = chartWindows[pane.id] { top = window.frame; continue }
            let window = chartWindow(pane: pane)
            if let frame = pane.windowFrame {
                window.setFrame(from: frame)
            } else {
                window.cascadeTopLeft(from: NSPoint(x: top.minX + 24, y: top.maxY - 24))
            }
            top = window.frame
            chartWindows[pane.id] = window
            window.delegate = self
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { model.drawings.history }

    func windowDidMove(_ notification: Notification) { saveFrame(notification) }
    func windowDidEndLiveResize(_ notification: Notification) { saveFrame(notification) }

    private func saveFrame(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let pane = model.current.windows.first(where: { chartWindows[$0.id] === window }) else { return }
        model.positionWindow(pane, frame: window.frameDescriptor)
    }

    func applicationDidHide(_ notification: Notification) {
        model.watchlists.studioVisible = false
    }

    func applicationDidUnhide(_ notification: Notification) {
        model.watchlists.studioVisible = studio?.isVisible == true && studio?.isMiniaturized == false
    }

    func windowDidMiniaturize(_ notification: Notification) {
        if notification.object as? NSWindow === studio { model.watchlists.studioVisible = false }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if notification.object as? NSWindow === studio { model.watchlists.studioVisible = true }
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === studio { model.watchlists.studioVisible = false }
        if let reviewWindow, notification.object as? NSWindow === reviewWindow {
            reviewWindow.contentView = nil
            self.reviewWindow = nil
            model.endReview()
            return
        }
        if let alertsWindow, notification.object as? NSWindow === alertsWindow {
            self.alertsWindow = nil
            return
        }
        if let settingsWindow, notification.object as? NSWindow === settingsWindow {
            // Drop unsaved token text and unfinished import controls when Settings closes.
            settings.page = .general
            return
        }
        if let welcomeWindow, notification.object as? NSWindow === welcomeWindow {
            firstLaunch = false
            self.welcomeWindow = nil
            return
        }
        guard let window = notification.object as? NSWindow,
              let pane = model.current.windows.first(where: { chartWindows[$0.id] === window }) else { return }
        chartWindows[pane.id] = nil
        model.closeWindow(pane)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if welcomeWindow != nil { showWelcome() } else { openStudio() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // AppKit closes each window during quit. Keep those charts in the saved workspace.
        for window in chartWindows.values { window.delegate = nil }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        refreshLoop?.cancel()
        priceUpdates?.cancel()
        model.stop()
    }

    @objc private func nextWorkspace() { model.cycle(1) }
    @objc private func previousWorkspace() { model.cycle(-1) }

    private var drawingTarget: DrawingInteraction? {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil,
              !(window.firstResponder is NSText) else { return nil }
        let current = model.current
        let pane = window === studio ? current.selected : current.windows.first { chartWindows[$0.id] === window }
        guard let plot = pane?.plot, plot.window === window, plot.canChooseDrawing else { return nil }
        return plot.drawing
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(checkForUpdates) {
            return !AppUpdates.shared.configured || AppUpdates.shared.canCheck
        }
        return menuItem.action != #selector(chooseDrawing(_:)) || drawingTarget != nil
    }

    @objc private func chooseDrawing(_ sender: NSMenuItem) {
        guard let tool = sender.representedObject as? DrawingTool else { return }
        drawingTarget?.choose(tool)
    }

    private func makeMenu() {
        let main = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            main.addItem(item)
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }
        let app = menu("Iris")
        app.addItem(withTitle: "About Iris", action: #selector(about), keyEquivalent: "").target = self
        app.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        app.addItem(withTitle: "Welcome to Iris…", action: #selector(showWelcome), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Show Quick Chart", action: #selector(togglePopover), keyEquivalent: "1").target = self
        app.addItem(withTitle: "Alerts…", action: #selector(openAlerts), keyEquivalent: "2").target = self
        app.addItem(withTitle: "Open Iris Studio", action: #selector(openStudio), keyEquivalent: "o").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Iris", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Iris", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = menu("Edit")
        for (name, action, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                                    ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: Selector(action), keyEquivalent: key)
        }
        let redo = edit.insertItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z", at: 1)
        redo.keyEquivalentModifierMask = [.command, .shift]
        let draw = menu("Draw")
        for tool in DrawingTool.allCases {
            let item = draw.addItem(withTitle: tool.rawValue, action: #selector(chooseDrawing(_:)), keyEquivalent: tool.key)
            item.target = self
            item.representedObject = tool
            item.keyEquivalentModifierMask = tool.modifiers
            item.image = NSImage(systemSymbolName: tool.icon, accessibilityDescription: nil)
        }
        let window = menu("Window")
        window.addItem(withTitle: "New Chart Window", action: #selector(newChartWindow), keyEquivalent: "n").target = self
        for (name, action, key) in [("Previous Workspace", #selector(previousWorkspace), "["),
                                    ("Next Workspace", #selector(nextWorkspace), "]")] {
            let item = window.addItem(withTitle: name, action: action, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = [.command, .shift]
        }
        window.addItem(.separator())
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = main
    }
}
