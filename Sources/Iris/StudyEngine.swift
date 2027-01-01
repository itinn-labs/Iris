import Foundation
import os

struct StudyInstance: Codable, Equatable, Identifiable {
    var id = UUID()
    var source: String
    var parameters = [String: Double]()
    var colors = [String: Int]()
    var hidden = Set<String>()
    var enabled = true
    var managed = false
    var session = SessionChoice.chart
    var placement: StudyProgram.Placement?
    var priceSource: PriceSource?
    var dashed: Set<String>?
    var visibility: Interval?
    var program: StudyProgram? { try? StudyProgram.compile(source) }
    var name: String { program?.title ?? "Invalid indicator" }
    var title: String {
        guard let program else { return "Invalid indicator" }
        if isRSI { return "RSI \(rsiSettings.length) · EMA \(rsiSettings.emaLength)" }
        return ([program.title] + program.inputs.map { (parameters[$0.id] ?? $0.initial).formatted() }).joined(
            separator: " ")
    }

    func color(_ key: String, at index: Int, dark: Bool = false) -> Int {
        if let color = colors[key] { return color }
        if isRSI { return RSISettings.color(key, dark: dark) }
        let palette = [0x7e57c2, 0xff9800, 0x2962ff, 0x00977f, 0xe1495b]
        return palette[index % palette.count]
    }

    var references: [StudyReference] {
        (program?.outputs ?? []).map { StudyReference(instance: self, output: $0.id) }
    }
}

struct StudyReference: Codable, Equatable, Identifiable {
    var instance: StudyInstance
    var output: String
    var id: String { instance.id.uuidString + "." + output }
    var title: String { "\(instance.title) · \(output)" }
    var kind: StudyProgram.Kind? { instance.program?.outputs.first { $0.id == output }?.kind }
    var detail: String {
        "\(title) · v\(instance.program?.version ?? 0) · \(instance.session.hours(on: .extended).rawValue)"
    }
    var withdrawn: Bool { instance.managed && StudyEngine.withdrawn.withLock { $0.contains(instance.source) } }
    var signal: Bool { [.flag, .event, .marker].contains(kind) }
}

struct StudyResult: Sendable {
    var values = [String: [Double?]]()
    var error: String?
    func latest(_ name: String) -> Double? { values[name]?.last ?? nil }
}

// Every backend works on a snapshot. No UI, storage or account references cross this interface.
protocol StudyBackend {
    func run(
        _ bars: [Candle], _ item: Instrument, _ frame: Interval, _ hours: TradingHours,
        _ confirmed: Bool
    ) throws -> StudyResult
}

enum StudyEngine {
    // Match actual inputs, including past corrections. Session and timeframe affect bucket boundaries.
    private struct Entry {
        let source: String
        let parameters: [String: Double]
        let priceSource: PriceSource?
        let instrument: String
        let frame: Interval
        let hours: TradingHours
        let bars: [Candle]
        let confirmed: Bool
        let result: StudyResult
        let cost: Int
    }
    static let withdrawn = OSAllocatedUnfairLock(initialState: Set<String>())
    private static let cache = OSAllocatedUnfairLock(initialState: [Entry]())

    static func run(
        _ instance: StudyInstance, bars: [Candle], item: Instrument, frame: Interval,
        hours: TradingHours = .extended, confirmed: Bool = true
    ) -> StudyResult {
        if instance.managed && withdrawn.withLock({ $0.contains(instance.source) }) {
            return StudyResult(error: "The publisher withdrew this version. Choose another version.")
        }
        guard !bars.isEmpty else { return StudyResult() }
        if let hit = cache.withLock({ entries in
            entries.last {
                $0.frame == frame && $0.instrument == item.id && $0.hours == hours && $0.confirmed == confirmed
                    && $0.source == instance.source && $0.parameters == instance.parameters
                    && $0.priceSource == instance.priceSource && $0.bars.count == bars.count
                    && $0.bars.last == bars.last && $0.bars == bars
            }?.result
        }) {
            return hit
        }
        let result: StudyResult
        do {
            let program = try StudyProgram.compile(instance.source)
            let runtime: any StudyBackend = try Evaluation(program, instance.parameters)
            if let source = instance.priceSource, source != .close {
                var selected = bars
                for index in bars.indices { selected[index].close = source.value(bars[index]) }
                result = try runtime.run(selected, item, frame, hours, confirmed)
            } else {
                result = try runtime.run(bars, item, frame, hours, confirmed)
            }
        } catch {
            if Task.isCancelled { return StudyResult(error: error.localizedDescription) }
            result = StudyResult(error: error.localizedDescription)
        }
        let cost = bars.count * (80 + result.values.count * 16)
        guard !Task.isCancelled else { return StudyResult(error: "Cancelled") }
        if cost <= 8_000_000 {
            cache.withLock { entries in
                entries.append(
                    Entry(
                        source: instance.source, parameters: instance.parameters, priceSource: instance.priceSource,
                        instrument: item.id,
                        frame: frame, hours: hours, bars: bars, confirmed: confirmed, result: result, cost: cost))
                while entries.count > 96 || entries.reduce(0, { $0 + $1.cost }) > 24_000_000 { entries.removeFirst() }
            }
        }
        return result
    }

