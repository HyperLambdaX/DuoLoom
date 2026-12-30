import Testing
@testable import DuoLoom

@Suite("Closed code (SPEC §3.1, §5.1)")
struct CodeScannerTests {
    private func code(_ text: String) -> [String] {
        CodeScanner.spans(in: text.units).map { text.text(at: $0.content) }
    }

    @Test("Only code with both delimiters counts")
    func closedCode() {
        #expect(code("run `swift test` and ``a`b``") == ["swift test", "a`b"])
        #expect(code("```sh\nswift test\n```") == ["swift test"])
        #expect(code("~~~~\na\n~~~\nb\n~~~~~") == ["a\n~~~\nb"])
        #expect(code("```swift test```") == ["swift test"])
        #expect(code("an `open one") == [])
        #expect(code("```sh\nswift test") == [])
        #expect(code("```sh\nrun `swift test`") == ["swift test"])
        #expect(code("```\n```") == [""])
    }

    @Test("Blocks in lists and with CRLF line breaks are found")
    func listsAndLineBreaks() {
        #expect(code("- item\n      ```sh\n      swift test\n      ```\n- next") == ["      swift test"])
        #expect(code("a\r\n```sh\r\nswift test\r\n```\r\nb") == ["swift test"])
        #expect(ComposeGate.evaluate("```\r\nprint(\"中文\")\r\n```") == .noChinese)
    }

    @Test("A stray backtick does not reach beyond its paragraph, list item, heading, quote or table row")
    func strayBackticks() {
        for (text, translatable) in [
            ("a ` b\n\n中文 ` c", true), ("- ` a\n- 中文 ` b", true), ("| ` |\n| 中文 ` |", true), ("a `b\n中文` c", false),
        ] {
            #expect((ComposeGate.evaluate(text) == .translatable) == translatable, "\(text.debugDescription)")
        }
    }

    @Test("Scanning a growing text piece by piece gives the same result as scanning it at once")
    func incrementalScan() {
        let pieces = ["a", "中", " ", "\n", "\n\n", "\r\n", "`", "``", "```", "```\n", "\n```", "~~~\n", "- ", "# ", "> ", "1. ", "x`y`", "𠀀", "\t"]
        var generator = SeededGenerator(state: 7)
        for _ in 0..<2000 {
            let units = (0..<Int.random(in: 1...16, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined().units
            var spans: [CodeSpan] = [], settled = 0, end = 0
            while end < units.count {
                end = min(end + Int.random(in: 1...5, using: &generator), units.count)
                let result = CodeScanner.scan(Array(units[..<end]), from: settled)
                spans = spans.filter { $0.range.upperBound <= settled } + result.spans
                settled = result.settledEnd
                #expect(spans == CodeScanner.spans(in: Array(units[..<end])))
            }
        }
    }
}
