import CGitURL

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A `git:` URL, as draft-git-uri-scheme.md describes it: a repository, an object in it, or a path in it.
///
/// The C library in CGitURL does all the parsing, printing and converting, and this is a thin layer over it with
/// no URL logic of its own, so Swift and C can't disagree. A `GitURL` holds the parts `git_url_parse()` found,
/// copied into Swift values, and its normal form, which `git_url_format()` printed. To print or convert it, that
/// normal form is parsed into a C struct again, so a `GitURL` only ever holds what the C library made.
public struct GitURL: Sendable, Hashable, CustomStringConvertible {
    /// Which repository the URL names, chosen by its authority.
    public enum Form: String, Sendable, Hashable {
        case current    // git:<object>, no authority
        case local      // git:///path, an empty authority
        case remote     // git://host[:port]/path
    }

    /// What follows the repository: `nil` when the URL names only the repository. In the current form it is
    /// implied: `.object` for `git:<rev>[:<path>]` and `.path` for `git:+/<path>`.
    public enum Separator: String, Sendable, Hashable {
        case object     // /-/<rev>[:<path>]
        case path       // /+/<path>, a path at HEAD
    }

    /// Which kind of range the revision is.
    public enum RevisionRange: String, Sendable, Hashable {
        case twoDot = ".."      // A..B, commits in B not in A
        case threeDot = "..."   // A...B, commits in either, not both
    }

    /// The web hosts a `git:` URL converts to and from.
    public enum WebHost: String, Sendable, Hashable, CaseIterable {
        case github, gitlab, gitiles
    }

    /// A hint from the query, decoded; one written without `=` has the value "".
    public struct Param: Sendable, Hashable {
        public let name: String
        public let value: String

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    /// The line anchor, `#L<start>` or `#L<start>-L<end>`.
    public struct Lines: Sendable, Hashable, CustomStringConvertible {
        public let start: UInt
        public let end: UInt?

        public init(start: UInt, end: UInt? = nil) {
            self.start = start
            self.end = end
        }

        /// As the fragment writes it, without the `#`: `L42` or `L10-L20`.
        public var description: String { end.map { "L\(start)-L\($0)" } ?? "L\(start)" }
    }

    public let form: Form
    /// The host, lowercased; an IPv6 address keeps its brackets.
    public let host: String?
    public let port: Int?
    /// The repository path, decoded, e.g. "/team/app"; `nil` in the current form.
    public let repository: String?
    public let separator: Separator?
    /// The revision, decoded; a range keeps its `..` or `...`.
    public let rev: String?
    public let range: RevisionRange?
    /// The path after `/+/` or after `<rev>:`, decoded. One ending in `/` is a folder; without one it is a file.
    public let path: String?
    /// The hints in the query, in the order written.
    public let params: [Param]
    public let lines: Lines?

    /// The URL in its normal form, as `git_url_format()` prints it.
    public let description: String

    // MARK: - Making one

    /// Parse a `git:` URL, with `git_url_parse()`.
    public init(string: String) throws(GitURLError) {
        try refuseNUL([string], .parse)
        try self.init(.parse) { url, error in string.withCString { git_url_parse(url, $0, error) } }
    }

    /// The `git:` URL of the repository a clone address names, with `git_url_from_clone()`: the user, transport,
    /// port, `.git` and trailing `/` are dropped, so equal repositories have equal URLs.
    public init(cloneAddress: String) throws(GitURLError) {
        try refuseNUL([cloneAddress], .fromClone)
        try self.init(.fromClone) { url, error in cloneAddress.withCString { git_url_from_clone(url, $0, error) } }
    }

    /// The `git:` URL a GitHub, GitLab or gitiles web URL names, or else a clone address, with
    /// `git_url_from_web()`. `defaultBranch` is the remote's HEAD, so a file on it becomes a `/+/` path, and
    /// `refs`, the clone's short ref names, settle where a branch with `/` in it ends.
    public init(webURL: String, defaultBranch: String? = nil, refs: [String] = []) throws(GitURLError) {
        try refuseNUL([webURL, defaultBranch] + refs, .fromWeb)
        try self.init(.fromWeb) { url, error in
            webURL.withCString { address in
                withOptionalCString(defaultBranch) { head in
                    withCStrings(refs) { refs, count in
                        git_url_from_web(url, address, head, refs, count, error)
                    }
                }
            }
        }
    }

