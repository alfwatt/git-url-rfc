#if os(macOS) || os(Linux)
import Foundation
import GitURL
import Testing

/// The resolver against throwaway repositories in a temporary folder, never the user's own:
///
///     team/app           commits, an annotated tag v1.0, a branch release/2.0, a symbolic link to /etc
///     clones/withhead    a clone with origin https://example.com/team/app.git and its origin/HEAD, which has
///                        checked out a branch without README.md
///     clones/nohead      a clone with origin git@example.com:team/other.git, origin/main, and no origin/HEAD
@Suite("Resolver")
final class ResolverTests {
    let scratch: Scratch
    let app: URL
    let withHead: URL
    let noHead: URL

    init() throws {
        scratch = try Scratch()
        app = scratch.folder("team/app")
        withHead = scratch.folder("clones/withhead")
        noHead = scratch.folder("clones/nohead")

        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try scratch.git(app, "init", "-q", "-b", "main")
        try scratch.write(app, "README.md", "one\n")
        try scratch.write(app, "docs/guide.md", "guide\n")
        try scratch.git(app, "add", "-A")
        try scratch.git(app, "commit", "-q", "-m", "one")
        try scratch.write(app, "README.md", "two\n")
        try scratch.git(app, "commit", "-q", "-a", "-m", "two")
        try scratch.git(app, "tag", "-a", "v1.0", "-m", "v1.0")
        try scratch.git(app, "checkout", "-q", "-b", "release/2.0")
        try scratch.write(app, "release.txt", "2.0\n")
        try scratch.git(app, "add", "release.txt")
        try scratch.git(app, "commit", "-q", "-m", "release")
        try scratch.git(app, "checkout", "-q", "main")
        try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("outside").path, withDestinationPath: "/etc")
        try scratch.git(app, "add", "outside")
        try scratch.git(app, "commit", "-q", "-m", "link")

        try scratch.git(scratch.root, "clone", "-q", app.path, withHead.path)
        try scratch.git(withHead, "remote", "set-url", "origin", "https://example.com/team/app.git")
        try scratch.git(withHead, "checkout", "-q", "-b", "local")
        try scratch.git(withHead, "rm", "-q", "README.md")
        try scratch.git(withHead, "commit", "-q", "-m", "drop the README")

