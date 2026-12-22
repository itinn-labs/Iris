// Run from the repository root with swift Packaging/WaveCalendar.swift 2027.
// Review the annual schedule against BLS revisions before changing the offline snapshot.
import Foundation
import PDFKit

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard let year = CommandLine.arguments.dropFirst().first.flatMap(Int.init) else {
    stop("Provide the calendar year.")
}

func download(_ url: String) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(from: URL(string: url)!)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { stop("Could not read \(url)") }
    return data
}

func dates() async throws -> ([Int], [Int]) {
    let omb = "https://www.whitehouse.gov/omb/information-resources/guidance/us-principal-federal-economic-indicators/"
    let index = String(decoding: try await download(omb), as: UTF8.self)
    let link = try Regex("https://www\\.whitehouse\\.gov/wp-content/uploads/[0-9/]+/FY\(year)-PFEI\\.pdf")
    guard let match = index.firstMatch(of: link),
          let pdf = PDFDocument(data: try await download(String(index[match.range])))?.string,
          pdf.contains("INDICATORS FOR \(year)") else { stop("Annual OMB schedule unavailable.") }
    let rows = pdf.components(separatedBy: .newlines)
    var morning = [Int]()
    for name in ["The Employment Situation", "Consumer Price Index"] {
        guard let i = rows.firstIndex(of: name), rows.indices.contains(i + 2) else { stop("Missing \(name).") }
        let days = rows[i + 2].split(separator: " ").compactMap { Int($0) }
        guard days.count == 12 else { stop("Incomplete schedule for \(name).") }
        for (i, day) in days.enumerated() { morning.append(year * 10000 + (i + 1) * 100 + day) }
    }

    let fed = "https://www.federalreserve.gov/monetarypolicy/fomccalendars.htm"
    let page = String(decoding: try await download(fed), as: UTF8.self)
    guard let heading = page.range(of: "\(year) FOMC Meetings"),
          let end = page[heading.upperBound...].range(of: "panel-footer") else { stop("No Fed schedule for \(year).") }
    let meetings = page[heading.upperBound..<end.lowerBound].components(separatedBy: "fomc-meeting__month")
    guard meetings.count == 9 else { stop("Check the number of Fed meetings manually.") }
    var decisions = [Int]()
    for row in meetings.dropFirst() where !row.contains("Monetary Policy Strategy Meeting") {
        guard let month = Locale(identifier: "en_US").calendar.monthSymbols.firstIndex(where: { row.contains(">\($0)<") }),
              let day = row.firstMatch(of: #/>[0-9]+-([0-9]+)\*?</#).flatMap({ Int($0.1) }) else {
            stop("Unrecognized Fed meeting format.")
        }
        decisions.append(year * 10000 + (month + 1) * 100 + day)
    }
    guard Set(morning).count == 24, (7...8).contains(Set(decisions).count),
          Set(morning).isDisjoint(with: decisions) else { stop("Review missing or overlapping dates manually.") }
    return (morning.sorted(), decisions)
}

do {
    let (morning, decisions) = try await dates()
    print("CPI and jobs\n" + morning.map(String.init).joined(separator: ", "))
    print("Fed decisions\n" + decisions.map(String.init).joined(separator: ", "))
} catch {
    stop(error.localizedDescription)
}
