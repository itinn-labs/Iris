import Foundation
import Testing
@testable import Iris

@Test @MainActor func usageIsOptionalAndBounded() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var requests: [URLRequest] = []
    let usage = Usage(defaults: defaults, available: true, version: "0.1.1") { requests.append($0) }
    usage.record(.launch)
    usage.record(.quick)
    #expect(!usage.enabled && requests.isEmpty)
    usage.enabled = true
    let first = try #require(requests.first)
    #expect(first.url?.absoluteString == "https://iris.itinn.eu/usage")
    #expect(first.httpBody == nil && first.httpMethod == "GET")
    let header = try #require(first.value(forHTTPHeaderField: "X-Iris-Event"))
    #expect(header.range(of: #"^enabled [a-f0-9]{32} 0\.1\.1$"#, options: .regularExpression) != nil)
    #expect(first.allHTTPHeaderFields?.count == 2)
    let now = Date()
    usage.record(.studio, at: now)
    usage.record(.studio, at: now.addingTimeInterval(3599))
    usage.record(.quick, at: now)
    usage.record(.studio, at: now.addingTimeInterval(3600))
    #expect(requests.count == 4)
    let restored = Usage(defaults: defaults, available: true, version: "0.1.1") { requests.append($0) }
    restored.record(.launch)
    #expect(requests.last?.value(forHTTPHeaderField: "X-Iris-Event") == header.replacingOccurrences(of: "enabled", with: "launch"))
    restored.enabled = false
    restored.record(.quick)
    #expect(requests.count == 5 && defaults.string(forKey: "usageInstallationID") == nil)
    restored.enabled = true
    #expect(requests.last?.value(forHTTPHeaderField: "X-Iris-Event") != header)
    defaults.set(true, forKey: "excludeUsageStatistics")
    restored.record(.studio)
    #expect(requests.count == 6 && !restored.enabled)
}

@Test @MainActor func developerBuildsAndMalformedUsageIDsAreSilent() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("not an identifier", forKey: "usageInstallationID")
    for available in [true, false] {
        let usage = Usage(defaults: defaults, available: available, version: "0.1.1") { _ in
            Issue.record("Unexpected request")
        }
        if !available { usage.enabled = true }
        usage.record(.launch)
        #expect(!usage.enabled)
    }
}
