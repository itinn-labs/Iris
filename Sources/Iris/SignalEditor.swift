import SwiftUI

extension SignalAlert {
    @MainActor static func snapshot(_ store: MarketStore) -> Self {
        var studies = store.presets.current
        studies.studies.removeAll()
        var emas = studies.averages.filter { $0.kind == .ema && $0.enabled }
        emas += studies.averages.filter { $0.kind == .ema && !$0.enabled }
        for average in MovingAverage.defaults where average.kind == .ema && emas.count < 2 {
            if !emas.contains(where: { $0.length == average.length }) { emas.append(average) }
        }
        studies.averages = emas
        let config = store.strategy
        let name = store.strategyChoices.first { $0.config.sameInputs(as: config) }?.name ?? config.indicators.name
        return Self(interval: store.interval, hours: studies.hours.rsi.hours(on: store.chartHours),
                    indicators: studies, strategy: config, preset: name)
    }

    mutating func select(_ event: Kind, item: Instrument, chartHours: TradingHours) {
        kind = event
        if event != .custom { reference = nil }
        direction = .either
        minimum = 0
        let choice: SessionChoice
        switch event {
        case .custom: choice = reference?.instance.session ?? .chart
        case .rsiHigh, .rsiLow: choice = indicators.hours.rsi
        case .priceEMA, .emaPair: choice = indicators.hours.ribbon
        case .vwap: choice = indicators.hours.vwap
        case .hull: choice = indicators.hours.hull
        case .waveCross, .waveSetup: choice = indicators.wave.session
        case .entry, .exit, .invalidation: choice = strategy.indicators.sessionChoice(for: item)
        }
        hours = choice.hours(on: chartHours)
    }

    var explanation: String {
        switch kind {
        case .invalidation: "At candle close, flags a reversal against an open simulated position. No orders."
        case .entry, .exit: "Checks the saved strategy at candle close. Simulation only. No orders."
        case .waveSetup: "Checks required filters at candle close. Strength counts optional confirmations."
        default: "Checks new candle closes while Iris runs. Changes to charts won’t change this alert."
        }
    }
}

struct SignalEditor: View {
    let model: StudioModel
    let item: Instrument
    let snapshot: SignalAlert
    let chartHours: TradingHours
    @Binding var signal: SignalAlert
    @Binding var repeating: Bool

    var body: some View {
        GridRow {
            Text("Event")
            Picker("Event", selection: Binding(get: { signal.kind }, set: {
                signal.select($0, item: item, chartHours: chartHours)
            })) {
                ForEach(SignalAlert.Kind.allCases.filter { $0.strategy == signal.kind.strategy }, id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }.labelsHidden()
        }
        if signal.kind == .custom {
            GridRow {
                Text("Output")
                StudyOutputMenu(model: model, label: signal.reference?.title ?? "Choose output", signals: true) { ref in
                    signal.reference = ref
                    signal.select(.custom, item: item, chartHours: chartHours)
                }
            }
        } else if signal.kind.strategy {
            GridRow {
                Text("Preset")
                Menu(signal.preset) {
                    Button("Chart · \(snapshot.preset)") { apply(snapshot.preset, snapshot.strategy) }
                    Divider()
                    ForEach(model.store.strategyChoices, id: \.name) { choice in
                        Button(choice.name) { apply(choice.name, choice.config) }
                    }
                }
            }
        } else if signal.kind == .waveSetup {
            GridRow {
                Text("Strength")
                Stepper(value: $signal.minimum, in: 0...signal.availableChecks) {
                    Text(signal.availableChecks == 0 ? "No optional checks" : "At least \(signal.minimum) of \(signal.availableChecks)")
                }.disabled(signal.availableChecks == 0)
            }
        } else if signal.kind == .priceEMA || signal.kind == .emaPair {
            GridRow {
                Text("Length")
                HStack {
                    ForEach(0..<min(signal.averages.count, signal.kind == .emaPair ? 2 : 1), id: \.self) { i in
                        HStack(spacing: 4) {
                            TextField("EMA \(i + 1)", value: $signal.indicators.averages[i].length, format: .number.grouping(.never))
                                .textFieldStyle(.roundedBorder).frame(width: 65)
                            Menu {
                                ForEach(snapshot.averages.indices, id: \.self) { index in
                                    let ema = snapshot.averages[index]
                                    Button("\(ema.title) · \(ema.source.rawValue)") { signal.indicators.averages[i] = ema }
                                }
                            } label: { Image(systemName: "chevron.down") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .help("Choose an EMA from the chart").accessibilityLabel("Choose EMA \(i + 1)")
                        }
                    }
                }
            }
        }
        GridRow {
            Text("Candles")
            HStack {
                Picker("Timeframe", selection: $signal.interval) {
                    ForEach(model.settings.timeframes, id: \.self) { Text($0.rawValue).tag($0) }
                    if !model.settings.timeframes.contains(signal.interval) { Text(signal.interval.rawValue).tag(signal.interval) }
                }.frame(width: 91).onChange(of: signal.interval) {
                    signal.minimum = min(signal.minimum, signal.availableChecks)
                }
                Picker("Indicator session", selection: $signal.hours) {
                    ForEach(TradingHours.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }.labelsHidden()
        }
        if signal.kind != .custom {
            GridRow {
                Text("Direction")
                Picker("Direction", selection: $signal.direction) {
                    ForEach(SignalAlert.Direction.allCases, id: \.self) { Text(signal.directionLabel($0)).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
            }
        }
        GridRow {
            Text("Frequency")
            Picker("Frequency", selection: $repeating) {
                Text("Once").tag(false)
                Text("Every event").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
        }
    }

    private func apply(_ name: String, _ strategy: StrategyConfiguration) {
        signal.preset = name
        signal.strategy = strategy
        signal.hours = strategy.indicators.sessionChoice(for: item).hours(on: chartHours)
        signal.interval = strategy.indicators.wave?.interval ?? snapshot.interval
    }
}
