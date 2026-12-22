import SwiftUI

/// Only covers an empty plot. Keep the last chart and its stale label during reconnects.
struct ChartPlaceholder: View {
    let model: StudioModel
    let store: MarketStore
    let openSettings: () -> Void
    let connection: () -> Void

    var body: some View {
        if store.chartBars.displayed.isEmpty {
            let history = store.history(at: .now)
            let waiting = store.source == .connecting || (store.source != .offline && history == "Waiting")
            let needsKey = store.provider == .marketData && !model.providers.hasKey
            VStack(spacing: 8) {
                if !store.series.candles.isEmpty {
                    Text("No regular-hours candles in this range").font(.headline)
                    Button("Show extended hours") { store.chartHours = .extended }
                } else if needsKey {
                    Image(systemName: "key").font(.title2).foregroundStyle(.secondary)
                    Text("MarketData.app needs your token").font(.headline)
                    Button("Add token…") { show(.market) }
                } else {
                    if waiting {
                        ProgressView().controlSize(.small)
                        Text(store.source == .connecting ? "Connecting to \(model.host.rawValue)…" : "Loading \(store.instrument.symbol) history…")
                    } else {
                        Text(store.source == .offline ? (model.retryDelay > 0 ? "Waiting for IB Gateway" : "IBKR disconnected")
                             : "No history for \(store.instrument.symbol)").font(.headline)
                        let reason = store.source == .offline ? store.connectionError : history
                        if let reason, !reason.isEmpty {
                            Text(reason).foregroundStyle(.secondary).font(.callout).lineLimit(2).help(reason)
                        }
                    }
                    HStack {
                        if store.provider == .csv { Button("CSV Import…") { show(.csv) } }
                        if store.provider == .marketData { Button("Provider settings…") { show(.market) } }
                        Button("Market data…", action: connection)
                    }
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 380)
            .padding(.horizontal)
        }
    }

    private func show(_ page: AppSettings.Page) {
        model.settings.page = page
        openSettings()
    }
}
