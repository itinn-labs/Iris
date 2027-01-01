import CryptoKit
import SwiftUI
import Testing

@testable import Iris

private let instrument = Instrument.find("MES")!

private func history(_ count: Int) -> [Candle] {
    (0..<count).map { i in
        let price = 100.0 + Double(i) / 12 + sin(Double(i) * 0.3) * 5
        return Candle(
            time: 1_798_500_000 + 300 * i, open: price - 1, high: price + 1, low: price - 1,
            close: price, volume: Double(i + 10))
    }
}

@Test func studyParityAndRevisions() throws {
    let source = history(440)
    var input = Series()
    for bar in source where bar.time != source[118].time { input.put(bar) }
    input.put(source.last!)
    for revision in 0...2 {
        var changed = source.last!
        changed.close += Double(revision % 2)
        input.put(changed)
        let bars = input.candles
        #expect(bars.count == source.count - 1)
        for settings in MovingAverage.defaults {
            var instance = StudyInstance(source: settings.kind == .ema ? Studies.ema : Studies.sma)
            instance.parameters["length"] = Double(settings.length)
            let result = StudyEngine.run(instance, bars: bars, item: instrument, frame: .five)
            #expect(result.error == nil)
            #expect(result.values["average"] == settings.calculate(bars))
        }
        let rsi = RSISettings().calculate(bars)
        var instance = StudyInstance(source: Studies.rsi)
        let result = StudyEngine.run(instance, bars: bars, item: instrument, frame: .five)
        #expect(result.values["strength"] == rsi.map { $0?.value })
        #expect(result.values["signal"] == rsi.map { $0?.ema })
        instance.hidden = ["signal"]
        instance.colors["strength"] = 0xffbb33
        let styled = StudyEngine.run(instance, bars: bars, item: instrument, frame: .five)
        #expect(styled.values == result.values)
        instance.priceSource = .high
        let highs = StudyEngine.run(instance, bars: bars, item: instrument, frame: .five)
        #expect(highs.values["strength"] == RSISettings(source: .high).calculate(bars).map { $0?.value })
    }
}

@Test @MainActor func studyMigrationAndPinnedCopies() throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    var old = Indicators()
    old.hull = true
    old.waveTrend = true
    old.hours.rsi = .regular
    old.wave.channel = 13
    old.averages[1].length = 80
    old.volumeSettings.height = 25
    let original = try JSONEncoder().encode(old)
    var object = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
    object["studies"] = nil
    defaults.set(try JSONSerialization.data(withJSONObject: ["Before": object]), forKey: "chartPresets")
    let presets = ChartPresets(defaults: defaults)
    presets.apply("Before")
    #expect(presets.current == old)
    let shelf = presets.library.shelf
    try shelf.install(Studies.channel, managed: false)
    let first = try #require(shelf.installed.first)
    let second = StudyInstance(source: first.source, parameters: ["length": 12])
    let rsi = StudyInstance(source: Studies.rsi, parameters: ["length": 7], session: .regular)
    let slow = StudyInstance(source: Studies.rsi, parameters: ["length": 27], session: .extended)
    presets.current.studies = [
        first, second, rsi, slow, StudyInstance(source: Studies.sma), StudyInstance(source: Studies.ema),
    ]
    presets.save("Two speeds")
    let snapshot = presets.current
    let rule = ScanFilter(field: .custom, reference: first.references.first)
    presets.current.studies[1].enabled = false
    presets.current.studies.remove(at: 2)
    let revision = first.source.replacingOccurrences(of: "donchian 1", with: "donchian 2")
    try shelf.install(revision, managed: false)
    let reopened = ChartPresets(defaults: defaults)
    reopened.apply("Two speeds")
    #expect(reopened.current == snapshot)
    #expect(reopened.current.studies[2].id != reopened.current.studies[3].id)
    let changed = try second.adopting(revision)
    #expect(changed.id == second.id && changed.parameters == second.parameters)
    #expect(rule.reference?.instance.source == first.source)
    #expect(reopened.library.shelf.installed.first?.source == revision)
    try reopened.library.shelf.install(first.source, managed: false)
    reopened.library.shelf.remove(first.libraryKey)
    #expect(reopened.current == snapshot)
    try reopened.library.shelf.install(first.source, managed: false)
    #expect(reopened.library.shelf.installed.count == 1)
    reopened.apply("Before")
    #expect(reopened.current == old)
}

