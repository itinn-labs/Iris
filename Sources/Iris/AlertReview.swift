import SwiftUI

extension AlertHit {
    // Older signal records only have a close time. At 10:00 that means
    // the candle ending at 10:00, whereas a trade at 10:00 starts the next bar.
    func target(for item: Instrument) -> Int {
        if let candleStart { return candleStart }
        let stamp = Int(time.timeIntervalSince1970) - (rule.metric.usesBars ? 1 : 0)
        if interval.isIntraday { return stamp }
        return interval.calendarStart(stamp + (item.isForex ? item.tradingDayShift : 0), zone: item.zone, cmeSession: item.isFuture && rule.source != .demo)
    }

    func candle(in bars: [Candle], item: Instrument) -> Int? {
        let stamp = target(for: item)
        guard let bar = bars.last(where: { $0.time <= stamp }) else { return nil }
        if candleStart != nil || !interval.isIntraday { return bar.time == stamp ? stamp : nil }
        guard stamp < (bar.coveredUntil ?? (bar.time + interval.seconds)) else { return nil }
        return bar.time
    }
}

// A snapshot in a separate window lets the user inspect the event without
// moving a linked workspace, changing subscriptions or starting a simulation.
struct AlertReview: View {
    let model: StudioModel
    let hit: AlertHit
    let item: Instrument
    @State private var plot = CandlePlot()
    @State private var inspected: Candle?
    @State private var snapshot: SessionBars?
    @State private var target: Int?
    @State private var requested = false

    private var zone: TimeZone { model.settings.timeZone(for: item) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(item.id) · \(hit.title)").font(.headline)
                    Text(hit.detail).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Center candle", systemImage: "scope") { plot.revealAlert() }.disabled(target == nil)
            }.padding(16)
            Divider()
            if let snapshot, let target {
                Chart(plot: plot, sessions: snapshot, price: nil, instrument: item, interval: hit.interval,
                      compact: false, timeZone: zone, indicators: studies, simulation: nil, inspected: $inspected,
                      requestOlder: { _ in }, alertCandle: target)
            } else {
                loading.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text(hit.time, format: .dateTime.month().day().year().hour().minute(.twoDigits).second(.twoDigits).timeZone())
                    .environment(\.timeZone, zone)
                Spacer()
                if let bar = inspected {
                    Text("O \(item.formatPrice(bar.open))  H \(item.formatPrice(bar.high))  L \(item.formatPrice(bar.low))  C \(item.formatPrice(bar.close))")
                        .monospacedDigit()
                } else {
                    Text(hit.rule.source == .midpoint ? "Midpoint trigger · Delayed candles" : "Alert review · \(hit.interval.rawValue)")
                }
            }.font(.caption).foregroundStyle(.secondary).padding(12)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if let bars = hit.reviewBars, capture(bars) { return }
            guard model.alertSource(for: item) == hit.rule.source else { return }
            let candidates = model.current.active.map(\.store) + model.watchFeeds.values + model.signalFeeds.values
            for store in candidates where store.instrument.id == item.id && store.interval == hit.interval {
                guard !store.showingCache else { continue }
                switch hit.rule.source {
                case .demo: guard store.source == .demo else { continue }
                case .midpoint: guard store.provider == .marketData else { continue }
                case .broker: guard store.source == .connected || store.source == .offline else { continue }
                }
                if capture(store.series.candles) { return }
            }
            if hit.rule.source != .midpoint { load() }
        }
    }

    private var studies: Indicators {
        var studies = hit.rule.signal?.indicators ?? Indicators()
        studies.clear()
        if let spec = hit.rule.signal, !spec.kind.strategy {
            studies.hours = IndicatorSessions()
            switch spec.kind {
            case .custom:
                if var instance = spec.reference?.instance {
                    instance.enabled = true
                    instance.visibility = nil
                    instance.session = .chart
                    if let key = spec.reference?.output { instance.hidden.remove(key) }
                    studies.studies = [instance]
                }
            case .rsiHigh, .rsiLow: studies.rsi = true
            case .waveCross, .waveSetup:
                studies.waveTrend = true
                studies.wave.session = .chart
            case .priceEMA, .emaPair:
                studies.ribbon = true
                studies.averages = Array(spec.averages.prefix(spec.kind == .priceEMA ? 1 : 2))
                for i in studies.averages.indices { studies.averages[i].enabled = true }
            case .vwap: studies.vwap = true
            case .hull: studies.hull = true
            default: break
            }
        }
        return studies
    }

    private func capture(_ bars: [Candle]) -> Bool {
        let hours = hit.rule.metric == .indicator ? hit.rule.signal?.hours ?? .extended : .extended
        let sessions = SessionBars(bars, instrument: item, interval: hit.interval, hours: hours)
        guard let start = hit.candle(in: sessions.displayed, item: item) else { return false }
        target = start
        snapshot = sessions
        return true
    }

    private func load() {
        requested = true
        model.beginReview(hit, item: item)
    }

    @ViewBuilder private var loading: some View {
        if model.alertSource(for: item) != hit.rule.source {
            ContentUnavailableView("Waiting for \(hit.rule.source.rawValue)", systemImage: "antenna.radiowaves.left.and.right",
                description: Text("Reconnect the alert’s data source and open this event again."))
        } else if let feed = model.reviewFeed {
            let bars = feed.series.candles
            let earlier = (bars.first?.time ?? Int.min) > hit.target(for: item)
            VStack(spacing: 10) {
                if feed.paging.busy || feed.awaitingHistory || feed.source == .connecting ||
                    (bars.isEmpty && feed.source == .historical && feed.history(at: .now) == "Waiting") {
                    ProgressView().controlSize(.small)
                    Text("Finding the triggering candle…")
                } else if earlier && feed.paging == .ready && feed.canLoadOlder {
                    if hit.rule.source == .midpoint {
                        Button("Load earlier candles · Uses API credits") { feed.loadOlder() }
                    } else {
                        ProgressView().onAppear { feed.loadOlder(through: hit.target(for: item)) }
                    }
                } else {
                    Text("Triggering candle unavailable").font(.headline)
                    Text(bars.isEmpty ? feed.history(at: .now) : "The available history does not cover this event.")
                    Button(hit.rule.source == .midpoint ? "Retry · Uses API credits" : "Retry") { load() }
                }
            }.onChange(of: bars, initial: true) {
                if !feed.showingCache, capture(bars) { model.endReview() }
            }
        } else if hit.rule.source == .midpoint && !requested {
            VStack {
                Text("No matching candles are loaded. MarketData.app may charge credits.")
                Button("Load delayed candles") { load() }
            }
        } else {
            Button("Load chart") { load() }
        }
    }
}
