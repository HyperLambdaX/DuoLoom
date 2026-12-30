import AppKit
import SwiftUI

/// Responder-chain actions shared by both translation windows.
@objc protocol TranslationWindowActions {
    func copyTranslation(_ sender: Any?)
}

/// Owns the single compose panel: placement, focus, the return target, and the wiring
/// between the editor, the model and the panel's size (SPEC §2.1, §7).
final class ComposePanelController: NSObject, NSWindowDelegate, DraftTextViewDelegate {
    let panel = ComposePanel()
    let model: ComposeModel
    let sourceView: DraftTextView
    let outputView: OutputTextView
    let pin: WindowPin

    private let contentView: ComposeContentView
    private let bottomBar: NSHostingController<ComposeBottomBar>
    private let placeholder: TranslationPlaceholderView
    private let note = TranslationNoteView()
    private let translationFade: ScrollFade
    private let singleSourceLineHeight: CGFloat
    private let singleTranslationLineHeight: CGFloat
    private var heldHeight = HeldHeight()
    private let preferences: Preferences
    private let activation: AppActivation
    private let announcer: StatusAnnouncer
    private var isApplyingLayout = false
    private var dragEnd: Task<Void, Never>?
    /// The top left corner as this controller last saw or set it. Anything else is a move of the user.
    private var knownCorner = CGPoint.zero
    /// Where the user dragged the panel, until that is saved.
    private var draggedTo: (corner: CGPoint, screen: NSScreen)?
    private static let translationLabel = "English Translation"

    init(
        model: ComposeModel, services: ServiceStore, preferences: Preferences, activation: AppActivation,
        privatePasteboard: NSPasteboard? = nil,
        openReading: @escaping () -> Void, openSettings: @escaping (SettingsTab?) -> Void
    ) {
        self.model = model
        self.preferences = preferences
        self.activation = activation
        pin = WindowPin(mode: .compose, preferences: preferences)

        let source = DraftTextView.makeScrollable(font: .systemFont(ofSize: ComposeMetrics.sourceFontSize))
        sourceView = source.textView
        let output = OutputTextView.makeScrollable(
            font: .systemFont(ofSize: ComposeMetrics.translationFontSize),
            lineSpacing: ComposeMetrics.translationLineSpacing
        )
        outputView = output.textView

        let topBar = NSHostingView(rootView: ComposeTopBar(
            model: model, services: services, pin: pin, openReading: openReading, openSettings: openSettings
        ))
        // The bottom bar's actions need the controller, which does not exist yet.
        let bottomBarActions = BottomBarActions()
        bottomBar = NSHostingController(rootView: ComposeBottomBar(
            model: model,
            performPrimaryAction: { shown in bottomBarActions.performPrimaryAction(shown) },
            copyTranslation: { bottomBarActions.copyTranslation() },
            openServices: { openSettings(.services) }
        ))
        topBar.sizingOptions = []
        bottomBar.sizingOptions = []

        // One line of text, measured on the still empty views (before vertical insets are applied).
        singleSourceLineHeight = sourceView.contentHeight
        singleTranslationLineHeight = outputView.contentHeight
        placeholder = TranslationPlaceholderView(
            lineHeight: singleTranslationLineHeight + ComposeMetrics.translationLineSpacing
        )
        translationFade = ScrollFade(output.scrollView, height: 38)
        contentView = ComposeContentView(
            topBar: topBar, sourceScrollView: source.scrollView, translationScrollView: output.scrollView,
            placeholder: placeholder, note: note, bottomBar: bottomBar.view
        )
        announcer = StatusAnnouncer(window: panel) { [model] in
            let footer = model.footer
            guard footer.status == .none, let failure = model.failure else { return (footer.status, footer.finding) }
            return (.warning(failure), nil)
        }
        super.init()

        bottomBarActions.performPrimaryAction = { [weak self] shown in
            guard let self else { return }
            let outcome = self.model.performPrimaryAction(shown)
            if outcome.opensServices { openSettings(.services) }
            self.apply(outcome)
        }
        bottomBarActions.copyTranslation = { [weak self] in
            self?.model.copyTranslation()
        }

        pin.onChange = { [weak self] in
            guard let self else { return }
            self.updateLevel(hasKeyboard: self.panel.isKeyWindow)
        }

        configureTextViews(privatePasteboard: privatePasteboard)
        assemblePanel(openSettings: openSettings)
        bindModel()
        observeEnvironment()
    }

    // MARK: Showing and hiding

