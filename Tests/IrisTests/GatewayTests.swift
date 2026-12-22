import AppKit
import Testing
@testable import Iris

@Test @MainActor func workspaceNotificationsPauseAndResumeTheApp() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let app = AppDelegate(defaults: defaults)
    defer { app.model.stop() }
    let center = NotificationCenter()
    app.observePower(center)
    center.post(name: NSWorkspace.willSleepNotification, object: nil)
    #expect(app.model.sleeping && app.model.providers.credits.sleeping)
    center.post(name: NSWorkspace.didWakeNotification, object: nil)
    #expect(!app.model.sleeping && !app.model.providers.credits.sleeping)
    #expect(app.store.source == .demo)
}

@Test @MainActor func gatewayPreferences() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(IBKRHost.saved(in: defaults) == .gateway)
    #expect(IBKRHost.gateway.livePort == 4001 && IBKRHost.gateway.paperPort == 4002)
    #expect(IBKRHost.tws.livePort == 7496 && IBKRHost.tws.paperPort == 7497)
    defaults.set(4002, forKey: "port")
    #expect(IBKRHost.saved(in: defaults) == .gateway)
    defaults.set(8123, forKey: "port")
    let model = StudioModel(defaults: defaults) { _, _, _ in }
    defer { model.stop() }
    #expect(model.host == .tws && model.port == 8123)
    #expect(!model.settings.connectAtLaunch)
    #expect(model.savedPort(for: .gateway) == 4001)
    model.connect(host: .gateway, port: 0)
    #expect(model.store.source == .demo)
    model.connect(host: .gateway, port: 8124)
    model.settings.connectAtLaunch = true
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.settings.connectAtLaunch)
    #expect(restored.host == .gateway && restored.port == 8124)
    #expect(restored.savedPort(for: .tws) == 8123)
    model.connect(host: .tws, port: 7497)
    #expect(model.savedPort(for: .gateway) == 8124)
}

@Test @MainActor func gatewayLoginAndRetry() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var sessions: [Broker] = []
    var callbacks: [@MainActor (BrokerEvent) -> Void] = []
    let model = StudioModel(defaults: defaults) { broker, port, callback in
        #expect(port == 4002)
        sessions.append(broker)
        callbacks.append(callback)
    }
    defer { model.stop() }
    model.setLayout(.columns)
    model.connect(host: .gateway, port: 4002)
    callbacks[0](BrokerEvent(kind: "disconnect"))
    #expect(model.retryDelay == 3 && model.store.source == .offline)
    // Sign-in finishes while Iris waits. The old session must not affect its replacement.
    for _ in 0..<60 where sessions.count == 1 { try await Task.sleep(for: .milliseconds(100)) }
    try #require(sessions.count == 2)
    callbacks[0](BrokerEvent(kind: "ready"))
    #expect(model.store.source == .connecting)
    callbacks[1](BrokerEvent(kind: "ready"))
    #expect(model.retryDelay == 0 && model.current.active.allSatisfy { $0.store.source == .connected })
    callbacks[1](BrokerEvent(id: model.store.requestID, kind: "last", value: 100))
    callbacks[1](BrokerEvent(kind: "disconnect"))
    #expect(model.store.price == 100 && model.retryDelay == 3)
    model.disconnect()
    #expect(model.retryDelay == 0 && model.store.source == .offline && model.store.price == 100)
    model.connect(host: .gateway, port: 4002)
    callbacks[2](BrokerEvent(kind: "disconnect"))
    model.useDemo()
    try await Task.sleep(for: .milliseconds(3200))
    #expect(model.store.source == .demo && sessions.count == 3)
}

