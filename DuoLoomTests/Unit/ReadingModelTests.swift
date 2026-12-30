import Foundation
import Testing
@testable import DuoLoom

@Suite("Reading model")
struct ReadingModelTests {
    private let provider = ScriptedProvider()
    private let scheduler = ManualScheduler()
    private let pasteboard = FakePasteboard()
    private let services = makeServices()

    private func makeModel() -> ReadingModel {
        ReadingModel(pasteboard: pasteboard, services: services, provider: provider, scheduler: scheduler)
    }

    @Test("Any non-empty text is translated after the pause, without a writing style")
    func translatesAnyText() async {
        let model = makeModel()
        model.sourceDidChange("Can we fix the memory leak？", cause: .edit)
        scheduler.advance(by: TranslationSession.debounceInterval)
        #expect(provider.requests.count == 1)
        #expect(provider.requests[0].instruction == .reading)
        #expect(provider.requests[0].style == nil)
        #expect(provider.requests[0].target == SampleServices.model(for: .reading).target)

        provider.send("译文")
        provider.finish()
        await eventually { model.session.phase == .completed }
        #expect(model.footer.status == .success("Translated"))
        #expect(model.footer.canCopy)
        #expect(pasteboard.writes.isEmpty)
    }

    @Test("“Translate Again” is offered for stopped, failed and outdated work, sends the text in the window and reads no clipboard")
    func translateAgain() async {
        let model = makeModel()
        #expect(!model.footer.canRetry)
        model.sourceDidChange("Hello", cause: .edit)
        #expect(!model.footer.canRetry)
        scheduler.advance(by: TranslationSession.debounceInterval)
        #expect(model.footer.canStop && !model.footer.canRetry)

        provider.fail("offline")
        #expect(await eventually { model.footer.canRetry })
        model.compositionDidBegin()
        #expect(!model.footer.canRetry)
        model.compositionDidEnd()
        model.performCommandReturn()
        #expect(model.footer.canStop && !model.footer.canRetry)
        model.stop()
        #expect(model.footer.canRetry)
        model.modelDidChange()
        #expect(model.footer.canRetry)

        model.performCommandReturn()
        provider.send("你好")
        provider.finish()
        #expect(await eventually { model.session.phase == .completed })
        #expect(!model.footer.canRetry)
        #expect(provider.requests.map(\.sourceText) == ["Hello", "Hello", "Hello"])
        #expect(pasteboard.contentReadCount == 0)
        model.sourceDidChange("", cause: .edit)
        #expect(!model.footer.canRetry)
    }

    @Test("R04: Esc handles one layer per press and never writes the clipboard")
    func escapeLayers() async {
        let model = makeModel()

        // Idle: nothing happens.
        model.performEscape()
        #expect(model.session.phase == .empty)

        // Waiting for the debounce: Esc cancels it and nothing is sent later.
        model.sourceDidChange("Hello", cause: .edit)
        model.performEscape()
        #expect(model.session.phase == .stale(.interrupted))
        scheduler.advance(by: .seconds(2))
        #expect(provider.requests.isEmpty)

        // A second Esc on the now idle window does nothing.
        model.performEscape()
        #expect(model.session.phase == .stale(.interrupted))

        // Generating: Esc stops the request.
        model.performCommandReturn()
        #expect(provider.requests.count == 1)
        provider.send("你")
        await eventually { model.session.phase == .streaming }
        model.performEscape()
        #expect(model.session.phase == .stopped)
        #expect(model.footer.status == .info("Stopped. Translation incomplete."))

        // Composing: the key belongs to the input method, so the model is never asked.
        #expect(pasteboard.writes.isEmpty)
        #expect(pasteboard.contentReadCount == 0)
    }

    @Test("U03: composing pauses the work without a message, also when part of a translation is on screen", arguments: ["waiting", "requesting", "streaming"])
    func composingStatus(_ state: String) async {
        let model = makeModel()
        model.sourceDidChange("Hello", cause: state == "waiting" ? .edit : .paste)
        if state == "streaming" {
            provider.send("你")
            await eventually { model.session.phase == .streaming }
        }
        model.compositionDidBegin()
        #expect(model.footer.status == .none)
        #expect(!model.footer.canRetry && model.footer.recommended != .retry)

        // A cancelled composition revives nothing, so the bar says how to go on.
        model.compositionDidEnd()
        let expected: FooterStatus = switch state {
        case "waiting": .info("Translation canceled")
        case "requesting": .info("Stopped")
        default: .info("Stopped. Translation incomplete.")
        }
        #expect(model.footer.status == expected)
        #expect(model.footer.canRetry && model.footer.recommended == .retry)
        scheduler.advance(by: .seconds(2))
        #expect(provider.requests.count == (state == "waiting" ? 0 : 1))
    }

