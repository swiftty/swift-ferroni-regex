/// The capture output of a match, like the standard library's
/// `AnyRegexOutput`.
///
/// It is a collection with one ``Element`` per capture group, starting
/// with the whole match at index 0. A group that did not participate in
/// the match has no range and no substring.
public struct AnyRegexOutput: Sendable, Hashable {
    /// One capture group.
    public struct Element: Sendable, Hashable {
        let input: String
        /// The capture's offset range, in UTF-8 bytes or UTF-16 code units.
        let rawRange: Range<Int>?
        /// Whether ``rawRange`` counts UTF-16 code units instead of UTF-8 bytes.
        let isUTF16: Bool

        public let name: String?

        init(
            input: String,
            rawRange: Range<Int>?,
            isUTF16: Bool = false,
            name: String?,
        ) {
            self.input = input
            self.rawRange = rawRange
            self.isUTF16 = isUTF16
            self.name = name
        }

        public var range: Range<String.Index>? {
            guard let rawRange else { return nil }
            if isUTF16 {
                let utf16 = input.utf16
                let lower = utf16.index(utf16.startIndex, offsetBy: rawRange.lowerBound)
                let upper = utf16.index(lower, offsetBy: rawRange.upperBound - rawRange.lowerBound)
                return lower..<upper
            }
            let utf8 = input.utf8
            let lower = utf8.index(utf8.startIndex, offsetBy: rawRange.lowerBound)
            let upper = utf8.index(lower, offsetBy: rawRange.upperBound - rawRange.lowerBound)
            return lower..<upper
        }

        public var substring: Substring? {
            range.map { input[$0] }
        }
    }

    let input: String

    /// One element per group, starting with group 0.
    let elements: [Element]

    init(input: String, elements: [Element]) {
        self.input = input
        self.elements = elements
    }

    /// The element with the given name, or `nil`.
    public subscript(name: String) -> Element? {
        first(where: { $0.name == name })
    }
}

extension AnyRegexOutput: RandomAccessCollection {
    public var startIndex: Int { elements.startIndex }
    public var endIndex: Int { elements.endIndex }
    public func index(after i: Int) -> Int { i + 1 }
    public func index(before i: Int) -> Int { i - 1 }
    public subscript(position: Int) -> Element { elements[position] }
}
