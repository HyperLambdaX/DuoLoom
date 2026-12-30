import Foundation
import Testing
@testable import DuoLoom

@Suite("Translation session")
struct TranslationSessionTests {
    private let provider = ScriptedProvider()
    private let scheduler = ManualScheduler()

    private func makeSession(mode: TranslationMode = .reading) -> TranslationSession {
        TranslationSession(
            mode: mode, provider: provider, scheduler: scheduler,
            eligibility: { text in
                if text.isBlank { return .blank }
                return text.contains("!") ? .rejected : .eligible
            },
            requestContext: { RequestContext(model: SampleServices.model(for: mode)) }
        )
    }

    @Test("Edits are debounced for 500 ms and only the final text is submitted once")
    func debounce() async {
        let session = makeSession()
        for text in ["a", "ab", "abc"] {
            session.sourceDidChange(text, cause: .edit)
            scheduler.advance(by: .milliseconds(100))
        }
        #expect(session.phase == .debouncing)

        scheduler.advance(by: .milliseconds(399))
        #expect(provider.requests.isEmpty)

        scheduler.advance(by: .milliseconds(1))
        #expect(provider.requests.map(\.sourceText) == ["abc"])
        #expect(session.phase == .requesting)
        #expect(session.startedRequestCount == 1)

        scheduler.advance(by: .seconds(5))
        #expect(provider.requests.count == 1)
    }

    @Test("A paste is submitted immediately and the pending debounce never fires")
    func pasteSubmitsImmediately() {
        let session = makeSession()
        session.sourceDidChange("abc", cause: .edit)
        scheduler.advance(by: .milliseconds(450))
        session.sourceDidChange("abc pasted", cause: .paste)
        #expect(provider.requests.map(\.sourceText) == ["abc pasted"])

        scheduler.advance(by: .seconds(2))
        #expect(provider.requests.count == 1)
    }

    @Test("Blank and rejected texts send nothing")
    func nothingToSubmit() {
        let session = makeSession()
        session.sourceDidChange("   ", cause: .paste)
        #expect(session.phase == .empty)
        session.sourceDidChange("no!", cause: .paste)
        #expect(session.phase == .untranslatable)
        scheduler.advance(by: .seconds(2))
        #expect(provider.requests.isEmpty)
        #expect(!session.submit())
    }

    @Test("Streamed pieces are shown as they arrive and completion is reported once")
    func streaming() async {
        let session = makeSession()
        var output: [TranslationSession.OutputChange] = []
        var completed: [Int] = []
        session.onOutput = { output.append($0) }
        session.onComplete = { completed.append($0) }

        session.sourceDidChange("hello", cause: .paste)
        provider.sendReasoning()
        provider.send("你")
        await eventually { session.translation == "你" }
        #expect(session.phase == .streaming)
        #expect(completed.isEmpty)

        provider.send("好")
        provider.finish()
        await eventually { session.phase == .completed }
        #expect(session.translation == "你好")
        #expect(output == [.append("你"), .append("好")])
        #expect(completed.count == 1)
        #expect(session.completedResultID == completed.first)
        #expect(session.hasCompleteResult)
    }

    @Test("A superseded request can no longer change the window")
    func staleRequestIsIgnored() async {
        let session = makeSession()
        var completed = 0
        session.onComplete = { _ in completed += 1 }

        session.sourceDidChange("first", cause: .paste)
        session.sourceDidChange("second", cause: .paste)
        #expect(provider.requests.map(\.sourceText) == ["first", "second"])

        provider.send("二", to: 1)
        provider.finish(1)
        await eventually { session.phase == .completed }

        provider.send("一", to: 0)
        provider.finish(0)
        await settle()
        #expect(session.translation == "二")
        #expect(completed == 1)
    }

