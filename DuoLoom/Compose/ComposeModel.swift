import Foundation
import Observation

/// State and commands of the compose window that go beyond a plain translation session:
/// the writing style, the clipboard round, the copy receipt, the return target and the
/// bottom bar (SPEC §2.3, §4.2).
@Observable
final class ComposeModel {
    struct Footer: Equatable {
        enum Action: Equatable {
            case translate
            case stop
            case retranslate
            case copy
            case returnToSource
            case collapse
            case setUpProvider

            var title: String {
                switch self {
                case .translate: "Translate"
                case .stop: "Stop"
                case .retranslate: "Translate Again"
                case .copy: "Copy"
                case .returnToSource: "Return to App"
                case .collapse: "Dismiss"
                case .setUpProvider: "Set Up Provider"
                }
            }

            /// The full name, for the tooltip and VoiceOver.
            var name: String { self == .copy ? "Copy Translation" : title }

            var shortcut: String? {
                switch self {
                case .translate, .retranslate, .returnToSource, .collapse: "↩"
                case .copy: "⇧⌘C"
                case .stop, .setUpProvider: nil
                }
            }
        }

        var status: FooterStatus
        /// What the comparison with the source found.
        var finding: FooterFinding?
        var action: Action
        var isActionEnabled: Bool
        /// The translation is held for the user to look at.
        var asksForCheck = false
        /// The secondary copy button, hidden while copying is the primary action.
        var showsCopyButton: Bool
        /// The failure is about the settings, so they are one click away.
        var showsSettingsButton = false

        /// The action is the recommended next step and gets the accent colour (SPEC §2.6).
        var isActionProminent: Bool { isActionEnabled && action != .stop && !asksForCheck }
    }

    /// What the panel should do after a Return press or a primary button click.
    struct ReturnOutcome {
        var collapses = false
        var opensServices = false
        var activate: SourceApplication?

        static var stay: ReturnOutcome { ReturnOutcome() }
    }

    /// What an automatic copy must still match when its request completes (SPEC §3.3).
    private struct AutoCopyTicket {
        let requestID: Int
        let roundID: Int
        let switchRevision: Int
    }

    /// Rechecking the clipboard drops the receipt immediately. Return still needs to know
    /// why this result needs another copy, even if the panel has already regained focus.
    private enum CopyState: Equatable {
        case none
        case copied(CopyReceipt)
        case clipboardChanged(resultID: Int)
    }

    let session: TranslationSession

    private(set) var style: ComposeStyle
    /// Runtime-only counter that changes with every style switch (SPEC §5.2).
    private(set) var styleRevision = 0
    /// "Auto-Copy English" in the settings.
    private(set) var autoCopiesEnglish: Bool
    private(set) var round = ClipboardRound()
    private var copyState = CopyState.none
    var receipt: CopyReceipt? {
        guard case .copied(let receipt) = copyState else { return nil }
        return receipt
    }
    private(set) var hint: FooterHint?
    private(set) var sourceApp: SourceApplication?
    /// The draft was submitted or its translation copied by hand in this round. A restored draft is
    /// not handled yet: its style is chosen for the next text (SPEC §2.3).
    @ObservationIgnored private var isDraftHandled = false

    /// Whether the compose panel is currently the key window.
    @ObservationIgnored var isOperationTarget: () -> Bool = { false }
    /// Full-translation writes by this window since launch, for tests and diagnostics.
    @ObservationIgnored private(set) var clipboardWriteCount = 0

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let pasteboard: PasteboardClient
    @ObservationIgnored private let scheduler: DelayScheduler
    @ObservationIgnored private var hintExpiry: ScheduledWork?
    /// Changes with every flip of the switch, so a request started before one never copies.
    @ObservationIgnored private var autoCopyRevision = 0
    @ObservationIgnored private var autoCopyTicket: AutoCopyTicket?

