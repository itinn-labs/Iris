import CryptoKit
import Foundation
import Observation

enum Studies {
    static let ema = """
        iris 1 ema 1 EMA
        integer length 55 1 10000
        line average = ema(close, length)
        event rising = crossUp(close, average)
        event falling = crossDown(close, average)
        """
    static let sma = """
        iris 1 sma 1 SMA
        integer length 10 1 10000
        line average = sma(close, length)
        """
    // Build 23.1 embedded this exact source in presets, alerts and scanner rules.
    static let rsiV1 = """
        iris 1 rsi 1 RSI
        pane
        integer length 14 1 10000
        integer smoothing 14 1 10000
        line strength = rsi(close, length)
        line signal = ema(strength, smoothing)
        level upper = 70
        level lower = 30
        fill upper lower
        event overbought = crossUp(strength, upper)
        event oversold = crossDown(strength, lower)
        """
    static let rsi = """
        iris 1 rsi 2 RSI
        pane
        integer length 14 1 10000
        integer smoothing 14 1 10000
        integer upperLevel 70 51 99
        integer lowerLevel 30 1 49
        line strength = rsi(close, length)
        line signal = ema(strength, smoothing)
        level upper = upperLevel
        level middle = 50
        level lower = lowerLevel
        fill upper lower
        event overbought = crossUp(strength, upper)
        event oversold = crossDown(strength, lower)
        """
    static func builtIn(_ source: String) -> Bool { source == rsiV1 || builtIns.contains(source) }

    static let channel = """
        iris 1 donchian 1 Donchian Channels
        integer length 20 1 1000
        line upper = highest(high, length)
        line lower = lowest(low, length)
        line middle = (upper + lower) / 2
        fill upper lower
        marker breakout = close > upper[1]
        """
    static let adaptive = """
        iris 1 adaptive 1 Session smoother
        input speed 0.4 0.01 1
        fn smooth old x weight = old + (x - old) * weight
        series travel = nz(fold(5, 0, acc + abs(close[i] - close[i + 1])), 0)
        series weight = speed * nz(abs(close - close[5]) / travel, 1)
        line adaptive = if(newSession, close, smooth(prev, close, weight))
        """
    static let confirmation = """
        iris 1 confirmation 1 Hourly RSI setup
        warmup 3600
        integer length 14 1 500
        input threshold 50 1 99
        higher 60 trend = if(index >= 54, close > ema(close, 55), 0/0)
        series strength = rsi(close, length)
        marker setup = trend && crossUp(strength, threshold)
        """
    static let builtIns = [ema, sma, rsi]
    static let examples = [
        channel, adaptive, confirmation,
        """
        iris 1 bollinger 1 Bollinger Bands
        integer length 20 2 500
        input deviations 2 0.1 10
        line basis = sma(close, length)
        series width = deviations * stdev(close, length)
        line upper = basis + width
        line lower = basis - width
        fill upper lower
        """,
        """
        iris 1 atr 1 Average True Range
        pane
        integer length 14 1 1000
        line atr = rma(tr, length)
        """,
        """
        iris 1 relative 1 Relative Volume
        pane
        integer length 20 1 500
        series average = sma(volume, length)
        histogram relative = volume / average[1]
        level normal = 1
        flag elevated = relative > 1.5
        """,
    ]
}

