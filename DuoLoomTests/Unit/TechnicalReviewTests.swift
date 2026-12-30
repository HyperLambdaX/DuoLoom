import AppKit
import Testing
@testable import DuoLoom

/// Both windows with the real comparison: what holds a translation back, what only adds a
/// remark, and what the user can still do.
@Suite("Technical review in the windows (SPEC §4.1, §5.1)")
struct TechnicalReviewTests {
    private let rig = WindowRig(verifier: TechnicalVerifier())

    @Test("B06, B09, B11, R07: a certain difference pauses automatic copying only", arguments: [
        ("请保留 --dry-run", "Keep --dry-runner.", "Options changed. Please check. --dry-run → --dry-runner"),
        ("请保留 --dry-run", "Keep `--dry-run=false`.", "Options changed. Please check. --dry-run → --dry-run=false"),
        ("A 耗时 10 ms，B 也耗时 10 ms。", "A takes 10 ms, and so does B.", "Numbers changed. Please check. 10 ms is missing"),
        ("使用 --mode=fast", "Use --mode=slow.", "Options changed. Please check. --mode=fast → --mode=slow"),
        ("看 https://example.org/a", "See https://example.org/b", "Links changed. Please check. https://example.org/a → https://example.org/b"),
        ("运行\n```sh\nswift test\nswift build\n```", "Run\n```sh\nswift test\n```", "Code changed. Please check. swift build is missing"),
        ("等待 1000 ms", "Wait 1 s.", "Units changed. Please check. 1000 ms → 1 s"),
        ("间距从 0.455 m 降至 0.023 m", "It fell from 0.023 m to 0.455 m.", "Numbers changed. Please check. 0.455 m 降至 0.023 m → 0.023 m to 0.455 m"),
    ])
    func held(source: String, translation: String, note: String) async {
        rig.open()
        rig.edit(source)
        await rig.succeed(translation)
        #expect(rig.phase == .completed)
        #expect(rig.compose.session.translation == translation)
        #expect(rig.pasteboard.writes.isEmpty)
        #expect(rig.compose.footer.fullText == note)
        #expect(rig.compose.footer.finding?.details.contains(" ") == true)
        #expect(rig.compose.footer.action == .copy)
        #expect(!rig.pressReturn())
        #expect(rig.compose.round.isOpen)

        // Copying is the confirmation. Nothing asks again.
        #expect(rig.copyTranslation())
        #expect(rig.pasteboard.writes == [translation])
        #expect(rig.compose.footer.status == .success("Copied"))
        #expect(rig.compose.footer.finding == nil)
        #expect(rig.composeProvider.requests.count == 1)
        #expect(rig.pressReturn())
        #expect(rig.source.activationCount == 1)
    }

    @Test("B09: code formatting alone does not prevent copying a complete command or returning to the source")
    func formattedCommand() async {
        rig.open()
        rig.edit("请运行 tool --dry-run --mode=fast")
        let translation = "Run `tool --dry-run --mode=fast`."
        await rig.succeed(translation)
        #expect(rig.pasteboard.writes == [translation])
        #expect(rig.compose.footer.status == .success("Copied"))
        #expect(rig.pressReturn())
        #expect(rig.source.activationCount == 1)
    }

    @Test("B04, B14: after a confirmed copy the next clean version is copied automatically, one with a difference waits again")
    func afterConfirming() async {
        rig.open()
        rig.edit("等待 10 ms")
        await rig.succeed("Wait 10 s.")
        #expect(rig.copyTranslation())
        rig.edit("等待 10 ms。")
        await rig.succeed("Wait 10 ms.")
        #expect(rig.pasteboard.writes == ["Wait 10 s.", "Wait 10 ms."])
        rig.edit("等待 10 ms，再试")
        await rig.succeed("Wait 11 ms, then try again.")
        #expect(rig.pasteboard.writes.count == 2)
        #expect(rig.compose.footer.action == .copy)
    }

    @Test("Something that cannot be judged is copied and only gets a remark")
    func remark() async {
        rig.open()
        rig.edit("使用 --force")
        await rig.succeed("Use --force and --verbose.")
        #expect(rig.pasteboard.writes == ["Use --force and --verbose."])
        #expect(rig.compose.footer.status == .success("Copied"))
        #expect(rig.compose.footer.finding == FooterFinding(note: "Not in the source: --verbose", details: "Not in the source: --verbose"))
        // Another message replaces it for a moment.
        rig.pasteboard.simulateExternalWrite()
        #expect(!rig.pressReturn())
        #expect(rig.compose.footer.finding == nil)
    }

    @Test("F04: every style is checked, and the style itself is no reason to hold a translation", arguments: ComposeStyle.allCases)
    func everyStyle(_ style: ComposeStyle) async {
        rig.open()
        rig.compose.selectStyle(style)
        rig.edit("样本表明误差可能降低 0.023 米，能复核吗？")
        await rig.succeed("The samples suggest that the error may decrease by 0.023 meters. Could you verify this?")
        #expect(rig.pasteboard.writes.count == 1)
        rig.edit("请先运行 `swift test`，未经我确认不要改 `main`。")
        await rig.succeed("Run `swift test` first. Do not change `master` without my approval.")
        #expect(rig.pasteboard.writes.count == 1)
        #expect(rig.compose.footer.fullText == "Code changed. Please check. main → master")
    }

