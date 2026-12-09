# git-uri-rfc <a id="git-uri-rfc"></a>

git-uri-rfc: the `git:` URL scheme, its RFC, and C and Swift implementations to test it

From [iStumbler Labs](https://istumbler.net/labs/).


## Contents <a id="contents"></a>

- [Goals](#goals)
- [Contents of the repo](#repo)
- [Building](#building)
- [Scripts](#scripts)
- [Status](#status)
- [MIT License](#license)


## Goals <a id="goals"></a>

A `git:` URL names a git repository, a commit, or a file in one, so a link can be written in an issue, a commit
message or a chat, and opened on the machine which has the clone. The specification is
[draft-git-uri-scheme.md](draft-git-uri-scheme.md), an Internet-Draft not meant for submission. The forms
are:

- `git:45ae551` a commit (or any revision) in the current repository.
- `git:///path/-/rev` an object, at a revision, in the repository at a local path; `/-/` ends the repository path.
- `git://host/path/+/file` a file in the repository on a remote host; `/+/` ends the repository path, and the file
  is read at the default branch.

This repository checks that the grammar holds together: one parser, in C, written so it could go into git, wrapped
by Swift, with shared fixtures which test both, so the draft and the code can't drift apart.


## Contents of the repo <a id="repo"></a>

- `draft-git-uri-scheme.md` the `git:` URL scheme in IETF Markdown (kramdown-rfc): grammar (ABNF), forms,
  resolution, conversion, security.
- `Sources/CGitURL/`, `c/` the C library, in git's coding style, which parses and converts `git:` URLs, and
  `c/test-git-url.c`, a test helper which runs it over the fixtures.
- `Sources/GitURL/` the Swift wrapper over the C library, which adds resolution against local clones, and reads a
  repository's `git:` URL from its git config without running git, for apps that write `git:` links, such as
  issue trackers.
- `Sources/git-url/` the `git-url` command-line tool, which parses, converts and resolves `git:` URLs, and expands
  the bare ones in Markdown into links (`git-url expand`).
- `Fixtures/` the shared test data: `examples.uri` and the `.tsv` files for parsing, conversion, invalid URLs,
  qualifying a URL with its repository, abbreviating one, and finding URLs in prose.
- `Tests/GitURLTests/` Swift tests, driven by the fixtures.
- `bin/` POSIX `sh` scripts.


## Building <a id="building"></a>

Everything builds from the `Makefile`, POSIX `make`, whose header lists every target. The C library builds and
tests with `cc` alone, without Swift or Xcode:

    make test
    make test-cxx       # the same sources built as C++

`make` also writes `compile_flags.txt` for clangd from the same flags.

The Swift package needs Swift 6.1 or later, from Xcode 16 or a Linux toolchain. It builds for macOS 14, iOS 17,
tvOS 17, visionOS 1 and Linux; the resolver, which runs `git`, is macOS and Linux only:

    make swift
    make swift-test
    make check          # test, test-cxx and swift-test

`make install` builds `git-url` for release and prints its plan, a script, to install it in `/usr/local/bin` (or
`PREFIX=/another/prefix`), with `sudo` only where the folder needs it; `make install GO=YES` runs the plan, and
`make uninstall` works the same way. Don't run `make` itself with `sudo`.

    make install
    make install GO=YES

On Linux, `make linux` runs the C tests with clang, which the Swift toolchain brings, and the Swift tests, all into
`.build/linux`, so a folder shared with macOS keeps both builds. From macOS, `make orb` runs it in an OrbStack
machine (`ubuntu`, or `ORB_MACHINE=…`), which sees this folder at the same path. The machine needs `make`:
`make orb-setup` prints the plan to install it as root, and `make orb-setup GO=YES` runs it.

    make orb-setup
    make orb

The Internet-Draft renders as text and HTML with kramdown-rfc and xml2rfc:

    make draft


## Scripts <a id="scripts"></a>

In `bin/`, POSIX `sh`:

- `plan.sh` sourced by `make install`, `make uninstall` and `make orb-setup`, each of which prints its plan, a
  script, and runs it with `GO=YES`.


## Status <a id="status"></a>

A first draft. The questions it leaves open are listed in the draft's Open Questions section.


## License <a id="license"></a>

    The MIT License (MIT)

    Copyright © 2026 Alf Watt <alf@istumbler.net>

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