    /// Run a C function that fills in a `struct git_url`, then copy what it made and its normal form.
    private init(
        _ operation: GitURLError.Operation,
        _ fill: (UnsafeMutablePointer<git_url>, UnsafeMutablePointer<git_url_error>) -> Int32
    ) throws(GitURLError) {
        var url = git_url()
        var error = git_url_error()
        var out: UnsafeMutablePointer<CChar>?
        git_url_init(&url)
        git_url_error_init(&error)
        defer {
            free(out)
            git_url_release(&url)
            git_url_error_release(&error)
        }

        guard fill(&url, &error) == 0 else {
            throw GitURLError(operation, error)
        }
        guard git_url_format(&url, &out, &error) == 0, let out else {
            throw GitURLError(.format, error)
        }

        func string(_ pointer: UnsafePointer<CChar>?, _ part: String) throws(GitURLError) -> String? {
            guard let pointer else {
                return nil
            }
            // Swift strings are Unicode: refuse a part that decodes to other bytes, rather than change it
            guard let string = String(validatingCString: pointer) else {
                throw GitURLError(operation: operation, message: "the \(part) isn't UTF-8")
            }
            return string
        }

        var params: [Param] = []
        for index in 0 ..< url.params_nr {
            let param = url.params[index]
            params.append(Param(name: try string(param.name, "hint") ?? "", value: try string(param.value, "hint") ?? ""))
        }

        switch url.form {
        case GIT_URL_LOCAL: form = .local
        case GIT_URL_REMOTE: form = .remote
        default: form = .current
        }
        switch url.separator {
        case GIT_URL_SEP_OBJECT: separator = .object
        case GIT_URL_SEP_PATH: separator = .path
        default: separator = nil
        }
        switch url.range {
        case GIT_URL_RANGE_TWO_DOT: range = .twoDot
        case GIT_URL_RANGE_THREE_DOT: range = .threeDot
        default: range = nil
        }
        host = try string(url.host, "host")
        port = url.port == 0 ? nil : Int(url.port)
        repository = try string(url.repo, "repository path")
        rev = try string(url.rev, "revision")
        path = try string(url.path, "path")
        self.params = params
        lines = url.line_start == 0 ? nil : Lines(start: url.line_start, end: url.line_end == 0 ? nil : url.line_end)
        description = try string(out, "URL") ?? ""
    }

    // MARK: - Reading and converting

    /// The value of the first hint called `name`, as `git_url_param()` finds it.
    public func param(_ name: String) -> String? {
        params.first { $0.name == name }?.value
    }

    /// The page of a remote URL on a web host, with `git_url_to_web()`. A `/+/` path on GitLab names
    /// `defaultBranch`, which it then needs. A path ending in `/` is a folder, on GitHub's and GitLab's tree page.
    /// A revision of 7 to 64 hex digits is shown as a commit, unless `refs`, the clone's short ref names, has one
    /// with exactly that name.
    public func webURL(host: WebHost, defaultBranch: String? = nil, refs: [String] = []) throws(GitURLError) -> String {
        try refuseNUL([defaultBranch] + refs, .toWeb)
        let web = switch host {
        case .github: GIT_URL_HOST_GITHUB
        case .gitlab: GIT_URL_HOST_GITLAB
        case .gitiles: GIT_URL_HOST_GITILES
        }
        return try print(.toWeb) { url, out, error in
            withOptionalCString(defaultBranch) { head in
                withCStrings(refs) { refs, count in git_url_to_web(url, web, head, refs, count, out, error) }
            }
        }
    }

    /// An address git can clone the repository from, with `git_url_to_clone()`.
    public func cloneAddress() throws(GitURLError) -> String {
        try print(.toClone) { url, out, error in git_url_to_clone(url, out, error) }
    }

    /// The same object in the repository `repository` names, with `git_url_qualify()`: `git:45ae551` in
    /// `git://github.com/alfwatt/pantheon` is `git://github.com/alfwatt/pantheon/-/45ae551`. Only a URL in the current
    /// form changes; one that already names its repository comes back as it is. What `repository` names in its
    /// repository, and its hints and anchor, are ignored.
    public func qualified(by repository: GitURL) throws(GitURLError) -> GitURL {
        let own = description, other = repository.description
        return try GitURL(.qualify) { url, error in
            var repo = git_url()
            git_url_init(&repo)
            defer { git_url_release(&repo) }
            guard own.withCString({ git_url_parse(url, $0, error) }) == 0,
                  other.withCString({ git_url_parse(&repo, $0, error) }) == 0 else {
                return -1
            }
            return git_url_qualify(url, url, &repo, error)
        }
    }

