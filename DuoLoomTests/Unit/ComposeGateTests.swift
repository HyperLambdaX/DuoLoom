import Foundation
import Testing
@testable import DuoLoom

@Suite("Compose gate (SPEC §3.1)")
struct ComposeGateTests {
    @Test("fixtures.json composeGate", arguments: Fixtures.shared.composeGate)
    func matchesFixture(_ fixture: Fixtures.ComposeGateCase) {
        let verdict = ComposeGate.evaluate(fixture.source)
        #expect((verdict == .translatable) == fixture.trigger)
    }

    @Test("Examples from the SPEC §3.1 table", arguments: [
        ("Can we 顺便修一下 memory leak？", true),
        ("Can we fix it？ ／ ＡＢＣ１２３", false),
        ("々、〇、⼀", false),
        ("𠀀", true),
        ("`print(\"中文\")`", false),
        ("请执行 `swift test`", true),
    ])
    func specTable(source: String, expected: Bool) {
        #expect((ComposeGate.evaluate(source) == .translatable) == expected)
    }

    @Test("Blank drafts are distinguished from drafts without Han characters")
    func blankVersusNoChinese() {
        #expect(ComposeGate.evaluate("") == .blank)
        #expect(ComposeGate.evaluate(" \n\t") == .blank)
        #expect(ComposeGate.evaluate("hello") == .noChinese)
    }

    @Test("Only closed code and recognisable URLs are excluded")
    func exclusions() {
        #expect(ComposeGate.evaluate("~~~\n中文\n~~~") == .noChinese)
        #expect(ComposeGate.evaluate("```\n中文") == .translatable)
        #expect(ComposeGate.evaluate("``中文`` code") == .noChinese)
        #expect(ComposeGate.evaluate("`a` 说明 `b`") == .translatable)
        #expect(ComposeGate.evaluate("[文档](https://example.org/a)") == .translatable)
        #expect(ComposeGate.evaluate("(https://example.org/路径)") == .noChinese)
        #expect(ComposeGate.evaluate("https://example.org/a，这个链接") == .translatable)
        #expect(ComposeGate.evaluate("HTTP://example.org/中文") == .noChinese)
    }

    @Test("Decomposed input is normalised before the check")
    func normalisation() {
        // U+FA0C is a compatibility ideograph whose canonical form U+5140 is unified.
        #expect(ComposeGate.evaluate("\u{FA0C}") == .translatable)
    }
}
