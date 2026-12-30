import Foundation
import Testing
@testable import DuoLoom

/// Compose window logic against a scripted provider, a controlled clock and a fake
/// clipboard. These are simulations: no real window, input method or system clipboard.
@Suite("Compose model")
struct ComposeModelTests {
    private let provider = ScriptedProvider()
    private let scheduler = ManualScheduler()
    private let pasteboard = FakePasteboard()
    private let services = makeServices()
    private let defaults = makeDefaults()
    private let sourceApp = FakeSourceApp()
    private let draft = "先别合并这个 PR"

    private func makeModel(isKey: Bool = true) -> ComposeModel {
        let model = ComposeModel(
            preferences: Preferences(defaults: defaults), pasteboard: pasteboard, services: services,
            provider: provider, scheduler: scheduler
        )
        model.isOperationTarget = { isKey }
        return model
    }

    /// Opens a round, types a draft and lets the mock complete it.
    private func completeTranslation(_ model: ComposeModel, text: String = "English.") async {
        provider.send(text)
        provider.finish()
        await eventually { model.session.phase == .completed }
    }

    private func openAndTranslate(_ model: ComposeModel) async {
        model.panelDidOpen(sourceApp: sourceApp)
        submit(model, draft)
        await completeTranslation(model)
    }

    private func submit(_ model: ComposeModel, _ text: String, cause: DraftEditCause = .edit) {
        model.sourceDidChange(text, cause: cause)
        _ = model.performReturn()
    }

    // MARK: Bottom bar (SPEC §2.3)

    @Test("The primary action follows the window state")
    func footerStates() async {
        let model = makeModel()
        model.panelDidOpen(sourceApp: sourceApp)
        #expect(model.footer.action == .translate)
        #expect(!model.footer.isActionEnabled)

        model.sourceDidChange("Can we fix it?", cause: .edit)
        #expect(model.footer.status == .info("No Chinese text detected"))
        #expect(!model.footer.isActionEnabled)

        model.sourceDidChange(draft, cause: .edit)
        #expect(model.footer.action == .translate)
        #expect(model.footer.isActionEnabled)

        _ = model.performReturn()
        #expect(model.footer.action == .stop)
        #expect(model.footer.status == .progress("Translating…"))

        _ = model.performPrimaryAction(.stop)
        #expect(model.footer.action == .retranslate)
        #expect(model.footer.action.shortcut == "↩")

        // What the button says is what the key does (I01).
        _ = model.performReturn()
        #expect(provider.requests.count == 2)
        await completeTranslation(model)
        #expect(model.footer.status == .success("Copied"))
        #expect(model.footer.action == .returnToSource)
        #expect(model.footer.showsCopyButton)
    }

    @Test("Return and ⌘Return never submit an untranslatable or empty draft")
    func returnWithoutTranslatableText() {
        let model = makeModel()
        model.panelDidOpen(sourceApp: sourceApp)
        #expect(!model.performReturn().collapses)
        model.performCommandReturn()

        model.sourceDidChange("Can we fix it?", cause: .paste)
        #expect(!model.performReturn().collapses)
        model.performCommandReturn()
        scheduler.advance(by: .seconds(2))

        #expect(provider.requests.isEmpty)
        #expect(pasteboard.writes.isEmpty)
    }

    @Test("I01: pausing and pasting send nothing; Return submits once and while generating neither repeats nor queues a return")
    func returnDuringWork() async {
        let model = makeModel()
        model.panelDidOpen(sourceApp: sourceApp)
        for (text, cause) in [("先别", DraftEditCause.edit), ("先别合并", .paste), (draft, .edit)] {
            model.sourceDidChange(text, cause: cause)
            scheduler.advance(by: .seconds(5))
        }
        #expect(provider.requests.isEmpty)
        #expect(model.footer.action.title == "Translate" && model.footer.action.shortcut == "↩")

        #expect(!model.performReturn().collapses)
        #expect(provider.requests.map(\.sourceText) == [draft])
        scheduler.advance(by: .seconds(2))
        #expect(provider.requests.count == 1)

        #expect(!model.performReturn().collapses)
        model.performCommandReturn()
        #expect(provider.requests.count == 1)

        await completeTranslation(model)
        #expect(model.footer.action == .returnToSource)
    }