    /// Opens the panel or, when it is already open, only focuses it. A panel the system hid
    /// is still open: it comes back with its draft, selection and round. If its text is finished,
    /// a summon starts the next one, as if the panel had been closed (SPEC §2.3, §4.2).
    ///
    /// The draft gets the keyboard, ready to type or paste (W01). With `keepingSelection`, for
    /// the Dock icon, the panel comes back as it is: text selected in the translation keeps the
    /// keyboard, so that ⌘C still copies it, and no new text starts.
    func show(keepingSelection: Bool = false) {
        if keepingSelection { model.userDidReturnToText() }
        let startsNextText = model.isFinished
        if model.round.isOpen, !startsNextText {
            // A previous selection can still be drawn in the inactive view. Only the
            // current responder owns Copy, and only within this open round.
            let keepOutput = keepingSelection && panel.firstResponder === outputView
                && outputView.selectedRange().length > 0
            focus(keepOutput ? outputView : sourceView)
            return
        }
        // With DuoLoom itself in front, the app of the finished text is still the one to go back to.
        let sourceApp: SourceApplication? = Self.frontmostExternalApplication() ?? (startsNextText ? model.sourceApp : nil)
        if startsNextText { model.panelDidClose() }
        placeForOpening()
        model.panelDidOpen(sourceApp: sourceApp)
        if !sourceView.string.isEmpty {
            sourceView.selectAll(nil)
        }
        focus(sourceView)
    }

    /// Esc, ⌘W or the close command: ends the round, keeps the draft in memory.
    func dismiss() {
        guard panel.isVisible else { return }
        model.panelDidClose()
        hidePanel()
        activation.composePanelDidHide(panel)
    }

    /// "Clear Both Windows".
    func clearContent() {
        sourceView.resetContent()
        outputView.setText("")
        heldHeight.reset()
        model.reset(panelIsVisible: panel.isVisible)
        relayout()
    }

    private func focus(_ editor: NSTextView) {
        // DuoLoom hides itself when it gives up the foreground (`AppActivation`). The
        // panel comes back without making DuoLoom the active app.
        if NSApp.isHidden {
            NSApp.unhideWithoutActivation()
        }
        updateLevel(hasKeyboard: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        if panel.firstResponder !== editor {
            panel.makeFirstResponder(editor)
        }
        if panel.firstResponder === sourceView {
            sourceView.inputContext?.activate()
        }
    }

    /// The panel floats while it has the keyboard. Once the user has gone elsewhere it
    /// floats only if it is pinned; otherwise it takes its place among the normal windows,
    /// below the one the user went to (SPEC §2.4).
    ///
    /// Only the level changes here. The window server keeps the windows in the order in
    /// which they last came to the front, so ordering the panel as well would put it back
    /// in front of the window the user just went to.
    private func updateLevel(hasKeyboard: Bool) {
        panel.isFloatingPanel = hasKeyboard || pin.isPinned
    }

    /// A hidden panel already has the level it opens with, so summoning it is a plain
    /// order-front without a level change.
    private func hidePanel() {
        panel.orderOut(nil)
        updateLevel(hasKeyboard: true)
    }

    private func apply(_ outcome: ComposeModel.ReturnOutcome) {
        guard outcome.collapses else { return }
        hidePanel()
        if let source = outcome.activate {
            source.activateOnce()
        } else {
            activation.composePanelDidHide(panel)
        }
    }

    /// The app in front when the panel opens, never DuoLoom itself.
    private static func frontmostExternalApplication() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        return app
    }

    // MARK: Responder chain

    @objc func copyTranslation(_ sender: Any?) {
        model.copyTranslation()
    }

    // MARK: DraftTextViewDelegate

    func draftTextView(_ view: DraftTextView, didConfirm text: String, cause: DraftEditCause) {
        if view.lastEditReplacedAll {
            heldHeight.reset()
        } else {
            heldHeight.adjustForConfirmedSource(
                sourceView.contentHeight, sourceLineHeight: singleSourceLineHeight,
                minimumTranslationLine: singleTranslationLineHeight + ComposeMetrics.textContainerInset.height * 2
            )
        }
        model.sourceDidChange(text, cause: cause, replacesAll: view.lastEditReplacedAll)
        relayout()
    }

    func draftTextViewDidBeginComposition(_ view: DraftTextView) {
        model.compositionDidBegin()
    }

    func draftTextView(_ view: DraftTextView, didEndCompositionCancelled cancelled: Bool) {
        model.compositionDidEnd(cancelled: cancelled)
        // The text that came back is new to the layout and has lost its marks.
        if cancelled { markFindings(model.session.review) }
    }

