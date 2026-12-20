extension Regex {
    /// One match of a ``Regex``.
    ///
    /// Like `Regex.Match`, ``range`` is a range of `String.Index` values.
    /// The raw offsets ferroni reports are kept with the unit they use, so a
    /// match can carry either UTF-8 byte offsets or UTF-16 code unit offsets.
    @dynamicMemberLookup
    public struct Match {
        /// The capture groups of the match.
        public let output: AnyRegexOutput

        /// The matched offset range, as ferroni reports it.
        ///
        /// The unit is UTF-8 bytes when ``isUTF16`` is false and UTF-16 code
        /// units when it is true.
        private let rawRange: Range<Int>

        /// Whether ``rawRange`` counts UTF-16 code units instead of UTF-8 bytes.
        private let isUTF16: Bool

        init(
            output: AnyRegexOutput,
            rawRange: Range<Int>,
            isUTF16: Bool = false,
        ) {
            self.output = output
            self.rawRange = rawRange
            self.isUTF16 = isUTF16
        }

        /// The match as a range of `String.Index` values.
        public var range: Range<String.Index> {
            if isUTF16 {
                let utf16 = output.input.utf16
                let lower = utf16.index(utf16.startIndex, offsetBy: rawRange.lowerBound)
                let upper = utf16.index(lower, offsetBy: rawRange.upperBound - rawRange.lowerBound)
                return lower..<upper
            }
            let utf8 = output.input.utf8
            let lower = utf8.index(utf8.startIndex, offsetBy: rawRange.lowerBound)
            let upper = utf8.index(lower, offsetBy: rawRange.upperBound - rawRange.lowerBound)
            return lower..<upper
        }

        /// The capture group with the given name, or `nil`.
        public subscript(name: String) -> AnyRegexOutput.Element? {
            output[name]
        }

        /// Accesses a member of the typed output.
        public subscript<T>(dynamicMember keyPath: KeyPath<AnyRegexOutput, T>) -> T {
            output[keyPath: keyPath]
        }

        /// Accesses the whole match using the `.0` syntax, as `Regex.Match`
        /// does.
        @_disfavoredOverload
        public subscript(
            dynamicMember keyPath: KeyPath<(AnyRegexOutput, _doNotUse: ()), AnyRegexOutput>
        ) -> AnyRegexOutput {
            output
        }
    }
}

extension Regex.Match: Equatable {}
extension Regex.Match: Hashable {}
extension Regex.Match: Sendable {}
