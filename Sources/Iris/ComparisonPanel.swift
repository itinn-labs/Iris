import SwiftUI

struct ComparisonPeriodPicker: View {
    @Bindable var run: ComparisonRun
    let provider: DataProvider

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("Period", selection: $run.period.choice) {
                ForEach(ComparisonPeriod.Choice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .accessibilityLabel("Comparison period")
            if provider == .marketData {
                Text("Comparisons use MarketData.app credits. Long 1m studies can use hundreds.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if run.period.choice == .custom {
                let bounds = ComparisonPeriod.bounds
                HStack {
                    DatePicker("From", selection: $run.period.from, in: bounds.lowerBound...run.period.through,
                               displayedComponents: .date)
                    DatePicker("To", selection: $run.period.through, in: run.period.from...bounds.upperBound,
                               displayedComponents: .date)
                }
                .environment(\.timeZone, .gmt)
                .controlSize(.small)
            }
            if run.period.latest == nil {
                Text("Available Jan 2, 2025 – Dec 11, 2026 · \(run.period.quarters.reduce(0) { $0 + $1.days.count }) US sessions selected")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ComparisonPanel: View {
    let store: MarketStore
    let settings: AppSettings
    @Binding var cost: Double
    let accent: Color
    let back: () -> Void
    @Environment(\.dismiss) private var dismiss

    @AppStorage("equitySimulationShares") private var shares = 1
    private var future: Bool { store.instrument.isFuture }
    private var run: ComparisonRun { store.comparison }
    private var presets: Bool { run.comparingPresets }
    private var combinations: Bool { run.mode == .combinations || run.mode == .recommended }
    private var excluded: [Interval] {
        settings.favoriteIntervals.filter { !HullSimulation.supports(store.instrument, $0) }
    }
    private func label(_ trial: StrategyTrial) -> String {
        combinations && !trial.title.hasSuffix(" " + trial.interval.rawValue) ? "\(trial.title) · \(trial.interval.rawValue)" : trial.title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: back) { Label(presets ? "Presets" : "Strategies", systemImage: "chevron.left") }
                    .buttonStyle(.borderless)
                Spacer()
                Text("Simulation only").font(.callout.weight(.medium)).foregroundStyle(accent)
                Button("Done") { dismiss() }.controlSize(.small)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(run.mode == .recommended ? "Preset intervals" : combinations ? "Presets × Favorites" : presets ? "Strategy presets" : "\(store.strategyIndicators.name) · Favorites")
                        .font(.title3.bold())
                    if combinations {
                        let names = run.presetNames.count
                        let frames = Set(run.trials.map(\.interval)).count
                        Text("\(names) \(names == 1 ? "preset" : "presets") · \(frames) \(frames == 1 ? "interval" : "intervals") · \(run.trials.count) combinations")
                            .font(.callout)
                    } else if presets, let first = run.trials.first {
                        Text("\(first.interval.rawValue) · \(run.trials.count) configurations").font(.callout)
                    } else {
                        Text("\(store.strategyHours.short) · \(store.strategyIndicators.wave?.riskSummary ?? store.strategy.exits.summary(for: store.instrument))   /   \(store.strategyIndicators.summary)").font(.callout)
                    }
                    Text(historyLabel)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if run.progress != nil {
                    Button("Cancel") { run.cancel(); back() }
                } else {
                    Button {
                        if presets {
                            store.comparePresets(run.presetNames, favorites: run.mode == .combinations ? settings.favoriteIntervals : nil, refresh: true, recommended: run.mode == .recommended)
                        } else { store.compare(settings.favoriteIntervals, refresh: true) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
            }
            if let progress = run.progress {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(progress)
                }
                .frame(height: 54)
                Text(store.source == .historical
                     ? "All trials use the same \(store.sourceName) history. Only complete sessions in common are scored."
                     : store.source == .demo
                     ? "All trials use the same simulated prices. Results illustrate the rules on synthetic data."
                     : future && run.activePeriod.latest == nil
                     ? "Each MES contract warms up separately. All rows use the same \(run.source.rawValue) bars. Short intervals can take much longer to load. You can close this panel and come back."
                     : "All rows use the same \(run.source.rawValue) bars. IBKR history can take a few minutes. You can close this panel and come back.")
                    .foregroundStyle(.secondary)
            } else if let result = run.result {
                table(result)
            } else {
                Text(run.error ?? "Comparison stopped. Refresh to try again.").foregroundStyle(.secondary)
            }
            if run.excludedWaveRuns > 0 {
                Text("Skipped \(run.excludedWaveRuns) WaveTrend runs. The chart interval must divide the active 1h and 4h filter periods evenly.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if (run.mode == .favorites || run.mode == .combinations) && !excluded.isEmpty {
                Text("Excluded \(excluded.map(\.rawValue).joined(separator: ", ")) · The strategy needs bars shorter than 6½ hours.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.automatic)
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: combinations ? 730 : presets ? 676 : 532)
    }

    private var historyLabel: String {
        let period = run.activePeriod
        if store.source == .historical { return "\(store.instrument.id) · \(store.sourceName) · \(period.choice.rawValue)" }
        let symbol = future ? run.contract : store.instrument.symbol
        let name = future && period.latest == nil ? "MES · \(period.quarters.count) contracts" : symbol
        let source = store.source == .demo ? "\(store.instrument.symbol) · Demo · Synthetic history" : "IBKR · \(name)"
        return "\(source) · \(period.choice.rawValue)"
    }

    private func sample(_ result: TimeframeComparison) -> String {
        let dates = result.sessions
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = settings.timeZone(for: store.instrument)
        formatter.dateFormat = "MMM d, yyyy"
        let first = formatter.string(from: Date(timeIntervalSince1970: Double(dates.first!)))
        let last = formatter.string(from: Date(timeIntervalSince1970: Double(dates.last!)))
        formatter.dateFormat = "MMM d, HH:mm z"
        return "\(dates.count) shared sessions · \(first) – \(last)   /   Run \(formatter.string(from: run.started))"
    }

    private func summary(_ rows: [TimeframeComparison.Row]) -> String {
        guard let first = rows.first, first.count > 0 else {
            return "No trades closed in this sample."
        }
        let tied = rows.prefix { $0.count > 0 && $0.stats.net == first.stats.net }
        let leader = tied.count > 1 ? "\(tied.count) tied" : label(first.trial)
        let sign = first.stats.net > 0 ? "+" : ""
        let note = first.stats.net > 0 ? "" : " · No net gains after costs"
        return "Highest net in this sample · \(leader)  \(sign)\(priceText(first.stats.net)) \(future ? "pt" : "USD")\(note)"
    }

    @ViewBuilder private func table(_ result: TimeframeComparison) -> some View {
        let rows = result.ranked(cost: cost, quantity: future ? 1 : shares)
        let limit = max(rows.map { abs($0.stats.net) }.max() ?? 0, 0.25)
        Text(sample(result)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        let expected = run.activePeriod.quarters.reduce(0) { $0 + $1.days.count }
        if expected > result.sessions.count {
            Text("Only \(result.sessions.count) of \(expected) requested sessions were complete across all rows after indicator warm-up.")
                .font(.callout).foregroundStyle(.orange)
        }
        Text(summary(rows)).font(.callout.weight(.semibold)).foregroundStyle(accent).lineLimit(2)
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text(presets ? "Preset · SL / TP" : "Interval").frame(width: presets ? 218 : 48, alignment: .leading)
                if combinations { Text("Interval").frame(width: 48, alignment: .leading) }
                Text("Trades").frame(width: 44, alignment: .trailing)
                Text("Win %").frame(width: 56, alignment: .trailing)
                Spacer()
                Text(future ? "Net pts ↓" : "Net USD ↓").frame(width: 69, alignment: .trailing)
                Text("Last \(min(5, result.sessions.count))").frame(width: 65, alignment: .trailing)
                Text("Max DD").frame(width: 64, alignment: .trailing)
                Color.clear.frame(width: 10, height: 1)
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 7)
            Divider()
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(rows, id: \.trial.id) { row in
                        Button {
                            store.apply(row.trial)
                            back()
                        } label: {
                            rowView(row, limit: limit)
                        }
                        .buttonStyle(.plain)
                        .help(presets ? "Apply \(label(row.trial)) · \(row.trial.strategy.indicators.summary) · \(row.trial.strategy.indicators.wave?.riskSummary ?? row.trial.strategy.exits.turnExit?.summary ?? "No Hull exit")"
                              : "Switch the chart to \(row.interval.rawValue). The chart replays its own loaded history.")
                    }
                }
            }
            .frame(height: CGFloat(presets ? min(rows.count, 7) * 48 : min(rows.count, 8) * 34))
            Divider()
        }
        if future {
            Stepper(value: $cost, in: 0...5, step: 0.25) {
                Text("Round trip cost  \(priceText(cost)) pt").monospacedDigit()
            }.controlSize(.small)
        } else {
            EquitySizing(shares: $shares, cost: $cost)
        }
        Text("Sorted by net after costs. Last \(min(5, result.sessions.count)) shows net over the latest shared sessions. Max DD is the largest drop in closed-trade equity, in \(future ? "points" : "USD").")
            .font(.caption).foregroundStyle(.secondary)
        let selection = combinations ? "the preset and interval" : presets ? "the preset" : "the interval"
        let wave = run.trials.contains { $0.strategy.indicators.wave != nil }
        let note = wave ? "WaveTrend can hold overnight. All-hours entries include shortened days between shared dates. Positions close at contract or sample end." : "Only full sessions after indicator warm-up count. Small samples can mislead."
        Text("\(note) Select a row to apply \(selection) to the chart, which uses its own history.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func rowView(_ row: TimeframeComparison.Row, limit: Double) -> some View {
        let net = row.stats.net
        let active = row.interval == store.interval && (!presets || row.trial.strategy == store.strategy)
        let color: Color = net < 0 ? .red : net > 0 ? .green : .secondary
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.trial.title).fontWeight(.semibold)
                if presets {
                    let config = row.trial.strategy
                    let hours = config.indicators.sessionChoice(for: store.instrument).hours(on: store.chartHours)
                    let description = config.indicators.wave?.riskSummary ?? "\(config.exits.summary(for: store.instrument)) · \(config.indicators.entrySummary)"
                    Text("\(hours.short) · \(description)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: presets ? 218 : 48, alignment: .leading)
            if combinations { Text(row.interval.rawValue).fontWeight(.medium).frame(width: 48, alignment: .leading) }
            Text("\(row.count)").frame(width: 44, alignment: .trailing)
            Text(row.count == 0 ? "—" : String(format: "%.1f%%", Double(row.stats.wins) * 100 / Double(row.count)))
                .frame(width: 56, alignment: .trailing)
            GeometryReader { area in
                let half = area.size.width / 2
                let width = half * abs(net) / limit
                Rectangle().fill(.secondary.opacity(0.35)).frame(width: 1).offset(x: half)
                RoundedRectangle(cornerRadius: 2).fill(color.opacity(0.8))
                    .frame(width: width, height: 8).offset(x: net < 0 ? half - width : half, y: 4)
            }.frame(height: 16)
            Text(row.count == 0 ? "—" : priceText(net)).fontWeight(.semibold).frame(width: 69, alignment: .trailing)
            Text(row.recent.map(priceText) ?? "—").frame(width: 65, alignment: .trailing)
            Text(row.count == 0 ? "—" : priceText(row.stats.drawdown)).frame(width: 64, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).frame(width: 10)
        }
        .font(.callout.monospacedDigit())
        .lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 7).frame(height: presets ? 46 : 32)
        .background(accent.opacity(active ? 0.1 : 0),
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }
}
