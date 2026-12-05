---
title: "The git: URI Scheme"
abbrev: "git: URIs"
docname: draft-git-uri-scheme-00
category: info
submissiontype: independent
ipr: none
v: 3
date: 2026-12-03
keyword:
  - git
  - URI scheme
  - version control

author:
  -
    fullname: Alf Watt
    email: alf@istumbler.net

normative:
  RFC3986:
  RFC5234:

informative:
  RFC7595:
  RFC7942:
  GIT-URLS:
    title: "git-clone(1): GIT URLS"
    target: https://git-scm.com/docs/git-clone#_git_urls
    author:
      org: The Git Project
  GIT-REVISIONS:
    title: "gitrevisions(7): Specifying revisions and ranges for Git"
    target: https://git-scm.com/docs/gitrevisions
    author:
      org: The Git Project
  GIT-CHECK-REF-FORMAT:
    title: "git-check-ref-format(1): Ensures that a reference name is well formed"
    target: https://git-scm.com/docs/git-check-ref-format
    author:
      org: The Git Project
  NPM-GIT-URLS:
    title: "package.json: Git URLs as Dependencies"
    target: https://docs.npmjs.com/cli/configuring-npm/package-json#git-urls-as-dependencies
    author:
      org: npm, Inc.
  IANA-GIT:
    title: "Provisional URI scheme: git"
    target: https://www.iana.org/assignments/uri-schemes/prov/git
    author:
      org: IANA
    date: 2012-09-23
  GITOID:
    title: "Provisional URI scheme: gitoid"
    target: https://www.iana.org/assignments/uri-schemes/prov/gitoid
    author:
      org: IANA
  SWHID:
    title: "Information technology — SoftWare Hash IDentifier (SWHID) Specification V1.2"
    target: https://www.iso.org/standard/89985.html
    seriesinfo:
      ISO/IEC: 18670:2025
    author:
      org: ISO/IEC
    date: 2025-04
  REDMINE-LINKS:
    title: "Redmine links"
    target: https://www.redmine.org/projects/redmine/wiki/RedmineTextFormattingRedmineLinks
    author:
      org: Redmine
  GITHUB-REFERENCES:
    title: "Autolinked references and URLs"
    target: https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/autolinked-references-and-urls
    author:
      org: GitHub, Inc.
  ORG-GIT-LINK:
    title: "org-git-link.el: link to specific git revisions"
    target: https://orgmode.org/worg/org-contrib/org-git-link.html
    author:
      org: Org mode

--- abstract

This document defines the `git:` URI scheme, which names a git
repository, an object in it (a commit, branch, tag, other ref or range
of commits), or a path in it, with optional hints to the application
that opens it and an optional line anchor. It extends git's own
`git://host[:port]/path` URLs rather than taking a new name: the part of
a `git:` URL that names the repository is the URL git already
understands, and a separator marks where the repository ends and the
object begins.

Opening a `git:` URL only reads. Resolving it never contacts a host,
fetches, clones, checks out or runs hooks.

--- note_Status_of_This_Document

This document is written in the form of an Internet-Draft, but it is not
intended for submission to the IETF or the RFC Editor, and has no
standing with either. The implementations in {{implementation}} are kept
with it and test it.

--- middle

# Introduction {#introduction}

Commits are named in text by a bare SHA, or by a tracker's shorthand:
Redmine's `commit:c6f4d0fd` {{REDMINE-LINKS}}, GitHub's
`owner/repo@a5c3785` {{GITHUB-REFERENCES}}. Those name a commit only
where the tracker reads them, and nothing else can open them. There's no
common way to hand a commit, a file at a revision or a line in it to a
git application: each app's URL scheme, where it has one, is its own.

Several existing forms come close, and none fits:

- git's clone addresses {{GIT-URLS}} (`https://`, `ssh://`, `git://`,
  scp-style `git@host:path`) name a repository but not an object in it;
- web hosts name objects, but each its own way: GitHub's
  `/blob/<rev>/<path>`, GitLab's `/-/blob/<rev>/<path>`, gitiles'
  `/+/<rev>/<path>`, and they need the host;
- npm's `git+https://host/app.git#<commit-ish>` {{NPM-GIT-URLS}} names a
  revision but nothing finer;
- Software Heritage's `swh:1:rev:<sha1>` {{SWHID}} and OmniBOR's
  `gitoid:` {{GITOID}} name an object by its hash alone, with no
  repository and no ref names;
- org-git-link's `git:` links {{ORG-GIT-LINK}} name a file at a
  revision, but only in Emacs, with their own syntax.

A `git:` URL names any of these in one form, without depending on a
host, and can be resolved against a local clone.

# Conventions {#conventions}

{::boilerplate bcp14-tagged}

The grammar uses ABNF {{RFC5234}}, where quoted strings are
case-insensitive, so case-sensitive characters are written with `%x`.
These rules are taken from {{RFC3986}} unchanged: `unreserved`,
`sub-delims`, `pct-encoded`, `pchar` and `IPv6address`; and `DIGIT` from
{{RFC5234}}.

