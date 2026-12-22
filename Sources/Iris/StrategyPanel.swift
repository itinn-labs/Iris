import SwiftUI

struct StrategyPanel: View {
    @Bindable var store: MarketStore
    let plot: CandlePlot
    let accent: Color
    let settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @AppStorage("mesRoundTripPoints") private var mesCost = 1.0
    @AppStorage("equityRoundTripDollars") private var stockCost = 0.02
    @AppStorage("equitySimulationShares") private var shares = 1
    private var future: Bool { store.instrument.isFuture }
    private var cost: Double { future ? mesCost : stockCost }
    private var quantity: Int { future ? 1 : shares }
    private enum Page { case strategy, indicators, presets, comparison }
    @State private var page = Page.strategy

    private var supported: Bool { HullSimulation.supports(store.instrument, store.interval) }
    private var bars: [Candle] { store.chartBars.displayed }

    var body: some View {
        switch page {
        case .indicators:
            if let wave = $store.strategyIndicators.wave.whilePresent() {
                WaveStrategyEditor(strategy: wave, tick: store.instrument.tick, intervals: settings.timeframes) { page = .strategy }
            } else {
                StrategyIndicatorEditor(indicators: $store.strategyIndicators, future: future,
                                        hours: store.strategyHours, atrLength: store.strategy.exits.atrLength) { page = .strategy }
            }
        case .presets:
            StrategyPresetsPanel(store: store, favorites: settings.favoriteIntervals, back: { page = .strategy }) {
                page = .comparison
            }.fittingPanel(width: 464)
        case .comparison:
            ComparisonPanel(store: store, settings: settings, cost: future ? $mesCost : $stockCost, accent: accent) {
                page = store.comparison.comparingPresets ? .presets : .strategy
            }
        default:
            strategy.fittingPanel(width: 396)
        }
    }

    private var strategyPicker: some View {
        let choices = store.strategyChoices
        let current = choices.first { $0.config == store.strategy }?.name
        return Picker("Strategy preset", selection: Binding(
            get: { current },
            set: { name in
                if let preset = choices.first(where: { $0.name == name }) { store.strategy = preset.config }
            }
        )) {
            if current == nil {
                Text("\(store.strategyIndicators.name) · Custom").tag(String?.none)
            }
            ForEach(choices, id: \.name) { preset in
                let family = preset.config.indicators.wave == nil ? "Hull" : "WaveTrend"
                let prefix = "\(family) · "
                Text(preset.name.hasPrefix(prefix) ? preset.name : prefix + preset.name).tag(Optional(preset.name))
            }
        }
        .lineLimit(1)
        .help("Apply the preset to this chart without changing its timeframe.")
    }

