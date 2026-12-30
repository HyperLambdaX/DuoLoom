import AppKit
import SwiftUI
import Testing
@testable import DuoLoom

/// Renders for visual review (`WindowSnapshot.save`). The windows are never shown.
@Suite("Settings and service states, rendered off screen")
struct SettingsRenderTests {
    private func render(_ view: some View, size: NSSize, name: String) async throws {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.setContentSize(size)
        try await Task.sleep(for: .milliseconds(300))
        try WindowSnapshot.save(window, name: name)
    }

    @Test("The services tab: nothing set up, and two services with test results")
    func services() async throws {
        let size = NSSize(width: 580, height: 760)
        let defaults = makeDefaults()
        let empty = ServiceStore(preferences: Preferences(defaults: defaults), credentials: MemoryCredentialStore())
        let provider = ScriptedProvider()
        try await render(
            ServiceSettings(
                services: empty, tester: ConnectionTester(services: empty, provider: provider, scheduler: ManualScheduler()),
                list: ServiceList()
            ),
            size: size, name: "settings-services-empty"
        )

        let services = makeServices()
        var gateway = ServiceDraft(type: .custom)
        gateway.name = "Gateway"
        gateway.setAddress("https://gateway.example.com/team/v1")
        gateway.key = "unused"
        gateway.models = [ModelConfiguration(modelID: "translation-large")]
        try await services.save(gateway)
        let tester = ConnectionTester(services: services, provider: provider, scheduler: ManualScheduler())
        let reference = ModelReference(serviceID: gateway.id, modelID: "translation-large")
        tester.start(reference)
        provider.fail("Gateway did not accept the API key. Check the key.")
        await eventually { tester.record(for: reference)?.outcome != .running }
        let list = ServiceList()
        list.toggle(services.profile(gateway.id)!, tester: tester)
        try await render(ServiceSettings(services: services, tester: tester, list: list), size: size, name: "settings-services")
    }

    @Test("The editor for a new official service and for a custom one")
    func editor() async throws {
        let services = ServiceStore(preferences: Preferences(defaults: makeDefaults()), credentials: MemoryCredentialStore())
        let size = NSSize(width: 540, height: 598)
        try await render(ServiceEditor(services: services, profile: nil), size: size, name: "service-editor-new")

        var draft = ServiceDraft(type: .custom)
        draft.name = "Gateway"
        draft.setAddress("https://gateway.example.com/team/v1")
        draft.key = "unused"
        draft.models = [ModelConfiguration(modelID: "translation-large")]
        try await services.save(draft)
        try await render(
            ServiceEditor(services: services, profile: services.profiles[0]), size: size, name: "service-editor-custom"
        )
    }

    @Test("The bottom bar of the reading window at its smallest width, after failures")
    func readingBar() async throws {
        let services = makeServices()
        let target = SampleServices.model(for: .reading).target
        let report = ServiceFailureReport(serviceName: "DeepSeek", target: target)
        for (name, text, failure) in [
            ("offline", "你好", report.failure(URLError(.notConnectedToInternet))), ("denied", nil, report.failure(.denied)),
        ] as [(String, String?, TranslationFailure)] {
            let provider = ScriptedProvider()
            let model = ReadingModel(pasteboard: FakePasteboard(), services: services, provider: provider, scheduler: ManualScheduler())
            model.sourceDidChange("Hello", cause: .paste)
            if let text { provider.send(text) }
            await settle()
            provider.fail(failure)
            #expect(await eventually { model.footer.canRetry })
            try await render(
                ReadingBottomBar(model: model, services: services, openServices: {}),
                size: NSSize(width: ReadingMetrics.minimumSize.width, height: ReadingMetrics.bottomBarHeight),
                name: "reading-bar-\(name)"
            )
        }
    }