A *revision* is one of a subset of what git's `rev-parse` accepts as one
{{GIT-REVISIONS}}: a full or abbreviated SHA, a ref name such as `main`,
`v1.0` or `refs/notes/commits`, or an expression such as `HEAD~2` or
`main@{1}`. It contains no `:` and no `..` ({{grammar}}), so `:/<text>`,
`<rev>^{/<text>}` with a `:` or `..` in the text, and git's index forms
(`:<path>`, `:<n>:<path>`) can't be named.

# Syntax {#syntax}

## Grammar {#grammar}

~~~ abnf
git-URI       = "git:" git-hier [ "?" hints ] [ "#" anchor ]

git-hier      = "//" authority repo-path [ separator ]
                                            ; a local or remote one
              / current                     ; the current repository

; The repository
authority     = [ git-host [ ":" port ] ]   ; empty: a local one
git-host      = "[" IPv6address "]" / 1*( unreserved / sub-delims )
port          = %x31-39 0*4DIGIT            ; 1 to 65535
repo-path     = 1*( "/" repo-folder )
repo-folder   = 1*pchar                     ; not "-" or "+"

; What follows it
separator     = "/-/" object                ; an object
              / "/+/" path                  ; a path at HEAD
current       = "+/" path                   ; a path at HEAD
              / object                      ; may not start "+/"
object        = rev [ ":" path ]            ; a path only after one
                                            ; revision, not a range
rev           = revision [ ( "..." / ".." ) revision ]
revision      = rev-char *( rev-char / "/" )
rev-char      = unreserved / pct-encoded / sub-delims / "@"
path          = segment-nz *( "/" segment-nz ) [ "/" ]
                                            ; with the "/", a folder
segment-nz    = 1*pchar

; Hints to the application, and a line anchor
hints         = hint *( "&" hint )
hint          = hint-name [ "=" hint-value ]
hint-name     = 1*hint-char
hint-value    = *( hint-char / "=" )
hint-char     = unreserved / pct-encoded / ":" / "@" / "/" / "?"
              / "!" / "$" / "'" / "(" / ")" / "*" / "+" / "," / ";"
anchor        = %x4C line [ "-" %x4C line ] ; "L", case-sensitive
line          = %x31-39 0*8DIGIT            ; 1 to 999999999
~~~

Every `git-URI` is a URI as {{RFC3986}} defines it:
`"//" authority repo-path` is its `"//" authority path-abempty`,
`current` is its `path-rootless`, and `hints` and `anchor` are its
`query` and `fragment`.

ABNF can't say everything, so these rules also apply, to the decoded
text where it says so:

- **The authority** has no `userinfo` and no IPv6 zone, and its host no
  `pct-encoded`, as `git-host` says.
- **Folders.** A `repo-folder` is not `-` or `+`, which are separators
  ({{separators}}). Decoded, it isn't `-`, `.` or `..`, contains no `/`
  (`%2F`), and contains no control character.
- **Revisions.** Each side of a range is a revision in its own right.
  Decoded, a revision doesn't start with `-` or `/` or end with `/`,
  contains no `:`, has no empty, `.` or `..` segment between `/`s, and
  contains no control character. The first `..` in a `rev` ends its
  first revision, so neither revision contains `..` and the second
  doesn't start with `.`.
- **Paths.** Decoded, a `path` has no empty, `.` or `..` segment (a
  final `/` marks a folder, and isn't an empty segment), and contains no
  control character.
- **Ranges.** An `object` whose `rev` is a range has no `path`.
- **Anchors.** A URL with an `anchor` has a `path` to a file, one not
  ending in `/`, and in `L<n>-L<m>`, `m` is greater than `n`.
- **The current form.** In `current`, an `object` doesn't start with
  `+/` ({{separators}}).

## The Three Forms {#forms}

The authority picks the repository:

| Form | Written | Repository |
|---|---|---|
| current | `git:<object>`, `git:+/<path>` | the repository the URL is read in: the one holding the file, issue or commit message it appears in |
| local | `git:///<path>…` | the repository at that absolute path on this computer: an empty authority |
| remote | `git://<host>[:<port>]/<path>…` | the repository git's `git://` URL names, resolved to a local clone ({{resolution}}) |

The local form hands a repository, object or file explicitly to an
application on the same computer. It SHOULD NOT be shared to other
computers or put in text that is kept ({{security}}).

A URL in the local or remote form may stop after the repository path,
naming just the repository: `git://gitlab.com/team/sub/app`. The current
form always names an object or a path; `git:` alone names nothing.

## Separators {#separators}

The repository path can't show where it ends: `.git` is optional, and
hosts allow nested groups (`gitlab.com/team/sub/app`), and a handler
can't ask the host ({{security}}). So a separator ends it, and says what
follows, so that `main` can't be read as either a branch or a file (git
needs `--` for that):

- `/-/` is followed by an object ({{objects}}):
  `git://host/team/app/-/3ebb52b`, `…/-/v1.2..main`;
- `/+/` is followed by a path at `HEAD` ({{resolve-object}}), as
  committed rather than in the working tree:
  `git://host/team/app/+/src/roman.c`.

The **first** `/-/` or `/+/` after the authority ends the repository.
What follows it needs no escaping, even a branch such as `release/+/x`:
`git://github.com/alfwatt/pantheon/-/release/+/x`.