    @Test("The reading window points out differences too, stays read-only and never copies by itself")
    func reading() async {
        rig.reading.sourceDidChange("Wait 10 ms, see `a`.", cause: .paste)
        rig.readingProvider.send("等待 10 秒，见 `a`。")
        rig.readingProvider.finish()
        await eventually { rig.reading.session.phase == .completed }
        #expect(rig.reading.footer.fullText == "Units changed. Please check. 10 ms → 10 秒")
        #expect(rig.reading.footer.canCopy)
        #expect(rig.pasteboard.writes.isEmpty)
        // Copying does not take the difference away, not even for a moment.
        #expect(rig.reading.copyTranslation())
        #expect(rig.reading.feedback == .copied)
        #expect(rig.reading.footer.fullText == "Units changed. Please check. 10 ms → 10 秒")
        rig.scheduler.advance(by: .seconds(3))
        #expect(rig.reading.footer.fullText == "Units changed. Please check. 10 ms → 10 秒")

        rig.reading.sourceDidChange("Run `swift test`.", cause: .paste)
        #expect(rig.reading.footer.finding == nil)
        rig.readingProvider.send("运行 swift test。")
        rig.readingProvider.finish()
        await eventually { rig.reading.session.phase == .completed }
        #expect(rig.reading.footer.status == .success("Translated"))
        #expect(rig.reading.footer.finding?.note == "Code formatting changed: swift test")
    }

    @Test("A finding goes with its translation: after an edit, a new style, another model or clearing", arguments: ["edit", "style", "model", "clear"])
    func withdrawn(_ action: String) async {
        var reported: [Bool] = []
        rig.compose.session.onReview = { reported.append($0 != nil) }
        rig.open()
        rig.edit("等待 10 ms")
        await rig.succeed("Wait 10 s.")
        #expect(reported == [true])
        // A cancelled composition changes nothing.
        rig.compose.compositionDidBegin()
        rig.compose.compositionDidEnd(cancelled: true)
        #expect(rig.compose.session.review?.pausesCopy == true)
        switch action {
        case "edit": rig.compose.sourceDidChange("等待 10 ms 后", cause: .edit)
        case "style": rig.compose.selectStyle(.formal)
        case "model": rig.compose.modelDidChange()
        default: rig.compose.reset(panelIsVisible: true)
        }
        #expect(reported == [true, false])
        #expect(rig.compose.session.review == nil)
        #expect(rig.compose.footer.finding == nil)
    }

    @Test("B05: drafts without translatable text send nothing, and neither Return copies or closes", arguments: [
        "Can we fix it?", "Hello！ＡＢＣ１２３", "々", "〇", "⼀", "`print(\"中文\")`", "```swift\nprint(\"中文\")\n```", "```\r\n中文\r\n```",
        "https://example.org/中文",
    ])
    func untranslatable(_ draft: String) async {
        rig.open()
        rig.edit("先等一下")
        await rig.succeed("Hold on.")
        rig.compose.sourceDidChange(draft, cause: .paste)
        #expect(rig.compose.footer.status == .info("No Chinese text detected"))
        #expect(!rig.compose.footer.isActionEnabled)
        #expect(rig.compose.session.translation.isEmpty)
        #expect(!rig.pressReturn())
        rig.compose.performCommandReturn()
        #expect(!rig.copyTranslation())
        rig.scheduler.advance(by: .seconds(2))
        #expect(rig.composeProvider.requests.count == 1)
        #expect(rig.pasteboard.writes == ["Hold on."])
        #expect(rig.compose.round.isOpen)
    }

    @Test("B05: Chinese outside the code makes the whole draft count, and the code is sent as it is", arguments: [
        "𠀀", "请看：\n```swift\nprint(\"中文\")\n```", "`print(\"中文\")` 是什么意思", "看 https://example.org/文档",
    ])
    func wholeDraftIsSent(_ draft: String) {
        rig.open()
        rig.compose.sourceDidChange(draft, cause: .paste)
        rig.pressReturn()
        #expect(rig.composeProvider.requests.map(\.sourceText) == [draft])
    }

    // MARK: VoiceOver

    @Test("The status is announced once per change, by the window that has the keyboard")
    func announcements() async {
        var spoken: [String] = []
        let compose = rig.compose
        var isActive = true
        let announcer = StatusAnnouncer(
            status: { (compose.footer.status, compose.footer.finding) }, isActive: { isActive }, announce: { text, _ in spoken.append(text) }
        )
        defer { withExtendedLifetime(announcer) {} }
        rig.open()
        for draft in ["C", "Ca", "Can"] {
            compose.sourceDidChange(draft, cause: .edit)
            await settle()
        }
        #expect(spoken == ["No Chinese text detected"])

        rig.edit("使用 --force")
        await settle()
        rig.composeProvider.sendReasoning()
        await settle()
        await rig.succeed("Use --force and --verbose.")
        await settle()
        #expect(spoken.dropFirst() == ["Translating…", "Copied. Not in the source: --verbose"])
        // The tooltip says the same (SPEC §2.6).
        #expect(StatusLabel(status: compose.footer.status, finding: compose.footer.finding).fullText == spoken.last)

        spoken = []
        rig.edit("等待 10 ms，见 `a`")
        await settle()
        await rig.succeed("Wait 10 s, see `b`.")
        await settle()
        // The marks in the texts cannot be heard, so every place is named.
        #expect(spoken.last == "Code and units changed. Please check. a → b\n10 ms → 10 s")
        #expect(StatusLabel(status: compose.footer.status, finding: compose.footer.finding).fullText == spoken.last)

        spoken = []
        isActive = false
        rig.edit("换一句")
        rig.composeProvider.fail("The reply ended early. Try again.")
        await eventually { !compose.session.isInFlight }
        await settle()
        #expect(spoken.isEmpty)
    }
}
