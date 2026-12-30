import AppKit
import Carbon.HIToolbox
import Observation
import Testing
@testable import DuoLoom

/// The editing commands of both windows, from the real text views and controllers to the
/// session, with a private pasteboard shared by the views and the models as in the app. The
/// windows are never shown.
@Suite("Editor commands and the clipboard")
struct EditorCommandTests {
    private struct OffscreenActivation: ReadingWindowActivating {
        func bringForward(_ window: NSWindow) {}
        func regularWindowWillClose(_ closing: NSWindow) {}
    }

    private let composeProvider = ScriptedProvider()
    private let readingProvider = ScriptedProvider()
    private let scheduler = ManualScheduler()
    private let pasteboard = NSPasteboard(name: NSPasteboard.Name("duoloom.unit.\(UUID().uuidString)"))
    private let source = FakeSourceApp()
    private let compose: ComposePanelController
    private let reading: ReadingWindowController

    init() {
        let preferences = Preferences(defaults: makeDefaults())
        let services = makeServices()
        let activation = AppActivation()
        let client = SystemPasteboard(pasteboard)
        let composeModel = ComposeModel(
            preferences: preferences, pasteboard: client, services: services,
            provider: composeProvider, verifier: TechnicalVerifier(), scheduler: scheduler
        )
        let readingModel = ReadingModel(
            pasteboard: client, services: services, provider: readingProvider, verifier: TechnicalVerifier(), scheduler: scheduler
        )
        compose = ComposePanelController(
            model: composeModel, services: services, preferences: preferences, activation: activation,
            privatePasteboard: pasteboard, openReading: {}, openSettings: { _ in }
        )
        reading = ReadingWindowController(
            model: readingModel, services: services, preferences: preferences, activation: OffscreenActivation(),
            privatePasteboard: pasteboard, openSettings: { _ in }
        )
        readingModel.onClipboardWrite = { [composeModel] in composeModel.recheckClipboard() }
        composeModel.isOperationTarget = { true }
        composeModel.panelDidOpen(sourceApp: source)
    }

    private var model: ComposeModel { compose.model }