    // One interpreter per calculation. Only immutable completed arrays enter the shared cache.
    private final class Evaluation: StudyBackend {
        typealias Expr = StudyProgram.Expr
        let program: StudyProgram
        var constants = [String: Double]()
        var series = [String: [Double]]()
        var budget = 6_000_000
        var line = 1
        var prior = Double.nan
        var loop = 0, accumulator = 0.0
        var locals = [String: Double]()
        var temporary = 0

        init(_ program: StudyProgram, _ settings: [String: Double]) throws {
            self.program = program
            for field in program.inputs {
                let x = settings[field.id] ?? field.initial
                guard field.contains(x) else { throw StudyError("Invalid value for \(field.id).") }
                constants[field.id] = x
            }
        }

        func fail(_ message: String) -> StudyError { StudyError("Line \(line) · \(message)") }

        func spend(_ n: Int = 1) throws {
            budget -= n
            if budget < 0 { throw fail("Calculation limit reached. Reduce the lookback or simplify this expression.") }
            if Task.isCancelled { throw CancellationError() }
        }

        func load(_ bars: [Candle], _ item: Instrument) {
            series = [
                "open": bars.map(\.open), "high": bars.map(\.high), "low": bars.map(\.low),
                "close": bars.map(\.close), "time": bars.map { Double($0.time) },
                "volume": bars.map { item.isForex ? .nan : $0.volume },
            ]
            series["tr"] = bars.indices.map { i in
                let b = bars[i]
                let last = i > 0 ? bars[i - 1].close : b.open
                return max(last, b.high) - min(last, b.low)
            }
            if program.steps.contains(where: { $0.expression.uses("newSession") }) {
                var starts = [Double](repeating: 0, count: bars.count)
                for period in TradingPeriods(bars, instrument: item, interval: .minute).periods {
                    starts[period.first] = 1
                }
                series["newSession"] = starts
            }
        }

        func run(
            _ bars: [Candle], _ item: Instrument, _ frame: Interval,
            _ hours: TradingHours, _ confirmed: Bool
        ) throws -> StudyResult {
            guard bars.count <= 100_000, bars.count * (program.steps.count + 8) <= 2_500_000 else {
                throw fail("Too many candles for this indicator.")
            }
            try spend(bars.count)
            load(bars, item)
            var output = StudyResult()
            for step in program.steps {
                line = step.line
                let values: [Double]
                if let minutes = step.minutes {
                    values = try higher(minutes, step.expression, bars, item, frame, hours, confirmed)
                } else {
                    values = try calculate(step.expression, bars)
                }
                series[step.id] = values
                if step.kind != .series && step.kind != .higher {
                    output.values[step.id] = values.map { v in
                        guard v.isFinite else { return nil }
                        return step.signal ? (v != 0 ? 1 : 0) : v
                    }
                }
            }
            return output
        }

        func higher(
            _ minutes: Int, _ expr: Expr, _ bars: [Candle], _ item: Instrument,
            _ frame: Interval, _ hours: TradingHours, _ confirmed: Bool
        ) throws -> [Double] {
            guard frame.isIntraday, minutes >= frame.minutes, minutes.isMultiple(of: frame.minutes),
                let target = Interval(rawValue: minutes == 1440 ? "1D" : "\(minutes)m")
            else {
                throw fail("Use a chart interval that divides \(minutes) minutes.")
            }
            try spend(bars.count * 8)
            var builder = BarBuilder(
                item, target, simulate: false, historySource: frame, sessionAligned: hours == .regular)
            builder.nativeExtended = hours == .extended
            let groups = builder.history(bars).candles
            let ends = groups.map { builder.closeTime(for: $0.time, hours: hours, demo: false) }
            // Never seed recursive calculations with a partial first hour or a bucket with missing components.
            var complete = [Candle]()
            var positions = [Int?](repeating: nil, count: groups.count)
            for i in groups.indices {
                let group = groups[i]
                if (target.isIntraday && group.time < bars[0].time) || (group.coveredUntil ?? ends[i]) < ends[i] {
                    continue
                }
                positions[i] = complete.count
                complete.append(group)
            }
            guard !complete.isEmpty else { return Array(repeating: .nan, count: bars.count) }
            let saved = series
            defer { series = saved }
            load(complete, item)
            let values = try calculate(expr, complete)
            let base = BarBuilder(item, frame, simulate: false)
            var next = 0
            return bars.indices.map { index in
                let bar = bars[index]
                let until =
                    index == bars.count - 1 && !confirmed
                    ? bar.time
                    : min(bar.coveredUntil ?? Int.max, base.closeTime(for: bar.time, hours: hours, demo: false))
                while next < ends.count, ends[next] <= until { next += 1 }
                guard next > 0, let position = positions[next - 1] else { return .nan }
                return values[position]
            }
        }