    /// The short form, with `git_url_abbreviate()`, to show as a link's text in prose while the link goes to this
    /// URL: `git://github.com/alfwatt/pantheon/-/45ae551…` is `git:45ae551`. A full SHA is cut to `digits` (7 when 0),
    /// hints are dropped, and the path and line anchor kept. A URL naming only a repository comes back in full.
    public func abbreviated(digits: Int = 0) throws(GitURLError) -> String {
        let abbrev = max(digits, 0)
        return try print(.abbreviate) { url, out, error in git_url_abbreviate(url, abbrev, out, error) }
    }

    /// A Markdown link for prose, showing the short form and going to this URL:
    /// `[git:45ae551](git://github.com/alfwatt/pantheon/-/45ae551…)`.
    public func markdownLink(digits: Int = 0) throws(GitURLError) -> String {
        "[\(try abbreviated(digits: digits))](\(description))"
    }

    // MARK: - Finding them in text

    /// A `git:` URL in prose, from `GitURL.matches(in:)`.
    public struct Match: Sendable, Hashable {
        /// Where it is in the text: from `git:` to its last character, without trailing punctuation.
        public let range: Range<String.Index>
        /// The URL it is. A prose range, `git:3ebb52b..git:c3a3707`, is the one URL `git:3ebb52b..c3a3707`.
        public let url: GitURL
    }

    /// The `git:` URLs in `text`, in order, as `git_url_find()` finds them: `git:` at the start of a word, up to
    /// whitespace, a quote or a character a URL can't have, without trailing punctuation. Text that starts like one
    /// but doesn't parse, such as "the `git:` scheme", isn't a match.
    public static func matches(in text: String) -> [Match] {
        let bytes = Array(text.utf8)
        var matches: [Match] = []
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else {
                return
            }
            let chars = UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self)
            var url = git_url()
            var error = git_url_error()
            git_url_init(&url)
            git_url_error_init(&error)
            defer {
                git_url_release(&url)
                git_url_error_release(&error)
            }
            var position = 0
            var start = 0, end = 0
            while git_url_find(chars + position, buffer.count - position, &start, &end, &url) == 1 {
                defer { position += end }
                var out: UnsafeMutablePointer<CChar>?
                defer { free(out) }
                // what git_url_find() parsed always prints and parses again
                guard git_url_format(&url, &out, &error) == 0, let out,
                      let found = try? GitURL(string: String(cString: out)) else {
                    continue
                }
                let lower = text.utf8.index(text.startIndex, offsetBy: position + start)
                let upper = text.utf8.index(text.startIndex, offsetBy: position + end)
                matches.append(Match(range: lower ..< upper, url: found))
            }
        }
        return matches
    }

    /// Parse the normal form into a C struct again and run a C function that prints from it.
    private func print(
        _ operation: GitURLError.Operation,
        _ call: (
            UnsafePointer<git_url>, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
            UnsafeMutablePointer<git_url_error>
        ) -> Int32
    ) throws(GitURLError) -> String {
        var url = git_url()
        var error = git_url_error()
        var out: UnsafeMutablePointer<CChar>?
        git_url_init(&url)
        git_url_error_init(&error)
        defer {
            free(out)
            git_url_release(&url)
            git_url_error_release(&error)
        }

        guard description.withCString({ git_url_parse(&url, $0, &error) }) == 0 else {
            throw GitURLError(.parse, error)
        }
        guard call(&url, &out, &error) == 0, let out else {
            throw GitURLError(operation, error)
        }
        return String(cString: out)
    }
}

// MARK: - C strings

/// Refuse a string with a NUL in it, which C would read as a shorter string than the one given.
private func refuseNUL(_ strings: [String?], _ operation: GitURLError.Operation) throws(GitURLError) {
    for string in strings where string?.utf8.contains(0) == true {
        throw GitURLError(operation: operation, message: "NUL character in the input")
    }
}

/// Run `body` with a C copy of `string`, or `NULL`.
private func withOptionalCString<Result>(_ string: String?, _ body: (UnsafePointer<CChar>?) -> Result) -> Result {
    guard let string else {
        return body(nil)
    }
    return string.withCString { body($0) }
}

/// Run `body` with C copies of `strings`, as a `const char *const *` and its count.
private func withCStrings<Result>(
    _ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>?, Int) -> Result
) -> Result {
    var copies: [UnsafePointer<CChar>?] = []
    defer {
        for copy in copies {
            free(UnsafeMutablePointer(mutating: copy))
        }
    }
    for string in strings {
        guard let copy = strdup(string) else {
            fatalError("out of memory") // as the C library dies, with abort()
        }
        copies.append(UnsafePointer(copy))
    }
    return copies.withUnsafeBufferPointer { body($0.baseAddress, $0.count) }
}
