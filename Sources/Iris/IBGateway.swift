import AppKit
import Security

enum IBKRHost: String, CaseIterable {
    case gateway = "IB Gateway"
    case tws = "TWS"

    var livePort: Int { self == .gateway ? 4001 : 7496 }
    var paperPort: Int { livePort + 1 }
    var portKey: String { self == .gateway ? "gatewayPort" : "twsPort" }

    static func saved(in defaults: UserDefaults) -> Self {
        if let name = defaults.string(forKey: "ibkrHost"), let host = Self(rawValue: name) { return host }
        // Older versions saved only a socket port. Keep custom ports manual by default.
        let port = defaults.object(forKey: "port") as? Int ?? 4001
        return [4001, 4002].contains(port) ? .gateway : .tws
    }
}

enum IBGateway {
    static let download = URL(string: "https://www.interactivebrokers.com/en/trading/ibgateway-latest.php")!

    // The launcher, installer and uninstaller share a signer but have distinct bundle IDs.
    private static let bundleID = "com.install4j.5556-0173-2910-5400.22"

    static func installedApp() async -> URL? {
        let apps = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
        return await Task.detached(priority: .utility) {
            apps.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
                .first(where: isIBKR)
        }.value
    }

    @MainActor static var running: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private static func isIBKR(_ url: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"L6H6D9Q7DY\""
        let flags = SecCSFlags()
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