@Test func studyExamplesAndPrivateAlgorithm() throws {
    for source in Studies.examples + Studies.builtIns {
        let result = try StudyCatalog.preview(source)
        #expect(result.values.contains { $0.value.contains { $0 != nil } }, "\(source)")
    }
    let bars = history(400)
    let source = """
        iris 1 experiment 1 Stateful range
        fn delta x y = abs(x - y)
        series movement = fold(4, 0, acc + delta(high[i], low[i]))
        line sum = if(newSession, 0, nz(prev, 0) + nz(movement, 0))
        flag rising = sum > sum[1]
        """
    let result = StudyEngine.run(StudyInstance(source: source), bars: bars, item: instrument, frame: .five)
    #expect(result.error == nil)
    #expect(result.values["sum"]?[4] == 16)
    let periods = TradingPeriods(bars, instrument: instrument, interval: .five)
    #expect(periods.periods.count > 1)
    for period in periods.periods { #expect(result.values["sum"]?[period.first] == 0) }
    let fx = try #require(Instrument.find("EURUSD"))
    let volume = StudyEngine.run(StudyInstance(source: Studies.examples.last!), bars: bars, item: fx, frame: .five)
    #expect(volume.latest("relative") == nil && volume.latest("elevated") == nil)
    let split = SessionBars(bars, instrument: instrument, interval: .five, hours: .extended)
    let plots = StudyPlot.calculate(
        [
            StudyInstance(source: Studies.channel),
            StudyInstance(source: Studies.channel, parameters: ["length": 8]),
            StudyInstance(source: Studies.sma, session: .regular),
        ], split, item: instrument,
        interval: .five, now: bars.last!.time + 400)
    #expect(plots.count == 3)
    #expect(plots[0].lines.first?.values != plots[1].lines.first?.values)
    #expect(
        plots[2].lines.first?.values
            == split.project(MovingAverage.defaults[0].calculate(split.regular), from: .regular))
}

@Test func studyConfirmedAndStaleMatching() async throws {
    let bars = history(1200)
    let instance = StudyInstance(source: Studies.confirmation)
    let result = StudyEngine.run(instance, bars: bars, item: instrument, frame: .five)
    let setup = try #require(result.values["setup"])
    let index = try #require(setup.lastIndex { $0 == 1 })
    #expect(index > 600)
    let confirmed = Array(bars[...index])
    let now = bars[index].time + 310
    let ref = try #require(instance.references.first)
    let signal = SignalAlert(
        kind: .custom, interval: .five, hours: .extended, indicators: Indicators(),
        strategy: .adaptive, preset: "Example", reference: ref)
    let input = SignalInput(item: instrument, bars: confirmed, source: .five, end: now - 10)
    #expect(signal.result(input) != nil)
    let restored = try JSONDecoder().decode(SignalAlert.self, from: JSONEncoder().encode(signal))
    #expect(restored.result(input) == signal.result(input))
    let chart = SessionBars(confirmed, instrument: instrument, interval: .five)
    let plotted = StudyPlot.calculate([instance], chart, item: instrument, interval: .five, now: now)
    #expect(plotted.first?.markers["setup"]?[index] == 1)
    let pending = StudyPlot.calculate([instance], chart, item: instrument, interval: .five, now: now - 30)
    #expect(pending.first?.markers["setup"]?[index] == nil)
    var layout = ScanLayout(frame: .five, frames: [.five])
    layout.extra = [ref]
    layout.filters = [ScanFilter(field: .custom, frame: .five, test: .above, threshold: 1, reference: ref)]
    let engine = ScanEngine()
    func sample(_ candles: [Candle], _ origin: AlertQuote.Source?) -> ScanSample {
        ScanSample(
            item: instrument, request: 1, source: .five, bars: candles, hours: [], price: 110, previous: 108,
            status: "Fixture", origin: origin, now: Date(timeIntervalSince1970: Double(now)))
    }
    let first = try #require(await engine.rows([sample(confirmed, .broker)], layout: layout).first)
    #expect(first.matches == true)
    #expect(first.candles[.five] == bars[index].time)
    #expect(first.value(.custom, .five, ref) == 1)
    let repeatRow = await engine.rows([sample(confirmed, .broker)], layout: layout).first
    #expect(first == repeatRow && first.reason.contains("setup"))
    #expect(await engine.calculations == 1)
    var corrected = confirmed
    corrected[index - 1].close = corrected[index].close + 30
    _ = await engine.rows([sample(corrected, .broker)], layout: layout)
    #expect(await engine.calculations == 2)
    let stale = await engine.rows([sample(confirmed, nil)], layout: layout).first
    #expect(stale?.matches == nil && stale?.value(.custom, .five, ref) == nil)
    let restoredRow = await engine.rows([sample(confirmed, .broker)], layout: layout).first
    #expect(restoredRow == first)
}

