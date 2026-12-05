#if os(macOS) || os(Linux)
import Foundation

/// Runs git in a repository, only to read it: optional locks off, no terminal prompt and no hooks, as the Security
/// Considerations of draft-git-uri-scheme.md require.
///
/// A `git:///<path>` URL can point git at any folder, so the repository's config is untrusted input. The commands
/// run here (`rev-parse`, `cat-file -t`, `symbolic-ref`, `config --get-regexp` and `for-each-ref`) read only refs,
/// objects and config, and run nothing a repository's config names, with two exceptions that `options` and
/// `environment` turn off: core.fsmonitor, run when the index is read, and a lazy fetch, run when a partial clone
/// lacks an object. The config can also move the working tree, with core.worktree, which no `-c` overrides, since
/// git reads it as it finds the repository; the resolver checks for that itself.
struct Git: Sendable {
    /// What a git command printed, and how it exited.
    struct Output: Sendable {
        let status: Int32
        let stdout: String
        let stderr: String

        /// The output without its trailing newline.
        var text: String {
            stdout.hasSuffix("\n") ? String(stdout.dropLast()) : stdout
        }

        var lines: [String] {
            text.isEmpty ? [] : text.components(separatedBy: "\n")
        }
    }

    /// The folder git runs in, given to it with `-C`.
    let directory: String

    /// The options every command starts with. A `-c` outranks every config file, so the repository's can't undo them:
    ///
    /// - `core.hooksPath=/dev/null`: no hook runs, though none of these commands would run one.
    /// - `core.fsmonitor=false`: core.fsmonitor names a command, or a daemon to start, that git runs when it reads
    ///   the index, as `rev-parse` does for a revision such as `:path`.
    var options: [String] {
        ["-c", "core.hooksPath=/dev/null", "-C", directory, "-c", "core.fsmonitor=false"]
    }

    /// Variables that would point git at another repository than `directory`, or change what it reads.
    private static let unset: Set<String> = [
        "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_NAMESPACE", "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_PREFIX", "GIT_CEILING_DIRECTORIES", "GIT_DISCOVERY_ACROSS_FILESYSTEM"
    ]

    /// The caller's environment, without `unset`, and with:
    ///
    /// - `GIT_OPTIONAL_LOCKS=0`: git doesn't write the index to refresh it, which only reading shouldn't do.
    /// - `GIT_TERMINAL_PROMPT=0`: git never waits for an answer on a terminal.
    /// - `GIT_NO_LAZY_FETCH=1`: in a partial clone, reading an object it lacks fetches it from the promisor remote,
    ///   which runs the transport the config names, e.g. `remote.<name>.uploadpack` or `core.sshCommand`: any
    ///   command. A missing object doesn't resolve instead. git before 2.45 ignores this, so also:
    /// - `GIT_ALLOW_PROTOCOL=` (empty): no transport is allowed at all, whatever the config's `protocol.*` says.
    /// - `GIT_NO_REPLACE_OBJECTS=1`: a repository's `refs/replace/` would show another object's content under a
    ///   SHA; a SHA names the content it is the hash of.
    /// - `LC_ALL=C`: the ambiguous-object hints are read, so they must be in English.
    static var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment.filter { !unset.contains($0.key) }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["GIT_ALLOW_PROTOCOL"] = ""
        environment["GIT_NO_REPLACE_OBJECTS"] = "1"
        environment["LC_ALL"] = "C"
        return environment
    }

    // MARK: -

    /// Run `git <options> <arguments>`, throwing only if git couldn't be started.
    func run(_ arguments: [String]) async throws(ResolveError) -> Output {
        let command = options + arguments
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<Output, ResolveError>, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Git.runBlocking(command))
            }
        }
        return try result.get()
    }

    /// Run a git command that must succeed, and return its output.
    func read(_ arguments: [String]) async throws(ResolveError) -> Output {
        let output = try await run(arguments)
        guard output.status == 0 else {
            throw .git(arguments: arguments, status: output.status, message: Self.message(output.stderr))
        }
        return output
    }

    /// git's message, without its "fatal: " or "error: " prefix.
    static func message(_ stderr: String) -> String {
        let line = stderr.split(separator: "\n").first.map(String.init) ?? ""
        for prefix in ["fatal: ", "error: "] where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count))
        }
        return line
    }

    private static func runBlocking(_ arguments: [String]) -> Result<Output, ResolveError> {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            return .failure(.git(arguments: arguments, status: -1, message: "can't run git: \(error.localizedDescription)"))
        }

        // read both pipes at once, so that neither fills while the other is read
        let errors = Collected()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errors.data = stderr.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        return .success(Output(
            status: process.terminationStatus,
            stdout: String(decoding: output, as: UTF8.self),
            stderr: String(decoding: errors.data, as: UTF8.self)
        ))
    }

    // MARK: -
    
    /// Data read on another queue; the DispatchGroup's wait orders the write before the read.
    private final class Collected: @unchecked Sendable {
        var data = Data()
    }
}
#endif
