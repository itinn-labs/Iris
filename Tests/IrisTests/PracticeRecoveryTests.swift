import Foundation
import Testing
@testable import Iris

private let start = 1_798_000_020
private let mes = Instrument.find("MES")!, pair = Instrument.find("EURUSD")!
private func price(_ value: Double, _ offset: Int, _ item: Instrument = mes) -> PracticeQuote {
    .init(source: .live, instrument: item, expiry: item.isFuture ? MESRoll(at: start).expiry : nil, price: value,
          time: start + offset, bid: item.isForex ? value : nil, ask: item.isForex ? value : nil)
}
private func bar(_ offset: Int, _ open: Double, _ low: Double? = nil, _ high: Double? = nil) -> Candle {
    Candle(time: start + offset, open: open, high: high ?? open, low: low ?? open, close: open, volume: 0)
}
private func account(_ currency: String = "USD") -> PracticeAccount {
    .init(name: "Gap", source: .live, currency: currency, startingBalance: 100_000, shareFee: 0.01, contractFee: 1)
}

@MainActor private func finish(_ desk: IrisPaper) async throws {
    for _ in 0..<100 where desk.recoveryStatus.values.contains(.checking) {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(!desk.recoveryStatus.values.contains(.checking))
}

@Test @MainActor func recoveryAfterSleepPrioritizesFirstTickAndSurvivesRestart() async throws {
    let path = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    var a = account()
    try a.fill(price(100, 0), size: 2, at: start, reason: "Manual", stop: 95, target: 105)
    let original = IrisPaper(url: path)
    #expect(original.create(a))
    original.observe(price(101, 80), now: start + 80, account: a.id)
    original.suspendPrices()
    let desk = IrisPaper(url: path)
    desk.recoverExits(account: a.id, instrument: mes, until: start + 300) { symbol, side, stamp, days in
        #expect(symbol == "MES" && side == "TRADES")
        if days != nil { return [bar(180, 90), bar(120, 100, 92, 109), bar(0, 94)] }
        #expect(stamp == start + 120)
        return [bar(121, 106.25), bar(121, 92)]
    }
    desk.observe(price(94, 301), now: start + 301, account: a.id)
    desk.observe(price(100, 302), now: start + 302, account: a.id)
    try await finish(desk)
    let loaded = IrisPaper(url: path)
    let saved = try #require(loaded.selected)
    #expect(saved.fills.count == 2 && saved.positions.isEmpty)
    let close = try #require(saved.fills.last)
    #expect(close.reason == "Target · replay" && close.price == 106.25 && close.time == start + 121)
    #expect(close.net == 58.5 && saved.balance == 100058.5)
    loaded.recoverExits(account: a.id, instrument: mes, until: start + 400) { _,_,_,_ in
        Issue.record("Duplicate recovery")
        return []
    }
    #expect(loaded.recoveryStatus.isEmpty)
}

@Test @MainActor func recoveryIgnoresEarlierPricesAndRetainsFirstLiveStop() async throws {
    let desk = IrisPaper(url: nil)
    var a = account()
    try a.fill(price(100, 0), size: 1, at: start, reason: "Manual", stop: 80, target: 120)
    #expect(desk.create(a))
    try desk.updateExits(account: a.id, position: a.positions["MES"]!, quote: price(100, 70), stop: 95, target: 110, at: start + 70)
    desk.recoverExits(account: a.id, instrument: mes, until: start + 180) { _,_,stamp,days in
        if days != nil { return [bar(0, 90), bar(60, 100, 93, 112)] }
        #expect(stamp == start + 71)
        return [bar(69, 112), bar(70, 93), bar(75, 100)]
    }
    desk.observe(price(93.5, 180), now: start + 180, account: a.id)
    desk.observe(price(100, 182), now: start + 182, account: a.id)
    try await finish(desk)
    let f = try #require(desk.selected?.fills.last)
    #expect(f.time == start + 180 && f.price == 93.5 && f.reason == "Stop")
}

@Test @MainActor func recoveryForexUsesExecutableSideAndHistoricalRate() async throws {
    for size in [10000, -10000] {
        let desk = IrisPaper(url: nil)
        var a = account("EUR")
        try a.fill(price(1.1, 0, pair), size: size, at: start, reason: "Manual", stop: size > 0 ? 1.099 : 1.101)
        #expect(desk.create(a))
        let fill = size > 0 ? 1.0985 : 1.1015
        desk.recoverExits(account: a.id, instrument: pair, until: start + 180) { symbol, side, _, days in
            #expect(symbol == "EURUSD" && side == (size > 0 ? "BID" : "ASK"))
            return [bar(days == nil ? 67 : 60, fill)]
        }
        try await finish(desk)
        let f = try #require(desk.selected?.fills.last)
        #expect(f.net == (size > 0 ? -13.65498407 : -13.61779392) && f.closed?.pips(at: fill) == "-15.0 pips")
    }
    var a = account("CHF")
    try a.fill(price(1.1, 0, pair), size: 10000, at: start, reason: "Manual", target: 1.101, usdRate: 0.92)
    let desk = IrisPaper(url: nil)
    #expect(desk.create(a))
    desk.recoverExits(account: a.id, instrument: pair, until: start + 180) { symbol,side,_,_ in
        if symbol == "USDCHF" {
            #expect(side == "MIDPOINT")
            return [bar(59, 0.91), bar(61, 0.96)]
        }
        return [bar(60, 1.101)]
    }
    try await finish(desk)
    #expect(desk.selected?.fills.last?.net == 9.1)
}

@Test @MainActor func recoveryCandleFallbackNeverGuessesOrder() async throws {
    for both in [true, false] {
        let desk = IrisPaper(url: nil)
        var a = account()
        try a.fill(price(100, 0), size: 1, at: start, reason: "Manual", stop: 95, target: 105)
        #expect(desk.create(a))
        desk.recoverExits(account: a.id, instrument: mes, until: start + 180) { _,_,_,days in
            guard days != nil else { throw PracticeRecovery.Failure.unavailable }
            return [bar(60, 100, 93, both ? 108 : 102)]
        }
        try await finish(desk)
        if both {
            #expect(desk.selected?.positions["MES"] != nil && !desk.recoveryStatus.isEmpty)
            desk.observe(price(108, 183), now: start + 183, account: a.id)
            #expect(desk.selected?.fills.last?.price == 108)
        } else {
            #expect(desk.selected?.fills.last?.reason == "Stop · 1m estimate" && desk.selected?.fills.last?.price == 95)
        }
        desk.suspendPrices()
    }
}

@Test @MainActor func recoveryKeepsAccountsAndContractsSeparate() async throws {
    let desk = IrisPaper(url: nil)
    var a = account()
    let item = Instrument.find("QQQ")!
    try a.fill(price(100, 0, item), size: -4, at: start, reason: "Manual", stop: 110, target: 90)
    try a.fill(price(100, 220), size: 1, at: start + 220, reason: "Manual", stop: 95)
    #expect(desk.create(a))
    let second = PracticeAccount(name: "Other", source: .live, currency: "USD", startingBalance: 10000, shareFee: 0, contractFee: 0)
    #expect(desk.create(second))
    desk.recoverExits(account: a.id, instrument: item, until: start + 300) { symbol, side, _, days in
        #expect(symbol == "QQQ" && side == "TRADES")
        if days == nil { throw PracticeRecovery.Failure.unavailable }
        return [bar(120, 87, 86, 112)]
    }
    try await finish(desk)
    let trades = try #require(desk.accounts.first?.fills)
    #expect(trades.map(\.time) == [start, start + 120, start + 220])
    #expect(trades[1].net == 51.92 && trades[1].reason == "Target · 1m estimate" && trades[1].price == 87)
    #expect(desk.selected?.fills.isEmpty == true)
    desk.recoverExits(account: a.id, instrument: mes, until: MESRoll(at: start).end) { _,_,_,_ in
        Issue.record("Replayed a different expiry")
        return []
    }
    #expect(desk.recoveryStatus.isEmpty)
}

@Test @MainActor func recoveryRejectsLateResponsesAndMissingPrices() async throws {
    let desk = IrisPaper(url: nil)
    var a = account()
    try a.fill(price(100, 0), size: 1, at: start, reason: "Manual", stop: 95)
    #expect(desk.create(a))
    desk.recoverExits(account: a.id, instrument: mes, until: start + 120) { _,_,_,_ in [bar(60, 90)] }
    desk.suspendPrices()
    desk.recoverExits(account: a.id, instrument: mes, until: start + 180) { _,_,_,_ in [] }
    try await finish(desk)
    #expect(desk.selected?.positions["MES"] != nil && desk.recoveryStatus.values.first == .incomplete)
    desk.suspendPrices()
    desk.recoverExits(account: a.id, instrument: mes, until: start + 240) { _,_,_,_ in [bar(60, 94)] }
    try await finish(desk)
    #expect(desk.selected?.fills.count == 2 && desk.selected?.fills.last?.price == 94)
}

@Test @MainActor func recoveryLimitAndExitWithinSameSecondSurviveRestart() async throws {
    let path = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let a = account()
    let desk = IrisPaper(url: path)
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: price(102, 0), size: 2, expected: nil, stop: 95, target: 105, limit: 100, at: start)
    desk.observe(price(101, 55), now: start + 55, account: a.id)
    desk.suspendPrices()
    let restored = IrisPaper(url: path)
    restored.recoverExits(account: a.id, instrument: mes, until: start + 190) { _,side,stamp,days in
        #expect(side == "TRADES")
        if days != nil { return [bar(60, 102, 93, 107), bar(120, 101)] }
        #expect(stamp == start + 60)
        return [bar(62, 107), bar(62, 99.5), bar(62, 94.5), bar(62, 106)]
    }
    restored.observe(price(99, 191), now: start + 191, account: a.id)
    try await finish(restored)
    let saved = try #require(IrisPaper(url: path).selected)
    #expect(saved.positions.isEmpty && saved.limits?.isEmpty == true)
    #expect(saved.fills.map(\.reason) == ["Limit · replay", "Stop · replay"])
    #expect(saved.fills.map(\.price) == [99.5, 94.5])
    #expect(saved.fills.map(\.time) == [start + 62, start + 62])
    #expect(saved.fills.last?.net == -54 && saved.balance == a.startingBalance - 54)
}

