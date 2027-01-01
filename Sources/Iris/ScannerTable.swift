import SwiftUI

// AppKit keeps the header visible during vertical scrolling and provides
// native column resizing, keyboard navigation and horizontal scrolling.
struct ScannerTable: NSViewRepresentable {
    let model: StudioModel
    let tab: Workspace
    let layout: ScanLayout
    let rows: [ScanRow]
    @Environment(\.colorScheme) var scheme

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let table = NSTableView()
        table.rowHeight = 32
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsColumnReordering = false
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.action = #selector(Coordinator.open(_:))
        table.setAccessibilityLabel("Market scanner. Click a value to open its chart.")
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.update(self, table)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        var parent: ScannerTable
        var configuring = false
        init(_ value: ScannerTable) { parent = value }
        func numberOfRows(in tableView: NSTableView) -> Int { parent.rows.count }

        func update(_ input: ScannerTable, _ table: NSTableView) {
            let redraw = table.tableColumns.isEmpty || parent.rows != input.rows ||
                parent.layout != input.layout || parent.scheme != input.scheme
            parent = input
            guard redraw else { return }
            configuring = true
            defer { configuring = false }
            let columns = input.layout.columns
            let keys = ["symbol", "status"] + columns.map(\.id)
            if table.tableColumns.map({ $0.identifier.rawValue }) != keys {
                for column in table.tableColumns { table.removeTableColumn(column) }
                for key in keys {
                    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
                    column.minWidth = 58
                    column.resizingMask = .userResizingMask
                    table.addTableColumn(column)
                }
            }
            for (i,column) in table.tableColumns.enumerated() {
                let key = keys[i]
                let title = i == 0 ? "Symbol" : i == 1 ? "Feed" : columns[i-2].title
                let field = i < 2 ? nil : columns[i-2].field
                let width: CGFloat = i == 0 ? 96 : i == 1 ? 92 : field == .trend ? 58 : field == .signal ? 146 : field == .wave ? 96 : field == .custom ? 204 : 78
                column.width = input.layout.widths[key] ?? width
                column.title = title + (input.layout.sort == key ? input.layout.ascending ? " ↑" : " ↓" : "")
                column.headerCell.alignment = i < 2 ? .left : field == .trend ? .center : .right
                if i >= 2, let ref = columns[i-2].reference {
                    column.headerToolTip = "\(columns[i-2].frame.rawValue) · \(ref.detail) · Click to sort"
                    continue
                }
                column.headerToolTip = i == 1 ? "Only fresh IBKR or simulated observations can match" :
                    "Click to sort by " + title + " · Drag the divider to resize"
            }
            table.reloadData()
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard !configuring, let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn else { return }
            let key = column.identifier.rawValue, width = column.width
            parent.model.editScan(parent.tab) { $0.layout.widths[key] = width }
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            let key = tableColumn.identifier.rawValue
            guard key != "status" else { return }
            parent.model.editScan(parent.tab) { scan in
                let same = scan.layout.sort == key
                scan.layout.sort = same && scan.layout.ascending ? nil : key
                scan.layout.ascending = same && !scan.layout.ascending
            }
        }

        @objc func open(_ table: NSTableView) {
            let i = table.clickedRow < 0 ? table.selectedRow : table.clickedRow
            guard parent.rows.indices.contains(i) else { return }
            let row = parent.rows[i]
            let columns = parent.layout.columns
            let j = table.clickedColumn - 2
            let frame = columns.indices.contains(j) ? columns[j].frame : parent.layout.frame
            parent.model.openScanChart(row.item, frame: frame)
            table.deselectAll(nil)
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
            guard let column, parent.rows.indices.contains(index) else { return nil }
            let row = parent.rows[index]
            let key = column.identifier.rawValue
            let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView ?? NSTableCellView()
            if cell.textField == nil {
                cell.identifier = column.identifier
                let label = NSTextField(labelWithString: "")
                label.lineBreakMode = .byTruncatingTail
                label.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(label)
                cell.textField = label
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 5),
                    label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -5),
                    label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }
            guard let text = cell.textField else { return nil }
            let dark = parent.scheme == .dark
            let layout = parent.layout
            let field = layout.columns.first { $0.id == key }
            text.alignment = field == nil ? .left : field?.field == .trend ? .center : .right
            text.textColor = .labelColor
            text.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            if key == "symbol" {
                let symbol = row.item.market != nil ? row.item.id : row.item.displaySymbol
                text.stringValue = !layout.filters.isEmpty && row.matches == true ? "✓ " + symbol : symbol
                text.font = .systemFont(ofSize: 12.5, weight: .semibold)
            } else if key == "status" {
                text.stringValue = row.status == "Simulated data" ? "Demo" : row.status
                text.textColor = row.origin == nil ? .systemOrange : .secondaryLabelColor
                text.font = .systemFont(ofSize: 11, weight: .medium)
            } else if let field, let value = row.value(field.field, field.frame, field.reference) {
                switch field.field {
                case .price: text.stringValue = row.item.formatPrice(value)
                case .change: text.stringValue = (value > 0 ? "+" : "") + row.item.formatPrice(value)
                case .volume: text.stringValue = value.formatted(.number.notation(.compactName).precision(.fractionLength(0...2)))
                case .relative: text.stringValue = priceText(value) + "×"
                case .atr: text.stringValue = String(format: "%.*f",row.item.decimals,value)
                case .trend:
                    text.stringValue = value > 0 ? "↗" : value < 0 ? "↘" : "→"
                    text.font = .systemFont(ofSize: 16, weight: .semibold)
                case .wave, .cross, .hull: text.stringValue = ScanFilter.direction(value, field.field)
                case .up, .down: text.stringValue = "\(Int(value)) / \(layout.frames.count)"
                case .signal:
                    var style = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
                    style.timeZone = parent.model.settings.timeZone(for: row.item)
                    text.stringValue = Date(timeIntervalSince1970: value).formatted(style)
                default: text.stringValue = (field.field.percent && value > 0 ? "+" : "") + priceText(value) + (field.field.percent ? "%" : "")
                }
                if field.field.directional || field.field.percent || field.field == .change {
                    text.textColor = value > 0 ? Ink.up(dark) : value < 0 ? Ink.down(dark) : .secondaryLabelColor
                }
            } else {
                text.stringValue = "—"
                text.textColor = .tertiaryLabelColor
            }
            cell.toolTip = "\(row.item.name) · \(row.item.listing) · \(row.status)\n\(row.reason)\nOpen \((field?.frame ?? layout.frame).rawValue) chart"
            text.setAccessibilityLabel("\(row.id) \(column.title) \(text.stringValue)")
            return cell
        }
    }
}
