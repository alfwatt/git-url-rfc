#if os(macOS) || os(Linux)
import Foundation

/// Resolves a `git:` URL to a local repository and the object in it, as draft-git-uri-scheme.md section 5
/// describes, only reading.
///
/// It runs git, with no hooks, optional locks or prompts, and never fetches, clones, checks out or writes. In git
/// itself this would be `repo_get_oid_with_context()`, so the C library has no resolver; this one is Swift only,
/// and only on macOS and Linux, since it runs git with `Process`.
public struct Resolver: Sendable {
    /// The folders searched, two levels deep, for clones of a URL in the remote form.
    public var roots: [URL]
    /// The folder a URL in the current form is read in.
    public var currentDirectory: URL

    /// `~/Developer`, where clones are searched for by default.
    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Developer", isDirectory: true)
    }

    public init(roots: [URL] = [Resolver.defaultRoot], currentDirectory: URL? = nil) {
        self.roots = roots
        self.currentDirectory = currentDirectory
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    }

    // MARK: - Resolving

    /// Find the repository the URL names, then its objects and path.
    ///
    /// A URL in the remote form may match several clones under `roots`, or several remotes in one clone. They are
    /// tried in order of the clone's path, then the remote's name, and the first in which the whole URL resolves
    /// (repository, revisions and path) is used; a later match isn't looked at, even if it would resolve
    /// differently. If it resolves in none, the error from the first is thrown.
    ///
    /// In the remote form, each revision, each side of a range, is read first as the matched remote's branch:
    /// see `remoteRev(_:remote:branches:git:repository:)`.
    public func resolve(_ url: GitURL) async throws(ResolveError) -> Resolution {
        switch url.form {
        case .current:
            let repository: Repository
            do throws(ResolveError) {
                repository = try await Self.repository(at: currentDirectory.path, exact: false)
            } catch {
                throw .noCurrentRepository(directory: currentDirectory.path)
            }
            return try await resolve(url, in: repository, remote: nil)
        case .local:
            let repository = try await Self.repository(at: url.repository ?? "/", exact: true)
            return try await resolve(url, in: repository, remote: nil)
        case .remote:
            let clones = try await clones(of: url)
            var errors: [ResolveError] = []
            for clone in clones {
                do throws(ResolveError) {
                    let repository = try await Self.repository(at: clone.directory, exact: false)
                    return try await resolve(url, in: repository, remote: clone.remote)
                } catch {
                    errors.append(error)
                }
            }
            throw errors.first ?? .noClone(repository: url.description, roots: roots.map(\.path))
        }
    }

    private func resolve(_ url: GitURL, in repository: Repository, remote: String?) async throws(ResolveError) -> Resolution {
        let git = Git(directory: repository.directory)
        var revs: [String] = []
        switch url.separator {
        case nil:
            break
        case .object:
            let rev = url.rev ?? "HEAD"
            if let range = url.range, let dots = rev.range(of: range.rawValue) {
                // the C parser checked there is one, with a revision on each side
                revs = [String(rev[..<dots.lowerBound]), String(rev[dots.upperBound...])]
            } else {
                revs = [rev]
            }
            if let remote {
                let branches = Set(try await Self.remoteBranches(remote, git: git))
                var read: [String] = []
                for rev in revs {
                    read.append(try await Self.remoteRev(
                        rev, remote: remote, branches: branches, git: git, repository: repository.directory
                    ))
                }
                revs = read
            }
        case .path:
            if let remote {
                revs = [try await Self.remoteHead(remote, git: git, repository: repository.directory)]
            } else {
                revs = ["HEAD"]
            }
        }

        var objects: [Resolution.Object] = []
        for rev in revs {
            objects.append(try await Self.object(rev, git: git, repository: repository.directory))
        }

        var pathObject: Resolution.Object?
        var file: URL?
        if let path = url.path, let commit = objects.last {
            // a path ending in / is a folder, and without one a file: git is given it without the /
            let isFolder = path.hasSuffix("/")
            let gitPath = isFolder ? String(path.dropLast()) : path
            let output = try await git.run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(commit.sha):\(gitPath)"])
            guard output.status == 0 else {
                throw .pathMissing(path: path, rev: commit.rev)
            }
            let sha = output.text
            let type = try await Self.type(of: sha, git: git)
            // a submodule, a commit in the tree, is a folder in the working tree: either is accepted
            if type != .commit, (type == .tree) != isFolder {
                throw .pathKind(path: path, rev: commit.rev, type: type)
            }
            pathObject = Resolution.Object(rev: "\(commit.rev):\(gitPath)", sha: sha, type: type)
            file = try repository.workingTreeFile(gitPath)
        }

        return Resolution(
            url: url,
            repository: URL(fileURLWithPath: repository.directory, isDirectory: true),
            remote: remote,
            objects: objects,
            pathObject: pathObject,
            file: file
        )
    }

    /// The object a revision names: an ambiguous short SHA is reported with git's candidates, never guessed.
    private static func object(_ rev: String, git: Git, repository: String) async throws(ResolveError) -> Resolution.Object {
        let output = try await git.run(["rev-parse", "--verify", "--end-of-options", "\(rev)^{object}"])
        guard output.status == 0 else {
            if output.stderr.contains(" is ambiguous") {
                // hint: The candidates are:
                // hint:   258328b blob
                let candidates = output.stderr.split(separator: "\n")
                    .filter { $0.hasPrefix("hint:   ") }
                    .map { $0.dropFirst("hint:".count).trimmingCharacters(in: .whitespaces) }
                throw .ambiguous(rev: rev, candidates: candidates)
            }
            throw .missing(rev: rev, repository: repository)
        }
        let sha = output.text
        return Resolution.Object(rev: rev, sha: sha, type: try await type(of: sha, git: git))
    }

    private static func type(of sha: String, git: Git) async throws(ResolveError) -> Resolution.ObjectType {
        let arguments = ["cat-file", "-t", sha]
        let name = try await git.read(arguments).text
        guard let type = Resolution.ObjectType(rawValue: name) else {
            throw .git(arguments: arguments, status: 0, message: "unknown object type '\(name)'")
        }
        return type
    }

    /// Where a /+/ path in the remote form is read: the remote's HEAD, then its main, then its master, as the
    /// clone last fetched them; never the branch the clone has checked out.
    private static func remoteHead(_ remote: String, git: Git, repository: String) async throws(ResolveError) -> String {
        let head = "refs/remotes/\(remote)/HEAD"
        var candidates = [head, "refs/remotes/\(remote)/main", "refs/remotes/\(remote)/master"]
        let symbolic = try await git.run(["symbolic-ref", "--quiet", head])
        if symbolic.status == 0, !symbolic.text.isEmpty {
            candidates[0] = symbolic.text // name the branch HEAD points at
        }
        for ref in candidates {
            let output = try await git.run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(ref)^{commit}"])
            if output.status == 0 {
                return ref
            }
        }
        throw .noRemoteHead(remote: remote, repository: repository)
    }

    /// A revision in the remote form, as it is given to git: read first as the matched remote's, so that `/-/main`
    /// and a `/+/` path name the remote's commits, not the clone's own branches.
    ///
    /// The revision's name is what comes before its first `~`, `^` or `@{`, none of which a branch name can hold.
    /// - A full SHA, 40 or 64 hex digits, is that object, as git takes it even when a ref has that name.
    /// - `HEAD` or `@` is the remote's HEAD, as a /+/ path reads it, and doesn't resolve if the remote has none.
    /// - One of the remote's branches, as the clone last fetched them, is `refs/remotes/<remote>/<name>`.
    /// - Anything else, a tag, a short SHA, a branch only the clone has, `:/<text>`, is resolved as git resolves it.
    ///
    /// What follows the name is kept, so `main~2` is `refs/remotes/origin/main~2`, two commits before the remote's
    /// main, and doesn't resolve if that has fewer; it never falls back to the clone's own `main~2`.
    private static func remoteRev(
        _ rev: String, remote: String, branches: Set<String>, git: Git, repository: String
    ) async throws(ResolveError) -> String {
        let end = [rev.firstIndex(of: "~"), rev.firstIndex(of: "^"), rev.range(of: "@{")?.lowerBound]
            .compactMap { $0 }.min() ?? rev.endIndex
        let name = String(rev[..<end])
        let rest = rev[end...]
        if (name.count == 40 || name.count == 64), name.allSatisfy(\.isHexDigit) {
            return rev
        }
        if name == "HEAD" || name == "@" {
            return try await remoteHead(remote, git: git, repository: repository) + rest
        }
        if branches.contains(name) {
            return "refs/remotes/\(remote)/\(name)\(rest)"
        }
        return rev
    }

    /// The remote's branches as the clone last fetched them, named as the remote names them: "main", not
    /// "origin/main"; its HEAD isn't one.
    private static func remoteBranches(_ remote: String, git: Git) async throws(ResolveError) -> [String] {
        let prefix = "refs/remotes/\(remote)/"
        return try await git.read(["for-each-ref", "--format=%(refname)", prefix]).lines
            .filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
            .filter { $0 != "HEAD" }
    }

    // MARK: - Refs

    /// The short names of a repository's branches and tags, for `GitURL(webURL:refs:)` to split a web URL's
    /// `<rev>/<path>` with. With a remote, its branches as the remote names them ("main", not "origin/main").
    public func refs(in repository: URL, remote: String? = nil) async throws(ResolveError) -> [String] {
        let git = Git(directory: repository.path)
        var refs: [String] = []
        if let remote {
            refs += try await Self.remoteBranches(remote, git: git)
        } else {
            refs += try await git.read(["for-each-ref", "--format=%(refname:short)", "refs/heads/"]).lines
        }
        refs += try await git.read(["for-each-ref", "--format=%(refname:short)", "refs/tags/"]).lines
        return refs
    }

    // MARK: - Repositories

    /// A repository found on disk.
    struct Repository {
        /// The working tree, or the git folder of a bare repository or of one whose working tree isn't trusted.
        let directory: String
        /// Read without a working tree: a bare repository, or one whose core.worktree moves it elsewhere.
        let isBare: Bool

        /// The path in the working tree, if it exists there; a path that leaves the repository once symlinks are
        /// followed is refused.
        func workingTreeFile(_ path: String) throws(ResolveError) -> URL? {
            guard !isBare, let top = Resolver.realPath(directory),
                  let target = Resolver.realPath(directory + "/" + path) else {
                return nil
            }
            guard target == top || target.hasPrefix(top == "/" ? "/" : top + "/") else {
                throw .pathEscapes(path: path, target: target)
            }
            return URL(fileURLWithPath: target)
        }
    }

    /// The repository at `path`, or, unless `exact`, the one `path` is in.
    ///
    /// The working tree is the folder whose `.git` is the repository's git directory, as git finds it. The config's
    /// core.worktree can name any other folder, and no `-c` overrides it, since git reads it as it finds the
    /// repository; a path checked against that working tree could then be anywhere, and later commands, run in it,
    /// would read whatever repository is there. So a working tree whose `.git` doesn't lead back is ignored, and
    /// the repository is read as a bare one, in its git directory, with no working tree.
    static func repository(at path: String, exact: Bool) async throws(ResolveError) -> Repository {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw .noRepository(path: path, inside: nil)
        }
        let git = Git(directory: path)
        let found = try await git.run(["rev-parse", "--absolute-git-dir", "--is-bare-repository"])
        let lines = found.lines
        guard found.status == 0, lines.count == 2 else {
            throw .noRepository(path: path, inside: nil)
        }
        let gitDirectory = lines[0]
        var repository = Repository(directory: gitDirectory, isBare: true)
        if lines[1] != "true" {
            let top = try await git.read(["rev-parse", "--show-toplevel"]).text
            if leadsTo(gitDirectory, from: top) {
                repository = Repository(directory: top, isBare: false)
            }
        }
        if exact {
            let real = realPath(path)
            guard real == realPath(repository.directory) || real == realPath(gitDirectory)
                    || leadsTo(gitDirectory, from: path) else {
                throw .noRepository(path: path, inside: repository.directory)
            }
        }
        return repository
    }

    /// Whether `folder`'s `.git`, a folder or a file naming one, is `gitDirectory`.
    private static func leadsTo(_ gitDirectory: String, from folder: String) -> Bool {
        let dotGit = URL(fileURLWithPath: folder).appendingPathComponent(".git")
        guard FileManager.default.fileExists(atPath: dotGit.path),
              let found = try? GitConfig.gitDirectory(of: URL(fileURLWithPath: folder)),
              let real = realPath(found.path) else {
            return false
        }
        return real == realPath(gitDirectory)
    }

    /// A clone, and the remote in it whose URL matched.
    struct Clone {
        let directory: String
        let remote: String
    }

    /// The clones under `roots` with a remote whose URL, normalised by the C library, has the URL's host and
    /// repository path, in order of their paths.
    func clones(of url: GitURL) async throws(ResolveError) -> [Clone] {
        let target: GitURL
        do throws(GitURLError) {
            target = try GitURL(cloneAddress: url.cloneAddress())
        } catch {
            throw .url(error)
        }
        let directories = roots.flatMap { Self.repositories(in: $0, depth: 2) }
        let found = await withTaskGroup(of: [Clone].self) { group in
            for directory in directories {
                group.addTask { await Self.matchingRemotes(in: directory, target: target) }
            }
            var clones: [Clone] = []
            for await matches in group {
                clones += matches
            }
            return clones
        }
        guard !found.isEmpty else {
            throw .noClone(repository: target.description, roots: roots.map(\.path))
        }
        return found.sorted { ($0.directory, $0.remote) < ($1.directory, $1.remote) }
    }

    /// The remotes in the clone at `directory` whose URL matches `target`, rewritten with `url.<base>.insteadOf` in
    /// either of two ways, so a URL made from the clone resolves back to it:
    ///
    /// - as git rewrites it, with the rules from every config file git reads: system, global, the repository's,
    ///   and the files they include;
    /// - as `GitURL(repositoryAt:)` rewrites it, with only the rules in the repository's own config file.
    ///
    /// The two differ only when a rule outside the repository's config file applies, usually a global one.
    private static func matchingRemotes(in directory: String, target: GitURL) async -> [Clone] {
        let git = Git(directory: directory)
        // -z: "<key>\n<value>\0" for each, as a remote's or a base's name may hold a space
        let keys = "^(remote\\..*\\.url|url\\..*\\.insteadof)$"
        guard let output = try? await git.run(["config", "-z", "--get-regexp", keys]), output.status == 0 else {
            return []
        }
        var urls: [(remote: String, address: String)] = []
        var insteadOf: [(prefix: String, base: String)] = []
        for entry in output.stdout.split(separator: "\0") {
            guard let newline = entry.firstIndex(of: "\n") else {
                continue // a key with no value
            }
            let key = entry[..<newline]
            let value = String(entry[entry.index(after: newline)...])
            if key.hasPrefix("remote."), key.hasSuffix(".url"), key.count > "remote..url".count {
                urls.append((String(key.dropFirst("remote.".count).dropLast(".url".count)), value))
            } else if key.hasPrefix("url."), key.hasSuffix(".insteadof"), key.count > "url..insteadof".count {
                insteadOf.append((value, String(key.dropFirst("url.".count).dropLast(".insteadof".count))))
            }
        }
        let everywhere = GitConfig(insteadOf: insteadOf)
        let own = try? GitConfig(repositoryAt: URL(fileURLWithPath: directory, isDirectory: true))

        var clones: [Clone] = []
        for (remote, address) in urls {
            let addresses = Set([everywhere.rewritten(address), own?.rewritten(address) ?? address])
            let matches = addresses.contains { address in
                guard let url = try? GitURL(cloneAddress: address) else {
                    return false
                }
                return url.host == target.host && url.repository == target.repository
            }
            if matches, !clones.contains(where: { $0.remote == remote }) {
                clones.append(Clone(directory: directory, remote: remote))
            }
        }
        return clones
    }

    /// The repositories in `folder` and the folders under it, `depth` levels deep: a folder with a `.git` in it,
    /// or a bare repository. A repository's own folders aren't searched, nor hidden folders or symbolic links.
    static func repositories(in folder: URL, depth: Int) -> [String] {
        let manager = FileManager.default
        let path = folder.path
        if manager.fileExists(atPath: path + "/.git") || isBareRepository(path) {
            return [path]
        }
        guard depth > 0, let children = try? manager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return children
            .filter { child in
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values?.isDirectory == true && values?.isSymbolicLink != true
            }
            .sorted { $0.path < $1.path }
            .flatMap { repositories(in: $0, depth: depth - 1) }
    }

    private static func isBareRepository(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let manager = FileManager.default
        return manager.fileExists(atPath: path + "/HEAD")
            && manager.fileExists(atPath: path + "/objects", isDirectory: &isDirectory) && isDirectory.boolValue
            && manager.fileExists(atPath: path + "/refs", isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// The path with every symbolic link followed, or `nil` if it doesn't exist.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else {
            return nil
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
#endif
