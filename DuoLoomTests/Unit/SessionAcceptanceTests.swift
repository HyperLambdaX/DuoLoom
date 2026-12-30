import AppKit
import Testing
@testable import DuoLoom

/// The M2 acceptance items of SPEC §9 that can be simulated: both window models, a scripted
/// provider, a controlled clock and a fake clipboard. The names carry the item they cover.
/// `ClipboardRoundFixtureTests` covers B01–B04, B10 and B12–B14.
@Suite("M2 acceptance, simulated")
struct SessionAcceptanceTests {
    private let rig = WindowRig()
    private let draft = "先别合并这个 PR"

    // MARK: Triggers (T01–T08)

    @Test("T01: five edits 100 ms apart: the reading window sends one request 500 ms after the last, the compose window waits for Return")
    func pauses() {
        rig.open()
        var text = ""
        for (index, character) in "请检查一下".enumerated() {
            if index > 0 { rig.scheduler.advance(by: .milliseconds(100)) }
            text.append(character)
            rig.type(text)
            rig.reading.sourceDidChange(text, cause: .edit)
        }
        rig.scheduler.advance(by: .milliseconds(499))
        #expect(rig.readingProvider.requests.isEmpty)
        rig.scheduler.advance(by: .milliseconds(1))
        rig.scheduler.advance(by: .seconds(5))
        #expect(rig.readingProvider.requests.map(\.sourceText) == ["请检查一下"])
        #expect(rig.composeProvider.requests.isEmpty)
        #expect(!rig.pressReturn())
        rig.scheduler.advance(by: .seconds(5))
        #expect(rig.composeProvider.requests.map(\.sourceText) == ["请检查一下"])
    }

    @Test("T03: a paste sends nothing in the compose window, and one request with the text around it after Return")
    func paste() {
        rig.open()
        rig.type("请检查，谢谢")
        rig.compose.sourceDidChange("请检查 memory leak，谢谢", cause: .paste)
        rig.scheduler.advance(by: .seconds(5))
        #expect(rig.composeProvider.requests.isEmpty)
        rig.pressReturn()
        #expect(rig.composeProvider.requests.map(\.sourceText) == ["请检查 memory leak，谢谢"])
    }

    @Test("T02, R02: neither composing nor the commit sends anything; Return submits once and never queues a return")
    func compositionAndReturn() async {
        rig.open()
        rig.type("请")
        rig.compose.compositionDidBegin()
        #expect(rig.compose.footer.status == .none)
        #expect(!rig.compose.footer.isActionEnabled)
        rig.scheduler.advance(by: .seconds(2))
        #expect(!rig.pressReturn())
        #expect(rig.composeProvider.requests.isEmpty)

        rig.compose.compositionDidEnd(cancelled: false)
        rig.type("请检查")
        rig.scheduler.advance(by: .seconds(5))
        #expect(rig.composeProvider.requests.isEmpty)

        #expect(!rig.pressReturn())
        #expect(rig.composeProvider.requests.map(\.sourceText) == ["请检查"])
        #expect(!rig.pressReturn())
        await rig.succeed()
        #expect(rig.composeProvider.requests.count == 1)
        #expect(rig.returns == 0)
        #expect(rig.compose.round.isOpen)
        #expect(rig.autoWrites == 1)
        #expect(rig.pressReturn())
    }

    @Test("T05: blank text ends waiting and running work; late callbacks bring nothing back", arguments: ["", " \n"])
    func blankText(_ blank: String) async {
        rig.open()
        rig.type(draft)
        rig.edit(blank)
        #expect(rig.composeProvider.requests.isEmpty)

        rig.edit(draft)
        rig.composeProvider.send("Hold")
        await eventually { rig.phase == .streaming }
        rig.compose.sourceDidChange(blank, cause: .edit)
        rig.composeProvider.send(" off.")
        rig.composeProvider.finish()
        await settle()
        #expect(rig.phase == .empty)
        #expect(rig.compose.session.translation.isEmpty)
        #expect(rig.pasteboard.writes.isEmpty)
        #expect(rig.pasteboard.changeCount == 100)
    }

