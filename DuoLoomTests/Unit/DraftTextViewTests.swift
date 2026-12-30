import AppKit
import Carbon.HIToolbox
import Testing
@testable import DuoLoom

/// Records everything a `DraftTextView` reports.
final class DraftRecorder: DraftTextViewDelegate {
    enum Event: Equatable {
        case confirmed(String, DraftEditCause)
        case compositionBegan
        case compositionEnded(cancelled: Bool)
        case command(DraftKeyCommand)
    }

    private(set) var events: [Event] = []
    var consumesCommands = true

    var confirmedTexts: [String] {
        events.compactMap { if case .confirmed(let text, _) = $0 { text } else { nil } }
    }

    var commands: [DraftKeyCommand] {
        events.compactMap { if case .command(let command) = $0 { command } else { nil } }
    }

    func reset() {
        events = []
    }

    func draftTextView(_ view: DraftTextView, didConfirm text: String, cause: DraftEditCause) {
        events.append(.confirmed(text, cause))
    }

    func draftTextViewDidBeginComposition(_ view: DraftTextView) {
        events.append(.compositionBegan)
    }

    func draftTextView(_ view: DraftTextView, didEndCompositionCancelled cancelled: Bool) {
        events.append(.compositionEnded(cancelled: cancelled))
    }

    func draftTextView(_ view: DraftTextView, perform command: DraftKeyCommand) -> Bool {
        events.append(.command(command))
        return consumesCommands
    }

    func draftTextViewDidChangeContentHeight(_ view: DraftTextView) {}
}

/// A `DraftTextView` in an off-screen window. Input method behaviour is simulated by
/// calling the same `NSTextInputClient` methods an input method calls; no real input
/// method is involved in these tests.
struct DraftHarness {
    let window: NSWindow
    let view: DraftTextView
    let recorder = DraftRecorder()
    static let noRange = NSRange(location: NSNotFound, length: 0)

    static let font = NSFont.systemFont(ofSize: 15)

    init(returnInsertsNewline: Bool = false, lineSpacing: CGFloat = 0) {
        let (scrollView, textView) = DraftTextView.makeScrollable(font: Self.font, lineSpacing: lineSpacing)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        scrollView.frame = window.contentView!.bounds
        window.contentView!.addSubview(scrollView)
        window.makeFirstResponder(textView)
        view = textView
        view.returnInsertsNewline = returnInsertsNewline
        view.draftDelegate = recorder
    }

    func type(_ text: String) {
        view.insertText(text, replacementRange: Self.noRange)
    }

    func mark(_ text: String) {
        view.setMarkedText(
            text, selectedRange: NSRange(location: (text as NSString).length, length: 0),
            replacementRange: Self.noRange
        )
    }

    func key(_ keyCode: Int, _ characters: String, modifiers: NSEvent.ModifierFlags = [], isHeld: Bool = false) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: isHeld, keyCode: UInt16(keyCode)
        )!
        view.keyDown(with: event)
    }

    /// A copy of the text with its attributes.
    var attributedText: NSAttributedString {
        NSAttributedString(attributedString: view.textStorage!)
    }

    /// Every point size and line spacing used in the text. The font itself is not
    /// compared: the system substitutes a Chinese font for Han characters.
    var typography: (pointSizes: Set<CGFloat>, lineSpacings: Set<CGFloat>) {
        var pointSizes: Set<CGFloat> = []
        var lineSpacings: Set<CGFloat> = []
        let storage = view.textStorage!
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, _, _ in
            pointSizes.insert((attributes[.font] as? NSFont)?.pointSize ?? 0)
            lineSpacings.insert((attributes[.paragraphStyle] as? NSParagraphStyle)?.lineSpacing ?? 0)
        }
        return (pointSizes, lineSpacings)
    }
}

