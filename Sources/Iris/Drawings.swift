import AppKit
import Observation

enum DrawingTool: String, Codable, CaseIterable {
    case level = "Horizontal line", ray = "Horizontal ray", trend = "Trend line", zone = "Rectangle"
    case vertical = "Vertical line", note = "Text", measure = "Measure"
    case long = "Long Position", short = "Short Position"

    var isPlan: Bool { self == .long || self == .short }

    var icon: String {
        switch self {
        case .level: "minus"
        case .ray: "arrow.right"
        case .trend: "line.diagonal"
        case .zone: "rectangle"
        case .vertical: "arrow.up.and.down"
        case .note: "textformat"
        case .measure: "ruler"
        case .long: "arrow.up.right.square"
        case .short: "arrow.down.right.square"
        }
    }

    var needsEnd: Bool { isPlan || self == .trend || self == .zone || self == .measure }

    var key: String {
        switch self {
        case .level: "h"
        case .ray, .zone: "r"
        case .trend: "t"
        case .vertical: "v"
        case .note: "n"
        case .measure: "m"
        case .long: "l"
        case .short: "s"
        }
    }

    var modifiers: NSEvent.ModifierFlags { self == .zone ? [.option, .shift] : .option }
    var shortcut: String { (modifiers.contains(.shift) ? "⌥⇧" : "⌥") + key.uppercased() }
}

struct DrawingAnchor: Equatable, Codable {
    var time: Int
    var price: Double
}

struct ChartDrawing: Identifiable, Codable, Equatable {
    enum Stroke: String, Codable, CaseIterable {
        case solid = "Solid", dashed = "Dashed", dotted = "Dotted"
        var pattern: [CGFloat] {
            switch self {
            case .solid: []
            case .dashed: [7, 4]
            case .dotted: [1, 4]
            }
        }
    }

    var id = UUID()
    let symbol: String
    var workspace: UUID? // nil shares one drawing across all workspaces for this listing.
    let tool: DrawingTool
    var start: DrawingAnchor
    var end: DrawingAnchor?
    var plan: PositionPlan?
    var label = ""
    var color = 0x2962ff
    var width = 2
    var stroke = Stroke.solid
    var extendRight = false
    var fill = 0x2962ff
    var opacity = 12
    var locked = false
    var hidden = false

    var name: String { label.isEmpty ? tool.rawValue : label }
    var isLevel: Bool { tool == .level || tool == .ray }

    func measurement(instrument: Instrument, candles: Int) -> (move: String, detail: String) {
        guard let end else { return ("", "") }
        let change = end.price - start.price
        let ticks = Int((change / instrument.tick).rounded())
        let sign = change > 0 ? "+" : ""
        let percent = start.price == 0 ? "—" : sign + priceText(100 * change / abs(start.price)) + "%"
        var move = "\(sign)\(priceText(change)) pt  (\(percent))"
        if instrument.isForex {
            let pips = String(format: "%+.1f", change / instrument.pip)
            move = "\(pips) pips   ·   \(sign)\(instrument.formatPrice(change))  (\(percent))"
        } else if let multiplier = instrument.contractDollarsPerPoint {
            let prefix = change < 0 ? "-" : sign
            move += "   ·   \(prefix)$\(priceText(abs(change) * multiplier)) / contract"
        }
        let minutes = abs(end.time - start.time) / 60
        let parts = [(minutes / 1440, "d"), (minutes / 60 % 24, "h"), (minutes % 60, "m")]
        let duration = parts.filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined(separator: " ")
        let tickText = "\(ticks > 0 ? "+" : "")\(ticks) \(abs(ticks) == 1 ? "tick" : "ticks")"
        let candleText = "\(candles) \(candles == 1 ? "candle" : "candles")"
        return (move, "\(tickText)   ·   \(candleText)   ·   \(duration.isEmpty ? "0m" : duration)")
    }
}

@Observable @MainActor
final class DrawingBook {
    private let defaults: UserDefaults
    private(set) var items: [ChartDrawing]
    var hideAll = false
    let history = UndoManager()

    init(defaults: UserDefaults) {
        self.defaults = defaults
        items = defaults.data(forKey: "chartDrawings").flatMap {
            try? JSONDecoder().decode([ChartDrawing].self, from: $0)
        } ?? []
        history.groupsByEvent = false
        history.levelsOfUndo = 100
    }

    func drawings(for symbol: String, in workspace: UUID) -> [ChartDrawing] {
        items.filter { $0.symbol == symbol && ($0.workspace == nil || $0.workspace == workspace) }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: "chartDrawings") }
    }

    // Only completed gestures enter history. A drag creates a single undo step.
    func put(_ item: ChartDrawing) {
        guard item.tool != .measure else { return }
        change(item.id, to: item)
    }

    func remove(_ item: ChartDrawing) { change(item.id, to: nil) }

    private func change(_ id: UUID, to next: ChartDrawing?, at position: Int? = nil) {
        let index = items.firstIndex { $0.id == id }
        let prior = index.map { items[$0] }
        guard prior != next else { return }
        history.beginUndoGrouping()
        history.registerUndo(withTarget: self) { book in
            book.change(id, to: prior, at: index)
        }
        history.setActionName((prior == nil ? "Add " : next == nil ? "Delete " : "Edit ") + (next ?? prior!).tool.rawValue)
        history.endUndoGrouping()
        if let index { items.remove(at: index) }
        if let next { items.insert(next, at: min(index ?? position ?? items.count, items.count)) }
        persist()
    }

    func duplicateWorkspace(_ old: UUID, as new: UUID) {
        let copies = items.filter { $0.workspace == old }.map { item in
            var copy = item
            copy.id = UUID()
            copy.workspace = new
            return copy
        }
        guard !copies.isEmpty else { return }
        items += copies
        persist()
    }

    func removeWorkspace(_ workspace: UUID) {
        history.removeAllActions()
        items.removeAll { $0.workspace == workspace }
        persist()
    }
}

// Read the book in SwiftUI's observation scope so sibling charts redraw after an edit.
@MainActor
struct DrawingLayer {
    let book: DrawingBook
    let workspace: UUID
    let symbol: String
    let editable: Bool
    let visible: [ChartDrawing]

    init(book: DrawingBook, workspace: UUID, symbol: String, editable: Bool) {
        self.book = book
        self.workspace = workspace
        self.symbol = symbol
        self.editable = editable
        visible = book.hideAll ? [] : book.drawings(for: symbol, in: workspace).filter { !$0.hidden }
    }
}

extension StudioModel {
    func drawingLayer(_ instrument: Instrument, editable: Bool = true) -> DrawingLayer {
        DrawingLayer(book: drawings, workspace: current.drawingID, symbol: instrument.id, editable: editable)
    }
}