For that to work, a folder in the repository path can't be written `-`
or `+`:

- **A folder named `+`** is written `%2B`:
  `git:///Users/alf/Developer/odd/%2B/repo/-/main`. `+` is a reserved
  character, so {{RFC3986}} keeps `%2B` distinct from `+`, and a
  normaliser MUST NOT decode it.
- **A folder named `-`** can't be named at all. `-` is unreserved, so
  {{RFC3986}} says `%2D` and `-` are the same, and a normaliser may turn
  one into the other. A repository whose path has a folder named `-`
  can't be named by a `git:` URL; `git:///Users/alf/%2D/repo` is
  refused.

With the separator and what follows it removed, a URL in the remote form
is a `git://` URL in git's own syntax {{GIT-URLS}}, but not necessarily
one git can clone as written ({{clone-addresses}}).

In the current form no separator is written: `git:<object>` is an object
and `git:+/<path>` a path. A revision that starts with `+/` is written
`%2B/`, as a folder named `+` is `%2B`.

## Objects {#objects}

After `/-/`, or after `git:` in the current form, comes an object:

| Object | Example |
|---|---|
| a commit, or any object (tree, blob, tag), by its full SHA or at least 7 hex digits of it | `git:45ae551`, `git:45ae5517ac951c34d3d3fd4a09eb7b1ed5454781` |
| a branch or tag | `git:main`, `git:v1.0`, `…/-/release/2.0` |
| another ref | `git:HEAD`, `git:refs/notes/commits` |
| a revision expression | `git:HEAD%5E`, `git:main@%7B1%7D` |
| a range: commits in B not in A | `git:45ae551..d2fca6d` |
| a range: commits in either, not both | `git:v1.0...main` |
| a file at a revision | `git:45ae551:src/roman.c` |
| a folder at a revision | `git:45ae551:src/`, `…/-/main:src/` |

A writer SHOULD abbreviate a SHA to no fewer than 7 hex digits. git's
default abbreviation is at least that, and grows with the repository,
though git accepts as few as 4. The grammar doesn't enforce it, since a
revision may be any name: a shorter run of hex digits still resolves as
git resolves it ({{resolve-object}}), but a converter to a web URL takes
fewer than 7 as a ref ({{web-hosts}}).

A path ending in `/` is a folder, and without one it's a file:
`git:+/src/` and `git:+/src` name different things, and a handler MUST
NOT resolve one as the other ({{resolve-object}}). The root folder, an
empty path, has no form ({{q-root}}).

A path at a revision uses git's `<rev>:<path>`. Ref names can't contain
`:` {{GIT-CHECK-REF-FORMAT}}, so the split at the first `:` is
unambiguous, and a path may contain more:
`git:main:dir/file:with:colons`. Ref names can't contain `..` either, so
the first `..` splits a range.

`git::<path>` is refused: in git's syntax, `:<path>` names the copy in
the index (the staged copy), which isn't something a URL can share. A
path at `HEAD` is `git:+/<path>`.

A path is at one revision. `A..B:path`, which git would read as
`A..(B:path)`, is refused ({{q-range-path}}).

## Hints {#hints}

Hints to the application go in the query, so the fragment stays free for
a line anchor, as on the web hosts:

- `action=reveal` selects the object in its history; `action=open` shows
  it alone, in its own window. Without `action`, the application
  chooses.
- `branch=<name>` is a hint: if the branch on show doesn't contain the
  commit, show this one.

An application MUST ignore hints it doesn't know, and MUST NOT act on a
hint in a way that changes the repository without asking ({{security}}).
Of hints with the same name, the first wins. Hints don't change what the
URL names: two URLs that differ only in their hints name the same
object.

## Line Anchors {#line-anchors}

