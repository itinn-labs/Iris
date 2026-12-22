import Foundation

extension Candle {
    var validHistory: Bool {
        (0..<4_102_444_800).contains(time) && low > 0 && high < 1e12 &&
        low <= min(open, close) && max(open, close) <= high && open.isFinite && close.isFinite &&
        volume >= 0 && volume.isFinite
    }
}

struct CandleCSV: Codable, Equatable, Sendable {
    let id: UUID
    let interval: Interval
    let count: Int

    func file(in directory: URL) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

    static func parse(_ text: String, instrument: Instrument, interval: Interval) throws -> [Candle] {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        func fields(_ line: Substring) -> [String] {
            line.split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"\u{feff}")))
            }
        }
        let header = fields(lines.first ?? "").map { $0.lowercased() }
        guard let time = header.firstIndex(where: { ["date", "datetime", "timestamp", "time"].contains($0) }),
              let open = header.firstIndex(of: "open"), let high = header.firstIndex(of: "high"),
              let low = header.firstIndex(of: "low"), let close = header.firstIndex(of: "close"),
              Set(header).count == header.count else {
            throw HistoryError(message: "Expected a CSV header with time, open, high, low, close and optional volume.")
        }
        let volume = header.firstIndex(of: "volume")
        let dateColumn = header.firstIndex(of: "date")
        let clockColumn = header.firstIndex(of: "time")
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = instrument.zone
        local.dateFormat = "yyyy-MM-dd HH:mm:ss"
        local.isLenient = false
        func stamp(_ value: String) -> Int? {
            if let raw = Int(value), value.count == 10 || value.count == 13 {
                return value.count == 13 ? raw / 1000 : raw
            }
            if value.contains("T"), let date = iso.date(from: value) ?? fractional.date(from: value) {
                return Int(date.timeIntervalSince1970)
            }
            var value = value.replacingOccurrences(of: "T", with: " ")
            if value.count == 10 && !interval.isIntraday { value += " 00:00:00" }
            if value.count == 16 { value += ":00" }
            guard let date = local.date(from: value), local.string(from: date) == value else { return nil }
            return Int(date.timeIntervalSince1970)
        }

        var rows = [Candle]()
        for (index, line) in lines.enumerated() where index > 0 && !line.allSatisfy(\.isWhitespace) {
            let f = fields(line)
            let error = HistoryError(message: "Invalid time, price or volume on CSV row \(index + 1). Check the source interval.")
            guard f.count == header.count else { throw error }
            let value: String
            if let dateColumn, let clockColumn {
                value = f[dateColumn] + " " + f[clockColumn]
            } else {
                value = f[time]
            }
            guard let raw = stamp(value), (0..<4_102_444_800).contains(raw),
                  raw % 60 == 0, let o = Double(f[open]), let h = Double(f[high]),
                  let l = Double(f[low]), let c = Double(f[close]) else { throw error }
            // Some daily exports encode the trading date as midnight UTC.
            let date = raw.isMultiple(of: 86400) ? raw + 43200 : raw
            let t = interval.isIntraday ? raw : Interval.day.calendarStart(date, zone: instrument.zone)
            let bar = Candle(time: t, open: o, high: h, low: l, close: c,
                             volume: volume.map { Double(f[$0]) ?? -1 } ?? 0)
            guard bar.validHistory else { throw error }
            rows.append(bar)
        }
        guard !rows.isEmpty else { throw HistoryError(message: "The CSV has no candles.") }
        rows.sort { $0.time < $1.time }
        for (a, b) in zip(rows, rows.dropFirst()) {
            guard b.time > a.time else { throw HistoryError(message: "Duplicate candle time. Check the CSV interval.") }
            if interval.isIntraday && b.time - a.time < interval.seconds {
                throw HistoryError(message: "Candles overlap. Choose the CSV’s original interval.")
            }
        }
        return rows
    }

    static func save(_ url: URL, instrument: Instrument, interval: Interval, directory: URL) async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let rows = try parse(String(contentsOf: url, encoding: .utf8), instrument: instrument, interval: interval)
            let entry = Self(id: UUID(), interval: interval, count: rows.count)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(rows).write(to: entry.file(in: directory), options: .atomic)
            return entry
        }.value
    }

    func read(in directory: URL) async throws -> [Candle] {
        try await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: file(in: directory)),
                  let bars = try? JSONDecoder().decode([Candle].self, from: data), bars.count == count,
                  bars.allSatisfy(\.validHistory), zip(bars, bars.dropFirst()).allSatisfy({ $0.time < $1.time }) else {
                throw HistoryError(message: "Cannot read this import. Import the CSV again in Settings.")
            }
            return bars
        }.value
    }
}