@Test @MainActor func recoveryShortLimitUsesFirstBetterTradeAndLaterTarget() async throws {
    let a = account(), desk = IrisPaper(url: nil)
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: price(98, 0), size: -1, expected: nil, stop: 105, target: 95, limit: 100, at: start)
    let order = try #require(desk.selected?.limits?["MES"])
    try desk.moveLimit(order, account: a.id, price: 101, at: start + 35)
    desk.observe(price(99, 73), now: start + 73, account: a.id)
    desk.suspendPrices()
    desk.recoverExits(account: a.id, instrument: mes, until: start + 210) { _,_,stamp,days in
        if days != nil { return [bar(0, 105), bar(60, 98, 92, 102), bar(120, 98, 93, 103)] }
        if stamp == start + 120 { return [bar(131, 94.25), bar(132, 105)] }
        #expect(stamp == start + 74)
        return [bar(71, 103), bar(75, 93), bar(76, 100), bar(80, 101.5)]
    }
    try await finish(desk)
    let saved = try #require(desk.selected)
    #expect(saved.fills.map(\.reason) == ["Limit · replay", "Target · replay"])
    #expect(saved.fills.map(\.price) == [101.5, 94.25])
    #expect(saved.balance == a.startingBalance + 34.25)
}

@Test @MainActor func recoveryLimitForexChangesSideAndPricesBothFills() async throws {
    for long in [true, false] {
        let a = account("EUR"), desk = IrisPaper(url: nil)
        #expect(desk.create(a))
        try desk.manual(account: a.id, quote: price(long ? 1.101 : 1.099, 0, pair), size: long ? 10000 : -10000,
                        expected: nil, stop: long ? 1.099 : 1.101, target: long ? 1.101 : 1.099, limit: 1.1, at: start)
        let opening = long ? "ASK" : "BID"
        desk.recoverExits(account: a.id, instrument: pair, until: start + 180) { symbol,side,stamp,days in
            #expect(symbol == "EURUSD")
            if side == opening {
                if days != nil { return [bar(60, 1.1, 1.0998, 1.1002)] }
                #expect(stamp == start + 60)
                if long {
                    // Bid trades through the buy limit before the ask. A later
                    // ask reaches TP, but only the bid can close the long.
                    return [bar(62, 1.1001, 1.0999, 1.1001), bar(62, 1.1, 1.0998, 1.1),
                            bar(62, 1.1011, 1.1009, 1.1011), bar(62, 1.1014, 1.1012, 1.1014)]
                }
                return [bar(62, 1.0999, 1.0999, 1.1001), bar(63, 1.1, 1.1, 1.1002)]
            }
            #expect(!long && side == "ASK")
            if days != nil { return [bar(60, 1.103), bar(120, 1.0988)] }
            #expect(stamp == start + 120)
            return [bar(122, 1.0988, 1.0986, 1.0988)]
        }
        try await finish(desk)
        let fills = try #require(desk.selected?.fills)
        #expect(fills.map(\.reason) == ["Limit · replay", "Target · replay"])
        let exit = long ? 1.1012 : 1.0988
        #expect(fills.map(\.price) == [1.1, exit])
        #expect(fills.last?.closed?.pips(at: exit) == "+12.0 pips")
        #expect(abs((fills.last?.net ?? 0) - 12 / exit) < 1e-8)
    }
}