    // MARK: Copy and return (W02)

    @Test("A completed translation is copied once and Return hands back to the source app")
    func autoCopyAndReturn() async {
        let model = makeModel()
        await openAndTranslate(model)

        #expect(pasteboard.writes == ["English."])
        #expect(model.clipboardWriteCount == 1)
        #expect(model.hasCurrentReceipt)

        let outcome = model.performReturn()
        #expect(outcome.collapses)
        #expect(outcome.activate === sourceApp)
        #expect(!model.round.isOpen)
        #expect(model.sourceApp == nil)
        #expect(model.receipt == nil)
        #expect(pasteboard.writes.count == 1)
    }

    @Test("Without a return target the action is to collapse only")
    func collapseWithoutSource() async {
        let model = makeModel()
        model.panelDidOpen(sourceApp: nil)
        submit(model, draft, cause: .paste)
        await completeTranslation(model)

        #expect(model.footer.action == .collapse)
        let outcome = model.performReturn()
        #expect(outcome.collapses)
        #expect(outcome.activate == nil)
    }

    @Test("A source app that quit is never activated")
    func terminatedSource() async {
        let model = makeModel()
        await openAndTranslate(model)
        sourceApp.isTerminated = true

        #expect(model.footer.action == .collapse)
        let outcome = model.performReturn()
        #expect(outcome.collapses)
        #expect(outcome.activate == nil)
    }

