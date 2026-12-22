import Foundation
import Testing
@testable import Iris

private func unix(_ stamp: String) -> Int {
    Int(ISO8601DateFormatter().date(from: stamp)!.timeIntervalSince1970)
}

private func candle(_ stamp: Int, _ price: Double) -> Candle {
    Candle(time: stamp, open: price, high: price, low: price, close: price, volume: 1)
}

@Test func quarterlyLeadUsesChicagoOpenAndDailyTradingDate() {
    // Includes both DST offsets, a Thursday expiration in June and the December year change.
    for (time, old, new) in [
        ("2025-12-14T23:00:00Z", 202512, 202603), ("2026-03-15T22:00:00Z", 202603, 202606),
        ("2026-06-14T22:00:00Z", 202606, 202609), ("2026-09-13T22:00:00Z", 202609, 202612),
        ("2026-12-13T23:00:00Z", 202612, 202703)
    ] {
        let start = unix(time)
        for daily in [false, true] {
            let at = start + (daily ? 7 * 3600 : 0)
            let previous = MESRoll(at: at - 1, daily: daily)
            let next = MESRoll(at: at, daily: daily)
            #expect(previous.expiry == old && next.expiry == new)
            #expect(previous.end == at && next.start == at)
        }
    }
    #expect(MESRoll.symbol(202703) == "MESH27")
    #expect(MESRoll.symbol(202606) == "MESM26")
    #expect(MESRoll.symbol(202609) == "MESU26")
    #expect(MESRoll.symbol(202612) == "MESZ26")
    for quarter in MESQuarter.study {
        for day in quarter.days {
            #expect(String(MESRoll(at: day * 86400 + 12 * 3600).expiry) == quarter.expiry)
        }
    }
}

@Test @MainActor func continuousMESKeepsOnlyTheLeadAndPreservesRawGaps() async throws {
    for frame in Interval.allCases + ["7m", "65m", "1439m"].compactMap(Interval.init(rawValue:)) {
        var builder = BarBuilder(.catalog[0], frame, simulate: false)
        // Weekly and monthly charts consume IBKR trading dates at Chicago midnight.
        let daily = builder.source == .day
        let live = MESRoll(at: unix("2026-12-17T17:00:00Z"), daily: daily)
        let older = MESRoll(at: live.start - 1, daily: daily)
        let last = live.start - (daily ? 3 * 86400 : 2 * 86400 + 3600 + builder.source.seconds)
        let input = live.slice([candle(last, 999), candle(live.start, 115), candle(live.end, 999)])
        let page = try await MESRoll.older(before: live.start, interval: builder.source) { expiry, before in
            #expect(expiry == 202612 && before == live.start)
            return [candle(older.start - 1, 999), candle(last, 100), candle(live.start, 999)]
        }
        let bars = builder.history(page + input).candles
        if frame == .month {
            #expect(bars == [Candle(time: unix("2026-12-01T06:00:00Z"), open: 100, high: 115, low: 100,
                                    close: 115, volume: 2, mesExpiry: 202703)])
            #expect(bars.first?.openingExpiry(frame) == 202612)
            let contract = BrokerListing(contractID: 1, symbol: "MES", local: "MESH7", kind: "FUT", currency: "USD",
                                         venue: "CME", expiry: "202703")
            func fillIndex(at time: Int) -> Int? {
                BrokerFill(contract: contract, time: time, reported: "Fixture", side: "BOT", exchange: "CME",
                           quantity: 1, price: 115, fee: nil, feeCurrency: "USD")
                    .index(in: bars, instrument: .catalog[0], interval: .month)
            }
            #expect(fillIndex(at: last + 3600) == nil)
            #expect(fillIndex(at: live.start + 3600) == 0)
            continue
        }
        if frame == .week {
            #expect(bars.map(\.time) == [unix("2026-12-07T06:00:00Z"), unix("2026-12-14T06:00:00Z")])
        }
        #expect(bars.map(\.mesExpiry) == [202612, 202703])
        #expect(bars.map(\.close) == [100, 115])
        #expect(bars.map(\.volume) == [1, 1])
    }
}

@Test @MainActor func continuousMESHandlesALateOpeningTradeAndMissingHistory() async throws {
    let open = unix("2026-12-13T23:00:00Z")
    var calls: [Int] = []
    let page = try await MESRoll.older(before: open + 60, interval: .minute) { expiry, before in
        calls.append(expiry)
        if expiry == 202703 { return [candle(open - 3600, 999), candle(before, 105)] }
        #expect(before == open)
        return [candle(open - 3 * 86400, 101)]
    }
    #expect(calls == [202703, 202612])
    #expect(page.map(\.close) == [101])
    let none = try await MESRoll.older(before: open, interval: .hour) { expiry, _ in
        #expect(expiry == 202612)
        return []
    }
    #expect(none.isEmpty)
}

@Test @MainActor func continuousMESReloadAndCacheTraverseMultipleYears() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = HistoryCache(directory: directory)
    var requests: [Int] = []
    let key = HistorySource.Key(provider: "test", listing: "MES", contract: "lead", interval: .day)
    let history = HistorySource(key: key) { first in
        try await MESRoll.older(before: first.time, interval: .day) { expiry, before in
            requests.append(expiry)
            let quarter = MESRoll(at: before - 1, daily: true)
            return [candle(quarter.start, 100), candle(quarter.end, 999)]
        }
    }
    let oldest = unix("2023-09-11T05:00:00Z")
    let latest = candle(unix("2026-12-14T06:00:00Z"), 104)
    let loaded = try await history.reload(from: oldest, before: latest, cache: cache)
    #expect(loaded.count == 13 && requests.count == 13)
    #expect(loaded.first?.time == oldest && loaded.last?.mesExpiry == 202612)
    #expect(zip(loaded, loaded.dropFirst()).allSatisfy { $0.time < $1.time })
    var first = latest
    for bar in loaded.reversed() {
        let cached = try await history.page(before: first, cache: cache)
        #expect(cached == [bar])
        first = bar
    }
    #expect(requests.count == 13)
}
