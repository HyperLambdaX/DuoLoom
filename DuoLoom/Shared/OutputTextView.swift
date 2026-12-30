import AppKit

/// Read-only, selectable translation text. Streamed pieces are appended in place so the
/// scroll position and any selection stay where the reader left them (SPEC §2.2).
///
/// Closed code gets a monospaced font and a light background as soon as its closing
/// delimiter has arrived. These are attributes of the display: the characters, including the
/// delimiters, stay exactly as they came, and copying takes plain text (SPEC §5.1).
final class OutputTextView: NSTextView {
    /// Window-level keys pressed while this view has focus. Return `true` when consumed.
    var commandHandler: ((DraftKeyCommand) -> Bool)?

    /// Receives text keys typed while this read-only view has focus, so the window can
    /// pass them on to its editor. Return `true` when the event was taken over.
    var typingHandler: ((NSEvent) -> Bool)?

    /// See `DraftTextView`.
    var privatePasteboard: NSPasteboard?
    var onClipboardWrite: () -> Void = {}

    /// The text shown, and what is known about its code. Before `settledEnd` nothing can
    /// change any more; `openSpans` are the ones after it.
    private var units: TextUnits = []
    private var settledEnd = 0
    private var openSpans: [CodeSpan] = []

    static func makeScrollable(font: NSFont, lineSpacing: CGFloat = 0) -> (scrollView: NSScrollView, textView: OutputTextView) {
        let textView = OutputTextView(usingTextLayoutManager: false)
        textView.textContainer?.replaceLayoutManager(CodeLayoutManager())
        TextViewFactory.configure(textView, font: font, lineSpacing: lineSpacing)
        textView.baseFont = font
        textView.isEditable = false
        textView.isSelectable = true
        return (TextViewFactory.makeScrollView(for: textView), textView)
    }

    /// The text belongs to an earlier version of the source and is only there for comparison: it
    /// is grey, and can still be selected and copied in parts (SPEC §2.1).
    var isOutdated = false {
        didSet {
            guard isOutdated != oldValue, let textStorage else { return }
            textStorage.addAttribute(
                .foregroundColor, value: textColorNow, range: NSRange(location: 0, length: textStorage.length)
            )
        }
    }

    private var textColorNow: NSColor { isOutdated ? .outdatedText : .labelColor }

    func setText(_ text: String) {
        guard let textStorage else { return }
        isOutdated = false
        units = []
        settledEnd = 0
        openSpans = []
        textStorage.replaceCharacters(
            in: NSRange(location: 0, length: textStorage.length), with: NSAttributedString()
        )
        append(text)
    }

    func append(_ text: String) {
        guard let textStorage, !text.isEmpty else { return }
        textStorage.beginEditing()
        textStorage.append(NSAttributedString(string: text, attributes: baseAttributes))
        units += text.units
        styleCode(in: textStorage)
        textStorage.endEditing()
    }

    /// Set once by `makeScrollable`. `font` cannot be asked later: it is the font of the
    /// first character, which may be code.
    private var baseFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)

    private var baseAttributes: [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: textColorNow, .font: baseFont]
        if let defaultParagraphStyle { attributes[.paragraphStyle] = defaultParagraphStyle }
        return attributes
    }

    /// Looks only at the part that new text can still change, and restyles from the first
    /// place where the code there is no longer what it was.
    private func styleCode(in textStorage: NSTextStorage) {
        let result = CodeScanner.scan(units, from: settledEnd)
        let unchanged = zip(openSpans, result.spans).prefix { $0 == $1 }.count
        let old = openSpans.dropFirst(unchanged), new = result.spans.dropFirst(unchanged)
        if let first = old.first {
            let start = min(first.range.lowerBound, new.first?.range.lowerBound ?? .max)
            textStorage.setAttributes(baseAttributes, range: NSRange(start..<units.count))
        }
        for span in new {
            textStorage.addAttributes([
                .font: NSFont.monospacedSystemFont(ofSize: (baseFont.pointSize * 0.9).rounded(), weight: .regular),
                .backgroundColor: NSColor.codeBackground, .codeBlock: span.isBlock,
            ], range: NSRange(span.range))
        }
        settledEnd = result.settledEnd
        openSpans = result.spans.filter { $0.range.lowerBound >= settledEnd }
    }

    /// The menu of a right click. Unlike the other menus it leaves the focus here.
    private(set) weak var contextMenu: NSMenu?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        contextMenu = menu
        super.willOpenMenu(menu, with: event)
    }

    override func copy(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        if let privatePasteboard {
            copySelection(to: privatePasteboard)
        } else {
            super.copy(sender)
        }
        onClipboardWrite()
    }

    override func keyDown(with event: NSEvent) {
        // As in the draft, a key held down is one press.
        if event.isCommandReturn, commandHandler != nil, event.isARepeat || commandHandler?(.commandReturn) == true { return }
        switch event.keyCode {
        case 36, 76:
            // Only plain Return can submit or dismiss. Give line breaks to the
            // draft through the same responder path as other text input.
            if event.commandFlags.isEmpty {
                if commandHandler != nil, event.isARepeat || commandHandler?(.returnKey) == true { return }
            } else if event.isLineBreak, typingHandler?(event) == true {
                return
            }
        case 53:
            if commandHandler?(.escape) == true { return }
        default:
            break
        }
        if event.isTextInput, typingHandler?(event) == true { return }
        super.keyDown(with: event)
    }
}

private extension NSAttributedString.Key {
    nonisolated static let codeBlock = NSAttributedString.Key("DuoLoomCodeBlock")
}

/// Rounds the background of inline code and draws that of a fenced block across the column.
private nonisolated final class CodeLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor
    ) {
        let isBlock = textStorage?.attribute(.codeBlock, at: charRange.location, effectiveRange: nil) as? Bool
        guard let isBlock, color == .codeBackground else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }
        for var rect in UnsafeBufferPointer(start: rectArray, count: rectCount) {
            if isBlock {
                // A block starts at the beginning of a line, so the rectangle does too.
                if let container = textContainers.first {
                    rect.size.width = container.size.width - container.lineFragmentPadding * 2
                }
                rect.fill()
            } else {
                NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
            }
        }
    }
}

private extension NSEvent {
    /// A key that would type a character: no ⌘ or ⌃, and not a function, arrow or control key.
    var isTextInput: Bool {
        guard modifierFlags.intersection([.command, .control]).isEmpty,
              let scalar = characters?.unicodeScalars.first
        else { return false }
        return scalar.value >= 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
    }
}
