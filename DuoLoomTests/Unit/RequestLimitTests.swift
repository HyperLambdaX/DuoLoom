import Foundation
import Testing
@testable import DuoLoom

@Suite("Time limits (R08, C06, SPEC §5.4)")
struct RequestLimitTests {
    private let provider = ScriptedProvider()
    private let scheduler = ManualScheduler()

    /// A reading session whose model waits as `timeouts` says. The request is on its way.
    private func start(_ timeouts: TimeoutPolicy = .standard) async -> TranslationSession {
        var profile = SampleServices.deepSeek
        profile.models[0].timeouts = timeouts
        let model = ModelOption(target: profile.target(modelID: profile.models[0].modelID)!, serviceName: "", shortName: "")
        let session = TranslationSession(
            mode: .reading, provider: provider, scheduler: scheduler, eligibility: { _ in .eligible },
            requestContext: { RequestContext(model: model) }
        )
        session.sourceDidChange("Hello", cause: .paste)
        provider.send(chunk: .sent)
        await settle()
        return session
    }

    private func summary(_ session: TranslationSession) -> String? {
        if case .failed(let failure) = session.phase { failure.summary } else { nil }
    }

    @Test("Without any output the wait ends after 30 s, or 90 s for a reasoning model", arguments: [
        (TimeoutPolicy.standard, 30), (.reasoning, 90),
    ])
    func firstProgress(_ policy: TimeoutPolicy, _ seconds: Int) async {
        let session = await start(policy)
        scheduler.advance(by: .seconds(seconds) - .milliseconds(1))
        #expect(session.phase == .requesting)
        scheduler.advance(by: .milliseconds(1))
        #expect(summary(session) == "No answer within \(seconds) s. Try again.")

        // Nothing that arrives now counts, and nothing is sent again.
        provider.send("你好")
        provider.finish()
        scheduler.advance(by: .seconds(600))
        await settle()
        #expect(session.translation.isEmpty)
        #expect(session.completedResultID == nil)
        #expect(provider.requests.count == 1)
    }

    @Test("The clock starts when the request is sent, not while the Keychain asks")
    func startsWhenSent() async {
        let session = TranslationSession(
            mode: .reading, provider: provider, scheduler: scheduler, eligibility: { _ in .eligible },
            requestContext: { RequestContext(model: SampleServices.model(for: .reading)) }
        )
        session.sourceDidChange("Hello", cause: .paste)
        scheduler.advance(by: .seconds(120))
        #expect(session.phase == .requesting)
        provider.send(chunk: .sent)
        await settle()
        scheduler.advance(by: .seconds(30))
        #expect(summary(session)?.hasPrefix("No answer") == true)
    }

    @Test("After the first output, 45 s without reasoning, text or stop end the request")
    func activity() async {
        let session = await start()
        scheduler.advance(by: .seconds(29))
        for chunk in [TranslationChunk.reasoning, .content("你好"), .stop] {
            provider.send(chunk: chunk)
            await settle()
            scheduler.advance(by: .seconds(44))
            #expect(session.isInFlight)
        }
        scheduler.advance(by: .seconds(1))
        #expect(summary(session) == "The reply stalled for 45 s. Try again.")
        #expect(session.translation == "你好")
    }

    @Test("Reasoning that never stops ends after 300 s")
    func total() async {
        let session = await start(.reasoning)
        for _ in 0..<9 {
            scheduler.advance(by: .seconds(30))
            provider.send(chunk: .reasoning)
            await settle()
        }
        scheduler.advance(by: .seconds(29))
        #expect(session.phase == .thinking)
        scheduler.advance(by: .seconds(1))
        #expect(summary(session) == "Not finished after 5 minutes. Shorten the text or choose another model.")
    }

    @Test("A finished, stopped or replaced request leaves no limit behind")
    func limitsEnd() async {
        let session = await start()
        provider.send("你好")
        provider.finish()
        await eventually { session.phase == .completed }
        #expect(scheduler.pendingCount == 0)

        session.sourceDidChange("Again", cause: .paste)
        provider.send(chunk: .sent)
        await settle()
        session.stop()
        #expect(scheduler.pendingCount == 0)
        scheduler.advance(by: .seconds(600))
        #expect(session.phase == .stopped)
    }