    @Test("T06: English alone waits for Chinese; the finished sentence is translated and copied once")
    func englishThenChinese() async {
        rig.open()
        rig.edit("Can we")
        #expect(rig.composeProvider.requests.isEmpty)
        #expect(rig.compose.footer.status == .info("No Chinese text detected"))

        rig.edit("Can we 顺便修一下 memory leak？")
        await rig.succeed("Could we also fix the memory leak?")
        #expect(rig.composeProvider.requests.map(\.sourceText) == ["Can we 顺便修一下 memory leak？"])
        #expect(rig.pasteboard.writes == ["Could we also fix the memory leak?"])
    }

    @Test("T07: the same English does nothing in the compose window and is translated in the reading window")
    func englishInBothWindows() async {
        rig.open()
        rig.compose.sourceDidChange("Can we fix the memory leak？", cause: .paste)
        #expect(!rig.pressReturn())
        await rig.translateInReading("Can we fix the memory leak？", to: "我们能修复这个内存泄漏吗？")
        #expect(rig.composeProvider.requests.isEmpty)
        #expect(rig.reading.session.translation == "我们能修复这个内存泄漏吗？")
        #expect(rig.pasteboard.changeCount == 100)
    }

    @Test("T08: after the Chinese is deleted, the running request can no longer show or copy anything")
    func chineseRemoved() async {
        rig.open()
        rig.type("请检查")
        rig.compose.sourceDidChange("请检查 memory leak", cause: .paste)
        rig.pressReturn()
        #expect(rig.composeProvider.requests.map(\.sourceText) == ["请检查 memory leak"])

        rig.compose.sourceDidChange("memory leak", cause: .edit)
        await rig.succeed()
        await settle()
        #expect(rig.phase == .untranslatable)
        #expect(rig.compose.session.translation.isEmpty)
        #expect(rig.pasteboard.writes.isEmpty)
    }

    // MARK: Streaming and copying (C01–C08)

    @Test("C01: pieces show before the end; the compose window writes once at the end, the reading window never")
    func pieces() async {
        rig.open()
        rig.edit(draft)
        rig.reading.sourceDidChange("Hello", cause: .paste)
        for (piece, shown) in [("Hold ", "Hold "), ("off ", "Hold off ")] {
            rig.composeProvider.send(piece)
            rig.readingProvider.send(piece)
            await eventually { rig.compose.session.translation == shown && rig.reading.session.translation == shown }
            #expect(rig.compose.session.translation == shown)
            #expect(rig.reading.session.translation == shown)
            #expect(rig.pasteboard.writes.isEmpty)
        }
        await rig.succeed("merging.")
        rig.readingProvider.send("merging.")
        rig.readingProvider.finish()
        await eventually { rig.reading.session.phase == .completed }
        #expect(rig.pasteboard.writes == ["Hold off merging."])
    }

    @Test("C03: after an edit only the new request counts, whatever the old one still sends", arguments: ["piece", "success", "error"])
    func supersededRequest(_ late: String) async {
        rig.open()
        rig.edit("第一版")
        rig.edit("第二版")
        await rig.succeed("Second.")
        switch late {
        case "piece": rig.composeProvider.send("First", to: 0)
        case "success":
            rig.composeProvider.send("First.", to: 0)
            rig.composeProvider.finish(0)
        default: rig.composeProvider.fail("Old error", 0)
        }
        await settle()
        #expect(rig.phase == .completed)
        #expect(rig.compose.session.translation == "Second.")
        #expect(rig.pasteboard.writes == ["Second."])
        #expect(rig.compose.footer.status == .success("Copied"))
    }

    @Test("C04, R03: something copied after Return stays on the clipboard; the next version is copied again", arguments: [false, true])
    func clipboardChangedMeanwhile(whileStreaming: Bool) async {
        rig.open()
        rig.edit(draft)
        if whileStreaming {
            rig.composeProvider.send("Hold ")
            await eventually { rig.phase == .streaming }
        }
        rig.pasteboard.simulateExternalWrite("https://example.com")
        await rig.succeed()
        #expect(rig.phase == .completed)
        #expect(rig.pasteboard.content == "https://example.com")
        #expect(rig.compose.footer.action == .copy)
        #expect(!rig.pressReturn())

        // R03: the user asks for the next version knowing what is on the clipboard.
        rig.edit(draft + "，等 CI 通过")
        await rig.succeed("Second.")
        #expect(rig.pasteboard.writes == ["Second."])
    }