@Test func studyHigherNeverUsesPartialHour() throws {
    let source = "iris 1 hourly 1 Confirmed close\nhigher 60 last = close\nline value = last"
    let instance = StudyInstance(source: source)
    let bars = history(64)
    let full = try #require(StudyEngine.run(instance, bars: bars, item: instrument, frame: .five).values["value"])
    let index = try #require(full.firstIndex(where: { $0 != nil }))
    #expect(full[index] == bars[index].close && index >= 11)
    let window = Array(bars[...index])
    let pending = StudyEngine.run(instance, bars: window, item: instrument, frame: .five, confirmed: false)
    #expect(pending.latest("value") == nil)
    var gap = window
    gap.remove(at: index - 2)
    let missing = StudyEngine.run(instance, bars: gap, item: instrument, frame: .five)
    #expect(missing.latest("value") == nil)
    #expect(full[index + 1] == full[index])
}

@Test func studyRejectsInvalidInputs() async throws {
    for text in [
        "iris 2 bad 1 Bad\nline a = 1", "iris 1 bad 1 Bad\nline x = readFile(close)",
        "iris 1 bad 1 Bad\nline a = broker()", "iris 1 bad 1 Bad\nline x = openURL(1)",
        "iris 1 bad 1 Bad\nfn bad x = bad(x)\nline a = bad(close)", "iris 1 abc 1 Title\nline xx = close[-1]",
    ] {
        #expect(throws: StudyError.self) { try StudyCatalog.preview(text) }
    }
    let input = StudyInstance(source: "iris 1 bad 1 Bad\nline x = fold(10000, 0, fold(10000, 0, acc + i))")
    let failure = StudyEngine.run(input, bars: history(5), item: instrument, frame: .five)
    #expect(failure.error?.contains("limit") == true)
    let task = Task {
        while !Task.isCancelled { await Task.yield() }
        return StudyEngine.run(input, bars: history(123), item: instrument, frame: .five)
    }
    task.cancel()
    #expect(await task.value.error != nil)
    #expect(try StudyCatalog.preview(Studies.sma).latest("average") == 124.5)
}

@Test @MainActor func studyCatalogLifecycle() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let shelf = StudyShelf(defaults: defaults)
    let signing = Curve25519.Signing.PrivateKey()
    let key = signing.publicKey.rawRepresentation
    let identity = "staging" + UUID().uuidString.prefix(8)
    func listing(_ version: Int, _ decision: String = "approved", valid: Bool = true) -> CatalogItem {
        let source = "iris 1 \(identity) \(version) Synthetic test\nline result = close + \(version)"
        return CatalogItem(
            source: source, author: "ITINN", license: "GPL-3.0", origin: "test", notes: "test \(version)",
            digest: CatalogItem.digest(source), decision: decision,
            expected: ["result": valid ? 129 + Double(version) : 0])
    }
    func signed(_ revision: Int, _ items: [CatalogItem], tamper: Bool = false) throws -> Data {
        let payload = try JSONEncoder().encode(StudyCatalog(revision: revision, items: items))
        var signature = try signing.signature(for: payload)
        if tamper { signature[0] ^= 1 }
        return try JSONEncoder().encode(StudyCatalog.Envelope(payload: payload, signature: signature))
    }
    let one = listing(1)
    let two = listing(2)
    try await shelf.refresh(signed(1, [one]), key: key)
    try shelf.install(one.source, managed: true)
    let pinned = try #require(shelf.installed.first)
    try shelf.install(one.source, managed: false)
    #expect(shelf.installed.count == 2)
    #expect(Set(shelf.installed.map(\.libraryKey)).count == 2)
    var unknown = two
    unknown.needs.append("account")
    var incompatible = two
    incompatible.compatibility = "9.x"
    var noRights = two
    noRights.permission = ""
    let invalid = listing(2, valid: false)
    for data in try [
        signed(2, [two], tamper: true), signed(1, [two]), signed(2, [listing(2, "pending")]),
        signed(2, [invalid]), signed(2, [noRights]), signed(2, [incompatible]), signed(2, [unknown]), Data([1, 2]),
    ] {
        do {
            try await shelf.refresh(data, key: key)
            Issue.record("Invalid update was accepted")
        } catch {}
        #expect(shelf.state.catalog?.revision == 1)
        #expect(shelf.available.first?.source == one.source)
    }
    try await shelf.refresh(signed(2, [two, listing(1, "retired")]), key: key)
    #expect(shelf.available.filter { $0.program?.id == identity }.map(\.source) == [two.source])
    #expect(shelf.installed.first?.source == one.source)
    try shelf.install(two.source, managed: true)
    #expect(pinned.source == one.source)
    #expect(shelf.installed.first?.source == two.source)
    let reopened = StudyShelf(defaults: defaults)
    try reopened.install(one.source, managed: true)
    let bars = history(12)
    #expect(StudyEngine.run(pinned, bars: bars, item: instrument, frame: .five).error == nil)
    try await reopened.refresh(signed(3, [two, listing(1, "withdrawn")]), key: key)
    #expect(StudyEngine.run(pinned, bars: bars, item: instrument, frame: .five).error != nil)
    let local = try #require(reopened.installed.first { !$0.managed })
    #expect(StudyEngine.run(local, bars: bars, item: instrument, frame: .five).error == nil)
    #expect(throws: StudyError.self) { try reopened.install(one.source, managed: true) }
    try reopened.install(two.source, managed: true)
    #expect(reopened.installed.count == 2)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRIS_UI_DIR"] != nil))
