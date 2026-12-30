import AppKit
import Observation
import UserNotifications

@MainActor @Observable
final class AlertNotifications: NSObject, UNUserNotificationCenterDelegate {
    enum Action: String { case open, snooze, mute }
    @ObservationIgnored var respond: ((UUID, Action) -> Bool)?
    enum Permission { case unavailable, undecided, allowed, denied }
    private(set) var permission: Permission = .unavailable
    private(set) var failure: String?
    @ObservationIgnored private var center: UNUserNotificationCenter?
    @ObservationIgnored var missingEvent: (() -> Void)?

    // Command-line builds and test runners have no registered notification identity.
    func start() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        self.center = center
        center.delegate = self
        let snooze = UNNotificationAction(identifier: Action.snooze.rawValue, title: "Snooze 15 minutes")
        let mute = UNNotificationAction(identifier: Action.mute.rawValue, title: "Mute this alert")
        center.setNotificationCategories([UNNotificationCategory(identifier: "recurringAlert", actions: [snooze, mute],
                                                                 intentIdentifiers: [])])
        refresh()
    }

    func refresh() {
        guard let center else { return }
        Task {
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .notDetermined: permission = .undecided
            case .denied: permission = .denied
            default: permission = settings.alertSetting == .disabled ? .denied : .allowed
            }
        }
    }

    func enable() async {
        guard let center else { return }
        do {
            _ = try await center.requestAuthorization(options: [.alert])
            failure = nil
            refresh()
        } catch {
            failure = "Couldn’t request notifications. Check System Settings."
        }
    }

    static func request(for hit: AlertHit) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "\(hit.rule.symbol) · \(hit.title)"
        content.body = hit.detail
        if hit.rule.metric.usesBars {
            let time = hit.time.formatted(date: .omitted, time: .shortened)
            content.body += " · Candle closed at \(time) local"
        }
        if hit.rule.repeating { content.categoryIdentifier = "recurringAlert" }
        content.threadIdentifier = hit.rule.symbol
        if let symbols = hit.groupSymbols {
            content.title = "\(hit.title) · \(symbols.count) matches"
            content.body = hit.rule.source.rawValue + " · " + symbols.prefix(6).joined(separator: ", ") +
                (symbols.count > 6 ? "…" : "") + " · See Alerts for each candle"
        }
        content.userInfo = ["listing": hit.rule.symbol]
        return UNNotificationRequest(identifier: hit.id.uuidString, content: content, trigger: nil)
    }

    func remove(_ hits: [AlertHit]) {
        center?.removeDeliveredNotifications(withIdentifiers: hits.map { $0.id.uuidString })
    }

    func handle(id: String, actionIdentifier: String) {
        guard let action = actionIdentifier == UNNotificationDefaultActionIdentifier
            ? Action.open : Action(rawValue: actionIdentifier) else { return }
        if let key = UUID(uuidString: id), respond?(key, action) == true { return }
        if action == .open {
            failure = "This event is no longer in the last 100 alerts."
            missingEvent?()
        }
    }

    func post(_ hit: AlertHit) {
        guard let center else { return }
        Task {
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            do {
                try await center.add(Self.request(for: hit))
                failure = nil
            } catch {
                failure = "Couldn’t deliver a notification. See History for the alert."
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await handle(id: response.notification.request.identifier, actionIdentifier: response.actionIdentifier)
    }
}
