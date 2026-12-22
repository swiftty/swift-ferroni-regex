import CFerroni

// Bridging between the Swift API and the C ABI declared in ferroni_ffi.h.

/// Internal namespace for the C ABI bridging helpers. Not part of the API.
enum Ferroni {}

extension Ferroni {
    static func emptyString() -> FerroniFFIString {
        FerroniFFIString(data: nil, length: 0, capacity: 0)
    }

    static func emptyError() -> FerroniFFIError {
        FerroniFFIError(kind: 0, code: 0, message: emptyString())
    }

    static func emptyRanges() -> FerroniFFIRanges {
        FerroniFFIRanges(data: nil, length: 0, capacity: 0)
    }

    static func emptyCaptures() -> FerroniFFICaptures {
        FerroniFFICaptures(data: nil, length: 0, capacity: 0)
    }

    /// Runs `body` with the UTF-8 bytes of `value`. The pointer is only valid
    /// during the call, and `body` must not store it.
    static func withUTF8<R>(
        _ value: String,
        _ body: (UnsafePointer<UInt8>?, Int) -> R,
    ) -> R {
        value.utf8.withContiguousStorageIfAvailable { buffer in
            body(buffer.baseAddress, buffer.count)
        }
            ?? value.utf8Span.span.withUnsafeBufferPointer { buffer in
                body(buffer.baseAddress, buffer.count)
            }
    }

    /// Runs `body` with the UTF-8 bytes of `value`. The pointer is only valid
    /// during the call, and `body` must not store it.
    static func withUTF8<R>(
        _ value: Substring,
        _ body: (UnsafePointer<UInt8>?, Int) -> R,
    ) -> R {
        value.utf8.withContiguousStorageIfAvailable { buffer in
            body(buffer.baseAddress, buffer.count)
        }
            ?? value.utf8Span.span.withUnsafeBufferPointer { buffer in
                body(buffer.baseAddress, buffer.count)
            }
    }

    /// Copies a C string into a Swift string without freeing it.
    static func decode(_ string: FerroniFFIString) -> String {
        guard let data = string.data, string.length > 0 else {
            return ""
        }
        return String(decoding: UnsafeBufferPointer(start: data, count: string.length), as: UTF8.self)
    }

    /// Copies a C string into a Swift string and frees the C buffer.
    static func take(_ string: FerroniFFIString) -> String {
        defer { ferroni_ffi_string_free(string) }
        return decode(string)
    }

    /// Reads an error and resets it. Returns nil when no error was recorded.
    static func takeError(_ error: inout FerroniFFIError) -> RegexError? {
        guard error.kind != 0 else {
            ferroni_ffi_error_free(&error)
            return nil
        }
        let kind = RegexError.Kind(rawValue: error.kind) ?? .other
        let code = error.code
        let message = decode(error.message)
        ferroni_ffi_error_free(&error)
        return RegexError(
            kind: kind,
            code: code,
            message: message.isEmpty ? "ferroni error \(code)" : message,
        )
    }

    /// Turns the group range at `index` from C into a capture output element.
    ///
    /// `baseOffset` shifts the reported range, for when the searched text is
    /// a slice of `text`.
    @inline(__always)
    static func element(
        from ranges: FerroniFFIRanges,
        index: Int,
        in text: String,
        names: [String?],
        isUTF16: Bool = false,
        baseOffset: Int = 0,
    ) -> AnyRegexOutput.Element {
        let name = index < names.count ? names[index] : nil
        var rawRange: Range<Int>?
        if let data = ranges.data, index < ranges.length {
            let entry = data[index]
            if entry.matched {
                rawRange = (Int(entry.start) + baseOffset)..<(Int(entry.end) + baseOffset)
            }
        }
        return AnyRegexOutput.Element(
            input: text,
            rawRange: rawRange,
            isUTF16: isUTF16,
            name: name,
        )
    }

    /// Turns one match's group ranges from C into capture output elements.
    ///
    /// `offset` is the group index of the match inside `ranges` when several
    /// matches share the array. `baseOffset` shifts every reported range, for
    /// when the searched text is a slice of `text`.
    static func elements(
        from ranges: FerroniFFIRanges,
        offset: Int,
        count: Int,
        in text: String,
        names: [String?],
        isUTF16: Bool = false,
        baseOffset: Int = 0,
    ) -> [AnyRegexOutput.Element] {
        var result: [AnyRegexOutput.Element] = []
        result.reserveCapacity(count)
        let data = ranges.data
        let length = ranges.length
        let nameCount = names.count
        for index in 0..<count {
            let name = index < nameCount ? names[index] : nil
            var rawRange: Range<Int>?
            let position = offset + index
            if let data, position < length {
                let entry = data[position]
                if entry.matched {
                    rawRange = (Int(entry.start) + baseOffset)..<(Int(entry.end) + baseOffset)
                }
            }
            result.append(
                AnyRegexOutput.Element(
                    input: text,
                    rawRange: rawRange,
                    isUTF16: isUTF16,
                    name: name,
                )
            )
        }
        return result
    }
}