@MainActor func studyLibraryWindows() async throws {
    _ = NSApplication.shared
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let presets = ChartPresets(defaults: defaults)
    presets.current.studies = [
        StudyInstance(source: Studies.rsiV1, parameters: ["length": 7]),
        StudyInstance(source: Studies.rsi, parameters: ["length": 28, "upperLevel": 80, "lowerLevel": 20]),
        StudyInstance(source: Studies.ema),
    ]
    presets.current.studies[0].colors["middle"] = 0xff9800
    presets.current.studies[1].hidden = ["overbought", "oversold"]
    let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IRIS_UI_DIR"]!)
    let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 500, height: 530), styleMask: [.borderless], backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    func snapshot(_ view: NSView, _ name: String) async throws {
        window.contentView = view
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(220))
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
    }
    for compact in [false, true] {
        let width: CGFloat = compact ? 416 : 520
        window.setContentSize(NSSize(width: width, height: compact ? 515 : 650))
        window.appearance = NSAppearance(named: compact ? .aqua : .darkAqua)
        let root = StudyLibraryView(
            presets: presets, shelf: presets.library.shelf, model: nil, compact: compact,
            instrument: instrument, interval: .five, chartHours: .extended, overview: false,
            section: compact ? .discover : .chart, expanded: presets.current.studies.first?.id)
        let host = NSHostingView(
            rootView: root
                .background(Color(nsColor: .windowBackgroundColor)))
        try await snapshot(host, compact ? "library-small" : "library-studio")
    }
    presets.current.waveTrend = true
    presets.current.movePane(.wave, by: -1)
    for section in [StudyLibraryView.SectionName.chart, .builtIn] {
        let root = StudyLibraryView(presets: presets, shelf: presets.library.shelf, model: nil, compact: true,
                                    instrument: instrument, interval: .five, chartHours: .extended, overview: false,
                                    section: section)
        let host = NSHostingView(rootView: root.background(Color(nsColor: .windowBackgroundColor)))
        window.setContentSize(host.fittingSize)
        #expect(host.fittingSize.width == 416)
        try await snapshot(host, section == .chart ? "unified-panes" : "unified-built-ins")
    }
    window.setContentSize(NSSize(width: 970, height: 720))
    let plot = CandlePlot(frame: window.contentView!.bounds)
    let bars = history(310)
    plot.configure(
        bars, price: bars.last?.close, instrument: instrument, interval: .five, compact: false, dark: false,
        indicators: presets.current)
    try await snapshot(plot, "library-chart")
    #expect(plot.studyPlots.count == 3)
    #expect(plot.studyPlots.filter(\.pane).count == 2)
    let first = presets.current.studies[0].id
    presets.current.movePane(.study(first), by: 1)
    presets.current.movePane(.wave, by: -1)
    plot.configure(bars, price: nil, instrument: instrument, interval: .five, compact: false,
                   dark: false, indicators: presets.current)
    try await snapshot(plot, "mixed-pane-order")
    let second = presets.current.studies[1].id
    #expect(presets.current.chartPanes == [.study(second), .wave, .study(first), .rsi])
    #expect(plot.priceBottom < plot.waveStart)
    plot.scroll(at: CGPoint(x: plot.bounds.width - 30, y: plot.priceBottom + 40), dx: 0, dy: 5, precise: false)
    #expect(plot.port.paneScales[.study(second)] != nil)
    #expect(plot.port.paneScales[.wave] == nil)
    plot.scroll(at: CGPoint(x: plot.bounds.width - 30, y: plot.waveStart + 40), dx: 0, dy: 5, precise: false)
    #expect(plot.port.paneScales[.wave] != nil)
    #expect(plot.port.paneScales[.study(first)] == nil)
    presets.current.movePane(.wave, by: -1)
    plot.configure(bars, price: nil, instrument: instrument, interval: .five, compact: false,
                   dark: false, indicators: presets.current)
    #expect(plot.priceBottom == plot.waveStart)
    presets.current.waveTrend = false
    let copied = try #require(presets.current.libraryDefaults.first { $0.isRSI })
    var comparison = Indicators()
    comparison.studies = [copied]
    for dark in [false, true] {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        plot.configure(bars, price: bars.last?.close, instrument: instrument, interval: .five, compact: false,
                       dark: dark, indicators: comparison)
        try await snapshot(plot, dark ? "rsi-parity-dark" : "rsi-parity-light")
        #expect(plot.studyPlots.first?.rsiPoints == comparison.settings.calculate(bars))
    }
}

