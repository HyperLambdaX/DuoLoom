import AppKit
import Testing
@testable import DuoLoom

/// The part of the compose panel below the divider, in the real panel but without showing it.
@Suite("Compose panel: room for the translation and its errors (SPEC §2.1)")
struct ComposeTranslationAreaTests {
    private let provider = ScriptedProvider()
    private let scheduler = ManualScheduler()
    private let pasteboard = FakePasteboard()
    private let editorPasteboard = NSPasteboard.withUniqueName()
    private let services = makeServices()
    private let model: ComposeModel
    private let compose: ComposePanelController
    private let draft = "先别合并这个 PR"

    init() {
        let preferences = Preferences(defaults: makeDefaults())
        let model = ComposeModel(
            preferences: preferences, pasteboard: pasteboard, services: services, provider: provider, scheduler: scheduler
        )
        services.onChange = { [weak model] _ in model?.modelDidChange() }
        self.model = model
        compose = ComposePanelController(
            model: model, services: services, preferences: preferences, activation: AppActivation(),
            privatePasteboard: editorPasteboard,
            openReading: {}, openSettings: { _ in }
        )
        model.isOperationTarget = { true }
        model.panelDidOpen(sourceApp: nil)
        compose.relayout()
    }

    private let noRange = NSRange(location: NSNotFound, length: 0)
    private var height: CGFloat { compose.panel.frame.height }

    private func view<View: NSView>(_ type: View.Type) throws -> View {
        func find(in view: NSView) -> View? {
            (view as? View) ?? view.subviews.lazy.compactMap(find).first
        }
        return try #require(compose.panel.contentView.flatMap(find))
    }

    private func lines(_ count: Int) -> String {
        Array(repeating: "Line", count: count).joined(separator: "\n")
    }

    private func submit(_ text: String) {
        compose.sourceView.replaceAllText(with: text, cause: .edit)
        pressReturn()
    }

    private func pressReturn() {
        #expect(!model.performReturn().collapses)
        #expect(model.session.isInFlight)
    }

    private func complete(_ text: String) async {
        provider.send(text)
        provider.finish()
        await eventually { !model.session.isInFlight }
        await settle()
    }

    /// Height of the panel with one line of draft and `count` lines of translation.
    private func measured(_ count: Int) async -> CGFloat {
        submit(draft + String(repeating: "。", count: count))
        await complete(lines(count))
        return height
    }

