import Foundation
import Observation

struct IndicatorSessions: Codable, Equatable {
    var highLow = SessionChoice.chart
    var ribbon = SessionChoice.chart
    var hull = SessionChoice.chart
    var vwap = SessionChoice.chart
    var rsi = SessionChoice.chart
}

struct VolumeSettings: Codable, Equatable {
    // Unset percentages follow the chart size and appearance until edited.
    var height: Int?
    var opacity: Int?

    func heightPercent(compact: Bool) -> Int { height ?? (compact ? 14 : 16) }
    func opacityPercent(dark: Bool) -> Int { opacity ?? (dark ? 32 : 25) }
}

enum NativeIndicator: String, CaseIterable, Codable {
    case sessions, highLow, volume, ribbon, hull, vwap, rsi, wave

    var title: String {
        switch self {
        case .sessions: "Sessions"
        case .highLow: "High & Low"
        case .volume: "Volume"
        case .ribbon: "MA Ribbon"
        case .hull: "Hull"
        case .vwap: "VWAP"
        case .rsi: "RSI"
        case .wave: "WaveTrend"
        }
    }

    var enabled: WritableKeyPath<Indicators, Bool> {
        switch self {
        case .sessions: \.sessions
        case .highLow: \.highLow
        case .volume: \.volume
        case .ribbon: \.ribbon
        case .hull: \.hull
        case .vwap: \.vwap
        case .rsi: \.rsi
        case .wave: \.waveTrend
        }
    }

    var pane: OscillatorPane? {
        switch self {
        case .rsi: .rsi
        case .wave: .wave
        default: nil
        }
    }
}

struct Indicators: Codable, Equatable {
    var studies = [StudyInstance]()
    var hiddenNative = Set<NativeIndicator>()
    var paneOrder = [OscillatorPane]()
    var hours = IndicatorSessions()
    var sessions = true
    var highLow = true
    var volume = true
    var volumeSettings = VolumeSettings()
    var rsi = true
    var settings = RSISettings()
    var ribbon = true
    var averages = MovingAverage.defaults
    var vwap = true
    var vwapColor = 0xff9800
    var hull = false
    var hullSettings = HullSettings()

    var waveTrend = false
    var wave = WaveTrend.indicatorDefaults

    var needsRegular: Bool {
        studies.contains { $0.enabled && $0.session == .regular } ||
        (highLow && hours.highLow == .regular) ||
        (ribbon && hours.ribbon == .regular && averages.contains(where: \.enabled)) ||
        (hull && hours.hull == .regular) ||
        (vwap && hours.vwap == .regular) ||
        (rsi && hours.rsi == .regular) ||
        (waveTrend && wave.session == .regular)
    }
    var count: Int { [sessions, highLow, volume, rsi, ribbon, vwap, hull, waveTrend].filter { $0 }.count + studies.filter(\.enabled).count }

    mutating func clear() {
        studies.removeAll()
        hiddenNative.removeAll()
        paneOrder.removeAll()
        sessions = false
        highLow = false
        volume = false
        rsi = false
        ribbon = false
        vwap = false
        hull = false
        waveTrend = false
    }

    func contains(_ item: NativeIndicator) -> Bool {
        self[keyPath: item.enabled] || hiddenNative.contains(item)
    }

    mutating func setVisible(_ item: NativeIndicator, _ visible: Bool) {
        self[keyPath: item.enabled] = visible
        if visible { hiddenNative.remove(item) } else { hiddenNative.insert(item) }
    }

    mutating func remove(_ item: NativeIndicator) {
        self[keyPath: item.enabled] = false
        hiddenNative.remove(item)
        if let pane = item.pane { paneOrder.removeAll { $0 == pane } }
    }

    // Keep hidden panes in the editor. The renderer passes only panes that have data.
    var chartPanes: [OscillatorPane] {
        let studies = studies.filter(\.inPane).map { OscillatorPane.study($0.id) }
        return orderedPanes(studies + NativeIndicator.allCases.filter { contains($0) }.compactMap(\.pane))
    }

    func orderedPanes(_ available: [OscillatorPane]) -> [OscillatorPane] {
        guard !paneOrder.isEmpty else { return available }
        var remaining = Set(available)
        return paneOrder.filter { remaining.remove($0) != nil } + available.filter { remaining.contains($0) }
    }

    mutating func movePane(_ pane: OscillatorPane, by offset: Int) {
        var order = chartPanes
        guard let index = order.firstIndex(of: pane), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
        paneOrder = order
    }
}