@Test @MainActor func studyCustomHistoryAndMute() throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let book = AlertBook(defaults: defaults)
    let bars = history(1200)
    let instance = StudyInstance(source: Studies.confirmation)
    let values = try #require(StudyEngine.run(instance, bars: bars, item: instrument, frame: .five).values["setup"])
    let index = try #require(values.lastIndex(of: 1))
    let candles = Array(bars[...index])
    let end = bars[index].time + 300
    let input = SignalInput(item: instrument, bars: candles, source: .five, end: end)
    let spec = SignalAlert(
        kind: .custom, interval: .five, hours: .extended, indicators: Indicators(),
        strategy: .adaptive, preset: "Demo", reference: instance.references.first)
    let event = try #require(spec.result(input))
    let rule = AlertRule(
        symbol: instrument.id, source: .demo, metric: .indicator, threshold: 0,
        repeating: true, signal: spec, silence: AlertSilence(until: input.closed.addingTimeInterval(60)))
    book.save(rule)
    for _ in 0..<2 { book.recordSignal(rule, input: input, event: event, now: input.closed) }
    let restored = AlertBook(defaults: defaults)
    #expect(restored.history.count == 1)
    let hit = try #require(restored.history.first)
    #expect(hit.silenced == true && hit.rule.signal == spec)
    let saved = try #require(hit.reviewBars)
    #expect(hit.candle(in: saved, item: instrument) == bars[index].time)
    #expect(spec.result(SignalInput(item: instrument, bars: saved, source: .five, end: end)) == event)
    restored.silence(nil, ruleID: rule.id)
    #expect(restored.rules.first?.silence == nil)
}

