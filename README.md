# swift-ferroni-regex

Swift bindings for [ferroni](https://github.com/sebastian-software/ferroni), an
Oniguruma-compatible regular expression engine written in Rust. Look-behind,
backreferences, recursive subexpressions, named captures and a multi-pattern
`Scanner` for TextMate-style tokenizers are supported.

## Installation

Add the package to `Package.swift`:

```swift
dependencies: [
    .package(
        url: "https://github.com/swiftty/swift-ferroni-regex.git",
        from: "0.0.1"
    ),
],
targets: [
    .target(
        name: "MyApp",
        dependencies: [
            .product(name: "FerroniRegex", package: "swift-ferroni-regex"),
        ]
    ),
]
```

Then import it:

```swift
import FerroniRegex
```

The package links a prebuilt `CFerroni` artifact bundle, so consumers do not
need a Rust toolchain.

## Regular expressions

```swift
let regex = try Regex(#"(?<year>\d{4})-(?<month>\d{2})-(?<day>\d{2})"#)
let text = "Released 2026-12-20."

if let match = try regex.firstMatch(in: text) {
    print(match.range)                      // Range<String.Index>
    print(match.output[0].substring ?? "")  // 2026-12-20
    print(match["year"]?.substring ?? "")   // 2026
}

for match in try regex.matches(in: text) {
    print(match.output[0].substring ?? "")
}
```

`Regex.Match.output` is an `AnyRegexOutput`, a collection with one element per
capture group. Index 0 is the whole match; named groups are also reachable by
name:

```swift
if let match = try regex.firstMatch(in: text) {
    let output = match.output
    print(output[0].substring ?? "")         // whole match
    print(output["month"]?.substring ?? "")  // named group
    print(output[2].name ?? "")              // "month"
}
```

`firstMatch` and `matches` also take a `Substring`. The slice is searched as
its own string, but match ranges are offsets into the string it was sliced
from, so they work with the original string too:

```swift
let line = "let value = 42"
let rest = line[line.index(line.startIndex, offsetBy: 12)...]
if let match = try Regex(#"\d+"#).firstMatch(in: rest) {
    print(line[match.range])  // 42
}
```

### Compile options

```swift
let caseInsensitive = try Regex(
    "hello",
    options: CompileOptions(caseInsensitive: true)
)

let multiline = try Regex(
    "^let ",
    options: CompileOptions(multiLineAnchors: true)
)
```

Supported options include case-insensitive matching, dot-matches-newline,
multi-line anchors, extended mode, unnamed-group capture and the pattern
syntax.

### Search limits

```swift
let bounded = try Regex(#"(a+)+b"#)
_ = try bounded.firstMatch(
    in: untrustedInput,
    options: Regex.Options(
        timeout: .milliseconds(50),
        retryLimitInSearch: 1_000_000
    )
)
```

ferroni is a backtracking engine. Bound searches over untrusted input with
`Regex.Options`; a search stopped by a limit throws `RegexError` instead of
reporting "no match". `Regex.Options.starting(at:)` sets the UTF-8 byte offset
where the search begins while keeping the preceding text visible to
look-behind.

## Scanner

A `Scanner` compiles several patterns once and returns the earliest match,
breaking ties by pattern order:

```swift
let scanner = try Scanner([
    #"//.*$"#,     // line comment
    #""[^"]*""#,   // string
    #"\w+"#,       // word
])

let line = #"let value = "x" // comment"#
if let result = try scanner.findNextMatch(in: line) {
    print(result.index)                            // 1
    print(result.match.output[0].substring ?? "")  // "x"
}
```

`findNextMatch` returns `(index: Int, match: Regex.Match)?`, where `index` is
the winning pattern. It also takes a `Substring`: `startingAt` is relative to
the slice, and the returned offsets are relative to the original string.

Options combine find flags with the offset unit:

```swift
let result = try scanner.findNextMatch(
    in: line,
    startingAt: 0,
    options: Scanner.Options(
        findOptions: .notBeginString,
        usesUTF16: false
    )
)
```

`Scanner.Options.FindOptions` supports `.notBeginString`, `.notEndString` and
`.notBeginPosition`, matching vscode-oniguruma's `FindOption`. With
`usesUTF16: true`, `startingAt` and the match offsets are UTF-16 code units,
as editors and Shiki expect.

Share compiled patterns between scanners with `Scanner.PatternCache`:

```swift
let cache = Scanner.PatternCache()
let topLevel = try Scanner([#"//.*$"#, #""[^"]*""#], cache: cache)
let nested = try Scanner([#"\w+"#, #""[^"]*""#], cache: cache)

print(cache.count)  // 3 distinct patterns
```

### Precompiled patterns

A pattern cache can export its compiled programs so another process skips
compilation. Export the archive where the patterns are first compiled, ship the
bytes with the app, and attach them to a fresh cache at runtime:

```swift
// Build step: compile once and write the archive.
let buildCache = Scanner.PatternCache()
_ = try Scanner([#"//.*$"#, #""[^"]*""#, #"\w+"#], cache: buildCache)
let archive = try buildCache.exportPrecompiled()
try archive.write(to: archiveURL)

// Runtime: decode programs lazily instead of compiling them.
let runtimeCache = Scanner.PatternCache()
runtimeCache.addPrecompiled(try PrecompiledPatterns(data: Data(contentsOf: archiveURL)))
let scanner = try Scanner([#"//.*$"#, #""[^"]*""#, #"\w+"#], cache: runtimeCache)

// Drop the archive again; decoded patterns stay in the cache.
runtimeCache.clearPrecompiled()
```

Keep the original patterns and compatible compile settings: the archive is
indexed by pattern text and settings. Attaching an archive decodes nothing;
programs load on demand, and absent, incompatible or corrupt entries fall back
to the compiler. Use archives from a trusted producer, because validation checks
structure and corruption, not whether a program implements the pattern it
claims to.

## License

- This repository (the Swift wrapper and the Rust FFI bridge): MIT
- ferroni itself: BSD-2-Clause

The artifact bundle statically links ferroni. When distributing binaries that
embed it, include the BSD-2-Clause copyright notice, conditions and disclaimer;
they are collected in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and
copied into `Artifacts/Licenses/`. Keep `Artifacts/Licenses/` with any
distributed XCFramework, artifact bundle or application, and do not remove
`THIRD_PARTY_NOTICES.md` when distributing source.