A line or line range goes in the fragment, as GitHub writes it: `#L42`,
`#L10-L20`. It needs a path to a file ({{grammar}}):
`git:45ae551:src/roman.c#L10-L20`. Lines are numbered from 1. A fragment
that isn't a line anchor is refused, and so is GitLab's `#L10-20` in a
`git:` URL (it's converted, {{web-hosts}}).

## Escaping and Normal Form {#normal-form}

Characters that git allows in a revision or path but a URL doesn't are
percent-encoded: a space is `%20`, `^` is `%5E`, `{` and `}` are `%7B`
and `%7D`, `#` and `?` are `%23` and `%3F`, `%` is `%25`. Parsers decode
them, and a decoded control character (`%00`–`%1F`, `%7F`) is refused.
The bytes encoded are the UTF-8 of the name; a path that git stores as
other bytes is encoded byte for byte.

The normal form of a `git:` URL is:

- the scheme `git` and the host in lower case;
- percent-escapes only where needed, with upper-case hex digits;
  unreserved characters unescaped (`%7E1` is `~1`);
- a folder named `+` written `%2B`, and a revision starting `+/` in the
  current form written `%2B/`;
- a hint written `name` when its value is empty, otherwise `name=value`,
  with `&`, `=` and `+` in a name or value escaped (`+` so that a form
  decoder can't read it as a space);
- the port as written, though matching clones and converting ignore it
  ({{clone-addresses}}).

A trailing `/` after the repository path is refused rather than dropped
(after a path it marks a folder), and so is `.`, `..` or an empty
segment anywhere in the path, which the dot-segment removal of
{{RFC3986}} would otherwise rewrite.

# Examples {#examples}

These come from `Fixtures/parse.tsv` ({{implementation}}), which has
these and more:

| URL | Names |
|---|---|
| `git:45ae551` | commit 45ae551 in the current repository |
| `git:v1.0...main` | the commits in either v1.0 or main, not both |
| `git:45ae551:src/roman.c` | the file at commit 45ae551 |
| `git:+/src/roman.c` | the file at HEAD |
| `git:%2B/x` | branch `+/x` (not a path) |
| `git:///Users/alf/Developer/pantheon/+/src/roman.c` | a file at the local repository's HEAD |
| `git://github.com/alfwatt/pantheon/-/45ae551` | a commit in a remote repository |
| `git://gitlab.com/team/sub/app/-/main:src/` | a folder on branch main |
| `git://github.com/alfwatt/pantheon/-/release/+/x` | branch `release/+/x` |
| `git://github.com/alfwatt/pantheon/-/45ae551?action=reveal&branch=main` | reveal it, on main if the branch on show doesn't have it |
| `git:45ae551:src/roman.c?action=open#L10-L20` | lines 10 to 20, opened alone |

And from `Fixtures/invalid.tsv`, which says why each is refused, and has
more:

| URL | Refused because |
|---|---|
| `git::README.md` | `:<path>` is git's index |
| `git:///Users/alf/%2D/repo/-/main` | a folder named `-` |
| `git:+/src/../../etc/passwd` | a `..` segment |
| `git:45ae551..d2fca6d:README.md` | a path at a range |
| `git:45ae551#L10` | a line anchor without a path |
| `git://git@github.com/alfwatt/pantheon` | a user |

# Resolution {#resolution}

Resolving a URL finds the repository, then the object in it. It only
reads ({{security}}).

## The Repository {#resolve-repository}

- **Current:** the repository the URL is read in ({{forms}}). Outside
  one, a handler has none and MAY ask.
- **Local:** the repository at the path. A handler that doesn't have it
  open MAY offer to add it.
- **Remote:** a local clone whose remote has the same URL once both are
  normalised. A remote's URL is compared after git's
  `url.<base>.insteadOf` rewriting, and also as written, so either
  address finds the clone. Normalising a clone address
  ({{clone-addresses}}) drops the user, transport, port, `.git` and
  trailing `/`, so scp-style `git@github.com:alfwatt/KitBridge.git`
  matches `git://github.com/alfwatt/KitBridge`. The repository path is
  compared case-sensitively, though some hosts (GitHub) aren't, so
  `…/AlfWatt/Pantheon` doesn't match a remote of
  `…/alfwatt/pantheon` ({{q-identity}}). A handler finds clones among
  the repositories it knows. Several may match (forks, worktrees,
  duplicate checkouts): a handler tries the matches in order of clone
  path, then remote name, and uses the first in which the whole URL
  resolves, or it MAY ask. With none, it MAY offer the web page
  ({{web-hosts}}) or a clone ({{clone-addresses}}).

## The Object {#resolve-object}

- **`/-/<rev>`** in the current and local forms is resolved as git
  resolves the revision, e.g.
  `git rev-parse --verify --end-of-options <rev>`. In the remote form,
  each revision, and each side of a range, is split into a name,
  everything before the first `~`, `^` or `@{`, and a suffix, and
  resolved by its name:
  1. a full SHA, exactly 40 or 64 hex digits, is used as written and
     never tried as a branch;
  2. `HEAD` or `@` is the remote's HEAD, chosen as `/+/` chooses it
     below; with none the URL doesn't resolve, and it never falls back
     to the clone's own HEAD;
  3. a name that is one of the remote's branches, as last fetched,
     resolves as `refs/remotes/<remote>/<name>` with the suffix kept, so
     `main~2` is two commits before the remote's `main`, and a remote
     branch wins over a tag or short SHA of the same name;
  4. anything else resolves as git resolves it in the clone.

  So `/-/main:<path>` and `/+/<path>` agree when main is the remote's
  default branch. Only reflog forms (`main@{1}`, `@{upstream}`) depend
  on the clone, and may differ between clones: writers SHOULD NOT use
  them in remote-form URLs meant to be shared. A handler MUST report a
  short SHA that's ambiguous as such, never guess.
- **`/-/<rev>:<path>`** is the file or folder at that path in that
  revision ({{objects}}). A mismatch doesn't resolve: the handler
  reports it rather than open the other. A submodule, a commit in the
  tree, is a folder in the working tree, and either is accepted.
- **`/+/<path>`** is the path at `HEAD`, as committed:
  - in the current and local forms, the repository's `HEAD`;
  - in the remote form, the remote's `HEAD`:
    `refs/remotes/<remote>/HEAD` in the local clone, not the branch the
    clone has checked out. If the clone doesn't have it,
    `<remote>/main`, then `<remote>/master`. With none, the URL doesn't
    resolve.
- **A range** resolves to its two revisions.
- **A missing object** (not fetched, or rewritten) doesn't resolve.
  Following a rewrite is an open question ({{q-resolving}}).

A path in a commit's tree can't leave the repository, but the file at
that path in the working tree can. A handler MAY open the working-tree
file, to edit it or when the revision is the one checked out, and it's
that file which is checked: one that leaves the repository once symlinks
are followed doesn't resolve ({{security}}).

# Conversion {#conversion}

## Clone Addresses {#clone-addresses}

A clone address converts to the `git:` URL of its repository:

| Clone address | `git:` URL |
|---|---|
| `https://gitlab.com/team/sub/app.git` | `git://gitlab.com/team/sub/app` |
| `ssh://git@gitlab.com/team/sub/app.git` | `git://gitlab.com/team/sub/app` |
| `git@gitlab.com:team/sub/app.git` (scp-style) | `git://gitlab.com/team/sub/app` |
| `ssh://git@gitlab.example.com:2222/team/app.git` | `git://gitlab.example.com/team/app` |
| `git+https://gitlab.com/team/sub/app.git#v1.0` (npm) | `git://gitlab.com/team/sub/app/-/v1.0` |
| `ssh://git@github.com:npm/cli.git#v1.0.27` (npm) | `git://github.com/npm/cli/-/v1.0.27` |
| `file:///Users/alf/Developer/pantheon` | `git:///Users/alf/Developer/pantheon` |
| `/Users/alf/Developer/pantheon`, or its `/.git` | `git:///Users/alf/Developer/pantheon` |
| `/srv/app.git` | `git:///srv/app.git` |

- The user, the transport (`https`, `http`, `ssh`, `git`, and npm's
  `git+…`), the port, `.git` and trailing `/`s are dropped, and the
  host is lower-cased.
- npm's `#<commit-ish>` becomes `/-/<commit-ish>`; `#semver:<range>`
  names versions, not a revision, and is refused.
- A local path keeps a bare repository's `.git` (`/srv/app.git` is its
  real name) and drops a work tree's `/.git` folder. A relative path, or
  one starting `~`, is refused: the caller MUST make it absolute first.

The other way, a `git:` URL's repository converts to an address git can
clone. `git://` is git's unauthenticated daemon, rarely served (GitHub,
GitLab and gitiles don't), so every host gets `https://`:
`https://<host>/<path>.git`, without the port, which was `git://`'s, and
without `.git` on gitiles hosts (`*.googlesource.com`).
`git://gitlab.com/team/sub/app` is
`https://gitlab.com/team/sub/app.git`, and a path that already ends in
`.git` keeps just the one. git can't clone `git:///path`, which has no
host, so a local repository's address is its path. A handler clones only
when the user asks ({{security}}).

So ports are lost both ways. A clone address's port is its transport's
(`ssh://…:2222`, `https://…:8443`), and is dropped; a `git:` URL's
port is `git://`'s, kept in the normal form but ignored when matching
clones ({{resolve-repository}}) and dropped going to `https://`. A
repository served on a port other than its transport's default doesn't
survive the round trip, and the clone address or web page a converter
prints may not be reachable. A handler with a matching clone SHOULD use
that clone's own remote URL instead ({{q-port}}).

## Web Hosts {#web-hosts}

| | GitHub | GitLab | gitiles |
|---|---|---|---|
| repository | `/<owner>/<name>` | `/<group>…/<name>` | `/<path>` |
| `/-/<sha>` | `/commit/<sha>` | `/-/commit/<sha>` | `/+/<sha>` |
| `/-/<ref>` | `/tree/<ref>` | `/-/tree/<ref>` (or `/-/tags/<tag>`) | `/+/<ref>` |
| `/-/A..B`, `/-/A...B` | `/compare/A..B`, `/compare/A...B` | `/-/compare/A..B`, `/-/compare/A...B` | `/+log/A..B` only |
| `/-/<rev>:<file>` | `/blob/<rev>/<file>` | `/-/blob/<rev>/<file>` (or `/-/raw/…`) | `/+/<rev>/<file>` |
| `/-/<rev>:<folder>/` | `/tree/<rev>/<folder>` | `/-/tree/<rev>/<folder>` | `/+/<rev>/<folder>/` |
| `/+/<file>` | `/blob/HEAD/<file>` | `/-/blob/<default-branch>/<file>` | `/+/HEAD/<file>` |
| `/+/<folder>/` | `/tree/HEAD/<folder>` | `/-/tree/<default-branch>/<folder>` | `/+/HEAD/<folder>/` |
| `#L42` | `#L42` | `#L42` | `#42` |
| `#L10-L20` | `#L10-L20` | `#L10-20` | `#10` |

- **Which host runs which:** `github.com` is GitHub, `gitlab.com` GitLab
  and `*.googlesource.com` gitiles. Any other host is unknown unless the
  user or configuration says which software it runs (a self-hosted
  GitLab, GitHub Enterprise), and a converter MUST NOT guess.
- **GitLab's `/-/` separator is `git:`'s**, so nested groups split the
  same way.
- **GitHub has no separator**, so its repository is always
  `<owner>/<name>`; a `git:` URL with a longer path has no GitHub page.
- **gitiles' `/+/` is its revision separator** and `git:`'s path
  separator, so they don't map segment for segment:
  `git://code.googlesource.com/git/+/Documentation/urls.adoc` is
  `https://code.googlesource.com/git/+/HEAD/Documentation/urls.adoc`.
- **`HEAD` to a web URL:** a `/+/` path on GitLab names the default
  branch, looked up in the local clone as the remote's `HEAD`
  ({{resolve-object}}). GitHub and gitiles resolve `HEAD` themselves.
- **A commit or a ref:** a `git:` URL doesn't say which `/-/<rev>` is,
  and the web hosts use different pages. A revision of 7 to 64 hex
  digits is a commit (`/commit/`), unless the converter is given the
  clone's refs and one of them has exactly that name, which wins
  (`/tree/`): `…/-/cafe123` is `/commit/cafe123`, or `/tree/cafe123`
  in a clone with a branch `cafe123`. Fewer than 7 hex digits is a ref.
- **A file or a folder** ({{objects}}): GitHub and GitLab show a folder
  on their tree page, written without the `/`, and a file on their blob
  page. gitiles writes a folder with its `/`.
- **Compare pages aren't git's ranges.** GitHub's and GitLab's
  `compare/A...B` lists the commits of git's `A..B` (and diffs from the
  merge base), their `compare/A..B` is a direct diff of the two, and
  git's symmetric `A...B` has no page. The conversion keeps the dots as
  written ({{q-compare}}).