    @Test("Stop keeps the visible piece, marks it incomplete and ignores late pieces")
    func stop() async {
        let session = makeSession()
        session.sourceDidChange("hello", cause: .paste)
        provider.send("你")
        await eventually { session.phase == .streaming }

        session.stop()
        #expect(session.phase == .stopped)
        #expect(!session.hasCompleteResult)

        provider.send("好")
        provider.finish()
        await settle()
        #expect(session.translation == "你")
        #expect(session.phase == .stopped)

        #expect(session.submit())
        #expect(provider.requests.count == 2)
        #expect(session.translation.isEmpty)
    }

    @Test("Failures and empty results are not successes")
    func failures() async {
        let session = makeSession()
        var completed = 0
        session.onComplete = { _ in completed += 1 }

        session.sourceDidChange("hello", cause: .paste)
        provider.fail("服务不可用")
        await eventually { session.phase == .failed(.message("服务不可用")) }

        #expect(session.submit())
        provider.finish()
        await eventually { if case .failed = session.phase { true } else { false } }
        #expect(completed == 0)
        #expect(!session.hasCompleteResult)
    }

    @Test("Composition cancels pending work, keeps a complete result and revives nothing")
    func composition() async {
        let session = makeSession()
        session.sourceDidChange("hello", cause: .edit)
        session.beginComposition()
        #expect(session.phase == .stale(.interrupted))
        scheduler.advance(by: .seconds(2))
        #expect(provider.requests.isEmpty)
        #expect(!session.submit())
        session.endComposition()
        #expect(session.phase == .stale(.interrupted))

        #expect(session.submit())
        provider.send("你好")
        provider.finish()
        await eventually { session.phase == .completed }

        session.beginComposition()
        #expect(session.phase == .completed)
        #expect(session.translation == "你好")
        session.endComposition()
        #expect(session.hasCompleteResult)
        #expect(provider.requests.count == 1)
    }

    @Test("A configuration change withdraws the result and waits for an explicit resubmit")
    func invalidate() async {
        let session = makeSession()
        session.sourceDidChange("hello", cause: .paste)
        provider.send("你好")
        provider.finish()
        await eventually { session.phase == .completed }

        session.invalidate(reason: .modelChanged)
        #expect(session.phase == .stale(.modelChanged))
        #expect(session.translation.isEmpty)
        #expect(session.completedResultID == nil)
        scheduler.advance(by: .seconds(2))
        #expect(provider.requests.count == 1)
    }

    @Test("Hiding the window cancels work, keeps a complete result and never resubmits")
    func suspend() async {
        let session = makeSession()
        session.sourceDidChange("hello", cause: .edit)
        session.suspend()
        #expect(session.phase == .stale(.interrupted))
        scheduler.advance(by: .seconds(2))
        #expect(provider.requests.isEmpty)

        session.submit()
        provider.send("你")
        await eventually { session.phase == .streaming }
        session.suspend()
        #expect(session.phase == .stopped)

        session.reset()
        #expect(session.phase == .empty)
        #expect(session.sourceText.isEmpty)
        #expect(session.translation.isEmpty)
    }

    @Test("The mock provider streams the whole canned translation without a network")
    func mockProvider() async throws {
        let request = TranslationRequest.sample(.compose(.natural), "先别合并这个 PR，等 CI 通过再说。")
        let mock = MockTranslationProvider(firstChunkDelay: .milliseconds(1), chunkInterval: .zero)
        var received = ""
        var pieceCount = 0
        for try await chunk in mock.translate(request) {
            if case .content(let text) = chunk {
                received += text
                pieceCount += 1
            }
        }
        #expect(received == "Please wait for CI to pass before merging this PR.")
        #expect(pieceCount > 1)

        let formal = TranslationRequest.sample(.compose(.formal), request.sourceText)
        #expect(MockTranslationProvider.output(for: formal) != received)

        let reading = TranslationRequest.sample(.reading, MockTranslationProvider.readingDemoSource)
        #expect(MockTranslationProvider.output(for: reading) == MockTranslationProvider.readingDemoTranslation)
        let long = String(repeating: "word ", count: 200)
        #expect(MockTranslationProvider.pieces(of: long).joined() == long)
    }
}