    @Test("U04: a settings window that loses the keyboard releases the next shortcut immediately")
    func tryItOnResign() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("duoloom.unit.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let registrar = FakeRegistrar()
        let coordinator = AppCoordinator(environment: .mock(defaults: makeDefaults(), pasteboard: pasteboard), registrar: registrar)
        let settings = coordinator.settingsController
        let keys = coordinator.hotKeys
        var triggered: [HotKeyAction] = []
        keys.onTrigger = { triggered.append($0) }
        keys.start()
        settings.recorder.beginTest(.reading)
        #expect(keys.testStates[.reading] == .waiting)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: settings.window)
        #expect(keys.testStates[.reading] == .idle)
        registrar.press(HotKeyAction.reading.defaultCombo)
        #expect(triggered == [.reading])
        #expect(!settings.window.isVisible)
    }

    @Test("Changing tabs ends recording and a pending Try It; the next shortcut opens its window")
    func recordingAcrossTabs() async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("duoloom.unit.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let registrar = FakeRegistrar()
        let coordinator = AppCoordinator(environment: .mock(defaults: makeDefaults(), pasteboard: pasteboard), registrar: registrar)
        let hotKeys = coordinator.hotKeys
        hotKeys.start()
        let recorder = coordinator.settingsController.recorder, navigation = coordinator.settingsController.navigation
        defer { recorder.stop() }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 620), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView(coordinator: coordinator, recorder: recorder, navigation: navigation))
        try await Task.sleep(for: .milliseconds(200))

        recorder.start(.compose)
        #expect(hotKeys.status(for: .reading) == .suspended)
        navigation.tab = .services
        #expect(await eventually { recorder.recordingAction == nil })
        #expect(HotKeyAction.allCases.allSatisfy { hotKeys.status(for: $0) == .registered })

        navigation.tab = .general
        await settle()
        var triggered: [HotKeyAction] = []
        hotKeys.onTrigger = { triggered.append($0) }
        recorder.beginTest(.reading)
        #expect(hotKeys.testStates[.reading] == .waiting)
        navigation.tab = .services
        #expect(await eventually { hotKeys.testStates[.reading] == .idle })
        registrar.press(HotKeyAction.reading.defaultCombo)
        #expect(triggered == [.reading])
    }

    /// Keep the subscription attached for the whole test, including model and row changes.
    private func hostServices(
        _ services: ServiceStore, tester: ConnectionTester, list: ServiceList,
        post: @escaping @MainActor (String) -> Void
    ) async throws -> NSWindow {
        services.onProfilesChange = { [weak tester] in tester?.servicesDidChange() }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 620), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: ServiceSettings(services: services, tester: tester, list: list)
                .environment(\.postAnnouncement, post)
        )
        try await Task.sleep(for: .milliseconds(200))
        return window
    }

    @Test("U04: changing another service with the same name and host does not re-announce an older test result")
    func addressChangeDoesNotReannounce() async throws {
        let services = makeServices()
        var first = ServiceDraft(type: .custom)
        first.name = "Gateway"
        first.setAddress("https://gateway.example.com/v1")
        first.key = "unused"
        first.models = [ModelConfiguration(modelID: "translation-large")]
        try await services.save(first)
        let profile = try #require(services.profile(first.id))

        let provider = ScriptedProvider()
        let tester = ConnectionTester(services: services, provider: provider, scheduler: ManualScheduler())
        let list = ServiceList()
        list.toggle(profile, tester: tester)

        var announcements: [String] = []
        let window = try await hostServices(services, tester: tester, list: list) { announcements.append($0) }
        defer { window.contentView = nil }

        let reference = ModelReference(serviceID: profile.id, modelID: "translation-large")
        tester.start(reference)
        #expect(await eventually { announcements.count == 1 })
        #expect(announcements[0].contains("Testing translation-large at gateway.example.com"))
        provider.send("Hello.")
        provider.finish()
        #expect(await eventually { announcements.count == 2 })
        #expect(announcements[1].contains("passed at"))

        // Adding and removing a same-name service on another path changes `displayAddress`,
        // which must not repeat the older result.
        var second = ServiceDraft(type: .custom)
        second.name = "Gateway"
        second.setAddress("https://gateway.example.com/work/v1")
        second.key = "unused"
        second.models = [ModelConfiguration(modelID: "translation-large")]
        try await services.save(second)
        #expect(services.displayAddress(for: profile) == "gateway.example.com/v1")
        try await Task.sleep(for: .milliseconds(200))
        #expect(announcements.count == 2)

        try await services.delete(second.id)
        #expect(services.displayAddress(for: profile) == "gateway.example.com")
        try await Task.sleep(for: .milliseconds(200))
        #expect(announcements.count == 2)

        // A genuinely new test still announces.
        tester.start(reference)
        #expect(await eventually { announcements.count == 3 })
    }

    @Test("P2-03: switching the selected test model does not miss completions or repeat older results")
    func switchingTestModelAnnouncesNewResultsOnce() async throws {
        let services = makeServices()
        let profile = SampleServices.openAI
        let firstID = profile.models[0].modelID
        let secondID = profile.models[1].modelID

        let provider = ScriptedProvider()
        let tester = ConnectionTester(services: services, provider: provider, scheduler: ManualScheduler())
        let list = ServiceList()
        list.toggle(profile, tester: tester)
        list.choose(firstID, of: profile)

        var announcements: [String] = []
        let window = try await hostServices(services, tester: tester, list: list) { announcements.append($0) }
        defer { window.contentView = nil }

        // Start testing A -> announces once.
        list.test(profile, tester: tester)
        #expect(await eventually { announcements.count == 1 })
        #expect(announcements[0].contains("Testing \(firstID)"))

        // Switch selection to B while A is still running -> no extra announcement.
        list.choose(secondID, of: profile)
        try await Task.sleep(for: .milliseconds(150))
        #expect(announcements.count == 1)

        // A fails while B is selected -> must announce A's failure immediately.
        provider.fail(TranslationFailure.settings("Bad API key."))
        #expect(await eventually { announcements.count == 2 })
        #expect(announcements[1].contains("\(firstID)"))
        #expect(announcements[1].contains("failed at"))

        // Switching back to A, then B, then A again must never repeat A's old failure.
        for choice in [firstID, secondID, firstID] {
            list.choose(choice, of: profile)
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(announcements.count == 2)
    }

    @Test("P2-01: concurrent test failures/timeouts announce every valid model and never announce deleted or reconfigured models")
    func concurrentTestsAnnounceEveryValidResult() async throws {
        let services = makeServices()
        let profile = SampleServices.openAI
        let firstID = profile.models[0].modelID
        let secondID = profile.models[1].modelID
        let firstRef = ModelReference(serviceID: profile.id, modelID: firstID)
        let secondRef = ModelReference(serviceID: profile.id, modelID: secondID)

        let provider = ScriptedProvider()
        let scheduler = ManualScheduler()
        let tester = ConnectionTester(services: services, provider: provider, scheduler: scheduler)
        let list = ServiceList()
        list.toggle(profile, tester: tester)

        var announcements: [String] = []
        let window = try await hostServices(services, tester: tester, list: list) { announcements.append($0) }
        defer { window.contentView = nil }

        // 1. A and B fail back-to-back -> announcements include both model names (combined or separate, never dropped).
        func diagnostic(_ step: String) -> Comment {
            Comment(rawValue: "\(step): count=\(announcements.count) messages=\(announcements)")
        }
        tester.start(firstRef)
        try #require(await eventually { announcements.count == 1 }, diagnostic("case1 start A"))
        tester.start(secondRef)
        try #require(await eventually { announcements.count == 2 }, diagnostic("case1 start B"))
        let base1 = announcements.count
        provider.fail(TranslationFailure.settings("Bad key A."), 0)
        provider.fail(TranslationFailure.settings("Bad key B."), 1)
        try #require(await eventually {
            let joined = announcements[base1...].joined(separator: " ")
            return joined.contains(firstID) && joined.contains(secondID)
        }, diagnostic("case1 simultaneous fail"))
        let failures = announcements[base1...].joined(separator: " ")
        for (id, reason) in [(firstID, "Bad key A."), (secondID, "Bad key B.")] {
            let heading = "\(id) at api.openai.com failed at "
            #expect(failures.components(separatedBy: heading).count == 2, diagnostic("case1 exactly once"))
            let record = try #require(tester.record(for: ModelReference(serviceID: profile.id, modelID: id)))
            let time = record.date.formatted(date: .omitted, time: .shortened)
            #expect(failures.contains("\(heading)\(time). \(reason)"), diagnostic("case1 failure attribution"))
        }
        let afterCase1 = announcements.count

        // 2. A and B time out simultaneously in one tick -> combined announcement includes both model names.
        let reqStart = provider.requests.count
        tester.start(firstRef)
        try #require(await eventually { announcements.count == afterCase1 + 1 }, diagnostic("case2 start A"))
        tester.start(secondRef)
        try #require(await eventually { announcements.count == afterCase1 + 2 }, diagnostic("case2 start B"))
        let base2 = announcements.count
        provider.send(chunk: .sent, to: reqStart)
        provider.send(chunk: .sent, to: reqStart + 1)
        await settle()
        scheduler.advance(by: TimeoutPolicy.standard.firstProgress)
        try #require(await eventually { announcements.count > base2 }, diagnostic("case2 simultaneous timeout"))
        try #require(announcements.count == base2 + 1, diagnostic("case2 single announcement"))
        let timeouts = announcements[base2]
        for id in [firstID, secondID] {
            #expect(timeouts.components(separatedBy: "\(id) at api.openai.com failed at ").count == 2,
                    diagnostic("case2 exactly once"))
        }
        let afterCase2 = announcements.count

        // 3. A and B fail 150 ms apart -> each announced separately.
        let req3 = provider.requests.count
        tester.start(firstRef)
        try #require(await eventually { announcements.count == afterCase2 + 1 }, diagnostic("case3 start A"))
        tester.start(secondRef)
        try #require(await eventually { announcements.count == afterCase2 + 2 }, diagnostic("case3 start B"))
        let base3 = announcements.count
        provider.fail(TranslationFailure.settings("Error A."), req3)
        try #require(await eventually { announcements.count == base3 + 1 }, diagnostic("case3 fail A"))
        #expect(announcements[base3].contains(firstID), diagnostic("case3 fail A content"))
        try await Task.sleep(for: .milliseconds(150))
        provider.fail(TranslationFailure.settings("Error B."), req3 + 1)
        try #require(await eventually { announcements.count == base3 + 2 }, diagnostic("case3 fail B"))
        #expect(announcements[base3 + 1].contains(secondID), diagnostic("case3 fail B content"))

        // 4. A times out and is immediately reconfigured (instruction role changed) in the same turn -> no announcement.
        let req4 = provider.requests.count
        tester.start(firstRef)
        try #require(await eventually { announcements.count == base3 + 3 }, diagnostic("case4 start A"))
        let base4 = announcements.count
        provider.send(chunk: .sent, to: req4)
        await settle()
        scheduler.advance(by: TimeoutPolicy.standard.firstProgress)
        var editedRole = ServiceDraft(editing: services.profile(profile.id)!)
        editedRole.models[0].role = editedRole.models[0].role == .system ? .developer : .system
        try await services.save(editedRole)
        try await Task.sleep(for: .milliseconds(200))
        #expect(announcements.count == base4, diagnostic("case4 role changed"))

        // 5. A times out and is immediately deleted in the same turn -> no announcement.
        let req5 = provider.requests.count
        tester.start(firstRef)
        try #require(await eventually { announcements.count == base4 + 1 }, diagnostic("case5 start A"))
        let base5 = announcements.count
        provider.send(chunk: .sent, to: req5)
        await settle()
        scheduler.advance(by: TimeoutPolicy.standard.firstProgress)
        var removedA = ServiceDraft(editing: services.profile(profile.id)!)
        removedA.models.removeAll { $0.modelID == firstID }
        try await services.save(removedA)
        try await Task.sleep(for: .milliseconds(200))
        #expect(announcements.count == base5, diagnostic("case5 model deleted"))
    }

    @Test("Simultaneous starts and a retry before timeout delivery keep only the valid results")
    func rapidTestAnnouncements() async throws {
        let services = makeServices()
        let profile = SampleServices.openAI
        let a = SampleServices.reference(profile, 0), b = SampleServices.reference(profile, 1)
        let provider = ScriptedProvider(), scheduler = ManualScheduler()
        let tester = ConnectionTester(services: services, provider: provider, scheduler: scheduler)
        var messages: [String] = []
        let window = try await hostServices(services, tester: tester, list: ServiceList()) { messages.append($0) }
        defer { window.contentView = nil }

        // The two starts happen in one main-actor turn. No render pass separates them.
        tester.start(a)
        tester.start(b)
        try #require(await eventually { messages.count == 2 })
        #expect(messages == [a, b].map { "Testing \($0.modelID) at api.openai.com…" })
        provider.send(chunk: .sent, to: 0)
        provider.send(chunk: .sent, to: 1)
        await settle()
        scheduler.advance(by: TimeoutPolicy.standard.firstProgress)
        tester.start(a)
        try #require(await eventually { messages.count == 4 })
        #expect(messages[2] == messages[0])
        #expect(messages[3].contains("\(b.modelID) at api.openai.com failed"))
        #expect(!messages[3].contains(a.modelID))
        provider.send("OK", to: 2)
        provider.finish(2)
        try #require(await eventually { messages.count == 5 })
        #expect(messages[4].contains("\(a.modelID) at api.openai.com passed"))
    }

    @Test("P3-02: accounts sharing an address stay distinguishable when a test outlives a rename")
    func sameAddressAccountsIncludeServiceNameInAnnouncements() async throws {
        let services = makeServices()
        var personal = ServiceDraft(editing: SampleServices.openAI)
        personal.name = "Personal"
        try await services.save(personal)
        var work = ServiceDraft(type: .openAI)
        work.name = "Work"
        work.key = "sk-work"
        try await services.save(work)
        let personalProfile = try #require(services.profile(personal.id))
        let workProfile = try #require(services.profile(work.id))
        let modelID = personalProfile.models[0].modelID

        let provider = ScriptedProvider()
        let tester = ConnectionTester(services: services, provider: provider, scheduler: ManualScheduler())
        let list = ServiceList()

        var announcements: [String] = []
        let window = try await hostServices(services, tester: tester, list: list) { announcements.append($0) }
        defer { window.contentView = nil }

        tester.start(ModelReference(serviceID: personalProfile.id, modelID: modelID))
        try #require(await eventually { announcements.count == 1 })
        tester.start(ModelReference(serviceID: workProfile.id, modelID: modelID))
        try #require(await eventually { announcements.count == 2 })
        #expect(announcements[0] != announcements[1])
        #expect(announcements[0].contains("Personal, \(modelID) at api.openai.com"))
        #expect(announcements[1].contains("Work, \(modelID) at api.openai.com"))

        // Reuse the previous name on the other account before the original test fails.
        var renamed = ServiceDraft(editing: personalProfile)
        renamed.name = "Home"
        try await services.save(renamed)
        var reused = ServiceDraft(editing: workProfile)
        reused.name = "Personal"
        try await services.save(reused)
        let request = try #require(provider.requests.first)
        provider.fail(ServiceFailureReport(request: request).failure(status: 401, body: nil, retryAfter: nil), 0)
        provider.send("OK", to: 1)
        provider.finish(1)
        try #require(await eventually {
            let results = announcements.dropFirst(2).joined(separator: " ")
            return results.contains("Home, \(modelID) at api.openai.com failed")
                && results.contains("Personal, \(modelID) at api.openai.com passed")
        })
        let results = announcements.dropFirst(2).joined(separator: " ")
        #expect(results.components(separatedBy: "Personal").count == 2)
        #expect(results.contains("The service did not accept the API key."))
        #expect(!results.contains("Work"))
        #expect(provider.requests.count == 2)

        // Removing the second account returns to the concise announcement without service name.
        let beforeRemoval = announcements.count
        try await services.delete(workProfile.id)
        tester.start(ModelReference(serviceID: personalProfile.id, modelID: modelID))
        try #require(await eventually { announcements.count == beforeRemoval + 1 })
        #expect(announcements.last == "Testing \(modelID) at api.openai.com…")
    }

    @Test("P3-01 & P3-02: legacy duplicate services show a rename notice and label bound windows until one is renamed")
    func legacyDuplicateServicesNotice() async throws {
        let defaults = makeDefaults()
        let preferences = Preferences(defaults: defaults)
        let copy = SampleServices.openAI
        let second = ServiceProfile(
            id: UUID(), name: copy.name, type: copy.type, endpoint: copy.endpoint,
            endPolicy: copy.endPolicy, models: copy.models
        )
        preferences.serviceProfiles = [copy, second]
        let services = ServiceStore(preferences: preferences, credentials: MemoryCredentialStore())
        let tester = ConnectionTester(services: services, provider: ScriptedProvider(), scheduler: ManualScheduler())
        var messages: [String] = []
        let window = try await hostServices(services, tester: tester, list: ServiceList()) { messages.append($0) }
        defer { window.contentView = nil }
        #expect(services.hasDuplicateServices)
        let write = SampleServices.reference(copy, 0), read = SampleServices.reference(second, 0)
        tester.start(write)
        tester.start(read)
        try #require(await eventually { messages.count == 2 })
        #expect(messages[0].contains("OpenAI, Account 1,"))
        #expect(messages[1].contains("OpenAI, Account 2,"))

        services.select(write, for: .compose)
        services.select(read, for: .reading)
        await settle()
        #expect(messages.count == 2)
        tester.start(write)
        tester.start(read)
        try #require(await eventually { messages.count == 4 })
        #expect(messages[2].contains("OpenAI, Write in English,"))
        #expect(messages[3].contains("OpenAI, Read in Chinese,"))
        #expect(services.groups.map(\.title) == [
            "OpenAI · api.openai.com · Write in English",
            "OpenAI · api.openai.com · Read in Chinese",
        ])

        // Editing a model short name without renaming is still blocked by the duplicate guard.
        var onlyShortName = ServiceDraft(editing: second)
        onlyShortName.models[0].name = "Luna Work"
        await #expect(throws: ServiceDraft.Issue.duplicateService("OpenAI")) {
            try await services.save(onlyShortName)
        }

        // Renaming clears the warning and removes the window label while preserving bindings.
        onlyShortName.name = "OpenAI Work"
        try await services.save(onlyShortName)
        #expect(!services.hasDuplicateServices)
        #expect(services.groups.map(\.title) == ["OpenAI · api.openai.com", "OpenAI Work · api.openai.com"])
        #expect(services.model(for: .reading)?.id == ModelReference(serviceID: second.id, modelID: second.models[0].modelID))
        #expect(services.model(for: .reading)?.serviceName == "OpenAI Work")
    }

    @Test("The compose window without a service, and with a failure that needs the settings")
    func composeStates() async throws {
        let defaults = makeDefaults()
        let services = makeServices(defaults: defaults)
        let provider = ScriptedProvider()
        let preferences = Preferences(defaults: defaults)
        let model = ComposeModel(
            preferences: preferences, pasteboard: FakePasteboard(), services: services, provider: provider,
            scheduler: ManualScheduler()
        )
        services.onChange = { _ in model.modelDidChange() }
        let compose = ComposePanelController(
            model: model, services: services, preferences: preferences, activation: AppActivation(),
            openReading: {}, openSettings: { _ in }
        )
        let backdrop = NSColor(calibratedWhite: 0.8, alpha: 1)
        compose.sourceView.replaceAllText(with: "请先检查这个模块有没有内存泄漏。", cause: .paste)
        _ = model.performReturn()
        let request = provider.requests[0]
        let report = ServiceFailureReport(serviceName: request.serviceName, target: request.target)
        provider.fail(report.failure(.denied))
        await eventually { !model.session.isInFlight }
        compose.relayout()
        try await Task.sleep(for: .milliseconds(200))
        try WindowSnapshot.save(compose.panel, name: "compose-failed", backdrop: backdrop)

        for profile in services.profiles { try await services.delete(profile.id) }
        try await Task.sleep(for: .milliseconds(200))
        try WindowSnapshot.save(compose.panel, name: "compose-unconfigured", backdrop: backdrop)
    }

    // MARK: Code and findings (M4)

    private static let technicalDraft = """
        先跑 `swift test`，等 1000 ms 后重试，再看下面的命令：

        ```sh
        swift build --configuration release
        swift test --filter ComposeGateTests
        ```

        注意不要合并到 `main`。
        """

    @Test("The compose window with code, a held translation and a remark", arguments: [false, true])
    func composeFindings(isDark: Bool) async throws {
        let services = makeServices(), provider = ScriptedProvider(), preferences = Preferences(defaults: makeDefaults())
        let model = ComposeModel(
            preferences: preferences, pasteboard: FakePasteboard(), services: services, provider: provider,
            verifier: TechnicalVerifier(), scheduler: ManualScheduler()
        )
        let compose = ComposePanelController(
            model: model, services: services, preferences: preferences, activation: AppActivation(),
            openReading: {}, openSettings: { _ in }
        )
        model.isOperationTarget = { true }
        model.panelDidOpen(sourceApp: FakeSourceApp())
        compose.panel.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        let backdrop = isDark ? NSColor(calibratedRed: 0.16, green: 0.17, blue: 0.24, alpha: 1) : NSColor(calibratedWhite: 0.8, alpha: 1)

        func show(_ source: String, _ translation: String, name: String) async throws {
            compose.sourceView.replaceAllText(with: source, cause: .paste)
            _ = model.performReturn()
            provider.send(translation)
            provider.finish()
            #expect(await eventually { model.session.phase == .completed })
            try await Task.sleep(for: .milliseconds(200))
            try WindowSnapshot.save(compose.panel, name: name + (isDark ? "-dark" : ""), backdrop: backdrop)
        }
        let translation = """
            Run `swift test` first, retry after 1 s, then look at these commands:

            ```sh
            swift build --configuration release
            swift test --filter ComposeGateTests
            ```

            Do not merge into `main`.
            """
        try await show(Self.technicalDraft, translation, name: "compose-held")
        #expect(model.footer.action == .copy)
        try await show("请加上 --force 再试一次。", "Please try again with --force and --verbose.", name: "compose-remark")
        #expect(model.footer.status == .success("Copied"))
    }

    @Test("The reading window with code and a difference, at its default and its smallest size", arguments: [false, true])
    func readingFindings(isDark: Bool) async throws {
        let services = makeServices(), provider = ScriptedProvider()
        let model = ReadingModel(
            pasteboard: FakePasteboard(), services: services, provider: provider, verifier: TechnicalVerifier(), scheduler: ManualScheduler()
        )
        let reading = ReadingWindowController(
            model: model, services: services, preferences: Preferences(defaults: makeDefaults()), activation: AppActivation(),
            openSettings: { _ in }
        )
        reading.window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        reading.sourceView.replaceAllText(with: """
            ## What changed

            The importer now reads the header first. Latency dropped from 10 ms to 5 ms, and peak memory is 1.5 GB.

            - Run `swift test --filter ImporterTests` only after CI passes.
            - Do not remove `--dry-run` until I confirm.

            ```swift
            let importer = Importer(chunkSize: 4096)
            try importer.run(dryRun: true)
            ```

            See [the notes](https://example.org/importer?rev=2) for details.
            """, cause: .paste)
        provider.send("""
            ## 改动内容

            导入器现在会先读取文件头。延迟从 5 ms 降到 10 ms，峰值内存为 1.5 GB。

            - 只有在 CI 通过后才运行 `swift test --filter ImporterTests`。
            - 在我确认之前，不要移除 `--dry-run`。

            ```swift
            let importer = Importer(chunkSize: 4096)
            try importer.run(dryRun: true)
            ```

            详见[说明](https://example.org/importer?rev=2)。
            """)
        provider.finish()
        #expect(await eventually { model.session.phase == .completed })
        #expect(model.footer.fullText == "Numbers changed. Please check. 10 ms to 5 ms → 5 ms 降到 10 ms")
        try await Task.sleep(for: .milliseconds(200))
        try WindowSnapshot.save(reading.window, name: "reading-held" + (isDark ? "-dark" : ""))
        guard !isDark else { return }
        reading.window.setFrame(NSRect(origin: .zero, size: reading.window.minSize), display: true)
        try await Task.sleep(for: .milliseconds(200))
        try WindowSnapshot.save(reading.window, name: "reading-held-minimum")
    }
}
