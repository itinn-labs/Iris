import SwiftUI

struct RibbonEditor: View {
    @Binding var indicators: Indicators

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("MA Ribbon").font(.headline)
                Toggle("MA Ribbon", isOn: $indicators.ribbon)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                Spacer()
                Button("Restore defaults") {
                    indicators.averages = MovingAverage.defaults
                    indicators.ribbon = true
                }
                .buttonStyle(.borderless)
            }
            if indicators.averages.isEmpty {
                Text("Add a moving average to start a ribbon.").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Text("Line").frame(width: 46)
                    Text("Type").frame(width: 77)
                    Text("Source").frame(width: 84)
                    Text("Length").frame(width: 70)
                }.font(.caption).foregroundStyle(.secondary)
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach($indicators.averages) { $line in
                                row($line).id(line.id)
                            }
                        }
                    }
                    .frame(height: CGFloat(min(indicators.averages.count, 7)) * 40 - 8)
                    .onChange(of: indicators.averages.count) { before, after in
                        if after > before, let id = indicators.averages.last?.id {
                            reader.scrollTo(id, anchor: .bottom)
                        }
                    }
                }
            }
            Divider()
            HStack {
                Button { add(.ema) } label: { Label("Add EMA", systemImage: "plus") }
                Button { add(.sma) } label: { Label("Add SMA", systemImage: "plus") }
            }
            .buttonStyle(.bordered)
        }
    }

    private func row(_ binding: Binding<MovingAverage>) -> some View {
        let line = binding.wrappedValue
        return HStack(spacing: 8) {
            Toggle("Show \(line.title)", isOn: binding.enabled).labelsHidden().toggleStyle(.checkbox)
            LineColor(color: binding.color, name: line.title)
            Picker("Type for \(line.title)", selection: binding.kind) {
                ForEach(MovingAverage.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 77)
            Picker("Source for \(line.title)", selection: binding.source) {
                ForEach(PriceSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 84)
            TextField("Length", value: Binding(get: { binding.wrappedValue.length },
                                               set: { if $0 > 0 { binding.wrappedValue.length = $0 } }),
                      format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 70)
                .accessibilityLabel("Length for \(line.title)")
            Button {
                indicators.averages.removeAll { $0.id == line.id }
                if indicators.averages.isEmpty { indicators.ribbon = false }
            } label: {
                Image(systemName: "trash").iconTarget(23, 23)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel("Remove \(line.title)").help("Remove \(line.title)")
        }
        .frame(height: 32)
    }

    private func add(_ kind: MovingAverage.Kind) {
        let id = (indicators.averages.map(\.id).max() ?? 0) + 1
        let color = LineColor.palette.first { rgb in
            rgb != indicators.vwapColor && !indicators.averages.contains { $0.color == rgb }
        }
        indicators.averages.append(MovingAverage(id: id, kind: kind, length: 20, color: color ?? 0xe64980))
        indicators.ribbon = true
    }
}

struct LineColor: View {
    @Binding var color: Int
    let name: String
    @State private var choosing = false
    @State private var hex = ""

    static let palette = [
        0x000000, 0x673ab7, 0x2962ff, 0x4caf50, 0xe64980, 0x00acc1,
        0xff9800, 0xf23645, 0xffca28, 0x009688, 0x8e99ad, 0xffffff
    ]

    var body: some View {
        Button {
            hex = String(format: "%06X", color)
            choosing = true
        } label: {
            swatch(color)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) color")
        .help("Choose \(name) color")
        .popover(isPresented: $choosing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(name) color").font(.headline)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(24)), count: 6)) {
                    ForEach(Self.palette, id: \.self) { rgb in
                        Button {
                            color = rgb
                            choosing = false
                        } label: {
                            swatch(rgb).overlay {
                                if rgb == color {
                                    Circle().fill(.white).stroke(.black.opacity(0.6)).frame(width: 7, height: 7)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(format: "#%06X", rgb))
                    }
                }
                HStack {
                    let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                    let rgb = digits.count == 6 && digits.allSatisfy(\.isHexDigit) ? Int(digits, radix: 16) : nil
                    Text("#").foregroundStyle(.secondary)
                    TextField("Hex color", text: $hex).textFieldStyle(.roundedBorder).monospaced()
                    Button("Apply") {
                        if let rgb { color = rgb; choosing = false }
                    }
                    .disabled(rgb == nil)
                    .keyboardShortcut(.defaultAction)
                }
            }.padding(14).frame(width: 214)
        }
    }

    private func swatch(_ rgb: Int) -> some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(Color(nsColor: Ink.color(rgb)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.primary.opacity(0.2)))
            .iconTarget(23, 23)
    }
}