    @Test("Only keep-alive comments do not extend the wait")
    func keepAlive() async throws {
        let credentials = MemoryCredentialStore()
        let stub = StubService([.bytes(Wire.keepAlive), .bytes(Wire.usage), .bytes(Wire.content("")), .bytes(Wire.reasoning("")), .hold])
        let target = try #require(try await stub.makeProfile(in: credentials).target(modelID: "fast"))
        var chunks: [TranslationChunk] = []
        var end: RequestRun.End?
        let run = RequestRun(
            .sample(target: target), provider: StubService.makeProvider(credentials: credentials), scheduler: scheduler,
            onChunk: { chunks.append($0) }, onEnd: { end = $0 }
        )
        #expect(await eventually { scheduler.pendingCount == 2 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(chunks == [.sent])
        scheduler.advance(by: .seconds(30))
        guard case .failed(let error) = end else { Issue.record("no failure"); return }
        #expect((error as? TranslationFailure)?.summary.hasPrefix("No answer") == true)
        // The connection is closed as well.
        #expect(await eventually { stub.cancelledCount == 1 })
        run.cancel()
    }
}

@Suite("Windows without a service (P02, SPEC §2.3)")
struct UnconfiguredWindowTests {
    private let rig = WindowRig()

    private func removeServices() async throws {
        for profile in rig.services.profiles { try await rig.services.delete(profile.id) }
    }

    @Test("P02: without a service drafts can be edited and nothing is sent; the button leads to the settings")
    func unconfigured() async throws {
        try await removeServices()
        rig.open()
        rig.edit("请检查")
        rig.compose.sourceDidChange("请检查这个模块", cause: .paste)
        #expect(rig.phase == .unconfigured)
        #expect(rig.compose.footer.action == .setUpProvider)
        #expect(rig.compose.footer.action.title == "Set Up Provider")
        #expect(rig.compose.footer.isActionEnabled)

        #expect(!rig.pressReturn())
        #expect(rig.compose.hint?.status == .info("Click Set Up Provider to choose a service"))
        rig.compose.performCommandReturn()
        #expect(rig.compose.performPrimaryAction(.setUpProvider).opensServices)
        rig.compose.selectStyle(.formal)
        #expect(rig.phase == .unconfigured)
        #expect(rig.draft == "请检查这个模块")

        rig.compose.sourceDidChange("only English", cause: .edit)
        #expect(rig.phase == .untranslatable)
        rig.compose.sourceDidChange("", cause: .edit)
        #expect(rig.phase == .empty)

        rig.reading.sourceDidChange("Hello", cause: .paste)
        rig.reading.performCommandReturn()
        #expect(rig.reading.footer.status == .info("Choose a translation service first"))
        #expect(rig.reading.footer.showsSettingsButton)
        rig.scheduler.advance(by: .seconds(5))
        #expect(rig.composeProvider.requests.isEmpty && rig.readingProvider.requests.isEmpty)
        #expect(rig.pasteboard.changeCount == 100)
    }

    @Test("P02: setting up a service does not send the draft; the user does")
    func configuredLater() async throws {
        try await removeServices()
        rig.open()
        rig.edit("请检查")
        var draft = ServiceDraft(type: .deepSeek)
        draft.key = "sk-a"
        try await rig.services.save(draft, useFor: [.compose])
        #expect(rig.phase == .ready)
        rig.scheduler.advance(by: .seconds(5))
        #expect(rig.composeProvider.requests.isEmpty)

        rig.pressReturn()
        #expect(rig.composeProvider.requests.map(\.sourceText) == ["请检查"])
        #expect(rig.composeProvider.requests.first?.target.serviceID == draft.id)
    }

