import GitURL
import Testing

/// Fixtures/*.tsv through the Swift wrapper, with the same checks as c/test-git-url's run-fixtures, so the wrapper
/// is shown to copy every field and every error the C library gives.
@Suite("Fixtures")
struct FixtureTests {
    /// The query part of a printed git: URL, without the `?` or the fragment.
    static func query(of string: String) -> String {
        guard let mark = string.firstIndex(of: "?") else {
            return ""
        }
        return String(string[string.index(after: mark)...].prefix { $0 != "#" })
    }

    /// parse.tsv: each url parses into these parts, and prints as `normal` ("=" when that is the url itself),
    /// which parses into the same URL and prints as itself.
    @Test(arguments: try Fixtures.parse())
    func parse(_ row: Row) throws {
        let url = try GitURL(string: row[0])
        let normal = url.description
        let got = [
            row[0],
            url.form.rawValue,
            url.host ?? "",
            url.port.map(String.init) ?? "",
            url.repository ?? "",
            url.separator?.rawValue ?? "",
            url.rev ?? "",
            url.range?.rawValue ?? "",
            url.path ?? "",
            Self.query(of: normal),
            url.lines?.description ?? "",
            normal
        ]
        for column in 1 ..< Fixtures.parseHeader.count {
            let want = column == 11 && row[column] == "=" ? row[0] : row[column]
            #expect(got[column] == want, "\(Fixtures.parseHeader[column])")
        }
        let again = try GitURL(string: normal)
        #expect(again.description == normal, "normal form is stable")
        #expect(again == url, "normal form parses into the same URL")
    }

    /// convert.tsv: `git` converts to `address` on `host` (way ">"), `address` converts back to `git` ("<"), or both
    /// ("=").
    @Test(arguments: try Fixtures.convert())
    func convert(_ row: Row) throws {
        let git = row[0], way = row[1], host = row[2], address = row[3]
        let head = row[4].isEmpty ? nil : row[4]
        let refs = row[5].split(separator: " ").map(String.init)
        let web = GitURL.WebHost(rawValue: host)
        try #require(host == "clone" || web != nil, "host is clone|github|gitlab|gitiles")
        try #require(["=", ">", "<"].contains(way), "way is =|>|<")

        if way != "<" {
            let url = try GitURL(string: git)
            let out = try web.map { (web) throws(GitURLError) in
                try url.webURL(host: web, defaultBranch: head, refs: refs)
            } ?? url.cloneAddress()
            #expect(out == address, "\(host)")
        }
        if way != ">" {
            let url = try web == nil ? GitURL(cloneAddress: address) : GitURL(webURL: address, defaultBranch: head, refs: refs)
            #expect(url.description == git, "git")
        }
    }