    private func put(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func type(_ text: String) {
        compose.sourceView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// What system Pinyin does: marked letters first, then the committed characters.
    private func compose(_ letters: String, commit text: String) {
        compose.sourceView.setMarkedText(
            letters, selectedRange: NSRange(location: letters.count, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        type(text)
    }

    private func finishTranslation(_ text: String = "Hello world.") async {
        _ = model.performReturn()
        composeProvider.send(text)
        composeProvider.finish()
        await eventually { model.session.phase == .completed }
    }

    private func reopen() {
        model.panelDidClose()
        model.panelDidOpen(sourceApp: source)
        compose.sourceView.selectAll(nil)
    }

    // MARK: Paste (T03, T04)

    @Test("W01, W04: reopening keeps translation Copy on the Dock path and restores source Paste on explicit summon")
    func readingFocus() throws {
        reading.show()
        let window = reading.window, draft = reading.sourceView, output = reading.outputView
        draft.replaceAllText(with: "Hello world", cause: .edit)
        draft.setSelectedRange(NSRange(location: 6, length: 5))
        output.setText("你好世界")
        try #require(window.makeFirstResponder(output))
        output.setSelectedRange(NSRange(location: 2, length: 2))
        reading.show(keepingSelection: true)
        try #require(window.firstResponder === output)
        output.copy(nil)
        #expect(pasteboard.string(forType: .string) == "世界")
        put("again")
        let count = pasteboard.changeCount
        reading.show()
        try #require(window.firstResponder === draft)
        #expect(draft.selectedRange() == NSRange(location: 6, length: 5))
        #expect(pasteboard.changeCount == count)
        #expect(reading.model.session.startedRequestCount == 0)
        draft.paste(nil)
        #expect(draft.string == "Hello again")
        #expect(!window.isVisible)
    }

    @Test("T03: every paste command goes into the draft of the compose window and sends nothing until Return", arguments: [
        #selector(NSText.paste(_:)), #selector(NSTextView.pasteAsPlainText(_:)), #selector(NSTextView.pasteAsRichText(_:)),
    ])
    func pasteCommands(_ command: Selector) {
        type("请检查，谢谢")
        compose.sourceView.setSelectedRange(NSRange(location: 3, length: 0))
        put(" memory leak")
        compose.sourceView.tryToPerform(command, with: nil)
        scheduler.advance(by: .seconds(5))
        #expect(composeProvider.requests.isEmpty)
        #expect(!model.performReturn().collapses)
        #expect(composeProvider.requests.map(\.sourceText) == ["请检查 memory leak，谢谢"])
    }

    @Test("T03: every paste command submits the whole text of the reading window at once, and the pause never fires", arguments: [
        #selector(NSText.paste(_:)), #selector(NSTextView.pasteAsPlainText(_:)), #selector(NSTextView.pasteAsRichText(_:)),
    ])
    func readingPasteCommands(_ command: Selector) {
        reading.sourceView.insertText("Check, thanks", replacementRange: NSRange(location: NSNotFound, length: 0))
        reading.sourceView.setSelectedRange(NSRange(location: 5, length: 0))
        scheduler.advance(by: .milliseconds(450))
        put(" the leak")
        reading.sourceView.tryToPerform(command, with: nil)
        #expect(readingProvider.requests.map(\.sourceText) == ["Check the leak, thanks"])
        scheduler.advance(by: .seconds(2))
        #expect(readingProvider.requests.count == 1)
    }

    @Test("T04: in the reading window ⌘V replaces the selection, Paste & Translate the whole text; nothing usable keeps it")
    func readingPaste() {
        let view = reading.sourceView
        view.insertText("Hello world", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.setSelectedRange(NSRange(location: 6, length: 5))
        put("there")
        view.paste(nil)
        #expect(view.string == "Hello there")

        for text in [nil, "", "  \n"] {
            pasteboard.clearContents()
            if let text { pasteboard.setString(text, forType: .string) }
            reading.pasteAndTranslate()
            #expect(view.string == "Hello there")
        }
        pasteboard.clearContents()
        view.selectAll(nil)
        view.paste(nil)
        #expect(view.string == "Hello there")
        #expect(readingProvider.requests.map(\.sourceText) == ["Hello there"])

        put("A new text")
        reading.pasteAndTranslate()
        #expect(readingProvider.requests.map(\.sourceText) == ["Hello there", "A new text"])
    }

    @Test("T04: Paste & Translate during a composition ends it first, also when the clipboard holds the same letters", arguments: ["ni hao", "Other"])
    func readingPasteWhileComposing(_ text: String) {
        let view = reading.sourceView
        let session = reading.model.session
        view.insertText("Hello world", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.selectAll(nil)
        view.setMarkedText(
            "ni hao", selectedRange: NSRange(location: 6, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        put(text)
        reading.pasteAndTranslate()
        #expect(!view.hasMarkedText())
        #expect(!session.isComposing)
        #expect(view.string == text)
        #expect(session.sourceText == text)
        scheduler.advance(by: .seconds(2))
        #expect(readingProvider.requests.map(\.sourceText) == [text])
    }

    @Test("T04: Paste & Translate again with the same text sends one new request, with exactly the text in the editor", arguments: [
        "caf\u{E9}", "cafe\u{301}",
    ])
    func readingPasteSameText(_ text: String) {
        reading.sourceView.insertText("caf\u{E9}", replacementRange: NSRange(location: NSNotFound, length: 0))
        put(text)
        reading.pasteAndTranslate()
        reading.pasteAndTranslate()
        scheduler.advance(by: .seconds(2))
        // Strings that differ only in normalization compare equal, their scalars do not.
        let scalars = Array(text.unicodeScalars)
        #expect(Array(reading.sourceView.string.unicodeScalars) == scalars)
        #expect(readingProvider.requests.map { Array($0.sourceText.unicodeScalars) } == [scalars, scalars])
    }

    // MARK: The same text again (B01)

    @Test("B01: writing the same draft again over the old one is a new edit: it is translated and copied", arguments: ["pinyin", "typing", "paste"])
    func sameDraftAgain(_ way: String) async {
        type("继续")
        await finishTranslation("Continue.")
        #expect(model.clipboardWriteCount == 1)

        model.panelDidClose()
        put("继续")
        model.panelDidOpen(sourceApp: source)
        compose.sourceView.selectAll(nil)
        #expect(composeProvider.requests.count == 1)

        switch way {
        case "pinyin": compose("jixu", commit: "继续")
        case "typing": type("继续")
        default: compose.sourceView.paste(nil)
        }
        #expect(compose.sourceView.string == "继续")
        #expect(model.session.phase == .ready)
        await finishTranslation("Go on.")
        #expect(composeProvider.requests.count == 2)
        #expect(pasteboard.string(forType: .string) == "Go on.")
        #expect(model.clipboardWriteCount == 2)
    }

    @Test("Cancelling a composition over the draft, or an empty paste, is no edit")
    func noEdit() async {
        type("继续")
        await finishTranslation()
        reopen()
        compose("jixu", commit: "")
        pasteboard.clearContents()
        compose.sourceView.selectAll(nil)
        compose.sourceView.paste(nil)
        scheduler.advance(by: .seconds(2))
        #expect(compose.sourceView.string == "继续")
        #expect(composeProvider.requests.count == 1)
        #expect(model.session.phase == .completed)
    }

    // MARK: Copying a selection (C02, B03)

    @Test("C02: ⌘C copies just the selection and ends the copied state at once, even for the whole translation", arguments: [
        NSRange(location: 0, length: 5), NSRange(location: 0, length: 12),
    ])
    func copyFromTranslation(_ range: NSRange) async {
        type("你好，世界")
        await finishTranslation()
        #expect(model.footer.status == .success("Copied"))
        #expect(model.receipt != nil)

        compose.outputView.setSelectedRange(range)
        compose.outputView.copy(nil)
        #expect(pasteboard.string(forType: .string) == ("Hello world." as NSString).substring(with: range))
        #expect(pasteboard.data(forType: .rtf) == nil)
        #expect(model.receipt == nil)
        #expect(model.footer.action == .copy)

        compose.copyTranslation(nil)
        #expect(pasteboard.string(forType: .string) == "Hello world.")
        #expect(model.footer.status == .success("Copied"))
    }

    @Test("B03: copying or cutting in the draft, or copying in the reading window, ends the copied state and keeps the round", arguments: [
        "copy", "cut", "cut everything", "reading selection", "reading translation",
    ])
    func otherCopies(_ way: String) async {
        type("你好，世界")
        await finishTranslation()
        let roundID = model.round.id

        switch way {
        case "copy":
            compose.sourceView.setSelectedRange(NSRange(location: 0, length: 2))
            compose.sourceView.copy(nil)
        case "cut":
            compose.sourceView.setSelectedRange(NSRange(location: 0, length: 2))
            compose.sourceView.cut(nil)
            #expect(compose.sourceView.string == "，世界")
        case "cut everything":
            compose.sourceView.selectAll(nil)
            compose.sourceView.cut(nil)
            #expect(compose.sourceView.string.isEmpty)
        case "reading selection":
            reading.sourceView.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
            reading.sourceView.selectAll(nil)
            reading.sourceView.copy(nil)
        default:
            reading.sourceView.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
            reading.model.performCommandReturn()
            readingProvider.send("你好")
            readingProvider.finish()
            await eventually { reading.model.session.phase == .completed }
            reading.copyTranslation(nil)
        }
        #expect(model.receipt == nil)
        #expect(model.round.id == roundID)
        #expect(model.clipboardWriteCount == 1)
    }

    @Test("⌘C without a selection leaves the clipboard and the copied state alone")
    func copyNothing() async {
        type("你好")
        await finishTranslation()
        compose.outputView.setSelectedRange(NSRange(location: 3, length: 0))
        compose.outputView.copy(nil)
        compose.sourceView.cut(nil)
        #expect(pasteboard.string(forType: .string) == "Hello world.")
        #expect(model.footer.status == .success("Copied"))
    }

    // MARK: The next text in the reading window (I05)

    @Test("I05: with a new text copied in another app, a summon selects the source, so that ⌘V replaces it and sends it once", arguments: [
        "copied", "nothing new", "copied by DuoLoom", "selection of DuoLoom", "Dock", "composing",
    ])
    func readingNextText(_ way: String) async throws {
        reading.show()
        let source = reading.sourceView, output = reading.outputView
        source.replaceAllText(with: "An old text.", cause: .paste)
        readingProvider.send("旧文。")
        readingProvider.finish()
        try #require(await eventually { reading.model.session.phase == .completed })
        source.setSelectedRange(NSRange(location: 3, length: 0))
        reading.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))

        switch way {
        case "nothing new": break
        case "copied by DuoLoom":
            put("elsewhere")
            type("你好")
            await finishTranslation()
        case "selection of DuoLoom":
            compose.outputView.setText("Hello")
            compose.outputView.selectAll(nil)
            compose.outputView.copy(nil)
        default: put("A new text.")
        }
        if way == "composing" {
            source.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let count = pasteboard.changeCount
        let selection = source.selectedRange()
        reading.show(keepingSelection: way == "Dock")
        #expect(source.selectedRange() == (way == "copied" ? NSRange(location: 0, length: 12) : selection))
        #expect(output.string == "旧文。")
        #expect(readingProvider.requests.count == 1)
        #expect(pasteboard.changeCount == count)
        guard way == "copied" else { return }

        source.paste(nil)
        scheduler.advance(by: .seconds(2))
        #expect(source.string == "A new text.")
        #expect(readingProvider.requests.map(\.sourceText) == ["An old text.", "A new text."])
    }

    @Test("I05: the selection for a new text leaves both columns where they are")
    func readingNextTextKeepsScrolling() async throws {
        reading.show()
        let source = reading.sourceView, output = reading.outputView
        source.replaceAllText(with: (1...120).map { "Paragraph \($0).\n\n" }.joined(), cause: .paste)
        readingProvider.send((1...120).map { "第 \($0) 段。\n\n" }.joined())
        readingProvider.finish()
        try #require(await eventually { reading.model.session.phase == .completed })
        _ = (offset(source), offset(output))
        source.scroll(NSPoint(x: 0, y: 700))
        output.scroll(NSPoint(x: 0, y: 400))
        reading.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        put("A new text.")
        reading.show()
        #expect(source.selectedRange().length == source.string.utf16.count)
        #expect(offset(source) == 700 && offset(output) == 400)
    }

    // MARK: Technical review (B06, R07)

    @Test("B06: a missing repeated measurement is marked and only a manual copy writes the translation")
    func missingMeasurement() async throws {
        let source = "A 耗时 10 ms，B 也耗时 10 ms。"
        let translation = "A takes 10 ms, and so does B."
        put(source)
        // Start the round after the external copy so only verification can hold the result.
        reopen()
        let before = pasteboard.changeCount
        compose.sourceView.paste(nil)
        await finishTranslation(translation)
        #expect(pasteboard.changeCount == before)
        #expect(model.footer.fullText == "Numbers changed. Please check. 10 ms is missing")
        #expect(model.footer.action == .copy)
        let location = (source as NSString).range(of: "10 ms", options: .backwards).location
        let layout = try #require(compose.sourceView.layoutManager)
        #expect(layout.temporaryAttribute(.underlineColor, atCharacterIndex: location, effectiveRange: nil) as? NSColor == .systemOrange)
        #expect(layout.temporaryAttribute(.underlineStyle, atCharacterIndex: location, effectiveRange: nil) != nil)
        compose.copyTranslation(nil)
        #expect(model.footer.status == .success("Copied"))
        #expect(pasteboard.string(forType: .string) == translation)
        #expect(pasteboard.data(forType: .rtf) == nil)
    }

    @Test("R07: Copy Translation preserves the entire fenced block, with no display attributes")
    func copyReadingCode() async throws {
        let block = "```swift\nfor name in names {\n    print(name)\n}\n```"
        let original = "Print the names.\n\n\(block)\n\nDone."
        put(original)
        reading.pasteAndTranslate()
        let prefix = "输出名称。\n\n" + block
        readingProvider.send(String(prefix.dropLast()))
        readingProvider.send("`")
        try #require(await eventually { reading.outputView.string == prefix })
        #expect(!reading.model.footer.canCopy)
        reading.copyTranslation(nil)
        #expect(pasteboard.string(forType: .string) == original)

        readingProvider.send("\n\n完成。")
        readingProvider.finish()
        try #require(await eventually { reading.model.footer.canCopy })
        let expected = prefix + "\n\n完成。"
        #expect(reading.outputView.string == expected)
        #expect(pasteboard.string(forType: .string) == original)
        reading.outputView.setSelectedRange(NSRange(location: 0, length: 2))
        reading.copyTranslation(nil)
        #expect(pasteboard.string(forType: .string) == expected)
        #expect(pasteboard.data(forType: .rtf) == nil)
        #expect(pasteboard.data(forType: .html) == nil)
    }

    // MARK: Scrolling in the reading window (B07)

    private func offset(_ view: NSTextView) -> CGFloat {
        view.layoutManager!.ensureLayout(for: view.textContainer!)
        return view.enclosingScrollView!.contentView.bounds.origin.y
    }

    @Test("B07: Paste & Translate resets both columns once; without usable text, with ⌘V and while streaming they stay")
    func readingScroll() async throws {
        let source = reading.sourceView, output = reading.outputView
        func long(_ name: String) -> String { (1...120).map { "\(name) paragraph \($0) with some words.\n\n" }.joined() }
        source.insertText(long("Old"), replacementRange: NSRange(location: NSNotFound, length: 0))
        reading.model.performCommandReturn()
        readingProvider.send(long("旧"))
        readingProvider.finish()
        await eventually { reading.model.session.phase == .completed }
        source.scrollToEndOfDocument(nil)
        output.scrollToEndOfDocument(nil)
        let old = (source: offset(source), output: offset(output))
        try #require(old.source > 1000 && old.output > 1000)

        // Nothing to paste: text, result, position and requests stay.
        put(" \n")
        reading.pasteAndTranslate()
        #expect(source.string == long("Old"))
        #expect(output.string == long("旧"))
        #expect(offset(source) == old.source && offset(output) == old.output)
        #expect(readingProvider.requests.count == 1)

        put(long("New"))
        reading.pasteAndTranslate()
        #expect(source.string == long("New"))
        #expect(offset(source) == 0 && offset(output) == 0)
        for piece in 1...60 {
            readingProvider.send("第 \(piece) 段 `code` 的译文。\n\n")
        }
        await eventually { output.string.contains("第 60 段") }
        #expect(offset(source) == 0 && offset(output) == 0)

        // The reader moves on, and also back up, while text still arrives.
        source.scroll(NSPoint(x: 0, y: 800))
        output.scroll(NSPoint(x: 0, y: 500))
        output.scroll(NSPoint(x: 0, y: 240))
        readingProvider.send("```sh\nswift test\n```\n")
        readingProvider.finish()
        await eventually { reading.model.session.phase == .completed }
        #expect(offset(source) == 800 && offset(output) == 240)

        // ⌘V replaces the selection and is no reason to jump to the top.
        let end = (source.string as NSString).length
        source.setSelectedRange(NSRange(location: end, length: 0))
        source.scrollToEndOfDocument(nil)
        put("One more line.")
        source.paste(nil)
        #expect(source.string.hasSuffix("One more line."))
        #expect(offset(source) > 1000)
        #expect(readingProvider.requests.count == 3)
    }

    // MARK: Copies in other windows of DuoLoom

    /// Stands in for a field of the settings, which would use the real clipboard.
    private final class CopyTarget: NSObject {
        let write: () -> Void

        init(write: @escaping () -> Void) {
            self.write = write
        }

        @objc func copy(_ sender: Any?) { write() }
        @objc func cut(_ sender: Any?) { write() }
        @objc func paste(_ sender: Any?) { write() }
    }

    private func sendCommand(_ command: String, byShortcut: Bool) throws {
        let target = CopyTarget { [pasteboard] in
            guard command != "nothing copied" else { return }
            pasteboard.clearContents()
            pasteboard.setString("gpt", forType: .string)
        }
        let menu = NSMenu()
        let action = Selector(command.hasSuffix(":") ? command : "copy:")
        let (key, code) = command == "cut:" ? ("x", kVK_ANSI_X) : command == "paste:" ? ("v", kVK_ANSI_V) : ("c", kVK_ANSI_C)
        let item = menu.addItem(withTitle: command, action: action, keyEquivalent: key)
        item.target = target
        try withExtendedLifetime(target) {
            menu.update()
            try #require(item.isEnabled)
            if byShortcut {
                try #require(menu.performKeyEquivalent(with: Live.keyEvent(code, modifiers: .command)))
            } else {
                menu.performActionForItem(at: 0)
            }
        }
    }

    @Test("I05: Copy and Cut in any window count as writes of DuoLoom, from the shortcut and from a menu; nothing else does", arguments: ["copy:", "cut:", "paste:", "nothing copied"], [false, true])
    func copyElsewhere(_ command: String, byShortcut: Bool) throws {
        let client = SystemPasteboard(pasteboard)
        put("copied in another app")
        let count = pasteboard.changeCount
        try sendCommand(command, byShortcut: byShortcut)
        #expect((pasteboard.changeCount == count) == (command == "nothing copied"))
        #expect((client.ownChangeCount == pasteboard.changeCount) == ["copy:", "cut:"].contains(command))
        #expect(client.contentReadCount == 0)
    }

    private final class FooterObserver {
        var changed = false
    }

    @Test("A settings copy refreshes the compose footer before refocus and stays internal to the reader",
          arguments: ["copy:", "cut:"], [false, true])
    func settingsCopy(_ command: String, byShortcut: Bool) async throws {
        let defaults = makeDefaults()
        SampleServices.install(in: Preferences(defaults: defaults))
        var environment = AppEnvironment.mock(defaults: defaults, pasteboard: pasteboard)
        let provider = ScriptedProvider()
        environment.provider = provider
        let app = AppCoordinator(environment: environment, registrar: FakeRegistrar())
        app.start()
        let panel = app.composeModel, reader = app.readingModel
        panel.isOperationTarget = { true }
        panel.panelDidOpen(sourceApp: source)
        panel.sourceDidChange("测试", cause: .edit)
        _ = panel.performReturn()
        provider.send("Test.")
        provider.finish()
        try #require(await eventually { panel.hasCurrentReceipt })
        panel.isOperationTarget = { false }
        panel.panelDidResignKey()
        reader.windowDidLoseKeyboard()

        // Recomputing the footer reads the latest count even if the view was never notified.
        let observer = FooterObserver()
        let status = withObservationTracking { panel.footer.status } onChange: {
            Task { @MainActor in observer.changed = true }
        }
        try #require(status == .success("Copied"))
        try sendCommand(command, byShortcut: byShortcut)
        #expect(panel.receipt == nil)
        #expect(await eventually { observer.changed })
        #expect(panel.footer.action == .copy)
        #expect(!reader.hasNewClipboard)
        #expect(panel.isFinished)
        panel.panelDidBecomeKey()
        #expect(!panel.performReturn().collapses)
        #expect(panel.footer.status == .warning("Clipboard changed. Copy the translation again."))
        #expect(pasteboard.string(forType: .string) == "gpt")
        #expect(app.pasteboard.contentReadCount == 0)
        put("copied in another app")
        #expect(reader.hasNewClipboard)
    }

    @Test("Copy and Cut of the main menu are the commands `SystemPasteboard` listens for")
    func mainMenuCommands() throws {
        let items = try #require(NSApp.mainMenu).items.flatMap { $0.submenu?.items ?? [] }
        for (action, key) in [(#selector(NSText.copy(_:)), "c"), (#selector(NSText.cut(_:)), "x")] {
            #expect(items.contains { $0.action == action && $0.keyEquivalent == key })
        }
    }

    // MARK: The write itself

    @Test("The count of a write is the one from taking the pasteboard over")
    func writeCount() {
        let client = SystemPasteboard(pasteboard)
        let before = client.changeCount
        #expect(client.writeString("text") == before + 1)
        #expect(client.changeCount == before + 1)
        #expect(client.contentReadCount == 0)
    }
}