    init(
        preferences: Preferences, pasteboard: PasteboardClient, services: ServiceStore,
        provider: TranslationProvider, verifier: TranslationVerifier? = nil, scheduler: DelayScheduler
    ) {
        self.preferences = preferences
        self.pasteboard = pasteboard
        self.scheduler = scheduler
        style = preferences.composeStyle
        autoCopiesEnglish = preferences.autoCopiesEnglish
        session = TranslationSession(
            mode: .compose, provider: provider, verifier: verifier, scheduler: scheduler,
            eligibility: { text in
                switch ComposeGate.evaluate(text) {
                case .blank: .blank
                case .noChinese: .rejected
                case .translatable: .eligible
                }
            },
            requestContext: { RequestContext(model: services.model(for: .compose)) }
        )
        session.requestContext = { [unowned self] in
            RequestContext(model: services.model(for: .compose), style: self.style, styleRevision: self.styleRevision)
        }
        session.onStart = { [weak self] requestID in self?.requestDidStart(requestID) }
        session.onComplete = { [weak self] resultID in self?.resultDidComplete(resultID) }
    }

    // MARK: Bottom bar

    var hasCurrentReceipt: Bool {
        guard let receipt, session.hasCompleteResult else { return false }
        return receipt.resultID == session.completedResultID
            && receipt.changeCount == pasteboard.changeCount
    }

    var footer: Footer {
        var footer = Footer(status: .none, action: .translate, isActionEnabled: true, showsCopyButton: false)
        switch session.phase {
        case .empty:
            footer.isActionEnabled = false
        case .untranslatable:
            footer.status = .info("No Chinese text detected")
            footer.isActionEnabled = false
        case .unconfigured:
            footer.status = .info("Choose a translation service first")
            footer.action = .setUpProvider
        case .ready, .debouncing:
            break
        case .requesting, .streaming:
            footer.status = .progress("Translating…")
            footer.action = .stop
        case .thinking:
            footer.status = .progress("Thinking…")
            footer.action = .stop
        case .verifying:
            footer.status = .progress("Checking…")
            footer.action = .stop
        case .stopped, .failed:
            footer.status = session.phase == .stopped ? session.interruptedStatus ?? .none : .none
            footer.action = .retranslate
            footer.showsSettingsButton = session.needsSettings
        case .stale(let reason):
            switch reason {
            case .styleChanged: footer.status = .info("Style changed")
            case .modelChanged: footer.status = .info("Model changed")
            case .interrupted: footer.status = .info("Translation canceled")
            }
            footer.action = .retranslate
        case .completed:
            if hasCurrentReceipt {
                footer.status = .success("Copied")
                footer.finding = session.sideFinding
                footer.action = hasReturnTarget ? .returnToSource : .collapse
                footer.showsCopyButton = true
            } else {
                footer.status = session.heldStatus ?? .info("Translation ready, not copied")
                footer.finding = session.heldFinding ?? session.sideFinding
                footer.action = .copy
                footer.asksForCheck = session.heldStatus != nil
            }
        }
        if session.isComposing {
            footer.isActionEnabled = false
            footer.showsCopyButton = false
            footer.showsSettingsButton = false
            // Composing ends a request. That is ordinary typing and not something to report
            // (SPEC §2.1). If it is cancelled, the bar says how to go on.
            if session.translation.isBlank || session.phase == .stopped {
                footer.status = .none
                footer.action = .translate
            }
        }
        if let hint, !hint.endsWithRequest || session.isInFlight {
            footer.status = hint.status
            footer.finding = nil
        }
        return footer
    }

    var failure: String? { session.failureText }

    private var hasReturnTarget: Bool {
        sourceApp.map { !$0.isTerminated } ?? false
    }

    // MARK: Style and model

    /// Switching keeps the draft and does not touch the clipboard. A draft that is being
    /// worked on is translated again at once; what happens is decided by the state before the
    /// switch (SPEC §2.3). Reselecting the current style changes nothing.
    func selectStyle(_ newStyle: ComposeStyle) {
        guard newStyle != style, !session.isComposing else { return }
        let translatesAgain = session.isInFlight || (session.hasCompleteResult && isDraftHandled)
        styleRevision += 1
        style = newStyle
        preferences.composeStyle = newStyle
        copyState = .none
        clearHint()
        session.invalidate(reason: .styleChanged)
        // Not a submission of its own: the baseline stays, so the result never takes the place of
        // something copied since the last one (SPEC §4.2).
        if translatesAgain { session.submit() }
    }

    func modelDidChange() {
        copyState = .none
        clearHint()
        session.invalidate(reason: .modelChanged)
    }

    // MARK: Auto-Copy English