    @Test("⌘Return translates now and does not duplicate an in-flight request")
    func commandReturn() {
        let model = makeModel()
        model.performCommandReturn()
        #expect(provider.requests.isEmpty)

        model.sourceDidChange("Hello", cause: .edit)
        model.performCommandReturn()
        model.performCommandReturn()
        scheduler.advance(by: .seconds(2))
        #expect(provider.requests.count == 1)
    }

    @Test("Copy is manual, complete translations only")
    func manualCopy() async {
        let model = makeModel()
        #expect(!model.copyTranslation())

        model.sourceDidChange("Hello", cause: .paste)
        provider.send("你")
        await eventually { model.session.phase == .streaming }
        #expect(!model.copyTranslation())

        provider.send("好")
        provider.finish()
        await eventually { model.session.phase == .completed }
        #expect(pasteboard.writes.isEmpty)
        #expect(model.copyTranslation())
        #expect(pasteboard.writes == ["你好"])

        // The button confirms it; the status stays what it was.
        #expect(model.feedback == .copied)
        #expect(model.footer.status == .success("Translated"))
        scheduler.advance(by: .seconds(3))
        #expect(model.feedback == nil)

        pasteboard.failsWrites = true
        #expect(!model.copyTranslation())
        #expect(model.feedback == nil)
        #expect(model.footer.status == .warning("Copy failed. Try again."))
        scheduler.advance(by: .seconds(3))
        #expect(model.footer.status == .success("Translated"))
    }

    @Test("What a button says ends with the next click, an edit, or after three seconds counted from the last click")
    func feedback() async {
        let model = makeModel()
        model.sourceDidChange("Hello", cause: .paste)
        provider.send("你好")
        provider.finish()
        await eventually { model.session.phase == .completed }

        model.copyTranslation()
        scheduler.advance(by: .seconds(2))
        model.copyTranslation()
        scheduler.advance(by: .seconds(2))
        #expect(model.feedback == .copied)
        pasteboard.content = nil
        #expect(model.clipboardTextForPaste() == nil)
        #expect(model.feedback == .nothingToPaste)
        scheduler.advance(by: .seconds(2))
        #expect(model.feedback == .nothingToPaste)
        scheduler.advance(by: .seconds(1))
        #expect(model.feedback == nil)

        model.copyTranslation()
        model.sourceDidChange("Hello again", cause: .edit)
        #expect(model.feedback == nil)
    }

    @Test("U01: one step is recommended at most: pasting into an empty window, trying again, or the settings first")
    func recommendation() async throws {
        let model = makeModel()
        services.onChange = { _ in model.modelDidChange() }
        #expect(model.footer.recommended == .paste)
        model.sourceDidChange("Hello", cause: .paste)
        #expect(model.footer.recommended == nil)
        provider.send("你好")
        provider.finish()
        await eventually { model.session.phase == .completed }
        #expect(model.footer.recommended == nil)

        model.performCommandReturn()
        provider.fail(TranslationFailure.message("The connection was lost. Try again."))
        await eventually { !model.session.isInFlight }
        #expect(model.footer.recommended == .retry)
        model.performCommandReturn()
        provider.fail(TranslationFailure.settings("DeepSeek did not accept the API key. Check the key."))
        await eventually { !model.session.isInFlight }
        #expect(model.footer.canRetry && model.footer.showsSettingsButton)
        #expect(model.footer.recommended == .settings)

        // Without a model pasting is not the next step, also in an empty window.
        for profile in services.profiles { try await services.delete(profile.id) }
        model.sourceDidChange("Hello", cause: .paste)
        #expect(model.footer.recommended == .settings)
        model.sourceDidChange("", cause: .edit)
        #expect(model.footer.recommended == nil)
    }

    @Test("Paste and translate reads the clipboard only on request and ignores blank content")
    func clipboardText() {
        let model = makeModel()
        #expect(pasteboard.contentReadCount == 0)

        pasteboard.content = nil
        #expect(model.clipboardTextForPaste() == nil)
        pasteboard.content = "  \n"
        #expect(model.clipboardTextForPaste() == nil)
        #expect(model.feedback == .nothingToPaste)
        #expect(model.footer.status == .none)

        pasteboard.content = "Hello"
        #expect(model.clipboardTextForPaste() == "Hello")
        #expect(pasteboard.contentReadCount == 3)
        #expect(provider.requests.isEmpty)
    }

    @Test("Closing the window cancels its work and keeps the draft")
    func closeKeepsDraft() {
        let model = makeModel()
        model.sourceDidChange("Hello", cause: .edit)
        model.windowDidHide()
        scheduler.advance(by: .seconds(2))
        #expect(provider.requests.isEmpty)
        #expect(model.session.sourceText == "Hello")
    }
}
