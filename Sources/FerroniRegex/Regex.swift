import CFerroni

/// A compiled regular expression.
///
/// Every match exposes its capture groups as ``AnyRegexOutput``: index 0 is
/// the whole match, and named groups are available by name.
///
/// The engine keeps ferroni's Oniguruma semantics: look-behind,
/// backreferences, recursive subexpressions and named groups all work.
/// It is a backtracking engine, so bound searches over untrusted input
/// with ``Regex/Options``.
///
/// `Regex` is immutable after compilation and safe to share across
/// threads.
public final class Regex: Sendable {
    let pattern: String
    let storage: RegexStorage

    /// Compiles `pattern`.
    ///
    /// - Throws: ``RegexError`` when the pattern is invalid or rejected by
    ///   ``CompileOptions/rejectBacktrackingRisks``.
    public init(_ pattern: String, options: CompileOptions = CompileOptions()) throws {
        self.pattern = pattern
        self.storage = try RegexStorage(pattern: pattern, options: options)
    }

    /// Compiles `string` as a literal pattern, escaping metacharacters.
    ///
    /// Escape-free compilation cannot fail, so this initializer, like the
    /// standard library's, does not throw.
    public convenience init(verbatim string: String) {
        // Every metacharacter is escaped, so the pattern always compiles.
        try! self.init(Self.escaped(string))
    }

    private static func escaped(_ string: String) -> String {
        var result = ""
        result.reserveCapacity(string.utf8.count)
        for character in string {
            if "\\^$.|?*+()[]{}".contains(character) {
                result.append("\\")
            }
            result.append(character)
        }
        return result
    }

    /// The first match in `text`, if any.
    public func firstMatch(
        in text: String,
        options: Options = Options(),
    ) throws -> Match? {
        var cOptions = options.cOptions
        var error = Ferroni.emptyError()
        var groups = Ferroni.emptyRanges()
        defer { ferroni_ffi_ranges_free(&groups) }
        let result = Ferroni.withUTF8(text) { pointer, length in
            ferroni_ffi_regex_captures(
                storage.handle,
                pointer,
                length,
                &cOptions,
                &groups,
                &error,
            )
        }
        try check(result, &error)
        guard result == 1 else { return nil }
        let output = AnyRegexOutput(
            input: text,
            elements: Ferroni.elements(
                from: groups,
                offset: 0,
                count: storage.captureNames.count,
                in: text,
                names: storage.captureNames,
            ),
        )
        guard let whole = output.first, let rawRange = whole.rawRange else {
            return nil
        }
        return Match(output: output, rawRange: rawRange)
    }

    /// Every non-overlapping match in `text`, in order.
    public func matches(
        in text: String,
        options: Options = Options(),
    ) throws -> [Match] {
        var cOptions = options.cOptions
        var error = Ferroni.emptyError()
        var groups = Ferroni.emptyRanges()
        var matchCount = 0
        defer { ferroni_ffi_ranges_free(&groups) }
        let result = Ferroni.withUTF8(text) { pointer, length in
            ferroni_ffi_regex_captures_all(
                storage.handle,
                pointer,
                length,
                &cOptions,
                &groups,
                &matchCount,
                &error,
            )
        }
        try check(result, &error)

        let count = storage.captureNames.count
        var matches: [Match] = []
        matches.reserveCapacity(matchCount)
        guard count > 0, groups.data != nil else { return matches }
        for matchIndex in 0..<matchCount {
            let output = AnyRegexOutput(
                input: text,
                elements: Ferroni.elements(
                    from: groups,
                    offset: matchIndex * count,
                    count: count,
                    in: text,
                    names: storage.captureNames,
                ),
            )
            guard let whole = output.first, let rawRange = whole.rawRange else {
                continue
            }
            matches.append(Match(output: output, rawRange: rawRange))
        }
        return matches
    }

    private func check(_ result: Int32, _ error: inout FerroniFFIError) throws {
        guard result >= 0 else {
            throw Ferroni.takeError(&error)
                ?? RegexError(
                    kind: .internalError,
                    code: 0,
                    message: "ferroni search failed",
                )
        }
    }
}

extension Regex: CustomStringConvertible {
    public var description: String { "/\(pattern)/" }
}