    @Test("§2.3: with the model gone and another one chosen, a draft that was translated is to be translated again, a new one or an edited one just translated", arguments: ["new", "translated", "edited", "edited without a model"])
    func modelGoneAndBack(_ draft: String) async throws {
        rig.open()
        rig.type("请检查")
        if draft != "new" {
            rig.pressReturn()
            await rig.succeed()
        }
        if draft == "edited" { rig.type("请再检查") }
        let requests = rig.composeProvider.requests.count
        try await rig.services.delete(SampleServices.openAI.id)
        #expect(rig.phase == .unconfigured)
        if draft == "edited without a model" { rig.type("请再检查") }
        rig.services.select(SampleServices.reference(SampleServices.deepSeek, 0), for: .compose)
        let isAgain = draft == "translated"
        #expect(rig.phase == (isAgain ? .stale(.modelChanged) : .ready))
        #expect(rig.compose.footer.action == (isAgain ? .retranslate : .translate))
        #expect(rig.compose.footer.status == (isAgain ? .info("Model changed") : .none))

        rig.compose.selectStyle(.formal)
        #expect(rig.compose.footer.status == (isAgain ? .info("Style changed") : .none))
        #expect(rig.composeProvider.requests.count == requests)
        rig.pressReturn()
        #expect(rig.composeProvider.requests.count == requests + 1)
    }

    @Test("P02, R06: another service ends the running request of that window; its late reply is neither shown nor copied")
    func switchService() async {
        rig.open()
        rig.edit("请检查")
        rig.reading.sourceDidChange("Hello", cause: .paste)
        rig.services.select(SampleServices.reference(SampleServices.deepSeek, 0), for: .compose)
        rig.composeProvider.send("Please check.")
        rig.composeProvider.finish()
        await settle()
        #expect(rig.phase == .stale(.modelChanged))
        #expect(rig.compose.session.translation.isEmpty)
        #expect(rig.pasteboard.writes.isEmpty)
        #expect(rig.composeProvider.requests.count == 1)

        rig.readingProvider.send("你好")
        rig.readingProvider.finish()
        #expect(await eventually { rig.reading.session.hasCompleteResult })
    }

    @Test("A finished translation goes away with the model it came from, and is not copied by a renamed one")
    func deletedModel() async throws {
        rig.open()
        rig.edit("请检查")
        await rig.succeed()
        #expect(rig.pasteboard.writes == ["English."])
        var draft = ServiceDraft(editing: SampleServices.openAI)
        draft.name = "Renamed"
        try await rig.services.save(draft)
        #expect(rig.compose.hasCurrentReceipt)

        draft = ServiceDraft(editing: rig.services.profile(SampleServices.openAI.id)!)
        draft.models.removeFirst()
        try await rig.services.save(draft)
        #expect(rig.phase == .unconfigured)
        #expect(rig.compose.session.translation.isEmpty)
        #expect(!rig.compose.hasCurrentReceipt)
        #expect(rig.pasteboard.writes.count == 1)
    }
}

@Suite("Connection tests (B08, P02)")
struct ConnectionTesterTests {
    private let rig = WindowRig()
    private let provider = ScriptedProvider()
    private let tester: ConnectionTester
    private let luna = SampleServices.reference(SampleServices.openAI, 0)
    private let terra = SampleServices.reference(SampleServices.openAI, 1)

    init() {
        tester = ConnectionTester(services: rig.services, provider: provider, scheduler: rig.scheduler)
        rig.services.onProfilesChange = { [tester] in tester.servicesDidChange() }
    }

    private func outcome(_ reference: ModelReference) -> ConnectionTester.Outcome? {
        tester.record(for: reference)?.outcome
    }