extension CompileOptions {
    var cOptions: FerroniFFICompileOptions {
        FerroniFFICompileOptions(
            case_insensitive: caseInsensitive,
            dot_matches_newline: dotMatchesNewline,
            multi_line_anchors: multiLineAnchors.map { $0 ? 1 : 0 } ?? -1,
            extended: extended,
            capture_group: capturesUnnamedGroups,
            optimize_backtracking: optimizeBacktracking,
            reject_backtracking_risks: rejectBacktrackingRisks,
            syntax: syntax.rawValue,
        )
    }
}

extension Regex.Options {
    var cOptions: FerroniFFISearchOptions {
        FerroniFFISearchOptions(
            start: start,
            timeout_millis: timeout?.wholeMillisecondsRoundedUp ?? 0,
            has_timeout: timeout != nil,
            retry_limit_in_match: retryLimitInMatch ?? 0,
            has_retry_limit_in_match: retryLimitInMatch != nil,
            retry_limit_in_search: retryLimitInSearch ?? 0,
            has_retry_limit_in_search: retryLimitInSearch != nil,
            match_stack_limit: matchStackLimit ?? 0,
            has_match_stack_limit: matchStackLimit != nil,
        )
    }
}

extension Duration {
    /// The duration in whole milliseconds, rounded up, as ferroni expects it.
    var wholeMillisecondsRoundedUp: UInt64 {
        guard self > .zero else { return 0 }
        let (seconds, attoseconds) = components
        var milliseconds = UInt64(max(seconds, 0)) * 1000
        if attoseconds > 0 {
            let attosecondsPerMillisecond: Int64 = 1_000_000_000_000_000
            milliseconds += UInt64((attoseconds + attosecondsPerMillisecond - 1) / attosecondsPerMillisecond)
        }
        return milliseconds
    }
}

/// A text to search, together with the string its match offsets are relative
/// to.
///
/// A `Substring` is searched as its own text, but its matches are reported as
/// offsets into the string it was sliced from, so the `String.Index` values
/// stay usable with the original string as well.
@usableFromInline
struct SearchText {
    /// The text the search runs over.
    let text: Substring
    /// The string match offsets are relative to.
    let base: String

    @usableFromInline
    init(_ string: String) {
        self.base = string
        self.text = string[...]
    }

    @usableFromInline
    init(_ substring: Substring) {
        self.base = substring.base
        self.text = substring
    }

    /// The offset of ``text`` in ``base``, in UTF-8 bytes or UTF-16 code units.
    func offset(isUTF16: Bool = false) -> Int {
        if isUTF16 {
            return base.utf16.distance(from: base.utf16.startIndex, to: text.startIndex)
        }
        return base.utf8.distance(from: base.utf8.startIndex, to: text.startIndex)
    }
}

/// Owns the compiled pattern. `ferroni::Regex` is immutable and safe to share
/// across threads, so the handle is `Sendable` despite being a raw pointer.
///
/// `@usableFromInline` keeps the metadata of this noncopyable type available
/// to cross-module-optimized clients (such as the benchmark package).
@usableFromInline
struct RegexStorage: ~Copyable, @unchecked Sendable {
    let handle: OpaquePointer
    let pattern: String
    let captureNames: [String?]

    init(pattern: String, options: CompileOptions) throws {
        var cOptions = options.cOptions
        var error = Ferroni.emptyError()
        let handle = Ferroni.withUTF8(pattern) { pointer, length in
            ferroni_ffi_regex_new(pointer, length, &cOptions, &error)
        }
        guard let handle else {
            throw Ferroni.takeError(&error)
                ?? RegexError(
                    kind: .internalError,
                    code: 0,
                    message: "ferroni returned no compiled pattern",
                )
        }
        self.handle = handle
        self.pattern = pattern

        let count = ferroni_ffi_regex_capture_count(handle)
        var names: [String?] = []
        names.reserveCapacity(count)
        for index in 0..<count {
            // The bytes are borrowed from the handle; copy them into a Swift
            // string while the handle is alive.
            var namePointer: UnsafePointer<UInt8>?
            var nameLength = 0
            let named = ferroni_ffi_regex_capture_name(handle, index, &namePointer, &nameLength)
            if named, let namePointer {
                names.append(
                    String(
                        decoding: UnsafeBufferPointer(start: namePointer, count: nameLength),
                        as: UTF8.self,
                    )
                )
            } else {
                names.append(nil)
            }
        }
        self.captureNames = names
    }

    deinit {
        ferroni_ffi_regex_free(handle)
    }
}
