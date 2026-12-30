import AppKit

/// Explains below a translation, or in its place, why it failed. It is a view of its own, so
/// neither a selection nor a copy of the translation can contain it (SPEC §2.1).
final class TranslationNoteView: NSView {
    private static let gap: CGFloat = 8
    private let icon = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")

    init() {
        super.init(frame: .zero)
        let configuration = NSImage.SymbolConfiguration(pointSize: ComposeMetrics.barFontSize, weight: .regular)
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        icon.contentTintColor = .systemOrange
        icon.setAccessibilityElement(false)
        label.font = .systemFont(ofSize: ComposeMetrics.barFontSize)
        label.textColor = .labelColor
        label.isSelectable = false
        addSubview(icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    var text: String {
        get { label.stringValue }
        set { if newValue != text { label.stringValue = newValue; needsLayout = true } }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        ceil(max(icon.fittingSize.height, labelSize(forWidth: width).height))
    }

    private func labelSize(forWidth width: CGFloat) -> NSSize {
        let available = width - icon.fittingSize.width - Self.gap
        return label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: available, height: .greatestFiniteMagnitude)) ?? .zero
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(origin: .zero, size: icon.fittingSize)
        let x = icon.frame.maxX + Self.gap
        label.frame = NSRect(x: x, y: 0, width: bounds.width - x, height: bounds.height)
    }
}

/// Still bars in the place of a translation that has been requested and not begun to arrive.
final class TranslationPlaceholderView: NSView {
    private static let barHeight: CGFloat = 10
    private let lineHeight: CGFloat

    init(lineHeight: CGFloat) {
        self.lineHeight = lineHeight
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// One for every line of text that fits.
    var barCount: Int {
        max(1, Int(((bounds.height - ComposeMetrics.textContainerInset.height * 2) / lineHeight).rounded()))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.placeholderBar.setFill()
        let inset = ComposeMetrics.textContainerInset.height, count = barCount
        for line in 0..<count {
            let share = count > 1 && line == count - 1 ? 0.41 : 0.86 - CGFloat(line % 3) * 0.05
            let bar = NSRect(
                x: 5, y: inset + CGFloat(line) * lineHeight + (lineHeight - Self.barHeight) / 2,
                width: (bounds.width - 10) * share, height: Self.barHeight
            )
            NSBezierPath(roundedRect: bar, xRadius: Self.barHeight / 2, yRadius: Self.barHeight / 2).fill()
        }
    }
}
