import CFerroni

/// A multi-pattern scanner, the shape vscode-oniguruma's `OnigScanner` has.
///
/// A scanner compiles a set of patterns once and answers which of them
/// matches next, at or after a position. The earliest match wins; when two
/// patterns match at the same position, the one listed first wins.
///
/// `Scanner` is stateful (searches reuse internal caches), so it is not `Sendable`
/// : synchronize access if a scanner is shared across tasks.
///
/// Unlike ``Regex``, a scanner search takes no per-search limits. A search
/// stopped by a process-wide limit is reported as `nil`, as ferroni's
/// scanner does, not as an error.
///
/// Patterns compile with ``CompileOptions``, like ``Regex``.
/// ``CompileOptions/rejectBacktrackingRisks`` has no scanner equivalent and
/// is ignored.
public final class Scanner {
    private let handle: OpaquePointer
    private let cache: PatternCache?
    /// One captures buffer reused by every search; the C side reuses its
    /// allocation instead of allocating per search.
    private var captures = Ferroni.emptyCaptures()

    /// Options for one ``Scanner`` search.
    public struct Options: Sendable, Hashable {
        /// Options for ``Scanner`` searches.
        ///
        /// The bits match vscode-oniguruma's `FindOption`.
        public struct FindOptions: OptionSet, Sendable, Hashable {
            public let rawValue: UInt32

            public init(rawValue: UInt32) {
                self.rawValue = rawValue
            }

            /// The start of the text is not the start of the string, so `\A`
            /// does not match there.
            public static let notBeginString = Self(rawValue: 1)
            /// The end of the text is not the end of the string, so `\z` and
            /// `\Z` do not match there.
            public static let notEndString = Self(rawValue: 2)
            /// The start position is not the start of the search, so `\G`
            /// does not match there.
            public static let notBeginPosition = Self(rawValue: 4)
        }

        /// The find options passed to ferroni.
        public var findOption: FindOptions

        /// Whether start positions and capture offsets are UTF-16 code units.
        ///
        /// When `false` they are UTF-8 byte offsets.
        public var usesUTF16: Bool

        public init(findOption: FindOptions = [], usesUTF16: Bool = false) {
            self.findOption = findOption
            self.usesUTF16 = usesUTF16
        }
    }

    /// Compiles `patterns`.
    ///
    /// - Parameters:
    ///   - patterns: The patterns, in priority order: the first one wins a tie.
    ///   - options: Compile options, as for ``Regex``. The default captures
    ///     unnamed groups, as vscode-oniguruma does.
    ///   - prefilter: Use the multi-pattern DFA pre-filter.
    ///   - prefilterWarmup: Searches answered before the pre-filter is built.
    /// - Throws: ``RegexError`` when a pattern is invalid.
    public init(
        _ patterns: [String],
        options: CompileOptions = CompileOptions(capturesUnnamedGroups: true),
        prefilter: Bool = true,
        prefilterWarmup: UInt32 = 32,
    ) throws {
        self.handle = try Self.makeHandle(
            patterns: patterns,
            options: options,
            prefilter: prefilter,
            prefilterWarmup: prefilterWarmup,
            cacheHandle: nil,
        )
        self.cache = nil
    }

    /// Compiles `patterns`, sharing compiled patterns through `cache`.
    ///
    /// Patterns already in the cache are reused, the others are compiled and
    /// added. A failed build leaves the cache unchanged.
    ///
    /// - Throws: ``RegexError`` when a pattern is invalid.
    public init(
        _ patterns: [String],
        options: CompileOptions = CompileOptions(capturesUnnamedGroups: true),
        prefilter: Bool = true,
        prefilterWarmup: UInt32 = 32,
        cache: PatternCache,
    ) throws {
        self.handle = try Self.makeHandle(
            patterns: patterns,
            options: options,
            prefilter: prefilter,
            prefilterWarmup: prefilterWarmup,
            cacheHandle: cache.handle,
        )
        self.cache = cache
    }

    deinit {
        ferroni_ffi_scanner_free(handle)
        ferroni_ffi_captures_free(&captures)
    }

