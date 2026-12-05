#if os(macOS) || os(Linux)
import Foundation

/// A temporary folder of throwaway repositories for the resolver tests, removed when the test is done. The tests'
/// own git commands write, to set the repositories up; the resolver under test only reads.
final class Scratch {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// The folder, with symbolic links followed, as git prints paths in it.
    let root: URL

    init() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitURLTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let real = realpath(folder.path, nil) else {
            throw Failure(description: "can't find \(folder.path)")
        }
        defer { free(real) }
        root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func folder(_ path: String) -> URL {
        root.appendingPathComponent(path, isDirectory: true)
    }

    /// Run git in `directory` with no global or system config, and fixed names and dates so SHAs are the same each
    /// run; returns its output without the trailing newline.
    @discardableResult
    func git(_ directory: URL, _ arguments: String...) throws -> String {
        try git(directory, arguments: arguments)
    }

    @discardableResult
    func git(_ directory: URL, arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", directory.path] + arguments
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_AUTHOR_NAME"] = "Test"
        environment["GIT_AUTHOR_EMAIL"] = "test@example.com"
        environment["GIT_AUTHOR_DATE"] = "2026-01-01T00:00:00Z"
        environment["GIT_COMMITTER_NAME"] = "Test"
        environment["GIT_COMMITTER_EMAIL"] = "test@example.com"
        environment["GIT_COMMITTER_DATE"] = "2026-01-01T00:00:00Z"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(description: "git \(arguments.joined(separator: " ")): \(String(decoding: message, as: UTF8.self))")
        }
        let text = String(decoding: data, as: UTF8.self)
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    func write(_ directory: URL, _ path: String, _ text: String) throws {
        let file = directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// Every file under `directory`, with its size and modification date, to show that nothing was written.
    func snapshot(_ directory: URL) -> [String: String] {
        var files: [String: String] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let walk = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else {
            return files
        }
        for case let file as URL in walk {
            let values = try? file.resourceValues(forKeys: Set(keys))
            files[file.path] = "\(values?.fileSize ?? -1) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return files
    }
}
#endif
