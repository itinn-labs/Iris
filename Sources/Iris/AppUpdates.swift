import Sparkle
import SwiftUI

enum UpdateChannel: String, CaseIterable {
    case stable, experimental

    var allowed: Set<String> { self == .experimental ? ["experimental"] : [] }
}

@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = AppUpdates()
    private let defaults: UserDefaults
    private var controller: SPUStandardUpdaterController?
    private weak var practice: IrisPaper?
    @Published private(set) var channel: UpdateChannel
    @Published private(set) var canCheck = false
    @Published private(set) var busy = false
    @Published private(set) var automaticChecks = false
    @Published private(set) var automaticInstall = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var available: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        channel = UpdateChannel(rawValue: defaults.string(forKey: "updateChannel") ?? "") ?? .stable
    }

    var configured: Bool { controller != nil }
    var local: Bool { controller?.updater.feedURL?.host == "127.0.0.1" }

    func start(practice: IrisPaper) {
        guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        self.practice = practice
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.sessionInProgress).assign(to: &$busy)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticChecks)
        updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$automaticInstall)
        updater.publisher(for: \.lastUpdateCheckDate).assign(to: &$lastCheck)
        controller.startUpdater()
    }

    func check() {
        guard let controller else {
            NSWorkspace.shared.open(IrisVersion.releases)
            return
        }
        if canCheck { controller.checkForUpdates(nil) }
    }

    func select(_ value: UpdateChannel) {
        guard !busy, channel != value else { return }
        channel = value
        defaults.set(value.rawValue, forKey: "updateChannel")
        controller?.updater.resetUpdateCycleAfterShortDelay()
    }

    func setChecks(_ enabled: Bool) {
        if !enabled { setInstall(false) }
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func setInstall(_ enabled: Bool) {
        controller?.updater.automaticallyDownloadsUpdates = enabled
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> { channel.allowed }

    static func hasActivity(_ practice: IrisPaper) -> Bool {
        !practice.runs.isEmpty || practice.accounts.contains {
            !$0.positions.isEmpty || $0.limits?.values.contains(where: { $0.rejection == nil }) == true
        }
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        guard let practice, Self.hasActivity(practice) else { return true }
        let alert = NSAlert()
        alert.messageText = "Restart Iris while Iris Paper is active?"
        alert.informativeText = "Simulated orders and exits pause until fresh quotes return. Running forward tests stop when Iris quits."
        alert.addButton(withTitle: "Keep Iris Running")
        alert.addButton(withTitle: "Install and Restart")
        return alert.runModal() == .alertSecondButtonReturn
    }

    // Surface scheduled offers in both chart footers without stealing focus.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate { available = update.displayVersionString }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { available = nil }
    func standardUserDriverWillFinishUpdateSession() { available = nil }
}

struct VersionButton: View {
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        let title = updates.available.map { "Update " + $0 } ?? IrisVersion.badge
        Button {
            if updates.available != nil { (NSApp.delegate as? AppDelegate)?.checkForUpdates() }
            else { (NSApp.delegate as? AppDelegate)?.about() }
        } label: {
            Text(title).font(.system(size: 11, weight: .medium)).monospacedDigit()
                .padding(.horizontal, 6).frame(height: 20)
                .background(.primary.opacity(0.055), in: Capsule())
                .contentShape(Rectangle())
        }
        .fixedSize().buttonStyle(.plain)
        .foregroundStyle(updates.available == nil ? Color.secondary : Color.accentColor)
        .iconHelp(updates.available == nil ? "About Iris · " + title : "Review the available update")
        .accessibilityLabel(updates.available == nil ? "About Iris " + title : title)
    }
}

struct UpdateSettings: View {
    @ObservedObject var updates = AppUpdates.shared

    var body: some View {
        Form {
            Section("Iris for Mac") {
                LabeledContent("Installed", value: IrisVersion.badge + (updates.local ? " · Local feed" : ""))
                if let version = updates.available { LabeledContent("Available", value: version) }
                if let last = updates.lastCheck { LabeledContent("Last check", value: last.formatted()) }
                Button("Check for Updates…") { updates.check() }
                    .disabled(updates.configured && !updates.canCheck)
            }
            if updates.configured {
                Section("Release channel") {
                    Picker("Release channel", selection: Binding(get: { updates.channel }, set: updates.select)) {
                        ForEach(UpdateChannel.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                    }
                    .labelsHidden().pickerStyle(.segmented).disabled(updates.busy)
                    Text(updates.channel == .stable
                        ? "Switching back waits for the next newer stable build."
                        : "Get stable releases and early builds that may have bugs.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section("Automatic updates") {
                    Toggle("Check daily", isOn: Binding(get: { updates.automaticChecks }, set: updates.setChecks))
                    Toggle("Download and install automatically", isOn: Binding(get: { updates.automaticInstall }, set: updates.setInstall))
                        .disabled(!updates.automaticChecks)
                    Text("Iris asks before restarting with active Iris Paper positions, pending orders or forward tests.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("This build uses manual downloads from the release page.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).toggleStyle(.switch)
    }
}
