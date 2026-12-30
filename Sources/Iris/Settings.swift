import SwiftUI

@MainActor @Observable
final class AppSettings {
    enum Page: String, CaseIterable {
        case general = "General", market = "Market Data", refresh = "Refresh", csv = "CSV Import", updates = "Updates"
    }
    var page = Page.general

    enum CountdownPlacement: String, CaseIterable {
        case axis = "Price axis", header = "Header", both = "Both", off = "Off"

        var onAxis: Bool { self == .axis || self == .both }
        var inHeader: Bool { self == .header || self == .both }
    }

    enum Appearance: String, CaseIterable {
        case system = "System", light = "Light", dark = "Dark"

        var native: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    let usage: Usage
    private let defaults: UserDefaults
    private(set) var favoriteIntervals: [Interval] {
        didSet { defaults.set(favoriteIntervals.map(\.rawValue), forKey: "favoriteIntervals") }
    }
    private(set) var customIntervals: [Interval] {
        didSet { defaults.set(customIntervals.map(\.rawValue), forKey: "customIntervals") }
    }

    var timeframes: [Interval] {
        (Interval.allCases + customIntervals).sorted { $0.minutes < $1.minutes }
    }

    func toggleInterval(_ frame: Interval) {
        if favoriteIntervals.contains(frame) {
            favoriteIntervals.removeAll { $0 == frame }
        } else {
            addInterval(frame)
            favoriteIntervals = (favoriteIntervals + [frame]).sorted { $0.minutes < $1.minutes }
        }
    }

    func addInterval(_ frame: Interval) {
        if !timeframes.contains(frame) { customIntervals.append(frame) }
    }

    func removeInterval(_ frame: Interval) {
        guard customIntervals.contains(frame) else { return }
        favoriteIntervals.removeAll { $0 == frame }
        customIntervals.removeAll { $0 == frame }
    }

    @ObservationIgnored var favoritesChanged: (() -> Void)?
    private(set) var favorites: [String] {
        didSet {
            defaults.set(favorites, forKey: "favoriteSymbols")
            favoritesChanged?()
        }
    }

    private(set) var symbolNames: [String: String]

    func remember(_ item: Instrument) {
        guard item.name != Instrument.find(item.id)?.name, symbolNames[item.id] != item.name else { return }
        symbolNames[item.id] = item.name
        defaults.set(symbolNames, forKey: "symbolNames")
    }

    func toggleFavorite(_ symbol: String) {
        if let index = favorites.firstIndex(of: symbol) { favorites.remove(at: index) }
        else { favorites.append(symbol) }
    }

    var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: "appearance") }
    }
    var displayZone: String {
        didSet { defaults.set(displayZone, forKey: "displayZone") }
    }
    var countdown: CountdownPlacement {
        didSet { defaults.set(countdown.rawValue, forKey: "candleCountdown") }
    }

    func timeZone(for instrument: Instrument) -> TimeZone {
        if displayZone == "local" { return .current }
        return TimeZone(identifier: displayZone) ?? instrument.zone
    }

    func zoneName(for instrument: Instrument) -> String {
        if displayZone == "UTC" { return "UTC" }
        return timeZone(for: instrument).identifier.split(separator: "/").last!
            .replacingOccurrences(of: "_", with: " ")
    }

    var showPrice: Bool {
        didSet { defaults.set(showPrice, forKey: "showMenuBarPrice") }
    }
    var showSymbol: Bool {
        didSet { defaults.set(showSymbol, forKey: "showMenuBarSymbol") }
    }
    var showChange: Bool {
        didSet { defaults.set(showChange, forKey: "showMenuBarChange") }
    }
    var openStudio: Bool {
        didSet { defaults.set(openStudio, forKey: "openStudioAtLaunch") }
    }
    var oneClickPaper: Bool {
        didSet { defaults.set(oneClickPaper, forKey: "oneClickPaper") }
    }
    var connectAtLaunch: Bool {
        didSet { defaults.set(connectAtLaunch, forKey: "connectAtLaunch") }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        usage = Usage(defaults: defaults)
        favoriteIntervals = defaults.stringArray(forKey: "favoriteIntervals")?.compactMap(Interval.init(rawValue:)) ?? Interval.defaults
        customIntervals = defaults.stringArray(forKey: "customIntervals")?.compactMap(Interval.init(rawValue:)) ?? []
        favorites = defaults.stringArray(forKey: "favoriteSymbols") ?? []
        symbolNames = defaults.dictionary(forKey: "symbolNames") as? [String: String] ?? [:]
        appearance = Appearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        displayZone = defaults.string(forKey: "displayZone") ?? "exchange"
        countdown = CountdownPlacement(rawValue: defaults.string(forKey: "candleCountdown") ?? "") ?? .both
        showPrice = defaults.bool(forKey: "showMenuBarPrice")
        showSymbol = defaults.object(forKey: "showMenuBarSymbol") as? Bool ?? true
        showChange = defaults.bool(forKey: "showMenuBarChange")
        openStudio = defaults.bool(forKey: "openStudioAtLaunch")
        oneClickPaper = defaults.bool(forKey: "oneClickPaper")
        connectAtLaunch = defaults.bool(forKey: "connectAtLaunch")
    }
}

