import AppKit

/// Why the confirmed text of a `DraftTextView` changed.
nonisolated enum DraftEditCause: Equatable, Sendable {
    /// Typing, committing a composition, deleting, undo, redo or drag and drop.
    case edit
    /// A paste transaction that finished and changed the text.
    case paste
}

/// Keys that carry window-level meaning. They are offered to the delegate only when the
/// input method did not use the key event.
nonisolated enum DraftKeyCommand: Equatable, Sendable {
    case returnKey
    case commandReturn
    case escape
}

protocol DraftTextViewDelegate: AnyObject {
    /// The committed text changed. Never called for marked (uncommitted) text.
    func draftTextView(_ view: DraftTextView, didConfirm text: String, cause: DraftEditCause)
    func draftTextViewDidBeginComposition(_ view: DraftTextView)
    /// `cancelled` is true when the composition ended without inserting anything.
    func draftTextView(_ view: DraftTextView, didEndCompositionCancelled cancelled: Bool)
    /// Return `true` when the command was consumed.
    func draftTextView(_ view: DraftTextView, perform command: DraftKeyCommand) -> Bool
    /// Any change that may affect the rendered height, including marked text.
    func draftTextViewDidChangeContentHeight(_ view: DraftTextView)
}

/// The source editor used by both windows: a plain-text `NSTextView` that separates
/// committed text from input method composition and pastes (SPEC §3.2, §7).
///
/// - Marked text is never reported as a confirmed edit. If a composition replaces
///   committed text and is then cancelled, the replaced text and selection are restored.
/// - A key event that began during composition belongs to the input method and never
///   triggers a window command afterwards (SPEC §2.3).
/// - Paste is reported once, after the editor finished the whole transaction.
final class DraftTextView: NSTextView {
    weak var draftDelegate: DraftTextViewDelegate?

    var placeholder = "" {
        didSet { needsDisplay = true }
    }

    /// Reading window: Return inserts a line break. Compose window: Return is a command.
    var returnInsertsNewline = false

    /// The compose panel opts in at key time. Other multiline editors keep literal tabs.
    var shouldNavigateWithTab: () -> Bool = { false }

    /// Pasteboard for the cut, copy and paste commands. `nil` means the system commands and
    /// the general pasteboard; the test environment substitutes a private one.
    var privatePasteboard: NSPasteboard?

    /// Called after a copy or cut command wrote the clipboard.
    var onClipboardWrite: () -> Void = {}

    /// The text as last reported to the delegate.
    private(set) var confirmedText = ""
    /// True when the last confirmed edit replaced the entire previous non-blank text (e.g.
    /// select-all overwrite or paste over a recalled draft), or undid or redid that.
    private(set) var lastEditReplacedAll = false

    private struct CompositionSnapshot {
        let text: String
        let selectedRanges: [NSValue]
        /// The committed range the marked text replaced when the composition began.
        let replacedRange: NSRange
        /// The replaced text with its font and paragraph style. Held in memory only, until
        /// the composition ends.
        let replacedText: NSAttributedString

        var textWithoutReplacedRange: String {
            (text as NSString).replacingCharacters(in: replacedRange, with: "")
        }

        var replacedAll: Bool {
            !text.isBlank && replacedRange.location == 0 && replacedRange.length == (text as NSString).length
        }
    }

    private var composition: CompositionSnapshot?
    private var candidatePanel: PinyinCandidatePanel?
    private var inputCallDepth = 0
    private var pasteDepth = 0
    private var isRestoringComposition = false
    private var isReportedComposing = false
    /// The text was changed by the running input call, paste or undo. Retyping or pasting the same
    /// draft over a selection leaves the text equal to the last report but is still an edit.
    private var hasUnreportedEdit = false
    /// The running input call, composition, paste or undo started by replacing the entire text.
    private var pendingReplacedAll = false
    /// The key event being interpreted and whether marked text existed when it arrived.
    private var activeKeyEvent: (event: NSEvent, beganWhileComposing: Bool)?

    private static let noopSelector = NSSelectorFromString("noop:")

    var isComposing: Bool { composition != nil }

    // MARK: Construction

