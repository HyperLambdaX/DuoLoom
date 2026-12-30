import AppKit
import SwiftUI

/// Keeps application activation separate from the window's own responder chain.
protocol ReadingWindowActivating {
    func bringForward(_ window: NSWindow)
    func regularWindowWillClose(_ closing: NSWindow)
}

extension AppActivation: ReadingWindowActivating {}

/// Owns the single reading window: a standard resizable window with the English source
/// on the left and the Simplified Chinese translation on the right (SPEC §2.2).
final class ReadingWindowController: NSObject, NSWindowDelegate, NSSplitViewDelegate, DraftTextViewDelegate {
    let window: ReadingWindow
    let model: ReadingModel
    let sourceView: DraftTextView
    let outputView: OutputTextView
    let pin: WindowPin

    private let preferences: Preferences
    private let activation: any ReadingWindowActivating
    private let announcer: StatusAnnouncer
    private let feedbackAnnouncer: StatusAnnouncer
    private let splitView = ReadingSplitView()
    private let sourcePane: ReadingPaneView
    private let translationPane: ReadingPaneView
    private let note = ReadingNoteView()
    private let bottomBar: NSHostingController<ReadingBottomBar>
    private var splitRatio: Double
    private var isLayingOutPanes = false
    /// Shown and not closed since. `isVisible` is also false while the system hides the app.
    private(set) var isOpen = false

