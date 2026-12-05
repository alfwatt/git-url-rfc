import Foundation
@testable import GitURL
import Testing

/// Reading git's config syntax, as `GitURL(repositoryAt:)` does, on every platform.
@Suite("Git config")
struct GitConfigTests {
    @Test func remotesInOrder() {
        let config = GitConfig(text: """
            [core]
            \tbare = false
            [remote "upstream"]
            \turl = https://github.com/upstream/app.git
            \tfetch = +refs/heads/*:refs/remotes/upstream/*
            [remote "origin"]
            \turl = git@github.com:alfwatt/app.git
            \turl = https://mirror.example.com/app.git
            """)
        #expect(config.remotes == [
            .init(name: "upstream", url: "https://github.com/upstream/app.git"),
            .init(name: "origin", url: "git@github.com:alfwatt/app.git") // the first url, as git fetches from
        ])
    }

    @Test func syntax() {
        let entries = GitConfig.entries("""
            # a comment
            ; another
            [Remote "Origin"] url = https://example.com/a.git
            [remote "q\\"uote"]
              URL = "https://example.com/b.git" ; comment
            [remote "x"]
            \turl = https://example.com/c.git # comment
            [remote "y"]
            \turl = https://example.com/\\
            d.git
            [remote "z"]
            \turl = "https://example.com/#e.git"
            [Remote.Old]
            \turl = https://example.com/f.git
            [broken
            \turl = https://example.com/g.git
            """)
        #expect(entries.map { "\($0.section).\($0.subsection ?? "-").\($0.key)=\($0.value)" } == [
            "remote.Origin.url=https://example.com/a.git",
            "remote.q\"uote.url=https://example.com/b.git",
            "remote.x.url=https://example.com/c.git",
            "remote.y.url=https://example.com/d.git",
            "remote.z.url=https://example.com/#e.git",
            "remote.old.url=https://example.com/f.git"
        ])
    }

    @Test func insteadOf() {
        let config = GitConfig(text: """
            [url "git@github.com:"]
            \tinsteadOf = gh:
            [url "https://github.com/alfwatt/"]
            \tinsteadOf = gh:alfwatt/
            """)
        #expect(config.rewritten("gh:team/app") == "git@github.com:team/app")
        #expect(config.rewritten("gh:alfwatt/pantheon") == "https://github.com/alfwatt/pantheon") // the longest prefix
        #expect(config.rewritten("https://example.com/app") == "https://example.com/app")
    }
}

#if os(macOS) || os(Linux)
/// `GitURL(repositoryAt:)` on real repositories, made with git in a scratch folder.
@Suite("Repository URL")
struct RepositoryURLTests {
    @Test func origin() throws {
        let scratch = try Scratch()
        let repo = scratch.folder("app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try scratch.git(repo, "init", "-q")
        try scratch.git(repo, "remote", "add", "upstream", "https://gitlab.com/team/sub/app.git")
        try scratch.git(repo, "remote", "add", "origin", "git@github.com:alfwatt/app.git")
        #expect(try GitURL(repositoryAt: repo).description == "git://github.com/alfwatt/app")
    }

    @Test func onlyRemote() throws {
        let scratch = try Scratch()
        let repo = scratch.folder("app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try scratch.git(repo, "init", "-q")
        try scratch.git(repo, "remote", "add", "upstream", "https://gitlab.com/team/sub/app.git")
        #expect(try GitURL(repositoryAt: repo).description == "git://gitlab.com/team/sub/app")
    }

    @Test func localPath() throws {
        let scratch = try Scratch()
        let repo = scratch.folder("app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try scratch.git(repo, "init", "-q")
        #expect(try GitURL(repositoryAt: repo).description == "git://\(repo.path)")

        // several remotes and no origin: which one is meant isn't known, so the path
        try scratch.git(repo, "remote", "add", "a", "https://github.com/a/app.git")
        try scratch.git(repo, "remote", "add", "b", "https://github.com/b/app.git")
        #expect(try GitURL(repositoryAt: repo).description == "git://\(repo.path)")
    }

    @Test func insteadOf() throws {
        let scratch = try Scratch()
        let repo = scratch.folder("app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try scratch.git(repo, "init", "-q")
        try scratch.git(repo, "config", "url.git@github.com:.insteadOf", "gh:")
        try scratch.git(repo, "remote", "add", "origin", "gh:alfwatt/pantheon")
        #expect(try GitURL(repositoryAt: repo).description == "git://github.com/alfwatt/pantheon")
    }

    /// A linked worktree's `.git` is a file naming its git directory, whose `commondir` leads to the config.
    @Test func worktree() throws {
        let scratch = try Scratch()
        let repo = scratch.folder("app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try scratch.git(repo, "init", "-q", "-b", "main")
        try scratch.git(repo, "commit", "-q", "--allow-empty", "-m", "first")
        try scratch.git(repo, "remote", "add", "origin", "https://github.com/alfwatt/app.git")
        let tree = scratch.folder("app-feature")
        try scratch.git(repo, "worktree", "add", "-q", "-b", "feature", tree.path)
        #expect(try GitURL(repositoryAt: tree).description == "git://github.com/alfwatt/app")
    }

    @Test func bare() throws {
        let scratch = try Scratch()
        let repo = scratch.folder("app.git")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try scratch.git(repo, "init", "-q", "--bare")
        #expect(try GitURL(repositoryAt: repo).description == "git://\(repo.path)")
        try scratch.git(repo, "remote", "add", "origin", "https://github.com/alfwatt/app.git")
        #expect(try GitURL(repositoryAt: repo).description == "git://github.com/alfwatt/app")
    }

    @Test func notARepository() throws {
        let scratch = try Scratch()
        let folder = scratch.folder("plain")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(throws: GitURLError(operation: .repository, message: "no git repository at \(folder.path)")) {
            try GitURL(repositoryAt: folder)
        }
    }

    /// The whole point: a commit named in a note becomes a URL any git app can open.
    @Test func qualifyANote() throws {
        let scratch = try Scratch()
        let repo = scratch.folder("app")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try scratch.git(repo, "init", "-q")
        try scratch.git(repo, "remote", "add", "origin", "https://github.com/alfwatt/pantheon.git")
        let repository = try GitURL(repositoryAt: repo)
        let note = "Fixed by git:45ae551 and git:d2fca6d."
        let urls = try GitURL.matches(in: note).map { try $0.url.qualified(by: repository).description }
        #expect(urls == ["git://github.com/alfwatt/pantheon/-/45ae551", "git://github.com/alfwatt/pantheon/-/d2fca6d"])
    }
}
#endif