    @Test("P02: a test sends the fixed sentence with the model's own settings and leaves drafts, windows and clipboard alone")
    func fixedSample() async {
        rig.open()
        rig.compose.selectStyle(.academic)
        rig.edit("我的草稿")
        tester.start(luna)
        rig.compose.selectStyle(.casual)
        #expect(provider.requests.map(\.instruction) == [.connectionTest])
        #expect(provider.requests.map(\.sourceText) == ["你好，世界。"])
        #expect(provider.requests[0].target == rig.services.option(luna)?.target)
        #expect(outcome(luna) == .running)

        provider.send("Hello, world.")
        provider.finish()
        #expect(await eventually { outcome(luna) == .passed })
        #expect(rig.pasteboard.changeCount == 100)
        #expect(rig.pasteboard.contentReadCount == 0)
        // One for the text and one for the other style; the test itself starts none.
        #expect(rig.composeProvider.requests.map(\.style) == [.academic, .casual])
        #expect(rig.draft == "我的草稿")
    }

    @Test("B08: one model passing says nothing about another, also when the replies arrive late")
    func perModel() async {
        tester.start(luna)
        tester.start(terra)
        provider.fail("denied", 1)
        #expect(await eventually { outcome(terra) == .failed("denied") })
        provider.send("Hello.", to: 0)
        provider.finish(0)
        #expect(await eventually { outcome(luna) == .passed })
        #expect(outcome(terra) == .failed("denied"))
        #expect(outcome(SampleServices.reference(SampleServices.deepSeek, 0)) == nil)
    }

    @Test("B08: a newer test of the same model replaces the older one")
    func replaced() async {
        tester.start(luna)
        let first = tester.record(for: luna)?.testID
        tester.start(luna)
        provider.fail("old", 0)
        await settle()
        #expect(outcome(luna) == .running)
        #expect(tester.record(for: luna)?.testID != first)
        provider.send("Hello.", to: 1)
        provider.finish(1)
        #expect(await eventually { outcome(luna) == .passed })
    }

    @Test("B08: a new key drops every result of the service, a new role only that model's", arguments: [true, false])
    func outdated(_ newKey: Bool) async throws {
        for (index, reference) in [luna, terra].enumerated() {
            tester.start(reference)
            provider.send("Hello.", to: index)
            provider.finish(index)
            #expect(await eventually { outcome(reference) == .passed })
        }
        tester.start(luna)

        var draft = ServiceDraft(editing: SampleServices.openAI)
        if newKey { draft.key = "sk-new" } else { draft.models[0].role = .system }
        try await rig.services.save(draft)
        #expect(outcome(luna) == nil)
        #expect(outcome(terra) == (newKey ? nil : .passed))

        // The test that was running reports to nobody.
        provider.send("Hello.", to: 2)
        provider.finish(2)
        await settle()
        #expect(outcome(luna) == nil)
    }

    @Test("B08: a key saved at the second attempt ends the work and the test that still used the old one")
    func retriedKey() async throws {
        rig.open()
        var draft = ServiceDraft(editing: SampleServices.openAI)
        draft.key = "sk-new"
        rig.credentials.issue = .denied
        await #expect(throws: CredentialIssue.denied) { try await rig.services.save(draft) }
        rig.credentials.issue = nil

        rig.edit("请检查")
        tester.start(luna)
        #expect(rig.composeProvider.requests.count == 1 && provider.requests.count == 1)
        try await rig.services.save(draft)
        rig.composeProvider.send("Old key.")
        rig.composeProvider.finish()
        provider.send("Hello.")
        provider.finish()
        await settle()
        #expect(rig.phase == .stale(.modelChanged))
        #expect(rig.pasteboard.writes.isEmpty)
        #expect(outcome(luna) == nil)
    }

    @Test("HTTP 200 alone is no success: an empty, cut off or silent reply fails")
    func incomplete() async {
        tester.start(luna)
        provider.finish(0)
        #expect(await eventually { outcome(luna) == .failed("The model answered with an empty text.") })
        tester.start(luna)
        provider.send("Hello.", to: 1)
        provider.cutOff(1)
        #expect(await eventually { outcome(luna) == .failed("The reply ended early.") })
        tester.start(luna)
        provider.send(chunk: .sent, to: 2)
        await settle()
        rig.scheduler.advance(by: .seconds(30))
        #expect(outcome(luna) == .failed("No answer within 30 s. Try again."))
    }
}
