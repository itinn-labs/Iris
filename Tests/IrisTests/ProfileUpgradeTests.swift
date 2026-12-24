import Foundation
import Testing
@testable import Iris

@Test @MainActor func upgradeRetainsTabsAndDrawingsWhenSavedSelectionIsStale() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let id = UUID()
    let chart = ChartSetup(symbol: "QQQ", interval: .hour, indicators: Indicators(), linkGroup: .blue)
    let tabs = [
        Workspace.Configuration(name: "Indices", layout: .single, focus: 1, charts: [chart],
                                windows: [chart], drawingID: id),
        Workspace.Configuration(name: "Stocks", layout: .single, focus: 1, charts: [chart, chart],
                                windows: [], overview: OverviewOptions(), drawingID: UUID())
    ]
    let data = String(decoding: try JSONEncoder().encode(tabs), as: UTF8.self)
    defaults.set(Data("{\"selected\":2,\"workspaces\":\(data)}".utf8), forKey: "workspaces")
    let drawing = ChartDrawing(symbol: "QQQ", workspace: id, tool: .level, start: DrawingAnchor(time: 1, price: 99))
    DrawingBook(defaults: defaults).put(drawing)
    for _ in 0..<2 {
        let model = StudioModel(defaults: defaults)
        defer { model.stop() }
        #expect(model.workspaces.map(\.name) == ["Indices", "Stocks"])
        #expect(model.workspaces.map(\.focus) == [0, 1])
        #expect(model.current.drawingID == id && model.current.windows.first?.linkGroup == .blue)
        #expect(model.drawings.drawings(for: "QQQ", in: model.current.drawingID) == [drawing])
        model.store.select(.catalog[1], .five)
    }
}

@Test @MainActor func upgradeRestoresStudioBeforeWelcomeAndReusesLocalFiles() async throws {
    let source = UUID().uuidString, destination = UUID().uuidString
    let old = try #require(UserDefaults(suiteName: source))
    let updated = try #require(UserDefaults(suiteName: destination))
    let root = URL.temporaryDirectory.appending(path: source)
    let file = root.appending(path: "Iris/Iris Paper/accounts.json")
    defer {
        old.removePersistentDomain(forName: source)
        updated.removePersistentDomain(forName: destination)
        try? FileManager.default.removeItem(at: root)
    }
    let model = StudioModel(defaults: old, practiceURL: file, providers: DataProviders(defaults: old, directory: root))
    model.explore()
    model.settings.toggleFavorite("QQQ")
    model.store.presets.save("Morning")
    model.store.presets.library.strategies["Review"] = StrategyConfiguration()
    let drawing = ChartDrawing(symbol: "QQQ", workspace: model.current.drawingID, tool: .level,
                               start: DrawingAnchor(time: 1_770_000_000, price: 101))
    model.drawings.put(drawing)
    let account = PracticeAccount(name: "Practice", source: .demo, currency: "USD", startingBalance: 10000,
                                  shareFee: 0.01, contractFee: 2.5)
    try #require(model.practice.create(account))
    let stock = try #require(Instrument.find("SPY"))
    let quote = PracticeQuote(source: .demo, instrument: stock, expiry: nil, price: 101, time: 1_770_000_000)
    try model.practice.manual(account: account.id, quote: quote, size: 2, expected: nil, stop: 95, at: quote.time)
    let journal = try Data(contentsOf: file)
    let csv = root.appending(path: "test.csv")
    try "time,open,high,low,close,volume\n2026-03-09 09:30,101,102,100,101,12\n2026-03-09 09:35,101,104,100,103,10"
        .write(to: csv, atomically: true, encoding: .utf8)
    try await model.providers.importCSV(csv, instrument: stock, interval: .five)
    model.stop()
    old.set(true, forKey: "marketDataKeySaved")
    old.set(17, forKey: "equitySimulationShares")
    old.set("ignore", forKey: "unrelated")
    let original = try #require(old.persistentDomain(forName: source))
    ProfileUpgrade.migrate(updated, from: source, to: destination)
    #expect(!StudioModel.needsWelcome(updated))
    #expect(updated.integer(forKey: "equitySimulationShares") == 17)
    #expect(updated.object(forKey: "unrelated") == nil)
    #expect(NSDictionary(dictionary: original).isEqual(to: old.persistentDomain(forName: source)!))
    let result = StudioModel(defaults: updated, practiceURL: file, providers: DataProviders(defaults: updated, directory: root))
    defer { result.stop() }
    #expect(result.workspaces.count == 2 && result.current.name == "Stocks")
    #expect(result.current.visible.count == 4 && result.settings.favorites.contains("QQQ"))
    #expect(result.drawings.drawings(for: "QQQ", in: result.current.drawingID) == [drawing])
    #expect(result.store.presets.saved["Morning"] != nil)
    #expect(result.store.presets.library.strategies["Review"] == StrategyConfiguration())
    #expect(result.practice.selected?.fills.count == 1)
    #expect(result.practice.selected?.positions["SPY"]?.stop == 95)
    #expect(try Data(contentsOf: file) == journal)
    #expect(result.providers.hasKey && result.providers.provider(for: stock) == .csv)
    let feed = try #require(result.providers.history(for: stock))
    let bars = try await feed.fetch(.five, nil, false)
    #expect(bars.count == 2)
    updated.removeObject(forKey: "chartDrawings")
    ProfileUpgrade.migrate(updated, from: source, to: destination)
    #expect(updated.data(forKey: "chartDrawings") == nil)
}

@Test @MainActor func upgradeNeverMergesProfilesOrReconnectsFromStaleDefaults() throws {
    let source = UUID().uuidString, destination = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: destination))
    defer {
        defaults.removePersistentDomain(forName: source)
        defaults.removePersistentDomain(forName: destination)
    }
    ProfileUpgrade.migrate(defaults, from: source, to: destination)
    #expect(StudioModel.needsWelcome(defaults))
    defaults.setPersistentDomain(["symbol": "MES", "connectAtLaunch": true], forName: source)
    ProfileUpgrade.migrate(defaults, from: source, to: destination)
    #expect(StudioModel.needsWelcome(defaults))
    defaults.setPersistentDomain(["symbol": "QQQ"], forName: destination)
    ProfileUpgrade.migrate(defaults, from: source, to: destination)
    #expect(defaults.string(forKey: "symbol") == "QQQ")
    #expect(!defaults.bool(forKey: "connectAtLaunch"))
}
