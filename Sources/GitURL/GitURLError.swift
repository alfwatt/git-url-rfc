import CGitURL

/// Why the C library refused a `git:` URL, a clone address or a web URL, or a conversion.
public struct GitURLError: Error, Sendable, Hashable, CustomStringConvertible {
    /// The C function that failed.
    public enum Operation: String, Sendable, Hashable {
        case parse          // git_url_parse()
        case format         // git_url_format()
        case fromClone      // git_url_from_clone()
        case fromWeb        // git_url_from_web()
        case toWeb          // git_url_to_web()
        case toClone        // git_url_to_clone()
        case qualify        // git_url_qualify()
        case abbreviate     // git_url_abbreviate()
        case repository     // GitURL(repositoryAt:), reading a repository's git config
    }

    public let operation: Operation

    /// The C library's message, exactly as it gives it, e.g. "not a git: URL".
    public let message: String

    public init(operation: Operation, message: String) {
        self.operation = operation
        self.message = message
    }

    /// Take the message from a `struct git_url_error`, which the caller still releases.
    init(_ operation: Operation, _ error: git_url_error) {
        // a message may quote the input, which needn't be UTF-8: repair it rather than lose it
        self.init(operation: operation, message: error.message.map { String(cString: $0) } ?? "unknown")
    }

    public var description: String { message }
}
