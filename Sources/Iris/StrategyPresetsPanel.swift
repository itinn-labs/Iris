import SwiftUI

struct StrategyPresetsPanel: View {
    @Bindable var store: MarketStore
    let favorites: [Interval]
    let back: () -> Void
    let compare: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var stop = ""
    @State private var target = ""
    @State private var name = ""
    @State private var removing: String?
    @State private var mode = ComparisonRun.Mode.presets

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var saved: [String: StrategyConfiguration] { store.strategyPresets }
    private var run: ComparisonRun { store.comparison }
    private var selected: [String] { store.strategyChoices.map(\.name).filter { !run.excludedPresets.contains($0) } }
    private var tick: Double { store.instrument.tick }
    private var isATR: Bool { store.strategy.exits.atrLength != nil }
    private var reserved: Bool { saved[trimmed] == nil && store.strategyChoices.contains { $0.name == trimmed } }
    private var runCount: Int {
        let frames = mode == .combinations ? favorites : [store.interval]
        return store.strategyChoices.filter { !run.excludedPresets.contains($0.name) }.reduce(0) { count, choice in
            let intervals = mode == .recommended ? [choice.config.indicators.wave?.interval ?? .fifteen] : frames
            return count + intervals.filter { StrategyTrial(interval: $0, strategy: choice.config).supported(on: store.instrument) }.count
        }
    }
    private var exits: StrategyExits? {
        if store.strategyIndicators.wave != nil { return store.strategy.exits }
        guard let stop = Double(stop.replacingOccurrences(of: ",", with: ".")),
              let target = Double(target.replacingOccurrences(of: ",", with: ".")) else { return nil }
        return StrategyExits(stop: stop, target: target, atrLength: store.strategy.exits.atrLength,
                             turnExit: store.strategy.exits.turnExit, tick: tick)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: back) { Label("Strategies", systemImage: "chevron.left") }
                    .buttonStyle(.borderless)
                Spacer()
                Text("Simulation only").font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
                Button("Done") { dismiss() }.controlSize(.small)
            }
            Divider()
            if let wave = store.strategyIndicators.wave {
                Text("\(wave.schedule.short) · \(wave.riskSummary)").fontWeight(.medium)
                Text("Use Edit rules in Strategies to change filters, stops and targets.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                hullExits
            }
            Divider()
            HStack {
                Text("Presets").font(.headline)
                Spacer()
                Text(store.strategyIndicators.summary).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                TextField("Preset name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if !reserved && saved[trimmed] == nil && exits != nil { save() } }
                Button(saved[trimmed] == nil ? "Save" : "Update") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmed.isEmpty || reserved || exits == nil || saved[trimmed] == store.strategy)
            }
            Text(reserved ? "Choose a new name to save a copy of a built-in preset."
                 : "Click a name to apply it. Check the presets to compare.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(store.strategyChoices, id: \.name) { preset in
                        presetRow(preset.name, preset.config)
                    }
                }
            }
            .frame(height: store.strategyIndicators.wave != nil ? 278 : run.period.choice == .custom ? 150 : 200)
            Divider()
            Picker("Compare", selection: $mode) {
                Text("Current · \(store.interval.rawValue)").tag(ComparisonRun.Mode.presets)
                Text("Preset intervals").tag(ComparisonRun.Mode.recommended)
                Text("All favorites").tag(ComparisonRun.Mode.combinations)
            }
            .pickerStyle(.segmented).labelsHidden()
            if mode == .recommended {
                Text("WaveTrend uses each preset’s interval. Hull runs on 15m.").font(.caption).foregroundStyle(.secondary)
            }
            ComparisonPeriodPicker(run: run, provider: store.provider)
            HStack {
                Text("\(selected.count) selected · \(runCount) compatible runs").foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button {
                    store.comparePresets(selected, favorites: mode == .combinations ? favorites : nil, recommended: mode == .recommended)
                    compare()
                } label: {
                    Label("Compare presets", systemImage: "chart.bar.xaxis")
                }
                .disabled(runCount < 2 || exits == nil)
            }
            Text("Each preset uses its own indicator hours. All share the same trading dates and costs. Unsaved changes are excluded.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .buttonStyle(.automatic)
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 464)
        .onAppear { mode = run.comparingPresets ? run.mode : .presets }
        .onChange(of: store.strategy.exits, initial: true) { _, current in
            if store.strategyIndicators.wave != nil || exits != current { setFields(current) }
        }
    }

    @ViewBuilder private var hullExits: some View {
        HStack {
            Picker("Exits", selection: Binding(get: { isATR }, set: { useATR in
                resetDistances(useATR ? .adaptive : .standard)
            })) {
                Text(store.instrument.isFuture ? "Fixed points" : "Fixed $ per share").tag(false)
                Text("ATR multiples").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            Spacer()
            Button("Restore defaults") { resetDistances(isATR ? .adaptive : .standard) }
                .buttonStyle(.borderless)
        }
        if let length = $store.strategy.exits.atrLength.whilePresent() {
            StrategyLength(title: "ATR length", value: length)
        }
        HStack(spacing: 18) {
            distance("Stop loss", text: $stop, value: store.strategy.exits.stop)
            distance("Take profit", text: $target, value: store.strategy.exits.target)
        }
        if exits == nil {
            Text(isATR ? "Enter positive ATR multiples. Last valid values stay active."
                 : "Enter positive multiples of \(priceText(tick)). Last valid values stay active.")
                .foregroundStyle(.orange).font(.callout)
        } else {
            Text(isATR ? "Wilder ATR at signal close. Distances round to the nearest tick from the next open."
                 : "Distances from the entry fill, in \(priceText(tick)) steps. Changes apply immediately.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Toggle("Exit on opposite Hull turn", isOn: Binding(get: { store.strategy.exits.turnExit != nil }, set: {
            store.strategy.exits.turnExit = $0 ? TurnExit() : nil
        }))
        .toggleStyle(.checkbox)
        if let turn = $store.strategy.exits.turnExit.whilePresent() {
            HStack {
                Picker("Cooldown", selection: turn.cooldown) {
                    ForEach(TurnExit.Cooldown.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if turn.wrappedValue.cooldown == .minutes {
                    StrategyLength(title: "Wait", value: turn.minutes, range: 1...390)
                }
            }
            Text("Exit at the next open. Only a Hull exit starts the cooldown.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func distance(_ title: String, text: Binding<String>, value: Double) -> some View {
        let input = Binding(get: { text.wrappedValue }, set: { newValue in
            text.wrappedValue = newValue
            if let exits, exits != store.strategy.exits { store.strategy.exits = exits }
        })
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).fontWeight(.medium)
            HStack {
                TextField(title, text: input)
                    .monospacedDigit().textFieldStyle(.roundedBorder)
                    .accessibilityLabel(isATR ? "\(title) in ATR multiples" : "\(title) in \(store.instrument.isFuture ? "points" : "dollars per share")")
                Text(isATR ? "× ATR" : store.instrument.isFuture ? "pt" : "$").foregroundStyle(.secondary)
                Stepper(title, value: Binding(get: { value }, set: { input.wrappedValue = Self.points($0) }),
                        in: (isATR ? 0.01 : tick)...Double.greatestFiniteMagnitude, step: isATR ? 0.05 : tick)
                    .labelsHidden()
            }
        }
    }

    private func presetRow(_ key: String, _ config: StrategyConfiguration) -> some View {
        HStack {
            Toggle("Compare \(key)", isOn: Binding(get: { !run.excludedPresets.contains(key) }, set: { include in
                if include { run.excludedPresets.remove(key) } else { run.excludedPresets.insert(key) }
            })).labelsHidden().toggleStyle(.checkbox)
            Button {
                store.strategy = config
                setFields(config.exits)
                name = saved[key] == nil ? "" : key
                removing = nil
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(key).fontWeight(.medium)
                        if config == store.strategy { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                        if let turn = config.exits.turnExit {
                            Spacer()
                            Text(turn.summary).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    let hours = config.indicators.sessionChoice(for: store.instrument).hours(on: store.chartHours)
                    let description = config.indicators.wave.map { "\($0.schedule.short) · \($0.riskSummary)" }
                        ?? "\(config.exits.summary(for: store.instrument)) · HMA \(config.indicators.hull.length) · \(config.indicators.entrySummary)"
                    Text("\(hours.short) · \(description)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).minimumScaleFactor(0.85)
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Apply \(key) · \(config.indicators.summary) · \(config.indicators.wave?.riskSummary ?? config.exits.turnExit?.summary ?? "No Hull exit")")
            if saved[key] == nil {
                Text("Built-in").font(.caption).foregroundStyle(.secondary)
            } else if removing == key {
                Button("Cancel") { removing = nil }
                Button("Delete", role: .destructive) {
                    store.removeStrategy(key)
                    run.excludedPresets.remove(key)
                    if trimmed == key { name = "" }
                    removing = nil
                }
            } else {
                Button { removing = key } label: { Image(systemName: "trash").iconTarget() }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Delete \(key)").help("Delete preset \(key)")
            }
        }
        .controlSize(.small).frame(height: 38)
    }

    private static func points(_ value: Double) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")).grouping(.never).precision(.fractionLength(0...8)))
    }

    private func resetDistances(_ defaults: StrategyExits) {
        var next = defaults
        next.turnExit = store.strategy.exits.turnExit
        store.strategy.exits = next
        setFields(next)
    }

    private func setFields(_ exits: StrategyExits) {
        stop = String(exits.stop)
        target = String(exits.target)
    }

    private func save() {
        store.saveStrategy(trimmed)
        run.excludedPresets.remove(trimmed)
        name = ""
    }
}