    private static func makeHandle(
        patterns: [String],
        options: CompileOptions,
        prefilter: Bool,
        prefilterWarmup: UInt32,
        cacheHandle: OpaquePointer?,
    ) throws -> OpaquePointer {
        var cConfig = FerroniFFIScannerConfig(
            case_insensitive: options.caseInsensitive,
            dot_matches_newline: options.dotMatchesNewline,
            multi_line_anchors: options.multiLineAnchors.map { $0 ? 1 : 0 } ?? -1,
            extended: options.extended,
            captures_unnamed_groups: options.capturesUnnamedGroups,
            optimize_backtracking: options.optimizeBacktracking,
            syntax: options.syntax.rawValue,
            prefilter: prefilter,
            prefilter_warmup: prefilterWarmup,
        )
        var error = Ferroni.emptyError()
        let handle = withPatterns(patterns) { blob, blobLength, starts, count in
            if let cacheHandle {
                return ferroni_ffi_scanner_new_with_pattern_cache(
                    blob,
                    blobLength,
                    starts,
                    count,
                    &cConfig,
                    cacheHandle,
                    &error,
                )
            }
            return ferroni_ffi_scanner_new(
                blob,
                blobLength,
                starts,
                count,
                &cConfig,
                &error,
            )
        }
        guard let handle else {
            throw Ferroni.takeError(&error)
                ?? RegexError(
                    kind: .internalError,
                    code: 0,
                    message: "ferroni returned no compiled scanner",
                )
        }
        return handle
    }

    /// Calls `body` with the concatenated UTF-8 patterns and the offsets that
    /// split them. The pointers are only valid during the call.
    private static func withPatterns<R>(
        _ patterns: [String],
        _ body: (UnsafePointer<UInt8>?, Int, UnsafePointer<Int>?, Int) -> R,
    ) -> R {
        var blob: [UInt8] = []
        var starts: [Int] = []
        starts.reserveCapacity(patterns.count + 1)
        for pattern in patterns {
            starts.append(blob.count)
            blob.append(contentsOf: pattern.utf8)
        }
        starts.append(blob.count)
        return blob.withUnsafeBufferPointer { blob in
            starts.withUnsafeBufferPointer { starts in
                body(blob.baseAddress, blob.count, starts.baseAddress, patterns.count)
            }
        }
    }

    /// Finds the next match in `text`.
    ///
    /// `start` is a UTF-8 byte offset unless ``Scanner/Options/usesUTF16`` is
    /// true, in which case it is a UTF-16 code unit offset and the result's
    /// offsets are UTF-16 code units too. A UTF-8 start must be on a character
    /// boundary and no further than the end of the text.
    @inlinable
    @inline(always)
    public func findNextMatch(
        in text: String,
        startingAt start: Int = 0,
        options: Options = Options(),
    ) throws -> (index: Int, match: Regex.Match)? {
        try search(in: SearchText(text), id: nil, startingAt: start, options: options)
    }

    /// Finds the next match in `text`.
    ///
    /// `text` is searched as its own string, but the match offsets are offsets
    /// into the string it was sliced from, so their `String.Index` values work
    /// with the original string too. `start` is relative to `text`.
    @inlinable
    @inline(always)
    public func findNextMatch(
        in text: Substring,
        startingAt start: Int = 0,
        options: Options = Options(),
    ) throws -> (index: Int, match: Regex.Match)? {
        try search(in: SearchText(text), id: nil, startingAt: start, options: options)
    }

    /// Like `findNextMatch(in:startingAt:options:)`, passing a stable ID
    /// for the text so repeated searches that advance through it can reuse the
    /// scanner's per-pattern cache.
    @inlinable
    @inline(always)
    public func findNextMatch(
        in text: String,
        id: UInt64,
        startingAt start: Int = 0,
        options: Options = Options(),
    ) throws -> (index: Int, match: Regex.Match)? {
        try search(in: SearchText(text), id: id, startingAt: start, options: options)
    }

    /// Like `findNextMatch(in:id:startingAt:options:)`, taking a `Substring`.
    @inlinable
    @inline(always)
    public func findNextMatch(
        in text: Substring,
        id: UInt64,
        startingAt start: Int = 0,
        options: Options = Options(),
    ) throws -> (index: Int, match: Regex.Match)? {
        try search(in: SearchText(text), id: id, startingAt: start, options: options)
    }