struct CatalogItem: Codable, Equatable {
    let source, author, license, origin, notes: String
    let digest, decision: String
    var permission = "ITINN original"
    var compatibility = "0.5.x"
    var needs = ["candles"]
    let expected: [String: Double]
    var program: StudyProgram? { try? StudyProgram.compile(source) }
    static func digest(_ source: String) -> String {
        SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// A locally staged catalog uses the same signed envelope as an eventual download.
// The verification key belongs to Iris, never to the imported file.
struct StudyCatalog: Codable {
    let revision: Int
    let items: [CatalogItem]
    struct Envelope: Codable { let payload, signature: Data }

    static func verify(_ data: Data, key: Data, after: Int) throws -> Self {
        guard data.count <= 1_048_576 else { throw StudyError("Catalog exceeds 1 MB.") }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        let publisher = try Curve25519.Signing.PublicKey(rawRepresentation: key)
        guard publisher.isValidSignature(envelope.signature, for: envelope.payload) else {
            throw StudyError("This catalog is not signed by the configured publisher.")
        }
        let catalog = try JSONDecoder().decode(Self.self, from: envelope.payload)
        guard catalog.revision > after, catalog.items.count <= 64 else { throw StudyError("Old or oversized catalog.") }
        var versions = Set<String>()
        for item in catalog.items {
            try Task.checkCancellation()
            let program = try StudyProgram.compile(item.source)
            guard item.digest == CatalogItem.digest(item.source),
                versions.insert("\(program.id).\(program.version)").inserted,
                item.compatibility == "0.5.x",
                item.needs == program.requirements,
                [item.author, item.license, item.origin, item.notes, item.permission].allSatisfy({
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }),
                ["approved", "retired", "withdrawn"].contains(item.decision)
            else {
                throw StudyError("Invalid metadata or unapproved version for \(program.title).")
            }
            if item.decision != "approved" { continue }
            let check = try preview(item.source)
            guard !item.expected.isEmpty,
                item.expected.allSatisfy({ key, value in
                    check.latest(key).map { abs($0 - value) < 0.000001 } ?? false
                })
            else { throw StudyError("Self-test failed for \(program.title).") }
        }
        return catalog
    }

    static func preview(_ source: String) throws -> StudyResult {
        let frame = try StudyProgram.compile(source).previewInterval
        let bars = (0..<1200).map { n in
            let x = 100 + Double(n % 30)
            return Candle(
                time: 1_798_500_000 + n * frame.seconds, open: x - 1, high: x + 1, low: x - 1, close: x,
                volume: 1000 + Double(n))
        }
        let result = StudyEngine.run(
            StudyInstance(source: source), bars: bars, item: Instrument.find("MES")!, frame: frame)
        if let message = result.error { throw StudyError(message) }
        return result
    }
}

@Observable @MainActor
final class StudyShelf {
    struct State: Codable {
        var favorites = Set<String>()
        var withdrawn = Set<String>()
        var versions = [String: [String]]()
        var selected = [String: Int]()
        var catalog: StudyCatalog?
        var approvedDigests = [String: String]()
    }
    private let defaults: UserDefaults
    private(set) var state: State {
        didSet { defaults.set(try? JSONEncoder().encode(state), forKey: "indicatorLibrary") }
    }
    init(defaults: UserDefaults) {
        self.defaults = defaults
        state =
            defaults.data(forKey: "indicatorLibrary").flatMap { try? JSONDecoder().decode(State.self, from: $0) }
            ?? State()
        if !state.withdrawn.isEmpty {
            StudyEngine.withdrawn.withLock { [removed = state.withdrawn] in $0.formUnion(removed) }
        }
    }

    var installed: [StudyInstance] {
        state.selected.keys.sorted().compactMap { key in
            guard
                let source = state.versions[key]?.first(where: {
                    (try? StudyProgram.compile($0))?.version == state.selected[key]
                })
            else { return nil }
            return StudyInstance(source: source, managed: key.hasPrefix("catalog."))
        }
    }

    private static let bundled = Studies.examples.map { source in
        CatalogItem(
            source: source, author: "ITINN Labs", license: "GPL-3.0", origin: "Included with Iris",
            notes: "Local example", digest: CatalogItem.digest(source), decision: "approved",
            needs: (try? StudyProgram.compile(source).requirements) ?? [], expected: [:])
    }

    var available: [CatalogItem] {
        let catalog = state.catalog?.items ?? []
        let reviewed = Set(catalog.compactMap { $0.program?.id })
        let included = Self.bundled.filter { !reviewed.contains($0.program?.id ?? "") }
        return (catalog + included).filter {
            $0.decision == "approved" && !state.withdrawn.contains($0.source)
        }.sorted {
            ($0.program?.version ?? 0) > ($1.program?.version ?? 0)
        }
    }

    func favorite(_ key: String) {
        if state.favorites.contains(key) { state.favorites.remove(key) } else { state.favorites.insert(key) }
    }

    func refresh(_ data: Data, key: Data) async throws {
        let revision = state.catalog?.revision ?? 0
        let catalog = try await Task.detached {
            try StudyCatalog.verify(data, key: key, after: revision)
        }.value
        guard catalog.revision > state.catalog?.revision ?? 0 else { throw StudyError("Catalog already updated.") }
        var next = state
        for item in catalog.items {
            guard let program = item.program else { throw StudyError("Invalid catalog entry.") }
            let key = "catalog." + program.id
            let identity = key + ".\(program.version)"
            if let digest = next.approvedDigests[identity], digest != item.digest {
                throw StudyError("The package changed without a version bump.")
            }
            next.approvedDigests[identity] = item.digest
            let prior = (state.catalog?.items.map(\.source) ?? Studies.examples) + (state.versions[key] ?? [])
            for source in prior {
                if let p = try? StudyProgram.compile(source), p.id == program.id, p.version == program.version,
                    source != item.source
                {
                    throw StudyError("A published version cannot be overwritten.")
                }
            }
            if item.decision == "withdrawn" {
                next.withdrawn.insert(item.source)
                next.versions[key]?.removeAll { $0 == item.source }
                if next.selected[key] == program.version { next.selected[key] = nil }
            }
        }
        StudyEngine.withdrawn.withLock { [removed = next.withdrawn] in $0.formUnion(removed) }
        next.catalog = catalog
        state = next
    }

    func install(_ source: String, managed: Bool) throws {
        let program = try StudyProgram.compile(source)
        if !managed && Studies.builtIn(source) {
            throw StudyError("Choose a personal identifier on line 1 before saving a built-in.")
        }
        let key = (managed ? "catalog." : "mine.") + program.id
        var next = state
        if managed && next.withdrawn.contains(source) { throw StudyError("The publisher withdrew this version.") }
        if let old = next.versions[key]?.first(where: { (try? StudyProgram.compile($0))?.version == program.version }) {
            guard source == old else {
                throw StudyError("Version \(program.version) already exists. Increase the version on line 1.")
            }
        } else {
            guard !managed || available.contains(where: { $0.source == source }) else {
                throw StudyError("This version is not available.")
            }
            next.versions[key, default: []].append(source)
        }
        next.selected[key] = program.version
        state = next
    }

    func remove(_ key: String) {
        state.selected[key] = nil
        state.versions[key] = nil
        state.favorites.remove(key)
    }
}

extension Indicators {
    // Capture the active chart once. Saved instances and duplicates keep their own values.
    var libraryDefaults: [StudyInstance] {
        Studies.builtIns.map { source in
            var study = StudyInstance(source: source)
            if source == Studies.rsi {
                study.priceSource = settings.source
                study.session = hours.rsi
                study.parameters = [
                    "length": Double(settings.length), "smoothing": Double(settings.emaLength),
                    "upperLevel": Double(settings.upper), "lowerLevel": Double(settings.lower),
                ]
                study.hidden = ["overbought", "oversold"]
                if !settings.showEMA { study.hidden.insert("signal") }
                if !settings.showBands { study.hidden.formUnion(["upper", "middle", "lower"]) }
                if !settings.background { study.hidden.insert("background") }
                if !settings.overbought { study.hidden.insert("highFill") }
                if !settings.oversold { study.hidden.insert("lowFill") }
            } else {
                let kind: MovingAverage.Kind = source == Studies.ema ? .ema : .sma
                let matches = averages.filter { $0.kind == kind }
                if let line = matches.first(where: \.enabled) ?? matches.first ?? MovingAverage.defaults.first(where: { $0.kind == kind }) {
                    study.session = hours.ribbon
                    study.priceSource = line.source
                    study.parameters["length"] = Double(line.length)
                    study.colors["average"] = line.color
                }
            }
            return study
        }
    }
}

extension StudyInstance {
    var isRSI: Bool { source == Studies.rsi || source == Studies.rsiV1 }
    var inPane: Bool { (placement ?? program?.placement) == .pane }

    // Expose both levels on older charts without rewriting a saved study just by opening it.
    var editableInputs: [StudyProgram.Parameter] {
        let editable = source == Studies.rsiV1 ? Studies.rsi : source
        return (try? StudyProgram.compile(editable).inputs) ?? []
    }

    mutating func setInput(_ input: StudyProgram.Parameter, to value: Double) {
        guard value.isFinite else { return }
        if isRSI && (input.id == "upperLevel" || input.id == "lowerLevel") {
            guard input.contains(value), value != (parameters[input.id] ?? input.initial) else { return }
            source = Studies.rsi
        }
        parameters[input.id] = min(input.high, max(input.low, input.whole ? value.rounded() : value))
    }

    // A scanner or alert has no link back to the chart that supplied this snapshot.
    func pinned(to hours: TradingHours) -> Self {
        var copy = self
        if session == .chart { copy.session = hours == .regular ? .regular : .extended }
        return copy
    }

    var rsiSettings: RSISettings {
        func input(_ key: String, _ fallback: Int) -> Int {
            guard let value = parameters[key], let number = Int(exactly: value) else { return fallback }
            return number
        }
        let current = source == Studies.rsi
        return RSISettings(
            length: input("length", 14), source: priceSource ?? .close,
            showEMA: !hidden.contains("signal"), emaLength: input("smoothing", 14),
            upper: current ? input("upperLevel", 70) : 70, lower: current ? input("lowerLevel", 30) : 30,
            background: !hidden.contains("background"), overbought: !hidden.contains("highFill"),
            oversold: !hidden.contains("lowFill"))
    }

    var libraryKey: String {
        let prefix = managed ? "catalog." : Studies.builtIn(source) ? "builtin." : "mine."
        return prefix + (program?.id ?? "invalid")
    }

    func adopting(_ newSource: String) throws -> Self {
        let next = try StudyProgram.compile(newSource)
        guard program?.id == next.id else { throw StudyError("Different indicator identity.") }
        var copy = self
        copy.source = newSource
        copy.parameters = parameters.filter { name, value in
            next.inputs.contains { $0.id == name && $0.contains(value) }
        }
        return copy
    }
}