@Test @MainActor func recoveryLimitsUseOnlyUnambiguousWholeMinutesForEstimates() async throws {
    let stock = Instrument.find("QQQ")!
    for ambiguous in [true, false] {
        let a = account(), desk = IrisPaper(url: nil)
        #expect(desk.create(a))
        try desk.manual(account: a.id, quote: price(102, 0, stock), size: 2, expected: nil, stop: 95, target: 105, limit: 100, at: start)
        desk.recoverExits(account: a.id, instrument: stock, until: start + 180) { _,_,_,days in
            if days == nil { throw PracticeRecovery.Failure.unavailable }
            return [bar(60, 102, 99, ambiguous ? 106 : 103), bar(120, 101)]
        }
        try await finish(desk)
        let current = try #require(desk.selected)
        if ambiguous {
            let order = try #require(current.limits?["QQQ"])
            #expect(current.fills.isEmpty && desk.recoveryStatus[order.id] == .incomplete)
        } else {
            #expect(current.fills.first?.reason == "Limit · 1m estimate" && current.limits?.isEmpty == true)
            #expect(current.positions["QQQ"]?.average == 100 && current.positions["QQQ"]?.stop == 95)
            #expect(current.available == 99799.98)
            desk.observe(price(106, 181, stock), now: start + 181, account: a.id)
            #expect(desk.selected?.fills.last?.net == 11.96)
        }
        desk.suspendPrices()
    }
}

