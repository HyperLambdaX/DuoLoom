import Foundation
import Testing
@testable import DuoLoom

@Suite("Server-sent events (SPEC §5.3)")
struct ServerSentEventTests {
    private func payloads(_ bytes: [UInt8]) throws -> (events: [String], isUnfinished: Bool) {
        var parser = ServerSentEventParser()
        var events: [String] = []
        for byte in bytes {
            if let event = try parser.receive(byte) { events.append(event.data) }
        }
        return (events, parser.hasUnfinishedEvent)
    }

    @Test("Events end with an empty line, whatever the line ending", arguments: ["\n", "\r\n", "\r"])
    func lineEndings(_ end: String) throws {
        let text = ["data: one", "", ": comment", "", "event: x", "id: 1", "data:two", "data: 三", "", ""].joined(separator: end)
        let result = try payloads(Array(text.utf8))
        #expect(result.events == ["one", "two\n三"])
        #expect(!result.isUnfinished)
    }

    @Test("Comments, unknown fields and empty lines are no events, and a leading BOM is dropped")
    func ignored() throws {
        let result = try payloads([0xEF, 0xBB, 0xBF] + Array("data: a\n\n\n\n: keep-alive\n\nretry: 5\n\ndatabase: x\n\n".utf8))
        #expect(result.events == ["a"])
        #expect(!result.isUnfinished)
    }

    @Test("Whatever is not closed by an empty line is unfinished", arguments: [
        "data: a", "data: a\n", "da", "data: a\n\nx", "event: error\n", "data: a\n\nid: 7\n", "data: a\n\n: comment",
    ])
    func unfinished(_ text: String) throws {
        #expect(try payloads(Array(text.utf8)).isUnfinished)
    }

    @Test("Invalid UTF-8 is an error on every line, not a replacement character", arguments: ["data: ", ": ", "", "id: "])
    func invalidText(_ start: String) {
        #expect(throws: ServerSentEventParser.InvalidText.self) {
            try payloads(Array(start.utf8) + [0xE4, 0xBD] + Array("\n\n".utf8))
        }
    }

    @Test("Events keep their name, and an error needs no data")
    func names() throws {
        var parser = ServerSentEventParser()
        var events: [ServerSentEvent] = []
        for byte in "event: a\ndata: 1\n\ndata: 2\n\nevent: ping\n\nevent:error\n\n".utf8 {
            if let event = try parser.receive(byte) { events.append(event) }
        }
        #expect(events == [ServerSentEvent(name: "a", data: "1"), ServerSentEvent(data: "2"), ServerSentEvent(name: "error", data: "")])
    }
}

/// The real provider from the bytes of a reply up to the compose window's automatic copy.
@Suite("Complete and incomplete replies (R08, R09, P03)")
struct ReplyTests {
    private let credentials = MemoryCredentialStore()
    private let pasteboard = FakePasteboard()
    private let scheduler = ManualScheduler()
    private let defaults = makeDefaults()

    /// A compose window that is in front, with an open round, using a model of `stub`.
    private func makeModel(_ stub: StubService, endPolicy: EndPolicy = .strict) async throws -> ComposeModel {
        let preferences = Preferences(defaults: defaults)
        let profile = try await stub.makeProfile(in: credentials, endPolicy: endPolicy)
        preferences.serviceProfiles = [profile]
        preferences.modelSelection = [.compose: ModelReference(serviceID: profile.id, modelID: "fast")]
        let model = ComposeModel(
            preferences: preferences, pasteboard: pasteboard,
            services: ServiceStore(preferences: preferences, credentials: credentials),
            provider: StubService.makeProvider(credentials: credentials), scheduler: scheduler
        )
        model.isOperationTarget = { true }
        model.panelDidOpen(sourceApp: nil)
        return model
    }

    private func translate(_ model: ComposeModel, _ text: String = "你好") async {
        model.sourceDidChange(text, cause: .paste)
        _ = model.performReturn()
        #expect(await eventually { !model.session.isInFlight })
        // Whatever still arrives must not change anything.
        await settle()
    }

    private func failure(_ model: ComposeModel) -> TranslationFailure? {
        if case .failed(let failure) = model.session.phase { failure } else { nil }
    }

