import Foundation

enum ScanField: String, Codable, CaseIterable {
    case price = "Price", change = "Change", day = "1D %", hour = "1h %", week = "1W %", month = "1M %"
    case volume = "Volume", relative = "Rel vol", rsi = "RSI", ema = "EMA %", vwap = "VWAP %"
    case atr = "ATR", hull = "Hull", wave = "WaveTrend", cross = "WT cross", signal = "Last setup"
    case custom = "Indicator"
    case trend = "Trend", up = "Aligned ↑", down = "Aligned ↓"
    var directional: Bool { self == .hull || self == .wave || self == .cross || self == .trend }
    var study: Bool { [.custom, .relative, .rsi, .ema, .vwap, .atr, .hull, .wave, .cross, .trend].contains(self) }
    var percent: Bool { [.day, .hour, .week, .month, .ema, .vwap].contains(self) }
}

struct ScanFilter: Codable, Equatable, Identifiable {
    enum Test: String, CaseIterable, Codable {
        case above = "≥", below = "≤", equal = "=", magnitude = "Absolute ≥", outside = "Outside"
    }
    var id = UUID()
    var field: ScanField = .day
    var frame: Interval = .fifteen
    var test: Test = .magnitude
    var threshold = 2.0
    var upper = 70.0
    var reference: StudyReference?

    static var reversals: [ScanFilter] {
        [ScanFilter(field: .rsi, test: .outside, threshold: 30),
         ScanFilter(field: .cross, test: .magnitude, threshold: 1),
         ScanFilter(field: .ema, test: .magnitude, threshold: 1)]
    }

    func passes(_ value: Double) -> Bool {
        switch test {
        case .above: value >= threshold
        case .below: value <= threshold
        case .equal: value == threshold
        case .magnitude: abs(value) >= threshold
        case .outside: value < threshold || value > upper
        }
    }

    var description: String {
        let metric = reference?.detail ?? field.rawValue
        let prefix = field.study ? frame.rawValue + " " : ""
        if test == .outside { return "\(prefix)\(metric) outside \(threshold.formatted())–\(upper.formatted())" }
        if test == .magnitude && field.directional { return prefix + field.rawValue + " · Either direction" }
        let value = field.directional ? Self.direction(threshold, field) : threshold.formatted(.number.precision(.fractionLength(0...5)))
        return "\(prefix)\(metric) \(test.rawValue) \(value)"
    }

    static func direction(_ value: Double, _ field: ScanField) -> String {
        if field == .wave { return value > 0 ? "Bullish" : value < 0 ? "Bearish" : "No setup" }
        if field == .cross { return value > 0 ? "Bullish" : value < 0 ? "Bearish" : "No cross" }
        return value > 0 ? "Rising" : value < 0 ? "Falling" : "Neutral"
    }
}

struct ScanLayout: Codable, Equatable {
    enum Trend: String, CaseIterable, Codable {
        case ema = "Price vs EMA", hull = "Hull slope", both = "EMA + Hull"
    }
    static let available: [Interval] = [.five, .fifteen, .thirty, .hour, .fourHours, .day]
    var frame = Interval.fifteen
    var frames: [Interval] = [.five, .fifteen, .hour, .fourHours, .day]
    var trend = Trend.both
    var emaLength = 55
    var hullLength = 56
    var fields: [ScanField] = [.price, .day, .rsi, .ema, .hull, .wave, .trend, .up]
    var widths = [String: Double]()
    var sort: String?
    var ascending = false
    var filters = [ScanFilter]()
    var any = false
    var extra: [StudyReference]?
    var references: [StudyReference] { (extra ?? []) + filters.compactMap(\.reference) }

    var columns: [ScanColumn] {
        fields.flatMap { field in
            (field == .trend ? frames : [frame]).map { ScanColumn(field: field, frame: $0) }
        } + (extra ?? []).map { ScanColumn(field: .custom, frame: frame, reference: $0) }
    }
    var intervals: Set<Interval> {
        Set(frames + [frame] + filters.filter { $0.field.study }.map(\.frame))
    }
    var needsLongHistory: Bool {
        intervals.contains(where: { $0.minutes >= 60 }) ||
            (fields + filters.map(\.field)).contains { $0 == .week || $0 == .month }
    }
    func ordered(_ rows: [ScanRow]) -> [ScanRow] {
        if sort == "symbol" { return rows.sorted { ascending ? $0.id < $1.id : $0.id > $1.id } }
        guard let column = columns.first(where: { $0.id == sort }) else { return rows }
        return rows.sorted { a, b in
            guard let x = a.value(column.field, column.frame, column.reference) else { return false }
            guard let y = b.value(column.field, column.frame, column.reference) else { return true }
            return ascending ? x < y : x > y
        }
    }
}

