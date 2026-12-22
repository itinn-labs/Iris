import Foundation

extension Instrument {
    // Local date index, with the CME evening session assigned to the next day.
    func historyDay(_ stamp: Int) -> Int {
        let offset = zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(stamp)))
        return (stamp + offset + (isFuture ? 7 * 3600 : 0)) / 86400
    }
}

/// A provider returns source candles strictly before the boundary. The last bar
/// of the real-time subscription is never replaced by a historical page.
struct HistorySource {
    struct Key: Hashable, Sendable {
        let provider: String
        let listing: String
        let contract: String
        let interval: Interval

        var prefix: String {
            let parts = [provider, listing, contract, interval.rawValue]
            let data = Data(parts.joined(separator: "\0").utf8)
            return data.base64EncodedString().replacingOccurrences(of: "/", with: "_") + "."
        }
    }

    let key: Key? // Simulated data stays in memory.
    let fetch: @MainActor (Candle) async throws -> [Candle]

    @MainActor
    func page(before first: Candle, cache: HistoryCache, refresh: Bool = false) async throws -> [Candle] {
        if let key, !refresh, let hit = await cache.read(key, before: first.time) { return hit }
        try Task.checkCancellation()
        let raw = try await fetch(first)
        try Task.checkCancellation()
        var page = Series()
        for bar in raw.sorted(by: { $0.time < $1.time }) where bar.time < first.time { page.put(bar) }
        if let key { await cache.write(page.candles, for: key, before: first.time) }
        return page.candles
    }
}

