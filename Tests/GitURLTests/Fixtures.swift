import Foundation
import Testing

/// A row of one of the Fixtures/*.tsv files, read as c/test-git-url reads them.
struct Row: Sendable, CustomTestStringConvertible {
    let file: String
    let line: Int
    let fields: [String]

    subscript(index: Int) -> String { fields[index] }

    var testDescription: String { "\(file):\(line) \(fields[0])" }
}

/// The repository's Fixtures folder, shared with the C tests, found from this file's path.
enum Fixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // GitURLTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures", isDirectory: true)

    struct Problem: Error, CustomStringConvertible {
        let description: String
    }

    static func lines(_ name: String) throws -> [(number: Int, text: String)] {
        let text = try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" {
            lines.removeLast()
        }
        return lines.enumerated().map { (number: $0.offset + 1, text: $0.element.hasSuffix("\r") ? String($0.element.dropLast()) : $0.element) }
    }

    /// The rows of a .tsv file: blank lines and `#` comments are skipped, the first other line must be `header`,
    /// and each row is padded with "" to as many fields as the header has.
    static func rows(_ name: String, header: [String]) throws -> [Row] {
        var rows: [Row] = []
        var sawHeader = false
        for (number, text) in try lines(name) where !text.isEmpty && !text.hasPrefix("#") {
            var fields = text.components(separatedBy: "\t")
            guard fields.count <= header.count else {
                throw Problem(description: "\(name):\(number): more than \(header.count) fields")
            }
            fields += Array(repeating: "", count: header.count - fields.count)
            if !sawHeader {
                guard fields == header else {
                    throw Problem(description: "\(name):\(number): header must be: \(header.joined(separator: "\t"))")
                }
                sawHeader = true
                continue
            }
            rows.append(Row(file: name, line: number, fields: fields))
        }
        guard sawHeader else {
            throw Problem(description: "\(name): no header")
        }
        return rows
    }

    static let parseHeader = [
        "url", "form", "host", "port", "repository", "separator", "rev", "range", "path", "query", "lines", "normal"
    ]
    static let convertHeader = ["git", "way", "host", "address", "head", "refs"]
    static let invalidHeader = ["op", "input", "error"]
    static let qualifyHeader = ["url", "repository", "qualified"]
    static let findHeader = ["text", "matches", "urls"]
    static let abbreviateHeader = ["url", "abbrev", "short"]

    static func parse() throws -> [Row] { try rows("parse.tsv", header: parseHeader) }
    static func convert() throws -> [Row] { try rows("convert.tsv", header: convertHeader) }
    static func invalid() throws -> [Row] { try rows("invalid.tsv", header: invalidHeader) }
    static func qualify() throws -> [Row] { try rows("qualify.tsv", header: qualifyHeader) }
    static func find() throws -> [Row] { try rows("find.tsv", header: findHeader) }
    static func abbreviate() throws -> [Row] { try rows("abbreviate.tsv", header: abbreviateHeader) }

    /// examples.uri's URLs, and whether each is in its Conversions section.
    static func examples() throws -> [(line: Int, uri: String, conversion: Bool)] {
        var examples: [(line: Int, uri: String, conversion: Bool)] = []
        var conversions = false
        for (number, text) in try lines("examples.uri") {
            if text.hasPrefix("#") {
                if text.contains("---- Conversions ----") {
                    conversions = true
                }
            } else if !text.isEmpty {
                examples.append((number, text, conversions))
            }
        }
        return examples
    }
}