    /// Builds the editor inside a scroll view.
    static func makeScrollable(font: NSFont, lineSpacing: CGFloat = 0) -> (scrollView: NSScrollView, textView: DraftTextView) {
        let textView = DraftTextView(usingTextLayoutManager: false)
        TextViewFactory.configure(textView, font: font, lineSpacing: lineSpacing)
        textView.isEditable = true
        textView.allowsUndo = true
        return (TextViewFactory.makeScrollView(for: textView), textView)
    }

    // MARK: Programmatic edits

    /// Replaces the whole text as one undoable edit and reports it with `cause`. A running
    /// composition is cancelled first, as a step of its own, so undoing the replacement
    /// brings back the committed text and not the letters that were being composed.
    func replaceAllText(with text: String, cause: DraftEditCause) {
        if hasMarkedText() {
            inputContext?.discardMarkedText()
            setMarkedText("", selectedRange: NSRange(), replacementRange: NSRange(location: NSNotFound, length: 0))
            // Always in pairs: the group opened for this event is closed again at its end.
            if let undoManager, undoManager.groupingLevel == 1 {
                undoManager.endUndoGrouping()
                undoManager.beginUndoGrouping()
            }
        }
        let fullRange = NSRange(location: 0, length: (string as NSString).length)
        breakUndoCoalescing()
        pasteDepth += 1
        insertText(text, replacementRange: fullRange)
        pasteDepth -= 1
        breakUndoCoalescing()
        reportConfirmedChange(cause: cause)
    }

    /// Clears text, selection and undo history without notifying the delegate.
    func resetContent() {
        releaseCandidatePanel()
        if hasMarkedText() {
            inputContext?.discardMarkedText()
        }
        composition = nil
        isReportedComposing = false
        hasUnreportedEdit = false
        pendingReplacedAll = false
        lastEditReplacedAll = false
        string = ""
        confirmedText = ""
        undoManager?.removeAllActions()
        needsDisplay = true
        draftDelegate?.draftTextViewDidChangeContentHeight(self)
    }

    // MARK: Input method composition

