import Foundation

struct StudyPlot {
    let instance: StudyInstance
    let program: StudyProgram
    let pane: Bool
    var lines = [PriceLine]()
    var markers = [String: [Double?]]()
    var error: String?
    var rsiPoints: [RSISettings.Point?]?
    var axis = PaneScale(center: 0, span: 2)
    var panel: OscillatorPane { .study(instance.id) }

    static func calculate(
        _ studies: [StudyInstance], _ inputs: SessionBars, item: Instrument,
        interval: Interval, now: Int
    ) -> [StudyPlot] {
        let calendar = BarBuilder(item, interval, simulate: false)
        var plots = [StudyPlot]()
        for study in studies where study.enabled && (study.visibility == nil || study.visibility == interval) {
            guard !Task.isCancelled, let program = study.program else { continue }
            let session = study.session.hours(on: inputs.hours)
            let bars = inputs.bars(session)
            let closed =
                bars.last.map { calendar.closeTime(for: $0.time, hours: session, demo: false) + 8 <= now } ?? false
            let result = StudyEngine.run(
                study, bars: bars, item: item, frame: interval, hours: session, confirmed: closed)
            var plot = StudyPlot(
                instance: study, program: program, pane: (study.placement ?? program.placement) == .pane)
            plot.error = result.error
            if !program.outputs.contains(where: { result.latest($0.id) != nil }) {
                plot.error = result.error ?? "Waiting for history or inputs"
            }
            if plot.pane, study.isRSI, let strength = result.values["strength"], let signal = result.values["signal"] {
                let points = zip(strength, signal).map { value, ema -> RSISettings.Point? in
                    guard let value, let ema else { return nil }
                    return RSISettings.Point(value: value, ema: ema)
                }
                plot.rsiPoints = inputs.project(points, from: session)
            }
            for (i, output) in program.outputs.enumerated() where !study.hidden.contains(output.id) {
                guard var values = result.values[output.id] else { continue }
                if output.kind == .marker || output.kind == .event {
                    if !closed && !values.isEmpty { values[values.count - 1] = nil }
                    plot.markers[output.id] = inputs.project(values, from: session)
                } else if output.draws {
                    let line = PriceLine(
                        title: output.id, color: study.color(output.id, at: i),
                        values: inputs.project(values, from: session), session: session)
                    plot.lines.append(line)
                }
            }
            plots.append(plot)
        }
        return plots
    }

    mutating func fit(_ indices: ClosedRange<Int>) {
        if rsiPoints != nil {
            axis = PaneScale(center: 50, span: 100)
            return
        }
        var low = Double.infinity
        var high = -Double.infinity
        for line in lines {
            if program.outputs.contains(where: { $0.id == line.title && $0.kind == .histogram }) {
                low = min(low, 0)
                high = max(high, 0)
            }
            for i in indices {
                if let v = line.values[i] {
                    low = min(low, v)
                    high = max(high, v)
                }
            }
        }
        if low <= high { axis = PaneScale(center: (high + low) / 2, span: max(0.00001, (high - low) * 1.12)) }
    }

    var overlays: [PriceLine] {
        guard !pane else { return [] }
        return lines.map { line in
            PriceLine(
                title: instance.title + (lines.count == 1 ? "" : " " + line.title),
                color: line.color, values: line.values, session: line.session,
                dashed: instance.dashed?.contains(line.title) == true
                    || program.steps.contains { $0.id == line.title && $0.kind == .level })
        }
    }
}