    func draftTextView(_ view: DraftTextView, perform command: DraftKeyCommand) -> Bool {
        perform(command)
    }

    func draftTextViewDidChangeContentHeight(_ view: DraftTextView) {
        relayout()
    }

    private func perform(_ command: DraftKeyCommand) -> Bool {
        switch command {
        case .returnKey:
            apply(model.performReturn())
        case .commandReturn:
            model.performCommandReturn()
        case .escape:
            dismiss()
        }
        return true
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        updateLevel(hasKeyboard: true)
        model.panelDidBecomeKey()
    }

    func windowDidResignKey(_ notification: Notification) {
        model.panelDidResignKey()
        if panel.isVisible {
            updateLevel(hasKeyboard: false)
        }
    }

    /// The keyboard left a window of DuoLoom, this one or another. If none of them has it once the
    /// change is through, it went to another app (SPEC §4.2). The app in front says nothing about
    /// that: the panel has the keyboard while another app stays in front.
    @objc private func keyboardDidLeaveWindow(_ notification: Notification) {
        guard model.round.isOpen else { return }
        Task { @MainActor [weak self] in
            if NSApp.keyWindow == nil { self?.model.userDidLeaveApp() }
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard !isApplyingLayout else { return }
        if dragEnd != nil {
            noteDrag()
        } else if !panel.isVisible {
            return
        } else if NSEvent.pressedMouseButtons & 1 == 0 {
            relayout()
        } else {
            noteDrag()
            waitForDragEnd()
        }
    }

    /// Text that grows can push the panel up during a drag. Only the moves in between are the user's.
    private func noteDrag() {
        guard panel.topLeft != knownCorner else { return }
        var screen = panel.screen
        if screen == nil {
            // The system may already have hidden the panel. Use the final frame, not the
            // pointer, which may be on another display by the time the drag settles.
            let screens = NSScreen.screens.filter { $0.frame.intersects(panel.frame) }
            let best = WindowPlacement.bestVisibleFrame(for: panel.frame, among: screens.map(\.visibleFrame))
            screen = screens.first { $0.visibleFrame == best }
        }
        guard let screen = screen ?? draggedTo?.screen else { return }
        knownCorner = panel.topLeft
        draggedTo = (knownCorner, screen)
    }

    /// performDrag hands tracking to the window server. It can return before release without
    /// delivering mouseUp or another move. Wait once per drag, then measure the content against
    /// the destination screen before clamping the frame, and remember a place the user chose, also
    /// if the panel is closed by then.
    private func waitForDragEnd() {
        finishDrag()
        dragEnd = Task { [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0, self != nil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(20))
            }
            // The last position can arrive after the release.
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled, let self else { return }
            self.finishDrag()
            if self.panel.isVisible { self.relayout() }
        }
    }

    /// Sample even an unreported last move before the panel is placed again. A delayed callback for
    /// this drag must not measure the next round or finish its drag (SPEC §7). Hiding the panel does
    /// not end the wait: the last position can still arrive.
    private func finishDrag() {
        guard let dragEnd else { return }
        dragEnd.cancel()
        self.dragEnd = nil
        noteDrag()
        guard let (corner, screen) = draggedTo else { return }
        draggedTo = nil
        guard let display = screen.displayID else { return }
        let area = screen.visibleFrame
        preferences.setComposePosition(CGPoint(x: corner.x - area.minX, y: area.maxY - corner.y), onDisplay: display)
    }

    // MARK: Layout