extension MarketStore {
    func menuBarTitle(at now: Date, showChange: Bool = false, showSymbol: Bool = true, dark: Bool = false) -> NSAttributedString {
        let quote = menuBarQuote(at: now)
        let title = NSMutableAttributedString(string: showSymbol ? instrument.displaySymbol : "")
        if let price = quote.price {
            let unit = instrument.market.map { $0.currency == "EUR" ? "€" : "CHF " } ?? ""
            title.append(NSAttributedString(string: (showSymbol ? " " : "") + unit + instrument.formatPrice(price)))
            if showChange, let base = previousClose, base > 0 {
                let change = (price - base) / base * 100
                let sign = change > 0 ? "+" : change < 0 ? "−" : ""
                title.append(NSAttributedString(string: " "))
                let percent = "\(sign)\(priceText(abs(change)))%"
                // A contrasting backing keeps the percentage readable over translucent menu bars.
                let gain = change > 0
                let ink = dark ? (gain ? 0x8fffc1 : 0xffb3b0) : (gain ? 0x005833 : 0x99152d)
                let fill = dark ? (gain ? 0x0b3829 : 0x521a27) : (gain ? 0xd8f7e6 : 0xffe6e8)
                title.append(NSAttributedString(string: percent, attributes: change == 0 ? [:] : [
                    .foregroundColor: Ink.color(ink), .backgroundColor: Ink.color(fill),
                    .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
                ]))
            }
        } else if quote.status == nil {
            title.append(NSAttributedString(string: showSymbol ? " —" : "—"))
        }
        if let status = quote.status {
            title.append(NSAttributedString(string: title.length == 0 ? status : " · \(status)"))
        }
        return title
    }
}

struct TimeZoneButton: View {
    let settings: AppSettings
    let instrument: Instrument
    var compact = false
    @State private var choosing = false
    @State private var search = ""

    private var title: String {
        let city = settings.zoneName(for: instrument)
        if compact { return city }
        switch settings.displayZone {
        case "exchange": return "Exchange · \(city)"
        case "local": return "Mac · \(city)"
        default: return city
        }
    }