    /// invalid.tsv: `op` on `input` fails with exactly `error`, from the C function the op names.
    @Test(arguments: try Fixtures.invalid())
    func invalid(_ row: Row) throws {
        let op = row[0], input = row[1], want = row[2]
        let operation: GitURLError.Operation
        let result: Result<String, GitURLError>
        switch op {
        case "parse":
            operation = .parse
            result = Result { () throws(GitURLError) in try GitURL(string: input).description }
        case "from":
            operation = .fromWeb
            result = Result { () throws(GitURLError) in try GitURL(webURL: input).description }
        case "to-clone":
            operation = .toClone
            let url = try GitURL(string: input)
            result = Result { () throws(GitURLError) in try url.cloneAddress() }
        default:
            let host = try #require(op.hasPrefix("to-") ? GitURL.WebHost(rawValue: String(op.dropFirst(3))) : nil,
                                    "op is parse|from|to-<host>")
            operation = .toWeb
            let url = try GitURL(string: input)
            result = Result { () throws(GitURLError) in try url.webURL(host: host) }
        }
        switch result {
        case let .success(out):
            Issue.record("accepted as \(out); want: \(want)")
        case let .failure(error):
            #expect(error.message == want)
            #expect(error.operation == operation)
        }
    }

    /// qualify.tsv: `url` qualified by `repository` is `qualified`, or fails with the message after "error: ".
    @Test(arguments: try Fixtures.qualify())
    func qualify(_ row: Row) throws {
        let url = try GitURL(string: row[0]), repository = try GitURL(string: row[1]), want = row[2]
        let result = Result { () throws(GitURLError) in try url.qualified(by: repository).description }
        switch (result, want.hasPrefix("error: ")) {
        case let (.success(out), false):
            #expect(out == want)
        case let (.success(out), true):
            Issue.record("accepted as \(out); want: \(want)")
        case let (.failure(error), true):
            #expect(error.message == String(want.dropFirst("error: ".count)))
            #expect(error.operation == .qualify)
        case let (.failure(error), false):
            Issue.record("refused: \(error.message); want: \(want)")
        }
    }

    /// find.tsv: the matches `GitURL.matches(in:)` finds in `text`, in order, and the URL each is.
    @Test(arguments: try Fixtures.find())
    func find(_ row: Row) {
        let text = row[0]
        let matches = GitURL.matches(in: text)
        #expect(matches.map { String(text[$0.range]) }.joined(separator: " | ") == row[1], "matches")
        #expect(matches.map(\.url.description).joined(separator: " | ") == row[2], "urls")
    }

    /// abbreviate.tsv: `url`'s short form, with `abbrev` digits, is `short`; its Markdown link shows that and goes to
    /// the URL.
    @Test(arguments: try Fixtures.abbreviate())
    func abbreviate(_ row: Row) throws {
        let url = try GitURL(string: row[0])
        let digits = Int(row[1]) ?? 0
        #expect(try url.abbreviated(digits: digits) == row[2])
        #expect(try url.markdownLink(digits: digits) == "[\(row[2])](\(url.description))")
    }

    /// examples.uri: every git: URL parses, every git: URL is in parse.tsv, and every URL in the Conversions section
    /// is in convert.tsv, as run-fixtures checks.
    @Test func examples() throws {
        let examples = try Fixtures.examples()
        let parseURLs = Set(try Fixtures.parse().map { $0[0] })
        let convertRows = try Fixtures.convert()
        let convertURLs = Set(convertRows.map { $0[0] })
        let addresses = Set(convertRows.map { $0[3] })
        #expect(examples.count > 50)
        for (line, uri, conversion) in examples {
            if uri.hasPrefix("git:") {
                #expect(throws: Never.self, "examples.uri:\(line)") { _ = try GitURL(string: uri) }
                #expect(parseURLs.contains(uri), "examples.uri:\(line): \(uri) in parse.tsv")
                if conversion {
                    #expect(convertURLs.contains(uri), "examples.uri:\(line): \(uri) in convert.tsv")
                }
            } else {
                #expect(addresses.contains(uri), "examples.uri:\(line): \(uri) in convert.tsv")
            }
        }
    }
}

/// The wrapper's own behaviour, beyond what the fixtures cover.
@Suite("GitURL")
struct GitURLTests {
    @Test func parts() throws {
        let url = try GitURL(string: "git://GitHub.com:9418/alfwatt/pantheon/-/main:src/roman.c?action=reveal&flag#L10-L20")
        #expect(url.form == .remote)
        #expect(url.host == "github.com")
        #expect(url.port == 9418)
        #expect(url.repository == "/alfwatt/pantheon")
        #expect(url.separator == .object)
        #expect(url.rev == "main")
        #expect(url.range == nil)
        #expect(url.path == "src/roman.c")
        #expect(url.params == [.init(name: "action", value: "reveal"), .init(name: "flag", value: "")])
        #expect(url.param("action") == "reveal")
        #expect(url.param("flag") == "")
        #expect(url.param("branch") == nil)
        #expect(url.lines == GitURL.Lines(start: 10, end: 20))
        #expect(url.description == "git://github.com:9418/alfwatt/pantheon/-/main:src/roman.c?action=reveal&flag#L10-L20")
    }

    @Test func errors() {
        #expect(throws: GitURLError(operation: .parse, message: "not a git: URL")) {
            try GitURL(string: "https://github.com/alfwatt/pantheon")
        }
        #expect(throws: GitURLError(operation: .parse, message: "NUL character in the input")) {
            try GitURL(string: "git:main\0evil")
        }
    }

    /// A decoded part that isn't UTF-8 can't be a Swift String without changing it, so it is refused.
    @Test func notUTF8() {
        #expect(throws: GitURLError(operation: .parse, message: "the path isn't UTF-8")) {
            try GitURL(string: "git:main:%FF")
        }
    }

    @Test func refsSplitABranchWithSlash() throws {
        let address = "https://github.com/alfwatt/pantheon/blob/release/2.0/README.md"
        #expect(try GitURL(webURL: address).description == "git://github.com/alfwatt/pantheon/-/release:2.0/README.md")
        #expect(try GitURL(webURL: address, refs: ["main", "release/2.0"]).description
            == "git://github.com/alfwatt/pantheon/-/release/2.0:README.md")
    }
}
