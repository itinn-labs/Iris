import SwiftUI

struct DrawingButton: View {
    @Bindable var drawing: DrawingInteraction
    let book: DrawingBook
    let workspace: UUID
    let instrument: Instrument
    let accent: Color
    @State private var showing = false

    var body: some View {
        let title = drawing.tool?.rawValue ?? "Draw"
        let icon = drawing.tool?.icon ?? "pencil"
        let active = showing || drawing.tool != nil
        Button { showing.toggle() } label: {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: icon).fixedSize()
                Image(systemName: icon)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(active ? accent : .secondary)
            .padding(.horizontal, 7).frame(height: 27)
            .background(accent.opacity(active ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Drawing tools")
        .accessibilityValue(title)
        .iconHelp(drawing.tool == nil ? "Draw and manage drawings · Shift-drag to measure" : "\(title) · Esc to cancel")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            DrawingPanel(drawing: drawing, book: book, workspace: workspace, instrument: instrument, accent: accent) {
                showing = false
            }
        }
        .onChange(of: showing) { if !showing { drawing.focus() } }
        .onDisappear { drawing.cancel() }
        .sheet(item: $drawing.editor, onDismiss: { drawing.focus() }) { item in
            DrawingEditor(item: item, book: book, workspace: workspace, instrument: instrument) { next in
                book.put(next)
                drawing.selected = next.id
            }
        }
    }
}

private struct ScopePicker: View {
    @Binding var global: Bool
    let symbol: String
    var body: some View {
        Picker("Drawing visibility", selection: $global) {
            Text("This workspace").tag(false)
            Text("All \(symbol) charts").tag(true)
        }
        .labelsHidden().pickerStyle(.segmented)
        .help("Share with the same listing here or in all workspaces")
    }
}

struct DrawingPanel: View {
    @Bindable var drawing: DrawingInteraction
    @Bindable var book: DrawingBook
    let workspace: UUID
    let instrument: Instrument
    let accent: Color
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let items = book.drawings(for: instrument.id, in: workspace)
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Draw on \(instrument.displaySymbol)").font(.headline)
                Spacer()
                Button { book.history.undo() } label: { Image(systemName: "arrow.uturn.backward").iconTarget() }
                    .accessibilityLabel("Undo drawing").help("Undo drawing (⌘Z)").disabled(!book.history.canUndo)
                Button { book.history.redo() } label: { Image(systemName: "arrow.uturn.forward").iconTarget() }
                    .accessibilityLabel("Redo drawing").help("Redo drawing (⇧⌘Z)").disabled(!book.history.canRedo)
                Button("Done", action: close).buttonStyle(.bordered).controlSize(.small)
            }
            ScopePicker(global: $drawing.global, symbol: instrument.displaySymbol)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 5) {
                tile(.level, "Level")
                tile(.ray, "Ray")
                tile(.trend, "Trend line")
                tile(.zone, "Rectangle")
                tile(.vertical, "Vertical")
                tile(.note, "Text")
                tile(.measure, "Measure")
                tile(nil, "Select")
            }
            HStack(spacing: 5) {
                ForEach([DrawingTool.long, .short], id: \.self) { tool in
                    Button {
                        drawing.choose(tool)
                        close()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tool.icon).foregroundStyle(tool == .long ? .green : .red)
                            Text(tool.rawValue).fontWeight(.medium)
                            Text(tool.shortcut).foregroundStyle(.secondary)
                        }
                        .font(.system(size: 12)).frame(maxWidth: .infinity, minHeight: 34)
                        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }
                    .disabled(instrument.isForex)
                    .accessibilityLabel(tool.rawValue)
                    .help("Drag from entry to stop. Adjust the target or double-click to size the plan.")
                }
            }
            Text("Shift-drag to measure. Hold ⌘ to snap. For a position, drag from entry to stop, then double-click to set size or risk.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("Drawings · \(items.count)").font(.headline)
                Spacer()
                Button(book.hideAll ? "Show drawings again" : "Hide all drawings") {
                    drawing.cancel()
                    book.hideAll.toggle()
                }
                .buttonStyle(.borderless)
            }
            if items.isEmpty {
                Text("No drawings for this listing in this workspace.")
                    .foregroundStyle(.secondary).font(.callout)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(items.reversed()) { item in
                            row(item)
                        }
                    }
                }
                .frame(height: CGFloat(min(items.count, 4)) * 40)
            }
        }
        .buttonStyle(.plain)
        .lineLimit(nil)
        .padding(15)
        .frame(width: 368)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ tool: DrawingTool?, _ title: String) -> some View {
        let active = drawing.tool == tool
        return Button {
            drawing.choose(tool)
            close()
        } label: {
            VStack(spacing: 2) {
                Image(systemName: tool?.icon ?? "cursorarrow").font(.system(size: 16)).frame(height: 20)
                Text(title).font(.system(size: 11, weight: .medium))
                Text(tool?.shortcut ?? "Esc").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 61)
            .foregroundStyle(active ? accent : Color.primary)
            .background(active ? accent.opacity(0.13) : Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(tool?.rawValue ?? "Select")
        .accessibilityHint(tool?.shortcut ?? "Escape")
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(tool?.rawValue ?? "Select or pan")
    }

    private func row(_ item: ChartDrawing) -> some View {
        func toggle(_ path: WritableKeyPath<ChartDrawing, Bool>) {
            var next = item
            next[keyPath: path].toggle()
            book.put(next)
        }
        return HStack(spacing: 8) {
            Button {
                close()
                drawing.cancel()
                drawing.editor = item
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: item.tool.icon).frame(width: 19)
                        .foregroundStyle(Color(nsColor: Ink.overlay(item.color, dark: scheme == .dark)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name).lineLimit(1)
                        Text(item.workspace == nil ? "All \(instrument.symbol) charts" : "This workspace")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if item.isLevel { Text(instrument.formatPrice(item.start.price)).font(.caption).monospacedDigit() }
                }
                .contentShape(Rectangle())
            }
            .help("Edit \(item.name)")
            Button {
                var next = item
                next.workspace = item.workspace == nil ? workspace : nil
                book.put(next)
            } label: {
                Image(systemName: "globe").iconTarget(20, 24)
                    .foregroundStyle(item.workspace == nil ? accent : .secondary)
            }
            .accessibilityLabel(item.workspace == nil ? "Only in this workspace" : "Show on all \(instrument.symbol) charts")
            .help(item.workspace == nil ? "Only in this workspace" : "Show on all \(instrument.symbol) charts")
            Button { toggle(\.locked) } label: { Image(systemName: item.locked ? "lock.fill" : "lock.open").iconTarget(20, 24) }
                .help(item.locked ? "Unlock drawing" : "Lock drawing")
                .accessibilityLabel(item.locked ? "Unlock \(item.name)" : "Lock \(item.name)")
            Button { toggle(\.hidden) } label: { Image(systemName: item.hidden ? "eye.slash" : "eye").iconTarget(20, 24) }
                .help(item.hidden ? "Show drawing" : "Hide drawing")
                .accessibilityLabel(item.hidden ? "Show \(item.name)" : "Hide \(item.name)")
            Button { book.remove(item) } label: { Image(systemName: "trash").iconTarget(18, 24) }
                .help("Delete drawing").disabled(item.locked).accessibilityLabel("Delete \(item.name)")
        }
        .padding(.horizontal, 5).frame(height: 40)
        .background(item.id == drawing.selected ? accent.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct DrawingEditor: View {
    @State var item: ChartDrawing
    let book: DrawingBook
    let workspace: UUID
    let instrument: Instrument
    let save: (ChartDrawing) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var typing: Bool

    var body: some View {
        let note = item.tool == .note
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(item.tool.rawValue, systemImage: item.tool.icon).font(.headline)
                Spacer()
                Text(instrument.symbol).foregroundStyle(.secondary)
            }
            TextField(note ? "Text on chart" : "Label (optional)", text: $item.label)
                .textFieldStyle(.roundedBorder).focused($typing)
            ScopePicker(global: Binding(get: { item.workspace == nil }, set: { item.workspace = $0 ? nil : workspace }),
                        symbol: instrument.symbol)
            if item.isLevel {
                HStack {
                    Text("Price")
                    Spacer()
                    TextField("Price", value: $item.start.price, format: .number.grouping(.never).precision(.fractionLength(instrument.decimals)))
                        .monospacedDigit().textFieldStyle(.roundedBorder).frame(width: 120)
                    Stepper("Price", value: $item.start.price, step: instrument.tick).labelsHidden()
                }
                .disabled(item.locked)
            }
            if item.tool.isPlan, let stop = Binding($item.end), let plan = Binding($item.plan) {
                PlanFields(item: $item, stop: stop, plan: plan, instrument: instrument)
            } else {
                HStack {
                    Text(note ? "Text color" : "Line")
                    LineColor(color: $item.color, name: note ? "Text" : "Line")
                    Spacer()
                    if !note {
                        Picker("Style", selection: $item.stroke) {
                            ForEach(ChartDrawing.Stroke.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().frame(width: 104)
                        Picker("Width", selection: $item.width) {
                            ForEach(1...5, id: \.self) { Text("\($0) pt").tag($0) }
                        }.labelsHidden().frame(width: 77)
                    }
                }
            }
            if item.tool == .zone {
                HStack {
                    Text("Fill")
                    LineColor(color: $item.fill, name: "Fill")
                    Slider(value: Binding(get: { Double(item.opacity) }, set: { item.opacity = Int($0) }), in: 0...100, step: 1)
                        .accessibilityLabel("Fill opacity")
                    Text("\(item.opacity)%").monospacedDigit().frame(width: 43)
                }
            }
            if item.tool == .trend || item.tool == .zone {
                Toggle("Extend right", isOn: $item.extendRight)
            }
            Toggle("Lock position", isOn: $item.locked)
            Divider()
            HStack {
                if book.items.contains(where: { $0.id == item.id }) {
                    Button("Delete", role: .destructive) { book.remove(item); dismiss() }.disabled(item.locked)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    item.label = item.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    if item.isLevel { item.start.price = (item.start.price / instrument.tick).rounded() * instrument.tick }
                    save(item)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(item.tool.isPlan && item.planTotals(instrument) == nil)
                .disabled(note && item.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .toggleStyle(.checkbox)
        .padding(20).frame(width: item.tool.isPlan ? 400 : 370)
        .onAppear { typing = true }
    }
}

private struct PlanFields: View {
    @Binding var item: ChartDrawing
    @Binding var stop: DrawingAnchor
    @Binding var plan: PositionPlan
    let instrument: Instrument

    var body: some View {
        let units = instrument.isFuture ? "Contracts" : "Shares"
        let currency = instrument.currency
        VStack(alignment: .leading, spacing: 10) {
            price("Entry", $item.start.price)
            price("Stop loss", $stop.price)
            price("Take profit", $plan.target)
            Divider()
            Picker("Position sizing", selection: Binding(get: { plan.budget != nil }, set: {
                plan.budget = $0 ? 100 : nil
            })) {
                Text("Fixed size").tag(false)
                Text("Risk budget").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            if let budget = Binding($plan.budget) {
                price("Risk budget · \(currency)", budget, step: 1)
            } else {
                HStack {
                    Text(units)
                    Spacer()
                    TextField(units, value: $plan.quantity, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder).frame(width: 115)
                    Stepper(units, value: $plan.quantity, in: 1...1_000_000_000).labelsHidden()
                }
            }
            if let t = item.planTotals(instrument) {
                VStack(spacing: 5) {
                    LabeledContent(units, value: "\(t.quantity)")
                    LabeledContent("Risk per \(instrument.isFuture ? "contract" : "share")", value: priceText(t.perUnit) + " " + currency)
                    LabeledContent("Planned risk", value: priceText(t.risk) + " " + currency)
                    LabeledContent("Reward · \(priceText(t.multiple))R", value: priceText(t.reward) + " " + currency)
                }
                .font(.callout.weight(.medium)).frame(maxWidth: .infinity).padding(10)
                .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                if t.quantity == 0 { Text("Budget is too small for one unit.").foregroundStyle(.orange) }
            } else {
                Text("Use positive prices in \(priceText(instrument.tick)) increments. " +
                     (item.tool == .long ? "Stop < entry < target." : "Target < entry < stop.") +
                     " Size or budget must be positive.").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("Drawing only · Tracks chart candles beyond the box until an exit. Estimates exclude fees and slippage.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.monospacedDigit().disabled(item.locked)
    }

    private func price(_ name: String, _ binding: Binding<Double>, step: Double? = nil) -> some View {
        HStack {
            Text(name)
            Spacer()
            TextField(name, value: binding, format: .number.grouping(.never).precision(.fractionLength(2)))
                .textFieldStyle(.roundedBorder).frame(width: 115)
            Stepper(name, value: binding, step: step ?? instrument.tick).labelsHidden()
        }
    }
}
