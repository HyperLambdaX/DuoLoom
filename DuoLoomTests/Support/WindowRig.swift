import Foundation
@testable import DuoLoom

/// Both window models on one fake clipboard and one controlled clock, wired as in
/// `AppCoordinator` and driven event by event. No window, input method or system clipboard
/// is involved.
final class WindowRig {
    let composeProvider = ScriptedProvider()
    let readingProvider = ScriptedProvider()
    let verifier = ScriptedVerifier()
    let scheduler = ManualScheduler()
    let pasteboard = FakePasteboard()
    let defaults: UserDefaults
    let credentials = MemoryCredentialStore()
    let services: ServiceStore
    let source = FakeSourceApp()
    let compose: ComposeModel
    let reading: ReadingModel

    private(set) var composeIsKey = false
    /// Another app was in front when the keyboard last left the compose window.
    private var isAway = true
    /// Copies the user asked for in the compose window.
    private(set) var manualWrites = 0
    /// Presses of Return that closed the panel.
    private(set) var returns = 0

    /// The compose window asks the scripted verifier, the reading window none, unless a real
    /// one is given for both.
    init(verifier real: TranslationVerifier? = nil) {
        defaults = makeDefaults()
        services = makeServices(defaults: defaults, credentials: credentials)
        compose = ComposeModel(
            preferences: Preferences(defaults: defaults), pasteboard: pasteboard, services: services,
            provider: composeProvider, verifier: real ?? verifier, scheduler: scheduler
        )
        reading = ReadingModel(
            pasteboard: pasteboard, services: services, provider: readingProvider, verifier: real, scheduler: scheduler
        )
        compose.isOperationTarget = { [weak self] in self?.composeIsKey ?? false }
        reading.onClipboardWrite = { [compose] in compose.recheckClipboard() }
        services.onChange = { [compose, reading] mode in
            switch mode {
            case .compose: compose.modelDidChange()
            case .reading: reading.modelDidChange()
            }
        }
    }

    /// Writes by the compose window that nobody asked for.
    var autoWrites: Int { compose.clipboardWriteCount - manualWrites }
    var draft: String { compose.session.sourceText }
    var phase: TranslationSession.Phase { compose.session.phase }

    // MARK: Compose window

    func open() {
        composeIsKey = true
        compose.panelDidOpen(sourceApp: source)
    }

    /// Opens the panel with the draft of an earlier round that was closed before anything
    /// was translated or copied.
    func openDraft(_ text: String) {
        open()
        type(text)
        close()
        open()
    }

    func close() {
        compose.panelDidClose()
        composeIsKey = false
    }

    /// The user goes on to another app.
    func blur() {
        loseKeyboard()
        isAway = true
        compose.userDidLeaveApp()
    }

    /// The user goes to the reading window or the settings.
    func visit() {
        loseKeyboard()
        isAway = false
    }

    private func loseKeyboard() {
        guard composeIsKey else { return }
        composeIsKey = false
        compose.panelDidResignKey()
    }

    /// The shortcut or a menu command, as in `ComposePanelController.show()`.
    func summon() {
        guard compose.isFinished else { return keyboardReturns() }
        let target: SourceApplication? = isAway ? source : compose.sourceApp
        close()
        composeIsKey = true
        compose.panelDidOpen(sourceApp: target)
    }

    /// The user clicks in the compose window.
    func refocus() {
        compose.userDidReturnToText()
        keyboardReturns()
    }

    /// The keyboard comes back by itself, because the reading window or the settings closed.
    func keyboardReturns() {
        guard !composeIsKey else { return }
        composeIsKey = true
        compose.panelDidBecomeKey()
    }

    /// The system hides the app. The panel loses the keyboard first, as in AppKit.
    func hide() {
        blur()
        compose.panelDidHideImplicitly()
    }

    /// One confirmed edit and Return, so an eligible text is submitted.
    func edit(_ text: String) {
        type(text)
        pressReturn()
    }

    /// One confirmed edit.
    func type(_ text: String) {
        compose.sourceDidChange(text, cause: .edit)
    }

    func pause() {
        scheduler.advance(by: TranslationSession.debounceInterval)
    }

    /// The latest compose request returns `text` and ends.
    func succeed(_ text: String = "English.") async {
        composeProvider.send(text)
        composeProvider.finish()
        await eventually { !compose.session.isInFlight }
    }

    @discardableResult
    func copyTranslation() -> Bool {
        let copied = compose.copyTranslation()
        if copied { manualWrites += 1 }
        return copied
    }

    /// Return, including what the panel does with the outcome.
    @discardableResult
    func pressReturn() -> Bool {
        let outcome = compose.performReturn()
        guard outcome.collapses else { return false }
        returns += 1
        composeIsKey = false
        outcome.activate?.activateOnce()
        return true
    }

    // MARK: Reading window

    func translateInReading(_ text: String = "Hello", to translation: String = "你好") async {
        reading.sourceDidChange(text, cause: .paste)
        readingProvider.send(translation)
        readingProvider.finish()
        await eventually { !reading.session.isInFlight }
    }
}

extension FooterFinding? {
    /// The two lines of a held translation as one text.
    func with(_ status: FooterStatus) -> String {
        [status.text, self?.place].compactMap(\.self).joined(separator: " ")
    }
}

extension ComposeModel.Footer {
    var fullText: String { finding.with(status) }
}

extension ReadingModel.Footer {
    var fullText: String { finding.with(status) }
}
