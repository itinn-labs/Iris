import SwiftUI

struct TimeframeStrip: View {
    let settings: AppSettings
    let store: MarketStore
    let compact: Bool
    let accent: Color

    var body: some View {
        HStack(spacing: 2) {
            if !settings.favoriteIntervals.isEmpty {
                ViewThatFits(in: .horizontal) {
                    if !compact { shortcuts(width: 38) }
                    shortcuts(width: compact ? 23 : 29)
                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: false) {
                            shortcuts(width: compact ? 23 : 31)
                        }
                        .onChange(of: store.interval, initial: true) { reader.scrollTo(store.interval) }
                    }
                    .frame(minWidth: 62, maxWidth: compact ? 184 : 370)
                }
                .frame(height: 28)
            }
            TimeframeButton(settings: settings, store: store, showCurrent: !settings.favoriteIntervals.contains(store.interval))
        }
    }

    private func shortcuts(width: CGFloat) -> some View {
        HStack(spacing: 1) {
            ForEach(settings.favoriteIntervals, id: \.self) { frame in
                let selected = store.interval == frame
                Button { store.select(store.instrument, frame) } label: {
                    Text(frame.rawValue)
                        .font(.system(size: compact ? 11 : 13, weight: selected ? .bold : .medium))
                        .foregroundStyle(selected ? accent : Color.primary.opacity(0.78))
                        .padding(.horizontal, compact ? 3 : 4)
                        .frame(minWidth: width, minHeight: 27)
                        .background(selected ? accent.opacity(0.13) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .id(frame)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help("Show \(frame.rawValue) candles")
            }
        }.fixedSize()
    }
}

struct TimeframeButton: View {
    let settings: AppSettings
    let store: MarketStore
    let showCurrent: Bool
    var focus: () -> Void = {}
    @State private var choosing = false

    var body: some View {
        Button {
            focus()
            choosing.toggle()
        } label: {
            HStack(spacing: 4) {
                if showCurrent { Text(store.interval.rawValue).fontWeight(.semibold) }
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 5).frame(minWidth: 21, minHeight: 24).contentShape(Rectangle())
        }
        .fixedSize().buttonStyle(.plain)
        .accessibilityLabel("More timeframes")
        .accessibilityValue(store.interval.rawValue)
        .help("More timeframes and favorites")
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            TimeframePicker(settings: settings, store: store)
        }
    }
}

struct TimeframePicker: View {
    let settings: AppSettings
    let store: MarketStore
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var unit = "m"

    private var custom: Interval? {
        Interval(rawValue: amount.trimmingCharacters(in: .whitespaces) + unit)
    }

    private func select(_ frame: Interval) {
        store.select(store.instrument, frame)
        dismiss()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Timeframes").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.controlSize(.small)
            }
            Text("Star a timeframe to pin it to the toolbar.").font(.callout).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 7) {
                    ForEach(settings.timeframes, id: \.self) { frame in
                        item(frame)
                    }
                }
            }
            .frame(height: 266)
            Divider()
            Text("Custom timeframe").font(.subheadline.bold())
            HStack(spacing: 8) {
                TextField("Length", text: $amount).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Custom timeframe length")
                    .onSubmit { if let custom { add(custom) } }
                Picker("Unit", selection: $unit) {
                    Text("Minutes").tag("m")
                    Text("Hours").tag("h")
                }.labelsHidden().frame(width: 100)
                Button(custom.map { settings.timeframes.contains($0) } == true ? "Select" : "Add & use") {
                    if let custom { add(custom) }
                }.disabled(custom == nil).buttonStyle(.borderedProminent).frame(minWidth: 82)
            }
            Text(unit == "m" ? "Enter 1–1,439 whole minutes." : "Enter 1–23 whole hours.")
                .font(.caption).foregroundStyle(custom == nil && !amount.isEmpty ? Color.orange : .secondary)
        }
        .buttonStyle(.automatic)
        .lineLimit(1)
        .padding(16).frame(width: 360)
    }

    private func add(_ frame: Interval) {
        settings.addInterval(frame)
        select(frame)
    }

    private func item(_ frame: Interval) -> some View {
        let pinned = settings.favoriteIntervals.contains(frame)
        let selected = store.interval == frame
        return HStack(spacing: 0) {
            Button { select(frame) } label: {
                Text(frame.rawValue).fontWeight(selected ? .bold : .medium)
                    .foregroundStyle(selected ? Color.accentColor : .primary)
                    .padding(.leading, 7).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Select \(frame.rawValue)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if settings.customIntervals.contains(frame) {
                Button { settings.removeInterval(frame) } label: {
                    Image(systemName: "xmark").font(.caption2).foregroundStyle(.secondary)
                        .frame(width: 22, height: 30).contentShape(Rectangle())
                }
                .accessibilityLabel("Remove \(frame.rawValue)").help("Remove custom timeframe")
            }
            Button { settings.toggleInterval(frame) } label: {
                Image(systemName: pinned ? "star.fill" : "star")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pinned ? Color.orange : .secondary)
                    .frame(width: 26, height: 30).contentShape(Rectangle())
            }
            .accessibilityLabel(pinned ? "Unpin \(frame.rawValue)" : "Pin \(frame.rawValue)")
            .help(pinned ? "Remove from toolbar" : "Pin to toolbar")
        }
        .buttonStyle(.plain)
        .background(selected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 7))
    }
}
