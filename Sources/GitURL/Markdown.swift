/// Writing `git:` URLs in Markdown the way the draft's section 8 says text that's kept should have them: as a link
/// that shows the short form, as it was written, and goes to the URL qualified with its repository.
extension GitURL {
    /// Turns a revision into its full SHA, or nil when it can't: `revision` is one side of `url`'s revision, a short
    /// SHA, and `url` names the repository it's in. Resolving needs git, so a sandboxed app passes none.
    public typealias Resolve = (_ revision: String, _ url: GitURL) -> String?

    /// What `expand(markdown:repository:resolve:)` made.
    public struct Expansion: Sendable, Hashable {
        /// The Markdown, with its bare `git:` URLs made links.
        public let markdown: String
        /// The URLs a short SHA in which `resolve` couldn't complete, in the order they're in the text. A bare one
        /// is left bare, a link's target is left as it was.
        public let unresolved: [GitURL]
    }

    /// Make each bare `git:` URL in `markdown` a link: its text as written, e.g. `git:45ae551`, and its target the
    /// URL qualified with `repository`, e.g. `[git:45ae551](git://github.com/alfwatt/pantheon/-/45ae551)`. URLs in
    /// code spans, code blocks, autolinks and links are left alone, and so is a URL in the current form when there's
    /// no `repository` in the remote form to qualify it with: a local path names this computer, and isn't written
    /// into text that's kept.
    ///
    /// With `resolve`, a short SHA in a target is completed to the full SHA, in the links this makes and in the
    /// `git:` links already there, as a sandboxed app writes them; a bare URL whose short SHA doesn't resolve is
    /// left bare. Without it, targets keep the SHAs as written.
    public static func expand(markdown: String, repository: GitURL?, resolve: Resolve? = nil) -> Expansion {
        let scan = MarkdownScan(markdown)
        var replacements: [(range: Range<String.Index>, text: String)] = []
        var unresolved: [GitURL] = []

        for link in scan.links {
            guard let resolve, let target = try? GitURL(string: String(markdown[link])), target.form != .current else {
                continue
            }
            switch target.completed(resolve) {
            case let .some(full) where full != target:
                replacements.append((link, full.markdownTarget))
            case .some:
                break
            case .none:
                unresolved.append(target)
            }
        }

        for match in matches(in: markdown) where !scan.isProtected(match.range) {
            var target = match.url
            if target.form == .current {
                // a local path names this computer, and text that's kept may leave it
                guard let repository, repository.form == .remote,
                      let qualified = try? target.qualified(by: repository) else {
                    continue
                }
                target = qualified
            }
            if let resolve {
                guard let full = target.completed(resolve) else {
                    unresolved.append(target)
                    continue
                }
                target = full
            }
            let text = escapedLinkText(String(markdown[match.range]))
            replacements.append((match.range, "[\(text)](\(target.markdownTarget))"))
        }

        replacements.sort { $0.range.lowerBound < $1.range.lowerBound }
        var out = ""
        var position = markdown.startIndex
        for replacement in replacements {
            out += markdown[position ..< replacement.range.lowerBound]
            out += replacement.text
            position = replacement.range.upperBound
        }
        out += markdown[position...]
        return Expansion(markdown: out, unresolved: unresolved)
    }

    /// This URL with each short SHA in its revision completed by `resolve`, the same URL when it has none, or nil
    /// when one doesn't resolve.
    func completed(_ resolve: Resolve) -> GitURL? {
        guard separator == .object, let rev else {
            return self
        }
        let sides = range.map { rev.components(separatedBy: $0.rawValue) } ?? [rev]
        var full: [String] = []
        var resolved = true
        for side in sides { // every side is asked about, even after one fails
            guard Self.isShortSHA(side) else {
                full.append(side)
                continue
            }
            guard let sha = resolve(side, self), sha.count == 40 || sha.count == 64, sha.allSatisfy(\.isHexDigit) else {
                resolved = false
                continue
            }
            full.append(sha.lowercased())
        }
        guard resolved else {
            return nil
        }
        let completed = full.joined(separator: range?.rawValue ?? "")
        guard completed != rev else {
            return self
        }
        // a SHA is never escaped, so the revision is in the normal form as it is
        let marker = "/-/" + rev
        guard let at = description.range(of: marker) else {
            return self
        }
        return try? GitURL(string: description.replacingCharacters(in: at, with: "/-/" + completed))
    }

    /// Whether `revision` is an abbreviated SHA: 7 or more hex digits, short of a full SHA-1 or SHA-256.
    static func isShortSHA(_ revision: String) -> Bool {
        revision.count >= 7 && revision.count < 64 && revision.count != 40 && revision.allSatisfy(\.isHexDigit)
    }

