/// The capture output of a match, like the standard library's
/// `AnyRegexOutput`.
///
/// It is a collection with one ``Element`` per capture group, starting
/// with the whole match at index 0. A group that did not participate in
/// the match has no range and no substring.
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

    /// Where the elements live.
    ///
    /// A match with no capture groups has exactly one element, kept inline so
    /// that no array is allocated. Several elements are a slice of the flat
    /// array a whole search filled, so the matches of a multi-match search
    /// share one allocation. A slice keeps the whole flat array alive, which
    /// is the same memory the search materialized anyway.
    enum Storage: Sendable, Hashable {
        case single(Element)
        case slice(ArraySlice<Element>)
    }

    let input: String

    /// One element per group, starting with group 0.
    let storage: Storage

    init(input: String, element: Element) {
        self.input = input
        self.storage = .single(element)
    }

    init(input: String, elements: [Element]) {
        self.input = input
        if elements.count == 1 {
            self.storage = .single(elements[0])
        } else {
            self.storage = .slice(elements[...])
        }
    }

    init(input: String, elements: ArraySlice<Element>) {
        self.input = input
        if elements.count == 1 {
            self.storage = .single(elements[elements.startIndex])
        } else {
            self.storage = .slice(elements)
        }
    }

    /// The element with the given name, or `nil`.
    public subscript(name: String) -> Element? {
        first(where: { $0.name == name })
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
        case .slice(let elements): elements.count
        }
    }

    public func index(after i: Int) -> Int { i + 1 }
    public func index(before i: Int) -> Int { i - 1 }

    public subscript(position: Int) -> Element {
        switch storage {
        case .single(let element): element
        case .slice(let elements): elements[elements.startIndex + position]
        }
    }
}