    private func appendEdit(_ text: String) {
        let end = (compose.sourceView.string as NSString).length
        compose.sourceView.setSelectedRange(NSRange(location: end, length: 0))
        compose.sourceView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func deleteTrailing(_ utf16Length: Int) {
        let end = (compose.sourceView.string as NSString).length
        compose.sourceView.setSelectedRange(NSRange(location: max(0, end - utf16Length), length: min(utf16Length, end)))
        compose.sourceView.delete(nil)
    }

    @Test("U02: edits and a paste into the draft, Return, another style and ⌘Return keep the height until the next translation is complete", arguments: [1, 5])
    func keepsHeight(_ count: Int) async throws {
        defer { editorPasteboard.releaseGlobally() }
        let empty = height
        let three = await measured(3), seven = await measured(7), before = await measured(count)
        #expect(empty < before && three < seven)
        let top = compose.panel.frame.maxY

        // Two partial edits and a paste. The old translation stays, in grey.
        for suffix in ["吧", "！"] {
            appendEdit(suffix)
            #expect(height == before)
            await settle()
            #expect(height == before)
        }
        editorPasteboard.clearContents()
        editorPasteboard.setString("再看下", forType: .string)
        let end = (compose.sourceView.string as NSString).length
        compose.sourceView.setSelectedRange(NSRange(location: end, length: 0))
        compose.sourceView.paste(nil)
        await settle()
        #expect(height == before)
        #expect(compose.outputView.string == lines(count) && compose.outputView.isOutdated)
        #expect(try view(TranslationPlaceholderView.self).isHidden)

        pressReturn()
        #expect(height == before)
        await settle()
        #expect(height == before)
        #expect(compose.outputView.string.isEmpty)
        #expect(try !view(TranslationPlaceholderView.self).isHidden)

        // Another style starts again.
        model.selectStyle(.formal)
        #expect(height == before)
        await settle()
        #expect(height == before)
        provider.send("Line")
        #expect(await eventually { model.session.phase == .streaming })
        await settle()
        #expect(height == before)
        #expect(try view(TranslationPlaceholderView.self).isHidden)
        provider.finish()
        await eventually { model.session.phase == .completed }
        await settle()
        #expect(height <= before)
        model.performCommandReturn()
        await settle()
        let single = height

        // The end decides: three lines, then a next one that grows to seven.
        await complete(lines(3))
        #expect(height == three)
        model.performCommandReturn()
        await settle()
        #expect(height == three && single <= three)
        provider.send(lines(7))
        #expect(await eventually { height == seven })
        provider.finish()
        await eventually { model.session.phase == .completed }
        await settle()
        #expect(height == seven)
        #expect(compose.panel.frame.maxY == top)
    }

    @Test("Replacing the whole recalled long draft with a short text drops the old height immediately", arguments: ["typing", "pinyin", "paste"])
    func replacingWholeDraftResetsHeight(_ method: String) async throws {
        defer { editorPasteboard.releaseGlobally() }
        // Measure the compact 1-line heights for "你好".
        compose.sourceView.replaceAllText(with: "你好", cause: .edit)
        await settle()
        let compactShort = height
        pressReturn()
        await complete("Hello.")
        let oneLineShort = height

        // Translate a long 6-line draft into an 8-line English translation.
        let longDraft = Array(repeating: "请先检查导入模块是否存在内存泄漏并补充复现步骤。", count: 6).joined(separator: "\n")
        submit(longDraft)
        await complete(lines(8))
        let tall = height
        #expect(tall > oneLineShort + 150)

        // End the round and reopen as the user does with ⌃⌥A (recalled draft is selected).
        model.panelDidClose()
        model.panelDidOpen(sourceApp: nil)
        compose.sourceView.selectAll(nil)

        switch method {
        case "typing":
            compose.sourceView.insertText("你好", replacementRange: NSRange(location: NSNotFound, length: 0))
        case "pinyin":
            let noRange = NSRange(location: NSNotFound, length: 0)
            compose.sourceView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: noRange)
            compose.sourceView.insertText("你好", replacementRange: noRange)
        default:
            editorPasteboard.clearContents()
            editorPasteboard.setString("你好", forType: .string)
            compose.sourceView.paste(nil)
        }
        await settle()
        #expect(height == compactShort)
        #expect(compose.outputView.string.isEmpty)
        pressReturn()

        // Requesting and streaming stay at one line instead of stretching to the old 8-line height.
        await settle()
        #expect(model.session.phase == .requesting)
        #expect(height == oneLineShort)
        #expect(try !view(TranslationPlaceholderView.self).isHidden)
        provider.send("Hello.")
        #expect(await eventually { model.session.phase == .streaming })
        await settle()
        #expect(height == oneLineShort)
        provider.finish()
        #expect(await eventually { model.session.phase == .completed })
        await settle()
        #expect(height == oneLineShort)
    }

