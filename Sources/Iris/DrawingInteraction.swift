import AppKit
import Observation

@MainActor @Observable
final class DrawingInteraction {
    var tool: DrawingTool?
    var global = false
    var selected: UUID?
    var editor: ChartDrawing?
    @ObservationIgnored private weak var plot: CandlePlot?
    @ObservationIgnored private var layer: DrawingLayer?
    @ObservationIgnored var scale: DrawingScale?
    @ObservationIgnored private var preview: ChartDrawing?
    @ObservationIgnored private var gesture: Gesture?
    @ObservationIgnored private var magnet: DrawingAnchor?

    private enum Gesture {
        case begin(CGPoint)
        case finish
        case edit(ChartDrawing, DrawingShape.Hit, CGPoint)
    }

    var busy: Bool { gesture != nil }
    var editable: Bool { layer?.editable == true }
    var measurement: ChartDrawing? { preview?.tool == .measure ? preview : nil }

    var plans: [ChartDrawing] {
        guard let layer else { return [] }
        var result = layer.visible.filter { $0.tool.isPlan && $0.id != preview?.id }
        if let preview, preview.tool.isPlan { result.append(preview) }
        return result
    }

    func focusedPlan(_ plans: [ChartDrawing], from first: Int, through last: Int) -> ChartDrawing? {
        let id = preview?.tool.isPlan == true ? preview?.id : selected
        if let selected = plans.first(where: { $0.id == id }) { return selected }
        return plans.last {
            let end = $0.end?.time ?? $0.start.time
            return min($0.start.time, end) <= last && max($0.start.time, end) >= first
        } ?? plans.last { $0.start.time <= last }
    }

    func attach(to plot: CandlePlot, layer next: DrawingLayer?) {
        self.plot = plot
        if layer?.symbol != next?.symbol || layer?.workspace != next?.workspace || layer?.editable != next?.editable {
            cancel()
            editor = nil
            scale = nil
        }
        layer = next
    }

    func cancel() {
        tool = nil
        gesture = nil
        preview = nil
        selected = nil
        magnet = nil
        plot?.needsDisplay = true
    }

    func choose(_ next: DrawingTool?) {
        cancel()
        if next?.isPlan == true && scale?.instrument.isForex == true { return }
        tool = next
        if let next, next != .measure { layer?.book.hideAll = false }
        focus()
    }

    func focus() {
        if let plot { plot.window?.makeFirstResponder(plot) }
    }

