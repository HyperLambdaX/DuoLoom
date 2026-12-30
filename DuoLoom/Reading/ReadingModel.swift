import Foundation
import Observation

/// State and commands of the reading window. It translates any non-empty text, keeps the
/// source tone (no writing style) and never writes the clipboard on its own (SPEC §2.2).
@Observable
final class ReadingModel {
    struct Footer: Equatable {
        var status: FooterStatus
        /// What the comparison with the source found.
        var finding: FooterFinding?
        /// The status covered by a temporary bottom-bar hint (e.g. copy failure), kept so the
        /// bar keeps its height and scroll positions near the end do not shift (SPEC §2.2).
        var coveredStatus: FooterStatus?
        var coveredFinding: FooterFinding?
        var canStop: Bool
        /// "Translate Again" sends the text in the window; "Paste & Translate" replaces it.
        var canRetry: Bool
        var canCopy: Bool
        /// Something in the settings has to change first.
        var showsSettingsButton: Bool
        /// The button whose symbol has the accent colour (SPEC §2.6).
        var recommended: Recommendation?
    }

    enum Recommendation {
        case paste
        case retry
        case settings
    }

    /// What came of a click, shown for a moment in the button that was clicked. The status stays as
    /// it is, so the bottom bar keeps its height (SPEC §2.2).
    enum Feedback {
        case copied
        case nothingToPaste

        var status: FooterStatus {
            switch self {
            case .copied: .success("Copied")
            case .nothingToPaste: .info("No text on the clipboard")
            }
        }
    }

    let session: TranslationSession

    private(set) var hint: FooterHint?
    private(set) var feedback: Feedback?

    /// Called after this window wrote, or tried to write, the clipboard: the translation or
    /// a selection in either column.
    @ObservationIgnored var onClipboardWrite: () -> Void = {}

    @ObservationIgnored private let pasteboard: PasteboardClient
    @ObservationIgnored private var changeCountWhenLeft: Int?
    @ObservationIgnored private let scheduler: DelayScheduler
    @ObservationIgnored private var hintExpiry: ScheduledWork?
    @ObservationIgnored private var feedbackExpiry: ScheduledWork?

    init(
        pasteboard: PasteboardClient, services: ServiceStore, provider: TranslationProvider,
        verifier: TranslationVerifier? = nil, scheduler: DelayScheduler
    ) {
        self.pasteboard = pasteboard
        self.scheduler = scheduler
        session = TranslationSession(
            mode: .reading, provider: provider, verifier: verifier, scheduler: scheduler,
            eligibility: { text in
                text.isBlank ? .blank : .eligible
            },
            requestContext: { RequestContext(model: services.model(for: .reading)) }
        )
    }

    var footer: Footer {
        var status: FooterStatus
        var finding: FooterFinding?
        switch session.phase {
        case .empty, .untranslatable, .ready, .debouncing:
            status = .none
        case .unconfigured:
            status = .info("Choose a translation service first")
        case .requesting, .streaming:
            status = .progress("Translating…")
        case .thinking:
            status = .progress("Thinking…")
        case .verifying:
            status = .progress("Checking…")
        case .completed:
            status = session.heldStatus ?? .success("Translated")
            finding = session.heldFinding ?? session.sideFinding
        case .stopped:
            status = session.interruptedStatus ?? .none
        case .failed:
            status = .none
        case .stale(.modelChanged):
            status = .info("Model changed")
        case .stale:
            status = .info("Translation canceled")
        }
        // As in the compose window: composing is ordinary typing, also when it ended a request.
        if session.isComposing, session.translation.isBlank || session.phase == .stopped {
            status = .none
        }
        var coveredStatus: FooterStatus?
        var coveredFinding: FooterFinding?
        if let hint {
            coveredStatus = status
            coveredFinding = finding
            status = hint.status
            finding = nil
        }
        var footer = Footer(
            status: status, finding: finding, coveredStatus: coveredStatus, coveredFinding: coveredFinding,
            canStop: session.isInFlight,
            canRetry: session.awaitsResubmit && !session.isComposing,
            canCopy: session.hasCompleteResult && !session.isComposing,
            showsSettingsButton: session.needsSettings && !session.isComposing
        )
        if footer.showsSettingsButton {
            footer.recommended = .settings
        } else if footer.canRetry {
            footer.recommended = .retry
        } else if session.phase == .empty, session.requestContext().model != nil {
            footer.recommended = .paste
        }
        return footer
    }

