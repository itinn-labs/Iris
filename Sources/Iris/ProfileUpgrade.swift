import Foundation

// Keep the public app's existing profile separate from local development builds.
enum Edition {
    static let development = Bundle.main.bundleIdentifier == "eu.itinn.Iris"
    static let directory = development ? "Iris" : "Iris Charts"
    static let tokenService = development ? "local.iris.studio.marketdata.app" : "eu.itinn.Iris.Charts.marketdata.app"
}

enum ProfileUpgrade {
    static let legacy = "local.iris.studio"
    static let current = Edition.development ? "eu.itinn.Iris" : "eu.itinn.Iris.Charts"
    private static let marker = "irisProfileMigrated"
    private static let keys: Set<String> = [
        "workspaces", "chartDrawings", "chartIndicators", "chartPresets", "strategyPresets",
        "symbol", "interval", "favoriteSymbols", "symbolNames", "favoriteIntervals", "customIntervals",
        "appearance", "displayZone", "candleCountdown", "showMenuBarPrice", "showMenuBarSymbol",
        "showMenuBarChange", "openStudioAtLaunch", "NSWindow Frame Iris Studio",
        "ibkrHost", "gatewayPort", "twsPort", "port", "connectAtLaunch",
        "usDataProvider", "providerOverrides", "csvImports", "marketDataRefresh", "marketDataKeySaved",
        "mesRoundTripPoints", "equityRoundTripDollars", "equitySimulationShares"
    ]

    // Run before welcome detection and StudioModel's first save. Never merge two profiles
    // with unrelated workspace IDs or resurrect deleted settings on a later launch.
    static func migrate(_ defaults: UserDefaults, from source: String = legacy, to destination: String = current) {
        var profile = defaults.persistentDomain(forName: destination) ?? [:]
        guard profile[marker] == nil else { return }
        if keys.isDisjoint(with: profile.keys), let old = defaults.persistentDomain(forName: source) {
            for key in keys where old[key] != nil { profile[key] = old[key] }
        }
        profile[marker] = true
        defaults.setPersistentDomain(profile, forName: destination)
    }
}