    /// The URL as a Markdown link's target, in `<>` when it has a character that would end one.
    var markdownTarget: String {
        description.contains(where: { $0 == "(" || $0 == ")" || $0 == " " || $0 == "<" || $0 == ">" })
            ? "<\(description)>" : description
    }

    /// `text` with the characters that would end a link's text escaped.
    static func escapedLinkText(_ text: String) -> String {
        var out = ""
        for character in text {
            if character == "[" || character == "]" || character == "\\" {
                out.append("\\")
            }
            out.append(character)
        }
        return out
    }
}

/// Where a Markdown text has code and links, so the `git:` URLs in them are left alone: enough of CommonMark for
/// that, not a parser. Fenced and indented code blocks, code spans, autolinks, inline links, full reference links
/// and link reference definitions are protected; inline links' targets are kept as well, so they can be completed.
struct MarkdownScan {
    private(set) var protected: [Range<String.Index>] = []
    /// The targets of inline links, without their `<>` or title.
    private(set) var links: [Range<String.Index>] = []
    private let text: String

    init(_ text: String) {
        self.text = text
        let blocks = Self.codeBlocks(in: text)
        protected = blocks
        scanInline(skipping: blocks)
        protected.sort { $0.lowerBound < $1.lowerBound }
    }

    /// Whether `range` overlaps anything protected.
    func isProtected(_ range: Range<String.Index>) -> Bool {
        protected.contains { $0.overlaps(range) }
    }

    // MARK: Blocks

    /// The fenced and indented code blocks, each from the start of its first line to the end of its last.
    private static func codeBlocks(in text: String) -> [Range<String.Index>] {
        var blocks: [Range<String.Index>] = []
        var fence: (character: Character, count: Int, start: String.Index)?
        var indented: Range<String.Index>?
        var previousBlank = true
        var inList = false

        var lineStart = text.startIndex
        while lineStart < text.endIndex {
            let lineEnd = text[lineStart...].firstIndex(of: "\n").map { text.index(after: $0) } ?? text.endIndex
            let line = text[lineStart ..< lineEnd]
            let content = line.hasSuffix("\n") ? line.dropLast() : line[...]
            let blank = content.allSatisfy { $0 == " " || $0 == "\t" }
            let indent = Self.indentWidth(content)
            let stripped = content.drop { $0 == " " || $0 == "\t" }
            defer {
                previousBlank = blank
                lineStart = lineEnd
            }

            if let open = fence {
                let run = stripped.prefix { $0 == open.character }.count
                if indent < 4, run >= open.count, stripped.dropFirst(run).allSatisfy({ $0 == " " || $0 == "\t" }) {
                    blocks.append(open.start ..< lineEnd)
                    fence = nil
                }
                continue
            }
            if indent < 4, let first = stripped.first, first == "`" || first == "~" {
                let run = stripped.prefix { $0 == first }.count
                if run >= 3, first == "~" || !stripped.dropFirst(run).contains("`") {
                    if let block = indented {
                        blocks.append(block)
                        indented = nil
                    }
                    fence = (first, run, lineStart)
                    continue
                }
            }

            if !blank, indent >= 4, !inList, previousBlank || indented != nil {
                indented = (indented?.lowerBound ?? lineStart) ..< lineEnd
                continue
            }
            if blank, indented != nil {
                continue // a blank line inside an indented block; it ends at the next line that isn't indented
            }
            if let block = indented {
                blocks.append(block)
                indented = nil
            }
            if !blank {
                if Self.isListItem(stripped) {
                    inList = true
                } else if indent == 0, previousBlank {
                    inList = false
                }
            }
        }
        if let open = fence {
            blocks.append(open.start ..< text.endIndex) // an unclosed fence runs to the end
        }
        if let block = indented {
            blocks.append(block)
        }
        return blocks
    }

    private static func indentWidth(_ line: Substring) -> Int {
        var width = 0
        for character in line {
            switch character {
            case " ": width += 1
            case "\t": width += 4 - width % 4
            default: return width
            }
        }
        return width
    }

