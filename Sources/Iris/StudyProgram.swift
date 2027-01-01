import Foundation
import os

struct StudyError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// Packages describe computations. They have no object bindings, I/O or callbacks into the app.
struct StudyProgram: Sendable {
    enum Placement: String, Codable, CaseIterable { case overlay, pane }
    enum Kind: String { case series, line, level, histogram, marker, flag, event, higher }
    struct Parameter: Identifiable {
        let id: String
        let initial, low, high: Double
        var whole: Bool
        var toggle: Bool
        func contains(_ value: Double) -> Bool {
            (low...high).contains(value) && (!whole || value.rounded() == value)
        }
    }
    struct Output: Identifiable {
        let id: String
        let kind: Kind
        let expression: Expr
        let line: Int
        let minutes: Int?
        var draws: Bool { [.line, .level, .histogram, .marker].contains(kind) }
        var signal: Bool { [.flag, .marker, .event].contains(kind) }
    }
    struct Function {
        let args: [String]
        let body: Expr
    }
    let id, title: String
    let version: Int
    var placement = Placement.overlay
    var warmupMinutes = 0
    var inputs = [Parameter]()
    var functions = [String: Function]()
    var steps = [Output]()
    var fills = [(String, String)]()
    var outputs: [Output] { steps.filter { $0.kind != .series && $0.kind != .higher } }
    var requirements: [String] {
        var result = ["candles"]
        if warmupMinutes > 0 { result.append("warmup-\(warmupMinutes)") }
        if steps.contains(where: { $0.expression.uses("volume") }) { result.append("volume") }
        if steps.contains(where: { $0.expression.uses("newSession") }) { result.append("sessions") }
        return result + Set(steps.compactMap(\.minutes)).sorted().map { "higher-\($0)" }
    }
    static let prices: Set<String> = ["open", "high", "low", "close", "volume", "time", "newSession", "index", "tr"]
    static let operators = [
        "abs": 1, "sqrt": 1, "log": 1, "min": 2, "max": 2, "pow": 2, "if": 3, "nz": 2,
        "fold": 3, "highest": 2, "lowest": 2, "mean": 2, "stdev": 2, "crossUp": 2, "crossDown": 2,
        "ema": 2, "sma": 2, "rsi": 2, "rma": 2,
    ]

    // Display labels and scanner sort keys consult the same parsed package frequently.
    private static let parsed = OSAllocatedUnfairLock(initialState: [String: StudyProgram]())
    static func compile(_ source: String) throws -> StudyProgram {
        if let hit = parsed.withLock({ $0[source] }) { return hit }
        let program = try StudyProgram(source)
        parsed.withLock { entries in
            if entries.count >= 128 { entries.removeAll(keepingCapacity: true) }
            entries[source] = program
        }
        return program
    }

    var previewInterval: Interval {
        steps.compactMap(\.minutes).allSatisfy { $0.isMultiple(of: 5) } ? .five : .minute
    }

    init(_ text: String) throws {
        guard text.utf8.count <= 32768 else { throw StudyError("Limit the source to 32 KB.") }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map {
            String($0.prefix(while: { $0 != "#" })).trimmingCharacters(in: .whitespaces)
        }
        let header = lines.first?.split(separator: " ", maxSplits: 4).map(String.init) ?? []
        guard header.count == 5, header[0] == "iris", header[1] == "1", Self.valid(header[2]),
            let v = Int(header[3]), (1...999999).contains(v), header[4].count <= 80
        else {
            throw StudyError("Line 1 · Expected iris 1 identifier version Display name")
        }
        id = header[2]
        version = v
        title = header[4]
        var names = Self.prices
        let locals: Set<String> = ["prev", "i", "acc", "neg"]
        for (index, line) in lines.enumerated().dropFirst() where !line.isEmpty {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let words = parts[0].split(whereSeparator: \.isWhitespace).map(String.init)
            let command = words.first ?? ""
            func error(_ message: String) -> StudyError { StudyError("Line \(index + 1) · \(message)") }
            if words.count == 1, parts.count == 1, let whereTo = Placement(rawValue: command) {
                placement = whereTo
                continue
            }
            if command == "fill", words.count == 3, parts.count == 1, fills.count < 8,
                words.dropFirst().allSatisfy({ name in steps.contains { $0.id == name && $0.draws } })
            {
                fills.append((words[1], words[2]))
                continue
            }
            if command == "warmup" {
                guard words.count == 2, parts.count == 1, warmupMinutes == 0,
                      let minutes = Int(words[1]), (1...43200).contains(minutes) else {
                    throw error("Declare warmup once, in minutes from 1 to 43,200.")
                }
                warmupMinutes = minutes
                continue
            }
            let higher = command == "higher"
            guard words.count >= (higher ? 3 : 2) else { throw error("Missing declaration or name.") }
            let name = words[higher ? 2 : 1]
            guard Self.valid(name), !names.contains(name), !locals.contains(name),
                functions[name] == nil, Self.operators[name] == nil
            else { throw error("Invalid or repeated name \(name).") }
            if command == "toggle", words.count == 3, parts.count == 1, inputs.count < 32,
                let literal = Double(words[2]), literal == 0 || literal == 1
            {
                inputs.append(Parameter(id: name, initial: literal, low: 0, high: 1, whole: true, toggle: true))
                names.insert(name)
                continue
            }
            if command == "input" || command == "integer" {
                guard words.count == 5, parts.count == 1, inputs.count < 32,
                    let initial = Double(words[2]), let low = Double(words[3]), let high = Double(words[4]),
                    low >= -1e9, high <= 1e9, low <= initial, initial <= high
                else {
                    throw error("Expected input name default minimum maximum.")
                }
                if command == "integer" && [initial, low, high].contains(where: { $0 != $0.rounded() }) {
                    throw error("Use whole numbers for this input.")
                }
                inputs.append(
                    Parameter(
                        id: name, initial: initial, low: low, high: high, whole: command == "integer", toggle: false))
                names.insert(name)
                continue
            }
            guard parts.count == 2, parts[1].utf8.count <= 1024 else {
                throw error("Expected = and a formula up to 1024 bytes.")
            }
            let args = Array(words.dropFirst(2))
            var allowed = higher ? Self.prices.union(inputs.map(\.id)) : names
            if command == "fn" {
                guard functions.count < 32, args.count <= 12, Set(args).count == args.count,
                    args.allSatisfy(Self.valid), locals.isDisjoint(with: args)
                else { throw error("Invalid function parameters.") }
                allowed = Set(args)
            } else {
                allowed.insert("prev")
            }
            do {
                var parser = try Parser(String(parts[1]), names: allowed, functions: functions)
                let expression = try parser.parse()
                if command == "fn" {
                    functions[name] = Function(args: args, body: expression)
                } else {
                    guard let kind = Kind(rawValue: command), words.count == (higher ? 3 : 2), steps.count < 48 else {
                        throw StudyError("Unknown declaration or too many series.")
                    }
                    let minutes = higher ? Int(words[1]) : nil
                    if higher && !(2...1440).contains(minutes ?? 0) {
                        throw StudyError("Use 2–1440 minutes for higher.")
                    }
                    steps.append(
                        Output(id: name, kind: kind, expression: expression, line: index + 1, minutes: minutes))
                    names.insert(name)
                }
            } catch let problem { throw error(problem.localizedDescription) }
        }
        guard !outputs.isEmpty else { throw StudyError("Declare at least one visible output, flag or event.") }
    }