    @Test("C05: a translation that finishes while the user is away is not copied, then or later; back in time it is", arguments: [false, true], [false, true])
    func away(inOwnWindow: Bool, isBackInTime: Bool) async {
        rig.open()
        rig.edit(draft)
        if inOwnWindow { rig.visit() } else { rig.blur() }
        if isBackInTime { rig.refocus() }
        await rig.succeed()
        #expect(rig.phase == .completed)
        #expect(rig.pasteboard.writes.count == (isBackInTime ? 1 : 0))
        rig.refocus()
        rig.scheduler.advance(by: .seconds(5))
        #expect(rig.pasteboard.writes.count == (isBackInTime ? 1 : 0))
        #expect(rig.compose.footer.action == (!isBackInTime ? .copy : inOwnWindow ? .returnToSource : .collapse))
    }

    enum Ending: String, CaseIterable {
        case timeout, truncated, empty, blank, cutOff, cutOffWithoutText
    }

    @Test("C06: an ending that is not a confirmed success is never copied", arguments: Ending.allCases)
    func incompleteEndings(_ ending: Ending) async {
        rig.open()
        rig.edit(draft)
        if ending != .empty, ending != .cutOffWithoutText {
            rig.composeProvider.send(ending == .blank ? " \u{3000}\n\n" : "Hold off")
            await eventually { rig.phase == .streaming }
        }
        switch ending {
        case .timeout: rig.composeProvider.fail("Timed out. Try again.")
        case .truncated: rig.composeProvider.fail("The translation was cut off. Try a shorter text.")
        case .empty, .blank: rig.composeProvider.finish()
        case .cutOff, .cutOffWithoutText: rig.composeProvider.cutOff()
        }
        await eventually { !rig.compose.session.isInFlight }

        guard case .failed = rig.phase else {
            Issue.record("Expected a failure, got \(rig.phase)")
            return
        }
        let hasText = !rig.compose.session.translation.isBlank
        #expect(rig.compose.failure?.hasPrefix("Translation incomplete.") == hasText)
        #expect(rig.compose.footer.status == .none)
        #expect(rig.compose.footer.action == .retranslate)
        #expect(!rig.copyTranslation())
        #expect(!rig.pressReturn())
        #expect(rig.pasteboard.changeCount == 100)
    }

    @Test("White space around a translation is part of it")
    func surroundingWhitespace() async {
        rig.open()
        rig.edit(draft)
        await rig.succeed("\n  Hold off. \n")
        #expect(rig.pasteboard.writes == ["\n  Hold off. \n"])
    }

    @Test("\"Still translating…\" ends with the request and hides nothing after it", arguments: ["success", "failure", "stop", "hide"])
    func progressHint(_ ending: String) async {
        rig.open()
        rig.edit(draft)
        rig.composeProvider.send("Hold off.")
        await eventually { rig.phase == .streaming }
        rig.pressReturn()
        #expect(rig.compose.footer.status == .info("Still translating…"))

        let expected: FooterStatus
        switch ending {
        case "success":
            rig.composeProvider.finish()
            expected = .success("Copied")
        case "failure":
            rig.composeProvider.fail("Timed out. Try again.")
            // The reason stands in the translation area (SPEC §2.1).
            expected = .none
        case "stop":
            _ = rig.compose.performPrimaryAction(.stop)
            expected = .info("Stopped. Translation incomplete.")
        default:
            rig.hide()
            expected = .info("Stopped. Translation incomplete.")
        }
        await eventually { !rig.compose.session.isInFlight }
        #expect(rig.compose.footer.status == expected)
        #expect(rig.compose.failure == (ending == "failure" ? "Translation incomplete. Timed out. Try again." : nil))
    }

    @Test("C06: a repeated end signal copies once")
    func repeatedEnd() async {
        rig.open()
        rig.edit(draft)
        rig.composeProvider.send("Hold off.")
        rig.composeProvider.signalEnd()
        rig.composeProvider.send(" Not part of it.")
        rig.composeProvider.signalEnd()
        rig.composeProvider.finish()
        await eventually { rig.phase == .completed }
        await settle()
        #expect(rig.pasteboard.writes == ["Hold off."])
        #expect(rig.compose.session.translation == "Hold off.")
    }

    @Test("C07: a failed write shows no copied state; copying again needs no new request")
    func failedWrite() async {
        rig.open()
        rig.edit(draft)
        rig.pasteboard.failsWrites = true
        await rig.succeed()
        #expect(rig.compose.receipt == nil)
        #expect(rig.compose.footer.action == .copy)
        #expect(!rig.copyTranslation())
        #expect(rig.compose.footer.status == .warning("Copy failed. Try again."))

        rig.pasteboard.failsWrites = false
        #expect(rig.copyTranslation())
        #expect(rig.compose.footer.status == .success("Copied"))
        #expect(rig.composeProvider.requests.count == 1)
    }