extension MarketStore {
    // The overlap has to reach the live page. A recent but disjoint
    // preview would silently skip candles in every longer study.
    func cachedScanHours(at now: Date) async -> [Candle]? {
        guard let source = historySource?.key, let boundary = series.candles.first?.time else { return nil }
        let key = HistorySource.Key(provider: source.provider, listing: source.listing,
                                    contract: source.contract, interval: .hour)
        guard let bars = await historyCache.read(key, before: boundary),
              let first = bars.first, first.time <= Int(now.timeIntervalSince1970) - 100 * 86400 else { return nil }
        return bars
    }
}

struct ScanColumn: Identifiable {
    let field: ScanField
    let frame: Interval
    var reference: StudyReference?
    var id: String { reference?.id ?? (field == .trend ? "trend-" + frame.rawValue : field.rawValue) }
    var title: String { reference?.title ?? (field == .trend ? frame.rawValue : field.rawValue) }
}

struct ScanSpec: Codable, Equatable {
    var list: UUID?
    var symbols = [String]()
    var layout = ScanLayout()
    var notifyEntry = false
    var notifyTrend = false
    var badge = false
    var overview = false
    var monitor: Bool { notifyEntry || notifyTrend || badge }
}

struct ScanPreset: Identifiable, Codable {
    var id = UUID()
    var name: String
    var layout: ScanLayout
}

struct ScanSample: Sendable {
    let item: Instrument
    let request: Int
    let source: Interval
    let bars: [Candle]
    let hours: [Candle]
    let price: Double?
    let previous: Double?
    let status: String
    let origin: AlertQuote.Source?
    let now: Date
    var demo: Bool { origin == .demo }

    func builder(_ frame: Interval, from input: Interval? = nil) -> BarBuilder {
        var result = BarBuilder(item, frame, simulate: false, historySource: input ?? source)
        result.nativeExtended = !demo || item.isFuture || item.isForex
        return result
    }
}

struct ScanRow: Identifiable, Equatable {
    let item: Instrument
    var id: String { item.id }
    var status: String
    var origin: AlertQuote.Source?
    var values = [ScanField: Double]()
    var studies = [Interval: [ScanField: Double]]()
    var candles = [Interval: Int]()
    var alignment: [Int]?
    var matches: Bool?
    var reason = ""
    var request = 0
    var review = [Interval: [Candle]]()
    var warmed = false
    var chart = [Candle]()

    var custom = [Interval: [String: Double]]()

    func value(_ field: ScanField, _ frame: Interval, _ reference: StudyReference? = nil) -> Double? {
        if let reference { return custom[frame]?[reference.id] }
        return field.study || field == .signal ? studies[frame]?[field] : values[field]
    }

    mutating func evaluate(_ layout: ScanLayout) {
        matches = nil
        alignment = nil
        values[.up] = nil
        values[.down] = nil
        let votes = layout.frames.compactMap { studies[$0]?[.trend].map(Int.init) }
        if votes.count == layout.frames.count && !votes.isEmpty {
            alignment = votes
            values[.up] = Double(votes.filter { $0 > 0 }.count)
            values[.down] = Double(votes.filter { $0 < 0 }.count)
        }
        guard origin != nil, values[.price] != nil else { reason = status; return }
        var passed = [String]()
        for rule in layout.filters {
            guard let value = value(rule.field, rule.frame, rule.reference) else {
                reason = "Missing " + rule.description
                return
            }
            if rule.passes(value) { passed.append(rule.description) }
        }
        matches = layout.filters.isEmpty || (layout.any ? !passed.isEmpty : passed.count == layout.filters.count)
        reason = layout.filters.isEmpty ? "All fresh readings" : matches == true ? passed.joined(separator: " · ") : "Outside filters"
    }
}