    @Test("A changed clipboard blocks Return even after the receipt was already cleared",
          arguments: ["Return", "refocus", "selection copy", "cancel composition"])
    func staleReceipt(_ detectedBy: String) async throws {
        let model = makeModel()
        await openAndTranslate(model)
        try #require(model.hasCurrentReceipt)
        if detectedBy == "refocus" { model.panelDidResignKey() }
        if detectedBy == "cancel composition" { model.compositionDidBegin() }
        pasteboard.simulateExternalWrite()
        switch detectedBy {
        case "refocus": model.panelDidBecomeKey()
        case "selection copy": model.selectionWasCopied()
        case "cancel composition": model.compositionDidEnd(cancelled: true)
        default: break
        }
        if detectedBy != "Return" { #expect(model.receipt == nil) }

        #expect(!model.hasCurrentReceipt)
        #expect(model.footer.action == .copy)
        for _ in 0..<2 {
            let outcome = model.performReturn()
            #expect(!outcome.collapses)
            #expect(outcome.activate == nil)
            #expect(model.receipt == nil)
            #expect(model.footer.status == .warning("Clipboard changed. Copy the translation again."))
            scheduler.advance(by: .seconds(3))
        }
        #expect(model.round.isOpen)
        #expect(pasteboard.contentReadCount == 0)
        #expect(pasteboard.content == "external")

        #expect(model.copyTranslation())
        #expect(pasteboard.content == "English.")
        let outcome = model.performReturn()
        #expect(outcome.collapses)
        #expect(outcome.activate === sourceApp)
    }

    @Test("The clipboard warning belongs only to a lost receipt for the same result in this round",
          arguments: ["new round", "edit", "retry", "style", "failed copy"])
    func staleReceiptCleared(_ change: String) async throws {
        let model = makeModel()
        await openAndTranslate(model)
        try #require(model.hasCurrentReceipt)
        pasteboard.simulateExternalWrite()
        model.recheckClipboard()
        model.setAutoCopiesEnglish(false)
        switch change {
        case "new round":
            model.panelDidClose()
            model.panelDidOpen(sourceApp: sourceApp)
        case "edit":
            submit(model, draft + "。")
            await completeTranslation(model)
        case "retry":
            model.performCommandReturn()
            await completeTranslation(model)
        case "style":
            model.selectStyle(.formal)
            await completeTranslation(model)
        default:
            pasteboard.failsWrites = true
            #expect(!model.copyTranslation())
            #expect(model.footer.status == .warning("Copy failed. Try again."))
        }

        #expect(!model.performReturn().collapses)
        #expect(model.footer.status == .info("Copy the translation first (⇧⌘C)"))
        #expect(pasteboard.writes.count == 1)
    }

    /// The bottom bar is redrawn from observable state and the system clipboard count is
    /// not observable, so after another app copies something the button still reads
    /// "Return to App" or "Dismiss" (SPEC §2.3, §4.2, B04).
    @Test("A return or collapse button drawn before the clipboard changed never copies when clicked", arguments: [true, false])
    func staleReturnButton(hasSource: Bool) async {
        let model = makeModel()
        model.panelDidOpen(sourceApp: hasSource ? sourceApp : nil)
        submit(model, draft, cause: .paste)
        await completeTranslation(model)
        let shown = model.footer.action
        #expect(shown == (hasSource ? .returnToSource : .collapse))
        pasteboard.simulateExternalWrite()

        let outcome = model.performPrimaryAction(shown)
        #expect(!outcome.collapses)
        #expect(outcome.activate == nil)
        #expect(pasteboard.writes.count == 1)
        #expect(pasteboard.content == "external")
        #expect(model.clipboardWriteCount == 1)
        #expect(model.footer.status == .warning("Clipboard changed. Copy the translation again."))
        #expect(model.round.isOpen)
        #expect(model.sourceApp === (hasSource ? sourceApp : nil))
        #expect(sourceApp.activationCount == 0)
        #expect(provider.requests.count == 1)

        // The bar now offers the copy. Only that explicit click writes, and then the
        // same return button works.
        #expect(model.footer.action == .copy)
        #expect(!model.performPrimaryAction(.copy).collapses)
        #expect(pasteboard.writes == ["English.", "English."])
        #expect(model.footer.action == shown)
        let second = model.performPrimaryAction(shown)
        #expect(second.collapses)
        #expect(second.activate === (hasSource ? sourceApp : nil))
        #expect(pasteboard.writes.count == 2)
    }

    @Test("A click on a valid return button behaves like Return")
    func returnButton() async {
        let model = makeModel()
        await openAndTranslate(model)
        let outcome = model.performPrimaryAction(model.footer.action)
        #expect(outcome.collapses)
        #expect(outcome.activate === sourceApp)
        #expect(pasteboard.writes.count == 1)
        #expect(!model.round.isOpen)
    }

    @Test("A primary button that no longer matches the state does nothing")
    func outdatedPrimaryButton() async {
        let model = makeModel()
        model.panelDidOpen(sourceApp: sourceApp)
        model.sourceDidChange(draft, cause: .edit)
        #expect(model.footer.action == .translate)

        // The request started between the draw and the click.
        _ = model.performReturn()
        #expect(model.footer.action == .stop)
        #expect(!model.performPrimaryAction(.translate).collapses)
        #expect(!model.performPrimaryAction(.returnToSource).collapses)
        #expect(provider.requests.count == 1)
        #expect(model.session.isInFlight)

        // The translation completed between the draw and the click.
        await completeTranslation(model)
        #expect(!model.performPrimaryAction(.stop).collapses)
        #expect(!model.performPrimaryAction(.retranslate).collapses)
        #expect(model.session.phase == .completed)
        #expect(model.hasCurrentReceipt)
        #expect(provider.requests.count == 1)
        #expect(pasteboard.writes.count == 1)

        // Composing: the bar is disabled, whatever it still shows.
        model.compositionDidBegin()
        #expect(!model.performPrimaryAction(.returnToSource).collapses)
        #expect(!model.performPrimaryAction(.copy).collapses)
        #expect(pasteboard.writes.count == 1)
        #expect(model.round.isOpen)
    }

    @Test("Nothing is written while the panel is not the key window")
    func noAutoCopyWhenNotKey() async {
        let model = makeModel(isKey: false)
        await openAndTranslate(model)
        #expect(pasteboard.writes.isEmpty)
        #expect(model.footer.action == .copy)
        #expect(!model.performReturn().collapses)
        #expect(model.footer.status == .info("Copy the translation first (⇧⌘C)"))
    }

    @Test("B02, B12: what happened before the submission does not matter: a copy elsewhere, a visit there, an old draft", arguments: ["copied first", "went away", "restored", "hidden"])
    func beforeSubmission(_ history: String) async {
        let model = makeModel()
        model.panelDidOpen(sourceApp: sourceApp)
        model.sourceDidChange(draft, cause: .edit)
        switch history {
        case "copied first": break
        case "went away":
            model.userDidLeaveApp()
            model.panelDidBecomeKey()
        case "restored":
            model.panelDidClose()
            model.panelDidOpen(sourceApp: sourceApp)
        default:
            model.panelDidHideImplicitly()
            model.panelDidBecomeKey()
        }
        pasteboard.simulateExternalWrite()
        #expect(model.footer.action == .translate)
        _ = model.performReturn()
        await completeTranslation(model)
        #expect(pasteboard.writes == ["English."])
        #expect(model.hasCurrentReceipt)
        #expect(pasteboard.contentReadCount == 0)
    }

    @Test("B13: leaving for another app clears the return target for good; the copied translation only closes the panel")
    func leavingClearsTarget() async {
        let model = makeModel()
        model.panelDidOpen(sourceApp: sourceApp)
        model.sourceDidChange(draft, cause: .edit)
        model.userDidLeaveApp()
        #expect(model.sourceApp == nil)
        model.panelDidBecomeKey()

        _ = model.performReturn()
        await completeTranslation(model)
        #expect(model.footer.action == .collapse)
        let outcome = model.performReturn()
        #expect(outcome.collapses)
        #expect(outcome.activate == nil)
        #expect(sourceApp.activationCount == 0)
    }

    @Test("I03: a text is finished once it was copied and the user has left, until it is edited or translated again")
    func finishedText() async {
        var isKey = true
        let model = makeModel()
        model.isOperationTarget = { isKey }
        func leave() { isKey = false; model.panelDidResignKey() }
        await openAndTranslate(model)
        #expect(!model.isFinished)
        leave()
        #expect(model.isFinished)
        pasteboard.simulateExternalWrite()
        model.recheckClipboard()
        #expect(model.isFinished)

        model.sourceDidChange(draft + "。", cause: .edit)
        #expect(!model.isFinished)
        _ = model.performReturn()
        await completeTranslation(model)
        // It arrived while the user was away, so it was not copied.
        #expect(!model.isFinished)
        isKey = true
        #expect(model.copyTranslation())
        #expect(!model.isFinished)
        leave()
        #expect(model.isFinished)

        // The keyboard came back by itself. Only the user can say that this text goes on.
        isKey = true
        model.panelDidBecomeKey()
        #expect(model.isFinished)
        model.userDidReturnToText()
        #expect(!model.isFinished)
        leave()
        #expect(model.isFinished)

        model.compositionDidBegin()
        #expect(!model.isFinished)
        model.compositionDidEnd(cancelled: true)
        #expect(model.isFinished)
        model.panelDidClose()
        #expect(!model.isFinished)
    }

    @Test("An old draft can be submitted again as it is, and its translation is copied")
    func retryOnRestoredDraft() async {
        let model = makeModel()
        await openAndTranslate(model)
        _ = model.performReturn()
        #expect(pasteboard.writes.count == 1)

        // Its old translation is still complete, so Return asks for a copy and only ⌘Return translates.
        model.panelDidOpen(sourceApp: sourceApp)
        #expect(!model.performReturn().collapses)
        #expect(provider.requests.count == 1)
        model.performCommandReturn()
        await completeTranslation(model, text: "Again.")
        #expect(pasteboard.writes.last == "Again.")
        #expect(model.performReturn().collapses)
    }

    @Test("Emptying the draft drops the translation and keeps the round, its return target and the clipboard")
    func emptyDraft() async {
        let model = makeModel()
        await openAndTranslate(model)
        let round = model.round.id
        let countBefore = pasteboard.changeCount

        model.sourceDidChange("", cause: .edit)
        #expect(model.round.id == round && model.round.isOpen)
        #expect(model.receipt == nil)
        #expect(model.session.phase == .empty)
        #expect(model.session.outdatedTranslation.isEmpty)
        #expect(pasteboard.changeCount == countBefore)
        #expect(model.sourceApp === sourceApp)
    }

    // MARK: Outdated translation (I02)

    @Test("I02: an edit keeps the old translation for comparison; it is no result and goes when the new version is submitted")
    func outdatedTranslation() async {
        let model = makeModel()
        var output: [TranslationSession.OutputChange] = []
        await openAndTranslate(model)
        model.session.onOutput = { output.append($0) }

        model.sourceDidChange(draft + "，等 CI", cause: .edit)
        model.sourceDidChange(draft + "，等 CI 通过", cause: .paste)
        #expect(output == [.outdate])
        #expect(model.session.outdatedTranslation == "English.")
        #expect(model.session.translation.isEmpty && !model.session.hasCompleteResult)
        #expect(model.footer.action == .translate && model.footer.status == .none && !model.footer.showsCopyButton)
        #expect(!model.copyTranslation())
        #expect(pasteboard.writes.count == 1)

        // Another style or model says nothing about it, and the draft still waits for Return.
        services.onChange = { _ in model.modelDidChange() }
        model.selectStyle(.formal)
        services.select(SampleServices.otherModel, for: .compose)
        #expect(output == [.outdate])
        #expect(model.session.phase == .ready)
        #expect(model.footer.action == .translate && model.footer.status == .none)
        #expect(provider.requests.count == 1)

        _ = model.performReturn()
        #expect(output == [.outdate, .reset("")])
        #expect(model.session.outdatedTranslation.isEmpty)
        #expect(provider.requests.last?.style == .formal)
        await completeTranslation(model, text: "Second.")
        #expect(pasteboard.writes == ["English.", "Second."])
    }

    @Test("I02: another text, a blank draft, one without Chinese and a partial translation leave nothing for comparison", arguments: ["replaced", "blank", "english", "partial"])
    func nothingToCompare(_ reason: String) async {
        let model = makeModel()
        if reason == "partial" {
            model.panelDidOpen(sourceApp: sourceApp)
            submit(model, draft)
            provider.send("Hold")
            await eventually { model.session.phase == .streaming }
        } else {
            await openAndTranslate(model)
        }
        switch reason {
        case "replaced": model.sourceDidChange("另一句", cause: .edit, replacesAll: true)
        case "blank": model.sourceDidChange(" ", cause: .edit)
        case "english": model.sourceDidChange("PR", cause: .edit)
        default: model.sourceDidChange(draft + "。", cause: .edit)
        }
        #expect(model.session.outdatedTranslation.isEmpty)
        #expect(model.session.translation.isEmpty)
        model.sourceDidChange("再换一句", cause: .edit)
        #expect(model.session.outdatedTranslation.isEmpty)
        #expect(model.session.phase == .ready)
    }

    @Test("A failed clipboard write shows no copied state and can be retried without a request")
    func writeFailure() async {
        let model = makeModel()
        pasteboard.failsWrites = true
        await openAndTranslate(model)
        #expect(!model.hasCurrentReceipt)
        #expect(model.footer.action == .copy)
        #expect(!model.round.isTranslationTaken)

        pasteboard.failsWrites = false
        #expect(model.copyTranslation())
        #expect(model.hasCurrentReceipt)
        #expect(provider.requests.count == 1)
    }

    // MARK: Composition (R01)

    @Test("Cancelling a composition keeps the result, sends nothing and writes nothing")
    func compositionCancelKeepsResult() async {
        let model = makeModel()
        await openAndTranslate(model)
        let requests = provider.requests.count
        let writes = pasteboard.writes.count

        model.compositionDidBegin()
        #expect(!model.footer.isActionEnabled)
        #expect(!model.performReturn().collapses)
        model.performCommandReturn()
        #expect(!model.copyTranslation())
        #expect(model.session.translation == "English.")

        model.compositionDidEnd(cancelled: true)
        scheduler.advance(by: .seconds(2))
        #expect(model.session.phase == .completed)
        #expect(model.hasCurrentReceipt)
        #expect(model.footer.action == .returnToSource)
        #expect(provider.requests.count == requests)
        #expect(pasteboard.writes.count == writes)
    }

    // MARK: Styles (F01)

    @Test("The style defaults to natural, is saved on change and restored on the next launch")
    func stylePersistence() {
        let model = makeModel()
        #expect(model.style == .natural)
        for style in ComposeStyle.allCases {
            model.selectStyle(style)
            #expect(model.style == style)
            #expect(makeModel().style == style)
        }
    }

    @Test("Switching the style of a restored draft keeps it, sends no request and leaves the clipboard alone")
    func styleSwitch() async {
        let model = makeModel()
        await openAndTranslate(model)
        model.panelDidClose()
        model.panelDidOpen(sourceApp: sourceApp)
        let requests = provider.requests.count
        let writes = pasteboard.writes
        let count = pasteboard.changeCount
        let revision = model.styleRevision

        model.selectStyle(.formal)
        scheduler.advance(by: .seconds(2))

        #expect(model.styleRevision == revision + 1)
        #expect(model.session.sourceText == draft)
        #expect(model.session.translation.isEmpty)
        #expect(model.receipt == nil)
        #expect(model.footer.status == .info("Style changed"))
        #expect(model.footer.action == .retranslate)
        #expect(provider.requests.count == requests)
        #expect(pasteboard.writes == writes)
        #expect(pasteboard.changeCount == count)
        #expect(pasteboard.contentReadCount == 0)
        #expect(model.sourceApp === sourceApp)

        #expect(!model.performReturn().collapses)
        #expect(provider.requests.count == requests + 1)
        #expect(provider.requests.last?.style == .formal)
    }

    @Test("Reselecting the current style changes nothing")
    func reselectingCurrentStyle() async {
        let model = makeModel()
        await openAndTranslate(model)
        let revision = model.styleRevision

        model.selectStyle(.natural)
        #expect(model.styleRevision == revision)
        #expect(model.session.phase == .completed)
        #expect(model.hasCurrentReceipt)
    }

    @Test("The style cannot change while the input method is composing")
    func styleLockedWhileComposing() {
        let model = makeModel()
        model.panelDidOpen(sourceApp: sourceApp)
        model.compositionDidBegin()
        model.selectStyle(.academic)
        #expect(model.style == .natural)
    }

    @Test("U03: composing in the middle of a translation is not reported as stopping it")
    func composingWhileStreaming() async {
        let model = makeModel()
        model.panelDidOpen(sourceApp: sourceApp)
        submit(model, draft)
        provider.send("Hold off")
        await eventually { model.session.phase == .streaming }
        model.compositionDidBegin()
        #expect(model.session.phase == .stopped)
        #expect(model.footer.status == .none)
        #expect(model.footer.action == .translate && !model.footer.isActionEnabled)

        model.compositionDidEnd(cancelled: true)
        #expect(model.footer.status == .info("Stopped. Translation incomplete."))
        #expect(model.footer.action == .retranslate && model.footer.isActionEnabled)
    }

    @Test("Style is independent of the model binding and of clearing both windows")
    func styleIndependence() async {
        let model = makeModel()
        services.onChange = { _ in model.modelDidChange() }
        model.selectStyle(.casual)
        await openAndTranslate(model)

        services.select(SampleServices.otherModel, for: .compose)
        #expect(model.style == .casual)
        #expect(model.footer.status == .info("Model changed"))
        #expect(provider.requests.count == 1)

        model.reset(panelIsVisible: true)
        #expect(model.style == .casual)
        #expect(Preferences(defaults: defaults).composeStyle == .casual)
        #expect(model.session.phase == .empty)
        #expect(model.sourceApp == nil)
        #expect(model.round.isOpen)
    }

    @Test("The first draft written before a service was set up waits for Return, not for another try")
    func serviceSetUpLater() {
        let preferences = Preferences(defaults: makeDefaults())
        preferences.serviceProfiles = [SampleServices.openAI]
        let services = ServiceStore(preferences: preferences, credentials: MemoryCredentialStore())
        let model = ComposeModel(
            preferences: Preferences(defaults: defaults), pasteboard: pasteboard, services: services,
            provider: provider, scheduler: scheduler
        )
        services.onChange = { _ in model.modelDidChange() }
        model.panelDidOpen(sourceApp: sourceApp)
        submit(model, draft)
        #expect(model.session.phase == .unconfigured)
        services.select(SampleServices.reference(SampleServices.openAI, 0), for: .compose)
        #expect(model.session.phase == .ready)
        #expect(model.footer.action == .translate && model.footer.status == .none)
    }

    @Test("The request freezes the style and model selected when it starts")
    func requestSnapshot() {
        let model = makeModel()
        model.selectStyle(.prompt)
        model.panelDidOpen(sourceApp: sourceApp)
        submit(model, draft)
        #expect(provider.requests.last?.style == .prompt)
        #expect(provider.requests.last?.target == SampleServices.model(for: .compose).target)
        #expect(provider.requests.last?.instruction == .compose(.prompt))
    }
}
