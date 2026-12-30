import Foundation

extension PracticeQuote {
    var displayPrices: String {
        if instrument.isForex, let bid, let ask {
            return "Bid  \(instrument.formatPrice(bid))   Ask  \(instrument.formatPrice(ask))"
        }
        return "Last  " + instrument.formatPrice(price)
    }
}

extension Instrument {
    // All supported pairs have USD on one side. A third currency needs at most one more book.
    func conversionPair(to account: String) -> String? {
        guard isForex, account != currency, !symbol.hasPrefix(account), account != "USD" else { return nil }
        return account == "EUR" ? "EURUSD" : "USDCHF"
    }

    func quoteRate(to account: String, price: Double, usdRate: Double?) -> Double? {
        if currency == account { return 1 }
        guard isForex, price.isFinite, price > 0 else { return nil }
        if symbol.hasPrefix(account) { return 1 / price }
        let toUSD = currency == "USD" ? 1 : 1 / price
        if account == "USD" { return toUSD }
        guard let usdRate, usdRate.isFinite, usdRate > 0 else { return nil }
        return toUSD * usdRate
    }

    func pipText(entry: Double, exit: Double, size: Int) -> String {
        let pips = ((exit - entry) * (size > 0 ? 1 : -1) / pip * 10).rounded() / 10
        return String(format: "%+.1f pips", pips == 0 ? 0 : pips)
    }
}

extension PracticePosition {
    func pips(at price: Double) -> String? {
        guard forexReserve != nil, let instrument = Instrument.find(symbol) else { return nil }
        return instrument.pipText(entry: average, exit: price, size: size)
    }
}

extension IrisPaper {
    func profit(_ position: PracticePosition, at price: Double, account: PracticeAccount, now: Int) -> Double? {
        let gross = position.profit(at: price)
        guard position.forexReserve != nil else { return gross }
        guard let item = Instrument.find(position.symbol),
              let rate = item.quoteRate(to: account.currency, price: price, usdRate: usdRate(item, account: account, now: now))
        else { return nil }
        return gross * rate
    }
}
