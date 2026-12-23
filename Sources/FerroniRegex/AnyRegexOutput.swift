/// The capture output of a match, like the standard library's
/// `AnyRegexOutput`.
///
/// It is a collection with one ``Element`` per capture group, starting
/// with the whole match at index 0. A group that did not participate in
/// the match has no range and no substring.
///
/// Only the offsets of the groups are stored; an ``Element`` is built when it
/// is accessed.
public struct AnyRegexOutput: Sendable {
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

    /// Where the captures live.
    ///
    /// A match with no capture groups has exactly one range, kept inline so
    /// that no array is allocated. Several ranges are a slice of the flat
    /// array a whole search filled, so the matches of a multi-match search
    /// share one allocation. A slice keeps the whole flat array alive, which
    /// is the same memory the search materialized anyway.
    enum Storage: Sendable, Hashable {
        case single(Range<Int>?)
        case slice(ArraySlice<Range<Int>?>)
    }

    let input: String

    /// Whether the stored ranges count UTF-16 code units instead of
    /// UTF-8 bytes.
    let isUTF16: Bool

    /// The name of each group, starting with group 0. Empty when no group is
    /// named, so the common case allocates nothing.
    let names: [String?]

    /// The offset range of each group, starting with group 0; nil for a group
    /// that did not participate.
    let storage: Storage

    init(input: String, rawRange: Range<Int>?, isUTF16: Bool = false, name: String? = nil) {
        self.input = input
        self.isUTF16 = isUTF16
        self.names = name.map { [$0] } ?? []
        self.storage = .single(rawRange)
    }

    init(input: String, isUTF16: Bool = false, ranges: [Range<Int>?], names: [String?] = []) {
        self.input = input
        self.isUTF16 = isUTF16
        self.names = names
        if ranges.count == 1 {
            self.storage = .single(ranges[0])
        } else {
            self.storage = .slice(ranges[...])
        }
    }

    init(input: String, isUTF16: Bool = false, ranges: ArraySlice<Range<Int>?>, names: [String?] = []) {
        self.input = input
        self.isUTF16 = isUTF16
        self.names = names
        if ranges.count == 1 {
            self.storage = .single(ranges[ranges.startIndex])
        } else {
            self.storage = .slice(ranges)
        }
    }

    /// Builds an output from already-built elements.
    init(input: String, elements: [Element]) {
        self.init(
            input: input,
            isUTF16: elements.first?.isUTF16 ?? false,
            ranges: elements.map(\.rawRange),
            names: elements.map(\.name),
        )
    }

    /// The element with the given name, or `nil`.
    public subscript(name: String) -> Element? {
        guard let position = names.firstIndex(where: { $0 == name }),
            position < endIndex
        else { return nil }
        return self[position]
    }
}

extension AnyRegexOutput: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.input == rhs.input && lhs.elementsEqual(rhs)
    }
}

extension AnyRegexOutput: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(input)
        for element in self {
            hasher.combine(element)
        }
    }
}

extension AnyRegexOutput: RandomAccessCollection {
    public var startIndex: Int { 0 }

    public var endIndex: Int {
        switch storage {
        case .single: 1
        case .slice(let ranges): ranges.count
        }
    }

    public func index(after i: Int) -> Int { i + 1 }
    public func index(before i: Int) -> Int { i - 1 }

    public subscript(position: Int) -> Element {
        Element(
            input: input,
            rawRange: rawRange(at: position),
            isUTF16: isUTF16,
            name: position < names.count ? names[position] : nil,
        )
    }

    private func rawRange(at position: Int) -> Range<Int>? {
        switch storage {
        case .single(let rawRange): rawRange
        case .slice(let ranges): ranges[ranges.startIndex + position]
        }
    }
}
