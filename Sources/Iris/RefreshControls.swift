import SwiftUI

struct CreditBalanceView: View {
    let providers: DataProviders
    @State private var checking = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    if let credits = providers.credits.balance(at: context.date) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(credits.remaining) of \(credits.limit) credits left").monospacedDigit()
                                .foregroundStyle(credits.remaining <= providers.refresh.reserve ? Color.orange : .primary)
                            Text("Resets \(credits.reset.formatted(date: .abbreviated, time: .shortened)) local")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(providers.hasKey ? "Balance unknown" : "Token required").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(checking ? "Checking…" : "Check balance") {
                    let api = providers.api
                    checking = true
                    failure = nil
                    Task {
                        defer { checking = false }
                        do { try await api.checkBalance(for: 0, force: true) }
                        catch { if providers.api === api { failure = error.localizedDescription } }
                    }
                }
                .disabled(checking || !providers.hasKey)
            }
            if let failure { Text(failure).foregroundStyle(.orange).font(.caption) }
        }
    }
}

struct MarketRefreshSettings: View {
    @Bindable var providers: DataProviders
    let refresh: MarketRefresh
    let symbols: Int
    let alertPrices: Int

    var body: some View {
        Section("MarketData.app refresh") {
            CreditBalanceView(providers: providers)
            Stepper(value: $providers.refresh.reserve, in: 0...10000, step: 5) {
                LabeledContent("Keep in reserve", value: "\(providers.refresh.reserve) credits")
            }
            Picker("Candles", selection: $providers.refresh.candles) {
                ForEach(RefreshRate.allCases, id: \.self) { Text($0.title) }
            }
            Toggle("Hybrid mode · Midpoint prices", isOn: $providers.refresh.hybrid)
            if providers.refresh.hybrid {
                Picker("Prices", selection: $providers.refresh.prices) {
                    ForEach(RefreshRate.allCases.filter { $0 != .daily }, id: \.self) { Text($0.title) }
                }
                Text("Midpoints update the price and change. Candles and indicators remain delayed. Live prices depend on access and market hours. Extended prices may be delayed.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            Toggle("Include premarket and after hours", isOn: $providers.refresh.extended)
            if symbols + alertPrices > 0 {
                let options = providers.refresh
                let estimate = options.estimatedCredits(symbols: symbols)
                    + (options.hybrid ? alertPrices * options.prices.updatesPerSession(extended: false) : 0)
                let count = symbols + alertPrices
                let budget = providers.credits.window
                Text("Estimated session cost for \(count) \(count == 1 ? "ticker" : "tickers") · \(estimate) credits, plus initial loads and manual requests.")
                    .font(.callout)
                    .foregroundStyle(estimate + providers.refresh.reserve > (budget?.limit ?? Int.max) ? Color.orange : .secondary)
            }
            Text("Iris polls open charts, visible watchlists, active midpoint alerts and the menu-bar ticker during US trading hours. Daily refresh runs after the close. Refresh All checks every MarketData.app tile, even outside trading hours.")
                .foregroundStyle(.secondary).font(.callout)
            Text("Allow one credit per ticker for each candle or price update. Iris pauses requests that would use the reserve. Set it to zero to use the full balance.")
                .foregroundStyle(.secondary).font(.callout)
            if let message = refresh.message { Text(message).font(.callout).foregroundStyle(.orange) }
        }
        .toggleStyle(.switch)
    }
}

struct OverviewRefresh: View {
    let model: StudioModel
    let now: Date
    let openSettings: () -> Void
    @State private var details = false
    private var refresh: MarketRefresh { model.marketRefresh }
    private var providers: DataProviders { model.providers }
    private var targets: [MarketStore] { model.current.panes.map(\.store).filter { $0.provider == .marketData } }
    private var estimate: Int {
        Set(targets.map(\.marketPage)).count +
            (providers.refresh.hybrid ? Set(targets.map { $0.instrument.marketSymbol }).count : 0)
    }

    var body: some View {
        let charts = targets
        if !charts.isEmpty {
            let balance = providers.credits.balance(at: now)
            let low = balance.map { $0.remaining - providers.refresh.reserve < estimate } == true
            Button {
                details = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: refresh.message != nil || low ? "exclamationmark.triangle.fill" : "gauge.with.dots.needle.67percent")
                    Text(balance.map { "\($0.remaining) credits" } ?? "Credits")
                }
                .foregroundStyle(refresh.message != nil || low ? Color.orange : .secondary)
                .frame(minHeight: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(refresh.message ?? "MarketData.app balance, reserve and refresh settings")
            .popover(isPresented: $details) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("MarketData.app").font(.headline)
                    CreditBalanceView(providers: providers)
                    Text("\(charts.count) charts · Up to \(estimate) credits per full refresh · \(providers.refresh.reserve) reserved")
                    Text("Only MarketData.app charts refresh. Other sources stay unchanged.").font(.callout).foregroundStyle(.secondary)
                    if low { Text("Refresh All paused to protect your reserve.").foregroundStyle(.orange) }
                    if !providers.hasKey { Text("Save your personal API token in Settings.").foregroundStyle(.orange) }
                    LabeledContent("Candles", value: providers.refresh.candles.title)
                    if providers.refresh.hybrid { LabeledContent("Midpoints", value: providers.refresh.prices.title) }
                    if let last = refresh.lastSuccess { LabeledContent("Last update", value: last.formatted(date: .omitted, time: .standard)) }
                    if let message = refresh.message { Text(message).foregroundStyle(.orange) }
                    Button(providers.hasKey ? "Refresh Settings…" : "Add token…") {
                        details = false
                        model.settings.page = providers.hasKey ? .refresh : .market
                        openSettings()
                    }
                }
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true).padding(16).frame(width: 335)
            }
            Button {
                if !providers.hasKey || low { details = true }
                else { Task { await refresh.run(charts, providers: providers, manual: true) } }
            } label: {
                Label(refresh.busy ? "Refreshing…" : "Refresh All", systemImage: "arrow.clockwise")
                    .frame(minHeight: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(refresh.busy)
            .help("Refresh all \(charts.count) MarketData.app tiles · Up to \(estimate) credits. Other sources stay unchanged.")
            .fixedSize()
        }
    }
}