    @usableFromInline
    func search(
        in search: SearchText,
        id: UInt64?,
        startingAt start: Int,
        options: Options,
    ) throws -> (index: Int, match: Regex.Match)? {
        var index = 0
        var error = Ferroni.emptyError()
        let result = Ferroni.withUTF8(search.text) { pointer, length in
            if let id {
                ferroni_ffi_scanner_find_next_match_with_id(
                    handle,
                    pointer,
                    length,
                    id,
                    start,
                    options.findOption.rawValue,
                    options.usesUTF16,
                    &index,
                    &captures,
                    &error,
                )
            } else {
                ferroni_ffi_scanner_find_next_match(
                    handle,
                    pointer,
                    length,
                    start,
                    options.findOption.rawValue,
                    options.usesUTF16,
                    &index,
                    &captures,
                    &error,
                )
            }
        }
        return try Self.result(
            result,
            index: index,
            captures: captures,
            search: search,
            isUTF16: options.usesUTF16,
            error: &error,
        )
    }

    private static func result(
        _ result: Int32,
        index: Int,
        captures: FerroniFFICaptures,
        search: SearchText,
        isUTF16: Bool,
        error: inout FerroniFFIError,
    ) throws -> (index: Int, match: Regex.Match)? {
        guard result >= 0 else {
            throw Ferroni.takeError(&error)
                ?? RegexError(
                    kind: .internalError,
                    code: 0,
                    message: "ferroni scanner search failed",
                )
        }
        guard result == 1, let data = captures.data, captures.length > 0 else { return nil }
        let baseOffset = search.offset(isUTF16: isUTF16)
        let rawRange = (Int(data[0].start) + baseOffset)..<(Int(data[0].end) + baseOffset)
        let output: AnyRegexOutput
        if captures.length == 1 {
            // The common case of a pattern without groups: keep the only
            // element inline instead of building an array for it.
            output = AnyRegexOutput(
                input: search.base,
                element: AnyRegexOutput.Element(
                    input: search.base,
                    rawRange: rawRange,
                    isUTF16: isUTF16,
                    name: nil,
                ),
            )
        } else {
            output = AnyRegexOutput(
                input: search.base,
                elements: elements(
                    from: captures,
                    in: search.base,
                    isUTF16: isUTF16,
                    baseOffset: baseOffset,
                ),
            )
        }
        return (
            index: Int(index),
            match: Regex.Match(output: output, rawRange: rawRange, isUTF16: isUTF16),
        )
    }

    private static func elements(
        from captures: FerroniFFICaptures,
        in text: String,
        isUTF16: Bool,
        baseOffset: Int,
    ) -> [AnyRegexOutput.Element] {
        guard let data = captures.data else { return [] }
        return (0..<Int(captures.length)).map { offset in
            let capture = data[offset]
            return AnyRegexOutput.Element(
                input: text,
                rawRange: (Int(capture.start) + baseOffset)..<(Int(capture.end) + baseOffset),
                isUTF16: isUTF16,
                name: nil,
            )
        }
    }

    /// Compiled patterns shared between ``Scanner`` instances.
    ///
    /// A grammar builds one scanner per rule context, and the same patterns
    /// recur across them. Passing one cache to every scanner compiles each
    /// distinct pattern once. The cache keeps its own references, so clearing
    /// it never affects scanners that were already built.
    public final class PatternCache {
        let handle: OpaquePointer

        public init() {
            self.handle = ferroni_ffi_scanner_pattern_cache_new()
        }

        deinit {
            ferroni_ffi_scanner_pattern_cache_free(handle)
        }

        /// Number of compiled patterns the cache holds.
        public var count: Int {
            Int(ferroni_ffi_scanner_pattern_cache_len(handle))
        }

        /// Whether the cache holds no compiled pattern.
        public var isEmpty: Bool {
            ferroni_ffi_scanner_pattern_cache_is_empty(handle)
        }

        /// Drops the cache's references. Scanners already built keep theirs.
        public func clear() {
            ferroni_ffi_scanner_pattern_cache_clear(handle)
        }
    }
}
