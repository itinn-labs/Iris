import Foundation
import Testing
@testable import Iris

@Test @MainActor func publicProfileSupportsIBKRWithoutSharingDeveloperData() throws {
    #expect(ProfileUpgrade.current == "eu.itinn.Iris.Charts")
    #expect(IrisPaper.file.path.contains("/Iris Charts/"))
    #expect(Edition.tokenService == "eu.itinn.Iris.Charts.marketdata.app")
    #expect(DataProvider.available == [.automatic, .marketData, .csv, .demo])
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var requested: [Broker.Role] = []
    let model = StudioModel(defaults: defaults) { broker, _, _ in requested.append(broker.role) }
    defer { model.stop() }
    #expect(model.store.source == .demo && requested.isEmpty)
    model.connect(host: .gateway, port: 4001)
    #expect(requested == [.readOnly])
    #expect(!model.paper.armed && model.paper.port == nil)
}

@Test @MainActor func publicStrategiesCompareOnDemoAndPersist() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StudioModel(defaults: defaults) { _, _, _ in Issue.record("Broker start requested") }
    defer { model.stop() }
    let store = model.store
    let choices = store.strategyChoices
    #expect(choices.filter { $0.config.indicators.wave == nil }.count == 4)
    #expect(choices.filter { $0.config.indicators.wave != nil }.count == 3)
    #expect(store.strategy == .adaptive && !store.simulateHull)
    store.comparePresets(choices.map(\.name), recommended: true)
    let run = store.comparison
    for _ in 0..<200 where run.progress != nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect(run.error == nil)
    let comparison = try #require(run.result)
    #expect(!comparison.sessions.isEmpty)
    let rows = comparison.ranked(cost: 1.25)
    #expect(Set(rows.compactMap { $0.trial.preset }) == Set(choices.map(\.name)))
    store.simulateHull = true
    #expect(store.simulation != nil)
    let wave = try #require(rows.first { $0.trial.strategy.indicators.wave != nil })
    store.apply(wave.trial)
    #expect(store.simulation?.indicators.wave == wave.trial.strategy.indicators.wave)
    store.saveStrategy("My local setup")
    let restored = StudioModel(defaults: defaults)
    defer { restored.stop() }
    #expect(restored.store.simulateHull && restored.store.strategy == wave.trial.strategy)
    #expect(restored.store.strategyPresets["My local setup"] == wave.trial.strategy)
    #expect(restored.store.simulation?.indicators.wave == wave.trial.strategy.indicators.wave)
    #expect(restored.store.source == .demo)
}