// One worker shares closed-candle calculations between table, smart lists and alerts.
// A changing quote never invalidates the studies until a new component closes.
actor ScanEngine {
    private struct Key: Hashable {
        let request: Int
        let frame: Interval
        let ema, hull: Int
        let method: ScanLayout.Trend
    }
    private struct Snapshot {
        let origin: AlertQuote.Source?
        let first: Int?
        let count: Int
        let last: Candle?
        let history: Int?
        let refs: [StudyReference]
        let custom: [String: Double]
        let components: ArraySlice<Candle>
        let older: [Candle]
        let metrics: [ScanField: Double]
        let bars: [Candle]
    }
    private var cache = [Key: Snapshot]()
    private var simulated = [Int: [Candle]]()
    private(set) var calculations = 0

    func retain(_ ids: Set<Int>) {
        cache = cache.filter { ids.contains($0.key.request) }
        simulated = simulated.filter { ids.contains($0.key) }
    }

    func rows(_ samples: [ScanSample], layout: ScanLayout) -> [ScanRow] {
        cache = cache.filter { $0.key.ema == layout.emaLength && $0.key.hull == layout.hullLength && $0.key.method == layout.trend }
        var result = [ScanRow]()
        for sample in samples {
            if Task.isCancelled { break }
            result.append(row(sample, layout))
        }
        return result
    }

    private func row(_ sample: ScanSample, _ layout: ScanLayout) -> ScanRow {
        let item = sample.item
        var row = ScanRow(item: item, status: sample.status, origin: sample.origin)
        row.request = sample.request
        row.values[.price] = sample.price
        if let price = sample.price, let previous = sample.previous { row.values[.change] = price - previous }
        row.values[.day] = Self.distance(sample.price, sample.previous)
        let all = sample.bars
        guard let latest = all.last else {
            row.origin = nil
            row.reason = "Waiting for candles"
            return row
        }
        let day = item.historyDay(latest.time)
        if !item.isForex {
            row.values[.volume] = all.reversed().prefix { item.historyDay($0.time) == day }.reduce(0) { $0 + $1.volume }
        }
        let clock = Int(sample.now.timeIntervalSince1970)
        let calendar = BarBuilder(item, sample.source, simulate: false)
        var closed = all[...]
        while let last = closed.last, calendar.closeTime(for: last.time, hours: .extended, demo: sample.demo) > clock {
            closed = closed.dropLast()
        }
        if sample.source.isIntraday && sample.source.minutes <= 60 {
            let since = clock - 3600
            if let prior = closed.last(where: { $0.time + sample.source.seconds <= since }),
               since - prior.time < sample.source.seconds * 2 {
                row.values[.hour] = Self.distance(sample.price, prior.close)
            }
        }
        var history = sample.hours
        if sample.demo && (layout.needsLongHistory || layout.intervals.contains(.hour)) {
            if simulated[sample.request] == nil, let first = all.first {
                var demo = Demo(item, .hour)
                simulated[sample.request] = demo.history(at: Date(timeIntervalSince1970: Double(first.time)),
                                                        close: first.open, minimumCount: 2200, before: true)
            }
            history = simulated[sample.request] ?? []
        }
        var frames = layout.intervals
        row.warmed = !history.isEmpty
        if layout.needsLongHistory { frames.insert(.day) }
        for frame in frames where sample.source.minutes <= frame.minutes &&
            (!frame.isIntraday || frame.minutes.isMultiple(of: sample.source.minutes)) {
            let key = Key(request: sample.request, frame: frame, ema: layout.emaLength, hull: layout.hullLength, method: layout.trend)
            let long = frame.minutes >= 60 ? history : []
            let refs = (frame == layout.frame ? layout.extra ?? [] : []) +
                layout.filters.filter { $0.frame == frame }.compactMap(\.reference)
            let snapshot: Snapshot
            if let old = cache[key], old.origin == sample.origin, old.first == closed.first?.time, old.count == closed.count,
               old.last == closed.last, old.history == long.last?.time, old.refs == refs,
               refs.isEmpty || (old.components == closed && old.older == long && !refs.contains(where: \.withdrawn)) {
                snapshot = old
            } else {
                let bars = Self.aggregate(closed, sample, long, frame, full: !refs.isEmpty)
                let metrics = Self.study(Array(bars.suffix(700)), sample, frame, layout)
                var values = [String: Double]()
                if !refs.isEmpty, sample.origin != nil, let end = bars.last,
                   (end.coveredUntil ?? Int.max) >= sample.builder(frame).closeTime(for: end.time, hours: .extended, demo: sample.demo) {
                    let chart = SessionBars(bars, instrument: item, interval: frame, hours: .extended)
                    for ref in refs where !Task.isCancelled {
                        let hours = ref.instance.session.hours(on: .extended)
                        let source = chart.bars(hours)
                        guard source.last?.time == end.time else { continue }
                        values[ref.id] = StudyEngine.run(ref.instance, bars: source, item: item, frame: frame,
                                                         hours: hours).latest(ref.output)
                    }
                }
                snapshot = Snapshot(origin: sample.origin, first: closed.first?.time, count: closed.count, last: closed.last,
                                    history: long.last?.time, refs: refs, custom: values,
                                    components: refs.isEmpty ? [] : closed, older: refs.isEmpty ? [] : long, metrics: metrics, bars: Array(bars.suffix(80)))
                cache[key] = snapshot
                calculations += 1
            }
            row.custom[frame] = snapshot.custom
            row.studies[frame] = snapshot.metrics
            row.candles[frame] = snapshot.bars.last?.time
            if sample.demo { row.review[frame] = snapshot.bars }
            if frame == layout.frame {
                row.chart = snapshot.bars
                // Keep the live tail visible without letting it into a closed-candle rule.
                if snapshot.bars.last?.time != latest.time {
                    var partial = sample.builder(frame)
                    let limit = frame.minutes / sample.source.minutes + 2
                    if let tail = partial.history(Array(all.suffix(limit))).candles.last,
                       tail.time > (snapshot.bars.last?.time ?? 0),
                       partial.closeTime(for: tail.time, hours: .extended, demo: sample.demo) > clock {
                        row.chart.append(tail)
                    }
                }
                if sample.demo { row.review[frame] = row.chart }
            }
            if frame == .day {
                let days = snapshot.bars.filter { item.historyDay($0.time) < day }
                for (n, field) in [(5, ScanField.week), (21, .month)] where days.count >= n {
                    row.values[field] = Self.distance(sample.price, days[days.count - n].close)
                }
            }
        }
        row.evaluate(layout)
        return row
    }

    static func distance(_ value: Double?, _ base: Double?) -> Double? {
        guard let value, let base, base > 0 else { return nil }
        return (value - base) / base * 100
    }

    static func aggregate(_ closed: ArraySlice<Candle>, _ input: ScanSample, _ history: [Candle], _ frame: Interval, full: Bool = false) -> [Candle] {
        guard let first = closed.first else { return [] }
        if frame == input.source && history.isEmpty { return full ? Array(closed) : Array(closed.suffix(700)) }
        var builder = input.builder(frame)
        var bars = builder.history(Array(closed)).candles
        if let end = bars.last {
            let cutoff = builder.closeTime(for: end.time, hours: .extended, demo: input.demo)
            if cutoff > Int(input.now.timeIntervalSince1970) { bars.removeLast() }
        }
        if let end = bars.last, let covered = end.coveredUntil,
           covered < builder.closeTime(for: end.time, hours: .extended, demo: input.demo) {
            // Do not fall back to an older setup when the newest closed bucket has a gap.
            return []
        }
        // Earlier hours extend the warm-up only. Never count the overlap twice.
        if !history.isEmpty, let boundary = bars.first?.time ?? closed.first?.time {
            var older = input.builder(frame, from: .hour)
            let prefix = older.history(history.filter { $0.time + 3600 <= boundary }).candles
            bars = prefix.filter { older.closeTime(for: $0.time, hours: .extended, demo: input.demo) <= boundary } + bars
        }
        if history.isEmpty, let bar = bars.first, bar.time < first.time { bars.removeFirst() }
        return full ? bars : Array(bars.suffix(700))
    }

    static func study(_ bars: [Candle], _ input: ScanSample, _ frame: Interval, _ layout: ScanLayout) -> [ScanField: Double] {
        guard let last = bars.last else { return [:] }
        var result = [ScanField: Double]()
        let ema = StudyEngine.average(MovingAverage(id: 1, kind: .ema, length: layout.emaLength, color: 0), bars)
        if bars.count >= layout.emaLength { result[.ema] = distance(last.close, ema.last ?? nil) }
        let hull = HullSettings(length: layout.hullLength).calculate(bars)
        func sign(_ value: Double) -> Double { value == 0 ? 0 : value > 0 ? 1 : -1 }
        if hull.count >= 2, let current = hull[hull.count-1], let prior = hull[hull.count-2] {
            result[.hull] = sign(current - prior)
        }
        let side = result[.ema].map(sign)
        switch layout.trend {
        case .ema: result[.trend] = side
        case .hull: result[.trend] = result[.hull]
        case .both:
            if let side, let slope = result[.hull] { result[.trend] = side == slope ? side : 0 }
        }
        if bars.count >= 15 {
            result[.rsi] = StudyEngine.rsi(RSISettings(), bars).last??.value
            result[.atr] = StrategyExits.adaptive.atr(bars).last
        }
        if !input.item.isForex {
            if bars.count >= 21 {
                let mean = bars.dropLast().suffix(20).reduce(0) { $0 + $1.volume } / 20
                if mean > 0 { result[.relative] = last.volume / mean }
            }
            if frame.isIntraday {
                let periods = TradingPeriods(bars, instrument: input.item, interval: frame)
                let vwap = PriceLine.vwap(bars, periods: periods, color: 0)
                result[.vwap] = distance(last.close, vwap.values.last ?? nil)
            }
        }
        if bars.count >= 34 {
            let points = WaveTrend.indicatorDefaults.calculate(bars, instrument: input.item, interval: frame,
                                                              hours: .extended, now: input.now)
            if let point = points.last ?? nil {
                result[.wave] = point.setup ? Double(point.cross) : 0
                result[.cross] = Double(point.cross)
            }
            if let i = points.lastIndex(where: { $0?.setup == true }) { result[.signal] = Double(bars[i].time) }
        }
        return result
    }
}