    @Test("fixtures.json streamCompletion (R09), with the strict rule and with a clean end allowed", arguments: Fixtures.shared.streamCompletion, [EndPolicy.strict, .allowsCleanEOF])
    func completion(_ fixture: Fixtures.StreamCompletionCase, _ policy: EndPolicy) async throws {
        var steps: [StubService.Step] = []
        for event in fixture.events {
            switch event {
            case "content": steps.append(.bytes(Wire.content("Hello.")))
            case "reasoning": steps.append(.bytes(Wire.reasoning("secret thought")))
            case "stop": steps.append(.bytes(Wire.stop))
            case "done": steps.append(.bytes(Wire.done))
            case "usage_empty_choices": steps.append(.bytes(Wire.usage))
            case "length": steps.append(.bytes(Wire.finish("length")))
            case "refusal": steps.append(.bytes(Wire.refusal))
            case "tool_call": steps.append(.bytes(Wire.toolCall))
            case "partial_event": steps.append(.bytes(Array(#"data: {"choices":[{"index""#.utf8)))
            case "partial_stop": steps.append(.bytes(Array(Wire.stop.dropLast())))
            case "partial_utf8": steps.append(.bytes(Array("data: ".utf8) + [0xE4, 0xBD]))
            case "transport_error": steps.append(.fail(.networkConnectionLost))
            case "clean_eof": steps.append(.end)
            case "cancel": steps.append(.hold)
            default: Issue.record("unknown event \(event)")
            }
        }
        let stub = StubService(steps + [.end])
        let model = try await makeModel(stub, endPolicy: policy)
        if fixture.events.contains("cancel") {
            model.sourceDidChange("你好", cause: .paste)
            _ = model.performReturn()
            #expect(await eventually { model.session.translation == "Hello." })
            model.session.stop()
            #expect(await eventually { stub.cancelledCount == 1 })
        } else {
            await translate(model)
        }

        let isComplete = policy == .strict ? fixture.strict : fixture.allowCleanEOF
        #expect(model.session.hasCompleteResult == isComplete)
        #expect(pasteboard.writes == (isComplete ? ["Hello."] : []))
        #expect(model.copyTranslation() == isComplete)
        #expect(stub.requests.count == 1)
        #expect(!model.session.translation.contains("secret"))
    }

    @Test("Characters split over packets arrive whole, and several events in one packet all count")
    func packets() async throws {
        let bytes = Wire.keepAlive + Wire.content("Emoji 👩‍💻 ") + Wire.content("和中文") + Wire.stop + Wire.usage + Wire.done
        let split = StubService(bytes.map { .bytes([$0]) } + [.end])
        let model = try await makeModel(split)
        await translate(model)
        #expect(model.session.translation == "Emoji 👩‍💻 和中文")
        #expect(pasteboard.writes == ["Emoji 👩‍💻 和中文"])

        let whole = StubService([.bytes(bytes), .hold])
        let other = try await makeModel(whole)
        await translate(other)
        #expect(other.session.hasCompleteResult)
        // `[DONE]` settles the reply; the open connection is closed from this side.
        #expect(await eventually { whole.cancelledCount == 1 })
    }

    @Test("The last text and stop may share an event; text after stop and other candidates do not count")
    func sameEvent() async throws {
        let last = Wire.event(#"{"choices":[{"index":0,"delta":{"content":" world."},"finish_reason":"stop"}]}"#)
        let stub = StubService([
            .bytes(Wire.content("Hello") + Wire.content("Other", index: 1) + last + Wire.content(" More") + Wire.done), .end,
        ])
        let model = try await makeModel(stub)
        await translate(model)
        #expect(model.session.translation == "Hello world.")
        #expect(pasteboard.writes == ["Hello world."])
    }

    @Test("R09: an error, a refusal or a broken end around stop is never copied, in whatever form it comes", arguments: [
        ("error event", Array("event: error\n".utf8) + Wire.event(#"{"message":"overloaded"}"#) + Wire.stop + Wire.done, false),
        ("error event after stop", Wire.stop + Array("event: error\n".utf8) + Wire.event(#"{"message":"overloaded"}"#) + Wire.done, false),
        ("error event in plain text", Wire.stop + Array("event: error\n".utf8) + Wire.event("overloaded") + Wire.done, false),
        ("error event without data", Wire.stop + Array("event: error\n\n".utf8) + Wire.done, false),
        ("error without wrapper", Wire.stop + Wire.event(#"{"object":"error","message":"overloaded","code":500}"#) + Wire.done, false),
        ("unclosed event", Wire.stop + Array("event: error\n".utf8), false),
        ("unclosed field", Wire.stop + Array("id: 7\n".utf8), false),
        ("broken text", Wire.stop + [0xE4, 0xBD, 0x0A, 0x0A], false),
        ("broken text before done", Wire.stop + [0xE4, 0xBD, 0x0A, 0x0A] + Wire.done, false),
        ("one candidate twice, refused", Wire.event(#"{"choices":[{"index":0,"finish_reason":"stop"},{"index":0,"delta":{"refusal":"No."}}]}"#) + Wire.done, false),
        ("one candidate twice, cut", Wire.event(#"{"choices":[{"index":0,"finish_reason":"stop"},{"index":0,"finish_reason":"length"}]}"#) + Wire.done, false),
        ("ping", Wire.stop + Array("event: ping\n".utf8) + Wire.event(#"{"type":"ping"}"#) + Wire.done, true),
        ("last comment", Wire.stop + Array(": bye\n".utf8), true),
    ] as [(String, [UInt8], Bool)])
    func disturbedEnd(_ name: String, _ bytes: [UInt8], _ isComplete: Bool) async throws {
        let model = try await makeModel(StubService([.bytes(Wire.content("Hello.") + bytes), .end]), endPolicy: .allowsCleanEOF)
        await translate(model)
        #expect(pasteboard.writes == (isComplete ? ["Hello."] : []), "\(name): \(model.session.phase)")
        #expect(model.session.hasCompleteResult == isComplete)
    }

    @Test("R08: reasoning shows as Thinking… and its text appears nowhere")
    func reasoning() async throws {
        let stub = StubService([.bytes(Wire.reasoning("secret one")), .bytes(Wire.reasoning("secret two")), .hold])
        let model = try await makeModel(stub)
        model.sourceDidChange("你好", cause: .paste)
        _ = model.performReturn()
        #expect(model.footer.status == .progress("Translating…"))
        #expect(await eventually { model.session.phase == .thinking })
        #expect(model.footer.status == .progress("Thinking…"))
        #expect(model.footer.action == .stop)
        #expect(model.session.translation.isEmpty)
        model.session.stop()

        stub.answer(with: [.bytes(Wire.reasoning("secret three") + Wire.content("Hello.") + Wire.stop + Wire.done), .end])
        await translate(model, "你好吗")
        #expect(pasteboard.writes == ["Hello."])
    }

    @Test("P03: every failure keeps the draft, says what helps, and is never tried again", arguments: [
        (401, #"{"error":{"message":"Incorrect API key provided: sk-test-0123456789","code":"invalid_api_key"}}"#, "did not accept the API key", true),
        (402, #"{"error":{"message":"Insufficient Balance"}}"#, "balance is used up", true),
        (403, "{}", "denied access to fast", true),
        (404, #"{"error":{"code":"model_not_found"}}"#, "has no model fast", true),
        (404, "not found", "does not know fast", true),
        (400, #"{"error":{"message":"Unsupported role: 'developer'.","param":"messages"}}"#, "rejected the request for fast (400): Unsupported role: 'developer'.", true),
        (400, #"{"error":{"message":"too long","code":"context_length_exceeded"}}"#, "too long for fast", false),
        (413, "", "too long for fast", false),
        (429, #"{"error":{"type":"insufficient_quota","code":"credit_balance_exhausted"}}"#, "quota is used up", true),
        (429, #"{"error":{"type":"insufficient_quota","code":"project_spend_limit_exceeded"}}"#, "quota is used up", true),
        (429, #"{"type":"insufficient_quota"}"#, "quota is used up", true),
        (429, #"{"error":{"code":"organization_usage_limit_exceeded"}}"#, "quota is used up", true),
        (429, #"{"error":{"type":"insufficient_quota","code":"rate_limit_exceeded"}}"#, "quota is used up", true),
        (429, #"{"error":{"type":"rate_limit_error","code":"slow_down"}}"#, "Try again in 20 s", false),
        (429, #"{"error":{"type":"rate_limit_error","code":"tokens_limit_exceeded"}}"#, "Try again in 20 s", false),
        (429, #"{"error":{"type":"tokens","code":"rate_limit_exceeded"}}"#, "Try again in 20 s", false),
        (500, "", "has a problem right now (500)", false),
        (503, #"{"error":"overloaded"}"#, "has a problem right now (503)", false),
        (504, "<html></html>", "took too long to answer (504)", false),
        (302, "", "redirected the request", true),
    ])
    func httpErrors(_ status: Int, _ body: String, _ expected: String, _ needsSettings: Bool) async throws {
        let stub = StubService(status: status, headers: ["Retry-After": "19.2"], json: body)
        let model = try await makeModel(stub)
        await translate(model)
        let failure = try #require(failure(model))
        #expect(failure.summary.contains(expected), "\(failure.summary)")
        #expect(failure.needsSettings == needsSettings)
        #expect(!failure.summary.contains(StubService.key))
        #expect(model.footer.action == .retranslate)
        #expect(model.footer.showsSettingsButton == needsSettings)
        #expect(model.session.sourceText == "你好")
        #expect(pasteboard.writes.isEmpty)

        scheduler.advance(by: .seconds(600))
        await settle()
        #expect(stub.requests.count == 1)
        model.performCommandReturn()
        #expect(await eventually { stub.requests.count == 2 })
    }

    @Test("A connection failure stays accurate when the account is renamed during and after the test")
    func renamedConnectionFailure() async throws {
        let stub = StubService(status: 401, json: "{}")
        let profile = try await stub.makeProfile(in: credentials)
        let preferences = Preferences(defaults: defaults)
        preferences.serviceProfiles = [profile]
        let services = ServiceStore(preferences: preferences, credentials: credentials)
        let tester = ConnectionTester(
            services: services, provider: StubService.makeProvider(credentials: credentials), scheduler: scheduler
        )
        services.onProfilesChange = { [weak tester] in tester?.servicesDidChange() }
        let reference = SampleServices.reference(profile, 0)
        tester.start(reference)
        let started = try #require(tester.record(for: reference))
        #expect(started.outcome == .running)
        var draft = ServiceDraft(editing: profile)
        draft.name = "Home"
        try await services.save(draft)
        let expected = ConnectionTester.Outcome.failed("The service did not accept the API key. Check the key.")
        try #require(await eventually { tester.record(for: reference)?.outcome == expected })

        draft.name = "Work"
        try await services.save(draft)
        #expect(tester.record(for: reference)?.testID == started.testID)
        #expect(tester.record(for: reference)?.outcome == expected)
        #expect(stub.requests.count == 1)
    }

    @Test("Connection test explanations preserve model IDs and provider details even when they contain the account name")
    func connectionFailureDetails() {
        let request = TranslationRequest.sample(.connectionTest)
        var report = ServiceFailureReport(request: request)
        report.key = StubService.key
        let body = ServiceErrorBody(message: "Unsupported OpenAI role. \(StubService.key)")
        let failure = report.failure(status: 400, body: body, retryAfter: nil)
        #expect(failure.summary == "The service rejected the request for \(request.target.modelID) (400): Unsupported OpenAI role. •••. Check the model settings.")
        #expect(report.failure(CredentialIssue.missing).summary == "There is no API key for this service. Enter it in the settings.")
        #expect(report.failure(.malformed).summary.hasPrefix("The service sent"))
    }

    @Test("P03: an error status counts although its explanation stalls or breaks off", arguments: [
        [.hold], [.pause, .fail(.networkConnectionLost)], [.end],
    ] as [[StubService.Step]])
    func brokenExplanation(_ ending: [StubService.Step]) async throws {
        let stub = StubService(status: 401, headers: ["Content-Type": "application/json"], [.bytes(Array(#"{"error":{"mess"#.utf8))] + ending)
        let model = try await makeModel(stub)
        model.sourceDidChange("你好", cause: .paste)
        _ = model.performReturn()
        #expect(await eventually(timeout: .seconds(8)) { !model.session.isInFlight })
        #expect(failure(model)?.summary == "Stub did not accept the API key. Check the key.")
        #expect(failure(model)?.needsSettings == true)
        #expect(stub.requests.count == 1)
    }

    @Test("Stopping while an explanation is awaited stops, without an error")
    func stoppedDuringExplanation() async throws {
        let stub = StubService(status: 401, headers: ["Content-Type": "application/json"], [.bytes([0x7B]), .hold])
        let model = try await makeModel(stub)
        model.sourceDidChange("你好", cause: .paste)
        _ = model.performReturn()
        #expect(await eventually { stub.requests.count == 1 })
        model.session.stop()
        #expect(await eventually { stub.cancelledCount == 1 })
        await settle()
        #expect(model.session.phase == .stopped)
    }

    @Test("P03: failures after the first words keep them, marked as incomplete", arguments: [
        ([.bytes(Wire.finish("length")), .bytes(Wire.done), .end], "length limit"),
        ([.bytes(Wire.finish("content_filter")), .end], "content filter"),
        ([.bytes(Wire.finish("insufficient_system_resource")), .end], "stopped before"),
        ([.bytes(Wire.refusal), .bytes(Wire.stop), .bytes(Wire.done), .end], "declined"),
        ([.bytes(Wire.event(#"{"error":{"message":"Overloaded","type":"server_error"}}"#)), .bytes(Wire.done), .end], "reported an error: Overloaded"),
        ([.bytes(Wire.event("not json")), .bytes(Wire.done), .end], "not a Chat Completions stream"),
        ([.pause, .fail(.networkConnectionLost)], "connection was lost"),
        ([.end], "ended early"),
    ] as [([StubService.Step], String)])
    func interrupted(_ steps: [StubService.Step], _ expected: String) async throws {
        let stub = StubService([.bytes(Wire.content("Partial"))] + steps)
        let model = try await makeModel(stub)
        await translate(model)
        #expect(failure(model)?.summary.contains(expected) == true, "\(model.session.phase)")
        #expect(model.session.translation == "Partial")
        #expect(model.failure?.hasPrefix("Translation incomplete. ") == true)
        #expect(model.footer.status == .none)
        #expect(!model.copyTranslation())
        #expect(pasteboard.changeCount == 100)
        #expect(stub.requests.count == 1)
    }

    @Test("Network errors tell offline, address, certificate and other problems apart", arguments: [
        (URLError.Code.notConnectedToInternet, "offline", false), (.cannotFindHost, "Cannot find", true),
        (.serverCertificateUntrusted, "No secure connection", true), (.serverCertificateHasBadDate, "No secure connection", true),
        (.timedOut, "did not answer in time", false), (.cannotConnectToHost, "Cannot connect", false),
    ])
    func networkErrors(_ code: URLError.Code, _ expected: String, _ needsSettings: Bool) async throws {
        let model = try await makeModel(StubService([.fail(code)]))
        await translate(model)
        #expect(failure(model)?.summary.contains(expected) == true, "\(model.session.phase)")
        #expect(failure(model)?.needsSettings == needsSettings)
    }

    @Test("A web page or a JSON reply with status 200 is not a translation", arguments: ["text/html", "application/json"])
    func notAStream(_ type: String) async throws {
        let stub = StubService(headers: ["Content-Type": type], [.bytes(Wire.content("Hi") + Wire.stop + Wire.done), .end])
        let model = try await makeModel(stub)
        await translate(model)
        #expect(failure(model)?.needsSettings == true)
        #expect(model.session.translation.isEmpty)
    }

    @Test("P05: without access to the key nothing is sent", arguments: [
        CredentialIssue.denied, .missing, .boundElsewhere, .unreadable, .keychain(-1),
    ])
    func noKey(_ issue: CredentialIssue) async throws {
        let stub = StubService([.bytes(Wire.content("Hi") + Wire.stop + Wire.done), .end])
        let model = try await makeModel(stub)
        credentials.issue = issue
        await translate(model)
        #expect(failure(model)?.needsSettings == true)
        #expect(stub.requests.isEmpty)
        #expect(model.session.sourceText == "你好")

        credentials.issue = nil
        model.performCommandReturn()
        #expect(await eventually { model.session.hasCompleteResult })
        #expect(stub.requests.count == 1)
    }

    @Test("Retry-After is read as seconds or as a date")
    func retryAfter() {
        #expect(ServiceFailureReport.seconds(retryAfter: "20") == 20)
        #expect(ServiceFailureReport.seconds(retryAfter: "0") == 1)
        #expect(ServiceFailureReport.seconds(retryAfter: "soon") == nil)
        #expect(ServiceFailureReport.seconds(retryAfter: "-5") == nil)
        #expect(ServiceFailureReport.seconds(retryAfter: "Wed, 21 Oct 2015 07:28:00 GMT") == nil)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let seconds = ServiceFailureReport.seconds(retryAfter: formatter.string(from: .now + 60))
        #expect((58...61).contains(seconds ?? 0))
    }
}