    private static func valid(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter, name.utf8.count <= 48 else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    indirect enum Expr: Sendable {
        case number(Double)
        case variable(String)
        case lag(String, Expr)
        case call(String, [Expr])
    }

    private struct Parser {
        var tokens = [String]()
        var cursor = 0
        var token: String { cursor < tokens.count ? tokens[cursor] : "" }
        let names: Set<String>
        let functions: [String: Function]
        var loops = 0

        init(_ text: String, names: Set<String>, functions: [String: Function]) throws {
            self.names = names
            self.functions = functions
            var tail = text[...]
            while let first = tail.first {
                if first.isWhitespace {
                    tail.removeFirst()
                    continue
                }
                let word = tail.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_") }
                if !word.isEmpty {
                    tokens.append(String(word))
                    tail = tail.dropFirst(word.count)
                } else {
                    let pair = String(tail.prefix(2))
                    if ["==", "!=", ">=", "<=", "&&", "||"].contains(pair) {
                        tokens.append(pair)
                        tail = tail.dropFirst(2)
                    } else {
                        tokens.append(String(tail.removeFirst()))
                    }
                }
                guard tokens.count <= 128 else { throw StudyError("Split the formula into shorter statements.") }
            }
        }

        mutating func take(_ s: String) -> Bool {
            guard token == s else { return false }
            cursor += 1
            return true
        }

        mutating func parse() throws -> Expr {
            let expression = try read(0, 0)
            guard token.isEmpty else { throw StudyError("Unexpected token \(token).") }
            return expression
        }

        static let priority = [
            "||": 1, "&&": 2, "==": 3, "!=": 3, ">": 4, "<": 4, "<=": 4, ">=": 4,
            "+": 5, "-": 5, "*": 6, "/": 6, "%": 6,
        ]

        mutating func read(_ minimum: Int, _ depth: Int) throws -> Expr {
            guard depth < 24, !token.isEmpty else { throw StudyError("Incomplete expression or too much nesting.") }
            let name = token
            cursor += 1
            var lhs: Expr
            if let value = Double(name), value.isFinite {
                lhs = .number(value)
            } else if name == "-" || name == "!" {
                lhs = .call(name == "-" ? "neg" : "!", [try read(7, depth + 1)])
            } else if name == "(" {
                lhs = try read(0, depth + 1)
                guard take(")") else { throw StudyError("Expected ).") }
            } else if take("(") {
                guard let count = StudyProgram.operators[name] ?? functions[name]?.args.count else {
                    throw StudyError("Unknown function \(name).")
                }
                var args = [Expr]()
                for n in 0..<count {
                    if n > 0 && !take(",") { throw StudyError("Expected \(count) arguments for \(name).") }
                    if name == "fold" && n == 2 { loops += 1 }
                    args.append(try read(0, depth + 1))
                    if name == "fold" && n == 2 { loops -= 1 }
                }
                guard take(")") else { throw StudyError("Expected ) after \(name).") }
                lhs = .call(name, args)
            } else {
                guard names.contains(name) || (loops > 0 && ["i", "acc"].contains(name)) else {
                    throw StudyError("Unknown name \(name). Use an earlier declaration.")
                }
                if take("[") {
                    lhs = .lag(name, try read(0, depth + 1))
                    guard take("]") else { throw StudyError("Expected ].") }
                } else {
                    lhs = .variable(name)
                }
            }
            while let rank = Self.priority[token], rank >= minimum {
                let op = token
                cursor += 1
                lhs = .call(op, [lhs, try read(rank + 1, depth + 1)])
            }
            return lhs
        }
    }
}
