extension Regex {
    /// Limits and the start position for a single search.
    ///
    /// Every limit left `nil` keeps ferroni's process-wide setting. A limit
    /// set to zero removes that limit for the search, as in Oniguruma.
    ///
    /// A search that stops at a limit throws instead of reporting "no match".
    public struct Options: Sendable, Hashable {
        /// UTF-8 byte offset at which the search starts. Must lie on a
        /// character boundary and no further than the end of the text.
        ///
        /// The search still sees the text before the offset, so look-behind
        /// keeps working.
        public var start: Int
        /// Stop the search once this much time has passed.
        ///
        /// The engine checks the clock every 512 backtracks, so the deadline
        /// can be exceeded slightly. Durations are rounded up to whole
        /// milliseconds. ``Duration/zero`` removes the limit.
        public var timeout: Duration?
        /// Stop after this many backtracks at one start position.
        public var retryLimitInMatch: UInt64?
        /// Stop after this many backtracks in total.
        public var retryLimitInSearch: UInt64?
        /// Stop once the backtracking stack needs more than this many entries.
        public var matchStackLimit: UInt32?

        public init(
            start: Int = 0,
            timeout: Duration? = nil,
            retryLimitInMatch: UInt64? = nil,
            retryLimitInSearch: UInt64? = nil,
            matchStackLimit: UInt32? = nil,
        ) {
            self.start = start
            self.timeout = timeout
            self.retryLimitInMatch = retryLimitInMatch
            self.retryLimitInSearch = retryLimitInSearch
            self.matchStackLimit = matchStackLimit
        }

        /// Options with no limits, starting at `start`.
        public static func starting(at start: Int) -> Self {
            Self(start: start)
        }
    }
}
