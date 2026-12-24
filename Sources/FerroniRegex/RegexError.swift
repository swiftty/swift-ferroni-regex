/// An error reported by the ferroni engine.
public struct RegexError: Swift.Error, Sendable, Hashable, CustomStringConvertible {
    /// A broad category for ``RegexError``.
    public enum Kind: UInt32, Sendable, Hashable {
        /// The pattern could not be parsed.
        case syntax = 1
        /// A time limit stopped the search.
        case timeLimit = 2
        /// A retry limit stopped the search.
        case retryLimit = 3
        /// The backtracking stack limit stopped the search.
        case matchStackLimit = 4
        /// Memory allocation failed.
        case memory = 5
        /// An argument was invalid, such as a start offset that is not a
        /// character boundary.
        case invalidArgument = 6
        /// An internal engine error.
        case internalError = 7
        /// Any other engine error.
        case other = 8
        /// The Rust engine panicked; this is a bug in the wrapper or
        /// ferroni and the search did not complete.
        case panic = 9
        /// A precompiled archive was unsupported, malformed, over a resource
        /// limit, or not portable.
        case precompiled = 10
    }

    /// The category of the error.
    public let kind: Kind
    /// The original Oniguruma error code, when there is one.
    public let code: Int32
    /// A human-readable message.
    public let message: String

    public init(kind: Kind, code: Int32, message: String) {
        self.kind = kind
        self.code = code
        self.message = message
    }

    public var description: String { message }
}