    @Test("C08: after stopping or closing, late pieces change nothing and the other window goes on", arguments: ["stop", "close"])
    func stopOrClose(_ action: String) async {
        rig.open()
        rig.edit(draft)
        rig.reading.sourceDidChange("Hello", cause: .paste)
        rig.composeProvider.send("Hold")
        await eventually { rig.phase == .streaming }
        if action == "stop" {
            _ = rig.compose.performPrimaryAction(.stop)
        } else {
            rig.close()
        }
        await rig.succeed(" off.")
        await settle()
        #expect(rig.phase == .stopped)
        #expect(rig.compose.session.translation == "Hold")
        #expect(rig.pasteboard.writes.isEmpty)

        rig.readingProvider.send("你好")
        rig.readingProvider.finish()
        await eventually { rig.reading.session.phase == .completed }
        #expect(rig.reading.session.translation == "你好")
    }

    // MARK: Hold, switch, hiding

    @Test("B04: a held translation waits for the user, who can copy it without a new request")
    func hold() async {
        rig.open()
        rig.verifier.review = TranslationReview(note: "Units changed. Please check.", pausesCopy: true)
        rig.edit("1000 毫秒")
        await rig.succeed("1 s")
        #expect(rig.compose.footer.status == .warning("Units changed. Please check."))
        #expect(rig.compose.footer.action == .copy)
        #expect(!rig.pressReturn())
        #expect(rig.pasteboard.writes.isEmpty)

        #expect(rig.copyTranslation())
        #expect(rig.compose.footer.status == .success("Copied"))
        #expect(rig.composeProvider.requests.count == 1)
    }

    @Test("Checking counts as running: Return waits, Stop ends it, an edit discards the verdict", arguments: ["stop", "edit"])
    func whileChecking(_ action: String) async {
        rig.verifier.waits = true
        rig.open()
        rig.edit(draft)
        rig.composeProvider.send("Hold off.")
        rig.composeProvider.finish()
        await eventually { rig.phase == .verifying }
        #expect(rig.compose.footer.action == .stop)
        #expect(!rig.pressReturn())
        #expect(!rig.copyTranslation())
        rig.compose.performCommandReturn()
        #expect(rig.composeProvider.requests.count == 1)

        if action == "stop" {
            _ = rig.compose.performPrimaryAction(.stop)
        } else {
            rig.compose.sourceDidChange(draft + "。", cause: .edit)
        }
        rig.verifier.answer()
        await settle()
        #expect(rig.phase == (action == "stop" ? .stopped : .ready))
        #expect(rig.pasteboard.writes.isEmpty)
    }

    @Test("B10: the switch is saved; a flip during a translation keeps it from being copied, and the next one follows the switch")
    func autoCopySwitch() async {
        #expect(rig.compose.autoCopiesEnglish)
        rig.open()
        rig.edit(draft)
        rig.compose.setAutoCopiesEnglish(false)
        #expect(!Preferences(defaults: rig.defaults).autoCopiesEnglish)
        rig.compose.setAutoCopiesEnglish(true)
        #expect(Preferences(defaults: rig.defaults).autoCopiesEnglish)
        await rig.succeed()
        #expect(rig.pasteboard.writes.isEmpty)

        // Switched off, Return still translates, and a copy by hand still leads back.
        rig.compose.setAutoCopiesEnglish(false)
        rig.edit(draft + "，先等等")
        await rig.succeed()
        #expect(rig.composeProvider.requests.count == 2)
        #expect(rig.pasteboard.writes.isEmpty)
        #expect(!rig.pressReturn())

        rig.compose.setAutoCopiesEnglish(true)
        #expect(rig.pasteboard.writes.isEmpty)
        rig.edit(draft + "，再等等")
        await rig.succeed("Wait a little longer.")
        #expect(rig.pasteboard.writes == ["Wait a little longer."])
    }