@Test func studyNumericColumnAndFlagEdges() async throws {
    let instance = StudyInstance(
        source: """
            iris 1 compare 1 Close comparison
            toggle active 1
            line reading = close
            flag up = active && close > close[1]
            """)
    let ref = try #require(instance.references.first)
    var layout = ScanLayout(frame: .five, frames: [.five], sort: ref.id, ascending: true, extra: [ref])
    layout.filters = [ScanFilter(field: .custom, frame: .five, test: .above, threshold: 100, reference: ref)]
    let saved = try JSONDecoder().decode(ScanLayout.self, from: JSONEncoder().encode(layout))
    let bars = history(50)
    func sample(_ item: Instrument, id: Int, price: Double) -> ScanSample {
        var series = bars
        series[49].close = price
        return ScanSample(
            item: item, request: id, source: .five, bars: series, hours: [], price: price, previous: 102,
            status: "Demo", origin: .demo, now: Date(timeIntervalSince1970: Double(series[49].time + 315)))
    }
    let stock = try #require(Instrument.find("SPY"))
    let rows = await ScanEngine().rows(
        [sample(instrument, id: 1, price: 200), sample(stock, id: 2, price: 98)], layout: saved)
    #expect(saved.ordered(rows).map(\.id) == [stock.id, instrument.id])
    #expect(rows.map(\.matches) == [true, false])
    let signal = SignalAlert(
        kind: .custom, interval: .five, hours: .extended, indicators: Indicators(),
        strategy: .adaptive, preset: "Demo", reference: instance.references.last)
    var tail = Array(bars.prefix(4))
    for (i, price) in [101.0, 100, 103, 105].enumerated() { tail[i].close = price }
    #expect(
        signal.result(SignalInput(item: instrument, bars: Array(tail.dropLast()), source: .five, end: tail[3].time))
            != nil)
    #expect(signal.result(SignalInput(item: instrument, bars: tail, source: .five, end: tail[3].time + 300)) == nil)
}

@Test @MainActor func studyWarmupExtendsOnlyThePrefix() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = MarketStore(defaults: defaults)
    defer { store.stop() }
    let before = store.series.candles
    let study = StudyInstance(source: Studies.confirmation)
    let request = store.requestID
    store.presets.current.studies = [study]
    for _ in 0..<100 where store.paging.busy { try await Task.sleep(for: .milliseconds(20)) }
    let after = store.series.candles
    #expect(after.count > before.count)
    #expect(after.suffix(before.count).elementsEqual(before))
    #expect(store.requestID == request)
    let result = StudyEngine.run(study, bars: after, item: store.instrument, frame: store.interval)
    #expect(result.error == nil)
    #expect(result.values["setup"]?.contains { $0 != nil } == true)
    store.presets.current.studies[0].colors["setup"] = 0xff5566
    #expect(!store.paging.busy && store.series.candles == after)
    #expect(throws: StudyError.self) { try StudyProgram("iris 1 test 1 Too much\nwarmup 9999999\nline v = close") }
}