    func draw(_ cg: CGContext, scale: DrawingScale, compact: Bool, dark: Bool, overview: Bool, highlighted: UUID? = nil) {
        self.scale = scale
        guard let layer, !layer.visible.isEmpty || preview != nil || magnet != nil else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.clip(to: scale.area)
        cg.setLineJoin(.round)
        func draw(_ item: ChartDrawing, handles: Bool) {
            let hot = item.id == highlighted
            if item.tool.isPlan && !handles && !hot { return }
            DrawingShape(item, scale: scale, compact: compact).draw(cg, selected: handles, dark: dark, overview: overview, highlighted: hot)
        }
        for item in layer.visible where item.id != preview?.id {
            draw(item, handles: editable && item.id == selected && !item.locked)
        }
        if let preview { draw(preview, handles: true) }
        if let magnet {
            let p = scale.point(magnet)
            cg.setStrokeColor(Ink.overlay(0x2962ff, dark: dark).cgColor)
            cg.setLineWidth(2)
            cg.strokeEllipse(in: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
        }
    }

    func hit(_ p: CGPoint) -> (ChartDrawing, DrawingShape.Hit)? {
        guard editable, let scale, scale.area.contains(p), let layer else { return nil }
        for item in layer.visible.reversed() {
            let shape = DrawingShape(item, scale: scale, compact: plot?.drawingCompact == true)
            if let part = shape.hit(p, selected: item.id == selected) { return (item, part) }
        }
        return nil
    }

    func down(_ p: CGPoint, snap: Bool, clicks: Int, measure: Bool = false) -> Bool {
        guard let layer, editable, let scale, scale.area.contains(p) else { return false }
        // Resolve Shift on mouse-down so releasing it mid-drag never switches to pan.
        if measure && tool != .measure {
            cancel()
            tool = .measure
        }
        focus()
        plot?.needsDisplay = true
        if let tool {
            let anchor = scale.anchor(p, snap: snap)
            if preview != nil {
                preview?.end = anchor
                gesture = .finish
            } else {
                var item = ChartDrawing(symbol: layer.symbol, workspace: global ? nil : layer.workspace,
                                        tool: tool, start: anchor, end: tool.needsEnd ? anchor : nil)
                if tool == .ray || tool == .level { item.color = 0x673ab7 }
                if tool == .measure { item.stroke = .dashed; item.width = 1 }
                if tool.isPlan { item.placePlan(to: anchor, scale: scale) }
                preview = item
                gesture = .begin(p)
            }
            return true
        }
        preview = nil
        guard let (item, part) = hit(p) else { selected = nil; return false }
        selected = item.id
        if clicks == 2 { editor = item; return true }
        guard !item.locked else { return false }
        gesture = .edit(item, part, p)
        return true
    }

    func move(_ p: CGPoint, snap: Bool) {
        guard editable, let scale, tool != nil || busy else { return }
        let anchor = scale.anchor(p, snap: snap)
        magnet = snap && scale.area.contains(p) ? anchor : nil
        switch gesture {
        case .edit(let original, let part, let origin):
            if hypot(p.x - origin.x, p.y - origin.y) < 2 { preview = nil; break }
            var changed = original
            if original.tool.isPlan && part != .body {
                changed.adjustPlan(part, anchor: anchor, tick: scale.instrument.tick)
            } else {
                switch part {
                case .start: changed.start = anchor
                case .end: changed.end = anchor
                case .target: break
                case .body: changed = scale.moved(original, from: origin, to: p, snap: snap)
                }
            }
            preview = changed
        case .begin, .finish, nil:
            if tool?.isPlan == true { preview?.placePlan(to: anchor, scale: scale) }
            else if tool?.needsEnd == true { preview?.end = anchor }
            else { preview?.start = anchor }
        }
        plot?.needsDisplay = true
    }

    func up(_ p: CGPoint, snap: Bool) {
        guard let gesture, let layer else { return }
        move(p, snap: snap)
        self.gesture = nil
        magnet = nil
        if case .begin(let origin) = gesture, tool?.needsEnd == true,
           hypot(p.x - origin.x, p.y - origin.y) < 4 { return }
        guard let item = preview else { return }
        if case .edit(let old, _, _) = gesture, !layer.book.items.contains(old) {
            cancel()
            return
        }
        if item.tool.isPlan, let scale, item.planTotals(scale.instrument) == nil {
            cancel()
            return
        }
        tool = nil
        if item.tool == .measure { return }
        preview = nil
        if item.tool == .note, case .begin = gesture {
            editor = item
        } else {
            layer.book.put(item)
            selected = item.id
        }
    }

    func deleteSelection() {
        guard editable, let layer, let item = layer.visible.first(where: { $0.id == selected }), !item.locked else { return }
        layer.book.remove(item)
        cancel()
    }

    func menu(at p: CGPoint) -> NSMenu? {
        guard let layer, let scale, let (item, _) = hit(p) else { return nil }
        cancel()
        selected = item.id
        focus()
        let menu = NSMenu()
        func add(_ title: String, _ action: @escaping () -> Void) {
            menu.addItem(ChartMenuAction(title, action))
        }
        add("Edit…") { [weak self] in self?.editor = item }
        add("Duplicate") { [weak self] in
            var copy = item
            copy.id = UUID()
            copy.locked = false
            let amount = max(1, (12 / scale.area.height * scale.range / scale.instrument.tick).rounded()) * scale.instrument.tick
            if copy.tool == .vertical { copy.start.time = scale.interval.offset(copy.start.time, by: 1, zone: scale.instrument.zone) }
            else { copy.start.price -= amount; copy.end?.price -= amount; copy.plan?.target -= amount }
            layer.book.put(copy)
            self?.selected = copy.id
        }
        menu.addItem(.separator())
        add(item.workspace == nil ? "Only in This Workspace" : "Show on All \(scale.instrument.symbol) Charts") {
            var next = item
            next.workspace = item.workspace == nil ? layer.workspace : nil
            layer.book.put(next)
        }
        add(item.locked ? "Unlock" : "Lock") {
            var next = item
            next.locked.toggle()
            layer.book.put(next)
        }
        add("Hide") {
            var next = item
            next.hidden = true
            layer.book.put(next)
        }
        if !item.locked {
            menu.addItem(.separator())
            add("Delete") { [weak self] in self?.deleteSelection() }
        }
        return menu
    }
}

final class ChartMenuAction: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(performAction), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func performAction() { run() }
}