    var failure: String? { session.failureText }

    // MARK: Editing

    func sourceDidChange(_ text: String, cause: DraftEditCause) {
        clearTemporary()
        session.sourceDidChange(text, cause: cause == .paste ? .paste : .edit)
    }

    func compositionDidBegin() {
        clearTemporary()
        session.beginComposition()
    }

    func compositionDidEnd() {
        session.endComposition()
    }

    // MARK: Commands (SPEC §2.3)

    /// ⌘↩ translates valid text immediately and never duplicates an in-flight request.
    func performCommandReturn() {
        guard !session.isComposing else { return }
        clearTemporary()
        session.submit()
    }

    /// Esc handles exactly one layer: cancel the debounce or stop the request. When idle it
    /// does nothing. It never closes the window.
    func performEscape() {
        if session.phase == .debouncing {
            session.cancelDebounce()
        } else if session.isInFlight {
            session.stop()
        }
    }

    func stop() {
        session.stop()
    }

    /// Manual copy of the complete translation. The reading window has no automatic copy.
    @discardableResult
    func copyTranslation() -> Bool {
        guard session.hasCompleteResult, !session.isComposing else { return false }
        defer { onClipboardWrite() }
        guard pasteboard.writeString(session.translation) != nil else {
            showHint(.warning("Copy failed. Try again."))
            return false
        }
        showFeedback(.copied)
        return true
    }

    /// A selection of this window was copied or cut.
    func selectionWasCopied() {
        pasteboard.recordOwnWrite()
        onClipboardWrite()
    }

    func windowDidLoseKeyboard() {
        changeCountWhenLeft = pasteboard.changeCount
    }

    /// Another app has copied something since this window lost the keyboard. What DuoLoom wrote, such
    /// as a translation of the compose window, is no new text to read (SPEC §2.3). Compares counts
    /// and never reads the content.
    var hasNewClipboard: Bool {
        guard let changeCountWhenLeft else { return false }
        let count = pasteboard.changeCount
        return count != changeCountWhenLeft && count != pasteboard.ownChangeCount
    }

    /// Reads the clipboard for "Paste & Translate". This and the editor's own paste command are
    /// the only places where clipboard content is read.
    func clipboardTextForPaste() -> String? {
        guard let text = pasteboard.readString(), !text.isBlank else {
            showFeedback(.nothingToPaste)
            return nil
        }
        return text
    }

    func modelDidChange() {
        clearTemporary()
        session.invalidate(reason: .modelChanged)
    }

    /// ⌘W, the close button, or the system hid the app: cancels this window's work and keeps
    /// the draft in memory.
    func windowDidHide() {
        clearTemporary()
        session.suspend()
    }

    func reset() {
        clearTemporary()
        session.reset()
    }

    // MARK: Private

    private func showHint(_ status: FooterStatus) {
        clearHint()
        if feedback == .copied { clearFeedback() }
        hint = FooterHint(status: status)
        hintExpiry = scheduler.schedule(after: .seconds(3)) { [weak self] in self?.clearHint() }
    }

    private func showFeedback(_ newFeedback: Feedback) {
        if newFeedback == .copied { clearHint() }
        clearFeedback()
        feedback = newFeedback
        feedbackExpiry = scheduler.schedule(after: .seconds(3)) { [weak self] in self?.clearFeedback() }
    }

    private func clearHint() {
        hintExpiry?.cancel()
        hintExpiry = nil
        if hint != nil { hint = nil }
    }

    private func clearFeedback() {
        feedbackExpiry?.cancel()
        feedbackExpiry = nil
        if feedback != nil { feedback = nil }
    }

    /// Ends all temporary bottom-bar and button messages.
    private func clearTemporary() {
        clearHint()
        clearFeedback()
    }
}