@Test @MainActor func recoveryRejectsInvalidGapsAndRechecksAvailableFunds() async throws {
    for gap in [true, false] {
        let stock = Instrument.find("QQQ")!
        let a = account(), desk = IrisPaper(url: nil)
        #expect(desk.create(a))
        try desk.manual(account: a.id, quote: price(102, 0, stock), size: 10, expected: nil, stop: 95, limit: 100, at: start)
        desk.recoverExits(account: a.id, instrument: stock, until: start + 180) { _,_,_,days in
            if !gap && days != nil {
                try desk.manual(account: a.id, quote: price(995, 181, Instrument.find("SPY")!), size: 100, expected: nil, at: start + 181)
            }
            return [bar(days == nil ? 63 : 60, gap ? 94 : 99)]
        }
        try await finish(desk)
        let saved = try #require(desk.selected)
        #expect(saved.limits?["QQQ"]?.rejection == (gap ? PracticeAccount.Failure.levels : .funds).rawValue)
        #expect(saved.fills.count == (gap ? 0 : 1) && saved.positions["QQQ"] == nil)
        desk.recoverExits(account: a.id, instrument: stock, until: start + 300) { _,_,_,_ in
            Issue.record("Replayed a rejected limit")
            return []
        }
        #expect(desk.recoveryStatus.isEmpty)
    }
}

