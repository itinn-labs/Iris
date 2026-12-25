import SwiftUI
import UniformTypeIdentifiers

struct TickerProviderPicker: View {
    let providers: DataProviders
    let instrument: Instrument

    var body: some View {
        Picker(instrument.id, selection: Binding(get: { providers.choice(for: instrument) },
                                                set: { providers.set($0, for: instrument) })) {
            Text("Default · \(instrument.supportsMarketData ? providers.us.rawValue : DataProvider.fallback.rawValue)")
                .tag(nil as DataProvider?)
            ForEach(DataProvider.available, id: \.self) { item in
                if (item != .marketData || instrument.supportsMarketData) &&
                    (item != .csv || providers.imports[instrument.id] != nil) {
                    Text(item.rawValue).tag(Optional(item))
                }
            }
        }
        .help("Use this provider for \(instrument.id) in every workspace.")
    }
}

struct ProviderSettings: View {
    let model: StudioModel
    private var providers: DataProviders { model.providers }

    var body: some View {
        Form {
            Section("Chart sources") {
                if providers.offlineDemo {
                    LabeledContent("Offline demo is active") {
                        Button("Resume sources") { providers.resume() }
                    }
                }
                Picker("US stocks and ETFs", selection: Binding(get: { providers.us }, set: providers.setUS)) {
                    ForEach(DataProvider.available.filter { $0 != .csv }, id: \.self) { Text($0.rawValue).tag($0) }
                }
                TickerProviderPicker(providers: providers, instrument: model.store.instrument)
                Text("Ticker choices apply across workspaces. MES and European listings keep IBKR by default. IBKR / Demo uses simulated charts until you connect.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            TokenSection(providers: providers)
            Button("Refresh schedule and credits…") { model.settings.page = .refresh }
        }
        .formStyle(.grouped)
    }
}

struct TokenSection: View {
    let providers: DataProviders
    var onSave: (() -> Void)?
    @State private var token = ""
    @State private var keyError: String?
    @State private var forget = false

    private var trimmed: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Section("MarketData.app") {
            HStack {
                SecureField("API token", text: $token, prompt: Text(providers.hasKey ? "Replace saved token" : "Personal API token"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if !trimmed.isEmpty { save(trimmed) } }
                Button(onSave == nil ? "Save" : "Save & open QQQ") { save(trimmed) }
                    .disabled(trimmed.isEmpty)
                if providers.hasKey && onSave == nil {
                    Button("Forget") { forget = true }
                        .confirmationDialog("Remove the saved token from Keychain?", isPresented: $forget) {
                            Button("Forget token", role: .destructive) { save(nil) }
                        }
                }
            }
            if let keyError { Label(keyError, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            HStack {
                Label(providers.hasKey ? "Token saved in Keychain" : "One personal key per user", systemImage: "key")
                Spacer()
                Link("Get a token ↗", destination: URL(string: "https://dashboard.marketdata.app/")!)
            }.font(.callout)
            Text("Iris stores your key in Keychain and requests data directly from MarketData.app on this Mac. Delayed or historical charts use credits.")
                .foregroundStyle(.secondary).font(.callout)
        }
    }

    private func save(_ value: String?) {
        do {
            try providers.updateToken(value)
            token = ""
            keyError = nil
            if value != nil { onSave?() }
        } catch { keyError = error.localizedDescription }
    }
}

struct RefreshSettingsView: View {
    let model: StudioModel

    var body: some View {
        Form {
            if !model.providers.hasKey {
                Section {
                    LabeledContent("No personal token") {
                        Button("Set up MarketData.app…") { model.settings.page = .market }
                    }
                }
            }
            let charts = Set((model.current.active.map(\.store) + model.watchStores)
                .filter { $0.provider == .marketData }.map { $0.instrument.marketSymbol })
            let additional = Set(model.alertPrices.map { $0.instrument.marketSymbol }).subtracting(charts)
            MarketRefreshSettings(providers: model.providers, refresh: model.marketRefresh,
                                  symbols: charts.count, alertPrices: additional.count)
        }
        .formStyle(.grouped)
    }
}

struct CSVImportView: View {
    let model: StudioModel
    var onImport: (() -> Void)?
    private var providers: DataProviders { model.providers }
    @State private var symbol = ""
    @State private var frame = Interval.day
    @State private var importTask: Task<Void, Never>?
    private var reading: Bool { importTask != nil }
    @State private var message: String?
    @State private var removing: Instrument?

    var body: some View {
        Form {
            Section("Import historical candles") {
                TextField("Ticker", text: $symbol, prompt: Text(model.store.instrument.id))
                    .textFieldStyle(.roundedBorder).disabled(reading)
                Picker("File timeframe", selection: $frame) {
                    ForEach(model.settings.timeframes.filter { $0.minutes <= 1440 }, id: \.self) { Text($0.rawValue) }
                }.disabled(reading)
                HStack {
                    Button("Choose CSV…") { choose() }.disabled(reading)
                    if reading { ProgressView().controlSize(.small) }
                }
                Text("Iris keeps a copy on this Mac and uses it for this ticker across workspaces.")
                    .foregroundStyle(.secondary).font(.callout)
                Text("time,open,high,low,close,volume").monospaced().textSelection(.enabled)
                Text("Volume is optional. Time can be exchange time, ISO 8601 or a Unix timestamp.")
                    .foregroundStyle(.secondary).font(.callout)
                if let message { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled) }
            }
            if !providers.imports.isEmpty {
                Section("On this Mac") {
                    ForEach(providers.imports.keys.sorted(), id: \.self) { id in
                        if let entry = providers.imports[id], let item = Instrument.find(id, names: model.settings.symbolNames) {
                            HStack {
                                Text("\(id) · \(entry.interval.rawValue) · \(entry.count) bars").lineLimit(1)
                                Spacer()
                                Button("Open") {
                                    providers.set(.csv, for: item)
                                    model.store.select(item, entry.interval)
                                    onImport?()
                                }
                                Button { removing = item } label: { Image(systemName: "trash").iconTarget() }
                                    .buttonStyle(.plain).help("Remove the imported copy of \(id)")
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { importTask?.cancel() }
        .alert("Remove the imported copy of \(removing?.id ?? "")?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("Remove", role: .destructive) {
                do { try providers.removeCSV(for: item) } catch { message = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Your original CSV stays on disk. Charts using this copy return to the default source.") }
    }

    private func choose() {
        let entered = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let item = entered.isEmpty ? model.store.instrument : Instrument.find(entered, names: model.settings.symbolNames) else {
            message = "Enter a ticker such as QQQ, MES or IBIS:VOW3."
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.message = "Import \(frame.rawValue) candles for \(item.id) on this Mac. Use exchange time, ISO 8601 or Unix timestamps."
        panel.prompt = providers.imports[item.id] == nil ? "Import for \(item.id)" : "Replace \(item.id) import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        message = nil
        importTask = Task { [frame] in
            defer { importTask = nil }
            do {
                try await providers.importCSV(url, instrument: item, interval: frame)
                if onImport != nil || model.store.instrument.id == item.id { model.store.select(item, frame) }
                onImport?()
            } catch { message = error.localizedDescription }
        }
    }
}
