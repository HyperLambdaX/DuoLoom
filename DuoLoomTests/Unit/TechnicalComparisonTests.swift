import Foundation
import Testing
@testable import DuoLoom

/// What a pair of texts leads to: nothing, a hint next to the status, or a translation that
/// waits for the user.
nonisolated enum Outcome: String, Sendable {
    case pass, hint, hold
}

@Suite("Technical comparison (SPEC §5.1, B06, B09, B11, R07)")
struct TechnicalComparisonTests {
    private func review(_ source: String, _ translation: String) -> TranslationReview? {
        TranslationReview(TechnicalComparison(source: source, translation: translation).differences)
    }

    private func outcome(_ source: String, _ translation: String) -> Outcome {
        review(source, translation).map { $0.pausesCopy ? .hold : .hint } ?? .pass
    }

    private func expect(_ cases: [(String, String, Outcome)], sourceLocation: SourceLocation = #_sourceLocation) {
        for (source, translation, expected) in cases {
            let details = review(source, translation)?.details ?? "nothing"
            #expect(outcome(source, translation) == expected, "\(source) → \(translation): \(details)", sourceLocation: sourceLocation)
        }
    }

    @Test("fixtures.json verification", arguments: Fixtures.shared.verification)
    func matchesFixture(_ fixture: Fixtures.VerificationCase) {
        let source = TechnicalContent(fixture.source), translation = TechnicalContent(fixture.translation)
        if let expected = fixture.expectedSource {
            expected.options.map { #expect(source.options.map(\.text) == $0) }
            expected.pairs.map { #expect(source.requiredRanges.map { $0.ends.map(\.normalized) } == $0) }
            expected.singles.map { #expect(source.requiredSingles.map(\.normalized) == $0) }
        }
        if let expected = fixture.expectedTranslation {
            expected.options.map { #expect(translation.options.map(\.text) == $0) }
            expected.pairs.map { #expect(translation.ranges.map { $0.ends.map(\.normalized) } == $0) }
            expected.singles.map { #expect(translation.singles.map(\.normalized) == $0) }
        }
        #expect((outcome(fixture.source, fixture.translation) == .hold) == fixture.hold)
    }

    @Test("B06 and B11: the examples that SPEC gives in words")
    func specNumbers() {
        expect([
            ("1000 ms", "1,000 ms", .pass), ("1,000 毫秒", "1000 ms", .pass), ("1000.5", "1,000.5", .pass),
            ("第 2 个", "second", .pass), ("0.023 米", "0.023 m", .pass), ("10 毫秒", "10 ms", .pass), ("2.0", "2", .pass),
            ("1000 ms", "1,001 ms", .hold), ("1000.5", "1,000.6", .hold), ("10ms", "10s", .hold), ("10 米", "10 km", .hold),
            ("5 MB", "5 GB", .hold), ("50 Hz", "50 kHz", .hold), ("1000 ms", "1 s", .hold), ("0.023", "0.23", .hold),
            ("-0.5", "0.5", .hold), ("10 ms 与 20 s", "10 s 与 20 ms", .hold), ("0.2 和 0.2", "0.2", .hold),

            ("1.5-2.0 m", "1.5 to 2 meters", .pass), ("1.5 - 2.0 米", "1.5–2 m", .pass),
            ("1.5-2.0 米", "between 1.5 and 2.0 meters", .pass), ("1.5-2.0 米", "1.5 and 2.0 meters", .hold),
            ("1.5-2.0 米", "2.0 to 1.5 m", .hold), ("1.5-2.0 米", "1.5 to 2.0 km", .hold),
            ("-2.0 - -1.5 m", "-2.0 to -1.5 m", .pass), ("-2.0--1.5 m", "2.0 to -1.5 m", .hold),
            ("下限 1.5 m，上限 2.0 m", "from 1.5 to 2 meters", .pass), ("区间 1.5–2.0 m，另有 2 m", "from 1.5 to 2 meters", .hold),
            ("2.0–3.0", "2 to 3", .pass), ("2–3.0", "2 to 3", .pass), ("2.0–3", "2 to 3", .pass), ("2.0–3.0", "2 to 4", .hold),
        ])
        for word in ["降至", "降到", "升至", "升到", "增至", "增到", "减至", "减到", "至", "到"] {
            expect([
                ("从 5 \(word) 10 ms", "from 5 to 10 ms", .pass), ("从 5\(word)10ms", "from 10 to 5 ms", .hold),
                ("从 5 ms \(word) 10 ms", "from 5 to 10 ms", .pass), ("从 5 \(word) 10", "from 6 to 11", .pass),
            ])
        }
        // A verb that is not listed joins nothing. Both numbers still have to be there.
        let adjusted = TechnicalContent("从 5 ms 调整到 10 ms")
        #expect(adjusted.ranges.isEmpty)
        #expect(adjusted.singles.map(\.normalized) == ["5 ms", "10 ms"])
    }

    @Test("Values with fewer certainties: rates, large numbers, other notations and unknown units are at most a hint")
    func uncertainNumbers() {
        expect([
            ("每秒处理 100 MB", "It processes 100 MB per second.", .pass), ("每秒处理 100 MB", "It handles 100 MB/s.", .pass),
            ("速度 36 km/h", "a speed of 10 m/s", .hint), ("10 米", "10 m/s", .hint), ("延迟 10 ms/帧", "10 s per frame", .hint),
            ("速度 2.5 m/s", "a speed of 2.6 m/s", .hold), ("10 m²", "10 m²", .pass),
            ("1.5 万行代码", "15,000 lines of code", .pass), ("1.5 万行代码", "1,500 lines of code", .hint),
            ("1.5-2 万用户", "15,000 to 20,000 users", .pass),
            ("1.5e-3", "0.0015", .pass), ("1.5e-3", "1.5e-4", .hint), ("1.5×10^-3", "1.5 × 10⁻³", .pass),
            ("1.234,56", "1,234.56", .hint), ("10 000 m", "10,000 m", .pass),
            ("10 毫秒", "10 msec", .hint), ("5 MB", "5 Mb", .hint), ("2.5 GHz", "2.5 MHz", .hint),
            ("5.0 - 3.0 = 2.0", "5.0 minus 3.0 equals 2.0", .hint), ("长、宽为 1.5 和 2.0 米", "1.5 m long and 2.0 m wide", .hint),
        ])
    }

    @Test("Ordinary wording of the same values passes")
    func naturalWording() {
        expect([
            ("超时设为 30 秒", "Set a 30-second timeout.", .pass), ("等 5 秒后重试", "Retry after five seconds.", .pass),
            ("Wait 5 seconds.", "等待五秒。", .pass), ("a 1.5-meter gap", "1.5 米的间隙", .pass),
            ("提升 2.5 倍", "2.5x faster", .pass), ("占 12.5%", "12.5 percent", .pass), ("提升 1.5 个百分点", "up 1.5 percentage points", .pass),
            ("从 85.5% 升到 92.1%", "from 85.5 percent to 92.1 percent", .pass), ("从 85.5% 升到 92.1%", "from 92.1% to 85.5%", .hold),
            ("从2.5GHz到3.0GHz", "from 2.5 GHz to 3.0 GHz", .pass), ("从 1.5 小时到 2.0 小时", "from 1.5 to 2.0 hours", .pass),
            ("从 0.023 米提高到 0.455 米", "increased from 0.023 m to 0.455 m", .pass),
            ("间隔１０ｍｓ", "an interval of 10 ms", .pass), ("坐标 (1.5,-2.0)", "at (1.5, -2.0)", .pass),
            ("1. 等 10 ms\n2. 等 20 ms", "1. Wait 10 ms.\n2. Wait 20 ms.", .pass), ("| 1.5 | -2.0 |", "| 1.5 | 2.0 |", .hold),
            ("样本表明误差可能降低 0.023 米，能复核吗？", "The samples suggest the error may drop by 0.023 meters. Could you verify this?", .pass),
        ])
    }

    @Test("A range may be joined in other words, as long as both ends, their units and their order are right")
    func rangesInOtherWords() {
        expect([
            // Both come from real translations.
            ("延迟应该从 30 ms 降到 10 ms 以内", "Latency should drop from 30 ms to under 10 ms.", .pass),
            ("Memory went up from 1.5 GB to 2.0 GB.", "内存用量从 1.5 GB 上升到了 2.0 GB。", .pass),
            ("从 30 降到 10 ms", "from 30 to about 10 ms", .pass), ("从 30 ms 降到 10 ms", "from 30 ms all the way down to 10 ms", .pass),
            ("from 1.5 GB to 2.0 GB", "由 1.5 GB 变为 2.0 GB", .pass), ("from 1.5 to 2.0 GB", "从 1.5 GB 提高至约 2.0 GB", .pass),
            ("between 1.5 GB and 2.0 GB", "介于 1.5 GB 与 2.0 GB 之间", .pass), ("1.5-2.0 m", "between 1.5 m and roughly 2.0 m", .pass),
            ("从 10 ms 降到 5 ms", "It dropped to 5 ms from 10 ms.", .pass),
            // The range and a separate value need a number each.
            ("from 1.5 GB to 2.0 GB, for files over 2 GB", "从 1.5 GB 上升到 2.0 GB，文件大于 2 GB", .pass),
            ("from 1.5 GB to 2.0 GB, for files over 2 GB", "从 1.5 GB 上升到 2.0 GB，文件较大", .hold),

            ("从 30 ms 降到 10 ms", "from 10 ms to under 30 ms", .hold), ("从 30 ms 降到 10 ms", "from 30 ms to under 11 ms", .hold),
            ("从 30 ms 降到 10 ms", "from 30 ms to under 10 s", .hold), ("从 10 ms 降到 5 ms", "It dropped to 10 ms from 5 ms.", .hold),
            ("from 1.5 GB to 2.0 GB", "从 2.0 GB 上升到了 1.5 GB", .hold), ("from 1.5 GB to 2.0 GB", "1.5 GB。后来到 2.0 GB", .hold),
            ("1.5-2.0 m", "1.5 m and 2.0 m", .hold), ("from 1.5 GB to 2.0 GB", "1.5 GB 和 2.0 GB", .hold),
        ])
        // Such words do not make a range of the text itself (SPEC §5.1 rule 2).
        #expect(TechnicalContent("从 1.5 GB 上升到了 2.0 GB").ranges.isEmpty)
    }

    @Test("Two long replies of gpt-6.1-terra, word for word, have nothing to object to")
    func realReplies() {
        expect([("""
            导入器的问题我查过了，结论如下。

            1. 读取文件头之前就分配了缓冲区，峰值内存达到 1.5 GB，超过了 512 MB 的上限。
            2. 重试间隔写死为 1000 ms，应该从配置里读。
            3. 只有在 `--dry-run` 打开时才会跳过写入，不要改掉这个行为。

            请先在本地跑：

            ```sh
            swift build --configuration release
            swift test --filter ImporterTests  # 只跑导入相关的测试
            ```

            如果测试没有全部通过，就不要合并到 `main`。背景见[设计说明](https://example.org/docs/importer?rev=2#memory)，延迟应该从 30 ms 降到 10 ms 以内。
            """, """
            I investigated the importer issue. Here are my findings.

            1. The buffer is allocated before the file header is read, causing peak memory usage to reach 1.5 GB, above the 512 MB limit.
            2. The retry interval is hard-coded to 1000 ms; it should be read from the configuration.
            3. Writes are skipped only when `--dry-run` is enabled. Do not change this behavior.

            Please run these locally first:

            ```sh
            swift build --configuration release
            swift test --filter ImporterTests  # 只跑导入相关的测试
            ```

            If any tests fail, do not merge into `main`. See the [design document](https://example.org/docs/importer?rev=2#memory) for background. Latency should drop from 30 ms to under 10 ms.
            """, .pass), ("""
            - The cache is only valid for 30 seconds, so `refresh()` must run before `load()`, not after it.
            - Memory went up from 1.5 GB to 2.0 GB. That may be caused by the new index, but I have not confirmed it.
            - Never pass `--force` unless the backup has finished.

            ```swift
            let importer = Importer(chunkSize: 4096) // keep this size
            try importer.run(dryRun: true)
            ```

            See https://example.org/guide/(v2)/import?mode=safe for the details. Could you add a test for files larger than 2 GB?
            """, """
            - 缓存仅在 30 秒内有效，因此 `refresh()` 必须在 `load()` 之前运行，而不是之后。
            - 内存用量从 1.5 GB 上升到了 2.0 GB。这可能是由新索引造成的，但我尚未确认。
            - 除非备份已经完成，否则绝不要传入 `--force`。

            ```swift
            let importer = Importer(chunkSize: 4096) // keep this size
            try importer.run(dryRun: true)
            ```

            详情请参见 https://example.org/guide/(v2)/import?mode=safe。你能为大于 2 GB 的文件添加一个测试吗？
            """, .pass)])
    }

    @Test("Versions, addresses, dates, paths and names are not measurements")
    func identifiers() {
        expect([
            ("版本 1.2.3 与 10.0.0.1", "versions 1.2.4 and 10.0.0.2", .pass), ("版本 1.2", "version 1.3", .pass),
            ("3.0 版", "version 3", .pass), ("Swift 6.4 可用", "Swift v6.4 works.", .pass),
            ("今天是 2026-12-22", "Today is December 22, 2026.", .pass), ("10:30-11:45", "10:30 to 11:45", .pass),
            ("/usr/lib/python3.10/x", "the Python library folder", .pass), ("UTF-8、step-1.2", "those names", .pass),
            ("他说“好”，见 `a`", "He said \"OK\", see `a`", .pass),
        ])
        let content = TechnicalContent("UTF-8、step-1.2、v1.2.3、2.0.0-rc.1、3f2a9c 和 --1.5")
        #expect(content.requiredSingles.map(\.normalized) == ["1.5"])
        #expect(content.requiredRanges.isEmpty)
        #expect(content.options.isEmpty)
    }

    @Test("B09: code, links and options have to come back complete")
    func literals() {
        expect([
            ("保留 --dry-run", "Keep --dry-runner", .hold), ("使用 --mode=fast", "Use --mode=slow", .hold),
            ("```sh\nswift test\nswift build\n```\n运行", "```sh\nswift test\n```\nRun", .hold),
            ("看 https://a.io/x，再看 https://a.io/y。", "See https://a.io/y, then https://a.io/x.", .pass),
            ("看 https://a.io/x_(y)", "See https://a.io/x_(y).", .pass), ("看 https://a.io/a%20b", "See https://a.io/a b", .hold),
            ("看[文档](https://a.io/x)", "See the [docs](https://a.io/x).", .pass), ("看 **https://a.io/x**", "See https://a.io/x.", .pass),
            ("--dry-run -2.0--1.5 m", "--dry-run -2.0--1.5 m", .pass), ("--msg=\"fix bug\" 提交", "Commit with --msg=\"fix bug\".", .pass),
            ("请看`main`分支和`main`目录", "See the `main` branch.", .hold), ("不要改 `main`", "Do not change `origin/main`.", .hold),
            ("`A`", "`a`", .hold), ("`a  b`", "`a b`", .hold), ("```\n  x\n```", "```\nx\n```", .hold),
            ("执行 `run --dry-run`，再加 --dry-run", "Run `run --dry-run`.", .hold),
        ])
    }

    @Test("B09: adding or removing code delimiters cannot hide an extended option or link")
    func literalBoundariesAcrossCode() {
        expect([
            ("保留 --dry-run", "Keep `--dry-run=false`.", .hold),
            ("保留 `--dry-run`", "Keep --dry-run=false.", .hold),
            ("使用 --mode=fast", "Run\n```sh\nrun --mode=fast+slow\n```", .hold),
            ("看 https://a.io/x", "See `https://a.io/x?q=1`.", .hold),
            ("看 `https://a.io/x`", "See https://a.io/x#part.", .hold),
            ("看 https://a.io/x", "Run\n```sh\ncurl https://a.io/x#part\n```", .hold),
        ])
    }

    @Test("B09: each option and link in a newly marked code block counts once")
    func literalsSharingCode() {
        expect([
            ("保留 --dry-run 和 --mode=fast", "Keep `--dry-run --mode=fast`.", .pass),
            ("使用 --dry-run 访问 https://a.io/x 和 https://a.io/y",
             "Run\n```sh\nrun --dry-run https://a.io/x https://a.io/y\n```", .pass),
            ("保留 --dry-run 和 --dry-run", "Keep `--dry-run --dry-run`.", .pass),
            ("保留 --dry-run 和 --dry-run", "Keep `--dry-run`.", .hold),
            ("看 https://a.io/x 和 https://a.io/x", "See `https://a.io/x https://a.io/x`.", .pass),
            ("看 https://a.io/x 和 https://a.io/x", "See `https://a.io/x`.", .hold),
        ])
    }

    @Test("R07, B09: code preserves the exact Unicode scalars even if the text looks the same")
    func literalCodeScalars() {
        expect([
            ("运行 `cat caf\u{E9}`", "Run `cat cafe\u{301}`.", .hold),
            ("运行\n```sh\ncat cafe\u{301}\n```", "Run\n```sh\ncat caf\u{E9}\n```", .hold),
            ("运行 `cat cafe\u{301}`", "Run `cat cafe\u{301}`.", .pass),
            ("运行 `cat 𠀀`", "Run cat 𠀁.", .hold),
            ("运行 `cat 𠀀`", "Run cat 𠀀.", .hint),
        ])
    }

    @Test("B09: distinguish trailing prose from a quoted non-ASCII option value")
    func literalBoundariesInChinese() {
        expect([
            ("See `https://a.io/x` for details.", "查看https://a.io/x的说明。", .hint),
            ("Use `--mode=fast`.", "使用--mode=fast选项。", .hint),
            ("保留 --name=\"中文\"", "Keep `--name=\"中文\"`.", .pass),
            ("保留 --name=\"中文\"", "Keep `--name=\"英文\"`.", .hold),
            ("保留 --name='中文'", "Keep --name='英文'.", .hold),
        ])
    }

    @Test("B06, B11: newly marked values keep their signs, ranges and counts")
    func markedQuantities() {
        expect([
            ("偏差 1.2 m", "Deviation: `-1.2 m`.", .hold),
            ("偏差 -1.2 m", "Deviation: `-1.2 m`.", .pass),
            ("区间 1.5-2.0 m", "Range: `1.5 to 2 meters`.", .pass),
            ("区间 1.5-2.0 m", "Range: `2 to 1.5 meters`.", .hold),
            ("用 --wait=0.5，延迟 0.5", "Use `--wait=0.5`.", .hold),
            ("用 --wait=0.5，延迟 0.5", "Use `--wait=0.5`, delay `0.5`.", .pass),
            ("原样保留 `10 ms`，再等 10 ms", "Keep 10 ms.", .hold),
        ])
    }

    @Test("Other delimiters, additions and doubtful ends are at most a hint")
    func softLiterals() {
        expect([
            ("```sh\nswift test\n```\n运行", "~~~\nswift test\n~~~\nRun", .pass),
            ("```sh\r\nswift test\r\n```\r\n运行", "```bash\nswift test\n```\nRun", .pass),
            ("不要改 `main`", "Do not change main.", .hint), ("```sh\nswift test\n```\n运行", "```sh\nswift test\n", .hint),
            ("请加上 --dry-run", "Please add `--dry-run`.", .pass), ("耗时 0.5 s", "It takes `0.5 s`.", .pass),
            ("看文档", "See https://a.io/docs", .hint), ("使用 --force", "Use --force and --verbose", .hint),
            ("看https://a.io/x的说明", "See https://a.io/x.", .hint), ("使用--mode=fast选项", "Use the --mode=fast option.", .hint),
            ("https://zh.wikipedia.org/wiki/中文", "https://zh.wikipedia.org/wiki/中文", .pass),
            ("未闭合 `swift test", "Unclosed `swift build", .pass),
        ])
    }

    @Test("The text for the user names what changed and marks the places")
    func messages() throws {
        let decorated = try #require(review("使用 --dry-run", "Run\r\n```sh\r\ntool\r\n  --dry-run=false\r\n```"))
        #expect(decorated.note == "Options changed. Please check. --dry-run → --dry-run=false")
        #expect(decorated.translationMarks == [NSRange(location: 20, length: 15)])
        #expect(review("`caf\u{E9}`", "`cafe\u{301}`")?.note == "Code changed. Please check. Unicode changed in café")

        let units = try #require(review("等待 1000 ms 后重试", "Retry after 1 s."))
        #expect(units.note == "Units changed. Please check. 1000 ms → 1 s")
        #expect(units.sourceMarks == [NSRange(location: 3, length: 7)])
        #expect(units.translationMarks == [NSRange(location: 12, length: 3)])

        let several = try #require(review("跑 `swift test`，等 10 ms，看 https://a.io/x", "Run `swift build`, wait 11 ms"))
        #expect(several.note == "Code, links and numbers changed. Please check. swift test → swift build, and 2 more")
        #expect(several.details == """
            Code, links and numbers changed. Please check. swift test → swift build
            https://a.io/x is missing
            10 ms → 11 ms
            """)

        // Of a long block only the lines that differ are shown and marked.
        let block = "```sh\n" + (1...30).map { "step \($0)\n" }.joined() + "```"
        let changed = block.replacingOccurrences(of: "step 17\n", with: "step 71\n")
        let long = try #require(review("运行\n" + block, changed))
        #expect(long.note == "Code changed. Please check. step 17 → step 71")
        #expect((("运行\n" + block) as NSString).substring(with: long.sourceMarks[0]) == "step 17")

        #expect(review("`a  b`", "`a b`")?.note == "Code changed. Please check. Spacing changed in a b")
        #expect(review("使用 --force", "Use --force and --verbose")?.note == "Not in the source: --verbose")
        let link = "https://example.org/a/very/long/path/that/never/ends?page="
        let note = try #require(review("看 \(link)1", "See \(link)2")?.note)
        #expect(note.contains("page=1 → ") && note.hasSuffix("page=2") && note.count < 110)
    }

    @Test("A text compared with itself never differs, and marks always lie inside the texts")
    func randomTexts() {
        let pieces = [
            "0", "1", "2.0", "1.5", "10", "000", ".", ",", "-", "−", "–", "~", "～", " ", "\n", "\r\n", "\n\n", "`", "``", "```", "```\n",
            "\n```", "~~~\n", "m", "s", "ms", "/s", " per ", "米", "毫秒", "每", "到", "降至", " to ", "between ", " and ", "https://a.b/c",
            "(", ")", "[", "]", "--dry-run", "--mode=", "x", "\"", "=", "%", "万", "e", "^", "×", "五", "five ", "v", "版本", "UTF-8", "中",
            "𠀀", "👍", "- ", "# ", "> ", "| ", "1. ", "/usr", ":", "²", "½", "１", "．",
        ]
        var generator = SeededGenerator(state: 42)
        for _ in 0..<3000 {
            let texts = (0..<2).map { _ in
                (0..<Int.random(in: 1...20, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined()
            }
            #expect(review(texts[0], texts[0]) == nil, "\(texts[0].debugDescription)")
            guard let review = review(texts[0], texts[1]) else { continue }
            #expect(review.sourceMarks.allSatisfy { $0.length > 0 && NSMaxRange($0) <= texts[0].utf16.count })
            #expect(review.translationMarks.allSatisfy { $0.length > 0 && NSMaxRange($0) <= texts[1].utf16.count })
        }
    }
}

/// The same sequence in every run.
nonisolated struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