    /// Whether a line, without its indentation, starts a list item: `-`, `*` or `+`, or digits and `.` or `)`,
    /// then a space.
    private static func isListItem(_ line: Substring) -> Bool {
        if let first = line.first, "-*+".contains(first) {
            return line.dropFirst().first.map { $0 == " " || $0 == "\t" } ?? true
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9 else {
            return false
        }
        let rest = line.dropFirst(digits.count)
        guard let mark = rest.first, mark == "." || mark == ")" else {
            return false
        }
        return rest.dropFirst().first.map { $0 == " " || $0 == "\t" } ?? true
    }

    // MARK: Inline

    private mutating func scanInline(skipping blocks: [Range<String.Index>]) {
        var index = text.startIndex
        var block = 0
        while index < text.endIndex {
            if block < blocks.count, index >= blocks[block].lowerBound {
                index = blocks[block].upperBound
                block += 1
                continue
            }
            let end = block < blocks.count ? blocks[block].lowerBound : text.endIndex
            switch text[index] {
            case "\\":
                index = text.index(index, offsetBy: 2, limitedBy: end) ?? end
            case "`":
                index = codeSpan(at: index, end: end)
            case "<":
                index = autolink(at: index, end: end)
            case "[":
                index = link(at: index, end: end)
            default:
                index = text.index(after: index)
            }
        }
    }

    /// A code span opened by the backticks at `start`, protected up to the same number of backticks; without them
    /// the backticks are text.
    private mutating func codeSpan(at start: String.Index, end: String.Index) -> String.Index {
        let open = text[start ..< end].prefix { $0 == "`" }
        var index = open.endIndex
        while index < end {
            guard text[index] == "`" else {
                index = text.index(after: index)
                continue
            }
            let close = text[index ..< end].prefix { $0 == "`" }
            if close.count == open.count {
                protected.append(start ..< close.endIndex)
                return close.endIndex
            }
            index = close.endIndex
        }
        return open.endIndex
    }

    /// An autolink, `<scheme:…>`, protected whole.
    private mutating func autolink(at start: String.Index, end: String.Index) -> String.Index {
        let after = text.index(after: start)
        let body = text[after ..< end].prefix { $0 != ">" && $0 != "<" && $0 != " " && $0 != "\n" }
        guard body.endIndex < end, text[body.endIndex] == ">", let colon = body.firstIndex(of: ":"),
              let first = body.first, first.isASCII, first.isLetter,
              body[..<colon].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }) else {
            return after
        }
        let close = text.index(after: body.endIndex)
        protected.append(start ..< close)
        return close
    }

    /// A link, image or reference opened by the `[` at `start`: `[text](target)` and `[text][ref]` are protected
    /// whole, and `[ref]: target` at the start of a line to its end. Brackets that are none of them are text.
    private mutating func link(at start: String.Index, end: String.Index) -> String.Index {
        let after = text.index(after: start)
        guard let close = matching(from: after, open: "[", close: "]", end: end) else {
            return after
        }
        let next = text.index(after: close)
        if next < end, text[next] == "(" {
            guard let paren = matching(from: text.index(after: next), open: "(", close: ")", end: end) else {
                return after
            }
            var target = text.index(after: next) ..< paren
            target = trimmed(target)
            if text[target].hasPrefix("<"), let angle = text[target].firstIndex(of: ">") {
                target = text.index(after: target.lowerBound) ..< angle
            } else if let space = text[target].firstIndex(where: { $0 == " " || $0 == "\n" || $0 == "\t" }) {
                target = target.lowerBound ..< space // a title after it
            }
            links.append(target)
            protected.append(start ..< text.index(after: paren))
            return text.index(after: paren)
        }
        if next < end, text[next] == "[",
           let ref = matching(from: text.index(after: next), open: "[", close: "]", end: end) {
            protected.append(start ..< text.index(after: ref))
            return text.index(after: ref)
        }
        if next < end, text[next] == ":", isLineStart(start) {
            let lineEnd = text[next ..< end].firstIndex(of: "\n") ?? end
            protected.append(start ..< lineEnd)
            return lineEnd
        }
        // a shortcut reference, [ref], is a link only when it's defined, so its text is scanned like any other
        return after
    }

    /// The `close` that ends what `open` started before `from`, counting nested pairs and skipping escapes, or nil
    /// when a blank line or `end` comes first.
    private func matching(from: String.Index, open: Character, close: Character, end: String.Index) -> String.Index? {
        var depth = 0
        var index = from
        while index < end {
            let character = text[index]
            if character == "\\" {
                index = text.index(index, offsetBy: 2, limitedBy: end) ?? end
                continue
            }
            if character == close {
                if depth == 0 {
                    return index
                }
                depth -= 1
            } else if character == open {
                depth += 1
            } else if character == "\n", text[text.index(after: index)...].first == "\n" {
                return nil // a blank line ends a paragraph, and the link with it
            }
            index = text.index(after: index)
        }
        return nil
    }

    private func trimmed(_ range: Range<String.Index>) -> Range<String.Index> {
        let slice = text[range]
        let lower = slice.firstIndex { !$0.isWhitespace } ?? range.upperBound
        let upper = slice.lastIndex { !$0.isWhitespace }.map { text.index(after: $0) } ?? lower
        return lower ..< max(lower, upper)
    }

    /// Whether `index` starts a line, after up to three spaces.
    private func isLineStart(_ index: String.Index) -> Bool {
        var spaces = 0
        var position = index
        while position > text.startIndex {
            position = text.index(before: position)
            if text[position] == "\n" {
                return spaces <= 3
            }
            guard text[position] == " " else {
                return false
            }
            spaces += 1
        }
        return spaces <= 3
    }
}
