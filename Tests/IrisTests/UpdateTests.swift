import Foundation
import Sparkle
import Testing
@testable import Iris

@Test @MainActor func updateChannelsAndDefaults() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let updates = AppUpdates(defaults: defaults)
    #expect(updates.channel == .stable && updates.channel.allowed.isEmpty)
    #expect(updates.responds(to: #selector(SPUUpdaterDelegate.allowedChannels(for:))))
    #expect(updates.responds(to: #selector(SPUUpdaterDelegate.updaterShouldRelaunchApplication(_:))))
    updates.select(.experimental)
    #expect(AppUpdates(defaults: defaults).channel.allowed == ["experimental"])
    updates.select(.stable)
    #expect(AppUpdates(defaults: defaults).channel.allowed.isEmpty)
    defaults.set("unknown", forKey: "updateChannel")
    #expect(AppUpdates(defaults: defaults).channel == .stable)
}