extension Indicators {
    // Older presets should open with exactly the indicators that were saved.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        studies = try values.decodeIfPresent([StudyInstance].self, forKey: .studies) ?? []
        hiddenNative = try values.decodeIfPresent(Set<NativeIndicator>.self, forKey: .hiddenNative) ?? []
        paneOrder = try values.decodeIfPresent([OscillatorPane].self, forKey: .paneOrder) ?? []
        hours = try values.decodeIfPresent(IndicatorSessions.self, forKey: .hours) ?? IndicatorSessions()
        sessions = try values.decode(Bool.self, forKey: .sessions)
        highLow = try values.decode(Bool.self, forKey: .highLow)
        volume = try values.decodeIfPresent(Bool.self, forKey: .volume) ?? true
        volumeSettings = try values.decodeIfPresent(VolumeSettings.self, forKey: .volumeSettings) ?? VolumeSettings()
        rsi = try values.decode(Bool.self, forKey: .rsi)
        settings = try values.decode(RSISettings.self, forKey: .settings)
        ribbon = try values.decodeIfPresent(Bool.self, forKey: .ribbon) ?? false
        vwap = try values.decodeIfPresent(Bool.self, forKey: .vwap) ?? false
        averages = try values.decodeIfPresent([MovingAverage].self, forKey: .averages) ?? MovingAverage.defaults
        vwapColor = try values.decodeIfPresent(Int.self, forKey: .vwapColor) ?? 0xff9800
        waveTrend = try values.decodeIfPresent(Bool.self, forKey: .waveTrend) ?? false
        wave = try values.decodeIfPresent(WaveTrend.self, forKey: .wave) ?? .indicatorDefaults
        hull = try values.decodeIfPresent(Bool.self, forKey: .hull) ?? false
        hullSettings = try values.decodeIfPresent(HullSettings.self, forKey: .hullSettings) ?? HullSettings()
    }
}

@Observable @MainActor
final class PresetLibrary {
    private let defaults: UserDefaults
    let shelf: StudyShelf
    var strategies: [String: StrategyConfiguration] {
        didSet { defaults.set(try? JSONEncoder().encode(strategies), forKey: "strategyPresets") }
    }
    var saved: [String: Indicators] {
        didSet { defaults.set(try? JSONEncoder().encode(saved), forKey: "chartPresets") }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        shelf = StudyShelf(defaults: defaults)
        strategies = defaults.data(forKey: "strategyPresets").flatMap {
            try? JSONDecoder().decode([String: StrategyConfiguration].self, from: $0)
        } ?? [:]
        saved = defaults.data(forKey: "chartPresets").flatMap {
            try? JSONDecoder().decode([String: Indicators].self, from: $0)
        } ?? [:]
    }
}

@Observable @MainActor
final class ChartPresets {
    private let defaults: UserDefaults
    let library: PresetLibrary
    var saved: [String: Indicators] { library.saved }
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onHoursChange: (() -> Void)?
    @ObservationIgnored var onStudiesChange: (() -> Void)?
    var current: Indicators {
        didSet {
            if oldValue.needsRegular != current.needsRegular || oldValue.waveTrend != current.waveTrend { onHoursChange?() }
            if oldValue.studies != current.studies { onStudiesChange?() }
            if let onChange { onChange() }
            else { defaults.set(try? JSONEncoder().encode(current), forKey: "chartIndicators") }
        }
    }

    init(defaults: UserDefaults, library: PresetLibrary? = nil, indicators: Indicators? = nil) {
        self.defaults = defaults
        self.library = library ?? PresetLibrary(defaults: defaults)
        current = indicators ?? defaults.data(forKey: "chartIndicators").flatMap {
            try? JSONDecoder().decode(Indicators.self, from: $0)
        } ?? Indicators()
    }

    func save(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        library.saved[trimmed] = current
    }

    func apply(_ name: String) {
        if let preset = saved[name] { current = preset }
    }

    func remove(_ name: String) { library.saved[name] = nil }
}

enum PriceSource: String, Codable, CaseIterable {
    case close = "Close", open = "Open", high = "High", low = "Low"

    func value(_ bar: Candle) -> Double {
        switch self {
        case .close: bar.close
        case .open: bar.open
        case .high: bar.high
        case .low: bar.low
        }
    }
}

struct RSISettings: Codable, Equatable {
    static func color(_ key: String, dark: Bool) -> Int {
        switch key {
        case "strength", "background": dark ? 0xb697ff : 0x7e57c2
        case "signal": dark ? 0xe9ebf2 : 0x111111
        case "overbought", "highFill": 0x4caf50
        case "oversold", "lowFill": 0xf23645
        default: dark ? 0xa2adbf : 0x637084
        }
    }

    var length = 14
    var source = PriceSource.close
    var showEMA = true
    var emaLength = 14
    var upper = 70
    var lower = 30
    var showBands = true
    var background = true
    var overbought = true
    var oversold = true

    struct Point: Equatable {
        let value: Double
        let ema: Double
    }

    // Seed Wilder's smoothing with the first full set of price changes.
    // Keep indexes aligned to the input so a warm-up gap never becomes a zero.
    func calculate(_ bars: [Candle]) -> [Point?] {
        var result = [Point?](repeating: nil, count: bars.count)
        guard bars.count > length else { return result }
        let period = Double(length)
        let alpha = 2 / Double(emaLength + 1)
        var gain = 0.0, loss = 0.0, ema = 0.0
        for i in 1..<bars.count {
            let change = source.value(bars[i]) - source.value(bars[i - 1])
            let up = max(change, 0), down = max(-change, 0)
            if i <= length {
                gain += up
                loss += down
                guard i == length else { continue }
                gain /= period
                loss /= period
            } else {
                gain += (up - gain) / period
                loss += (down - loss) / period
            }
            let value = gain + loss == 0 ? 50 : 100 * gain / (gain + loss)
            ema = i == length ? value : ema + alpha * (value - ema)
            result[i] = Point(value: value, ema: ema)
        }
        return result
    }
}
