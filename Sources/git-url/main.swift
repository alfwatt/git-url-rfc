// git-url: parse, print, convert and resolve git: URLs.
//
//   git-url parse <url>
//   git-url format <url>
//   git-url from [--head=<branch>] <clone-or-web-url> [<ref>...]
//   git-url to [--head=<branch>] github|gitlab|gitiles|clone <url> [<ref>...]
//   git-url qualify <repository-url> <url>
//   git-url find <text>
//   git-url abbreviate [--abbrev=<n>] [--markdown] <url>
//   git-url repo [<dir>]
//   git-url resolve [-root <dir>]... [-C <dir>] <url>
//   git-url expand [-root <dir>]... [-C <dir>] [--repository <url>] [--check] < markdown
//
// parse, format, from, to, qualify, find and abbreviate (without --markdown) print exactly what c/test-git-url prints, and exit as it does: 0, 1 with
// "error: <message>" on stderr, or 129 with the usage. repo prints the git: URL of the repository at <dir>, or
// the current folder, read from its git config. resolve, which is Swift only, prints one "field: value"
// line for each part of where the URL resolves; it searches ~/Developer for clones unless given -root folders,
// and reads a URL in the current form in -C <dir>, or else the current folder. expand reads Markdown on stdin and
// writes it with each bare git: URL a link, its text as written and its target qualified with the repository in
// -C <dir> (or --repository, for text from another one), each short SHA completed to the full one; --check only
// exits 1 if there's anything to expand.

import Foundation
import GitURL

let usageText = """
    usage: git-url parse <url>
       or: git-url format <url>
       or: git-url from [--head=<branch>] <clone-or-web-url> [<ref>...]
       or: git-url to [--head=<branch>] github|gitlab|gitiles|clone <url> [<ref>...]
       or: git-url qualify <repository-url> <url>
       or: git-url find <text>
       or: git-url abbreviate [--abbrev=<n>] [--markdown] <url>
       or: git-url repo [<dir>]
       or: git-url resolve [-root <dir>]... [-C <dir>] <url>
       or: git-url expand [-root <dir>]... [-C <dir>] [--repository <url>] [--check] < markdown

    """

func usage() -> Int32 {
    FileHandle.standardError.write(Data(usageText.utf8))
    return 129
}

func report(_ error: some CustomStringConvertible) -> Int32 {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    return 1
}

/// One "name: value" line, left out when there is no value, as test-git-url's print_field().
func field(_ name: String, _ value: String?) {
    if let value, !value.isEmpty {
        print("\(name): \(value)")
    }
}

func parse(_ arguments: [String]) -> Int32 {
    guard arguments.count == 1 else {
        return usage()
    }
    do {
        let url = try GitURL(string: arguments[0])
        field("form", url.form.rawValue)
        field("host", url.host)
        field("port", url.port.map(String.init))
        field("repository", url.repository)
        field("separator", url.separator?.rawValue)
        field("rev", url.rev)
        field("range", url.range?.rawValue)
        field("path", url.path)
        for param in url.params {
            print("query.\(param.name):\(param.value.isEmpty ? "" : " ")\(param.value)")
        }
        field("lines", url.lines?.description)
        return 0
    } catch {
        return report(error)
    }
}

func format(_ arguments: [String]) -> Int32 {
    guard arguments.count == 1 else {
        return usage()
    }
    do {
        print(try GitURL(string: arguments[0]).description)
        return 0
    } catch {
        return report(error)
    }
}

func from(_ arguments: [String]) -> Int32 {
    var arguments = arguments[...]
    var head: String?
    if let first = arguments.first, first.hasPrefix("--head=") {
        head = String(first.dropFirst("--head=".count))
        arguments = arguments.dropFirst()
    }
    guard let address = arguments.first else {
        return usage()
    }
    do {
        print(try GitURL(webURL: address, defaultBranch: head, refs: Array(arguments.dropFirst())).description)
        return 0
    } catch {
        return report(error)
    }
}

func to(_ arguments: [String]) -> Int32 {
    var arguments = arguments[...]
    var head: String?
    if let first = arguments.first, first.hasPrefix("--head=") {
        head = String(first.dropFirst("--head=".count))
        arguments = arguments.dropFirst()
    }
    let words = Array(arguments)
    guard words.count >= 2, words[0] == "clone" || GitURL.WebHost(rawValue: words[0]) != nil else {
        return usage()
    }
    do {
        let url = try GitURL(string: words[1])
        if let host = GitURL.WebHost(rawValue: words[0]) {
            print(try url.webURL(host: host, defaultBranch: head, refs: Array(words.dropFirst(2))))
        } else {
            print(try url.cloneAddress())
        }
        return 0
    } catch {
        return report(error)
    }
}

func qualify(_ arguments: [String]) -> Int32 {
    guard arguments.count == 2 else {
        return usage()
    }
    do {
        print(try GitURL(string: arguments[1]).qualified(by: GitURL(string: arguments[0])))
        return 0
    } catch {
        return report(error)
    }
}

/// Each git: URL in the text, as test-git-url's find prints it: byte offsets, the text matched, and the URL.
func find(_ arguments: [String]) -> Int32 {
    guard arguments.count == 1 else {
        return usage()
    }
    let text = arguments[0]
    for match in GitURL.matches(in: text) {
        let start = text.utf8.distance(from: text.startIndex, to: match.range.lowerBound)
        let end = text.utf8.distance(from: text.startIndex, to: match.range.upperBound)
        print("\(start)-\(end)\t\(text[match.range])\t\(match.url)")
    }
    return 0
}