    @Test("A system hide cancels the work and keeps the round open; the draft can be submitted afterwards", arguments: ["empty", "waiting", "running"])
    func systemHide(_ state: String) async {
        rig.open()
        if state != "empty" { rig.type(draft) }
        if state == "running" { rig.pressReturn() }
        let roundID = rig.compose.round.id
        rig.hide()
        let requests = rig.composeProvider.requests.count
        rig.composeProvider.send("Late.")
        rig.composeProvider.finish()
        rig.scheduler.advance(by: .seconds(2))
        await settle()
        #expect(rig.composeProvider.requests.count == requests)
        #expect(rig.compose.session.translation.isEmpty)
        #expect(rig.compose.sourceApp == nil)
        #expect(rig.draft == (state == "empty" ? "" : draft))

        rig.summon()
        #expect(rig.compose.round.id == roundID)
        rig.edit("回来以后")
        await rig.succeed()
        #expect(rig.pasteboard.writes == ["English."])
        #expect(rig.compose.footer.action == .collapse)
    }

    // MARK: The next text (I03, I04)

    @Test("I03: after a copy, leaving and a new summon start the next text; also with the keyboard back by itself. A click or staying goes on with the old one", arguments: ["leave", "copied elsewhere", "hide", "click", "stay", "own window closed", "own window closed, click"])
    func nextText(_ way: String) async {
        rig.open()
        rig.edit(draft)
        await rig.succeed()
        let roundID = rig.compose.round.id
        switch way {
        case "hide": rig.hide()
        case "stay": break
        case "own window closed", "own window closed, click":
            rig.visit()
            rig.keyboardReturns()
        default: rig.blur()
        }
        if way == "copied elsewhere" { rig.pasteboard.simulateExternalWrite() }
        if way.hasSuffix("click") { rig.refocus() }
        rig.summon()
        let isNext = !way.hasSuffix("click") && way != "stay"
        #expect((rig.compose.round.id != roundID) == isNext)
        #expect(rig.draft == draft)
        #expect(rig.compose.session.translation == "English.")
        #expect(rig.composeProvider.requests.count == 1)
        #expect(rig.compose.receipt == nil || !isNext)
        // The app in front at the summon is the one to go back to.
        #expect((rig.compose.sourceApp === rig.source) == (way != "click"))

        rig.edit("下一篇")
        await rig.succeed("Next.")
        #expect(rig.pasteboard.writes == ["English.", "Next."])
        #expect(rig.pressReturn())
        #expect(rig.source.activationCount == (way == "click" ? 0 : 1))
    }

    @Test("I04: DuoLoom's own windows are no other app: the return target stays, also for the next text started from there")
    func ownWindows() async {
        rig.open()
        rig.type(draft)
        rig.visit()
        rig.summon()
        #expect(rig.compose.sourceApp === rig.source)
        rig.edit(draft + "。")
        await rig.succeed()
        #expect(rig.compose.footer.action == .returnToSource)

        rig.visit()
        rig.summon()
        #expect(rig.compose.sourceApp === rig.source)
        // From the reading window on to another app: that is leaving.
        rig.visit()
        rig.blur()
        rig.refocus()
        #expect(rig.compose.sourceApp == nil)
    }

    // MARK: Clearing both windows (P06)

    @Test("P06: after clearing both windows late callbacks restore nothing and the clipboard stays")
    func clearBoth() async {
        rig.open()
        rig.edit(draft)
        await rig.succeed()
        rig.edit(draft + "，等 CI 通过")
        rig.reading.sourceDidChange("Hello", cause: .paste)
        let count = rig.pasteboard.changeCount

        rig.compose.reset(panelIsVisible: true)
        rig.reading.reset()
        await rig.succeed("Late.")
        rig.readingProvider.send("迟到")
        rig.readingProvider.finish()
        rig.scheduler.advance(by: .seconds(2))
        await settle()

        for session in [rig.compose.session, rig.reading.session] {
            #expect(session.phase == .empty)
            #expect(session.sourceText.isEmpty)
            #expect(session.translation.isEmpty)
        }
        #expect(rig.compose.receipt == nil)
        #expect(rig.compose.sourceApp == nil)
        #expect(rig.compose.round.isOpen)
        #expect(rig.pasteboard.changeCount == count)
        #expect(rig.pasteboard.content == "English.")

        rig.close()
        rig.compose.reset(panelIsVisible: false)
        #expect(!rig.compose.round.isOpen)
    }

    // MARK: Style switches (F02)

    enum Stage: String, CaseIterable {
        case streaming, checking, copied, ready, held
    }