@Test func studyBuiltInsInheritChartWithoutSharingEdits() throws {
    var chart = Indicators()
    chart.hours.rsi = .regular
    chart.hours.ribbon = .extended
    chart.settings = RSISettings(length: 12, source: .high, showEMA: false, emaLength: 7, upper: 80, lower: 25,
                                 showBands: false, background: false, overbought: true, oversold: false)
    chart.averages[1].enabled = false
    chart.averages[2].source = .open
    let entries = chart.libraryDefaults
    let ema = try #require(entries.first { $0.source == Studies.ema })
    #expect(ema.session == .extended && ema.priceSource == .open)
    #expect(ema.parameters["length"] == 113 && ema.colors["average"] == chart.averages[2].color)
    let sma = try #require(entries.first { $0.source == Studies.sma })
    #expect(sma.parameters["length"] == 10 && sma.colors["average"] == 0)
    var copy = try #require(entries.first { $0.source == Studies.rsi })
    #expect(copy.session == .regular && copy.priceSource == .high)
    #expect(copy.hidden.isSuperset(of: ["upper", "middle", "lower", "signal", "background", "lowFill"]))
    #expect(!copy.hidden.contains("highFill"))
    copy.hidden.remove("middle")
    copy.colors["middle"] = 0xff9800
    copy.colors["highFill"] = 0x2962ff
    let saved = try JSONDecoder().decode(StudyInstance.self, from: JSONEncoder().encode(copy))
    #expect(saved == copy && saved.id != chart.libraryDefaults.last?.id)
    let bars = history(400)
    let answer = StudyEngine.run(saved, bars: bars, item: instrument, frame: .five)
    #expect(answer.latest("upper") == 80 && answer.latest("middle") == 50 && answer.latest("lower") == 25)
    #expect(answer.values["strength"] == chart.settings.calculate(bars).map { $0?.value })
    let original = chart.settings
    chart.settings.length = 6
    #expect(copy.rsiSettings.length == original.length)
    #expect(chart.libraryDefaults.last?.rsiSettings.length == 6)
    let v1 = StudyInstance(source: Studies.rsiV1, parameters: ["smoothing": 7], colors: ["upper": 0x673ab7])
    let next = try v1.adopting(Studies.rsi)
    #expect(v1.libraryKey == next.libraryKey && next.libraryKey == "builtin.rsi")
    #expect(v1.source != next.source && next.colors == v1.colors && next.rsiSettings.emaLength == 7)
    let legacy = StudyEngine.run(v1, bars: bars, item: instrument, frame: .five)
    let upgraded = StudyEngine.run(next, bars: bars, item: instrument, frame: .five)
    for (key, values) in legacy.values { #expect(upgraded.values[key] == values) }
}

@Test @MainActor func studyRSIEditableThresholds() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let presets = ChartPresets(defaults: defaults)
    let original = StudyInstance(source: Studies.rsiV1, parameters: ["smoothing": 7],
                                 colors: ["upper": 0x673ab7], hidden: ["signal"], session: .extended)
    presets.current.studies = [original]
    presets.save("Original")
    var study = original
    let upper = try #require(study.editableInputs.first { $0.id == "upperLevel" })
    let lower = try #require(study.editableInputs.first { $0.id == "lowerLevel" })
    study.setInput(upper, to: 70)
    study.setInput(lower, to: 30)
    study.setInput(upper, to: 5)
    study.setInput(lower, to: 50)
    #expect(study == original)
    study.setInput(lower, to: 42)
    #expect(study.source == Studies.rsi && study.rsiSettings.upper == 70)
    study.setInput(upper, to: 62)
    presets.current.studies[0] = study
    presets.save("Custom")
    let restored = ChartPresets(defaults: defaults)
    restored.apply("Original")
    #expect(restored.current.studies == [original])
    restored.apply("Custom")
    let saved = try #require(restored.current.studies.first)
    #expect(saved.id == original.id && saved.colors == original.colors && saved.hidden == original.hidden)
    #expect(saved.session == original.session && saved.rsiSettings.emaLength == 7)
    #expect(saved.rsiSettings.upper == 62 && saved.rsiSettings.lower == 42)
    let bars = history(400)
    let plot = try #require(StudyPlot.calculate([saved], SessionBars(bars, instrument: instrument, interval: .five),
                                                item: instrument, interval: .five, now: bars.last!.time + 310).first)
    for key in ["overbought", "oversold"] {
        let ref = try #require(saved.references.first { $0.output == key })
        let index = try #require(plot.markers[key]?.lastIndex(of: 1))
        let part = Array(bars[...index])
        let end = bars[index].time + 300
        let input = SignalInput(item: instrument, bars: part, source: .five, end: end)
        let signal = SignalAlert(kind: .custom, interval: .five, hours: .extended, indicators: Indicators(),
                                 strategy: .adaptive, preset: "Custom", reference: ref)
        var pinned = signal
        pinned.reference = original.references.first { $0.output == key }
        #expect(pinned.result(input) == nil)
        #expect(signal.result(input) != nil)
        let sample = ScanSample(item: instrument, request: 1, source: .five, bars: part, hours: [],
                                price: bars[index].close, previous: nil, status: "Demo", origin: .demo,
                                now: Date(timeIntervalSince1970: Double(end + 10)))
        let layout = ScanLayout(frame: .five, frames: [.five], extra: [ref])
        let row = try #require(await ScanEngine().rows([sample], layout: layout).first)
        #expect(row.value(.custom, .five, ref) == 1)
    }
}

@Test func studyRSIPaneUsesOriginalScaleAndSeries() throws {
    let chart = Indicators()
    let copy = try #require(chart.libraryDefaults.first { $0.source == Studies.rsi })
    let bars = history(410)
    let input = SessionBars(bars, instrument: instrument, interval: .five)
    var plot = try #require(StudyPlot.calculate([copy], input, item: instrument, interval: .five,
                                               now: bars.last!.time+310).first)
    plot.fit(380...409)
    #expect(plot.axis == PaneScale(center: 50, span: 100))
    #expect(plot.rsiPoints == chart.settings.calculate(bars))
    #expect(plot.markers.isEmpty && copy.references.contains { $0.output == "overbought" })
    #expect(copy.rsiSettings.background && copy.rsiSettings.overbought && copy.rsiSettings.oversold)
}

