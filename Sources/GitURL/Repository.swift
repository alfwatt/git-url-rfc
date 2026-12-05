import Foundation

extension GitURL {
    /// The `git:` URL of the repository at `directory`, read from its git config without running git, so it works
    /// in a sandbox and on iOS with no more than read access to the repository.
    ///
    /// - `directory` is a working tree with a `.git` folder; a linked worktree or submodule, whose `.git` file
    ///   points to its git directory, and `commondir` from there to the config; or a bare repository.
    /// - The URL is the remote's: `origin`, or the only remote there is, after `url.<base>.insteadOf` rewriting,
    ///   converted as `GitURL(cloneAddress:)` does, e.g. `git@github.com:alfwatt/pantheon.git` is
    ///   `git://github.com/alfwatt/pantheon`.
    /// - With no remote, or several and none called `origin`, it's the repository's path, `git:///<path>`.
    ///
    /// Only the repository's own config file is read. `insteadOf` rules in the user's global config
    /// (`~/.gitconfig` or `~/.config/git/config`), where they usually live, and in the system config aren't seen,
    /// so with one of those the URL is made from the remote's address as written, not as git rewrites it. Nor are
    /// the config's `include` and `includeIf` files read. `Resolver` matches a clone by either address, so the URL
    /// still resolves to this repository there.
    public init(repositoryAt directory: URL) throws(GitURLError) {
        let directory = directory.standardized
        let config = try GitConfig(repositoryAt: directory)
        let remotes = config.remotes
        let remote = remotes.first { $0.name == "origin" } ?? (remotes.count == 1 ? remotes.first : nil)
        if let remote {
            try self.init(cloneAddress: config.rewritten(remote.url))
        } else {
            try self.init(cloneAddress: directory.path)
        }
    }
}

/// What `GitURL(repositoryAt:)` needs from a repository's git config: its remotes' URLs and `insteadOf` rewrites,
/// read with git's syntax (`git help config`, CONFIGURATION FILE).
struct GitConfig {
    struct Remote: Equatable {
        let name: String
        let url: String
    }

    /// The remotes with a URL, in the order the config first gives one.
    private(set) var remotes: [Remote] = []
    /// `url.<base>.insteadOf <prefix>`, as (prefix, base) pairs.
    private(set) var insteadOf: [(prefix: String, base: String)] = []

    init(repositoryAt directory: URL) throws(GitURLError) {
        let gitDirectory = try Self.gitDirectory(of: directory)
        var common = gitDirectory
        if let text = Self.read(gitDirectory.appendingPathComponent("commondir")) {
            let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
            common = Self.resolve(path, against: gitDirectory)
        }
        self.init(text: Self.read(common.appendingPathComponent("config")) ?? "")
    }

    /// Only `insteadOf` rewrites, as (prefix, base) pairs, e.g. as git lists them from every config file it reads.
    init(insteadOf: [(prefix: String, base: String)]) {
        self.insteadOf = insteadOf
    }

    init(text: String) {
        for entry in Self.entries(text) {
            if entry.section == "remote", let name = entry.subsection, entry.key == "url",
               !remotes.contains(where: { $0.name == name }) {
                remotes.append(Remote(name: name, url: entry.value))
            } else if entry.section == "url", let base = entry.subsection, entry.key == "insteadof" {
                insteadOf.append((entry.value, base))
            }
        }
    }

    /// `url` with the longest `insteadOf` prefix it starts with replaced by its base, as git rewrites it.
    func rewritten(_ url: String) -> String {
        let best = insteadOf.filter { url.hasPrefix($0.prefix) }.max { $0.prefix.count < $1.prefix.count }
        guard let best else {
            return url
        }
        return best.base + url.dropFirst(best.prefix.count)
    }

    // MARK: - Finding the config

