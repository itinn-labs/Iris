import Testing
import Foundation
@testable import Iris

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_STUDY_BENCHMARK"] != nil))
@MainActor func studyBenchmark() async throws {
    let names = [
        "AAPL", "QQQ", "MSFT", "NVDA", "AMZN", "GOOG", "META", "SPY", "TSLA", "COST", "TSM", "AMD", "NFLX", "AVGO",
        "JPM", "DIS",
    ]
    let start = 1798641000
    var items = [Instrument](), candles = [[Candle]]()
    for name in names {
        let item = Instrument.find(name)!
        var demo = Demo(item, .five)
        items.append(item)
        candles.append(
            demo.history(at: Date(timeIntervalSince1970: Double(start + 78 * 300)), close: 115, minimumCount: 1100))
    }
    let engine = ScanEngine()
    var layout = ScanLayout()
    var rules = [SignalAlert.Kind.rsiHigh, .rsiLow, .priceEMA, .emaPair].map {
        SignalAlert(
            kind: $0, interval: .five, hours: .extended, indicators: Indicators(), strategy: .adaptive,
            preset: "Synthetic")
    }
    let custom = ProcessInfo.processInfo.environment["IRIS_STUDY_BENCHMARK"] == "custom"
    if custom {
        let demo = StudyInstance(source: Studies.confirmation)
        let ref = try #require(demo.references.first)
        layout.frame = .five
        layout.extra = [ref]
        layout.filters = [ScanFilter(field: .custom, frame: .five, test: .above, threshold: 1, reference: ref)]
        rules[0] = SignalAlert(
            kind: .custom, interval: .five, hours: .extended, indicators: Indicators(),
            strategy: .adaptive, preset: "Synthetic", reference: ref)
    }
    var matches = Set<String>(), maximumDelay = 0.0
    let heartbeat = Task { @MainActor in
        var last = Date.now, worst = 0.0
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
            let now = Date.now
            worst = max(worst, now.timeIntervalSince(last) - 0.01)
            last = now
        }
        return worst
    }
    var ids = Set<String>(), times = [Double]()
    let cpu = clock()
    for k in 0...78 {
        let t = Date.now
        let now = start + k * 300
        let samples = items.indices.map { i in
            let bars = Array(candles[i].prefix { $0.time < now })
            return ScanSample(
                item: items[i], request: i, source: .five, bars: bars, hours: [], price: bars.last!.close,
                previous: nil, status: "Demo", origin: .broker, now: Date(timeIntervalSince1970: Double(now)))
        }
        let rows = await engine.rows(samples, layout: layout)
        #expect(rows.count == 16)
        let triggers = await Task.detached { [rules] in
            samples.flatMap { sample in
                rules.enumerated().compactMap { j, rule -> String? in
                    let input = SignalInput(item: sample.item, bars: sample.bars, source: .five, end: now)
                    return rule.result(input) == nil ? nil : "\(sample.item.id)-\(j)-\(now)"
                }
            }
        }.value
        if custom {
            for row in rows where row.matches == true { matches.insert("\(row.item.id)-0-\(now)") }
        }
        for trigger in triggers { #expect(ids.insert(trigger).inserted) }
        times.append(Date.now.timeIntervalSince(t))
    }
    heartbeat.cancel()
    maximumDelay = await heartbeat.value
    if custom { #expect(matches == Set(ids.filter { $0.contains("-0-") })) } else { #expect(ids.count == 180) }
    print("SYNTHETIC first \(times[0]), 10ms heartbeat excess \(maximumDelay), custom matches \(matches.count)")
    times.sort()
    var info = rusage()
    getrusage(RUSAGE_SELF, &info)
    print(
        "SYNTHETIC 16 x 5 x 64 \(ids.count) signals, CPU \(Double(clock()-cpu)/Double(CLOCKS_PER_SEC)) seconds, peak \(info.ru_maxrss) bytes, cycle median/p95/max \(times[39]) \(times[75]) \(times[78])"
    )
}