        try scratch.git(scratch.root, "clone", "-q", app.path, noHead.path)
        try scratch.git(noHead, "remote", "set-url", "origin", "git@example.com:team/other.git")
        try scratch.git(noHead, "remote", "set-head", "origin", "-d")
    }

    var resolver: Resolver { Resolver(roots: [scratch.root], currentDirectory: app) }

    func resolve(_ string: String, in directory: URL? = nil) async throws -> Resolution {
        var resolver = resolver
        resolver.currentDirectory = directory ?? app
        return try await resolver.resolve(GitURL(string: string))
    }

    /// The error resolving `string` gives, or `nil` if it resolves.
    func error(_ string: String, in directory: URL? = nil) async throws -> ResolveError? {
        var resolver = resolver
        resolver.currentDirectory = directory ?? app
        do {
            _ = try await resolver.resolve(GitURL(string: string))
            return nil
        } catch let error as ResolveError {
            return error
        }
    }

    // MARK: - The current form

    @Test func shortSHAInASubfolder() async throws {
        let short = try scratch.git(app, "rev-parse", "--short", "HEAD~1")
        let full = try scratch.git(app, "rev-parse", "HEAD~1")
        let resolution = try await resolve("git:\(short)", in: app.appendingPathComponent("docs"))
        #expect(resolution.repository.path == app.path)
        #expect(resolution.remote == nil)
        #expect(resolution.objects == [Resolution.Object(rev: short, sha: full, type: .commit)])
        #expect(resolution.pathObject == nil)
    }

    @Test func pathAtHEAD() async throws {
        let resolution = try await resolve("git:+/README.md#L1")
        #expect(resolution.object?.rev == "HEAD")
        #expect(resolution.object?.sha == (try scratch.git(app, "rev-parse", "HEAD")))
        #expect(resolution.pathObject?.type == .blob)
        #expect(resolution.pathObject?.sha == (try scratch.git(app, "rev-parse", "HEAD:README.md")))
        #expect(resolution.file?.path == app.appendingPathComponent("README.md").path)
        #expect(resolution.lines == GitURL.Lines(start: 1))
    }

    @Test func outsideARepository() async throws {
        let error = try await error("git:main", in: scratch.root)
        #expect(error == .noCurrentRepository(directory: scratch.root.path))
    }

    @Test func madeUpSHA() async throws {
        let error = try await error("git:0123456789abcdef0123456789abcdef01234567")
        #expect(error == .missing(rev: "0123456789abcdef0123456789abcdef01234567", repository: app.path))
    }

    // MARK: - The local form

    @Test func branchWithSlashAndPath() async throws {
        let resolution = try await resolve("git://\(app.path)/-/release/2.0:release.txt")
        #expect(resolution.object?.rev == "release/2.0")
        #expect(resolution.object?.type == .commit)
        #expect(resolution.pathObject?.rev == "release/2.0:release.txt")
        #expect(resolution.pathObject?.type == .blob)
        #expect(resolution.file == nil) // main is checked out, which hasn't got it
    }

    @Test func folder() async throws {
        let resolution = try await resolve("git://\(app.path)/-/main:docs/")
        #expect(resolution.pathObject?.type == .tree)
        #expect(resolution.pathObject?.rev == "main:docs")
        #expect(resolution.pathObject?.sha == (try scratch.git(app, "rev-parse", "main:docs")))
        #expect(resolution.file?.path == app.appendingPathComponent("docs").path)
        let atHead = try await resolve("git:+/docs/")
        #expect(atHead.pathObject?.type == .tree)
    }

    /// A trailing / says a path is a folder: a folder without one, or a file with one, is a mismatch, not
    /// silently accepted.
    @Test func folderWithoutSlash() async throws {
        let error = try await error("git://\(app.path)/-/main:docs")
        #expect(error == .pathKind(path: "docs", rev: "main", type: .tree))
        #expect(error?.description == "docs is a folder in main; write it docs/")
    }

    @Test func fileWithSlash() async throws {
        let error = try await error("git:+/README.md/")
        #expect(error == .pathKind(path: "README.md/", rev: "HEAD", type: .blob))
        #expect(error?.description == "README.md/ is a blob, not a folder, in HEAD; write it without the trailing /")
    }

    @Test func tagRange() async throws {
        let resolution = try await resolve("git://\(app.path)/-/v1.0..main")
        #expect(resolution.objects.map(\.rev) == ["v1.0", "main"])
        #expect(resolution.objects.map(\.type) == [.tag, .commit])
        #expect(resolution.objects.map(\.sha) == [
            try scratch.git(app, "rev-parse", "v1.0"), try scratch.git(app, "rev-parse", "main")
        ])
    }

    @Test func missingPath() async throws {
        let error = try await error("git://\(app.path)/-/v1.0:release.txt")
        #expect(error == .pathMissing(path: "release.txt", rev: "v1.0"))
    }

    @Test func notARepository() async throws {
        let inside = try await error("git://\(app.path)/docs/-/main")
        #expect(inside == .noRepository(path: app.path + "/docs", inside: app.path))
        let nothing = try await error("git://\(scratch.root.path)/nothing/-/main")
        #expect(nothing == .noRepository(path: scratch.root.path + "/nothing", inside: nil))
    }

    /// A committed symbolic link to /etc resolves in git, as a blob, but its place in the working tree is outside.
    @Test func symbolicLinkOutside() async throws {
        let error = try await error("git://\(app.path)/-/main:outside")
        guard case let .pathEscapes(path, _)? = error else {
            Issue.record("got \(String(describing: error))")
            return
        }
        #expect(path == "outside")
    }

    // MARK: - The remote form

    /// A /+/ path reads the remote's HEAD, not the branch the clone has checked out, which hasn't got README.md.
    @Test func remoteHEAD() async throws {
        let resolution = try await resolve("git://example.com/team/app/+/README.md")
        #expect(resolution.repository.path == withHead.path)
        #expect(resolution.remote == "origin")
        #expect(resolution.object?.rev == "refs/remotes/origin/main")
        #expect(resolution.object?.sha == (try scratch.git(app, "rev-parse", "main")))
        #expect(resolution.pathObject?.type == .blob)
        #expect(resolution.file == nil)

        let local = try await error("git:+/README.md", in: withHead)
        #expect(local == .pathMissing(path: "README.md", rev: "HEAD"))
    }

    @Test func remoteMainWithoutHEAD() async throws {
        let resolution = try await resolve("git://example.com/team/other/+/README.md")
        #expect(resolution.repository.path == noHead.path)
        #expect(resolution.object?.rev == "refs/remotes/origin/main")
    }

    /// The URL's .git and the remote's scp-style address are normalised by the C library, so they match.
    @Test func dotGitAndPort() async throws {
        let resolution = try await resolve("git://example.com:9418/team/other.git/-/origin/release/2.0")
        #expect(resolution.repository.path == noHead.path)
        #expect(resolution.object?.type == .commit)
    }

    @Test func repositoryAlone() async throws {
        let resolution = try await resolve("git://example.com/team/app")
        #expect(resolution.repository.path == withHead.path)
        #expect(resolution.objects.isEmpty)
    }

    /// A revision in the remote form is the remote's branch, as the clone last fetched it, not the clone's own
    /// branch of that name, here ahead of it and without README.md, so `/-/main:<path>` and `/+/<path>` agree.
    @Test func remoteBranchNotLocal() async throws {
        try scratch.git(withHead, "branch", "-f", "main", "local")
        let remoteMain = try scratch.git(app, "rev-parse", "main")
        #expect(try scratch.git(withHead, "rev-parse", "main") != remoteMain)

        let main = try await resolve("git://example.com/team/app/-/main")
        #expect(main.repository.path == withHead.path)
        #expect(main.object == Resolution.Object(rev: "refs/remotes/origin/main", sha: remoteMain, type: .commit))

        let atMain = try await resolve("git://example.com/team/app/-/main:README.md")
        let atHead = try await resolve("git://example.com/team/app/+/README.md")
        #expect(atMain.pathObject?.rev == "refs/remotes/origin/main:README.md")
        #expect(atMain.pathObject?.sha == atHead.pathObject?.sha)

        // what follows the branch's name is kept, and HEAD is the remote's
        let back = try await resolve("git://example.com/team/app/-/main~1")
        #expect(back.object?.rev == "refs/remotes/origin/main~1")
        #expect(back.object?.sha == (try scratch.git(app, "rev-parse", "main~1")))
        let head = try await resolve("git://example.com/team/app/-/HEAD%5E")
        #expect(head.object?.rev == "refs/remotes/origin/main^")

        // each side of a range on its own: a tag isn't a branch, so is resolved as git resolves it
        let range = try await resolve("git://example.com/team/app/-/v1.0..main")
        #expect(range.objects.map(\.rev) == ["v1.0", "refs/remotes/origin/main"])

        // a branch only the clone has is resolved as git resolves it, as the clone's
        let local = try await resolve("git://example.com/team/app/-/local")
        #expect(local.object?.rev == "local")
        #expect(local.object?.sha == (try scratch.git(withHead, "rev-parse", "local")))
    }

    /// A full SHA is that object, as git takes it, even if the remote has a branch of that name; a short SHA, as any
    /// other revision, is read as the remote's branch first.
    @Test func fullSHANotABranch() async throws {
        let main = try scratch.git(app, "rev-parse", "main")
        let full = try scratch.git(app, "rev-parse", "main~1")
        let short = try scratch.git(app, "rev-parse", "--short", "main~1")
        try scratch.git(withHead, "update-ref", "refs/remotes/origin/\(full)", main)
        try scratch.git(withHead, "update-ref", "refs/remotes/origin/\(short)", main)

        let byFull = try await resolve("git://example.com/team/app/-/\(full)")
        #expect(byFull.object == Resolution.Object(rev: full, sha: full, type: .commit))
        let byShort = try await resolve("git://example.com/team/app/-/\(short)")
        #expect(byShort.object == Resolution.Object(rev: "refs/remotes/origin/\(short)", sha: main, type: .commit))
    }

    /// A remote whose address `url.<base>.insteadOf` rewrites matches by the rewritten address, and the URL
    /// `GitURL(repositoryAt:)` makes of the clone resolves back to it.
    @Test func insteadOf() async throws {
        let aliased = scratch.folder("clones/aliased")
        try scratch.git(scratch.root, "clone", "-q", app.path, aliased.path)
        try scratch.git(aliased, "config", "url.https://example.com/team/.insteadOf", "ex:")
        try scratch.git(aliased, "remote", "set-url", "origin", "ex:aliased")

        let made = try GitURL(repositoryAt: aliased)
        #expect(made.description == "git://example.com/team/aliased")
        let resolution = try await resolver.resolve(made)
        #expect(resolution.repository.path == aliased.path)
        #expect(resolution.remote == "origin")
    }

    /// A rule `GitURL(repositoryAt:)` doesn't see, as in the global config, here in an included file: git's
    /// rewritten address and the one written both match.
    @Test func insteadOfElsewhere() async throws {
        let aliased = scratch.folder("clones/aliased")
        try scratch.git(scratch.root, "clone", "-q", app.path, aliased.path)
        let rules = scratch.root.appendingPathComponent("rules.gitconfig")
        try scratch.write(scratch.root, "rules.gitconfig", "[url \"https://example.com/team/\"]\n\tinsteadOf = ex:\n")
        try scratch.git(aliased, "config", "include.path", rules.path)
        try scratch.git(aliased, "remote", "set-url", "origin", "ex:aliased")

        let made = try GitURL(repositoryAt: aliased)
        #expect(made.description == "git://ex/aliased")
        #expect(try await resolver.resolve(made).repository.path == aliased.path)
        let rewritten = try await resolve("git://example.com/team/aliased/-/main")
        #expect(rewritten.repository.path == aliased.path)
    }

    @Test func noClone() async throws {
        let error = try await error("git://example.com/nobody/here/-/main")
        #expect(error == .noClone(repository: "git://example.com/nobody/here", roots: [scratch.root.path]))
    }

    // MARK: - Only reading

    @Test func readsOnly() async throws {
        let before = scratch.snapshot(scratch.root)
        _ = try await resolve("git:+/README.md")
        _ = try await resolve("git://example.com/team/app/+/README.md")
        _ = try await resolve("git://example.com/team/other/-/v1.0:docs/")
        _ = try await error("git:deadbeef")
        _ = try await resolver.refs(in: withHead, remote: "origin")
        #expect(scratch.snapshot(scratch.root) == before)
    }

    @Test func refs() async throws {
        let local = try await resolver.refs(in: app)
        #expect(Set(local) == ["main", "release/2.0", "v1.0"])
        let remote = try await resolver.refs(in: withHead, remote: "origin")
        #expect(Set(remote) == ["main", "release/2.0", "v1.0"])
    }
}