    /// Brings a draft that is being worked on to `stage`. The window has written the clipboard
    /// once in `.copied` and may still do so, except in `.ready`.
    private func reach(_ stage: Stage) async {
        rig.open()
        rig.verifier.waits = stage == .checking
        if stage == .held { rig.verifier.review = TranslationReview(note: "Units changed. Please check.", pausesCopy: true) }
        rig.edit(draft)
        if stage == .ready { rig.pasteboard.simulateExternalWrite() }
        switch stage {
        case .streaming:
            rig.composeProvider.send("Hold")
            await eventually { rig.phase == .streaming }
        case .checking:
            rig.composeProvider.send("Hold off.")
            rig.composeProvider.finish()
            await eventually { rig.phase == .verifying }
        case .copied, .ready, .held: await rig.succeed("Hold off.")
        }
    }

    @Test("F02: a style switch translates the draft being worked on again, once per switch, and only the last one counts", arguments: Stage.allCases)
    func styleSwitch(_ stage: Stage) async {
        await reach(stage)
        #expect(rig.pasteboard.writes.count == (stage == .copied ? 1 : 0))
        rig.reading.sourceDidChange("Hello", cause: .paste)
        let requests = rig.composeProvider.requests.count
        let count = rig.pasteboard.changeCount
        let writes = rig.pasteboard.writes
        let round = rig.compose.round

        // Away and back: the first request belonged to an older revision of the same style.
        rig.compose.selectStyle(.formal)
        #expect(rig.compose.session.translation.isEmpty)
        #expect(rig.compose.receipt == nil)
        rig.compose.selectStyle(.natural)
        rig.compose.selectStyle(.natural)
        #expect(rig.composeProvider.requests.dropFirst(requests).map(\.style) == [.formal, .natural])
        #expect(rig.composeProvider.requests.last?.sourceText == draft)

        // Whatever the withdrawn work still returns is dropped.
        rig.verifier.answer()
        for index in 0...requests {
            rig.composeProvider.send(" Late.", to: index)
            rig.composeProvider.finish(index)
        }
        rig.scheduler.advance(by: .seconds(2))
        await settle()
        #expect(rig.phase == .requesting)
        #expect(rig.composeProvider.requests.count == requests + 2)
        #expect(rig.compose.session.translation.isEmpty)
        #expect(rig.draft == draft)
        #expect(rig.compose.round.id == round.id && rig.compose.round.baselineCount == round.baselineCount)
        #expect(rig.compose.sourceApp === rig.source)
        #expect(rig.pasteboard.changeCount == count)
        #expect(rig.pasteboard.writes == writes)
        #expect(rig.reading.session.isInFlight)
        #expect(!rig.pressReturn())

        // The result does not take the place of something copied since the draft was submitted.
        rig.verifier.waits = false
        rig.verifier.review = nil
        await rig.succeed("Again.")
        #expect(rig.pasteboard.writes == writes + (stage == .ready ? [] : ["Again."]))
        #expect(rig.compose.footer.action == (stage == .ready ? .copy : .returnToSource))
        #expect(rig.pressReturn() == (stage != .ready))
    }

    enum Rest: String, CaseIterable {
        case stopped, failed, modelChanged, restored
    }

    @Test("F02: a stopped, failed or outdated draft and a restored one wait for the user after a style switch", arguments: Rest.allCases)
    func styleSwitchWaits(_ rest: Rest) async {
        await reach(rest == .modelChanged || rest == .restored ? .copied : .streaming)
        switch rest {
        case .stopped: _ = rig.compose.performPrimaryAction(.stop)
        case .failed:
            rig.composeProvider.fail("Timed out. Try again.")
            await eventually { !rig.compose.session.isInFlight }
        case .modelChanged: rig.services.select(SampleServices.otherModel, for: .compose)
        case .restored:
            rig.close()
            rig.open()
            #expect(rig.compose.session.hasCompleteResult)
        }
        let requests = rig.composeProvider.requests.count, writes = rig.pasteboard.writes

        rig.compose.selectStyle(.formal)
        rig.scheduler.advance(by: .seconds(2))
        #expect(rig.phase == .stale(.styleChanged))
        #expect(rig.compose.footer.status == .info("Style changed"))
        #expect(rig.compose.footer.action == .retranslate)
        #expect(rig.compose.failure == nil)
        #expect(rig.composeProvider.requests.count == requests)

        #expect(!rig.pressReturn())
        rig.compose.performCommandReturn()
        #expect(rig.composeProvider.requests.count == requests + 1)
        await rig.succeed("Formal.")
        #expect(rig.pasteboard.writes == writes + ["Formal."])

        // It has been submitted now, so the next switch translates at once.
        rig.compose.selectStyle(.casual)
        #expect(rig.composeProvider.requests.count == requests + 2)
        await rig.succeed("Casual.")
        #expect(rig.pasteboard.writes.last == "Casual.")
    }