        func calculate(_ expression: Expr, _ bars: [Candle]) throws -> [Double] {
            let prepared = try prepare(expression, bars)
            var result = [Double]()
            result.reserveCapacity(bars.count)
            prior = .nan
            for index in bars.indices {
                let value = try evaluate(prepared, index, 0)
                prior = value.isFinite && abs(value) < 1e15 ? value : .nan
                result.append(prior)
            }
            return result
        }

        // Rolling computations operate on entire arrays once, even in a conditional branch.
        func prepare(_ expression: Expr, _ bars: [Candle]) throws -> Expr {
            guard case .call(let op, let args) = expression else {
                if case .lag(let key, let index) = expression { return .lag(key, try prepare(index, bars)) }
                return expression
            }
            guard ["ema", "sma", "rsi", "rma"].contains(op) else {
                return .call(op, try args.map { try prepare($0, bars) })
            }
            let length = try integer(evaluate(args[1], 0, 0))
            guard case .variable(let key) = args[0], let input = series[key] else {
                throw fail("\(op) needs a named series. Assign the expression to a series first.")
            }
            try spend(bars.count * 3)
            guard temporary < 32 else { throw fail("Too many rolling calculations.") }
            var output = [Double](repeating: .nan, count: input.count)
            var start = 0
            while start < input.count {
                if !input[start].isFinite {
                    start += 1
                    continue
                }
                var end = start + 1
                while end < input.count && input[end].isFinite { end += 1 }
                if op == "rma" {
                    var value = 0.0
                    for i in start..<end {
                        if i - start < length {
                            value += input[i] / Double(length)
                        } else {
                            value += (input[i] - value) / Double(length)
                        }
                        if i - start + 1 >= length { output[i] = value }
                    }
                } else {
                    let source =
                        key == "close" && start == 0 && end == bars.count
                        ? bars
                        : (start..<end).map { i in
                            var b = bars[i]
                            b.close = input[i]
                            return b
                        }
                    if op == "rsi" {
                        let points = StudyEngine.rsi(RSISettings(length: length), source)
                        for i in points.indices { output[start + i] = points[i]?.value ?? .nan }
                    } else {
                        let ma = MovingAverage(id: 0, kind: op == "ema" ? .ema : .sma, length: length, color: 0)
                        let points = StudyEngine.average(ma, source)
                        for i in points.indices { output[start + i] = points[i] ?? .nan }
                    }
                }
                start = end
            }
            temporary += 1
            let name = "$\(temporary)"
            series[name] = output
            return .variable(name)
        }

        func integer(_ value: Double, minimum: Int = 1) throws -> Int {
            guard value >= Double(minimum), value <= 10000, value == value.rounded() else {
                throw fail("Expected a whole number from \(minimum) to 10,000.")
            }
            return Int(value)
        }