@Test @MainActor func gatewayStopsOnHostSwitchOrMissingHelper() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults) { _, port, callback in
        if port == 4002 { throw CocoaError(.fileNoSuchFile) }
        callback(BrokerEvent(kind: "disconnect"))
    }
    defer { model.stop() }
    model.connect(host: .gateway, port: 4001)
    #expect(model.retryDelay == 3)
    model.connect(host: .tws, port: 7496)
    #expect(model.retryDelay == 0 && model.store.source == .offline)
    model.connect(host: .gateway, port: 4002)
    #expect(model.retryDelay == 0 && model.store.connectionError?.contains("helper missing") == true)
}

@Test @MainActor func establishedTWSRetriesButExplicitDisconnectStopsRecovery() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var send: (@MainActor (BrokerEvent) -> Void)?
    let model = StudioModel(defaults: defaults) { _, _, callback in send = callback }
    defer { model.stop() }
    model.connect(host: .tws, port: 7496)
    send?(BrokerEvent(kind: "ready"))
    send?(BrokerEvent(kind: "disconnect"))
    #expect(model.retryDelay == 3)
    model.disconnect()
    #expect(model.retryDelay == 0)
    model.connect(host: .tws, port: 7496)
    send?(BrokerEvent(kind: "disconnect"))
    #expect(model.retryDelay == 0)
}

@Test @MainActor func sleepRestoresOnlyActiveReadOnlySession() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var callbacks: [@MainActor (BrokerEvent) -> Void] = []
    var sessions: [Broker] = []
    let model = StudioModel(defaults: defaults) { broker, port, callback in
        #expect(broker.role == .readOnly && port == 7496)
        sessions.append(broker)
        callbacks.append(callback)
    }
    defer { model.stop() }
    model.willSleep()
    model.didWake()
    #expect(sessions.isEmpty && model.store.source == .demo)
    let list = "SPY AAPL MSFT NVDA AMZN META GOOGL AMD TSLA NFLX JPM DIS AVGO QQQ TSM COST"
        .split(separator: " ").compactMap { Instrument.find(String($0)) }
    model.createOverview("Sleep test", instruments: list)
    let stores = model.current.active.map(\.store)
    try #require(stores.count == 16)
    model.connect(host: .tws, port: 7496)
    callbacks[0](BrokerEvent(kind: "ready"))
    let before = stores.map(\.requestID)
    let bar = Candle(time: 1_798_000_000, open: 100, high: 100, low: 100, close: 100, volume: 5)
    for id in before {
        callbacks[0](BrokerEvent(id: id, kind: "history", bars: [bar]))
        callbacks[0](BrokerEvent(id: id, kind: "last", value: 100))
    }
    let stamps = stores.map(\.timestamp)
    model.paper.connect(port: 4002, primary: 7496) { _, _, send in send(BrokerEvent(kind: "ready")) }
    #expect(model.paper.connected)
    model.willSleep()
    model.willSleep()
    #expect(!model.paper.connected && !model.paper.armed)
    #expect(stores.allSatisfy { $0.source == .offline && $0.price == 100 && $0.series.candles == [bar] })
    model.didWake()
    model.didWake()
    try #require(sessions.count == 2)
    #expect(model.paper.port == nil)
    #expect(stores.map(\.timestamp) == stamps)
    #expect(stores.allSatisfy { $0.source == .connecting && $0.price == 100 && !before.contains($0.requestID) })
    callbacks[1](BrokerEvent(kind: "ready"))
    callbacks[0](BrokerEvent(kind: "disconnect"))
    #expect(stores.allSatisfy { $0.source == .connected })
    model.checkConnection(at: sessions[1].lastResponse.addingTimeInterval(90))
    #expect(model.retryDelay == 0)
    model.checkConnection(at: sessions[1].lastResponse.addingTimeInterval(91))
    #expect(model.retryDelay == 3 && stores.allSatisfy { $0.source == .offline })
    model.willSleep()
    model.didWake()
    try #require(sessions.count == 3)
    callbacks[2](BrokerEvent(kind: "disconnect"))
    #expect(model.retryDelay == 3)
    model.willSleep()
    model.disconnect()
    model.didWake()
    #expect(sessions.count == 3 && model.retryDelay == 0)
}
