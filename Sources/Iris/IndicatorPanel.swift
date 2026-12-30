import SwiftUI

struct IndicatorPanel: View {
    @Bindable var presets: ChartPresets
    let instrument: Instrument
    let interval: Interval
    var chartHours = TradingHours.extended
    var compact = false
    var overview = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    private enum Editor { case volume, rsi, ribbon, hull, wave }
    @State private var editor: Editor?
    @State private var name = ""
    @State private var removing: String?

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var weekly: Bool { interval.weeklyLevels }
    private var period: String { interval == .month ? "Yearly" : interval == .week ? "Monthly" : "Weekly" }
    private var volumeHeight: Int { presets.current.volumeSettings.heightPercent(compact: compact) }
    private var volumeOpacity: Int { presets.current.volumeSettings.opacityPercent(dark: scheme == .dark) }
    private var boundary: String { instrument.isForex ? "\(instrument.sessionEndHour):00 New York" : instrument.isFuture ? "17:00 Chicago" : "Midnight \(instrument.market?.city ?? "New York")" }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                if editor != nil {
                    Button { editor = nil } label: { Label("Indicators", systemImage: "chevron.left") }
                        .buttonStyle(.borderless)
                } else {
                    Text(overview ? "Indicators · All charts" : "Indicators").font(.headline)
                }
                Spacer()
                Button("Done") { dismiss() }.controlSize(.small)
            }
            Divider()
            switch editor {
            case .volume: volumeEditor
            case .rsi: RSIEditor(settings: $presets.current.settings)
            case .ribbon: RibbonEditor(indicators: $presets.current)
            case .hull: HullEditor(settings: $presets.current.hullSettings)
            case .wave: WaveTrendEditor(settings: $presets.current.wave, interval: interval)
            case nil: options
            }
        }
        .lineLimit(nil)
        .padding(16)
        .fittingPanel(width: editor == nil || editor == .ribbon || editor == .wave ? 394 : 350)
    }

    private var options: some View {
        Group {
            if !overview { sessionsAndLevels }
            if instrument.isForex {
                Text("Forex midpoint candles have no traded volume or VWAP.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                editorRow("Volume", value: $presets.current.volume, target: .volume,
                          note: "Height \(volumeHeight)% · Opacity \(volumeOpacity)%")
            }
            let active = presets.current.averages.filter(\.enabled)
            let summary = active.prefix(4).map(\.title).joined(separator: " · ")
            editorRow("MA Ribbon", value: $presets.current.ribbon, hours: $presets.current.hours.ribbon, target: .ribbon,
                      note: active.isEmpty ? "Add an EMA or SMA" : summary + (active.count > 4 ? "  +\(active.count - 4)" : ""))
            let hull = presets.current.hullSettings
            editorRow("Hull", value: $presets.current.hull, hours: $presets.current.hours.hull, target: .hull,
                      note: "HMA \(hull.length) · \(hull.source.rawValue) · Colored by slope")
            if !instrument.isForex {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("VWAP").fontWeight(.medium)
                        let regular = presets.current.hours.vwap.hours(on: chartHours) == .regular
                        let start = instrument.market.map { "\($0.hours.prefix(5)) \($0.city)" } ?? "09:30 New York"
                        Text(weekly ? "\(period) · HLC3" : overview ? "Per session · HLC3" : "\(regular ? start : boundary) · HLC3")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    LineColor(color: $presets.current.vwapColor, name: "VWAP")
                    hoursMenu("VWAP", $presets.current.hours.vwap)
                    Toggle("VWAP", isOn: $presets.current.vwap).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            if overview {
                Button("Clear indicators") { presets.current.clear() }
                    .buttonStyle(.borderless).disabled(presets.current.count == 0)
            } else { oscillatorsAndPresets }
        }
    }

    private var sessionsAndLevels: some View {
        Group {
            switchRow(instrument.isForex ? "Forex trading day" : instrument.market == nil ? "Day & US sessions" : "Day & market sessions", value: $presets.current.sessions,
                      note: weekly ? "\(period) dividers on \(interval.rawValue) candles" : "Purple divider · \(boundary)")
            if presets.current.sessions && !weekly {
                if instrument.isForex {
                    Label(instrument.sessionHours, systemImage: "clock")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let market = instrument.market {
                    Label("\(market.name) · \(instrument.sessionHours)", systemImage: "clock")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 0) {
                        session(.pre, "04:00", .orange)
                        session(.regular, "09:30", .green)
                        session(.post, "16:00", .blue)
                        session(.overnight, "20:00", .gray)
                    }
                    .help("Standard US session start times in New York. Holiday schedules may differ.")
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Session starts in New York time")
                }
            }
            switchRow("High & low", value: $presets.current.highLow, hours: $presets.current.hours.highLow,
                      note: interval == .month ? "Yearly levels · January start" :
                          interval == .week ? "Monthly levels · By week start" : weekly ? "Weekly levels · Monday start" : "Daily levels · \(boundary)")
        }
    }

    private var oscillatorsAndPresets: some View {
        Group {
            let rsi = presets.current.settings
            editorRow("RSI", value: $presets.current.rsi, hours: $presets.current.hours.rsi, target: .rsi,
                      note: "\(rsi.length) · \(rsi.source.rawValue)" + (rsi.showEMA ? " · EMA \(rsi.emaLength)" : ""))
            let wave = presets.current.wave
            editorRow("WaveTrend", value: $presets.current.waveTrend, hours: $presets.current.wave.session,
                      target: .wave, note: "\(wave.channel) · \(wave.average) · \(wave.signal)   /   ±\(wave.threshold) · HLC3")
            Divider()
            HStack {
                Text("Presets").font(.headline)
                Spacer()
                Button("Clear indicators") { presets.current.clear() }
                .buttonStyle(.borderless).font(.callout).disabled(presets.current.count == 0)
            }
            if !presets.saved.isEmpty {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(presets.saved.keys.sorted(), id: \.self) { key in
                            HStack {
                                Button {
                                    presets.apply(key)
                                    name = key
                                    removing = nil
                                } label: {
                                    HStack {
                                        Image(systemName: presets.current == presets.saved[key] ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(Color.accentColor)
                                        Text(key).lineLimit(1)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if removing == key {
                                    Button("Cancel") { removing = nil }
                                    Button("Delete", role: .destructive) {
                                        presets.remove(key)
                                        if name == key { name = "" }
                                        removing = nil
                                    }
                                } else {
                                    Button { removing = key } label: { Image(systemName: "trash").iconTarget() }
                                        .buttonStyle(.plain).foregroundStyle(.secondary)
                                        .accessibilityLabel("Delete \(key)").help("Delete preset \(key)")
                                }
                            }.frame(height: 25)
                        }
                    }
                }
                .frame(height: CGFloat(min(4, presets.saved.count)) * 29)
                .controlSize(.small)
            }
            HStack {
                TextField("Preset name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if presets.saved[trimmed] == nil { save() } }
                Button(presets.saved[trimmed] == nil ? "Save" : "Update") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmed.isEmpty || presets.saved[trimmed] == presets.current)
            }
        }
    }

    private func save() {
        presets.save(trimmed)
        name = trimmed
        removing = nil
    }

    private func session(_ kind: TradingPeriods.Session, _ time: String, _ color: Color) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(kind.shortName).fontWeight(.medium)
            }
            Text("\(time) ET").monospacedDigit().foregroundStyle(.secondary)
        }.font(.caption).frame(maxWidth: .infinity)
    }

    @ViewBuilder private func hoursMenu(_ title: String, _ choice: Binding<SessionChoice>) -> some View {
        if interval.isIntraday && !instrument.isForex {
            let name = choice.wrappedValue == .chart ? "Chart" : choice.wrappedValue.hours(on: chartHours).short
            Menu {
                Picker("Session", selection: choice) {
                    SessionOptions(chartHours: chartHours)
                }.pickerStyle(.inline)
            } label: {
                HStack(spacing: 4) {
                    Text(name)
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(choice.wrappedValue == .chart ? Color.secondary : Color.accentColor)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("\(title) session").accessibilityValue(choice.wrappedValue.rawValue)
            .help("\(title) session · \(choice.wrappedValue.rawValue) · \(choice.wrappedValue.hours(on: chartHours).short)")
        }
    }

    private func switchRow(_ title: String, value: Binding<Bool>, hours: Binding<SessionChoice>? = nil, note: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let hours { hoursMenu(title, hours) }
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    private var volumeEditor: some View {
        Group {
            HStack {
                Text("Volume bars").font(.headline)
                Spacer()
                Button("Restore defaults") { presets.current.volumeSettings = VolumeSettings() }
                    .buttonStyle(.borderless)
            }
            volumeSlider("Height", $presets.current.volumeSettings.height, volumeHeight, in: 1...100)
            volumeSlider("Opacity", $presets.current.volumeSettings.opacity, volumeOpacity, in: 0...100)
            Text("Height sets the share of the price chart used by the tallest visible bar.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func volumeSlider(_ title: String, _ value: Binding<Int?>, _ percent: Int, in range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).frame(width: 56, alignment: .leading)
            Slider(value: Binding(get: { Double(value.wrappedValue ?? percent) }, set: {
                let rounded = Int($0.rounded())
                if value.wrappedValue != rounded { value.wrappedValue = rounded }
            }), in: range)
            .accessibilityLabel("Volume \(title.lowercased())")
            .accessibilityValue("\(percent)%")
            Text("\(percent)%").monospacedDigit().frame(width: 44, alignment: .trailing)
        }
    }

    private func editorRow(_ title: String, value: Binding<Bool>, hours: Binding<SessionChoice>? = nil, target: Editor, note: String) -> some View {
        HStack {
            Button { editor = target } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(title).fontWeight(.medium)
                        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
                    }
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title) settings")
            .help("Edit \(title) · \(note)")
            if let hours { hoursMenu(title, hours) }
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

struct SessionOptions: View {
    let chartHours: TradingHours
    var body: some View {
        Text("Follow chart · \(chartHours.short)").tag(SessionChoice.chart)
        Text("Regular hours").tag(SessionChoice.regular)
        Text("Extended hours").tag(SessionChoice.extended)
    }
}

struct HullEditor: View {
    @Binding var settings: HullSettings

    var body: some View {
        Group {
            HStack {
                Text("Hull moving average").font(.headline)
                Spacer()
                Button("Restore defaults") { settings = HullSettings() }.buttonStyle(.borderless)
            }
            HStack {
                Text("Length")
                Spacer()
                TextField("Length", value: Binding(get: { settings.length },
                                                   set: { if $0 >= 2 { settings.length = $0 } }),
                          format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 72)
                Stepper("Hull length", value: $settings.length, in: 2...Int.max).labelsHidden()
            }
            Picker("Source", selection: $settings.source) {
                ForEach(PriceSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            LabeledContent("Rising") { LineColor(color: $settings.rising, name: "Rising Hull") }
            LabeledContent("Falling or flat") { LineColor(color: $settings.falling, name: "Falling Hull") }
        }
    }
}

private struct RSIEditor: View {
    @Binding var settings: RSISettings

    var body: some View {
        Group {
            HStack {
                Text("RSI settings").font(.headline)
                Spacer()
                Button("Restore defaults") { settings = RSISettings() }.buttonStyle(.borderless)
            }
            number("RSI length", $settings.length, 2...200)
            Picker("Source", selection: $settings.source) {
                ForEach(PriceSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("EMA of RSI", isOn: $settings.showEMA)
            if settings.showEMA { number("EMA length", $settings.emaLength, 1...200) }
            Divider()
            Toggle("Dashed bands", isOn: $settings.showBands)
            number("Upper level", $settings.upper, 51...99)
            number("Lower level", $settings.lower, 1...49)
            Toggle("Background between levels", isOn: $settings.background)
            Toggle("Overbought gradient", isOn: $settings.overbought)
            Toggle("Oversold gradient", isOn: $settings.oversold)
        }
    }

    private func number(_ label: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text("\(value.wrappedValue)").monospacedDigit()
            Stepper(label, value: value, in: range).labelsHidden()
        }
    }
}

struct WaveTrendEditor: View {
    @Binding var settings: WaveTrend
    let interval: Interval

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("WaveTrend").font(.headline)
                Spacer()
                Button("Restore defaults") {
                    let session = settings.session
                    settings = .indicatorDefaults
                    settings.session = session
                }
                .buttonStyle(.borderless)
            }
            number("Channel length", $settings.channel, 2...100)
            number("Average length", $settings.average, 2...200)
            number("Signal length", $settings.signal, 2...50)
            number("Setup threshold  ±", $settings.threshold, 10...100)
            Divider()
            HStack {
                Text("WT1")
                LineColor(color: $settings.fastColor, name: "WaveTrend WT1")
                Spacer()
                Text("WT2 · dashed")
                LineColor(color: $settings.slowColor, name: "WaveTrend WT2")
            }
            Toggle("Show dots for other crosses", isOn: $settings.showCrosses)
            Toggle("Mark confirmed setups on price chart", isOn: $settings.priceMarkers)
            Divider()
            HStack {
                Text("Setup checks").font(.headline)
                Spacer()
                if WaveTrend.Filter.allCases.contains(where: { !$0.supports(interval) }) {
                    Text("Unavailable checks are off on \(interval.rawValue)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            check(.hourly, "Close vs 1h EMA 48", "Close above the last completed hourly EMA for longs or below it for shorts.")
            check(.fourHours, "4h EMA 21 slope", "The last completed 4h EMA is rising for longs or falling for shorts.")
            check(.weekly, "Previous week", "The previous trading week closed above its open for longs or below it for shorts.")
            check(.recentRSI, "RSI 14 · 30/70 in 3 bars", "RSI reached 30 or lower for longs or 70 or higher for shorts in the last three candles.")
            check(.avoidEvents, "Avoid CPI, jobs and Fed", "CPI and jobs from 08:00 to 09:30 ET. Fed decisions from 13:30 to 15:30 ET.")
            if settings.mode(.avoidEvents, on: interval) != .off {
                Text("2025–27 · CPI and jobs 08:00–09:30 ET · Fed 13:30–15:30 ET")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Confirm adds to the score. Require hides setups that fail. Hover a diamond to see which checks passed.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .toggleStyle(.checkbox)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func check(_ filter: WaveTrend.Filter, _ title: String, _ detail: String) -> some View {
        let supported = filter.supports(interval)
        let selection = Binding(get: { settings.mode(filter, on: interval) },
                                set: { settings.setMode($0, for: filter) })
        return HStack {
            Text(title).foregroundStyle(supported ? .primary : .secondary)
            Spacer()
            Picker(title, selection: selection) {
                ForEach(WaveTrend.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 192)
            .disabled(!supported)
        }
        .help(supported ? detail : "Unavailable on \(interval.rawValue). Iris restores your choice on compatible intervals.")
    }

    private func number(_ label: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label, value: Binding(get: { value.wrappedValue },
                                            set: { if range.contains($0) { value.wrappedValue = $0 } }),
                      format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 60)
            Stepper(label, value: value, in: range).labelsHidden()
        }
    }
}
