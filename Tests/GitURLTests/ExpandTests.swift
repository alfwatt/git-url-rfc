import GitURL
import Testing

/// GitURL.expand(markdown:repository:resolve:): bare git: URLs in Markdown become links that show what was written
/// and go to the qualified URL, and nothing in code or links changes.
@Suite("Expand")
struct ExpandTests {
    static let repository = try! GitURL(string: "git://github.com/alfwatt/pantheon")
    static let full = "45ae5517ac951c34d3d3fd4a09eb7b1ed5454781"
    static let other = "d2fca6dce9c31b47ce06a0ec1b98892846176c03"

    /// Resolves the two pantheon commits from their short SHAs, as git would, and nothing else.
    static func resolve(_ revision: String, _ url: GitURL) -> String? {
        [full, other].first { $0.hasPrefix(revision.lowercased()) }
    }

    func expand(_ markdown: String, repository: GitURL? = Self.repository, resolve: GitURL.Resolve? = nil) -> String {
        GitURL.expand(markdown: markdown, repository: repository, resolve: resolve).markdown
    }

    /// A local path names this computer, so it isn't written into text that's kept: the URL stays as written.
    @Test func localRepositoryLeftBare() throws {
        let local = try GitURL(string: "git:///Users/alf/Developer/pantheon")
        #expect(expand("fixed by git:45ae551.", repository: local) == "fixed by git:45ae551.")
    }

    @Test(arguments: [
        ("fixed by git:45ae551.", "fixed by [git:45ae551](git://github.com/alfwatt/pantheon/-/45ae551)."),
        ("git:45ae551:src/roman.c#L10-L20 there",
         "[git:45ae551:src/roman.c#L10-L20](git://github.com/alfwatt/pantheon/-/45ae551:src/roman.c#L10-L20) there"),
        ("see git:3ebb52b..git:c3a3707, then",
         "see [git:3ebb52b..git:c3a3707](git://github.com/alfwatt/pantheon/-/3ebb52b..c3a3707), then"),
        ("(git:+/README.md)", "([git:+/README.md](git://github.com/alfwatt/pantheon/+/README.md))"),
        ("- git:main\n  - git:v1.0",
         "- [git:main](git://github.com/alfwatt/pantheon/-/main)\n  - [git:v1.0](git://github.com/alfwatt/pantheon/-/v1.0)"),
        ("ReportWindow git://github.com/alfwatt/ReportWindow/-/fb28c40",
         "ReportWindow [git://github.com/alfwatt/ReportWindow/-/fb28c40](git://github.com/alfwatt/ReportWindow/-/fb28c40)"),
        ("[see git:45ae551]", "[see [git:45ae551](git://github.com/alfwatt/pantheon/-/45ae551)]"),
        ("git://[::1]:9418/srv/app/-/main",
         "[git://\\[::1\\]:9418/srv/app/-/main](git://[::1]:9418/srv/app/-/main)"),
    ])
    func bare(_ markdown: String, _ expanded: String) {
        #expect(expand(markdown) == expanded)
        #expect(expand(expanded) == expanded, "expanding again changes nothing")
    }

    @Test(arguments: [
        "`git:45ae551`",
        "``a `git:45ae551` b``",
        "```\ngit:45ae551\n```",
        "~~~ sh\ngit:45ae551\n~~~\n",
        "text\n\n    git:45ae551\n",
        "<git:45ae551>",
        "[git:45ae551](git://github.com/alfwatt/pantheon/-/45ae551)",
        "[fixed](git://github.com/alfwatt/pantheon/-/45ae551 \"title\")",
        "[git:45ae551][ref]",
        "[ref]: git:45ae551",
        "the `git:` scheme",
        "legit:45ae551",
        "no URL here",
    ])
    func untouched(_ markdown: String) {
        #expect(expand(markdown) == markdown)
    }

    @Test func escapedBackticksAreText() {
        #expect(expand("\\`git:45ae551\\`")
            == "\\`[git:45ae551](git://github.com/alfwatt/pantheon/-/45ae551)\\`")
    }

    @Test func unclosedFenceRunsToTheEnd() {
        #expect(expand("```\ngit:45ae551\n\ngit:d2fca6d") == "```\ngit:45ae551\n\ngit:d2fca6d")
    }

    @Test func listContinuationIsNotCode() {
        let markdown = "- one\n\n    git:45ae551\n"
        #expect(expand(markdown) == "- one\n\n    [git:45ae551](git://github.com/alfwatt/pantheon/-/45ae551)\n")
    }

    @Test func codeAfterTheListEnds() {
        let markdown = "- one\n\nprose\n\n    git:45ae551\n"
        #expect(expand(markdown) == markdown)
    }

    @Test func withoutARepositoryOnlyQualifiedURLsAreLinked() {
        #expect(expand("git:45ae551 and git://h/a/-/45ae551", repository: nil)
            == "git:45ae551 and [git://h/a/-/45ae551](git://h/a/-/45ae551)")
    }

    @Test func resolveCompletesShortSHAs() {
        let expansion = GitURL.expand(markdown: "git:45ae551..git:d2fca6d, git:main and git:abcdef0",
                                      repository: Self.repository, resolve: Self.resolve)
        #expect(expansion.markdown == """
            [git:45ae551..git:d2fca6d](git://github.com/alfwatt/pantheon/-/\(Self.full)..\(Self.other)), \
            [git:main](git://github.com/alfwatt/pantheon/-/main) and git:abcdef0
            """)
        #expect(expansion.unresolved.map(\.description) == ["git://github.com/alfwatt/pantheon/-/abcdef0"])
    }

    @Test func resolveCompletesExistingLinks() {
        let markdown = "[git:45ae551](git://github.com/alfwatt/pantheon/-/45ae551) and [x](git://h/a/-/abcdef0)"
        let expansion = GitURL.expand(markdown: markdown, repository: Self.repository, resolve: Self.resolve)
        #expect(expansion.markdown
            == "[git:45ae551](git://github.com/alfwatt/pantheon/-/\(Self.full)) and [x](git://h/a/-/abcdef0)")
        #expect(expansion.unresolved.map(\.description) == ["git://h/a/-/abcdef0"])
    }

    @Test func aFullSHAStaysAsWritten() {
        let markdown = "git:\(Self.full)"
        #expect(expand(markdown, resolve: Self.resolve)
            == "[git:\(Self.full)](git://github.com/alfwatt/pantheon/-/\(Self.full))")
    }
}