@Test func studySelectedFromRegularChartKeepsItsSession() async throws {
    let stock = try #require(Instrument.find("SPY"))
    let source = StudyInstance(source: """
        iris 1 morning 1 Session trend
        line basis = ema(close, 3)
        marker up = crossUp(close, basis)
        """)
    let pinned = source.pinned(to: .regular)
    #expect(source.session == .chart && pinned.session == .regular)
    #expect(pinned.pinned(to: .extended).session == .regular)
    let open = Int(ISO8601DateFormatter().date(from: "2026-12-30T14:30:00Z")!.timeIntervalSince1970)
    let bars = [200.0, 100, 99, 101].enumerated().map { i, price in
        Candle(time: open + (i - 1) * 300, open: price, high: price, low: price, close: price, volume: 1)
    }
    let chart = SessionBars(bars, instrument: stock, interval: .five, hours: .regular)
    let now = open + 910
    let plot = try #require(StudyPlot.calculate([source], chart, item: stock, interval: .five, now: now).first)
    let ref = try #require(pinned.references.last)
    var layout = ScanLayout(frame: .five, frames: [.five], extra: pinned.references)
    layout.filters = [ScanFilter(field: .custom, frame: .five, test: .above, threshold: 1, reference: ref)]
    let sample = ScanSample(item: stock, request: 1, source: .five, bars: bars, hours: [], price: 101,
                            previous: nil, status: "Demo", origin: .demo, now: Date(timeIntervalSince1970: Double(now)))
    let row = try #require(await ScanEngine().rows([sample], layout: layout).first)
    #expect(row.value(.custom, .five, pinned.references[0]) == plot.lines[0].values[2])
    #expect(row.matches == true && plot.markers["up"]?[2] == 1)
    var rule = SignalAlert(kind: .custom, interval: .five, hours: .extended, indicators: Indicators(),
                           strategy: .adaptive, preset: "Demo", reference: ref)
    let input = SignalInput(item: stock, bars: bars, source: .five, end: now - 10)
    #expect(rule.result(input) == nil)
    rule.select(.custom, item: stock, chartHours: .extended)
    #expect(rule.hours == .regular && rule.result(input) != nil)
}

@Test @MainActor func unifiedIndicatorPresetsAndPaneOrder() throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    var indicators = Indicators()
    indicators.waveTrend = true
    indicators.settings.lower = 24
    indicators.hours.rsi = .regular
    indicators.wave.threshold = 58
    indicators.volumeSettings = VolumeSettings(height: 17, opacity: 21)
    let extra = StudyInstance(source: Studies.rsiV1, parameters: ["length": 8])
    indicators.studies = [StudyInstance(source: Studies.ema), extra]
    var payload = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(indicators)) as? [String: Any])
    payload.removeValue(forKey: "paneOrder")
    payload.removeValue(forKey: "hiddenNative")
    let previous = try JSONSerialization.data(withJSONObject: payload)
    defaults.set(previous, forKey: "chartIndicators")
    let presets = ChartPresets(defaults: defaults)
    #expect(presets.current == indicators)
    #expect(presets.current.chartPanes == [.study(extra.id), .rsi, .wave])
    presets.save("Unchanged")
    presets.current.movePane(.wave, by: -1)
    presets.current.movePane(.study(extra.id), by: 1)
    #expect(presets.current.chartPanes == [.wave, .study(extra.id), .rsi])
    presets.current.setVisible(.wave, false)
    #expect(presets.current.contains(.wave) && !presets.current.waveTrend)
    #expect(presets.current.orderedPanes([.study(extra.id), .rsi]) == [.study(extra.id), .rsi])
    presets.current.remove(.volume)
    #expect(!presets.current.contains(.volume) && !presets.current.volume)
    presets.save("Reordered")
    let reopened = ChartPresets(defaults: defaults)
    reopened.apply("Unchanged")
    #expect(reopened.current == indicators)
    reopened.apply("Reordered")
    #expect(reopened.current == presets.current)
    reopened.current.setVisible(.wave, true)
    reopened.current.setVisible(.volume, true)
    #expect(reopened.current.volumeSettings == indicators.volumeSettings)
    #expect(reopened.current.wave == indicators.wave && reopened.current.settings == indicators.settings)
    #expect(reopened.current.hours.rsi == .regular)
    #expect(reopened.current.chartPanes == [.wave, .study(extra.id), .rsi])
    reopened.current.studies.removeAll()
    #expect(reopened.current.chartPanes == [.wave, .rsi])
    reopened.current.clear()
    #expect(reopened.current.chartPanes.isEmpty && reopened.current.hiddenNative.isEmpty)
    #expect(reopened.current.paneOrder.isEmpty && reopened.current.count == 0)
}
