import Foundation
import SwiftUI

// Only predefined signals can be reported. No chart or account state enters the request.
@MainActor @Observable
final class Usage {
    enum Event: String { case enabled, launch, studio, quick }
    private let defaults: UserDefaults
    private let version: String
    private let capture: ((URLRequest) -> Void)?
    private let available: Bool
    private var identifier: String?
    @ObservationIgnored private var last: [Event: Date] = [:]
    @ObservationIgnored private var session: URLSession?
    private static let key = "usageInstallationID"

    init(defaults: UserDefaults,
         available: Bool = Bundle.main.bundleIdentifier == "eu.itinn.Iris.Charts",
         version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         capture: ((URLRequest) -> Void)? = nil) {
        self.defaults = defaults
        self.available = available
        self.version = version
        self.capture = capture
        if let saved = defaults.string(forKey: Self.key),
           saved.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil {
            identifier = saved
        }
    }

    var excluded: Bool { !available || defaults.bool(forKey: "excludeUsageStatistics") }
    var enabled: Bool {
        get { identifier != nil && !excluded }
        set {
            if !newValue {
                session?.invalidateAndCancel()
                session = nil
                last.removeAll()
                identifier = nil
                defaults.removeObject(forKey: Self.key)
            } else if !excluded && identifier == nil {
                let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
                identifier = id
                defaults.set(id, forKey: Self.key)
                record(.enabled)
            }
        }
    }

    func record(_ event: Event, at now: Date = .now) {
        guard let identifier, !excluded else { return }
        if let previous = last[event], now.timeIntervalSince(previous) < 3600 { return }
        guard version.range(of: #"^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$"#, options: .regularExpression) != nil else { return }
        last[event] = now
        var request = URLRequest(url: URL(string: "https://iris.itinn.eu/usage")!, timeoutInterval: 5)
        request.setValue("Iris", forHTTPHeaderField: "User-Agent")
        request.setValue("\(event.rawValue) \(identifier) \(version)", forHTTPHeaderField: "X-Iris-Event")
        if let capture { capture(request); return }
        if session == nil {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        }
        session?.dataTask(with: request).resume()
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct UsageChoice: View {
    @Bindable var usage: Usage

    var body: some View {
        Toggle(isOn: $usage.enabled) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Share optional usage statistics")
                Text("Send ITINN Labs a random installation ID, version, launches and chart use. No tickers, prices or account data.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(usage.excluded)
    }
}