    @Test("Cancelling Pinyin over a selected long draft restores both the text and its full height")
    func cancelPinyinOverSelectedDraftKeepsHeight() async {
        defer { editorPasteboard.releaseGlobally() }
        let longDraft = Array(repeating: "请先检查导入模块是否存在内存泄漏并补充复现步骤。", count: 6).joined(separator: "\n")
        submit(longDraft)
        await complete(lines(8))
        let tall = height

        compose.sourceView.selectAll(nil)
        let noRange = NSRange(location: NSNotFound, length: 0)
        compose.sourceView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: noRange)
        compose.sourceView.setMarkedText("", selectedRange: NSRange(), replacementRange: noRange)
        await settle()
        #expect(compose.sourceView.string == longDraft)
        #expect(height == tall)
        #expect(model.session.phase == .completed)
    }

    @Test("P1-02: a sharp deletion narrows the room for the next translation, the same in one step as in two")
    func largeManualDeletionNarrowsHeldHeight() async throws {
        defer { editorPasteboard.releaseGlobally() }
        submit("你好")
        await complete("Hello.")
        let oneLineShort = height

        let row = "请先检查导入模块是否存在内存泄漏并补充复现步骤。"
        let longDraft = (["你好"] + Array(repeating: row, count: 5)).joined(separator: "\n")
        let output = try #require(compose.outputView.enclosingScrollView)
        var narrowed: [CGFloat] = []
        for steps in [[5], [1, 4]] {
            submit(longDraft)
            await complete(lines(8))
            let full = output.frame.height
            for count in steps {
                deleteTrailing((row.utf16.count + 1) * count)
                await settle()
                // The old translation is still there to compare with.
                #expect(output.frame.height == full)
                #expect(compose.outputView.isOutdated)
            }
            #expect(compose.sourceView.string == "你好")
            pressReturn()
            await settle()
            #expect(output.frame.height < full - 100)
            narrowed.append(output.frame.height)
            await complete("Hello.")
            #expect(height == oneLineShort)
        }
        #expect(narrowed[0] == narrowed[1])

        // One line less is no reason to narrow it.
        submit(longDraft)
        await complete(lines(8))
        let full = output.frame.height
        deleteTrailing(row.utf16.count + 1)
        pressReturn()
        await settle()
        #expect(output.frame.height == full)
    }

    @Test("P1-02 edge cases: uncommitted Pinyin over a selected draft keeps height; style switch keeps streamed growth; deleting two lines from three keeps height")
    func heldHeightEdgeCases() async throws {
        defer { editorPasteboard.releaseGlobally() }
        let row = "请先检查导入模块是否存在内存泄漏并补充复现步骤。"
        let longDraft = (["你好"] + Array(repeating: row, count: 5)).joined(separator: "\n")
        submit(longDraft)
        await complete(lines(8))
        let outputScroll = try #require(compose.outputView.enclosingScrollView)
        let fullTranslationHeight = outputScroll.frame.height

        // Edge case 1: the draft waits for Return, select all and start Pinyin without committing -> translation area stays full height.
        appendEdit("吧")
        await settle()
        #expect(outputScroll.frame.height == fullTranslationHeight)
        compose.sourceView.selectAll(nil)
        let noRange = NSRange(location: NSNotFound, length: 0)
        compose.sourceView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: noRange)
        await settle()
        #expect(model.session.isComposing)
        #expect(outputScroll.frame.height == fullTranslationHeight)
        // Cancelling restores the waiting draft without having shrunk.
        compose.sourceView.setMarkedText("", selectedRange: NSRange(), replacementRange: noRange)
        await settle()

        #expect(compose.outputView.string == lines(8) && compose.outputView.isOutdated)

        // Edge case 2: sharply delete to 1 line, stream 4 lines of translation, then switch style -> keeps the 4-line height.
        submit(longDraft)
        await complete(lines(8))
        let trailingFive = (compose.sourceView.string as NSString).length - ("你好" as NSString).length
        deleteTrailing(trailingFive)
        pressReturn()
        await settle()
        let narrowedHeight = outputScroll.frame.height
        #expect(narrowedHeight < fullTranslationHeight - 80)

        provider.send(lines(4))
        #expect(await eventually { model.session.phase == .streaming })
        await settle()
        let streamedFourLines = outputScroll.frame.height
        #expect(streamedFourLines > narrowedHeight)

        model.selectStyle(.formal)
        await settle()
        #expect(outputScroll.frame.height == streamedFourLines)

        // Edge case 3: 3-line draft with 8-line translation -> deleting 2 lines sequentially keeps full translation height.
        let threeLineDraft = (["你好"] + Array(repeating: row, count: 2)).joined(separator: "\n")
        submit(threeLineDraft)
        await complete(lines(8))
        let threeLineTranslationHeight = outputScroll.frame.height
        deleteTrailing(row.utf16.count + 1)
        await settle()
        #expect(outputScroll.frame.height == threeLineTranslationHeight)
        deleteTrailing(row.utf16.count + 1)
        await settle()
        #expect(compose.sourceView.string == "你好")
        pressReturn()
        await settle()
        #expect(outputScroll.frame.height == threeLineTranslationHeight)
    }

    @Test("P2-02: cancelling Pinyin after partial streaming text arrived keeps the held height without reviving the request")
    func cancelPinyinWithPartialTranslationKeepsHeldHeight() async throws {
        defer { editorPasteboard.releaseGlobally() }
        submit(draft)
        await complete(lines(8))
        let outputScroll = try #require(compose.outputView.enclosingScrollView)
        let fullHeight = outputScroll.frame.height

        // Explicit retranslate -> first line streams in -> height stays at 8 lines.
        model.performCommandReturn()
        await settle()
        provider.send("First line.")
        #expect(await eventually { model.session.phase == .streaming })
        await settle()
        #expect(outputScroll.frame.height == fullHeight)
        let startedBefore = model.session.startedRequestCount

        // Select all and start Pinyin, then cancel with Esc -> draft & partial line stay, height stays at 8 lines.
        compose.sourceView.selectAll(nil)
        let noRange = NSRange(location: NSNotFound, length: 0)
        compose.sourceView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: noRange)
        await settle()
        #expect(model.session.isComposing)
        #expect(outputScroll.frame.height == fullHeight)

        compose.sourceView.setMarkedText("", selectedRange: NSRange(), replacementRange: noRange)
        await settle()
        #expect(!model.session.isComposing)
        #expect(compose.sourceView.string == draft)
        #expect(compose.outputView.string == "First line.")
        #expect(model.session.phase == .stopped)
        #expect(model.session.startedRequestCount == startedBefore)
        #expect(outputScroll.frame.height == fullHeight)

        // Switching the model still gives up the held height as required by SPEC §2.1.
        services.select(SampleServices.otherModel, for: .compose)
        #expect(await eventually { outputScroll.isHidden })
    }

    @Test("P2-01: dismissing or hiding the panel drops the held height for partial text, while completed translations keep theirs")
    func suspendDropsHeldHeightForPartialTranslation() async throws {
        defer { editorPasteboard.releaseGlobally() }
        submit(draft)
        await complete("First line.")
        let outputScroll = try #require(compose.outputView.enclosingScrollView)
        let oneLineHeight = outputScroll.frame.height

        // Complete 8-line translation -> dismiss & reopen keeps the 8-line completed height.
        submit(draft)
        await complete(lines(8))
        let fullHeight = outputScroll.frame.height
        #expect(fullHeight > oneLineHeight + 120)

        model.panelDidClose()
        await settle()
        model.panelDidOpen(sourceApp: nil)
        await settle()
        #expect(outputScroll.frame.height == fullHeight)

        // Retranslate -> first line arrives -> explicit close drops held height to 1 line.
        model.performCommandReturn()
        await settle()
        provider.send("First line.")
        #expect(await eventually { model.session.phase == .streaming })
        await settle()
        #expect(outputScroll.frame.height == fullHeight)

        model.panelDidClose()
        await settle()
        model.panelDidOpen(sourceApp: nil)
        await settle()
        #expect(model.session.phase == .stopped)
        #expect(compose.outputView.string == "First line.")
        #expect(outputScroll.frame.height == oneLineHeight)

        // Same when the system implicitly hides the app during streaming.
        submit(draft)
        await complete(lines(8))
        model.performCommandReturn()
        await settle()
        provider.send("First line.")
        #expect(await eventually { model.session.phase == .streaming })
        await settle()
        model.panelDidHideImplicitly()
        await settle()
        #expect(outputScroll.frame.height == oneLineHeight)

        // Cancelling Pinyin holds the height, and subsequently closing the panel drops it to 1 line.
        submit(draft)
        await complete(lines(8))
        model.performCommandReturn()
        await settle()
        provider.send("First line.")
        #expect(await eventually { model.session.phase == .streaming })
        compose.sourceView.selectAll(nil)
        let noRange = NSRange(location: NSNotFound, length: 0)
        compose.sourceView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: noRange)
        await settle()
        compose.sourceView.setMarkedText("", selectedRange: NSRange(), replacementRange: noRange)
        await settle()
        #expect(outputScroll.frame.height == fullHeight)

        model.panelDidClose()
        await settle()
        model.panelDidOpen(sourceApp: nil)
        await settle()
        #expect(outputScroll.frame.height == oneLineHeight)
    }

    @Test("U02: a blank prefix keeps the placeholder and its height until visible text arrives", arguments: [0, 3])
    func leadingWhitespaceKeepsPlaceholder(_ previousLines: Int) async throws {
        defer { editorPasteboard.releaseGlobally() }
        let placeholder = try view(TranslationPlaceholderView.self)
        submit(draft)
        if previousLines > 0 {
            await complete(lines(previousLines))
            model.performCommandReturn()
        }
        try #require(await eventually { !placeholder.isHidden })
        let waitingHeight = height
        var prefix = ""
        for chunk in ["\r\n\r\n", "\n\n\n", "\t  "] {
            prefix += chunk
            provider.send(chunk)
            try #require(await eventually { model.session.translation == prefix })
            await settle()
            #expect(!placeholder.isHidden)
            #expect(height == waitingHeight)
            #expect(compose.outputView.string.isEmpty)
        }

        provider.send("indented")
        try #require(await eventually { placeholder.isHidden })
        #expect(height > waitingHeight)
        #expect(compose.outputView.string == prefix + "indented")
        await complete("  ")
        #expect(model.session.hasCompleteResult)
        #expect(compose.outputView.string == prefix + "indented  ")
    }

    @Test("U02: stopped or failed blank streams leave no selectable whitespace or placeholder", arguments: [false, true])
    func blankStreamEnds(_ fails: Bool) async throws {
        defer { editorPasteboard.releaseGlobally() }
        let placeholder = try view(TranslationPlaceholderView.self)
        let output = try #require(compose.outputView.enclosingScrollView)
        submit(draft)
        provider.send("\n\n\n\n\n")
        try #require(await eventually { model.session.phase == .streaming && !placeholder.isHidden })
        if fails {
            let note = try view(TranslationNoteView.self)
            provider.finish()
            #expect(await eventually { model.failure != nil && !note.isHidden })
        } else {
            _ = model.performPrimaryAction(.stop)
            #expect(model.footer.status == .info("Stopped"))
        }
        #expect(await eventually { placeholder.isHidden && output.isHidden })
        #expect(compose.outputView.string.isEmpty)
        #expect(pasteboard.writes.isEmpty)
    }

    @Test("P3-01: a whitespace-only streaming chunk does not keep the held height after cancelling Pinyin, while live streaming preserves leading spaces")
    func whitespaceOnlyPartialChunkDoesNotHoldHeightAfterPinyinCancel() async throws {
        defer { editorPasteboard.releaseGlobally() }
        let empty = height
        submit(draft)
        await complete(lines(8))
        let outputScroll = try #require(compose.outputView.enclosingScrollView)
        let fullHeight = outputScroll.frame.height

        // Only a space arrives -> start and cancel Pinyin -> bottom bar says Stopped and translation area closes.
        model.performCommandReturn()
        await settle()
        provider.send(" ")
        #expect(await eventually { model.session.phase == .streaming })
        compose.sourceView.selectAll(nil)
        let noRange = NSRange(location: NSNotFound, length: 0)
        compose.sourceView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: noRange)
        await settle()
        #expect(outputScroll.frame.height == fullHeight)

        compose.sourceView.setMarkedText("", selectedRange: NSRange(), replacementRange: noRange)
        await settle()
        #expect(model.footer.status == .info("Stopped"))
        #expect(outputScroll.isHidden)
        #expect(height == empty)

        // During normal streaming, leading whitespace stays intact in the translation text.
        model.performCommandReturn()
        await settle()
        provider.send("  ")
        provider.send("indented")
        provider.finish()
        #expect(await eventually { model.session.phase == .completed })
        #expect(compose.outputView.string == "  indented")
    }

    @Test("U02: starting to type Pinyin during a request keeps the height; committing or cancelling it with nothing to show gives it up")
    func composition() async {
        defer { editorPasteboard.releaseGlobally() }
        let empty = height, before = await measured(5)
        appendEdit("吧")
        pressReturn()
        await settle()
        let editor = compose.sourceView
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        func mark(_ text: String) {
            editor.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        for text in ["h", "ha", "hao"] {
            mark(text)
            await settle()
            #expect(model.session.isComposing)
            #expect(height == before)
        }
        editor.insertText("好", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
        #expect(model.session.phase == .ready)
        #expect(height == empty)

        pressReturn()
        await settle()
        let requested = height
        #expect(requested > empty)
        mark("n")
        await settle()
        #expect(height == requested)
        mark("")
        #expect(await eventually { height == empty })
        #expect(!model.session.isComposing)
    }

    @Test("U02: without a translation to wait for the area closes", arguments: ["clear", "english", "model", "stop"])
    func givesUpHeight(_ reason: String) async {
        defer { editorPasteboard.releaseGlobally() }
        let empty = height, before = await measured(5)
        #expect(before > empty)
        switch reason {
        case "clear": compose.sourceView.replaceAllText(with: "", cause: .edit)
        case "english": compose.sourceView.replaceAllText(with: "Can we fix it?", cause: .edit)
        case "model": services.select(SampleServices.otherModel, for: .compose)
        default:
            appendEdit("吧")
            pressReturn()
            await settle()
            #expect(height == before)
            _ = model.performPrimaryAction(.stop)
        }
        #expect(await eventually { height == empty })
    }

    @Test("U02: the first translation gets one line as soon as it is requested")
    func firstRequest() async throws {
        let empty = height, one = await measured(1)
        compose.clearContent()
        #expect(height == empty)
        submit(draft)
        #expect(await eventually { height == one })
        #expect(try !view(TranslationPlaceholderView.self).isHidden)
    }

    @Test("U02: the placeholder has one bar for every line it keeps", arguments: [1, 3, 5, 8])
    func placeholderBars(_ count: Int) async throws {
        defer { editorPasteboard.releaseGlobally() }
        _ = await measured(count)
        let placeholder = try view(TranslationPlaceholderView.self)
        model.performCommandReturn()
        #expect(await eventually { !placeholder.isHidden })
        #expect(placeholder.barCount == count)
    }

    @Test("U02: an explanation leaves no room behind; only the text that had arrived does, for another try of the same draft", arguments: [0, 3], [false, true])
    func roomAfterFailure(_ partial: Int, triesAgain: Bool) async throws {
        defer { editorPasteboard.releaseGlobally() }
        let empty = height, one = await measured(1), three = await measured(3)
        submit(draft)
        if partial > 0 { provider.send(lines(partial)) }
        provider.fail(TranslationFailure.settings(String(repeating: "The service explained at length why it refused. ", count: 8)))
        let note = try view(TranslationNoteView.self)
        try #require(await eventually { !note.isHidden })
        await settle()
        #expect(height > (partial > 0 ? three : one) + 40)

        // A piece of a translation is nothing to compare a new version with.
        if !triesAgain {
            appendEdit("吧")
            #expect(height == empty)
            await settle()
            #expect(height == empty)
        }
        pressReturn()
        await settle()
        #expect(model.session.phase == .requesting)
        #expect(height == (partial > 0 && triesAgain ? three : one))
    }

    @Test("U02: after undoing a large deletion the next translation gets the whole room again", arguments: [false, true])
    func undoLargeDeletion(afterSmallDeletion: Bool) async throws {
        defer { editorPasteboard.releaseGlobally() }
        let row = "请先检查导入模块是否存在内存泄漏并补充复现步骤。"
        submit(Array(repeating: row, count: 8).joined(separator: "\n"))
        await complete(lines(8))
        let tall = height, source = compose.sourceView
        let full = try #require(compose.outputView.enclosingScrollView).frame.height
        if afterSmallDeletion { deleteTrailing(row.utf16.count + 1) }
        let text = source.string
        await settle()

        let undoManager = try #require(source.undoManager)
        while undoManager.groupingLevel > 0 { undoManager.endUndoGrouping() }
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        deleteTrailing(text.utf16.count - row.utf16.count)
        undoManager.endUndoGrouping()
        await settle()
        #expect(source.string == row)
        let sourceShrank = try #require(source.enclosingScrollView).frame.height

        undoManager.undo()
        await settle()
        #expect(source.string == text)
        #expect(try #require(source.enclosingScrollView).frame.height > sourceShrank)
        #expect(model.session.phase == .ready)
        pressReturn()
        await settle()
        #expect(try #require(compose.outputView.enclosingScrollView).frame.height == full)
        if !afterSmallDeletion { #expect(height == tall) }
    }

    @Test("I02, U02: undoing or redoing the replacement of a whole draft withdraws the translation of the other one and its room; undoing a part keeps it grey", arguments: ["typed", "pasted", "composed"])
    func undoReplacedDraft(_ way: String) async throws {
        defer { editorPasteboard.releaseGlobally() }
        let empty = height, source = compose.sourceView, output = compose.outputView
        let one = await measured(1), first = source.string
        let undoManager = try #require(source.undoManager)
        while undoManager.groupingLevel > 0 { undoManager.endUndoGrouping() }
        undoManager.groupsByEvent = false
        func edit(_ change: () -> Void) {
            source.breakUndoCoalescing()
            undoManager.beginUndoGrouping()
            change()
            undoManager.endUndoGrouping()
        }
        edit {
            source.selectAll(nil)
            switch way {
            case "pasted":
                editorPasteboard.clearContents()
                editorPasteboard.setString("另一篇", forType: .string)
                source.paste(nil)
            case "composed":
                source.setMarkedText("ling", selectedRange: NSRange(location: 4, length: 0), replacementRange: noRange)
                source.insertText("另一篇", replacementRange: noRange)
            default: source.insertText("另一篇", replacementRange: noRange)
            }
        }
        #expect(source.string == "另一篇")
        pressReturn()
        await complete(lines(6))
        edit { appendEdit("吧") }
        #expect(output.isOutdated)
        undoManager.undo()
        #expect(source.string == "另一篇" && output.isOutdated && output.string == lines(6))

        undoManager.undo()
        #expect(source.string == first)
        #expect(output.string.isEmpty && model.session.outdatedTranslation.isEmpty)
        #expect(height == empty)
        pressReturn()
        await settle()
        #expect(height == one)
        await complete(lines(4))

        undoManager.redo()
        #expect(source.string == "另一篇" && output.string.isEmpty)
        #expect(height == empty)
    }

    @Test("§3.2: undoing a paste of the same text withdraws the result, or the request that still runs, and Return sends the draft again", arguments: [false, true])
    func undoPasteOfTheSameText(whileRunning: Bool) async throws {
        defer { editorPasteboard.releaseGlobally() }
        submit(draft)
        await complete("One.")
        let source = compose.sourceView
        let undoManager = try #require(source.undoManager)
        while undoManager.groupingLevel > 0 { undoManager.endUndoGrouping() }
        undoManager.groupsByEvent = false
        editorPasteboard.clearContents()
        editorPasteboard.setString(draft, forType: .string)
        source.breakUndoCoalescing()
        undoManager.beginUndoGrouping()
        source.selectAll(nil)
        source.paste(nil)
        undoManager.endUndoGrouping()
        pressReturn()
        if !whileRunning { await complete("Two.") }
        let writes = pasteboard.writes

        undoManager.undo()
        #expect(source.string == draft)
        #expect(model.session.phase == .ready && !model.hasCurrentReceipt)
        #expect(compose.outputView.string.isEmpty)
        provider.send("Late.")
        provider.finish()
        await settle()
        #expect(model.session.phase == .ready && compose.outputView.string.isEmpty)
        #expect(pasteboard.writes == writes)
        pressReturn()
    }

    @Test("I02: the outdated translation is grey, readable and named, and only its parts can be copied")
    func outdatedLook() async throws {
        defer { editorPasteboard.releaseGlobally() }
        let output = compose.outputView
        func color(at index: Int) -> NSColor? { output.textStorage?.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor }
        submit(draft)
        await complete("Run `swift test` first.")
        #expect(color(at: 0) == .labelColor)
        #expect(output.accessibilityLabel() == "English Translation")

        output.setSelectedRange(NSRange(location: 4, length: 12))
        appendEdit("，先跑测试")
        await settle()
        #expect(output.string == "Run `swift test` first.")
        #expect(output.selectedRange() == NSRange(location: 4, length: 12))
        for index in [0, 6, 20] { #expect(color(at: index) == .outdatedText) }
        #expect(output.accessibilityLabel() == "Previous Translation")
        #expect(!model.copyTranslation())
        output.copy(nil)
        #expect(editorPasteboard.string(forType: .string) == "`swift test`")

        // Readable on the panel and on the background of code, in both appearances (SPEC §2.6).
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                let surface = NSColor.composeSheetOpaque.usingColorSpace(.sRGB)!
                let code = NSColor.codeBackground.usingColorSpace(.sRGB)!
                let behindCode = surface.blended(withFraction: code.alphaComponent, of: code.withAlphaComponent(1))!
                for background in [surface, behindCode] {
                    #expect(NSColor.outdatedText.contrast(with: background) >= 4.5, "\(name.rawValue)")
                }
                #expect(NSColor.outdatedText.contrast(with: surface) < NSColor.quietText.contrast(with: surface))
            }
        }

        pressReturn()
        provider.send("Next.")
        #expect(await eventually { output.string == "Next." })
        #expect(color(at: 0) == .labelColor)
        #expect(output.accessibilityLabel() == "English Translation")
    }

    @Test("U02: 60% of the screen is the limit, also for a height that is kept")
    func limit() async throws {
        let screen = try #require((compose.panel.screen ?? NSScreen.main)?.visibleFrame)
        let limit = floor(screen.height * ComposeMetrics.maximumHeightFraction)
        submit(draft)
        await complete(lines(200))
        #expect(height == limit)
        let output = try #require(compose.outputView.enclosingScrollView)
        #expect(output.layer?.mask != nil)
        compose.outputView.scrollToEndOfDocument(nil)
        #expect(output.layer?.mask == nil)
        compose.sourceView.replaceAllText(with: lines(200) + "好", cause: .edit)
        #expect(height == limit)
        await settle()
        #expect(height == limit)
    }

    @Test("U02: at the limit too, the room of the old translation stays while the draft gets shorter or longer, and when it is submitted", arguments: ["delete a line", "compose over a line", "add a line"])
    func editAtTheLimit(_ way: String) async throws {
        defer { editorPasteboard.releaseGlobally() }
        let output = try #require(compose.outputView.enclosingScrollView), source = compose.sourceView
        submit("请先检查导入模块\n再补充复现步骤")
        await complete(lines(200))
        let room = output.frame.height, tall = height, top = compose.panel.frame.maxY
        let sourceHeight = source.contentHeight
        switch way {
        case "delete a line": deleteTrailing(8)
        case "compose over a line":
            source.setSelectedRange(NSRange(location: 8, length: 8))
            source.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange)
            await settle()
            #expect(output.frame.height == room)
            source.setMarkedText("", selectedRange: NSRange(), replacementRange: noRange)
            await settle()
            #expect(output.frame.height == room && height == tall && !compose.outputView.isOutdated)
            source.setSelectedRange(NSRange(location: 8, length: 8))
            source.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange)
            source.insertText("好", replacementRange: noRange)
        default: appendEdit("\n尽快")
        }
        await settle()
        // Another line of the draft can only come out of the room of the translation.
        let expected = room - max(0, source.contentHeight - sourceHeight)
        #expect(compose.outputView.isOutdated)
        #expect(output.frame.height == expected)
        #expect((height < tall) == (source.contentHeight < sourceHeight))
        let grey = height

        pressReturn()
        await settle()
        #expect(output.frame.height == expected && height == grey)
        #expect(compose.panel.frame.maxY == top)
        await complete(lines(200))
        #expect(height == tall)
    }

    /// What a click at a point of the panel reaches, from the bottom left.
    private func target(_ x: CGFloat, fromTop y: CGFloat) -> NSView? {
        compose.panel.contentView?.hitTest(NSPoint(x: x, y: height - y))
    }

    @Test("U01: blank places of the bars move the panel; on glass, the texts and the edge they do not get in the way")
    func dragAreas() async throws {
        submit(draft)
        await complete(lines(1))
        compose.panel.contentView?.layoutSubtreeIfNeeded()
        await settle()
        let bar = ComposeMetrics.topBarHeight / 2, foot = height - ComposeMetrics.bottomBarHeight / 2
        for (x, y) in [(120, bar), (150, bar), (8, bar), (200, foot), (260, foot)] as [(CGFloat, CGFloat)] {
            #expect(target(x, fromTop: y) is WindowDragArea.DragView, "\(x), \(y): \(String(describing: target(x, fromTop: y)))")
        }
        // Open Reader, style, model, pin, settings, copy again and the main button.
        for (x, y) in [(84, bar), (235, bar), (355, bar), (459, bar), (489, bar), (387, foot), (455, foot)] as [(CGFloat, CGFloat)] {
            let view = target(x, fromTop: y)
            #expect(view != nil && !(view is WindowDragArea.DragView), "\(x), \(y): \(String(describing: view))")
        }
        #expect(target(60, fromTop: ComposeMetrics.topBarHeight + 15) === compose.sourceView)
        let output = try #require(compose.outputView.enclosingScrollView)
        #expect(target(60, fromTop: output.frame.midY) === compose.outputView)
    }

    @Test("U03: a failure is explained in the translation area and is no part of the translation", arguments: ["", "Hold off"])
    func failure(_ partial: String) async throws {
        submit(draft)
        if !partial.isEmpty { provider.send(partial) }
        let reason = "macOS did not allow reading the key. Allow it, or enter the key again."
        provider.fail(TranslationFailure.settings(reason))
        await eventually { !model.session.isInFlight }
        await settle()
        let note = try view(TranslationNoteView.self)
        #expect(!note.isHidden)
        #expect(note.text == (partial.isEmpty ? "" : "Translation incomplete. ") + reason)
        #expect(note.frame.height >= note.height(forWidth: note.frame.width))
        #expect(compose.outputView.string == partial)
        #expect(compose.outputView.enclosingScrollView?.isHidden == partial.isEmpty)
        #expect(model.footer.status == .none)
        #expect(model.footer.showsSettingsButton)

        #expect(!model.copyTranslation())
        #expect(pasteboard.writes.isEmpty)
        compose.outputView.selectAll(nil)
        #expect(compose.outputView.selectedRange().length == partial.utf16.count)

        // Trying again takes the explanation away.
        model.performCommandReturn()
        #expect(await eventually { note.isHidden })
    }
}
