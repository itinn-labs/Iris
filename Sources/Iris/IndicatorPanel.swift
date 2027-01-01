import SwiftUI

struct IndicatorPanel: View {
    @Bindable var presets: ChartPresets
    let instrument: Instrument
    let interval: Interval
    var chartHours = TradingHours.extended
    var compact = false
    var overview = false
    var model: StudioModel?
    var body: some View {
        StudyLibraryView(presets: presets, shelf: presets.library.shelf, model: model, compact: compact,
                         instrument: instrument, interval: interval, chartHours: chartHours, overview: overview)
    }
}

struct IndicatorPresets: View {
    @Bindable var presets: ChartPresets
    @State private var name = ""
    @State private var removing: String?

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            HStack {
                Text("Presets").font(.headline)
                Spacer()
                Button("Clear indicators") { presets.current.clear() }
                .buttonStyle(.borderless).font(.callout).disabled(presets.current.studies.isEmpty && !NativeIndicator.allCases.contains(where: presets.current.contains))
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
}

struct NativeIndicatorSettings: View {
    let item: NativeIndicator
    @Bindable var presets: ChartPresets
    let instrument: Instrument
    let interval: Interval
    let chartHours: TradingHours
    let compact: Bool
    @Environment(\.colorScheme) private var scheme

    private var weekly: Bool { interval.weeklyLevels }
    private var period: String { interval == .month ? "Yearly" : interval == .week ? "Monthly" : "Weekly" }
    private var volumeHeight: Int { presets.current.volumeSettings.heightPercent(compact: compact) }
    private var volumeOpacity: Int { presets.current.volumeSettings.opacityPercent(dark: scheme == .dark) }
    private var boundary: String { instrument.isForex ? "\(instrument.sessionEndHour):00 New York" : instrument.isFuture ? "17:00 Chicago" : "Midnight \(instrument.market?.city ?? "New York")" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch item {
            case .sessions:
                Text(weekly ? "\(period) dividers on \(interval.rawValue) candles" : "Day boundary · \(boundary)")
                if !weekly {
                    if instrument.isForex || instrument.market != nil {
                        Label(instrument.sessionHours, systemImage: "clock")
                    } else {
                        HStack(spacing: 0) {
                            session(.pre, "04:00", .orange)
                            session(.regular, "09:30", .green)
                            session(.post, "16:00", .blue)
                            session(.overnight, "20:00", .gray)
                        }
                        .help("Standard US session start times in New York. Holiday schedules may differ.")
                    }
                }
            case .highLow:
                Text(interval == .month ? "Yearly levels · January start" :
                     interval == .week ? "Monthly levels · By week start" : weekly ? "Weekly levels · Monday start" : "Daily levels · \(boundary)")
                hours($presets.current.hours.highLow)
            case .volume:
                volumeEditor
            case .ribbon:
                hours($presets.current.hours.ribbon)
                RibbonEditor(indicators: $presets.current)
            case .hull:
                hours($presets.current.hours.hull)
                HullEditor(settings: $presets.current.hullSettings)
            case .vwap:
                hours($presets.current.hours.vwap)
                HStack {
                    Text(weekly ? "\(period) · HLC3" : "Session VWAP · HLC3")
                    Spacer()
                    LineColor(color: $presets.current.vwapColor, name: "VWAP")
                }
            case .rsi:
                hours($presets.current.hours.rsi)
                RSIEditor(settings: $presets.current.settings)
            case .wave:
                hours($presets.current.wave.session)
                WaveTrendEditor(settings: $presets.current.wave, interval: interval)
            }
        }
        .controlSize(.small).padding(10).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func hours(_ selection: Binding<SessionChoice>) -> some View {
        if interval.isIntraday && !instrument.isForex {
            Picker("Session", selection: selection) { SessionOptions(chartHours: chartHours) }
        }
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
            number("Overbought level", $settings.upper, 51...99)
            number("Oversold level", $settings.lower, 1...49)
            Toggle("Background between levels", isOn: $settings.background)
            Toggle("Overbought gradient", isOn: $settings.overbought)
            Toggle("Oversold gradient", isOn: $settings.oversold)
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