    init(
        model: ReadingModel, services: ServiceStore, preferences: Preferences,
        activation: any ReadingWindowActivating, privatePasteboard: NSPasteboard? = nil,
        openCompose: @escaping () -> Void = {}, openSettings: @escaping (SettingsTab?) -> Void
    ) {
        self.model = model
        self.preferences = preferences
        self.activation = activation
        pin = WindowPin(mode: .reading, preferences: preferences)
        splitRatio = preferences.readingSplitRatio ?? ReadingMetrics.defaultSplitRatio

        let font = NSFont.systemFont(ofSize: ReadingMetrics.fontSize)
        let source = DraftTextView.makeScrollable(font: font, lineSpacing: ReadingMetrics.lineSpacing)
        sourceView = source.textView
        let output = OutputTextView.makeScrollable(font: font, lineSpacing: ReadingMetrics.lineSpacing)
        outputView = output.textView

        let actions = ReadingActions()
        sourcePane = ReadingPaneView(
            header: NSHostingView(rootView: ReadingPaneHeader(title: "English") {
                ReadingPasteButton(model: model) { actions.pasteAndTranslate() }
            }),
            scrollView: source.scrollView, textView: source.textView, backgroundColor: .readingBackground
        )
        translationPane = ReadingPaneView(
            header: NSHostingView(rootView: ReadingPaneHeader(title: "Simplified Chinese") {
                ReadingCopyButton(model: model) { actions.copyTranslation() }
            }),
            scrollView: output.scrollView, textView: output.textView, note: note, backgroundColor: .readingTranslationBackground
        )
        bottomBar = NSHostingController(rootView: ReadingBottomBar(
            model: model, services: services, openServices: { openSettings(.services) }
        ))
        bottomBar.sizingOptions = []

        window = ReadingWindow(
            contentRect: NSRect(origin: .zero, size: ReadingMetrics.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        announcer = StatusAnnouncer(window: window) { [model] in
            let footer = model.footer
            guard footer.status == .none, let failure = model.failure else { return (footer.status, footer.finding) }
            return (.warning(failure), nil)
        }
        feedbackAnnouncer = StatusAnnouncer(window: window) { [model] in (model.feedback?.status ?? .none, nil) }
        super.init()

        actions.copyTranslation = { [weak self] in self?.model.copyTranslation() }
        actions.pasteAndTranslate = { [weak self] in self?.pasteAndTranslate() }
        pin.onChange = { [weak self] in self?.updateLevel() }

        configureTextViews(privatePasteboard: privatePasteboard)
        assembleWindow(actions: actions, openCompose: openCompose, openSettings: openSettings)
        model.session.onOutput = { [weak self] change in
            switch change {
            case .reset(let text): self?.outputView.setText(text)
            case .append(let text): self?.outputView.append(text)
            // Only the compose window keeps an old translation.
            case .outdate: break
            }
        }
        model.session.onReview = { [weak self] in self?.markFindings($0) }
        followModel()
    }

    /// The reason of a failure and the height of the bottom bar follow the state.
    private func followModel() {
        withObservationTracking {
            _ = (model.footer, model.failure)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.followModel()
                let failure = self.model.failure ?? ""
                if self.note.note.text != failure {
                    self.note.note.text = failure
                    self.note.scrollToTop()
                }
                self.window.contentView?.needsLayout = true
                self.translationPane.layoutContent()
            }
        }
    }

    private func markFindings(_ review: TranslationReview?) {
        sourceView.mark(review?.sourceMarks ?? [])
        outputView.mark(review?.translationMarks ?? [])
    }

    // MARK: Showing

    /// Shortcuts and menu commands put the keyboard in the source, ready for paste (W01). If
    /// another app has copied something since the user left, the whole source is selected, so that
    /// ⌘V replaces it and does not insert the new text into the old one (SPEC §2.3).
    /// Reopening from the Dock leaves an open window's responder and selection intact (W04).
    func show(keepingSelection: Bool = false) {
        if isOpen {
            let startsNextText = !keepingSelection && !window.isKeyWindow && !sourceView.isComposing
                && model.hasNewClipboard
            if window.isMiniaturized { window.deminiaturize(nil) }
            activation.bringForward(window)
            if !keepingSelection, window.firstResponder !== sourceView {
                window.makeFirstResponder(sourceView)
            }
            if startsNextText { sourceView.selectAll(nil) }
            return
        }
        isOpen = true
        restoreFrame()
        if !sourceView.string.isEmpty {
            sourceView.selectAll(nil)
        }
        activation.bringForward(window)
        window.makeFirstResponder(sourceView)
    }

    /// "Clear Both Windows".
    func clearContent() {
        sourceView.resetContent()
        outputView.setText("")
        model.reset()
    }

    // MARK: Commands

    @objc func copyTranslation(_ sender: Any?) {
        model.copyTranslation()
    }

    /// Replaces the whole source with the clipboard text as one undoable edit, resets both
    /// columns to the top once and translates immediately. Without usable text nothing
    /// changes (SPEC §2.2).
    func pasteAndTranslate() {
        guard let text = model.clipboardTextForPaste() else { return }
        sourceView.replaceAllText(with: text, cause: .paste)
        sourceView.scrollToBeginningOfDocument(nil)
        outputView.scrollToBeginningOfDocument(nil)
        window.makeFirstResponder(sourceView)
    }

    /// Keeps the window above other apps' windows while pinned (SPEC §2.4).
    private func updateLevel() {
        window.level = pin.isPinned ? .floating : .normal
    }

    // MARK: DraftTextViewDelegate

    func draftTextView(_ view: DraftTextView, didConfirm text: String, cause: DraftEditCause) {
        model.sourceDidChange(text, cause: cause)
    }

    func draftTextViewDidBeginComposition(_ view: DraftTextView) {
        model.compositionDidBegin()
    }

    func draftTextView(_ view: DraftTextView, didEndCompositionCancelled cancelled: Bool) {
        model.compositionDidEnd()
        // The text that came back is new to the layout and has lost its marks.
        if cancelled { markFindings(model.session.review) }
    }

    func draftTextView(_ view: DraftTextView, perform command: DraftKeyCommand) -> Bool {
        perform(command)
    }

    func draftTextViewDidChangeContentHeight(_ view: DraftTextView) {}

    /// Esc never closes this window and Return is an ordinary line break.
    private func perform(_ command: DraftKeyCommand) -> Bool {
        switch command {
        case .commandReturn:
            model.performCommandReturn()
            return true
        case .escape:
            model.performEscape()
            return true
        case .returnKey:
            return false
        }
    }

    // MARK: NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        model.windowDidLoseKeyboard()
    }

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        saveFrame()
        model.windowDidHide()
        activation.regularWindowWillClose(window)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        saveFrame()
    }

    func windowDidMove(_ notification: Notification) {
        guard window.isVisible else { return }
        saveFrame()
    }

    // MARK: NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        layoutPanes()
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        ReadingMetrics.minimumPaneWidth
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        splitView.bounds.width - splitView.dividerThickness - ReadingMetrics.minimumPaneWidth
    }

    func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        drawnRect.insetBy(dx: -4, dy: 0)
    }

    /// Any resize that is not our own ratio-based layout is the user moving the divider.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !isLayingOutPanes else { return }
        let available = splitView.bounds.width - splitView.dividerThickness
        guard available >= ReadingMetrics.minimumPaneWidth * 2 else { return }
        let ratio = Double(sourcePane.frame.width / available)
        guard abs(ratio - splitRatio) > 0.0005 else { return }
        splitRatio = ratio
        preferences.readingSplitRatio = ratio
    }

    /// Gives both columns the same width again.
    private func balanceColumns() {
        splitRatio = ReadingMetrics.defaultSplitRatio
        preferences.readingSplitRatio = splitRatio
        layoutPanes()
        splitView.needsDisplay = true
    }

    /// Keeps the stored ratio when the window is resized.
    private func layoutPanes() {
        isLayingOutPanes = true
        defer { isLayingOutPanes = false }
        let bounds = splitView.bounds
        let thickness = splitView.dividerThickness
        let available = max(bounds.width - thickness, 0)
        let minimum = min(ReadingMetrics.minimumPaneWidth, available / 2)
        let left = min(max((available * splitRatio).rounded(), minimum), available - minimum)
        sourcePane.frame = NSRect(x: 0, y: 0, width: left, height: bounds.height)
        translationPane.frame = NSRect(
            x: left + thickness, y: 0, width: available - left, height: bounds.height
        )
    }

    // MARK: Geometry persistence

    private func saveFrame() {
        guard !window.styleMask.contains(.fullScreen) else { return }
        preferences.readingWindowFrame = window.frame
    }

    /// Restores the last frame, limited to a currently available screen.
    private func restoreFrame() {
        let visibleFrames = NSScreen.screens.map(\.visibleFrame)
        if let saved = preferences.readingWindowFrame,
           let visibleFrame = WindowPlacement.bestVisibleFrame(for: saved, among: visibleFrames) {
            window.setFrame(WindowPlacement.clamp(saved, to: visibleFrame), display: false)
            return
        }
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        guard let visibleFrame = screen?.visibleFrame else { return }
        let size = ReadingMetrics.defaultSize
        let frame = NSRect(
            x: visibleFrame.midX - size.width / 2, y: visibleFrame.midY - size.height / 2,
            width: size.width, height: size.height
        )
        window.setFrame(WindowPlacement.clamp(frame, to: visibleFrame), display: false)
    }

    // MARK: Setup

    private func configureTextViews(privatePasteboard: NSPasteboard?) {
        sourceView.draftDelegate = self
        sourceView.returnInsertsNewline = true
        sourceView.placeholder = "Paste or type English text."
        sourceView.setAccessibilityLabel("English Source")
        sourceView.setAccessibilityPlaceholderValue(sourceView.placeholder)

        sourceView.privatePasteboard = privatePasteboard
        outputView.privatePasteboard = privatePasteboard
        sourceView.onClipboardWrite = { [weak self] in self?.model.selectionWasCopied() }
        outputView.onClipboardWrite = { [weak self] in self?.model.selectionWasCopied() }

        outputView.setAccessibilityLabel("Simplified Chinese Translation")
        outputView.commandHandler = { [weak self] command in
            self?.perform(command) ?? false
        }
    }

    private func assembleWindow(
        actions: ReadingActions, openCompose: @escaping () -> Void, openSettings: @escaping (SettingsTab?) -> Void
    ) {
        window.title = "Side-by-Side Translation"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        // Lets the window appear in the current Space, including another app's
        // full-screen Space, instead of switching Spaces (SPEC §7).
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        updateLevel()
        window.onCopyTranslationRequest = { actions.copyTranslation() }

        let titlebarButtons = NSHostingView(rootView: ReadingTitlebarButtons(
            pin: pin, openCompose: openCompose, openSettings: openSettings
        ))
        titlebarButtons.setFrameSize(titlebarButtons.fittingSize)
        window.useUnifiedTitlebar(NSToolbar(identifier: "Reading"), color: .readingBackground)
        // The content fills the whole window. `minSize` would come out higher with a toolbar.
        window.contentMinSize = ReadingMetrics.minimumSize
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = titlebarButtons
        window.addTitlebarAccessoryViewController(accessory)

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        splitView.onDividerDoubleClick = { [weak self] in self?.balanceColumns() }
        splitView.addSubview(sourcePane)
        splitView.addSubview(translationPane)

        window.contentView = ReadingContentView(splitView: splitView, bottomBar: bottomBar.view) { [bottomBar] width in
            bottomBar.sizeThatFits(in: NSSize(width: width, height: .greatestFiniteMagnitude)).height
        }
        layoutPanes()
        window.initialFirstResponder = sourceView
        NotificationCenter.default.addObserver(
            self, selector: #selector(applicationDidHide(_:)),
            name: NSApplication.didHideNotification, object: nil
        )
    }

    /// Hidden with the app, the window stops working on its text as if it were closed.
    @objc private func applicationDidHide(_ notification: Notification) {
        model.windowDidHide()
    }
}

/// Late-bound closures for the SwiftUI chrome of the reading window.
private final class ReadingActions {
    var copyTranslation: () -> Void = {}
    var pasteAndTranslate: () -> Void = {}
}