    private var targetVisibleFrame: NSRect? {
        (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
    }

    /// Places the panel on the screen under the pointer: where the user dragged it there, or centred
    /// in the upper part.
    func placeForOpening() {
        finishDrag()
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else { return }
        let width = WindowPlacement.composeWidth(in: visibleFrame)
        let anchor = WindowPlacement.composeAnchor(
            width: width, in: visibleFrame,
            dragged: screen?.displayID.flatMap { preferences.composePosition(onDisplay: $0) }
        )
        let height = panel.frame.height
        isApplyingLayout = true
        panel.setFrame(NSRect(x: anchor.x, y: anchor.y - height, width: width, height: height), display: false)
        knownCorner = panel.topLeft
        isApplyingLayout = false
        relayout(visibleFrame: visibleFrame)
    }

    /// Leading whitespace stays in the session until there is visible text to display.
    private var hasOutputText: Bool { (outputView.textStorage?.length ?? 0) > 0 }

    /// Resizes the panel to its content. The top edge stays where it is so the text being
    /// edited, the insertion point and the candidate window do not move.
    func relayout(visibleFrame: NSRect? = nil) {
        guard !isApplyingLayout, let visibleFrame = visibleFrame ?? targetVisibleFrame else { return }
        if dragEnd != nil { noteDrag() }
        isApplyingLayout = true
        defer { isApplyingLayout = false }

        let width = WindowPlacement.composeWidth(in: visibleFrame)
        let session = model.session, waits = session.awaitsTranslation
        let showsPlaceholder = session.isInFlight && !session.isComposing && !hasOutputText
        let needsOutput = hasOutputText || showsPlaceholder
        // The finished translation is still shown while the draft is being changed.
        let keepsOutput = !session.outdatedTranslation.isEmpty || session.isComposing && session.hasCompleteResult
        note.text = model.failure ?? ""
        let noteHeight = note.text.isEmpty ? 0 : note.height(forWidth: width - ComposeMetrics.horizontalMargin * 2)
        let bottomBarHeight = max(ComposeMetrics.bottomBarHeight, ceil(bottomBar.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)
        ).height))
        func layout() -> ComposeLayout {
            let sourceHeight = sourceView.contentHeight
            let natural = needsOutput ? outputView.contentHeight : 0
            let held = keepsOutput ? heldHeight.kept(natural) : heldHeight.wanted(natural, whileWaiting: waits)
            return ComposeLayout(ComposeLayout.Input(
                width: width, sourceContentHeight: sourceHeight,
                translationContentHeight: noteHeight > 0 ? natural : held,
                noteHeight: noteHeight, bottomBarHeight: bottomBarHeight,
                maximumHeight: floor(visibleFrame.height * ComposeMetrics.maximumHeightFraction)
            ))
        }
        // The first pass gives the text views their final width so heights can be measured.
        contentView.apply(layout(), showsPlaceholder: showsPlaceholder)
        let final = layout()
        contentView.apply(final, showsPlaceholder: showsPlaceholder)
        // Without the explanation of a failure: it goes away with the next edit or try. A translation
        // that is only kept is still the one the draft had when the height was recorded.
        if !keepsOutput {
            heldHeight.record(
                final.translation?.height ?? 0, natural: needsOutput ? outputView.contentHeight : 0,
                whileWaiting: waits, confirmedSourceHeight: sourceView.isComposing ? nil : sourceView.contentHeight
            )
        }

