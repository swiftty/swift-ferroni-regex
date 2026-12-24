import Foundation
import Testing

@testable import FerroniRegex

/// Offsets of a range in UTF-8 bytes.
private func utf8Offsets(
    _ range: Range<String.Index>?,
    in text: String,
) -> Range<Int>? {
    guard let range else { return nil }
    let view = text.utf8
    let lower = view.distance(from: view.startIndex, to: range.lowerBound)
    let upper = view.distance(from: view.startIndex, to: range.upperBound)
    return lower..<upper
}

/// Offsets of a range in UTF-16 code units.
private func utf16Offsets(
    _ range: Range<String.Index>?,
    in text: String,
) -> Range<Int>? {
    guard let range else { return nil }
    let view = text.utf16
    let lower = view.distance(from: view.startIndex, to: range.lowerBound)
    let upper = view.distance(from: view.startIndex, to: range.upperBound)
    return lower..<upper
}

@Suite
struct ScannerTests {
    @Test func findsEarliestMatch() throws {
        let text = #"fn f() "x""#
        let scanner = try Scanner([#"\bfn\b"#, #""[^"]*""#, "//.*$"])
        let result = try #require(try scanner.findNextMatch(in: text))
        #expect(result.index == 0)
        #expect(utf8Offsets(result.match.output[0].range, in: text) == 0..<2)
    }

    @Test func patternOrderBreaksTies() throws {
        let text = "xab"
        let scanner = try Scanner(["ab", "a"])
        let result = try #require(try scanner.findNextMatch(in: text))
        #expect(result.index == 0)
        #expect(utf8Offsets(result.match.output[0].range, in: text) == 1..<3)
    }

    @Test func capturesGroups() throws {
        let text = "x42"
        let scanner = try Scanner([#"(\d)(\d)"#])
        let result = try #require(try scanner.findNextMatch(in: text))
        #expect(result.match.output.count == 3)
        #expect(utf8Offsets(result.match.output[0].range, in: text) == 1..<3)
        #expect(utf8Offsets(result.match.output[1].range, in: text) == 1..<2)
        #expect(utf8Offsets(result.match.output[2].range, in: text) == 2..<3)
    }

    @Test func reportsNoMatch() throws {
        let scanner = try Scanner([#"\d+"#])
        #expect(try scanner.findNextMatch(in: "no digits") == nil)
    }

    @Test func findOptions() throws {
        let scanner = try Scanner([#"\Aab\z"#])
        #expect(try scanner.findNextMatch(in: "ab") != nil)
        #expect(
            try scanner.findNextMatch(
                in: "ab",
                options: Scanner.Options(findOption: .notBeginString),
            ) == nil
        )
        #expect(
            try scanner.findNextMatch(
                in: "ab",
                options: Scanner.Options(findOption: [.notBeginString, .notEndString]),
            ) == nil
        )
    }

    @Test func startPosition() throws {
        let text = "one two"
        let scanner = try Scanner([#"\w+"#])
        let result = try #require(try scanner.findNextMatch(in: text, startingAt: 4))
        #expect(utf8Offsets(result.match.output[0].range, in: text) == 4..<7)
    }

    @Test func stringIDKeepsResults() throws {
        let scanner = try Scanner([#"\w+"#])
        let withoutID = try scanner.findNextMatch(in: "one two", startingAt: 4)
        let withID = try scanner.findNextMatch(in: "one two", id: 7, startingAt: 4)
        #expect(withID?.index == withoutID?.index)
        #expect(withID?.match == withoutID?.match)
    }

    @Test func utf16Matches() throws {
        let scanner = try Scanner(["Y", "X"])
        let text = "a💻bYX"
        let result = try #require(
            try scanner.findNextMatch(in: text, options: .init(usesUTF16: true))
        )
        #expect(result.index == 0)
        #expect(utf16Offsets(result.match.output[0].range, in: text) == 4..<5)

        let later = try #require(
            try scanner.findNextMatch(in: text, startingAt: 5, options: .init(usesUTF16: true))
        )
        #expect(later.index == 1)
        #expect(utf16Offsets(later.match.output[0].range, in: text) == 5..<6)
    }

    @Test func utf16CapturesNonBMP() throws {
        let text = "a💻b"
        let scanner = try Scanner(["(💻)(b)"])
        let result = try #require(
            try scanner.findNextMatch(in: text, options: .init(usesUTF16: true))
        )
        #expect(utf16Offsets(result.match.output[0].range, in: text) == 1..<4)
        #expect(utf16Offsets(result.match.output[1].range, in: text) == 1..<3)
        #expect(utf16Offsets(result.match.output[2].range, in: text) == 3..<4)
    }

    @Test func utf16StringIDKeepsResults() throws {
        let scanner = try Scanner([#"\w+"#])
        let withoutID = try scanner.findNextMatch(
            in: "one two",
            startingAt: 4,
            options: .init(usesUTF16: true),
        )
        let withID = try scanner.findNextMatch(
            in: "one two",
            id: 9,
            startingAt: 4,
            options: .init(usesUTF16: true),
        )
        #expect(withID?.index == withoutID?.index)
        #expect(withID?.match == withoutID?.match)
    }

    @Test func findsNextMatchInSubstring() throws {
        let text = "x42 y7"
        let substring = text[text.index(text.startIndex, offsetBy: 4)...]
        let scanner = try Scanner([#"\d+"#])
        let result = try #require(try scanner.findNextMatch(in: substring))
        #expect(result.index == 0)
        #expect(utf8Offsets(result.match.output[0].range, in: text) == 5..<6)
        #expect(text[result.match.range] == "7")
    }

    @Test func substringStringIDKeepsResults() throws {
        let text = "one two"
        let substring = text[text.index(text.startIndex, offsetBy: 4)...]
        let scanner = try Scanner([#"\w+"#])
        let withoutID = try scanner.findNextMatch(in: substring)
        let withID = try scanner.findNextMatch(in: substring, id: 11)
        #expect(withID?.index == withoutID?.index)
        #expect(withID?.match == withoutID?.match)
    }

    @Test func utf16MatchesInSubstring() throws {
        let text = "a💻bYX"
        let substring = text[text.index(text.startIndex, offsetBy: 3)...]
        let scanner = try Scanner(["Y", "X"])
        let result = try #require(
            try scanner.findNextMatch(in: substring, options: .init(usesUTF16: true))
        )
        #expect(result.index == 0)
        #expect(utf16Offsets(result.match.output[0].range, in: text) == 4..<5)

        let later = try #require(
            try scanner.findNextMatch(
                in: substring,
                startingAt: 1,
                options: .init(usesUTF16: true),
            )
        )
        #expect(later.index == 1)
        #expect(utf16Offsets(later.match.output[0].range, in: text) == 5..<6)
    }

    @Test func patternCacheSharesPatterns() throws {
        let cache = Scanner.PatternCache()
        #expect(cache.count == 0)

        let top = try Scanner([#"\d+"#, #"\w+"#], cache: cache)
        #expect(cache.count == 2)
        let call = try Scanner([#"\w+"#, #"\s+"#], cache: cache)
        #expect(cache.count == 3)

        // At position 0, \w+ (index 1) matches before \d+ can.
        #expect(try top.findNextMatch(in: "a1")?.index == 1)
        #expect(try call.findNextMatch(in: "a1")?.index == 0)

        cache.clear()
        #expect(cache.count == 0)
        // Scanners keep their compiled patterns after the cache is cleared.
        #expect(try top.findNextMatch(in: "a1") != nil)
    }

    @Test func patternCacheIsEmptyInitially() {
        let cache = Scanner.PatternCache()
        #expect(cache.count == 0)
        #expect(cache.isEmpty)
    }

    @Test func patternCacheReusesPatterns() throws {
        let cache = Scanner.PatternCache()
        let first = try Scanner([#"\d+"#, #"\w+"#], cache: cache)
        #expect(cache.count == 2)

        // The same patterns under the same options are reused, not recompiled.
        let second = try Scanner([#"\d+"#, #"\w+"#], cache: cache)
        #expect(cache.count == 2)
        #expect(try first.findNextMatch(in: "a1")?.index == 1)
        #expect(try second.findNextMatch(in: "a1")?.index == 1)
    }

    @Test func patternCacheSeparatesCompileOptions() throws {
        let cache = Scanner.PatternCache()
        let defaultOptions = CompileOptions(capturesUnnamedGroups: true)
        let caseInsensitive = CompileOptions(
            caseInsensitive: true,
            capturesUnnamedGroups: true,
        )

        _ = try Scanner(["abc"], options: defaultOptions, cache: cache)
        #expect(cache.count == 1)
        // The same text under other options is a separate compiled pattern.
        _ = try Scanner(["abc"], options: caseInsensitive, cache: cache)
        #expect(cache.count == 2)
        // Back to the first options: reused again.
        _ = try Scanner(["abc"], options: defaultOptions, cache: cache)
        #expect(cache.count == 2)
    }

    @Test func patternCacheUnchangedWhenBuildFails() throws {
        let cache = Scanner.PatternCache()
        _ = try Scanner([#"\d+"#], cache: cache)
        #expect(cache.count == 1)

        // \w+ would be added before "(" fails to compile; the failed build
        // leaves the cache as it was.
        do {
            _ = try Scanner([#"\w+"#, "("], cache: cache)
            Issue.record("expected an invalid pattern to throw")
        } catch {
            #expect(error is RegexError)
        }
        #expect(cache.count == 1)
    }

    @Test func patternCacheClear() throws {
        let cache = Scanner.PatternCache()
        cache.clear()
        #expect(cache.isEmpty)

        let scanner = try Scanner([#"\w+"#], cache: cache)
        #expect(!cache.isEmpty)
        cache.clear()
        #expect(cache.isEmpty)
        #expect(cache.count == 0)

        // Clearing an empty cache is harmless.
        cache.clear()
        #expect(cache.isEmpty)

        // The scanner keeps its compiled pattern after the cache is cleared.
        #expect(try scanner.findNextMatch(in: "word")?.index == 0)
    }

    @Test func precompiledArchiveRoundTrips() throws {
        let patterns = [#"\d+"#, #"\w+"#]
        let options = CompileOptions(capturesUnnamedGroups: true)
        let producer = Scanner.PatternCache()
        _ = try Scanner(patterns, options: options, cache: producer)
        let data = try producer.exportPrecompiled()
        #expect(!data.isEmpty)

        let archive = try PrecompiledPatterns(data: data)
        #expect(archive.count == 2)
        #expect(!archive.isEmpty)

        let consumer = Scanner.PatternCache()
        consumer.addPrecompiled(archive)
        let scanner = try Scanner(patterns, options: options, cache: consumer)
        #expect(consumer.count == 2)
        #expect(try scanner.findNextMatch(in: "a1")?.index == 1)
    }

    @Test func precompiledArchiveLoadsOnlyRequestedPatterns() throws {
        let producer = Scanner.PatternCache()
        _ = try Scanner([#"\d+"#, #"\w+"#], cache: producer)
        let archive = try PrecompiledPatterns(data: try producer.exportPrecompiled())

        let consumer = Scanner.PatternCache()
        consumer.addPrecompiled(archive)
        // Attaching an archive decodes nothing.
        #expect(consumer.isEmpty)

        _ = try Scanner([#"\d+"#], cache: consumer)
        #expect(consumer.count == 1)
    }

    @Test func precompiledArchiveOfEmptyCache() throws {
        let cache = Scanner.PatternCache()
        let archive = try PrecompiledPatterns(data: try cache.exportPrecompiled())
        #expect(archive.isEmpty)
        #expect(archive.count == 0)
    }

    @Test func precompiledArchiveClearKeepsDecodedPatterns() throws {
        let producer = Scanner.PatternCache()
        _ = try Scanner([#"\d+"#], cache: producer)
        let archive = try PrecompiledPatterns(data: try producer.exportPrecompiled())

        let consumer = Scanner.PatternCache()
        consumer.addPrecompiled(archive)
        _ = try Scanner([#"\d+"#], cache: consumer)
        #expect(consumer.count == 1)

        consumer.clearPrecompiled()
        // The decoded pattern stays in the cache.
        #expect(consumer.count == 1)
    }

    @Test func invalidPrecompiledArchiveThrows() {
        do {
            _ = try PrecompiledPatterns(data: Data([0, 1, 2, 3]))
            Issue.record("expected invalid archive bytes to throw")
        } catch let error as RegexError {
            #expect(error.kind == .precompiled)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func capturesUnnamedGroups() throws {
        let pattern = #"(?<word>\w+) (\d+)"#
        let capturing = try Scanner([pattern])
        let namedOnly = try Scanner(
            [pattern],
            options: CompileOptions(capturesUnnamedGroups: false),
        )
        #expect(try capturing.findNextMatch(in: "a 1")?.match.output.count == 3)
        #expect(try namedOnly.findNextMatch(in: "a 1")?.match.output.count == 2)
    }

    @Test func invalidPatternThrows() {
        #expect(throws: RegexError.self) {
            _ = try Scanner(["("])
        }
    }
}