- **Hints are dropped**, and so are the port ({{clone-addresses}}) and a
  `.git` at the end of the repository path. A line anchor needs a file.

A web URL converts back the same way, with some more rules:

- **A branch with `/` in it:** `git:` writes it in full before `:`
  (`/-/release/2.0:src/roman.c`), but a web URL such as GitLab's
  `/-/blob/release/2.0/src/roman.c` can't show where the branch ends.
  Converting it matches the longest ref the local clone has; with none
  matching, the first segment is the revision. A revision starting
  `refs/heads/` or `refs/tags/`, as gitiles usually writes a branch
  (`/+/refs/heads/<branch>/<path>`) and any host's tree, blob, raw and
  blame pages may, is matched against the clone's refs after that prefix
  in the same way (with none, the next one segment), and keeps the full
  ref name, `/-/refs/heads/release/2.0:src/roman.c`.
- **A folder:** a path on a tree page, or one whose web path ends in
  `/`, is a folder, and its `git:` path ends in `/`:
  `…/-/tree/main/src` is `…/-/main:src/`. A tree page with no path
  names a ref: `…/-/tree/v1.0` is `…/-/v1.0`.
- **A path at `HEAD`**, at the default branch (the remote's `HEAD`) or
  at `refs/heads/<default branch>`, a file or a folder, becomes a `/+/`
  path rather than `/-/main:…`, on every host. One at `refs/tags/…`
  never does.
- **Line anchors** in any of the hosts' forms become `#L<n>` or
  `#L<n>-L<m>`, and GitHub's column anchors become their lines
  (`#L10C3-L20C9` is `#L10-L20`); other fragments and the query are
  dropped.
- **A web URL with no object** is taken as a clone address. But on a
  host other than `github.com`, a URL with no `/-/`, `/+/` or `/+log/`
  separator in which a non-empty path segment at index 2 or later
  (counting from 0), and not the last, is `blob`, `tree`, `raw`,
  `blame`, `commit`, `commits`, `compare` or `src` is refused, rather
  than taken as a repository: it's a page on a web host the converter
  doesn't know (GitHub Enterprise, Gitea or Forgejo, Bitbucket, or an
  old GitLab URL without `/-/`).

