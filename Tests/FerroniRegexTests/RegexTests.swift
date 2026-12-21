import Testing

@testable import FerroniRegex

/// The UTF-8 offsets of a match, for ASCII-only text where character and
/// byte offsets agree.
private func offsets(
    _ match: Regex.Match,
    in text: String,
) -> Range<Int> {
    let lower = text.distance(from: text.startIndex, to: match.range.lowerBound)
    let upper = text.distance(from: text.startIndex, to: match.range.upperBound)
    return lower..<upper
}

@Suite
struct RegexTests {
    @Test func findsFirstMatch() throws {
        let text = "Date: 2026-02-12"
        let regex = try Regex(#"\d{4}-\d{2}-\d{2}"#)
        let match = try #require(try regex.firstMatch(in: text))
        #expect(offsets(match, in: text) == 6..<16)
        #expect(match.output[0].substring == "2026-02-12")
        #expect(String(text[match.range]) == "2026-02-12")
    }

    @Test func reportsNoMatch() throws {
        let regex = try Regex(#"\d+"#)
        #expect(try regex.firstMatch(in: "no digits") == nil)
        #expect(try regex.matches(in: "no digits").isEmpty)
    }

    @Test func captureOutput() throws {
        let regex = try Regex(#"(?<first>a)(?<second>b)?(?<third>c*)"#)
        let match = try #require(try regex.firstMatch(in: "a"))
        let output = match.output
        #expect(output.count == 4)
        #expect(output[0].substring == "a")
        #expect(output[1].name == "first")
        // The optional group did not participate.
        #expect(output[2].substring == nil)
        #expect(output[2].range == nil)
        // c* matched the empty string.
        #expect(output[3].substring == "")
        #expect(output[3].range != nil)
        #expect(output["first"]?.substring == "a")
        #expect(output["missing"] == nil)
    }

    @Test func matchOffsetsCanBeUTF16() throws {
        let text = "a💻b"
        let element = AnyRegexOutput.Element(
            input: text,
            rawRange: 1..<3,
            isUTF16: true,
            name: nil,
        )
        let output = AnyRegexOutput(input: text, elements: [element])
        let match = Regex.Match(output: output, rawRange: 1..<3, isUTF16: true)
        let start = text.index(text.startIndex, offsetBy: 1)
        let expected = start..<text.index(start, offsetBy: 1)
        #expect(match.range == expected)
        #expect(match.output[0].substring == "💻")
    }

    @Test func anyRegexOutputIsACollection() throws {
        let regex = try Regex(#"(?<key>\w+)=(?<value>\d+)"#)
        let output = try #require(try regex.firstMatch(in: "a=1")).output
        #expect(output.count == 3)
        #expect(output.map(\.name) == [nil, "key", "value"])
        #expect(output.first?.substring == "a=1")
        #expect(Array(output).last?.substring == "1")
    }

    @Test func dynamicMemberLookup() throws {
        let regex = try Regex(#"(?<word>a+)"#)
        let match = try #require(try regex.firstMatch(in: "aaa"))
        // Members of the output are reachable directly.
        #expect(match.count == 2)
        #expect(match["word"]?.substring == "aaa")
        // `.0` is the whole output, which for AnyRegexOutput holds the match.
        #expect(match.0[0].substring == "aaa")
    }

    @Test func allMatches() throws {
        let text = "one two three"
        let regex = try Regex(#"\w+"#)
        let matches = try regex.matches(in: text)
        #expect(matches.count == 3)
        #expect(matches.map { $0.output[0].substring } == ["one", "two", "three"])
        #expect(matches.map { offsets($0, in: text) } == [0..<3, 4..<7, 8..<13])
    }

    @Test func substringInputKeepsRangesInTheOriginalString() throws {
        let text = "Date: 2026-02-12"
        let start = text.index(text.startIndex, offsetBy: 6)
        let substring = text[start...]
        let regex = try Regex(#"\d{4}-\d{2}-\d{2}"#)
        let match = try #require(try regex.firstMatch(in: substring))
        #expect(match.range == start..<text.index(start, offsetBy: 10))
        #expect(match.output[0].substring == "2026-02-12")
        #expect(text[match.range] == "2026-02-12")
    }

    @Test func matchesInSubstring() throws {
        let text = "one two three"
        let substring = text[text.index(text.startIndex, offsetBy: 4)...]
        let regex = try Regex(#"\w+"#)
        let matches = try regex.matches(in: substring)
        #expect(matches.map { $0.output[0].substring } == ["two", "three"])
        #expect(matches.map { offsets($0, in: text) } == [4..<7, 8..<13])
    }

    @Test func substringCapturesAreShifted() throws {
        let text = "xx a=1"
        let substring = text[text.index(text.startIndex, offsetBy: 3)...]
        let regex = try Regex(#"(\w+)=(\d)"#)
        let match = try #require(try regex.firstMatch(in: substring))
        #expect(match.output[1].substring == "a")
        #expect(match.output[2].substring == "1")
    }

    @Test func substringIsTheWholeSearchText() throws {
        let text = "ab"
        let tail = text[text.index(after: text.startIndex)...]
        let regex = try Regex(#"\Ab"#)
        #expect(try regex.firstMatch(in: text) == nil)
        #expect(try regex.firstMatch(in: tail) != nil)
    }

    @Test func nestedSubstringInput() throws {
        let text = "0123456789"
        let slice = text[text.index(text.startIndex, offsetBy: 2)...]
        let nested = slice[slice.index(slice.startIndex, offsetBy: 3)...]
        let match = try #require(try Regex("5").firstMatch(in: nested))
        #expect(text[match.range] == "5")
    }

    @Test func emptySubstringInput() throws {
        let text = "abc"
        let empty = text[text.endIndex...]
        let match = try #require(try Regex("").firstMatch(in: empty))
        #expect(match.range == text.endIndex..<text.endIndex)
        #expect(match.output[0].substring == "")
    }

    @Test func matchesKeepCaptureGroups() throws {
        let regex = try Regex(#"(\w+)=(\d+)"#)
        let matches = try regex.matches(in: "a=1, b=22")
        #expect(matches.count == 2)
        #expect(matches[1].output[2].substring == "22")
    }

    @Test func emptyMatchesAdvance() throws {
        let text = "ab"
        let regex = try Regex("a*")
        #expect(try regex.matches(in: text).map { offsets($0, in: text) } == [0..<1, 1..<1, 2..<2])
    }

    @Test func startOffsetKeepsContext() throws {
        let text = "ab"
        let regex = try Regex("(?<=a)b")
        let match = try #require(try regex.firstMatch(in: text, options: .starting(at: 1)))
        #expect(offsets(match, in: text) == 1..<2)
        #expect(try regex.matches(in: text, options: .starting(at: 1)).count == 1)
    }

    @Test func matchRangeUsesUTF8Offsets() throws {
        let text = "日本語abc"
        let regex = try Regex("abc")
        let match = try #require(try regex.firstMatch(in: text))
        // Each Japanese character is three UTF-8 bytes, one character.
        let start = text.index(text.startIndex, offsetBy: 3)
        #expect(match.range == start..<text.index(start, offsetBy: 3))
        #expect(match.output[0].substring == "abc")
    }

    @Test func verbatimPattern() throws {
        let regex = Regex(verbatim: "(a.b)+")
        #expect(try regex.firstMatch(in: "(a.b)+")?.output[0].substring == "(a.b)+")
        #expect(try regex.firstMatch(in: "axb") == nil)
    }

    @Test func compileOptions() throws {
        let insensitive = try Regex("hello", options: .init(caseInsensitive: true))
        #expect(try insensitive.firstMatch(in: "Hello World") != nil)

        let asis = try Regex("a.b", options: .init(syntax: .asis))
        #expect(try asis.firstMatch(in: "a.b") != nil)
        #expect(try asis.firstMatch(in: "axb") == nil)
    }

    @Test func multiLineAnchors() throws {
        let text = "a\nb"
        let defaultRegex = try Regex("^b")
        #expect(try defaultRegex.firstMatch(in: text) != nil)

        let multiline = try Regex("^b", options: .init(multiLineAnchors: true))
        #expect(try multiline.firstMatch(in: text) != nil)

        let singleLine = try Regex("^b", options: .init(multiLineAnchors: false))
        #expect(try singleLine.firstMatch(in: text) == nil)
    }

    @Test func invalidPatternThrows() {
        #expect(throws: RegexError.self) {
            _ = try Regex("(")
        }
    }

    @Test func rejectedBacktrackingRisksThrow() {
        #expect(throws: RegexError.self) {
            _ = try Regex(
                #"(a+)+$"#,
                options: .init(rejectBacktrackingRisks: true),
            )
        }
    }

    @Test func invalidStartOffsetThrows() throws {
        let regex = try Regex("a")
        #expect(throws: RegexError.self) {
            // "あ" is three bytes: offset 1 is inside a character.
            _ = try regex.firstMatch(in: "あ", options: .starting(at: 1))
        }
        #expect(throws: RegexError.self) {
            _ = try regex.firstMatch(in: "a", options: .starting(at: 5))
        }
    }

    @Test func retryLimitSurfacesAsError() throws {
        let regex = try Regex("(a+)+b")
        let hostile = String(repeating: "a", count: 40)
        do {
            _ = try regex.firstMatch(in: hostile, options: .init(retryLimitInSearch: 10_000))
            Issue.record("expected the retry limit to stop the search")
        } catch let error as RegexError {
            #expect(error.kind == .retryLimit)
        }
    }
}