extension Workspace {
    // Seed on first observation and after a gap. A reconnect is not a new entry.
    func scanEvents(_ rows: [ScanRow], at now: Date) -> [AlertHit] {
        guard let scan, scan.notifyTrend || scan.notifyEntry else { return [] }
        var events = [AlertHit]()
        for row in rows {
            let previous = scanBaseline.updateValue(row, forKey: row.id)
            guard let previous, previous.request == row.request, previous.warmed == row.warmed,
                  let source = row.origin, source == previous.origin,
                  let price = row.values[.price] else { continue }
            var reasons = [String]()
            var frame = scan.layout.frame
            var priceEvent = false
            if scan.notifyEntry, !scan.layout.filters.isEmpty, previous.matches == false, row.matches == true {
                reasons.append("Entered · " + row.reason)
                if let rule = scan.layout.filters.first(where: { rule in
                    guard let prior = previous.value(rule.field, rule.frame, rule.reference), let next = row.value(rule.field, rule.frame, rule.reference) else { return false }
                    return !rule.passes(prior) && rule.passes(next)
                }) {
                    if rule.field.study { frame = rule.frame }
                    else { priceEvent = rule.field != .up && rule.field != .down }
                }
            }
            if !priceEvent, let prior = previous.alignment, let next = row.alignment,
               let index = next.indices.first(where: { prior[$0] != next[$0] }),
               reasons.isEmpty || scan.layout.filters.contains(where: { $0.field == .up || $0.field == .down }) {
                frame = scan.layout.frames[index]
            }
            if scan.notifyTrend, let prior = previous.alignment, let next = row.alignment, prior != next {
                let votes = zip(scan.layout.frames, next).map { frame, vote in
                    frame.rawValue + (vote > 0 ? " ↑" : vote < 0 ? " ↓" : " →")
                }
                reasons.append(scan.layout.trend.rawValue + " · " + votes.joined(separator: "  "))
            }
            guard !reasons.isEmpty else { continue }
            let target = priceEvent ? row.chart.last?.time : row.candles[frame]
            let rule = AlertRule(symbol: row.id, source: source, threshold: price, priceInterval: frame)
            events.append(AlertHit(rule: rule, price: price, change: row.values[.day], time: now,
                                   event: reasons.joined(separator: " · "), candleStart: target ?? row.candles[frame],
                                   demoBars: source == .demo ? row.review[frame] : nil, scanName: name))
        }
        return events
    }
}

extension StudioModel {
    // A template creates ordinary, independently manageable rules. Never
    // silently transfer an alert from simulated data to a live provider.
    func templateRules(_ template: AlertRule, list: Watchlist) -> [AlertRule] {
        list.symbols.compactMap { symbol in
            guard let item = Instrument.find(symbol), alertSource(for: item) == template.source else { return nil }
            let rule = AlertRule(symbol: symbol, source: template.source, metric: template.metric,
                                 upward: template.upward, threshold: template.threshold, repeating: template.repeating,
                                 signal: template.signal, priceInterval: template.priceInterval, expiresAt: template.expiresAt)
            guard rule.valid, !alerts.rules.contains(where: {
                $0.enabled && $0.symbol == symbol && $0.source == rule.source && $0.metric == rule.metric &&
                    $0.condition == rule.condition && $0.signal == rule.signal
            }) else { return nil }
            return rule
        }
    }
}