# Security Considerations {#security}

A `git:` URL is untrusted input: it arrives in a document, a message or
another application.

- **Opening only reads, and never contacts the host.** A handler MUST
  NOT fetch, clone, pull, check out, reset or run hooks because of a
  URL, and clones only when the user asks. In the remote form the host
  only finds a local clone, so a URL can't make a handler connect
  anywhere, probe a network or leak that it was opened.
- **The local form points git at any folder.** `git:///tmp/x` makes a
  handler run git in a repository it has no reason to trust, whose
  config (`core.fsmonitor`, hooks, `core.worktree`, alternates) is the
  attacker's. A handler MUST neutralise what config can execute, SHOULD
  honour git's `safe.directory` ownership check rather than override it,
  and MAY restrict the local form to repositories the user has already
  opened. The implementation sets:
  - `-c core.hooksPath=/dev/null`, so no hooks run;
  - `-c core.fsmonitor=false`, so no fsmonitor, a command git runs when
    it reads the index;
  - `GIT_OPTIONAL_LOCKS=0`, so a read takes no locks and writes nothing;
  - `GIT_TERMINAL_PROMPT=0`, so git never prompts;
  - `GIT_NO_LAZY_FETCH=1` and an empty `GIT_ALLOW_PROTOCOL=`, no lazy
    fetch and no transports: in a repository configured as a partial
    clone, reading a missing object fetches it, running whatever command
    its config names;
  - `GIT_NO_REPLACE_OBJECTS=1`, no replace refs, so a SHA names the
    content it hashes to.

  `core.worktree` can point the working tree at any folder and can't be
  overridden from the command line, so a handler MUST NOT follow a
  working tree whose `.git` doesn't lead back to the same repository; it
  reads such a repository as if bare, with no working-tree file.