    private func releaseCandidatePanel() {
        candidatePanel?.stop()
        candidatePanel = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow { releaseCandidatePanel() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        releaseCandidatePanel()
        return true
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        // A window can lose the keyboard and regain it with text still marked.
        if inputCallDepth == 0, candidatePanel == nil || candidatePanel?.leftEditor == true {
            candidatePanel = PinyinCandidatePanel(editor: self)
        }
        if inputCallDepth == 0, composition == nil {
            let requested = replacementRange.location != NSNotFound ? replacementRange : self.selectedRange()
            let replaced = NSIntersectionRange(requested, NSRange(location: 0, length: textStorage?.length ?? 0))
            composition = CompositionSnapshot(
                text: self.string, selectedRanges: selectedRanges, replacedRange: replaced,
                replacedText: textStorage?.attributedSubstring(from: replaced) ?? NSAttributedString()
            )
        }
        let wasReported = isReportedComposing
        inputCallDepth += 1
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        inputCallDepth -= 1
        guard inputCallDepth == 0 else { return }
        if hasMarkedText() {
            if !wasReported {
                isReportedComposing = true
                draftDelegate?.draftTextViewDidBeginComposition(self)
            }
            draftDelegate?.draftTextViewDidChangeContentHeight(self)
        } else {
            finishInputCall()
        }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        if inputCallDepth == 0, composition == nil {
            let fullLength = (self.string as NSString).length
            let target = replacementRange.location != NSNotFound ? replacementRange : self.selectedRange()
            if !self.string.isBlank, target.location == 0, target.length >= fullLength {
                pendingReplacedAll = true
            }
        }
        inputCallDepth += 1
        super.insertText(string, replacementRange: replacementRange)
        inputCallDepth -= 1
        let length = (string as? NSAttributedString)?.length ?? (string as? NSString)?.length
        if length == 0 { hasUnreportedEdit = false }
        if inputCallDepth == 0 { finishInputCall() }
    }

    override func unmarkText() {
        inputCallDepth += 1
        super.unmarkText()
        inputCallDepth -= 1
        if inputCallDepth == 0 { finishInputCall() }
    }

    /// Runs after the outermost text input call returned and no marked text remains.
    private func finishInputCall() {
        guard !hasMarkedText() else { return }
        releaseCandidatePanel()
        guard let snapshot = composition else {
            reportConfirmedChange(cause: .edit)
            return
        }
        composition = nil
        let cancelled = string == snapshot.textWithoutReplacedRange
        if cancelled {
            hasUnreportedEdit = false
            pendingReplacedAll = false
        } else if snapshot.replacedAll {
            pendingReplacedAll = true
        }
        if cancelled, snapshot.replacedRange.length > 0 {
            restore(snapshot)
        }
        if isReportedComposing {
            isReportedComposing = false
            draftDelegate?.draftTextView(self, didEndCompositionCancelled: cancelled)
        }
        if cancelled {
            draftDelegate?.draftTextViewDidChangeContentHeight(self)
        }
        reportConfirmedChange(cause: .edit)
    }

    /// Puts back the committed text a cancelled composition had replaced, as a regular
    /// undoable edit so the undo history stays consistent with the text.
    ///
    /// The text goes back with the attributes it had. A bare string would take them from
    /// its neighbours, and after a select-all there are none: the draft came back in the
    /// text system's 12 pt default font and without its line spacing.
    private func restore(_ snapshot: CompositionSnapshot) {
        isRestoringComposition = true
        defer { isRestoringComposition = false }

        let insertion = NSRange(location: snapshot.replacedRange.location, length: 0)
        guard shouldChangeText(in: insertion, replacementString: snapshot.replacedText.string) else { return }
        textStorage?.replaceCharacters(in: insertion, with: snapshot.replacedText)
        didChangeText()
        if string == snapshot.text {
            selectedRanges = snapshot.selectedRanges
        }
    }

    // MARK: Change reporting

    /// Undo and redo announce here what they replace. Other edits are recognised where they start.
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard super.shouldChangeText(in: affectedCharRange, replacementString: replacementString) else { return false }
        if let undoManager, undoManager.isUndoing || undoManager.isRedoing {
            hasUnreportedEdit = true
            if !string.isBlank, affectedCharRange == NSRange(location: 0, length: (string as NSString).length) {
                pendingReplacedAll = true
            }
        }
        return true
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        guard inputCallDepth == 0, pasteDepth == 0, composition == nil, !isRestoringComposition else {
            if !isRestoringComposition { hasUnreportedEdit = true }
            return
        }
        reportConfirmedChange(cause: .edit)
        draftDelegate?.draftTextViewDidChangeContentHeight(self)
    }

    private func reportConfirmedChange(cause: DraftEditCause) {
        guard !hasMarkedText(), pasteDepth == 0, !isRestoringComposition else { return }
        let replacedAll = pendingReplacedAll
        pendingReplacedAll = false
        let current = string
        let isEdit = hasUnreportedEdit || current != confirmedText
        hasUnreportedEdit = false
        guard isEdit else { return }
        let previous = confirmedText
        confirmedText = current
        lastEditReplacedAll = replacedAll && !previous.isBlank && !current.isBlank
        draftDelegate?.draftTextView(self, didConfirm: current, cause: cause)
    }

    // MARK: Paste

    override func paste(_ sender: Any?) {
        performPaste { super.paste(sender) }
    }

    override func pasteAsPlainText(_ sender: Any?) {
        performPaste { super.pasteAsPlainText(sender) }
    }

    override func pasteAsRichText(_ sender: Any?) {
        performPaste { super.pasteAsPlainText(sender) }
    }

    /// Runs one paste as a transaction: intermediate change notifications are held back
    /// and the result is reported once, after the editor has finished (SPEC §3.2).
    private func performPaste(_ systemPaste: () -> Void) {
        if pasteDepth == 0 {
            let fullLength = (string as NSString).length
            let selection = selectedRange()
            if (!string.isBlank && selection.location == 0 && selection.length >= fullLength)
                || composition?.replacedAll == true {
                pendingReplacedAll = true
            }
        }
        pasteDepth += 1
        if let privatePasteboard {
            _ = readSelection(from: privatePasteboard)
        } else {
            systemPaste()
        }
        pasteDepth -= 1
        if pasteDepth == 0 {
            reportConfirmedChange(cause: .paste)
        }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let composing = hasMarkedText()
        // Shift-keypad Enter can otherwise insert the literal Enter character (U+0003).
        // Marked text still belongs to the input method, including on the committing key.
        if !composing, event.isLineBreak {
            insertNewlineIgnoringFieldEditor(nil)
            return
        }
        if !composing, event.isCommandReturn, draftDelegate != nil {
            if !event.isARepeat { _ = draftDelegate?.draftTextView(self, perform: .commandReturn) }
            return
        }
        let outer = activeKeyEvent
        activeKeyEvent = (event, composing)
        defer { activeKeyEvent = outer }
        super.keyDown(with: event)
    }