        func evaluate(_ expression: Expr, _ index: Int, _ depth: Int) throws -> Double {
            try spend()
            guard depth < 64 else { throw fail("Expression is too deep.") }
            guard index >= 0 else { return .nan }
            switch expression {
            case .number(let value): return value
            case .variable(let key):
                if key == "index" { return Double(index) }
                if key == "prev" { return prior }
                if key == "i" { return Double(loop) }
                if key == "acc" { return accumulator }
                if let v = locals[key] ?? constants[key] { return v }
                guard let data = series[key] else { throw fail("Unknown series \(key).") }
                return data.indices.contains(index) ? data[index] : .nan
            case .lag(let key, let lag):
                guard let data = series[key] else { throw fail("Index a named series.") }
                let offset = try integer(evaluate(lag, index, depth + 1), minimum: 0)
                return data.indices.contains(index - offset) ? data[index - offset] : .nan
            case .call(let op, let args):
                func arg(_ n: Int, _ at: Int? = nil) throws -> Double {
                    try evaluate(args[n], at ?? index, depth + 1)
                }
                if let fn = program.functions[op] {
                    let values = try args.map { try evaluate($0, index, depth + 1) }
                    let saved = locals
                    defer { locals = saved }
                    locals = Dictionary(uniqueKeysWithValues: zip(fn.args, values))
                    return try evaluate(fn.body, index, depth + 1)
                }
                if ["highest", "lowest", "mean", "stdev"].contains(op) {
                    let n = try integer(arg(1))
                    guard case .variable(let key) = args[0], let data = series[key] else {
                        throw fail("Use a named series in \(op).")
                    }
                    guard data.indices.contains(index), index + 1 >= n else { return .nan }
                    try spend(n)
                    let slice = data[(index + 1 - n)...index]
                    guard slice.allSatisfy(\.isFinite) else { return .nan }
                    if op == "highest" { return slice.max() ?? .nan }
                    if op == "lowest" { return slice.min() ?? .nan }
                    let mean = slice.reduce(0, +) / Double(n)
                    if op == "mean" { return mean }
                    return sqrt(slice.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(n))
                }
                let x = try arg(0)
                if op == "nz" { return try x.isFinite ? x : arg(1) }
                guard x.isFinite else { return .nan }
                switch op {
                case "if": return try arg(x != 0 ? 1 : 2)
                case "neg": return -x
                case "!": return x == 0 ? 1 : 0
                case "abs": return abs(x)
                case "log": return log(x)
                case "sqrt": return sqrt(x)
                case "&&" where x == 0: return 0
                case "||" where x != 0: return 1
                default: break
                }
                let y = try arg(1)
                guard y.isFinite else { return .nan }
                switch op {
                case "+": return x + y
                case "-": return x - y
                case "*": return x * y
                case "/": return y == 0 ? .nan : x / y
                case "%": return y == 0 ? .nan : x.truncatingRemainder(dividingBy: y)
                case "min": return min(x, y)
                case "max": return max(x, y)
                case "pow": return pow(x, y)
                case ">": return x > y ? 1 : 0
                case "<": return x < y ? 1 : 0
                case ">=": return x >= y ? 1 : 0
                case "<=": return x <= y ? 1 : 0
                case "==": return x == y ? 1 : 0
                case "!=": return x != y ? 1 : 0
                case "&&", "||": return y != 0 ? 1 : 0
                case "crossUp", "crossDown":
                    let a = try arg(0, index - 1)
                    let b = try arg(1, index - 1)
                    guard a.isFinite, b.isFinite else { return .nan }
                    return (op == "crossUp" ? a <= b && x > y : a >= b && x < y) ? 1 : 0
                case "fold":
                    let saved = (loop, accumulator)
                    defer { (loop, accumulator) = saved }
                    accumulator = y
                    for n in 0..<(try integer(x)) {
                        loop = n
                        accumulator = try arg(2)
                    }
                    return accumulator
                default: throw fail("Unsupported function \(op).")
                }
            }
        }
    }
}

extension StudyProgram.Expr {
    func uses(_ name: String) -> Bool {
        switch self {
        case .number: false
        case .variable(let key): key == name
        case .lag(let key, let expr): key == name || expr.uses(name)
        case .call(_, let args): args.contains { $0.uses(name) }
        }
    }
}

// The original fast Swift kernels also serve 0.4 presets and package functions.
// Keep a small window of their exact inputs, ignoring display preferences.
extension StudyEngine {
    private struct NativeEntry<T: Sendable>: Sendable {
        let bars: [Candle]
        let source: PriceSource
        let period: Int
        let option: Int
        let values: [T?]
    }
    private static let averages = OSAllocatedUnfairLock(initialState: [NativeEntry<Double>]())
    private static let strengths = OSAllocatedUnfairLock(initialState: [NativeEntry<RSISettings.Point>]())

    private static func native<T>(
        _ store: OSAllocatedUnfairLock<[NativeEntry<T>]>, _ bars: [Candle],
        _ source: PriceSource, _ period: Int, _ option: Int,
        compute: ([Candle]) -> [T?]
    ) -> [T?] {
        guard !bars.isEmpty, bars.count <= 12000 else { return compute(bars) }
        if let values = store.withLock({ entries in
            entries.last {
                $0.period == period && $0.source == source && $0.option == option && $0.bars.count == bars.count
                    && $0.bars.last == bars.last && $0.bars == bars
            }?.values
        }) {
            return values
        }
        let result = compute(bars)
        store.withLock { entries in
            entries.append(NativeEntry(bars: bars, source: source, period: period, option: option, values: result))
            while entries.count > 16 || entries.reduce(0, { $0 + $1.bars.count }) > 30000 { entries.removeFirst() }
        }
        return result
    }

    static func average(_ input: MovingAverage, _ bars: [Candle]) -> [Double?] {
        native(averages, bars, input.source, input.length, input.kind == .ema ? 1 : 0, compute: input.calculate)
    }

    static func rsi(_ input: RSISettings, _ bars: [Candle]) -> [RSISettings.Point?] {
        native(strengths, bars, input.source, input.length, input.emaLength, compute: input.calculate)
    }
}
