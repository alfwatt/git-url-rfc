import Foundation

/// Where a `git:` URL resolves in a local repository: the repository, the objects, and the path.
public struct Resolution: Sendable, Hashable {
    /// The kinds of git object.
    public enum ObjectType: String, Sendable, Hashable {
        case commit, tree, blob, tag
    }

    /// A revision and the object it names.
    public struct Object: Sendable, Hashable {
        /// The revision as it was given to git, e.g. "45ae551", "HEAD" or "v1.0". In the remote form, one read as
        /// the remote's names its ref, e.g. "refs/remotes/origin/main~2" for `/-/main~2`, and one that isn't, e.g. a
        /// tag or a SHA, is as written.
        public let rev: String
        /// The object's full SHA.
        public let sha: String
        public let type: ObjectType

        public init(rev: String, sha: String, type: ObjectType) {
            self.rev = rev
            self.sha = sha
            self.type = type
        }
    }

    /// The URL that was resolved.
    public let url: GitURL
    /// The repository's working tree, or the folder of a bare repository.
    public let repository: URL
    /// The remote whose URL matched, for a URL in the remote form.
    public let remote: String?
    /// Empty when the URL names only the repository, one object for a revision, and a range's two ends, A then B.
    public let objects: [Object]
    /// The tree or blob at the path, for a URL with a path, read at the last of `objects`.
    public let pathObject: Object?
    /// The path in the working tree, if it is there; never outside the repository, once symlinks are followed.
    public let file: URL?

    public init(url: GitURL, repository: URL, remote: String?, objects: [Object], pathObject: Object?, file: URL?) {
        self.url = url
        self.repository = repository
        self.remote = remote
        self.objects = objects
        self.pathObject = pathObject
        self.file = file
    }

    /// The object the URL names: its revision's, or the end of its range.
    public var object: Object? { objects.last }

    public var path: String? { url.path }

    public var lines: GitURL.Lines? { url.lines }
}

// MARK: -

/// Why a `git:` URL doesn't resolve.
public enum ResolveError: Error, Sendable, Hashable, CustomStringConvertible {
    /// A URL in the current form, read outside any repository.
    case noCurrentRepository(directory: String)
    /// No repository at a local path; `inside` is the one the path is in, if any.
    case noRepository(path: String, inside: String?)
    /// No clone under the roots has a remote with the URL's repository.
    case noClone(repository: String, roots: [String])
    /// A short SHA that names more than one object; the candidates are as git lists them, e.g. "258328b blob".
    case ambiguous(rev: String, candidates: [String])
    /// A revision that doesn't name an object in the repository: not fetched, rewritten, or made up.
    case missing(rev: String, repository: String)
    /// A remote with no HEAD, main or master, for a /+/ path.
    case noRemoteHead(remote: String, repository: String)
    /// A path that isn't in the tree at the revision.
    case pathMissing(path: String, rev: String)
    /// A path whose trailing `/` doesn't match what it names: a folder (a tree) written without one, or a file
    /// written with one. `type` is what it is at the revision.
    case pathKind(path: String, rev: String, type: Resolution.ObjectType)
    /// A path that leaves the repository once symlinks are followed.
    case pathEscapes(path: String, target: String)
    /// The URL can't be converted to find its clones.
    case url(GitURLError)
    /// git failed in a way that isn't one of the above.
    case git(arguments: [String], status: Int32, message: String)

    public var description: String {
        switch self {
        case let .noCurrentRepository(directory):
            "not in a git repository: \(directory)"
        case let .noRepository(path, nil):
            "no git repository at \(path)"
        case let .noRepository(path, inside?):
            "no git repository at \(path); it is inside the one at \(inside)"
        case let .noClone(repository, roots):
            "no clone of \(repository) in \(roots.joined(separator: ", "))"
        case let .ambiguous(rev, candidates):
            (["short object ID \(rev) is ambiguous"] + candidates).joined(separator: "\n  ")
        case let .missing(rev, repository):
            "\(rev) isn't in \(repository)"
        case let .noRemoteHead(remote, repository):
            "\(remote) has no HEAD, main or master in \(repository)"
        case let .pathMissing(path, rev):
            "\(path) isn't in \(rev)"
        case let .pathKind(path, rev, .tree):
            "\(path) is a folder in \(rev); write it \(path)/"
        case let .pathKind(path, rev, type):
            "\(path) is a \(type.rawValue), not a folder, in \(rev); write it without the trailing /"
        case let .pathEscapes(path, target):
            "\(path) leaves the repository, to \(target)"
        case let .url(error):
            error.message
        case let .git(arguments, status, message):
            "git \(arguments.joined(separator: " ")) failed (\(status)): \(message)"
        }
    }
}