/// The short form of a URL, to show as a link's text; --markdown prints the whole Markdown link.
func abbreviate(_ arguments: [String]) -> Int32 {
    var arguments = arguments[...]
    var digits = 0, markdown = false
    while let option = arguments.first, option.hasPrefix("--") {
        if option.hasPrefix("--abbrev="), let n = Int(option.dropFirst("--abbrev=".count)) {
            digits = n
        } else if option == "--markdown" {
            markdown = true
        } else {
            return usage()
        }
        arguments.removeFirst()
    }
    guard arguments.count == 1, let string = arguments.first else {
        return usage()
    }
    do {
        let url = try GitURL(string: string)
        print(markdown ? try url.markdownLink(digits: digits) : try url.abbreviated(digits: digits))
        return 0
    } catch {
        return report(error)
    }
}

/// The repository's git: URL, from its git config, without running git.
func repo(_ arguments: [String]) -> Int32 {
    guard arguments.count <= 1 else {
        return usage()
    }
    let path = arguments.first ?? FileManager.default.currentDirectoryPath
    do {
        print(try GitURL(repositoryAt: URL(fileURLWithPath: path, isDirectory: true)))
        return 0
    } catch {
        return report(error)
    }
}

func resolve(_ arguments: [String]) async -> Int32 {
    var roots: [URL] = []
    var directory: URL?
    var string: String?
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        switch argument {
        case "-root", "-C":
            guard index + 1 < arguments.count else {
                return usage()
            }
            let folder = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
            if argument == "-C" {
                directory = folder
            } else {
                roots.append(folder)
            }
            index += 2
        default:
            guard string == nil, !argument.hasPrefix("-") else {
                return usage()
            }
            string = argument
            index += 1
        }
    }
    guard let string else {
        return usage()
    }

    let url: GitURL
    let resolution: Resolution
    do {
        url = try GitURL(string: string)
    } catch {
        return report(error)
    }
    do {
        let resolver = Resolver(roots: roots.isEmpty ? [Resolver.defaultRoot] : roots, currentDirectory: directory)
        resolution = try await resolver.resolve(url)
    } catch {
        return report(error)
    }
    field("repository", resolution.repository.path)
    field("remote", resolution.remote)
    field("range", resolution.url.range?.rawValue)
    for object in resolution.objects {
        field("rev", object.rev)
        field("object", object.sha)
        field("type", object.type.rawValue)
    }
    field("path", resolution.path)
    field("path.object", resolution.pathObject?.sha)
    field("path.type", resolution.pathObject?.type.rawValue)
    field("file", resolution.file?.path)
    field("lines", resolution.lines?.description)
    return 0
}

/// Markdown on stdin, with its bare git: URLs made links qualified with the repository and its short SHAs completed,
/// on stdout. A revision that doesn't resolve is left as written, with a warning.
func expand(_ arguments: [String]) async -> Int32 {
    var roots: [URL] = []
    var directory: URL?
    var repositoryString: String?
    var check = false
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        switch argument {
        case "--check":
            check = true
            index += 1
        case "-root", "-C", "--repository":
            guard index + 1 < arguments.count else {
                return usage()
            }
            let value = arguments[index + 1]
            switch argument {
            case "-C": directory = URL(fileURLWithPath: value, isDirectory: true)
            case "-root": roots.append(URL(fileURLWithPath: value, isDirectory: true))
            default: repositoryString = value
            }
            index += 2
        default:
            return usage()
        }
    }

    let repository: GitURL
    do {
        if let repositoryString {
            repository = try GitURL(string: repositoryString)
        } else {
            let folder = directory ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            repository = try GitURL(repositoryAt: folder)
        }
    } catch {
        return report(error)
    }
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)

    // the library's resolve is synchronous and the resolver isn't: find the short SHAs first, then resolve them all
    var wanted: [String: GitURL] = [:]
    _ = GitURL.expand(markdown: input, repository: repository) { revision, url in
        if let base = url.description.range(of: "/-/") {
            wanted[String(url.description[..<base.lowerBound]) + "/-/" + revision] = url
        }
        return nil
    }
    let resolver = Resolver(roots: roots.isEmpty ? [Resolver.defaultRoot] : roots, currentDirectory: directory)
    var found: [String: String] = [:]
    for key in wanted.keys.sorted() {
        guard let url = try? GitURL(string: key), let resolution = try? await resolver.resolve(url),
              let sha = resolution.object?.sha else {
            continue
        }
        found[key] = sha
    }
    let expansion = GitURL.expand(markdown: input, repository: repository) { revision, url in
        url.description.range(of: "/-/").flatMap { found[String(url.description[..<$0.lowerBound]) + "/-/" + revision] }
    }
    for url in expansion.unresolved {
        FileHandle.standardError.write(Data("warning: \(url) doesn't resolve, left as written\n".utf8))
    }
    if check {
        guard expansion.markdown == input else {
            FileHandle.standardError.write(Data("error: the text has git: URLs to expand\n".utf8))
            return 1
        }
        return 0
    }
    FileHandle.standardOutput.write(Data(expansion.markdown.utf8))
    return 0
}

let arguments = Array(CommandLine.arguments.dropFirst())
let rest = Array(arguments.dropFirst())
let status: Int32 = switch arguments.first {
case "parse": parse(rest)
case "format": format(rest)
case "from": from(rest)
case "to": to(rest)
case "qualify": qualify(rest)
case "find": find(rest)
case "abbreviate": abbreviate(rest)
case "repo": repo(rest)
case "resolve": await resolve(rest)
case "expand": await expand(rest)
default: usage()
}
exit(status)
