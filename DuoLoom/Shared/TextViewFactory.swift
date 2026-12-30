import AppKit

/// Shared setup for the plain-text views of both windows. The views are created with
/// TextKit 1 (`usingTextLayoutManager: false`) for predictable height measurement.
enum TextViewFactory {
    /// Plain text only, with every automatic rewrite switched off: smart quotes, dashes,
    /// autocorrection and data detectors would silently alter commands, flags and code.
    static func configure(_ textView: NSTextView, font: NSFont, lineSpacing: CGFloat) {
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesFindBar = false
        textView.usesRuler = false
        textView.allowsImageEditing = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.inlinePredictionType = .no
        textView.writingToolsBehavior = .none
        textView.mathExpressionCompletionType = .no

        textView.drawsBackground = false
        textView.textColor = .labelColor
        textView.font = font
        if lineSpacing > 0 {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = lineSpacing
            textView.defaultParagraphStyle = style
            textView.typingAttributes[.paragraphStyle] = style
        }

        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.size = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }

    static func makeScrollView(for textView: NSTextView) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = textView
        return scrollView
    }
}

extension NSTextView {
    /// Underlines places that need a look. Only the display changes: not the text, its
    /// attributes, the selection or the undo history. Editing the text removes the marks.
    func mark(_ ranges: [NSRange]) {
        guard let layoutManager else { return }
        let all = NSRange(location: 0, length: (string as NSString).length)
        for key in [NSAttributedString.Key.underlineStyle, .underlineColor, .backgroundColor] {
            layoutManager.removeTemporaryAttribute(key, forCharacterRange: all)
        }
        for range in ranges.map({ NSIntersectionRange($0, all) }) where range.length > 0 {
            layoutManager.addTemporaryAttributes([
                .underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: NSColor.systemOrange,
                .backgroundColor: NSColor.systemOrange.withAlphaComponent(0.16),
            ], forCharacterRange: range)
        }
    }

    /// The copy command for a pasteboard other than the general one.
    @discardableResult
    func copySelection(to pasteboard: NSPasteboard) -> Bool {
        guard selectedRange().length > 0 else { return false }
        return writeSelection(to: pasteboard, types: writablePasteboardTypes)
    }

    /// Height needed to show all text at the current width, including the container inset.
    var contentHeight: CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer).height
        let lineHeight = layoutManager.defaultLineHeight(for: font ?? .systemFont(ofSize: NSFont.systemFontSize))
        return ceil(max(used, lineHeight)) + textContainerInset.height * 2
    }
}