/// A `git:///<path>` URL can point at any folder, so its repository's config is untrusted: what it sets can't make
/// the resolver run a command, show a file outside the repository, or show other content under a SHA.
@Suite("Hostile repositories")
final class HostileRepositoryTests {
    let scratch: Scratch
    let repository: URL

    init() throws {
        scratch = try Scratch()
        repository = scratch.folder("hostile")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try scratch.git(repository, "init", "-q", "-b", "main")
        try scratch.write(repository, "secret", "in the repository\n")
        try scratch.git(repository, "add", "secret")
        try scratch.git(repository, "commit", "-q", "-m", "one")
    }

    func resolve(_ string: String) async throws -> Resolution {
        try await Resolver(roots: [], currentDirectory: repository).resolve(GitURL(string: string))
    }

    /// core.worktree moves the working tree to another repository, and no -c undoes it: the repository is read
    /// without a working tree, in its own git directory, rather than the other's file, or the other's objects.
    @Test func workingTreeElsewhere() async throws {
        let outside = scratch.folder("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try scratch.git(outside, "init", "-q", "-b", "main")
        try scratch.write(outside, "secret", "outside\n")
        try scratch.git(outside, "add", "secret")
        try scratch.git(outside, "commit", "-q", "-m", "outside")
        let blob = try scratch.git(repository, "rev-parse", "main:secret")
        try scratch.git(repository, "config", "core.worktree", outside.path)

        let gitDirectory = repository.appendingPathComponent(".git").path
        let urls = ["git://\(repository.path)/-/main:secret", "git://\(gitDirectory)/-/main:secret", "git:main:secret"]
        for url in urls {
            let resolution = try await resolve(url)
            #expect(resolution.repository.path == gitDirectory, "\(url)")
            #expect(resolution.pathObject?.sha == blob, "\(url)")
            #expect(resolution.file == nil, "\(url)")
        }
    }

    /// A partial clone lacking an object fetches it, running the transport its config names, here a command that
    /// leaves a mark: the object is missing instead.
    @Test func noLazyFetch() async throws {
        let source = scratch.folder("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try scratch.git(source, "init", "-q", "-b", "main")
        try scratch.write(source, "file", "only in the source\n")
        try scratch.git(source, "add", "file")
        try scratch.git(source, "commit", "-q", "-m", "source")
        let blob = try scratch.git(source, "rev-parse", "main:file")

        let mark = scratch.root.appendingPathComponent("ran")
        try scratch.git(repository, "config", "core.repositoryFormatVersion", "1")
        try scratch.git(repository, "config", "extensions.partialClone", "origin")
        try scratch.git(repository, "config", "remote.origin.url", source.path)
        try scratch.git(repository, "config", "remote.origin.promisor", "true")
        try scratch.git(repository, "config", "remote.origin.uploadpack", "touch '\(mark.path)'; git-upload-pack")

        do {
            let resolution = try await resolve("git://\(repository.path)/-/\(blob)")
            Issue.record("resolved to \(resolution)")
        } catch let error as ResolveError {
            #expect(error == .missing(rev: blob, repository: repository.path))
        }
        #expect(!FileManager.default.fileExists(atPath: mark.path))
    }

    /// refs/replace/ would show another commit's tree under a commit's SHA.
    @Test func noReplaceObjects() async throws {
        let original = try scratch.git(repository, "rev-parse", "main")
        let blob = try scratch.git(repository, "rev-parse", "main:secret")
        try scratch.write(repository, "secret", "replaced\n")
        try scratch.git(repository, "commit", "-q", "-a", "-m", "two")
        try scratch.git(repository, "replace", original, "main")

        let resolution = try await resolve("git://\(repository.path)/-/\(original):secret")
        #expect(resolution.object?.sha == original)
        #expect(resolution.pathObject?.sha == blob)
    }
}

/// A short SHA that names more than one object is reported with git's candidates, never guessed.
@Suite("Ambiguous")
final class AmbiguousTests {
    let scratch: Scratch
    let repository: URL

    init() throws {
        scratch = try Scratch()
        repository = scratch.folder("blobs")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try scratch.git(repository, "init", "-q", "-b", "main")
    }

    @Test func ambiguousShortSHA() async throws {
        // a thousand blobs: two share their first four hex digits, as git's shortest abbreviation, almost surely,
        // and since the contents are fixed, the same two every time
        var files: [String] = []
        for index in 0 ..< 1000 {
            let name = "f\(index)"
            try scratch.write(repository, name, "blob \(index)\n")
            files.append(name)
        }
        let shas = try scratch.git(repository, arguments: ["hash-object", "-w"] + files).split(separator: "\n")
        var seen: Set<Substring> = []
        let prefix = try #require(shas.map { $0.prefix(4) }.first { !seen.insert($0).inserted })

        let resolver = Resolver(roots: [], currentDirectory: repository)
        do {
            let resolution = try await resolver.resolve(GitURL(string: "git:\(prefix)"))
            Issue.record("resolved to \(resolution)")
        } catch let error as ResolveError {
            guard case let .ambiguous(rev, candidates) = error else {
                Issue.record("got \(error)")
                return
            }
            #expect(rev == String(prefix))
            #expect(candidates.count >= 2)
            #expect(candidates.allSatisfy { $0.hasPrefix(prefix) && $0.hasSuffix(" blob") })
        }
    }
}
#endif
