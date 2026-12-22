import SwiftUI

struct WaveStrategyEditor: View {
    @Binding var strategy: WaveStrategy
    let tick: Double
    let intervals: [Interval]
    let back: () -> Void
    @State private var section = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: back) { Label("Strategies", systemImage: "chevron.left") }
                    .buttonStyle(.borderless)
                Spacer()
                Text("WaveTrend").font(.headline)
            }
            Picker("Rules", selection: $section) {
                Text("Signals").tag(0)
                Text("Filters").tag(1)
                Text("Exits").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden()
            switch section {
            case 0: signals
            case 1: filters
            default: exits
            }
            Divider()
            Text("Changes apply to this chart. Save a copy in Presets & compare to reuse these rules.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .toggleStyle(.checkbox)
        .buttonStyle(.automatic)
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 406)
    }

    @ViewBuilder private var signals: some View {
        Picker("Preset interval for comparisons", selection: $strategy.interval) {
            ForEach(intervals.filter { ($0.minutes < 390 && strategy.supports($0)) || $0 == strategy.interval }, id: \.self) {
                Text($0.rawValue).tag($0)
            }
        }
        Picker("Trading hours", selection: $strategy.schedule) {
            ForEach(WaveStrategy.Schedule.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        Text(strategy.schedule == .all ? "Entries can fill at the next open at any hour, including overnight."
             : "Entries can fill at the next open between 09:30 and 16:00 New York time.")
            .font(.callout).foregroundStyle(.secondary)
        StrategyLength(title: "Channel EMA", value: $strategy.settings.channel, range: 2...500)
        StrategyLength(title: "Wave EMA", value: $strategy.settings.average, range: 1...500)
        StrategyLength(title: "Signal SMA", value: $strategy.settings.signal, range: 2...500)
        StrategyLength(title: "Entry level ±", value: $strategy.settings.threshold, range: 0...500)
        Divider()
        HStack {
            Text("WT1")
            LineColor(color: $strategy.settings.fastColor, name: "Strategy WT1")
            Text("WT2")
            LineColor(color: $strategy.settings.slowColor, name: "Strategy WT2")
            Spacer()
            Toggle("All crosses", isOn: $strategy.settings.showCrosses)
        }
        Toggle("Mark setups on price candles", isOn: $strategy.settings.priceMarkers)
        Text("Setup diamonds show qualifying signals. Trade labels show actual simulated fills.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var filters: some View {
        Toggle("Close above 1h EMA for longs, below for shorts", isOn: $strategy.settings.hourly)
        if strategy.settings.hourly {
            StrategyLength(title: "1h EMA length", value: $strategy.confirmation.hourLength, range: 1...500)
        }
        Toggle("Follow the 4h EMA slope", isOn: $strategy.settings.fourHours)
        if strategy.settings.fourHours {
            StrategyLength(title: "4h EMA length", value: $strategy.confirmation.fourLength, range: 1...500)
        }
        Toggle("Follow the previous week’s direction", isOn: $strategy.settings.weekly)
        Divider()
        Toggle("Require a recent RSI extreme", isOn: $strategy.settings.recentRSI)
        if strategy.settings.recentRSI {
            StrategyLength(title: "Lookback including signal bar", value: $strategy.confirmation.lookback, range: 1...500)
        }
        if strategy.settings.recentRSI || strategy.rsiExit {
            StrategyLength(title: "RSI length", value: $strategy.confirmation.rsiLength, range: 2...500)
            StrategyLength(title: "Oversold", value: $strategy.confirmation.lower, range: 1...49)
            StrategyLength(title: "Overbought", value: $strategy.confirmation.upper, range: 51...99)
            Text("RSI exits use these same levels.").font(.caption).foregroundStyle(.secondary)
        }
        Divider()
        Toggle("Flatten and pause for CPI, jobs and Fed decisions", isOn: $strategy.settings.avoidEvents)
        if strategy.settings.avoidEvents {
            Text("08:00–09:30 for CPI and jobs, 13:30–15:30 for Fed decisions (ET). The calendar covers 2025–27. Outside those years this filter blocks new entries.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var exits: some View {
        StrategyLength(title: "Long stop in ticks", value: $strategy.longTicks, range: 1...100000)
        StrategyLength(title: "Short stop in ticks", value: $strategy.shortTicks, range: 1...100000)
        Text("One tick is \(priceText(tick)). Stop distances are \(priceText(Double(strategy.longTicks) * tick)) long and \(priceText(Double(strategy.shortTicks) * tick)) short.")
            .font(.callout).foregroundStyle(.secondary)
        Toggle("Take profit on the full position", isOn: $strategy.useTarget)
        if strategy.useTarget {
            HStack {
                Text("Target × initial risk")
                Spacer()
                TextField("Reward multiple", value: Binding(get: { strategy.reward }, set: {
                    if (0.01...100).contains($0) { strategy.reward = $0 }
                }), format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 60)
                Stepper("Reward multiple", value: $strategy.reward, in: 0.01...100, step: 0.05).labelsHidden()
            }
        }
        Divider()
        StrategyLength(title: "Opposite cross exit level ±", value: $strategy.exitLevel, range: 0...500)
        Toggle("Also exit on an opposite cross with extreme RSI", isOn: $strategy.rsiExit)
        Text("Close a long when WT1 crosses below WT2 above +\(strategy.exitLevel). Reverse the rule for shorts. RSI exits require WT2 above zero for longs or below zero for shorts.")
            .font(.callout).foregroundStyle(.secondary)
    }
}