- **Paths can't leave the repository.** `.` and `..` segments are
  refused, encoded or not, and a handler MUST refuse a working-tree file
  that leaves the repository once symlinks are followed
  ({{resolve-object}}).
- **Revisions can't be options.** A revision can't start with `-`, on
  either side of a range, and a handler SHOULD still pass each after
  `--end-of-options`.
- **A ref named like a short SHA wins.** git resolves a ref before an
  abbreviated SHA, so a branch named `45ae551` redirects `git:45ae551`,
  and anyone who can push a branch can make one. Links meant to stay
  right use the full SHA, as stored links do ({{other-links}}); a
  handler MAY warn when a revision of hex digits resolved as a ref.
- **No control characters**, encoded or not, reach a revision, path or
  repository path.
- **Hints never act alone.** `action=reveal` that would need a checkout
  (an application that shows one branch at a time has to check it out)
  MUST ask the user first. The URL alone never causes it.
- **A local path names this computer.** `git:///…` reveals nothing a
  handler doesn't already have, but a URL copied between computers may
  name a different repository, or none, at the same path. It also
  carries the path (a user name, a folder layout) to whoever reads the
  text it's in. The local form is for handing a repository, object or
  file to an application on the same computer, so a URL in it SHOULD NOT
  be shared to other computers or put in text that is kept
  ({{other-links}}).

# Relation to Other Links {#other-links}

- **Tracker shorthand.** Redmine's `commit:c6f4d0fd` and GitHub's
  `a5c3785` name a commit in the project the text is read in, and
  `git:<object>` names one the same way, resolved in the repository the
  text is read in. `commit:repo|c6f4d0fd` and `owner/repo@a5c3785` name
  another repository on the same tracker, where a `git:` URL names it by
  its remote.
- **Hash identifiers.** For a commit with a full SHA-1,
  `swh:1:rev:<sha>` {{SWHID}} names the same commit with no repository;
  a `git:` URL in the local or remote form adds where to find it.
- **Prose ranges.** In text, a range is written
  `git:3ebb52b..git:c3a3707`: two URLs, each of which can be opened. As
  one URL it's `git:3ebb52b..c3a3707`. A reader that joins the two
  writes the second without its `git:`.
- **Finding URLs in prose.** A `git:` URL in text starts at `git:` at
  the start of a word (not after a letter, digit or one of
  `-./+:%@~=&?#$`, so not in `legit:` or another URL's query), and runs
  up to whitespace, a quote, or a character a URL can't have. Trailing
  `.,;:!?'*`, a `)` it doesn't open, a `_` when one comes just before
  `git:`, and a possessive `'s` are punctuation, not part of it (so a
  path that really ends in `'s` loses it). A prose range's second `git:`
  is joined only inside the revision; any other `..git:` ends the match
  before it, so `git:main:a..git:b.txt` is found as `git:main:a`. Text
  that starts like a URL but doesn't parse, such as "the `git:` scheme",
  isn't one. `git_url_find()` does this, and `Fixtures/find.tsv` has the
  cases.
- **Another repository, informally.** "ReportWindow `git:fb28c40`" names
  the repository in prose. A URL carries it:
  `git://github.com/alfwatt/ReportWindow/-/fb28c40`.
- **Qualifying.** A URL in the current form means something only where
  it's read. An app that shows the text somewhere else (a copy, a
  report, another app) SHOULD qualify it with the repository it was read
  in: `git:fb28c40` read in ReportWindow becomes
  `git://github.com/alfwatt/ReportWindow/-/fb28c40`. The repository's
  URL is its remote's (`origin`, or its only remote, after `insteadOf`
  rewriting) converted as a clone address ({{clone-addresses}}). A
  repository with no remote has only a local URL, so a URL in text that
  is shared or kept is left in the current form rather than qualified
  with a path ({{security}}); qualifying with the path is only for
  handing the URL to a local application. `git_url_qualify()` does this,
  and `Fixtures/qualify.tsv` has the cases.
- **Links in text show the short form and go to the long one.** Text
  that's kept (an issue's body, notes and plan, in Markdown) stores a
  commit as a link whose text is the short form and whose target is the
  qualified URL in the remote form with the full SHA (in a repository
  with no remote, the current form with the full SHA, until it has one):
  `[git:45ae551](git://github.com/alfwatt/pantheon/-/45ae5517ac951c34d3d3fd4a09eb7b1ed5454781)`.
  It reads as `git:45ae551`, and still names the right commit when the
  text moves to another repository. A writer that's given a bare
  `git:45ae551` expands it so; a reader shows the link's text. The short
  form is the current form with full SHAs cut to 7 digits and hints
  dropped; `git_url_abbreviate()` makes it, and
  `Fixtures/abbreviate.tsv` has the cases. A link can't be made inside a
  code span or block, where Markdown shows it literally, so a URL to be
  linked isn't written in backticks. Hosts that drop links with schemes
  they don't know, as GitHub does, still show the text.
