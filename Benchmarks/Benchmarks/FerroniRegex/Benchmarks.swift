import Benchmark
import FerroniRegex

private let text = """
    // Ferroni benchmarks: a small Swift-like source file.
    import Foundation

    struct Greeting: Sendable {
        let name: String
        let count: Int

        func render() -> String {
            // A line comment with 42 numbers and "quotes".
            return "Hello, \\(name)! You have \\(count) new messages."
        }
    }

    func makeGreetings(_ names: [String]) -> [Greeting] {
        var result: [Greeting] = []
        for (index, name) in names.enumerated() {
            result.append(Greeting(name: name, count: index * 17))
        }
        return result
    }

    let greetings = makeGreetings(["Ada", "Grace", "Linus", "Margaret"])
    for greeting in greetings {
        print(greeting.render())
    }
    """

private let patterns = [
    #"\bfunc\b"#,
    #"struct\s+\w+"#,
    #""[^"]*""#,
    #"//.*$"#,
    #"\b[A-Za-z_]\w*\b"#,
    #"\d+"#,
]

private func measureRegexCompile(_ pattern: String, iterations: Int) throws {
    for _ in 0..<iterations {
        _ = try Regex(pattern)
    }
}

private func measureRegexFirstMatch(_ pattern: String, iterations: Int) throws {
    let regex = try Regex(pattern)
    for _ in 0..<iterations {
        blackHole(try regex.firstMatch(in: text))
    }
}

private func measureRegexMatches(_ pattern: String, iterations: Int) throws {
    let regex = try Regex(pattern)
    for _ in 0..<iterations {
        blackHole(try regex.matches(in: text))
    }
}

private func measureScannerCompile(iterations: Int) throws {
    for _ in 0..<iterations {
        _ = try Scanner(patterns)
    }
}

private func measureScannerSearch(utf16: Bool, iterations: Int) throws {
    let scanner = try Scanner(patterns)
    let options = Scanner.Options(usesUTF16: utf16)
    let end = utf16 ? text.utf16.count : text.utf8.count
    let step = max(1, end / iterations)
    for position in stride(from: 0, to: end, by: step) {
        blackHole(
            try scanner.findNextMatch(
                in: text,
                startingAt: position,
                options: options,
            )
        )
    }
}

let benchmarks: @Sendable () -> Void = {
    Benchmark("Regex compile") { _ in
        try! measureRegexCompile(#"(?<word>\w+)\s*=\s*(?<value>\d+)"#, iterations: 200)
    }

    Benchmark("Regex firstMatch") { _ in
        try! measureRegexFirstMatch(#"\b[A-Za-z_]\w*\b"#, iterations: 200)
    }

    Benchmark("Regex matches") { _ in
        try! measureRegexMatches(#"\b[A-Za-z_]\w*\b"#, iterations: 20)
    }

    Benchmark("Scanner compile") { _ in
        try! measureScannerCompile(iterations: 50)
    }

    Benchmark("Scanner findNextMatch UTF-8") { _ in
        try! measureScannerSearch(utf16: false, iterations: 100)
    }

    Benchmark("Scanner findNextMatch UTF-16") { _ in
        try! measureScannerSearch(utf16: true, iterations: 100)
    }
}