    /// A request that was under way at a flip of the switch never copies. Turning it on brings
    /// nothing back; the next submission follows the switch as it is then (SPEC §4.2).
    func setAutoCopiesEnglish(_ isOn: Bool) {
        guard isOn != autoCopiesEnglish else { return }
        autoCopyRevision += 1
        autoCopiesEnglish = isOn
        preferences.autoCopiesEnglish = isOn
    }

    // MARK: Editing

    /// An edit or a paste only changes the draft. `replacesAll` is true when another text took the
    /// place of the whole draft; the old translation is then of no use for comparison.
    func sourceDidChange(_ text: String, cause: DraftEditCause, replacesAll: Bool = false) {
        clearHint()
        copyState = .none
        isDraftHandled = false
        round.translationWasWithdrawn()
        session.sourceDidChange(text, cause: cause == .paste ? .paste : .edit, replacesAll: replacesAll)
    }

    func compositionDidBegin() {
        clearHint()
        session.beginComposition()
    }

    func compositionDidEnd(cancelled: Bool) {
        session.endComposition()
        if cancelled {
            recheckClipboard()
        }
    }

    /// A selection of this window was copied or cut.
    func selectionWasCopied() {
        pasteboard.recordOwnWrite()
        recheckClipboard()
    }

    /// The clipboard may have changed, for example because the reading window copied. The bottom bar
    /// drops "copied" at once.
    func recheckClipboard() {
        if let receipt, receipt.changeCount != pasteboard.changeCount {
            copyState = .clipboardChanged(resultID: receipt.resultID)
        }
    }

    // MARK: Panel lifecycle

    /// The translation was copied and the user has gone elsewhere since, so this text is done. The
    /// next summon starts another one, as if the panel had been closed (SPEC §4.2). It does not
    /// matter whether the clipboard has changed in the meantime or the panel has the keyboard again.
    var isFinished: Bool { round.isFinished && !session.isComposing }

    /// A fresh open: first time, after the previous round was closed, or for the next text.
    func panelDidOpen(sourceApp: SourceApplication?) {
        self.sourceApp = sourceApp
        copyState = .none
        isDraftHandled = false
        clearHint()
        round.open()
    }

    /// Esc, ⌘W or the close command: ends the round and keeps the draft in memory.
    func panelDidClose() {
        endRound()
    }

    /// The system hid the app while the panel was open. The round stays open, and coming back into
    /// view neither starts a new one nor resumes any work.
    func panelDidHideImplicitly() {
        guard round.isOpen else { return }
        panelDidResignKey()
        sourceApp = nil
        session.suspend()
    }

    /// The return target quit, so the button no longer offers to go back to it.
    func sourceAppDidTerminate() {
        sourceApp = nil
    }

    /// The user went on to another app, from the panel or from another window of DuoLoom. Moving
    /// between DuoLoom's own windows is no such change (SPEC §4.2, §7).
    func userDidLeaveApp() {
        guard round.isOpen else { return }
        sourceApp = nil
    }

    /// While the input method is composing, this text is still being written.
    func panelDidResignKey() {
        if !session.isComposing { round.leave() }
    }

    /// A click in the panel, or the Dock icon that brought it back. Unlike a keyboard that came back
    /// by itself, this says that the user goes on with the text.
    func userDidReturnToText() {
        round.resume()
    }

    func panelDidBecomeKey() {
        guard round.isOpen else { return }
        recheckClipboard()
    }

    /// "Clear Both Windows": the caller clears the editor; this drops everything else.
    func reset(panelIsVisible: Bool) {
        session.reset()
        copyState = .none
        sourceApp = nil
        isDraftHandled = false
        clearHint()
        if panelIsVisible {
            round.open()
        } else {
            round.close()
        }
    }

    // MARK: Commands (SPEC §2.3)

    func performReturn() -> ReturnOutcome {
        guard !session.isComposing else { return .stay }
        switch session.phase {
        case .empty, .untranslatable:
            return .stay
        case .unconfigured:
            showHint("Click Set Up Provider to choose a service")
            return .stay
        case .ready, .debouncing, .stopped, .failed, .stale:
            submitExplicitly()
            return .stay
        case .requesting, .thinking, .streaming, .verifying:
            showHint("Still translating…", endsWithRequest: true)
            return .stay
        case .completed:
            recheckClipboard()
            guard let receipt, receipt.resultID == session.completedResultID else {
                if case .clipboardChanged(let resultID) = copyState, resultID == session.completedResultID {
                    showHint("Clipboard changed. Copy the translation again.", isWarning: true)
                } else {
                    showHint("Copy the translation first (⇧⌘C)")
                }
                return .stay
            }
            let target = sourceApp.flatMap { $0.isTerminated ? nil : $0 }
            endRound()
            return ReturnOutcome(collapses: true, activate: target)
        }
    }

