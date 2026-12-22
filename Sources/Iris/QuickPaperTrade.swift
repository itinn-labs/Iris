import SwiftUI

extension StudioModel {
    func quickTrade(account: PracticeAccount, instrument: Instrument, size: Int, limit: Double?, now: Date) throws {
        guard settings.oneClickPaper, practice.visible, current.overview == nil,
              store.instrument.id == instrument.id else { throw PracticeAccount.Failure.changed }
        guard let quote = store.practiceQuote(at: now) else { throw PracticeAccount.Failure.quote }
        try practice.manual(account: account.id, quote: quote, size: size, expected: account.positions[instrument.id],
                            limit: limit, at: Int(now.timeIntervalSince1970))
    }
}

struct QuickPaperTrade: View {
    let model: StudioModel
    let account: PracticeAccount
    let instrument: Instrument
    @State private var quantity = "1"
    @State private var limit = ""
    @State private var useLimit = false
    @State private var message = ""
    private var size: Int { Int(quantity).flatMap { (1...1_000_000).contains($0) ? $0 : nil } ?? 0 }
    private var price: Double? { useLimit ? Double(limit) ?? -1 : nil }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            let quote = model.store.practiceQuote(at: tick.date)
            let blocked = blockReason(quote)
            HStack(spacing: 8) {
                Text("Iris Paper").foregroundStyle(.tint).bold()
                Text(account.name).frame(maxWidth: 105, alignment: .leading).help(account.name)
                Divider().frame(height: 17)
                Text(instrument.symbol).bold()
                Picker("Order", selection: $useLimit) {
                    Text("Market").tag(false)
                    Text("Limit").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                if useLimit {
                    TextField("Limit price", text: $limit).frame(width: 82)
                }
                Text("Qty").foregroundStyle(.secondary)
                TextField("Quantity", text: $quantity).frame(width: 50)
                Group {
                    button(buy: false)
                    button(buy: true)
                }.disabled(blocked != nil)
                let status = blocked ?? (message.isEmpty ? "Last  " + (quote.map { priceText($0.price) } ?? "—") : message)
                Text(status).foregroundStyle(.secondary).help(status).truncationMode(.tail)
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).frame(height: 36)
                .lineLimit(1).monospacedDigit().controlSize(.regular).textFieldStyle(.roundedBorder)
        }
        .onChange(of: account.limits?[instrument.id]) { message = "" }
        .onChange(of: quantity) { message = "" }
        .onChange(of: limit) { message = "" }
        .onChange(of: useLimit) { message = "" }
    }

    private func blockReason(_ quote: PracticeQuote?) -> String? {
        if let failure = model.practice.failure { return failure }
        if model.practice.runs[account.id]?.plan.symbol == instrument.id { return "Forward test active" }
        if let order = account.limits?[instrument.id] {
            if let expiry = order.expiry, expiry != MESRoll(at: Int(Date.now.timeIntervalSince1970)).expiry {
                return "Rolled · Clear limit in Positions"
            }
            return order.rejection ?? "Limit \(priceText(order.price)) · See Positions"
        }
        guard account.currency == instrument.currency else { return "Requires \(instrument.currency)" }
        guard let quote, quote.source == account.source else { return "Needs fresh " + account.source.rawValue.lowercased() }
        if size == 0 { return "Check quantity" }
        if let price, !instrument.validTick(price) { return "Enter limit · tick " + String(instrument.tick) }
        return nil
    }

    private func button(buy: Bool) -> some View {
        Button(buy ? "Buy" : "Sell") {
            do {
                try model.quickTrade(account: account, instrument: instrument, size: buy ? size : -size, limit: price, now: .now)
                if let updated = model.practice.selected, updated.fills.count > account.fills.count, let fill = updated.fills.last {
                    message = "Last fill  \(buy ? "+" : "-")\(size) @ \(priceText(fill.price))"
                }
            } catch let error as PracticeAccount.Failure { message = error.rawValue }
            catch { message = "Couldn’t save order" }
        }.buttonStyle(.borderedProminent).tint(Color(nsColor: Ink.color(buy ? 0x00715f : 0xbc2344)))
            .help("Simulate \(buy ? "buying" : "selling") \(size) \(instrument.symbol) in \(account.name) without confirmation.")
    }
}