    /// The git directory of the repository at `directory`, without running git: its `.git` folder, the folder its
    /// `.git` file names, or `directory` itself if it's bare.
    static func gitDirectory(of directory: URL) throws(GitURLError) -> URL {
        let manager = FileManager.default
        let dotGit = directory.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) {
            if isDirectory.boolValue {
                return dotGit
            }
            // a linked worktree or a submodule: "gitdir: <path>"
            guard let text = read(dotGit),
                  let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir:") else {
                throw GitURLError(operation: .repository, message: "\(dotGit.path) doesn't name a git directory")
            }
            let path = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            return resolve(path, against: directory)
        }
        let bare = ["HEAD", "objects", "refs"].allSatisfy {
            manager.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
        guard bare else {
            throw GitURLError(operation: .repository, message: "no git repository at \(directory.path)")
        }
        return directory
    }

    private static func read(_ file: URL) -> String? {
        guard let data = FileManager.default.contents(atPath: file.path) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func resolve(_ path: String, against directory: URL) -> URL {
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appendingPathComponent(path)
        return url.standardized
    }

    // MARK: - Reading git's config syntax

    struct Entry: Equatable {
        /// Lowercased, as section names are case-insensitive.
        let section: String
        /// As written: subsection names are case-sensitive.
        let subsection: String?
        /// Lowercased, as variable names are case-insensitive.
        let key: String
        let value: String
    }

    /// The variables in `text`, in order. A line git wouldn't parse is skipped, rather than failing the whole file.
    static func entries(_ text: String) -> [Entry] {
        var entries: [Entry] = []
        var section = "", subsection: String?
        var lines = text.components(separatedBy: "\n")[...]
        while let raw = lines.popFirst() {
            var line = Substring(raw.hasSuffix("\r") ? String(raw.dropLast()) : raw)
            line = line.drop { $0 == " " || $0 == "\t" }
            guard let first = line.first, first != "#", first != ";" else {
                continue
            }
            if first == "[" {
                guard let header = parseHeader(line) else {
                    section = ""
                    continue
                }
                (section, subsection) = (header.0, header.1)
                if let rest = header.rest {
                    line = rest.drop { $0 == " " || $0 == "\t" }
                    guard let next = line.first, next != "#", next != ";" else {
                        continue
                    }
                } else {
                    continue
                }
            }
            guard !section.isEmpty else {
                continue
            }
            let name = line.prefix { $0.isLetter || $0.isNumber || $0 == "-" }
            guard !name.isEmpty else {
                continue
            }
            var rest = line.dropFirst(name.count).drop { $0 == " " || $0 == "\t" }
            var value = "true" // a variable alone is a boolean
            if rest.first == "=" {
                rest = rest.dropFirst()
                var text = String(rest)
                // a backslash at the end of a line continues the value on the next
                while let parsed = parseValue(text), parsed.continues, let next = lines.popFirst() {
                    text = String(text.dropLast()) + (next.hasSuffix("\r") ? String(next.dropLast()) : next)
                }
                guard let parsed = parseValue(text), !parsed.continues else {
                    continue
                }
                value = parsed.value
            } else if let next = rest.first, next != "#", next != ";" {
                continue
            }
            entries.append(Entry(section: section, subsection: subsection, key: name.lowercased(), value: value))
        }
        return entries
    }

    /// `[section]`, `[section "subsection"]` or the old `[section.subsection]`, and what follows on the line.
    private static func parseHeader(_ line: Substring) -> (String, String?, rest: Substring?)? {
        var rest = line.dropFirst()
        let name = rest.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }
        guard !name.isEmpty else {
            return nil
        }
        rest = rest.dropFirst(name.count)
        var section = name.lowercased(), subsection: String?
        if rest.first == " " || rest.first == "\t" {
            rest = rest.drop { $0 == " " || $0 == "\t" }
            guard rest.first == "\"" else {
                return nil
            }
            rest = rest.dropFirst()
            var sub = ""
            while let c = rest.popFirst(), c != "\"" {
                if c == "\\" {
                    guard let escaped = rest.popFirst() else {
                        return nil
                    }
                    sub.append(escaped)
                } else {
                    sub.append(c)
                }
                if rest.isEmpty {
                    return nil
                }
            }
            subsection = sub
        } else if let dot = section.firstIndex(of: ".") {
            // [section.subsection], whose subsection is lowercased too
            subsection = String(section[section.index(after: dot)...])
            section = String(section[..<dot])
        }
        guard rest.first == "]" else {
            return nil
        }
        rest = rest.dropFirst()
        return (section, subsection, rest.isEmpty ? nil : rest)
    }

    /// A value after `=`: quotes are removed, `\n`, `\t`, `\b`, `\\` and `\"` unescaped, a comment outside quotes
    /// ends it, and whitespace outside quotes at either end is dropped. `continues` when it ends in a lone
    /// backslash; nil for a value git refuses.
    private static func parseValue(_ text: String) -> (value: String, continues: Bool)? {
        var value = "", quoted = false
        var trimmed = 0 // trailing whitespace outside quotes, dropped unless more follows
        var chars = Substring(text).drop { $0 == " " || $0 == "\t" }
        while let c = chars.popFirst() {
            switch c {
            case "\"":
                quoted.toggle()
                trimmed = 0
            case "\\":
                guard let escaped = chars.popFirst() else {
                    return (value, true)
                }
                switch escaped {
                case "n": value.append("\n")
                case "t": value.append("\t")
                case "b": value.append("\u{8}")
                case "\\", "\"": value.append(escaped)
                default: return nil
                }
                trimmed = 0
            case "#" where !quoted, ";" where !quoted:
                chars = ""
            case " ", "\t":
                value.append(c)
                if !quoted {
                    trimmed += 1
                }
            default:
                value.append(c)
                trimmed = 0
            }
        }
        guard !quoted else {
            return nil
        }
        return (String(value.dropLast(trimmed)), false)
    }
}
