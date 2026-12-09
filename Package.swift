// swift-tools-version:6.1

import PackageDescription

let package = Package(
    name: "GitURL",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17), .visionOS(.v1)],
    products: [
        .library(name: "GitURL", targets: ["GitURL"]),
        .executable(name: "git-url", targets: ["git-url"])
    ],
    targets: [
        // The C library, in git's style, which does all the parsing, printing and converting; the Makefile builds
        // the same sources with cc alone
        .target(
            name: "CGitURL",
            path: "Sources/CGitURL",
            publicHeadersPath: "include"
        ),
        // The Swift wrapper over it, and the resolver
        .target(
            name: "GitURL",
            dependencies: ["CGitURL"],
            path: "Sources/GitURL"
        ),
        .executableTarget(
            name: "git-url",
            dependencies: ["GitURL"],
            path: "Sources/git-url"
        ),
        // Reads ../Fixtures by #filePath, shared with the C tests, rather than a copy in resources
        .testTarget(
            name: "GitURLTests",
            dependencies: ["GitURL"],
            path: "Tests/GitURLTests"
        )
    ],
    swiftLanguageModes: [.v6],
    cLanguageStandard: .c99
)