    var body: some View {
        Button {
            search = ""
            choosing = true
        } label: {
            HStack(spacing: 5) {
                if compact { Image(systemName: "clock") }
                Text(title)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .frame(minHeight: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Display time zone · \(settings.timeZone(for: instrument).identifier)")
        .accessibilityLabel("Display time zone").accessibilityValue(title)
        .popover(isPresented: $choosing) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Display time zone").font(.headline)
                TextField("Search cities or regions", text: $search)
                    .textFieldStyle(.roundedBorder)
                if search.isEmpty {
                    option("exchange", "Exchange · \(instrument.zone.identifier)")
                    option("local", "Mac · \(TimeZone.current.identifier)")
                    option("UTC", "UTC")
                    option("America/Chicago", "Chicago")
                    option("America/New_York", "New York")
                    Divider()
                }
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach((["UTC"] + TimeZone.knownTimeZoneIdentifiers).filter {
                            if search.isEmpty { return !["UTC", "America/Chicago", "America/New_York"].contains($0) }
                            return $0.localizedCaseInsensitiveContains(search.replacingOccurrences(of: " ", with: "_"))
                        }, id: \.self) { id in
                            option(id, id)
                        }
                    }
                }
                Text("Session rules and daily candle dates stay on exchange time.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .lineLimit(nil).foregroundStyle(.primary).font(.body)
            .padding(14).frame(width: 300, height: 410)
        }
    }

    private func option(_ id: String, _ label: String) -> some View {
        Button {
            settings.displayZone = id
            choosing = false
        } label: {
            HStack {
                Text(label.replacingOccurrences(of: "_", with: " "))
                Spacer()
                if settings.displayZone == id { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .frame(minHeight: 21).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SettingsView: View {
    @Bindable var settings: AppSettings
    @Environment(\.colorScheme) private var scheme
    let model: StudioModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $settings.page) {
                ForEach(AppSettings.Page.allCases, id: \.self) { Text($0.rawValue) }
            }
            .labelsHidden().pickerStyle(.segmented).padding(.horizontal, 22)
            .padding(.vertical, 14)
            Divider()
            switch settings.page {
            case .general: general
            case .market: ProviderSettings(model: model)
            case .refresh: RefreshSettingsView(model: model)
            case .csv: CSVImportView(model: model)
            case .updates: UpdateSettings()
            }
        }
        .frame(width: 490, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var general: some View {
        Form {
            Section("Appearance and behavior") {
                LabeledContent("Appearance") {
                    Picker("Appearance", selection: $settings.appearance) {
                        ForEach(AppSettings.Appearance.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 228)
                }
                LabeledContent("Display time zone") {
                    TimeZoneButton(settings: settings, instrument: model.store.instrument)
                }
                Picker("Candle countdown", selection: $settings.countdown) {
                    ForEach(AppSettings.CountdownPlacement.allCases, id: \.self) { Text($0.rawValue) }
                }
                .help("Show time left in the current candle beneath the price on the right axis, in the chart header, or both.")
                Toggle("Open Iris Studio at launch", isOn: $settings.openStudio)
                Toggle("One-click trading in Iris Paper", isOn: Binding(get: { settings.oneClickPaper }, set: {
                    settings.oneClickPaper = $0
                    model.practice.quickUnlocked = false
                }))
                    .help("Allow one-click simulated orders. Unlock the Iris Paper bar in Studio for the current virtual account.")
                Toggle("Connect to IBKR at launch", isOn: $settings.connectAtLaunch)
                    .help("Use your last IBKR app and port. Iris opens IB Gateway if selected. Sign in directly with IBKR.")
            }
            Section("Privacy") {
                UsageChoice(usage: settings.usage)
                Text("Reports are kept for 30 days. Turning this off removes the ID from this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                Link("Read the privacy notice", destination: URL(string: "https://iris.itinn.eu/privacy")!)
            }
            Section("Menu bar") {
                Toggle("Show price", isOn: $settings.showPrice)
                Toggle("Show ticker symbol", isOn: $settings.showSymbol)
                    .disabled(!settings.showPrice)
                Toggle("Show daily change (%)", isOn: $settings.showChange)
                    .disabled(!settings.showPrice)
                    .help("Percentage change from the previous close")
                LabeledContent("Preview") {
                    if settings.showPrice {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(AttributedString(model.store.menuBarTitle(at: context.date, showChange: settings.showChange,
                                                                   showSymbol: settings.showSymbol, dark: scheme == .dark)))
                                .monospacedDigit().fontWeight(.medium)
                        }
                    } else {
                        Image(systemName: "chart.bar.xaxis").accessibilityLabel("Iris icon")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
    }
}