/// Each file covers [first, before). A sliding initial request can reuse the
/// overlapping prefix of yesterday's page without bridging an unqueried gap.
actor HistoryCache {
    static let shared = HistoryCache(directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Edition.directory + "/ChartHistory-v1", isDirectory: true))

    private let directory: URL
    private let files = FileManager.default
    private let lifetime: TimeInterval = 30 * 86400

    init(directory: URL) { self.directory = directory }

    private struct Page {
        let file: URL
        let start, end: Int
        let modified: Date
        let size: Int
    }

    // Clearing or expiring history must never remove directories or unrelated files.
    private func entries(_ key: HistorySource.Key? = nil) -> [Page] {
        let prefix = key?.prefix
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let urls = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        return (urls ?? []).compactMap { file in
            let name = file.lastPathComponent
            if let prefix, !name.hasPrefix(prefix) { return nil }
            let parts = name.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, let start = Int(parts[1]), let end = Int(parts[2]), start < end,
                  let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.isSymbolicLink == false, let date = values.contentModificationDate else { return nil }
            if prefix == nil {
                guard let decoded = Data(base64Encoded: parts[0].replacingOccurrences(of: "_", with: "/")),
                      decoded.split(separator: 0, omittingEmptySubsequences: false).count == 4 else { return nil }
            }
            return Page(file: file, start: start, end: end, modified: date, size: values.fileSize ?? 0)
        }.sorted { $0.modified > $1.modified }
    }

    private func pages(_ key: HistorySource.Key) -> [Page] {
        entries(key).filter { $0.modified.timeIntervalSinceNow > -lifetime }
    }

    private func decode(_ page: Page) -> [Candle]? {
        guard let data = try? Data(contentsOf: page.file),
              let bars = try? JSONDecoder().decode([Candle].self, from: data),
              bars.first?.time == page.start, let last = bars.last, last.time < page.end,
              zip(bars, bars.dropFirst()).allSatisfy({ $0.time < $1.time }) else {
            try? files.removeItem(at: page.file)
            return nil
        }
        return bars
    }

    // A preview can use the newest recent page. A merge always needs an
    // explicit covered boundary, even when the last trade was hours ago.
    func read(_ key: HistorySource.Key, before: Int? = nil) -> [Candle]? {
        let now = Int(Date.now.timeIntervalSince1970)
        var matches = pages(key)
        if before == nil { matches.sort { $0.end > $1.end } }
        for page in matches {
            if Task.isCancelled { return nil }
            if let before {
                guard page.start < before, before <= page.end else { continue }
            } else if page.end > now || page.end < now - Int(lifetime) { continue }
            guard let bars = decode(page) else { continue }
            guard let before else { return bars }
            return Array(bars.prefix { $0.time < before })
        }
        return nil
    }

    // Request through the last cached session, including that session for
    // corrections. Weekends don't add sessions. Holidays can add extra overlap.
    func overlapDays(_ key: HistorySource.Key, instrument: Instrument, until: Int, limit: Int) -> Int? {
        guard let end = pages(key).map(\.end).filter({ $0 <= until }).max(),
              until - end <= (limit * 2 + 2) * 86400 else { return nil }
        let start = instrument.historyDay(end), finish = instrument.historyDay(until)
        guard start <= finish else { return nil }
        // The Unix epoch was Thursday. Count weekdays after the cached day.
        let sessions = 1 + ((start + 1)..<(finish + 1)).filter { ($0 + 3) % 7 < 5 }.count
        return sessions <= limit ? sessions : nil
    }

    private func save(_ bars: [Candle], prefix: String, end: Int, modified: Date? = nil) throws {
        guard let first = bars.first else { return }
        let file = directory.appendingPathComponent(prefix + "\(first.time).\(end)")
        // Older versions wrote overlapping pages. If two trims land on the
        // same file, a stale page must not overwrite a newer correction.
        if let modified, let saved = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           saved >= modified { return }
        try JSONEncoder().encode(bars).write(to: file, options: .atomic)
        if let modified { try files.setAttributes([.modificationDate: modified], ofItemAtPath: file.path) }
    }

    func write(_ bars: [Candle], for key: HistorySource.Key, before: Int) {
        guard !Task.isCancelled, let first = bars.first, let last = bars.last, last.time < before,
              zip(bars, bars.dropFirst()).allSatisfy({ $0.time < $1.time }) else { return }
        let existing = pages(key)
        let prefix = key.prefix
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try save(bars, prefix: prefix, end: before)
            // Keep only uncovered fragments and preserve their original expiry.
            for page in existing where page.start < before && page.end > first.time {
                if page.start == first.time && page.end == before { continue }
                if page.start < first.time || page.end > before {
                    guard let prior = decode(page) else { continue }
                    if page.start < first.time {
                        try save(Array(prior.prefix { $0.time < first.time }), prefix: prefix, end: first.time, modified: page.modified)
                    }
                    if page.end > before {
                        try save(Array(prior.drop { $0.time < before }), prefix: prefix, end: page.end, modified: page.modified)
                    }
                }
                try? files.removeItem(at: page.file)
            }
        } catch { return } // A full or unavailable cache must not interrupt the feed.
        var bytes = 0
        for page in entries() {
            bytes += page.size
            if bytes > 128 * 1024 * 1024 || page.modified.timeIntervalSinceNow <= -lifetime {
                try? files.removeItem(at: page.file)
            }
        }
    }

    // Coalesce consecutive closes without continually extending the lifetime
    // of old history or writing a separate file for every one-minute bar.
    func closed(_ bar: Candle, for key: HistorySource.Key, before: Int) {
        // A live update confirms the prior candle closed, but doesn't prove
        // that any skipped intervals were empty. Leave those for a history query.
        let end = min(before, bar.time + key.interval.seconds)
        var recent = [Candle]()
        if let page = pages(key).first(where: { $0.end == bar.time }),
           page.modified.timeIntervalSinceNow > -86400, end - page.start <= 7 * 86400,
           let prior = decode(page) { recent = prior }
        recent.append(bar)
        write(recent, for: key, before: end)
    }

    func clear(_ key: HistorySource.Key) {
        for page in entries(key) { try? files.removeItem(at: page.file) }
    }
}

struct HistoryError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension HistorySource {
    /// Refresh the loaded range as one operation. Leave the old chart intact
    /// if any page fails. Each boundary comes from the actual response.
    @MainActor
    func reload(from start: Int, before last: Candle, cache: HistoryCache) async throws -> [Candle] {
        if let key { await cache.clear(key) }
        var boundary = last
        var pages = [[Candle]]()
        while boundary.time > start {
            let page = try await page(before: boundary, cache: cache, refresh: true)
            guard let first = page.first else { throw HistoryError(message: "Incomplete history") }
            pages.append(page)
            boundary = first
        }
        return pages.reversed().flatMap { $0 }.filter { $0.time >= start }
    }
}