        let top = panel.frame.maxY
        var frame = NSRect(x: panel.frame.minX, y: top - final.totalHeight, width: width, height: final.totalHeight)
        frame = WindowPlacement.clamp(frame, to: visibleFrame)
        if frame != panel.frame {
            panel.setFrame(frame, display: true)
        }
        knownCorner = panel.topLeft
        panel.invalidateShadow()
    }

    // MARK: Setup

    private func configureTextViews(privatePasteboard: NSPasteboard?) {
        sourceView.draftDelegate = self
        sourceView.shouldNavigateWithTab = { NSApp.isFullKeyboardAccessEnabled }
        sourceView.placeholder = "Type or paste Chinese or mixed Chinese and English text."
        sourceView.textContainerInset = ComposeMetrics.textContainerInset
        sourceView.setAccessibilityLabel("Source Text")
        sourceView.setAccessibilityPlaceholderValue(sourceView.placeholder)

        sourceView.privatePasteboard = privatePasteboard
        outputView.privatePasteboard = privatePasteboard
        // A copied selection replaces the translation on the clipboard, also when it is the
        // whole translation (SPEC §4.2).
        sourceView.onClipboardWrite = { [weak self] in self?.model.selectionWasCopied() }
        outputView.onClipboardWrite = { [weak self] in self?.model.selectionWasCopied() }

        outputView.textContainerInset = ComposeMetrics.textContainerInset
        outputView.setAccessibilityLabel(Self.translationLabel)
        outputView.commandHandler = { [weak self] command in
            self?.perform(command) ?? false
        }
        // Typing while the translation has focus continues in the draft.
        outputView.typingHandler = { [weak self] event in
            guard let self, self.panel.makeFirstResponder(self.sourceView) else { return false }
            self.sourceView.keyDown(with: event)
            return true
        }
    }

    private func assemblePanel(openSettings: @escaping (SettingsTab?) -> Void) {
        if #available(macOS 26.0, *) {
            panel.contentView = GlassBackdropView(cornerRadius: ComposeMetrics.cornerRadius, content: contentView)
        } else {
            let backdrop = ComposeBackdropView(cornerRadius: ComposeMetrics.cornerRadius, content: contentView)
            let edge = PanelEdgeView(cornerRadius: ComposeMetrics.cornerRadius)
            edge.frame = backdrop.bounds
            edge.autoresizingMask = [.width, .height]
            backdrop.addSubview(edge)
            panel.contentView = backdrop
        }
        panel.delegate = self
        panel.initialFirstResponder = sourceView
        panel.onCloseRequest = { [weak self] in self?.dismiss() }
        panel.onSettingsRequest = { openSettings(nil) }
        panel.onCopyTranslationRequest = { [weak self] in self?.model.copyTranslation() }
        panel.onClick = { [weak self] in self?.model.userDidReturnToText() }
        panel.onDrag = { [weak self] in self?.waitForDragEnd() }
    }

    private func bindModel() {
        model.isOperationTarget = { [weak self] in self?.panel.isKeyWindow ?? false }
        model.session.onOutput = { [weak self] change in
            guard let self else { return }
            switch change {
            // The text is withdrawn before the session knows what comes next. The layout
            // follows once that is settled, so the panel does not collapse in between.
            case .reset(let text):
                self.outputView.setText(text)
                self.outputView.setAccessibilityLabel(Self.translationLabel)
            case .outdate:
                self.outputView.isOutdated = true
                self.outputView.setAccessibilityLabel("Previous Translation")
            case .append(let text):
                if self.hasOutputText {
                    self.outputView.append(text)
                } else {
                    // Publish the entire prefix once, including any earlier line breaks or indentation.
                    guard !text.isBlank else { return }
                    self.outputView.append(self.model.session.translation)
                }
                self.relayout()
            }
        }
        model.session.onReview = { [weak self] in self?.markFindings($0) }
        followModel()
    }

    /// Lays the panel out again when the state changes without a change of the text: a request
    /// starts, ends or fails, the style is switched, or the status needs another line.
    private func followModel() {
        withObservationTracking {
            _ = (model.session.phase, model.session.isComposing, model.session.awaitsTranslation, model.footer, model.failure)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.followModel()
                self.relayout()
            }
        }
    }

    private func markFindings(_ review: TranslationReview?) {
        sourceView.mark(review?.sourceMarks ?? [])
        outputView.mark(review?.translationMarks ?? [])
    }

    private func observeEnvironment() {
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(keyboardDidLeaveWindow(_:)),
            name: NSWindow.didResignKeyNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(menuDidEndTracking(_:)),
            name: NSMenu.didEndTrackingNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(applicationDidHide(_:)),
            name: NSApplication.didHideNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(applicationDidTerminate(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil
        )
    }

    /// The app was hidden while the panel was open (SPEC §4.2). macOS disables "Hide DuoLoom"
    /// for an app without a Dock icon, so this is rare. When DuoLoom hides itself to give up
    /// the foreground, the round is already over and nothing happens here. If the panel was
    /// summoned again before the notification arrived, the app is no longer hidden.
    @objc private func applicationDidHide(_ notification: Notification) {
        guard NSApp.isHidden else { return }
        // Another DuoLoom window can bring the whole app back, also this panel.
        updateLevel(hasKeyboard: !model.round.isOpen)
        model.panelDidHideImplicitly()
    }

    @objc private func applicationDidTerminate(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard let app, app == model.sourceApp as? NSRunningApplication else { return }
        model.sourceAppDidTerminate()
    }

    /// After a menu of the top bar closes, typing and pasting go to the draft, also if text in the
    /// translation was selected (SPEC §2.1), but only while the panel is still the key window. Focus
    /// the user moved elsewhere is not taken back. The menus that act on that selection, the context
    /// menu and the main menu, leave it alone.
    @objc private func menuDidEndTracking(_ notification: Notification) {
        guard panel.isVisible, panel.isKeyWindow, panel.firstResponder !== sourceView,
              var menu = notification.object as? NSMenu, menu !== outputView.contextMenu else { return }
        while let parent = menu.supermenu { menu = parent }
        guard menu !== NSApp.mainMenu else { return }
        panel.makeFirstResponder(sourceView)
    }

    @objc private func screenParametersDidChange(_ notification: Notification) {
        guard panel.isVisible else { return }
        relayout()
    }
}

private extension NSWindow {
    var topLeft: CGPoint { CGPoint(x: frame.minX, y: frame.maxY) }
}

private extension NSScreen {
    /// The same for a display after it was unplugged and after a restart.
    var displayID: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// Late-bound closures for the SwiftUI bottom bar.
private final class BottomBarActions {
    var performPrimaryAction: (ComposeModel.Footer.Action) -> Void = { _ in }
    var copyTranslation: () -> Void = {}
}