    @Test("F02: a switch while the draft waits for Return sends nothing and keeps the old translation; Return uses the new style")
    func styleSwitchOfUnsubmittedDraft() async {
        await reach(.copied)
        rig.type(draft + "，等 CI 通过")
        rig.compose.selectStyle(.formal)
        rig.scheduler.advance(by: .seconds(5))
        #expect(rig.composeProvider.requests.count == 1)
        #expect(rig.phase == .ready)
        #expect(rig.compose.session.outdatedTranslation == "Hold off.")
        #expect(rig.compose.footer.action == .translate && rig.compose.footer.status == .none)
        rig.pressReturn()
        #expect(rig.composeProvider.requests.map(\.style) == [.natural, .formal])
    }

    @Test("F02: the next edit of a restored draft uses the new style and is copied as usual")
    func styleForTheNextText() async {
        await reach(.copied)
        rig.close()
        rig.open()
        rig.compose.selectStyle(.academic)
        rig.edit("换一句新的")
        #expect(rig.composeProvider.requests.last?.style == .academic)
        await rig.succeed("Another one.")
        #expect(rig.pasteboard.writes.last == "Another one.")
    }

    @Test("F02: a draft that was only copied by hand counts as worked on")
    func styleSwitchAfterManualCopy() async {
        await reach(.copied)
        rig.close()
        rig.open()
        #expect(rig.copyTranslation())
        let requests = rig.composeProvider.requests.count
        rig.compose.selectStyle(.formal)
        #expect(rig.composeProvider.requests.count == requests + 1)
        await rig.succeed("Formal.")
        #expect(rig.pasteboard.writes.last == "Formal.")
    }

    @Test("F02: the new style's result is not copied over something else, nor with a difference, and is not copied later", arguments: ["copied", "away", "held", "off"])
    func styleSwitchDoesNotCopy(_ reason: String) async {
        await reach(.copied)
        let writes = rig.pasteboard.writes
        rig.compose.selectStyle(.formal)
        switch reason {
        case "copied": rig.pasteboard.simulateExternalWrite()
        case "away": rig.blur()
        case "held": rig.verifier.review = TranslationReview(note: "Units changed. Please check.", pausesCopy: true)
        default: rig.compose.setAutoCopiesEnglish(false)
        }
        await rig.succeed("Formal.")
        rig.refocus()
        rig.scheduler.advance(by: .seconds(5))
        #expect(rig.compose.session.translation == "Formal.")
        #expect(rig.pasteboard.writes == writes)
        #expect(rig.compose.footer.action == .copy)
        #expect(rig.compose.footer.isActionProminent == (reason != "held"))
    }

    @Test("F02: a new style's result does not take the place of something copied after the last one")
    func styleSwitchAfterCopyElsewhere() async {
        await reach(.copied)
        rig.blur()
        rig.pasteboard.simulateExternalWrite("https://example.com")
        rig.refocus()
        rig.compose.selectStyle(.casual)
        await rig.succeed("Casual.")
        #expect(rig.pasteboard.content == "https://example.com")
        #expect(rig.compose.footer.action == .copy)
        // Return is a submission, a switch of the style is not.
        rig.edit(draft + "。")
        await rig.succeed("Again.")
        #expect(rig.pasteboard.content == "Again.")
    }

    @Test("Settings that changed without telling the session still invalidate what it started")
    func contextIsCompared() async {
        var context = RequestContext(model: SampleServices.model(for: .compose), style: .natural, styleRevision: 1)
        let session = TranslationSession(
            mode: .reading, provider: rig.composeProvider, scheduler: rig.scheduler,
            eligibility: { _ in .eligible }, requestContext: { context }
        )
        session.sourceDidChange("一", cause: .edit)
        context.styleRevision = 2
        rig.pause()
        #expect(rig.composeProvider.requests.isEmpty)

        session.sourceDidChange("二", cause: .paste)
        context.styleRevision = 3
        rig.composeProvider.send("Two.")
        rig.composeProvider.finish()
        await settle()
        #expect(session.translation.isEmpty)
        #expect(session.completedResultID == nil)
    }
}
