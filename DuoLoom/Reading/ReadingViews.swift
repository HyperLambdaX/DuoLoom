import AppKit
import SwiftUI

/// Fixed measurements of the reading window, in points (SPEC §2.2).
nonisolated enum ReadingMetrics {
    static let defaultSize = NSSize(width: 960, height: 620)
    static let minimumSize = NSSize(width: 680, height: 400)
    static let minimumPaneWidth: CGFloat = 260
    static let defaultSplitRatio = 0.5

    static let headerHeight: CGFloat = 44
    /// With a long status the bar grows.
    static let bottomBarHeight: CGFloat = 54
    /// Distance of the bars' controls from the window's edge. The controls on the right share it.
    static let barMargin: CGFloat = 12
    static let controlHeight: CGFloat = 30
    static let barFontSize: CGFloat = 13
    static let modelMenuMaximumWidth: CGFloat = 270
    /// Wide enough for what the buttons say after a click, so that they keep their width.
    static let pasteButtonWidth: CGFloat = 160
    static let copyButtonWidth: CGFloat = 94
    static let textInset: CGFloat = 15
    static let fontSize: CGFloat = 15
    static let lineSpacing: CGFloat = 6
    /// About one and a half lines.
    static let fadeHeight: CGFloat = 36
    static let noteGap: CGFloat = 10
    /// The part of a column an explanation can always have next to a long text.
    static let noteShare: CGFloat = 0.4

    /// Left and right margin of the texts and the column titles: 20 pt at the smallest width of the
    /// window, 24 pt at the default one.
    static func margin(windowWidth: CGFloat) -> CGFloat {
        min(max(20 + ((windowWidth - minimumSize.width) / 70).rounded(), 20), 24)
    }
}

/// The way to the compose window, and the pin and settings buttons, shown at the trailing edge of
/// the title bar.
struct ReadingTitlebarButtons: View {
    let pin: WindowPin
    let openCompose: () -> Void
    let openSettings: (SettingsTab?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            // The shape of the window it opens, as "Open Reader" in the compose window has it.
            IconButton(
                systemName: "rectangle.split.1x2", label: HotKeyAction.compose.title, size: 14, side: 28, action: openCompose
            )
            HStack(spacing: 4) {
                PinButton(pin: pin, size: 14, side: 26)
                IconButton(systemName: "gearshape", label: "Settings", size: 14, side: 26) { openSettings(nil) }
            }
            .padding(2)
            .controlGroup()
        }
        .padding(.trailing, ReadingMetrics.barMargin)
        .padding(.leading, 4)
    }
}