- **Stored links.** A link that records a commit, such as an issue's
  link to the commit that fixed it, is kept with as much detail as there
  is, so it stays right when the issue or note holding it moves to
  another repository:
  - its `url` is the qualified `git:` URL in the remote form with the
    full SHA, `git://github.com/alfwatt/pantheon/-/45ae551…` (all 40
    or 64 digits), never a short SHA; where the repository has no
    remote, it stays in the current form (with the full SHA) until it
    has one;
  - and the link carries what finds the commit again if the URL stops
    resolving ({{resolve-object}}), as attributes beside `url`:
    `subject`, the commit's first line; `author`, the author's name;
    `authored`, the author date in ISO 8601; `tree`, the tree's SHA; and
    `root`, the repository's root commit, which survives a change of
    remote or path ({{q-identity}}).

  A rewritten commit keeps its subject, author, author date and usually
  its tree, which is how a tool can find it again. A link that records
  only a SHA names no repository, so it is re-pointed to a `git:` URL,
  qualified with the repository it was made in, before the text holding
  it can move.
- **git's own URLs.** `git://host[:port]/path` stays a clone address; a
  `git:` URL in the remote form with no separator is one.

# IANA Considerations {#iana}

This document has no IANA actions. It is not intended for submission,
and registering `git` under {{RFC7595}} would first need the open
questions ({{open-questions}}) settled.

IANA's registry already lists `git` as a provisional scheme
{{IANA-GIT}}, registered in 2012 by Dave Thaler, with Git as the
scheme's creator. It gives the semantics as a link to a git repository,
the syntax only by the example `git://github.com/user/project-name.git`,
and its encoding, interoperability and security considerations as
unknown. This document keeps that meaning: a `git:` URL in the remote
form with no separator is such a link, and the example is one.
Registering this document would update that entry rather than add one,
so its change controller, the registering party or someone representing
the Git project, would have to agree. The registry also lists `gitoid`
{{GITOID}}, which names objects by hash and doesn't overlap.

# Open Questions {#open-questions}

What the design leaves open, and what writing the grammar and code
turned up.

## Repository Identity {#q-identity}

Whether a URL can name a repository by something that survives clones
and moves, e.g. its root commit or an ID kept in the repository, as well
as by path or remote. And whether
`git://github.com/alfwatt/KitBridge.git` and
`git://github.com/alfwatt/KitBridge` are the same URL, or only the same
repository once normalised for matching (the library keeps the `.git` a
`git:` URL is written with). And whether the repository path should be
matched without regard to case on hosts that ignore it, as GitHub does,
so that `git://github.com/AlfWatt/Pantheon` finds a clone of
`alfwatt/pantheon`.

## Hints {#q-hints}

Which actions, beyond `reveal` and `open` (show, diff, blame), or none.
Whether `branch=` needs a strict form alongside the hint. Whether
unknown fragments should be ignored like unknown hints rather than
refused.

## Resolving {#q-resolving}

An ambiguous short SHA, a commit that isn't there (not fetched, or
rewritten), and following a rewrite by tree or by message and author
date ({{other-links}}).

## The Root Folder {#q-root}

`git:main:/`, `git:main:` (git's root tree of main) and an empty path
after `/+/` are refused. Whether a URL should name a revision's root
tree; `…/-/main:/` would follow from the folder rule.

## Strictness {#q-strictness}

This draft refuses, rather than normalises: a trailing `/` after the
repository path; `.` and empty segments as well as `..`; a user in the
authority; a line range `#L10-L10`; GitLab's `#L10-20`; and a line
anchor on a folder. Each could be accepted and normalised instead.

## A Path at a Range {#q-range-path}

`A..B:path`, the change to one file between two revisions, has no form.

## The Port {#q-port}

Whether the scheme should carry a port at all. A `git:` URL's port is
`git://`'s, which hardly any host serves, and the port of the transport
a repository is really cloned over is lost converting either way
({{clone-addresses}}).

## Compare Pages {#q-compare}

Whether a converter should map git's `A..B` to GitHub's and GitLab's
`compare/A...B`, the page that lists the same commits, rather than keep
the dots as written ({{web-hosts}}), and what git's `A...B` should
become.

## Handing Off {#q-handoff}

Which application opens `git:` URLs on macOS and iOS, how an app claims
them without taking over other applications', and how it passes them on
to Retcon, Xcode or a terminal.

# Implementation Status {#implementation}

This section records the implementations of this document, as
{{RFC7942}} describes. They are kept in the same repository as this
document, and tested against the same fixtures, so that the document and
the code can't drift apart. Where they disagree, that's a bug in one of
them.

- `Sources/CGitURL/`: a C library, written to git's coding guidelines so
  that it could move into git, which parses, prints and converts `git:`
  URLs, finds them in prose, and qualifies and abbreviates them. It has
  no dependencies beyond libc.
- `Sources/GitURL/`: a Swift library that wraps the C one, resolves URLs
  against local clones ({{resolution}}), and reads a repository's `git:`
  URL from its git config without running git.
- `Sources/git-url/`: the `git-url` command-line tool, over the Swift
  library.
- Switchboard, in a separate repository: a macOS application over the
  Swift library that claims `git:` URLs, shows how one parses, resolves
  and converts, and hands it on to another application.
- `Fixtures/`: the examples, run through the C library by `make test`
  and through the Swift library by `swift test`.