@Test @MainActor func recoveryLimitEditAndCancellationDiscardLateResults() async throws {
    for cancel in [true, false] {
        let desk = IrisPaper(url: nil), a = account()
        #expect(desk.create(a))
        try desk.manual(account: a.id, quote: price(102, 0), size: 1, expected: nil, limit: 100, at: start)
        let order = try #require(desk.selected?.limits?["MES"])
        desk.recoverExits(account: a.id, instrument: mes, until: start + 90) { _,_,_,days in
            if days != nil {
                if cancel { #expect(desk.cancel(order, account: a.id)) }
                else { try desk.updateLimitExits(order, account: a.id, stop: 90, target: 110, at: start + 90) }
            }
            return [bar(60, 98)]
        }
        try await finish(desk)
        #expect(desk.selected?.fills.isEmpty == true && desk.recoveryStatus.isEmpty)
        if cancel { #expect(desk.selected?.limits?["MES"] == nil) }
        else {
            #expect(desk.selected?.limits?["MES"]?.stop == 90)
            desk.recoverExits(account: a.id, instrument: mes, until: start + 180) { _,_,stamp,days in
                if days != nil { return [bar(60, 98), bar(120, 102)] }
                #expect(stamp == start + 91)
                return [bar(90, 99), bar(91, 101)]
            }
            try await finish(desk)
            #expect(desk.selected?.fills.isEmpty == true && desk.recoveryStatus.isEmpty)
        }
    }
}

@Test @MainActor func recoveryLimitLiveQuotesDuringScanRemainOrdered() async throws {
    for offlineEntry in [false, true] {
        let desk = IrisPaper(url: nil), a = account()
        #expect(desk.create(a))
        try desk.manual(account: a.id, quote: price(102, 0), size: 1, expected: nil, stop: 95, target: 105, limit: 100, at: start)
        desk.recoverExits(account: a.id, instrument: mes, until: start + 180) { _,_,_,days in
            [bar(days == nil ? 63 : 60, offlineEntry ? 99 : 102)]
        }
        for (i, value) in [101.0, 99.5, 94.0, 106.0].enumerated() {
            desk.observe(price(value, 180 + i), now: start + 180 + i, account: a.id)
        }
        try await finish(desk)
        #expect(desk.selected?.fills.map(\.price) == [offlineEntry ? 99.0 : 99.5, 94])
        #expect(desk.selected?.fills.last?.reason == "Stop")
    }
}

@Test @MainActor func recoveryProtectsAgainstRestingReversals() async throws {
    for stopFirst in [true, false] {
        let desk = IrisPaper(url: nil), a = account()
        #expect(desk.create(a))
        try desk.manual(account: a.id, quote: price(100, 0), size: 3, expected: nil, stop: 95, at: start)
        try desk.manual(account: a.id, quote: price(100, 1), size: -1, expected: desk.selected?.positions["MES"],
                        limit: 104, at: start + 1)
        desk.recoverExits(account: a.id, instrument: mes, until: start + 180) { _,_,_,days in
            if days != nil { return [bar(60, 100, 91, 106)] }
            return stopFirst ? [bar(65, 92), bar(66, 105)] : [bar(65, 105), bar(66, 92)]
        }
        try await finish(desk)
        let saved = try #require(desk.selected)
        #expect(saved.positions.isEmpty && saved.limits?.isEmpty == true)
        #expect(saved.fills.map(\.size) == (stopFirst ? [3, -3] : [3, -1, -2]))
        #expect(saved.fills.last?.reason == "Stop · replay")
    }
}

@Test @MainActor func recoveryLimitKeepsConfirmedEntryWhenLaterHistoryIsMissing() async throws {
    let path = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    let desk = IrisPaper(url: path), a = account("EUR")
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: price(1.102, 0, pair), size: 1000, expected: nil,
                    target: 1.101, limit: 1.1, at: start)
    desk.recoverExits(account: a.id, instrument: pair, until: start + 300) { _,side,_,days in
        if side == "BID" { return [] }
        return [bar(days == nil ? 65 : 60, 1.1, 1.0998, 1.1)]
    }
    try await finish(desk)
    let p = try #require(desk.selected?.positions["EURUSD"])
    #expect(desk.recoveryStatus[p.id] == .incomplete)
    desk.observe(price(1.1005, 310, pair), now: start + 310, account: a.id)
    desk.suspendPrices()
    let reloaded = IrisPaper(url: path)
    #expect(reloaded.selected?.limits?.isEmpty == true && reloaded.selected?.fills.count == 1)
    reloaded.recoverExits(account: a.id, instrument: pair, until: start + 400) { _,side,_,days in
        #expect(side == "BID")
        return [bar(days == nil ? 155 : 120, 1.1012)]
    }
    try await finish(reloaded)
    let saved = try #require(IrisPaper(url: path).selected)
    #expect(saved.fills.map(\.time) == [start + 65, start + 155] && saved.positions.isEmpty)
    #expect(saved.fills.map(\.reason) == ["Limit · replay", "Target · replay"])
}

@Test @MainActor func recoveryLimitNeverAssumesForexSpreadOrMissingConversion() async throws {
    for missingBook in [true, false] {
        let desk = IrisPaper(url: nil), a = account("CHF")
        #expect(desk.create(a))
        let conversion = Instrument.find("USDCHF")!
        desk.updateForexBook(conversion.id, quote: price(0.9, 0, conversion))
        try desk.manual(account: a.id, quote: price(1.101, 0, pair), size: 1000, expected: nil, limit: 1.1, at: start)
        let order = try #require(desk.selected?.limits?["EURUSD"])
        desk.recoverExits(account: a.id, instrument: pair, until: start + 180) { symbol,side,_,days in
            if days != nil { return [bar(60, 1.0999)] }
            if missingBook { return [] }
            if symbol == "USDCHF" {
                #expect(side == "MIDPOINT")
                return [bar(70, 0.9)]
            }
            return [bar(62, 1.0999, 1.0997, 1.0999)]
        }
        try await finish(desk)
        #expect(desk.selected?.limits?["EURUSD"] == order && desk.recoveryStatus[order.id] == .incomplete)
        #expect(desk.selected?.fills.isEmpty == true)
        desk.suspendPrices()
    }
}

@Test @MainActor func recoveryLimitHonorsContractAndSourceBoundaries() async throws {
    let desk = IrisPaper(url: nil), a = account()
    #expect(desk.create(a))
    try desk.manual(account: a.id, quote: price(102, 0), size: 1, expected: nil, limit: 100, at: start)
    let pending = try #require(desk.selected)
    #expect(PracticeRecovery(account: pending, instrument: mes, until: MESRoll(at: start).end, checked: nil) == nil)
    var demo = PracticeAccount(name: "Offline", source: .demo, currency: "USD", startingBalance: 1000, shareFee: 0, contractFee: 0)
    demo.limits = pending.limits
    #expect(PracticeRecovery(account: demo, instrument: mes, until: start + 300, checked: nil) == nil)
    desk.recoverExits(account: a.id, instrument: mes, until: start + 180) { _,_,_,days in
        [bar(days == nil ? 65 : 60, 99)]
    }
    try await finish(desk)
    #expect(desk.selected?.positions["MES"]?.average == 99 && desk.selected?.limits?.isEmpty == true)
}