    override func doCommand(by selector: Selector) {
        // Let the input method interpret the key first. It may finish a composition
        // and forward a command during the very same key event.
        if selector == #selector(insertTab(_:)) || selector == #selector(insertBacktab(_:)),
           let key = activeKeyEvent, !key.beganWhileComposing, !hasMarkedText(), pasteDepth == 0,
           key.event.commandFlags.isSubset(of: [.shift]), shouldNavigateWithTab(),
           let window, window.firstResponder === self {
            // The hosted bars are laid out after the panel is created. The available
            // buttons also change when a translation appears or disappears.
            window.recalculateKeyViewLoop()
            if selector == #selector(insertBacktab(_:)) {
                window.selectPreviousKeyView(self)
            } else {
                window.selectNextKeyView(self)
            }
            return
        }

        let isReturn = selector == #selector(insertNewline(_:))
        let isEscape = selector == #selector(cancelOperation(_:))

        if activeKeyEvent?.beganWhileComposing == true, isReturn || isEscape || selector == Self.noopSelector {
            return
        }
        if isReturn {
            let flags = activeKeyEvent?.event.modifierFlags ?? NSApp.currentEvent?.modifierFlags ?? []
            if returnInsertsNewline || flags.contains(.shift) {
                insertNewlineIgnoringFieldEditor(nil)
                return
            }
            // A key held down is one press. Otherwise the press that submits the draft would also
            // close the panel as soon as the translation is there (SPEC §2.3).
            if activeKeyEvent?.event.isARepeat != true { _ = draftDelegate?.draftTextView(self, perform: .returnKey) }
            return
        }
        if isEscape {
            _ = draftDelegate?.draftTextView(self, perform: .escape)
            return
        }
        super.doCommand(by: selector)
    }

    // MARK: Copy and cut

    override func copy(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        if let privatePasteboard {
            copySelection(to: privatePasteboard)
        } else {
            super.copy(sender)
        }
        onClipboardWrite()
    }

    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        if let privatePasteboard {
            if copySelection(to: privatePasteboard) { delete(sender) }
        } else {
            super.cut(sender)
        }
        onClipboardWrite()
    }

    // MARK: Placeholder

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty, let font else { return }
        let origin = textContainerOrigin
        let padding = textContainer?.lineFragmentPadding ?? 0
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.placeholderTextColor,
        ]
        (placeholder as NSString).draw(
            at: NSPoint(x: origin.x + padding, y: origin.y), withAttributes: attributes
        )
    }
}

extension NSEvent {
    /// Ignore Caps Lock and hardware flags such as the keypad Enter key's numericPad.
    var commandFlags: NSEvent.ModifierFlags {
        modifierFlags.intersection([.command, .option, .control, .shift])
    }

    var isLineBreak: Bool {
        type == .keyDown && (keyCode == 36 || keyCode == 76)
            && !commandFlags.isEmpty && commandFlags.isSubset(of: [.shift, .option])
    }

    var isCommandReturn: Bool {
        type == .keyDown && commandFlags == .command && (keyCode == 36 || keyCode == 76)
    }

    /// ⇧⌘C, "Copy Translation" (SPEC §2.3).
    var isCopyTranslationShortcut: Bool {
        type == .keyDown && commandFlags == [.command, .shift]
            && charactersIgnoringModifiers?.lowercased() == "c"
    }

    /// ⌘ plus a single character and no other modifier.
    func isCommand(_ character: String) -> Bool {
        type == .keyDown && commandFlags == .command && charactersIgnoringModifiers == character
    }
}