    func performCommandReturn() {
        guard !session.isComposing else { return }
        switch session.phase {
        case .empty, .untranslatable, .requesting, .thinking, .streaming, .verifying:
            return
        case .unconfigured:
            showHint("Click Set Up Provider to choose a service")
        case .ready, .debouncing, .stopped, .failed, .stale, .completed:
            submitExplicitly()
        }
    }

    /// A click on the primary button. `shown` is the action the button displayed.
    ///
    /// The button does what it said or nothing. The bar is redrawn from observable state
    /// and the system clipboard count is not observable, so after another app copies
    /// something the button can still read "Return to App" or "Dismiss". That click is checked like
    /// Return (SPEC §4.2): a stale receipt keeps the panel open and asks for a new
    /// copy. It never turns into the copy action the bar would show after a redraw.
    func performPrimaryAction(_ shown: Footer.Action) -> ReturnOutcome {
        let current = footer
        guard current.isActionEnabled else { return .stay }
        switch shown {
        case .returnToSource, .collapse:
            guard session.phase == .completed else { return .stay }
            return performReturn()
        case .copy:
            copyTranslation()
        case .translate, .retranslate:
            guard current.action == shown else { return .stay }
            submitExplicitly()
        case .stop:
            guard current.action == shown else { return .stay }
            clearHint()
            session.stop()
        case .setUpProvider:
            guard current.action == shown else { return .stay }
            return ReturnOutcome(opensServices: true)
        }
        return .stay
    }

    /// Manual copy of the complete translation (button or ⇧⌘C), whatever the clipboard holds.
    @discardableResult
    func copyTranslation() -> Bool {
        guard !session.isComposing, let resultID = session.completedResultID,
              session.hasCompleteResult
        else { return false }
        clearHint()
        guard write(resultID: resultID) else {
            showHint("Copy failed. Try again.", isWarning: true)
            return false
        }
        isDraftHandled = true
        return true
    }

    // MARK: Private

    private func submitExplicitly() {
        clearHint()
        copyState = .none
        isDraftHandled = true
        round.submit(changeCount: pasteboard.changeCount)
        session.submit()
    }

    private func requestDidStart(_ requestID: Int) {
        round.translationWasWithdrawn()
        autoCopyTicket = AutoCopyTicket(requestID: requestID, roundID: round.id, switchRevision: autoCopyRevision)
    }

    /// Runs once when a request completes. Every condition is checked on the main actor
    /// with no suspension between the check and the write. A result that is not copied now
    /// is never copied automatically later.
    private func resultDidComplete(_ resultID: Int) {
        guard let ticket = autoCopyTicket, ticket.requestID == resultID else { return }
        autoCopyTicket = nil
        guard isOperationTarget(), !session.isComposing, session.review?.pausesCopy != true,
              autoCopiesEnglish, ticket.switchRevision == autoCopyRevision,
              round.permitsAutoCopy(roundID: ticket.roundID, changeCount: pasteboard.changeCount)
        else { return }
        write(resultID: resultID)
    }

    @discardableResult
    private func write(resultID: Int) -> Bool {
        guard let changeCount = pasteboard.writeString(session.translation) else {
            copyState = .none
            return false
        }
        clipboardWriteCount += 1
        round.recordWrite(changeCount: changeCount)
        copyState = .copied(CopyReceipt(resultID: resultID, changeCount: changeCount))
        return true
    }

    private func endRound() {
        sourceApp = nil
        copyState = .none
        round.close()
        clearHint()
        session.suspend()
    }

    private func showHint(_ text: String, isWarning: Bool = false, endsWithRequest: Bool = false) {
        hintExpiry?.cancel()
        hint = FooterHint(status: isWarning ? .warning(text) : .info(text), endsWithRequest: endsWithRequest)
        hintExpiry = scheduler.schedule(after: .seconds(3)) { [weak self] in
            self?.hint = nil
        }
    }

    private func clearHint() {
        hintExpiry?.cancel()
        hintExpiry = nil
        if hint != nil { hint = nil }
    }
}