/// Column title and the button that belongs to the column.
struct ReadingPaneHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        // The title of the translation just fits beside its button in the narrowest column.
        HStack(spacing: 0) {
            Text(title)
                .font(.system(size: ReadingMetrics.barFontSize, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
        }
        .lineLimit(1)
        .padding(.trailing, ReadingMetrics.barMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Symbol and title of a button of the reading window. Its symbols are of different heights, which
/// must not show in the height of the buttons.
private struct ReadingButtonLabel: View {
    var systemName: String?
    let title: String
    var tint: Color?
    var renderingMode: SymbolRenderingMode?

    var body: some View {
        BarButtonLabel {
            HStack(spacing: 6) {
                if let systemName {
                    let symbol = Image(systemName: systemName)
                        .symbolRenderingMode(renderingMode)
                        .frame(height: 16)
                    if let tint { symbol.foregroundStyle(tint) } else { symbol }
                }
                Text(title).fontWeight(.medium)
            }
        }
        .font(.system(size: ReadingMetrics.barFontSize))
    }
}

/// "Paste & Translate" next to the title of the source column. It takes the whole clipboard, so it
/// belongs to that column.
struct ReadingPasteButton: View {
    let model: ReadingModel
    let action: () -> Void

    var body: some View {
        let isEmptyHanded = model.feedback == .nothingToPaste
        Button(action: action) {
            ReadingButtonLabel(
                systemName: isEmptyHanded ? "exclamationmark.triangle.fill" : "doc.on.clipboard",
                title: isEmptyHanded ? "No text to paste" : "Paste & Translate",
                tint: isEmptyHanded ? .orange : model.footer.recommended == .paste ? Color(nsColor: .accentSymbol) : nil,
                renderingMode: isEmptyHanded ? nil : .hierarchical
            )
            .frame(maxWidth: .infinity)
        }
        .barButton(isProminent: false)
        .controlSize(.large)
        .frame(width: ReadingMetrics.pasteButtonWidth)
        .accessibilityLabel("Paste & Translate")
        .accessibilityHint("Replace the source with the clipboard text and translate it now")
    }
}

/// "Copy" next to the title of the translation column.
struct ReadingCopyButton: View {
    let model: ReadingModel
    let action: () -> Void

    var body: some View {
        let isCopied = model.feedback == .copied
        Button(action: action) {
            ReadingButtonLabel(
                systemName: isCopied ? "checkmark" : "square.on.square", title: isCopied ? "Copied" : "Copy",
                tint: isCopied ? Color(nsColor: .confirmingSymbol) : nil
            )
            .frame(maxWidth: .infinity)
        }
        .barButton(isProminent: false)
        .controlSize(.large)
        .frame(width: ReadingMetrics.copyButtonWidth)
        .disabled(!model.footer.canCopy)
        .accessibilityLabel("Copy Translation")
    }
}

/// Bottom bar: model and status, and on the right what the state asks for. No button is filled with
/// the accent colour; the recommended one has a symbol in it (SPEC §2.6).
struct ReadingBottomBar: View {
    let model: ReadingModel
    let services: ServiceStore
    let openServices: () -> Void

    var body: some View {
        let footer = model.footer
        HStack(spacing: 12) {
            WidthLimit(width: ReadingMetrics.modelMenuMaximumWidth) {
                ModelMenu(mode: .reading, services: services, fontSize: ReadingMetrics.barFontSize, manage: openServices)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .padding(.horizontal, 12)
                .frame(height: ReadingMetrics.controlHeight)
                .controlGroup()
            }
            .layoutPriority(1)
            // A long status wraps in the room that is left. When a temporary hint covers it,
            // the hidden status keeps the bar from shrinking and shifting scroll positions near the end.
            ZStack(alignment: .leading) {
                if let covered = footer.coveredStatus {
                    StatusLabel(
                        status: covered, finding: footer.coveredFinding, fontSize: ReadingMetrics.barFontSize,
                        successTint: .mint, lineLimit: 4, alignsWarningWithFirstLine: true
                    )
                    .opacity(0)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
                StatusLabel(
                    status: footer.status, finding: footer.finding, fontSize: ReadingMetrics.barFontSize,
                    successTint: .mint, lineLimit: 4, alignsWarningWithFirstLine: true
                )
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if footer.canStop { button("Stop", action: model.stop) }
                if footer.canRetry {
                    let symbol = footer.recommended == .retry ? "arrow.counterclockwise" : nil
                    button("Translate Again", systemName: symbol, action: model.performCommandReturn)
                }
                if footer.showsSettingsButton { button("Settings…", systemName: "gearshape", action: openServices) }
            }
            .layoutPriority(2)
        }
        .frame(minHeight: ReadingMetrics.controlHeight)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .padding(.horizontal, ReadingMetrics.barMargin)
        .frame(maxWidth: .infinity)
    }

    /// Only a recommended button has a symbol.
    private func button(_ title: String, systemName: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { ReadingButtonLabel(systemName: systemName, title: title, tint: Color(nsColor: .accentSymbol)) }
            .barButton(isProminent: false)
            .controlSize(.large)
            .fixedSize()
    }
}

/// The explanation of a failure in the translation column. One that is longer than its room scrolls
/// by itself, so it can always be read to its end and never covers the bottom bar (SPEC §2.2).
final class ReadingNoteView: NSView {
    private static let fadeHeight: CGFloat = 18
    let note = TranslationNoteView()
    let scrollView = NSScrollView()
    private let line = NSBox()
    private let fade: ScrollFade

    var margin: CGFloat = 0

    /// Sets the note apart from a text that scrolls above it.
    var showsLine: Bool {
        get { !line.isHidden }
        set { line.isHidden = !newValue }
    }

    init() {
        let content = FlippedView()
        content.addSubview(note)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = content
        fade = ScrollFade(scrollView, height: Self.fadeHeight)
        super.init(frame: .zero)
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = .separatorColor
        addSubview(scrollView)
        addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// The height that shows all of it, with the room above and below.
    func height(forWidth width: CGFloat) -> CGFloat {
        note.height(forWidth: max(width - margin * 2, 0)) + ReadingMetrics.noteGap * 2
    }

    override func layout() {
        super.layout()
        line.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
        let width = max(bounds.width - margin * 2, 0), needed = height(forWidth: bounds.width)
        scrollView.documentView?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: needed)
        note.frame = NSRect(x: margin, y: ReadingMetrics.noteGap, width: width, height: needed - ReadingMetrics.noteGap * 2)
        scrollView.frame = bounds
        fade.update()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        fade.update()
    }

    /// A new explanation starts at its beginning.
    func scrollToTop() {
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}

/// One column of the reading window: a header, a hairline and a scrolling text view. The text ends
/// above the bottom bar, which lies on the column. A note can stand below the text.
final class ReadingPaneView: NSView {
    private let header: NSView
    private let scrollView: NSScrollView
    private let textView: NSTextView
    private let note: ReadingNoteView?
    private let hairline = NSBox()
    private let backgroundColor: NSColor
    private let fade: ScrollFade

    var bottomInset: CGFloat = 0 {
        didSet { if bottomInset != oldValue { layoutContent() } }
    }

    /// Left and right margin of the title and the text.
    var margin: CGFloat = 24 {
        didSet { if margin != oldValue { layoutContent() } }
    }

    init(header: NSView, scrollView: NSScrollView, textView: NSTextView, note: ReadingNoteView? = nil, backgroundColor: NSColor) {
        self.header = header
        self.scrollView = scrollView
        self.textView = textView
        self.note = note
        self.backgroundColor = backgroundColor
        fade = ScrollFade(scrollView, height: ReadingMetrics.fadeHeight)
        super.init(frame: .zero)
        wantsLayer = true
        scrollView.automaticallyAdjustsContentInsets = false
        hairline.boxType = .custom
        hairline.borderWidth = 0
        hairline.fillColor = .separatorColor
        note?.isHidden = true
        for view in [scrollView, note, header, hairline].compactMap(\.self) {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = backgroundColor.cgColor
        fade.update()
    }

    override func layout() {
        super.layout()
        layoutContent()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        layoutContent()
    }

    /// A text that was scrolled to its end stays there when the bottom bar or the note takes more room:
    /// its last line would otherwise slip below the edge (SPEC §2.2).
    func layoutContent() {
        let wasAtEnd = isScrolledToEnd
        let headerHeight = ReadingMetrics.headerHeight
        header.frame = NSRect(x: margin, y: 0, width: max(bounds.width - margin, 0), height: headerHeight)
        hairline.frame = NSRect(x: 0, y: headerHeight - 1, width: bounds.width, height: 1)
        let inset = NSSize(width: margin - 5, height: ReadingMetrics.textInset)
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        let area = NSRect(
            x: 0, y: headerHeight, width: bounds.width, height: max(bounds.height - headerHeight - bottomInset, 0)
        )
        // Reflow at the new width before measuring the note. Temporarily giving the text
        // the full height would clamp a scroll position just above the end of the text.
        if scrollView.frame.width != area.width { scrollView.frame.size.width = area.width }
        let reserved = placeNote(in: area)
        scrollView.frame = NSRect(x: area.minX, y: area.minY, width: area.width, height: area.height - reserved)
        if wasAtEnd { scrollToEnd() }
    }

    /// The note follows the text. If both do not fit, it stays above the bottom bar and has the room
    /// the text leaves, or a fixed share of the column if the text is long. The rest of either scrolls.
    /// Returns the height to reserve below the text when the two must scroll independently.
    private func placeNote(in area: NSRect) -> CGFloat {
        guard let note else { return 0 }
        note.isHidden = note.note.text.isEmpty
        guard !note.isHidden else { return 0 }
        note.margin = margin
        let needed = note.height(forWidth: area.width)
        let text = textView.string.isEmpty ? 0 : textView.contentHeight
        // Between a text and the note there is no more than the gap the note itself has.
        let start = text > 0 ? text - ReadingMetrics.textInset : ReadingMetrics.textInset - ReadingMetrics.noteGap
        let fits = start + needed <= area.height
        note.showsLine = text > 0 && !fits
        var frame = NSRect(x: 0, y: area.minY + start, width: area.width, height: needed)
        if !fits {
            frame.size.height = text > 0
                ? min(needed, max(area.height * ReadingMetrics.noteShare, area.height - text).rounded(.down)) : min(needed, area.height)
            frame.origin.y = area.maxY - frame.height
        }
        note.frame = frame
        note.needsLayout = true
        return fits ? 0 : frame.height
    }

    private var isScrolledToEnd: Bool {
        let shown = scrollView.contentView.bounds
        return shown.minY > 0 && textView.frame.maxY - shown.maxY < 1
    }

    private func scrollToEnd() {
        // Lays the text out, so that its height is the one at the present width.
        _ = textView.contentHeight
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(textView.frame.maxY - clip.bounds.height, 0)))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// Content of the reading window: the backdrop, the split view below the title bar, and the bottom
/// bar on top of both columns. Frames are set by hand; mixing Auto Layout with the delegate-driven
/// split view lets the panes' initial zero width collapse the whole window.
final class ReadingContentView: NSView {
    private let backdrop = WindowBackdropView(color: .readingBackground)
    private let splitView: ReadingSplitView
    private let bottomBar: NSView
    private let barHeight: (CGFloat) -> CGFloat

    /// `barHeight` is the height the bar needs at a width.
    init(splitView: ReadingSplitView, bottomBar: NSView, barHeight: @escaping (CGFloat) -> CGFloat) {
        self.splitView = splitView
        self.bottomBar = bottomBar
        self.barHeight = barHeight
        super.init(frame: NSRect(origin: .zero, size: ReadingMetrics.defaultSize))
        for view in [backdrop, splitView, bottomBar] {
            addSubview(view)
        }
        layoutContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        layoutContent()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        layoutContent()
    }

    private func layoutContent() {
        let top = safeAreaInsets.top, bar = max(ReadingMetrics.bottomBarHeight, ceil(barHeight(bounds.width)))
        backdrop.frame = bounds
        splitView.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        splitView.bottomInset = bar
        let margin = ReadingMetrics.margin(windowWidth: bounds.width)
        for case let pane as ReadingPaneView in splitView.subviews { (pane.margin, pane.bottomInset) = (margin, bar) }
        bottomBar.frame = NSRect(x: 0, y: bounds.height - bar, width: bounds.width, height: bar)
    }
}

/// The reading window. ⇧⌘C is handled here so it works the same whether or not the main
/// menu is consulted for the event.
final class ReadingWindow: NSWindow {
    var onCopyTranslationRequest: () -> Void = {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.isCopyTranslationShortcut {
            onCopyTranslationRequest()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Two-column split. The line between the columns starts at the hairline below the column titles
/// and fades out with the text above the bottom bar.
final class ReadingSplitView: NSSplitView {
    var onDividerDoubleClick: () -> Void = {}

    /// Clicks elsewhere go to the columns.
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDividerDoubleClick() } else { super.mouseDown(with: event) }
    }

    var bottomInset: CGFloat = 0 {
        didSet { if bottomInset != oldValue { needsDisplay = true } }
    }

    override var dividerThickness: CGFloat { 1 }

    override func drawDivider(in rect: NSRect) {
        NSColor.readingBackground.setFill()
        rect.fill()
        // NSSplitView is flipped: the column titles are at the top of `rect`.
        let top = rect.minY + ReadingMetrics.headerHeight - 1, bottom = rect.maxY - bottomInset
        let fade = min(ReadingMetrics.fadeHeight, max(bottom - top, 0))
        NSColor.separatorColor.setFill()
        NSRect(x: rect.minX, y: top, width: rect.width, height: max(bottom - fade - top, 0)).fill(using: .sourceOver)
        NSGradient(starting: .separatorColor, ending: .separatorColor.withAlphaComponent(0))?
            .draw(in: NSRect(x: rect.minX, y: bottom - fade, width: rect.width, height: fade), angle: 90)
    }
}