    private var strategy: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Strategies").font(.headline)
                Spacer()
                Text("Simulation only").font(.callout.weight(.medium)).foregroundStyle(accent)
                Button("Done") { dismiss() }.controlSize(.small)
            }
            Divider()
            strategyPicker
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Simulate trades").fontWeight(.medium)
                    Text("\(future ? "1 MES" : store.instrument.symbol) · \(store.strategyIndicators.name) · \(store.strategyIndicators.wave?.schedule.rawValue ?? "09:30–16:00 New York")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Simulate trades", isOn: $store.simulateHull)
                    .labelsHidden().toggleStyle(.switch).disabled(!supported && !store.simulateHull)
            }
            if !future {
                EquitySizing(shares: $shares, cost: $stockCost)
            }
            Group {
                if let wave = $store.strategyIndicators.wave.whilePresent() {
                    waveControls(wave)
                } else {
                    Picker("Indicator session", selection: Binding(
                        get: { store.strategyIndicators.sessionChoice(for: store.instrument) },
                        set: { store.strategyIndicators.session = $0 }
                    )) { SessionOptions(chartHours: store.chartHours) }
                    .help("Applies to Hull, VWAP, EMA and ATR. Entry and exit times stay within regular hours.")
                    let reference = store.strategyIndicators.reference
                    let distance = store.strategyIndicators.emaDistanceATR.map { " Close must be less than \($0.formatted()) ATR from the EMA." } ?? ""
                    Text("Long on an upward Hull turn below \(reference). Short on a downward turn above it.\(distance) Entry at the next open, flat by 16:00 ET.")
                        .font(.callout)
                    HStack {
                        let exits = store.strategy.exits
                        VStack(alignment: .leading, spacing: 2) {
                            Text(exits.summary(for: store.instrument)).monospacedDigit()
                            if let turn = exits.turnExit { Text(turn.summary).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button { page = .presets } label: {
                            Label("Exits & presets", systemImage: "bookmark")
                        }
                        .controlSize(.small)
                    }
                    HStack(spacing: 12) {
                        Text("Show")
                        Toggle("Hull", isOn: $store.strategyIndicators.showHull)
                            .accessibilityLabel("Show strategy Hull")
                        Toggle(store.strategyIndicators.filter, isOn: $store.strategyIndicators.showReference)
                            .accessibilityLabel("Show strategy \(store.strategyIndicators.filter)")
                        Spacer()
                        Button { page = .indicators } label: {
                            Label("Edit indicators", systemImage: "slider.horizontal.3")
                        }
                        .controlSize(.small)
                    }
                    .toggleStyle(.checkbox)
                    .help("Show or hide the strategy lines. Both calculations stay active.")
                }
                Divider()
                HStack {
                    Text("Timeframe")
                    Menu(store.interval.rawValue) {
                        ForEach(settings.timeframes.filter { HullSimulation.supports(store.instrument, $0) }, id: \.self) { frame in
                            Button(frame.rawValue) { store.select(store.instrument, frame) }
                        }
                    }
                    .frame(width: 92).accessibilityLabel("Strategy timeframe")
                    Spacer()
                    Button {
                        store.compare(settings.favoriteIntervals)
                        page = .comparison
                    } label: {
                        Label("Compare favorites", systemImage: "chart.bar.xaxis")
                    }
                    .controlSize(.small)
                }
                ComparisonPeriodPicker(run: store.comparison, provider: store.provider)
            }
            if !supported {
                Text("Choose an interval shorter than the 6½-hour US session so a signal can fill at the next open.")
                    .foregroundStyle(.secondary)
            } else if let wave = store.strategyIndicators.wave, !wave.supports(store.interval) {
                Text("Choose an interval that divides the active 1h or 4h filter evenly, or turn off that filter.").foregroundStyle(.orange)
            } else if store.strategyIndicators.wave != nil && store.chartHours == .regular {
                Text("Chart replay needs extended hours to display all fills. Comparisons can run on either chart session.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let replay = store.simulation {
                results(replay)
            } else if store.simulateHull {
                Text(store.source == .offline ? "Reconnect to load session candles." : "Waiting for bars").foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 3) {
                Text(store.strategyIndicators.summary).fontWeight(.medium)
                if store.strategyIndicators.wave != nil {
                    Text("\(store.strategyHours.rawValue) for indicators · Trading hours in New York time.")
                } else {
                    Text("\(store.strategyHours.rawValue) for indicators · Regular hours for simulated trades.")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .buttonStyle(.automatic)
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 396)
    }

    @ViewBuilder private func waveControls(_ binding: Binding<WaveStrategy>) -> some View {
        let wave = binding.wrappedValue
        Picker("Indicator session", selection: binding.settings.session) { SessionOptions(chartHours: store.chartHours) }
        Text("Buy an upward cross below −\(wave.settings.threshold). Sell short on a downward cross above +\(wave.settings.threshold). Enter at the next open if filters pass.")
            .font(.callout)
        HStack {
            Text(wave.riskSummary).monospacedDigit()
            Spacer()
            Button("Presets & compare") { page = .presets }.controlSize(.small)
        }
        HStack {
            Toggle("Show WT pane", isOn: binding.showPane).toggleStyle(.checkbox)
            Spacer()
            Button { page = .indicators } label: { Label("Edit rules", systemImage: "slider.horizontal.3") }
                .controlSize(.small)
        }
        if wave.showPane && store.presets.current.waveTrend {
            Text("The chart’s WaveTrend pane takes priority. Hide that indicator to see the strategy’s settings.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if store.chartHours == .regular || wave.interval != store.interval {
            HStack {
                if store.chartHours == .regular {
                    Button("Show extended hours for fills") { store.chartHours = .extended }
                }
                if wave.interval != store.interval {
                    Button("Use \(wave.interval.rawValue) preset interval") { store.select(store.instrument, wave.interval) }
                }
            }.controlSize(.small)
        }
    }

    private func date(_ index: Int, time: Bool = false) -> String {
        guard bars.indices.contains(index) else { return "—" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = settings.timeZone(for: store.instrument)
        formatter.dateFormat = time ? "MMM d  HH:mm" : "MMM d"
        return formatter.string(from: Date(timeIntervalSince1970: Double(bars[index].time)))
    }

    @ViewBuilder private func results(_ replay: HullSimulation) -> some View {
        let trades = replay.trades
        let stats = HullSimulation.Results(trades, cost: cost, quantity: quantity)
        Divider()
        VStack(alignment: .leading, spacing: 4) {
            Text(replay.summary).fontWeight(.semibold)
            if let position = replay.open {
                Text("Stop \(priceText(position.stop))" + (position.hasTarget ? " · Target \(priceText(position.target))" : " · No target"))
                    .monospacedDigit()
            }
            TimelineView(.periodic(from: .now, by: 5)) { context in
                Text("\(store.status(at: context.date)) · \(store.interval.rawValue) · \(date(0)) – \(date(bars.count - 1)) · \(settings.zoneName(for: store.instrument))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        HStack {
            figure("Closed", "\(trades.count)")
            figure("Win rate", trades.isEmpty ? "—" : String(format: "%.1f%%", Double(stats.wins) * 100 / Double(trades.count)))
            figure(future ? "Net points" : "Net USD", trades.isEmpty ? "—" : priceText(stats.net))
            figure("Max drawdown", trades.isEmpty ? "—" : priceText(stats.drawdown))
        }
        if !trades.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(future ? "Cumulative net points" : "Cumulative net USD")
                    Spacer()
                    Text("$\(priceText(stats.net * (store.instrument.contractDollarsPerPoint ?? 1))) net").monospacedDigit()
                }
                .font(.callout.weight(.medium))
                curve(stats.equity)
            }
        }
        if future {
            Stepper(value: $mesCost, in: 0...5, step: 0.25) {
                Text("Assumed round trip cost  \(priceText(cost)) pt").monospacedDigit()
            }
            .controlSize(.small)
        }
        let skipped = replay.indicators.wave == nil ? " · Skipped \(replay.skipped)" : ""
        Text("Full sessions \(replay.sessions)\(skipped) · Ambiguous exits \(trades.filter(\.ambiguous).count)\nStop first if both levels hit. Only closed trades count.")
            .font(.caption).foregroundStyle(.secondary)
        Text(guidance(replay, stats)).font(.callout).foregroundStyle(accent)
        if !trades.isEmpty {
            Divider()
            HStack {
                Text("Recent trades · \(settings.zoneName(for: store.instrument))").font(.callout.bold())
                Spacer()
                Button("Latest bar") { plot.reset(); dismiss() }.buttonStyle(.borderless)
            }
            ForEach(trades.indices.suffix(3).reversed(), id: \.self) { i in
                let t = trades[i]
                Button {
                    plot.reveal(t)
                    dismiss()
                } label: {
                    HStack {
                        Text(date(t.position.entry, time: true)).foregroundStyle(.secondary)
                        Text(t.position.side.rawValue)
                        Spacer()
                        Text(t.reason.rawValue + (t.ambiguous ? "*" : ""))
                        Text(future ? "\(priceText(t.points - cost)) pt" : "$\(priceText((t.points - cost) * Double(shares)))")
                            .frame(minWidth: 74, alignment: .trailing)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .font(.callout.monospacedDigit()).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show entry at \(priceText(t.position.price)) and exit at \(priceText(t.price))")
            }
        }
    }

    private func guidance(_ replay: HullSimulation, _ stats: HullSimulation.Results) -> String {
        if store.source == .demo { return "Synthetic bars illustrate the rules. Choose historical market data to evaluate performance." }
        if replay.trades.isEmpty {
            if replay.open != nil || replay.pending != nil { return "Results appear when the first simulated trade closes." }
            if replay.indicators.wave != nil { return "No completed WaveTrend trades. Check filters or compare a longer period." }
            if replay.turns > 0 {
                return replay.turns == 1 ? "The only eligible Hull turn failed the \(replay.indicators.filter) filter."
                    : "None of the \(replay.turns) eligible Hull turns passed the \(replay.indicators.filter) filter."
            }
            if replay.sessions == 0 { return "Waiting for a complete session and enough indicator history." }
            return "Hull never reversed with time left for a next-bar entry. Try a shorter timeframe."
        }
        if stats.net <= 0 { return "No gain after assumed costs. Check another period before drawing conclusions." }
        return "Positive on these bars only. Check a separate period and higher costs before relying on this result."
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func curve(_ values: [Double]) -> some View {
        Canvas { context, size in
            let high = values.max()!, span = max(high - values.min()!, 0.25)
            func y(_ value: Double) -> Double { 3 + (high - value) / span * (size.height - 6) }
            var zero = Path()
            zero.move(to: CGPoint(x: 0, y: y(0)))
            zero.addLine(to: CGPoint(x: size.width, y: y(0)))
            context.stroke(zero, with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            var curve = Path()
            curve.move(to: CGPoint(x: 0, y: y(0)))
            for i in values.indices.dropFirst() {
                curve.addLine(to: CGPoint(x: size.width * Double(i) / Double(values.count - 1), y: y(values[i])))
            }
            context.stroke(curve, with: .color(accent), lineWidth: 2)
        }.frame(height: 52)
    }
}

struct EquitySizing: View {
    @Binding var shares: Int
    @Binding var cost: Double

    var body: some View {
        HStack(spacing: 16) {
            StrategyLength(title: "Shares", value: $shares)
            Stepper(value: $cost, in: 0...5, step: 0.01) {
                Text("Round trip $\(priceText(cost))/share").monospacedDigit()
            }
        }
        .controlSize(.small).font(.callout)
    }
}

struct StrategyIndicatorEditor: View {
    @Binding var indicators: StrategyIndicators
    var future = true
    var hours = TradingHours.extended
    var atrLength: Int?
    let back: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Button(action: back) { Label("Strategies", systemImage: "chevron.left") }
                    .buttonStyle(.borderless)
                Spacer()
                Button("Done") { dismiss() }.controlSize(.small)
            }
            Divider()
            HullEditor(settings: $indicators.hull)
            Divider()
            Picker("Entry filter", selection: Binding(get: { indicators.ema != nil }, set: {
                indicators.ema = $0 ? StrategyIndicators.defaultEMA : nil
                if !$0 { indicators.emaDistanceATR = nil }
            })) {
                Text("VWAP").tag(false)
                Text("EMA").tag(true)
            }
            .pickerStyle(.segmented)
            if let ema = $indicators.ema.whilePresent() {
                HStack {
                    Text("Exponential moving average").font(.headline)
                    Spacer()
                    Button("Restore defaults") {
                        ema.wrappedValue = StrategyIndicators.defaultEMA
                        indicators.emaDistanceATR = nil
                    }.buttonStyle(.borderless)
                }
                StrategyLength(title: "EMA length", value: ema.length)
                Picker("Source", selection: ema.source) {
                    ForEach(PriceSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                LabeledContent("Line color") { LineColor(color: ema.color, name: "Strategy EMA") }
                Text(hours == .extended ? "EMA includes available extended-hours candles."
                     : "EMA uses regular-session candles and continues across trading days.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                HStack {
                    Toggle("Limit EMA distance", isOn: Binding(get: { indicators.emaDistanceATR != nil }, set: {
                        indicators.emaDistanceATR = $0 ? 1 : nil
                    })).toggleStyle(.checkbox)
                    Spacer()
                    if let limit = $indicators.emaDistanceATR.whilePresent() {
                        let input = Binding(get: { limit.wrappedValue }, set: { value in
                            let rounded = (value * 100).rounded() / 100
                            if rounded.isFinite && rounded > 0 { limit.wrappedValue = rounded }
                        })
                        TextField("EMA distance", value: input, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 60)
                            .accessibilityLabel("Maximum EMA distance in ATR multiples")
                        Text("× ATR").foregroundStyle(.secondary)
                        Stepper("EMA distance", value: input, in: 0.01...Double.greatestFiniteMagnitude, step: 0.05)
                            .labelsHidden()
                    }
                }
                Text("Skip entries when the signal closes at or beyond this distance from the EMA. Uses \(atrLength.map { "ATR \($0) from Exits & presets" } ?? "ATR 14 with fixed exits").")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("Session VWAP").font(.headline)
                    Spacer()
                    Button("Restore defaults") {
                        let defaults = StrategyIndicators()
                        indicators.vwapSource = defaults.vwapSource
                        indicators.vwapColor = defaults.vwapColor
                    }.buttonStyle(.borderless)
                }
                Picker("Source", selection: $indicators.vwapSource) {
                    ForEach(StrategyIndicators.VWAPSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .accessibilityLabel("VWAP source")
                LabeledContent("Line color") { LineColor(color: $indicators.vwapColor, name: "Strategy VWAP") }
                Text(hours == .regular ? "VWAP resets at 09:30 New York. Pre-market and after-hours bars are excluded."
                     : future ? "VWAP resets at 17:00 Chicago on every strategy timeframe."
                     : "VWAP starts with the first available bar of each New York day, including pre-market trades.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("Entry rules, length and source affect this simulation and Compare favorites. Colors only affect SIM lines.")
                .font(.callout)
        }
        .buttonStyle(.automatic)
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 396)
    }
}

// SwiftUI can read a disappearing field once more after a preset removes it.
extension Binding {
    func whilePresent<T: Sendable>() -> Binding<T>? where Value == T? {
        guard let last = wrappedValue else { return nil }
        return Binding<T>(get: { wrappedValue ?? last }, set: {
            if wrappedValue != nil { wrappedValue = $0 }
        })
    }
}

struct StrategyLength: View {
    let title: String
    @Binding var value: Int
    var range = 1...Int.max

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: Binding(get: { value }, set: { if range.contains($0) { value = $0 } }),
                      format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 60)
            Stepper(title, value: $value, in: range).labelsHidden()
        }
    }
}