@Suite("Draft text view: composition, keys, paste and clearing")
struct DraftTextViewTests {
    @Test("A candidate panel must sit just above or below the start of the marked line")
    func candidatePosition() {
        let line = NSRect(x: 120, y: 200, width: 300, height: 18)
        let below = NSRect(x: 104, y: 166, width: 160, height: 28)
        #expect(PinyinCandidatePanel.isAdjacent(below, to: line))
        #expect(PinyinCandidatePanel.isAdjacent(below.offsetBy(dx: 0, dy: 58), to: line))
        #expect(!PinyinCandidatePanel.isAdjacent(below.offsetBy(dx: 24, dy: 0), to: line))
        #expect(!PinyinCandidatePanel.isAdjacent(below.offsetBy(dx: 0, dy: -72), to: line))
        #expect(!PinyinCandidatePanel.isAdjacent(below.offsetBy(dx: 0, dy: 20), to: line))
        #expect(!PinyinCandidatePanel.isAdjacent(below, to: .zero))
    }

    // MARK: Composition

    @Test("Marked text is never reported as a confirmed edit; the commit is reported once")
    func compositionCommit() {
        let harness = DraftHarness()
        harness.mark("n")
        harness.mark("ni")
        harness.mark("ni hao")
        #expect(harness.recorder.events == [.compositionBegan])
        #expect(harness.view.isComposing)

        harness.type("你好")
        #expect(harness.recorder.events == [
            .compositionBegan, .compositionEnded(cancelled: false), .confirmed("你好", .edit),
        ])
        #expect(!harness.view.isComposing)
    }

    @Test("R01: select all, start composing, cancel — the draft and selection come back", arguments: [
        "setMarkedText", "insertText", "backspace",
    ])
    func cancelRestoresReplacedDraft(_ style: String) {
        let harness = DraftHarness()
        harness.type("帮我检查这段代码")
        harness.recorder.reset()

        harness.view.selectAll(nil)
        harness.mark("n")
        harness.mark("ni")
        #expect(harness.view.string == "ni")

        switch style {
        case "setMarkedText": harness.mark("")
        case "insertText": harness.type("")
        default:
            harness.mark("n")
            harness.mark("")
        }

        #expect(harness.view.string == "帮我检查这段代码")
        #expect(harness.view.selectedRange() == NSRange(location: 0, length: 8))
        #expect(!harness.view.hasMarkedText())
        #expect(harness.recorder.events == [.compositionBegan, .compositionEnded(cancelled: true)])
        #expect(harness.recorder.confirmedTexts.isEmpty)
    }

    /// Both windows: the compose editor has no extra line spacing, the reading editor has.
    @Test("R01: the draft a cancelled composition puts back keeps its font and line spacing", arguments: [
        ("setMarkedText", CGFloat(0)), ("insertText", CGFloat(0)), ("backspace", CGFloat(0)),
        ("setMarkedText", CGFloat(6)), ("insertText", CGFloat(6)), ("backspace", CGFloat(6)),
    ])
    func cancelRestoresTypography(_ style: String, lineSpacing: CGFloat) {
        let harness = DraftHarness(lineSpacing: lineSpacing)
        harness.type("帮我检查这段代码")
        let before = harness.attributedText
        let heightBefore = harness.view.contentHeight
        #expect(harness.typography == ([15], [lineSpacing]))

        harness.view.selectAll(nil)
        harness.mark("n")
        harness.mark("ni")
        switch style {
        case "setMarkedText": harness.mark("")
        case "insertText": harness.type("")
        default:
            harness.mark("n")
            harness.mark("")
        }

        #expect(harness.attributedText.isEqual(to: before))
        #expect(harness.view.contentHeight == heightBefore)

        // The restored draft is selected again; text typed over it or after it matches.
        harness.type("重写")
        #expect(harness.view.string == "重写")
        #expect(harness.typography == ([15], [lineSpacing]))
        harness.type("，谢谢")
        #expect(harness.view.string == "重写，谢谢")
        #expect(harness.typography == ([15], [lineSpacing]))
    }

    @Test("Composing over a partial selection and cancelling keeps the font and line spacing")
    func cancelPartialSelectionKeepsTypography() {
        let harness = DraftHarness(lineSpacing: 6)
        harness.type("check 这段 code")
        let before = harness.attributedText
        harness.view.setSelectedRange(NSRange(location: 6, length: 2))

        harness.mark("ni")
        harness.type("")

        #expect(harness.attributedText.isEqual(to: before))
        #expect(harness.view.selectedRange() == NSRange(location: 6, length: 2))
    }

    @Test("Cancelling a composition in an empty editor leaves the typing font and line spacing alone")
    func cancelInEmptyEditorKeepsTypography() {
        let harness = DraftHarness(lineSpacing: 6)
        harness.mark("ni")
        harness.mark("")
        #expect(harness.view.string.isEmpty)
        #expect(harness.view.font?.pointSize == 15)

        harness.type("你好")
        #expect(harness.typography == ([15], [6]))
    }

    @Test("Undoing and redoing across a cancelled composition keeps the font and line spacing")
    func cancelKeepsTypographyAcrossUndo() {
        let harness = DraftHarness(lineSpacing: 6)
        let undoManager = harness.view.undoManager!
        undoManager.groupsByEvent = false
        func event(_ body: () -> Void) {
            undoManager.beginUndoGrouping()
            body()
            undoManager.endUndoGrouping()
        }
        func expectTypography() {
            guard !harness.view.string.isEmpty else { return }
            #expect(harness.typography == ([15], [6]), "text: \(harness.view.string)")
        }

        event { harness.type("第一句") }
        let before = harness.attributedText
        harness.view.selectAll(nil)
        event { harness.mark("ni") }
        event { harness.mark("") }
        #expect(harness.attributedText.isEqual(to: before))

        while undoManager.canUndo {
            undoManager.undo()
            expectTypography()
        }
        while undoManager.canRedo {
            undoManager.redo()
            expectTypography()
        }
        #expect(harness.attributedText.isEqual(to: before))
    }

    @Test("After a cancelled composition the undo history stays consistent with the text")
    func cancelKeepsUndoHistory() {
        let harness = DraftHarness()
        let undoManager = harness.view.undoManager!
        undoManager.groupsByEvent = false
        func event(_ body: () -> Void) {
            undoManager.beginUndoGrouping()
            body()
            undoManager.endUndoGrouping()
        }

        event { harness.type("第一句") }
        harness.view.selectAll(nil)
        event { harness.mark("n") }
        event { harness.mark("ni") }
        event { harness.mark("") }
        #expect(harness.view.string == "第一句")
        #expect(harness.view.selectedRange() == NSRange(location: 0, length: 3))

        var states: [String] = []
        while undoManager.canUndo {
            undoManager.undo()
            states.append(harness.view.string)
        }
        #expect(states.last == "")
        #expect(states.contains("第一句"))

        while undoManager.canRedo {
            undoManager.redo()
        }
        #expect(harness.view.string == "第一句")
        #expect(harness.recorder.confirmedTexts.last == "第一句")
    }

    @Test("Cancelling a composition at the caret leaves the surrounding text untouched")
    func cancelAtCaret() {
        let harness = DraftHarness()
        harness.type("你好世界")
        harness.view.setSelectedRange(NSRange(location: 2, length: 0))
        harness.recorder.reset()

        harness.mark("ni")
        #expect(harness.view.string == "你好ni世界")
        harness.mark("")

        #expect(harness.view.string == "你好世界")
        #expect(harness.recorder.events == [.compositionBegan, .compositionEnded(cancelled: true)])
    }

    @Test("Composing over a partial selection and cancelling restores that selection")
    func cancelPartialSelection() {
        let harness = DraftHarness()
        harness.type("你好世界")
        harness.view.setSelectedRange(NSRange(location: 1, length: 2))
        harness.recorder.reset()

        harness.mark("ni")
        harness.type("")

        #expect(harness.view.string == "你好世界")
        #expect(harness.view.selectedRange() == NSRange(location: 1, length: 2))
        #expect(harness.recorder.confirmedTexts.isEmpty)
    }

    @Test("Overwriting a selection by committing a composition is one ordinary edit")
    func commitOverSelection() {
        let harness = DraftHarness()
        harness.type("旧内容")
        harness.recorder.reset()

        harness.view.selectAll(nil)
        harness.mark("xin")
        harness.type("新")

        #expect(harness.view.string == "新")
        #expect(harness.recorder.events == [
            .compositionBegan, .compositionEnded(cancelled: false), .confirmed("新", .edit),
        ])
    }

    @Test("Unmarking keeps the marked letters as committed text")
    func unmarkCommits() {
        let harness = DraftHarness()
        harness.mark("ni")
        harness.view.unmarkText()
        #expect(harness.view.string == "ni")
        #expect(harness.recorder.events == [
            .compositionBegan, .compositionEnded(cancelled: false), .confirmed("ni", .edit),
        ])
    }

    // MARK: Keys

    @Test("Return, ⌘Return and Esc are commands in the compose editor and insert nothing")
    func composeCommands() {
        let harness = DraftHarness()
        harness.type("草稿")
        harness.recorder.reset()

        harness.key(kVK_Return, "\r")
        harness.key(kVK_Return, "\r", modifiers: .command)
        harness.key(kVK_Escape, "\u{1B}")

        #expect(harness.recorder.commands == [.returnKey, .commandReturn, .escape])
        #expect(harness.view.string == "草稿")
    }

    @Test("Tab stays editable without navigation, and Option-Tab can always insert a tab")
    func literalTabs() {
        let harness = DraftHarness()
        harness.key(kVK_Tab, "\t")
        #expect(harness.view.string == "\t")
        harness.view.shouldNavigateWithTab = { true }
        harness.key(kVK_Tab, "\t", modifiers: .option)
        #expect(harness.view.string == "\t\t")
    }

    @Test("Shift-Return inserts a line break in the compose editor")
    func shiftReturn() {
        let harness = DraftHarness()
        harness.type("第一行")
        harness.recorder.reset()

        harness.key(kVK_Return, "\r", modifiers: .shift)

        #expect(harness.view.string == "第一行\n")
        #expect(harness.recorder.commands.isEmpty)
        #expect(harness.recorder.confirmedTexts == ["第一行\n"])
    }

    @Test("In the reading editor Return is a line break; ⌘Return and Esc stay commands")
    func readingKeys() {
        let harness = DraftHarness(returnInsertsNewline: true)
        harness.type("line")
        harness.recorder.reset()

        harness.key(kVK_Return, "\r")
        harness.key(kVK_Return, "\r", modifiers: .command)
        harness.key(kVK_Escape, "\u{1B}")

        #expect(harness.view.string == "line\n")
        #expect(harness.recorder.commands == [.commandReturn, .escape])
    }

    @Test("Keys pressed during composition never become window commands", arguments: [
        (kVK_Return, "\r", NSEvent.ModifierFlags()),
        (kVK_Return, "\r", NSEvent.ModifierFlags.command),
        (kVK_Escape, "\u{1B}", NSEvent.ModifierFlags()),
        (kVK_Tab, "\t", NSEvent.ModifierFlags()),
        (kVK_Tab, "\u{19}", NSEvent.ModifierFlags.shift),
    ])
    func keysDuringComposition(keyCode: Int, characters: String, modifiers: NSEvent.ModifierFlags) {
        let harness = DraftHarness()
        harness.type("草稿")
        harness.mark("ni")
        harness.recorder.reset()
        harness.view.shouldNavigateWithTab = {
            Issue.record("A key belonging to the input method reached Tab navigation")
            return true
        }

        harness.key(keyCode, characters, modifiers: modifiers)

        #expect(harness.recorder.commands.isEmpty)
    }

    // MARK: Paste

    /// A private pasteboard, so these tests never touch the system clipboard.
    private func makePasteboard(_ text: String?) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("duoloom.unit.\(UUID().uuidString)"))
        pasteboard.clearContents()
        if let text { pasteboard.setString(text, forType: .string) }
        return pasteboard
    }

    @Test("A paste is reported once, as a paste, with the full resulting text")
    func paste() {
        let harness = DraftHarness()
        let pasteboard = makePasteboard("这段代码")
        defer { pasteboard.releaseGlobally() }
        harness.view.privatePasteboard = pasteboard
        harness.type("帮我检查")
        harness.recorder.reset()

        harness.view.paste(nil)

        #expect(harness.view.string == "帮我检查这段代码")
        #expect(harness.recorder.events == [.confirmed("帮我检查这段代码", .paste)])
    }

    @Test("Pasting over a selection replaces only that selection")
    func pasteOverSelection() {
        let harness = DraftHarness()
        let pasteboard = makePasteboard("memory leak")
        defer { pasteboard.releaseGlobally() }
        harness.view.privatePasteboard = pasteboard
        harness.type("请检查这个问题")
        harness.view.setSelectedRange(NSRange(location: 3, length: 4))
        harness.recorder.reset()

        harness.view.pasteAsPlainText(nil)

        #expect(harness.view.string == "请检查memory leak")
        #expect(harness.recorder.events == [.confirmed("请检查memory leak", .paste)])
    }

    @Test("Pasting with nothing usable on the pasteboard changes and reports nothing")
    func pasteWithoutText() {
        let harness = DraftHarness()
        let pasteboard = makePasteboard(nil)
        defer { pasteboard.releaseGlobally() }
        harness.view.privatePasteboard = pasteboard
        harness.type("原文")
        harness.recorder.reset()

        harness.view.paste(nil)

        #expect(harness.view.string == "原文")
        #expect(harness.recorder.events.isEmpty)
    }

    @Test("Rich content is pasted as plain text")
    func pasteRichContent() throws {
        let harness = DraftHarness()
        let pasteboard = makePasteboard(nil)
        defer { pasteboard.releaseGlobally() }
        let rich = NSAttributedString(string: "bold text", attributes: [.font: NSFont.boldSystemFont(ofSize: 30)])
        let rtf = try #require(rich.rtf(from: NSRange(location: 0, length: rich.length)))
        pasteboard.setData(rtf, forType: .rtf)
        pasteboard.setString("bold text", forType: .string)
        harness.view.privatePasteboard = pasteboard

        harness.view.paste(nil)

        #expect(harness.view.string == "bold text")
        #expect(harness.view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == harness.view.font)
    }

    @Test("I01: a Return key held down is one command, but still breaks lines where Return does that")
    func heldReturn() {
        let harness = DraftHarness()
        for modifiers in [NSEvent.ModifierFlags(), .command] {
            harness.key(kVK_Return, "\r", modifiers: modifiers)
            for _ in 1...3 { harness.key(kVK_Return, "\r", modifiers: modifiers, isHeld: true) }
        }
        #expect(harness.recorder.commands == [.returnKey, .commandReturn])
        harness.key(kVK_Return, "\r")
        #expect(harness.recorder.commands.count == 3)
        for _ in 1...2 { harness.key(kVK_Return, "\r", modifiers: .shift, isHeld: true) }
        #expect(harness.view.string == "\n\n")

        let reading = DraftHarness(returnInsertsNewline: true)
        for _ in 1...3 { reading.key(kVK_Return, "\r", isHeld: true) }
        #expect(reading.view.string == "\n\n\n")
        #expect(reading.recorder.commands.isEmpty)
    }

    // MARK: Clearing and programmatic edits

    @Test("Select all then delete reports the empty text once, and a second delete nothing")
    func deleteAll() {
        let harness = DraftHarness()
        harness.type("要清空的草稿")
        harness.recorder.reset()

        harness.view.selectAll(nil)
        harness.view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        #expect(harness.recorder.events == [.confirmed("", .edit)])

        harness.recorder.reset()
        harness.type("部分删除")
        harness.view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        #expect(harness.recorder.events.last == .confirmed("部分删", .edit))

        harness.recorder.reset()
        harness.view.selectAll(nil)
        harness.view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        harness.view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        #expect(harness.recorder.events == [.confirmed("", .edit)])
    }

    @Test("Replacing all text during a composition is undone to the committed text, not to the letters being composed", arguments: ["", "Hello world"])
    func undoReplaceAllWhileComposing(_ committed: String) {
        let harness = DraftHarness()
        let undoManager = harness.view.undoManager!
        undoManager.groupsByEvent = false
        func event(_ body: () -> Void) {
            undoManager.beginUndoGrouping()
            body()
            undoManager.endUndoGrouping()
        }
        if !committed.isEmpty { event { harness.type(committed) } }
        harness.view.selectAll(nil)
        event { harness.mark("n") }
        event { harness.mark("ni") }
        harness.recorder.reset()
        event { harness.view.replaceAllText(with: "Pasted", cause: .paste) }
        #expect(harness.view.string == "Pasted")
        #expect(!harness.view.hasMarkedText())
        #expect(harness.recorder.confirmedTexts == ["Pasted"])

        undoManager.undo()
        #expect(harness.view.string == committed)
        #expect(harness.view.confirmedText == committed)
        undoManager.redo()
        #expect(harness.view.string == "Pasted")
    }

    @Test("Replacing all text programmatically is one undoable edit reported with its cause")
    func replaceAll() {
        let harness = DraftHarness()
        let undoManager = harness.view.undoManager!
        undoManager.groupsByEvent = false

        undoManager.beginUndoGrouping()
        harness.type("old text")
        undoManager.endUndoGrouping()
        harness.recorder.reset()

        undoManager.beginUndoGrouping()
        harness.view.replaceAllText(with: "new text", cause: .paste)
        undoManager.endUndoGrouping()
        #expect(harness.recorder.events == [.confirmed("new text", .paste)])

        undoManager.undo()
        #expect(harness.view.string == "old text")
        #expect(harness.recorder.events.last == .confirmed("old text", .edit))
    }

    @Test("Undo and redo are edits also when the text looks the same afterwards", arguments: [
        ("请检查 cafe", "请检查 cafe", 0), ("请检查 cafe", "查", 2), ("请检查 cafe\u{301}", "请检查 caf\u{E9}", 0),
    ])
    func undoToTheSameText(_ first: String, _ inserted: String, _ start: Int) {
        let harness = DraftHarness(), view = harness.view
        let undoManager = view.undoManager!
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        harness.type(first)
        undoManager.endUndoGrouping()
        view.breakUndoCoalescing()
        let isWhole = start == 0
        view.setSelectedRange(NSRange(location: start, length: isWhole ? first.utf16.count : inserted.utf16.count))
        undoManager.beginUndoGrouping()
        harness.type(inserted)
        undoManager.endUndoGrouping()
        let second = view.string

        for (step, expected) in [(undoManager.undo, first), (undoManager.redo, second)] {
            harness.recorder.reset()
            step()
            // `==` calls both forms of "é" the same.
            #expect(Array(view.string.utf16) == Array(expected.utf16))
            #expect(harness.recorder.confirmedTexts.map { Array($0.utf16) } == [Array(expected.utf16)])
            #expect(view.lastEditReplacedAll == isWhole)
        }
    }

    @Test("Resetting clears text and undo history without reporting an edit")
    func resetContent() {
        let harness = DraftHarness()
        harness.type("secret draft")
        harness.recorder.reset()

        harness.view.resetContent()

        #expect(harness.view.string.isEmpty)
        #expect(harness.view.undoManager?.canUndo == false)
        #expect(harness.recorder.events.isEmpty)
        #expect(harness.view.confirmedText.isEmpty)
    }

    @Test("Automatic rewriting is off so commands and flags stay literal")
    func noAutomaticSubstitution() {
        let view = DraftHarness().view
        #expect(!view.isRichText)
        #expect(!view.isAutomaticQuoteSubstitutionEnabled)
        #expect(!view.isAutomaticDashSubstitutionEnabled)
        #expect(!view.isAutomaticSpellingCorrectionEnabled)
        #expect(!view.isAutomaticTextReplacementEnabled)
        #expect(view.allowsUndo)
    }
}
