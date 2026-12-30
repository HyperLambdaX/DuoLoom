import Foundation
import Testing
@testable import DuoLoom

/// The rows of the services and the model each would test (U04).
@Suite("List of services in the settings (SPEC §2.5, §5.2)")
struct ServiceListTests {
    private let services = makeServices()
    private let provider = ScriptedProvider()
    private let tester: ConnectionTester
    private let list = ServiceList()
    private let openAI = SampleServices.openAI
    private let single: ServiceProfile

    private let first = SampleServices.openAI.models[0].modelID
    private let second = SampleServices.openAI.models[1].modelID

    init() async throws {
        var draft = ServiceDraft(type: .custom)
        draft.name = "Gateway"
        draft.setAddress("https://gateway.example.com/v1")
        draft.key = "unused"
        draft.models = [ModelConfiguration(modelID: "translation-large")]
        try await services.save(draft)
        single = services.profile(draft.id)!
        tester = ConnectionTester(services: services, provider: provider, scheduler: ManualScheduler())
        services.onProfilesChange = { [tester] in tester.servicesDidChange() }
    }

    /// Runs the test of a model to its end.
    private func run(_ modelID: String, fails: Bool, of profile: ServiceProfile? = nil) async {
        let reference = ModelReference(serviceID: (profile ?? openAI).id, modelID: modelID)
        tester.start(reference)
        end(fails: fails)
        await eventually { tester.record(for: reference)?.outcome != .running }
    }

    private func end(fails: Bool) {
        if fails { return provider.fail("The connection was lost.") }
        provider.send("Hello.")
        provider.finish()
    }

    @Test("A closed row shows a running test first, then failures, then the model that passed last")
    func summary() async {
        #expect(tester.summary(of: openAI) == nil)
        await run(second, fails: false)
        await run(first, fails: false)
        // The later one, not the last in the list.
        #expect(tester.summary(of: openAI) == .passed(first))
        await run(second, fails: true)
        #expect(tester.summary(of: openAI) == .failed([second]))
        await run(first, fails: true)
        #expect(tester.summary(of: openAI) == .failed([first, second]))
        tester.start(ModelReference(serviceID: openAI.id, modelID: second))
        #expect(tester.summary(of: openAI) == .testing([second]))
        end(fails: false)
        await eventually { tester.summary(of: openAI) != .testing([second]) }
        #expect(tester.summary(of: openAI) == .failed([first]))
        #expect(tester.summary(of: single) == nil)
    }

    @Test("U04: an open row does not repeat what it lists, only what goes on with other models")
    func openSummary() async {
        #expect(tester.openSummary(of: openAI, selected: nil) == nil)
        await run(second, fails: false)
        #expect(tester.openSummary(of: openAI, selected: second) == nil)
        #expect(tester.openSummary(of: openAI, selected: first) == .passed(second))

        let reference = ModelReference(serviceID: openAI.id, modelID: first)
        tester.start(reference)
        #expect(tester.openSummary(of: openAI, selected: first) == nil)
        #expect(tester.openSummary(of: openAI, selected: second) == .testing([first]))
        end(fails: true)
        await eventually { tester.record(for: reference)?.outcome != .running }
        // The failure is listed whichever model is selected.
        #expect(tester.openSummary(of: openAI, selected: second) == nil)
        #expect(tester.results(of: openAI, selected: second).map(\.target.modelID) == [first, second])
    }

    @Test("U04: models of one service with the same short name are told apart in the menu by their ID")
    func sharedShortNames() async throws {
        var draft = ServiceDraft(editing: single)
        draft.models = [
            ModelConfiguration(modelID: "translate-production", name: "Translate"),
            ModelConfiguration(modelID: "translate-preview", name: "Translate"), ModelConfiguration(modelID: "translate-old", name: "Old"),
        ]
        try await services.save(draft)
        let options = try #require(services.groups.first { $0.profile.id == single.id }).options
        #expect(options.map { $0.menuTitle(among: options) } == ["Translate (translate-production)", "Translate (translate-preview)", "Old"])
    }

    @Test("U04: menu headings distinguish paths without inventing local IDs or changing the selected request target")
    func sharedHost() async throws {
        func add(_ path: String) async throws -> ServiceProfile {
            var draft = ServiceDraft(type: .custom)
            draft.name = single.name
            draft.setAddress("https://gateway.example.com" + path)
            draft.key = "unused"
            draft.models = single.models
            try await services.save(draft)
            return try #require(services.profile(draft.id))
        }
        let original = SampleServices.reference(single, 0)
        services.select(original, for: .reading)
        let target = services.model(for: .reading)?.target
        #expect(services.displayAddress(for: single) == "gateway.example.com")
        let work = try await add("/work/v1")
        #expect(services.displayAddress(for: single) == "gateway.example.com/v1")
        #expect(services.displayAddress(for: work) == "gateway.example.com/work/v1")
        // Same name and same normalized endpoint is rejected with a rename prompt.
        await #expect(throws: ServiceDraft.Issue.duplicateService(single.name)) {
            _ = try await add("/v1/chat/completions")
        }
        // A distinct name on the same endpoint is allowed and does not change the original's target.
        var renamed = ServiceDraft(type: .custom)
        renamed.name = "Gateway Work"
        renamed.setAddress("https://gateway.example.com/v1/chat/completions")
        renamed.key = "unused"
        renamed.models = single.models
        try await services.save(renamed)
        let other = try #require(services.profile(renamed.id))
        let headings = services.groups.filter { $0.profile.name == single.name }.map(\.title)
        #expect(headings == [
            "Gateway · gateway.example.com/v1", "Gateway · gateway.example.com/work/v1",
        ])
        let current = try #require(services.model(for: .reading))
        #expect(current.target == target)
        #expect(current.serviceName == single.name)
        #expect(services.displayAddress(for: current) == "gateway.example.com/v1")
        #expect(services.displayAddress(for: other) == "gateway.example.com")
        try await services.delete(work.id)
        #expect(services.displayAddress(for: current) == "gateway.example.com")
        #expect(services.displayAddress(for: other) == "gateway.example.com")
        try await services.delete(other.id)
        #expect(services.displayAddress(for: current) == "gateway.example.com")
    }

    @Test("U04: unbound legacy accounts keep their group positions when another account is selected")
    func legacyAccountLabels() {
        func copyOfOpenAI() -> ServiceProfile {
            ServiceProfile(id: UUID(), name: openAI.name, type: openAI.type, endpoint: openAI.endpoint, models: openAI.models)
        }
        let middle = copyOfOpenAI(), last = copyOfOpenAI()
        let preferences = Preferences(defaults: makeDefaults())
        let saved = [openAI, single, middle, last]
        preferences.serviceProfiles = saved
        let store = ServiceStore(preferences: preferences, credentials: MemoryCredentialStore())
        func labels() -> [String?] { saved.map { store.duplicateServiceLabel(for: $0) } }

        #expect(store.hasDuplicateServices)
        #expect(labels() == ["Account 1", nil, "Account 2", "Account 3"])
        #expect(Set(store.groups.map(\.title)).count == saved.count)

        store.select(SampleServices.reference(openAI, 0), for: .compose)
        #expect(labels() == ["Write in English", nil, "Account 2", "Account 3"])
        store.select(SampleServices.reference(openAI, 0), for: .reading)
        #expect(labels() == ["Write & Read", nil, "Account 2", "Account 3"])
        store.select(SampleServices.reference(middle, 0), for: .reading)
        #expect(labels() == ["Write in English", nil, "Read in Chinese", nil])
        #expect(Set(store.groups.map(\.title)).count == saved.count)

        store.select(SampleServices.reference(single, 0), for: .compose)
        #expect(labels() == ["Account 1", nil, "Read in Chinese", "Account 3"])
        #expect(preferences.serviceProfiles == saved)
    }

    @Test("U04: the model selector reserves room for the longest choice and caps long IDs")
    func testMenuWidth() {
        var profile = single
        profile.models = [ModelConfiguration(modelID: "a")]
        #expect(profile.testMenuWidth == 163)
        profile.models.append(ModelConfiguration(modelID: "translation-large-2026-preview"))
        let width = profile.testMenuWidth
        #expect(width > 163 && width < 301)
        profile.models.reverse()
        #expect(profile.testMenuWidth == width)
        profile.models.append(ModelConfiguration(modelID: String(repeating: "long-version-", count: 10)))
        #expect(profile.testMenuWidth == 301)
    }

    @Test("Results that no longer apply leave the row")
    func outdated() async throws {
        await run(first, fails: true)
        var draft = ServiceDraft(editing: openAI)
        draft.key = "another"
        try await services.save(draft)
        #expect(tester.summary(of: services.profile(openAI.id)!) == nil)
    }

    @Test("Opening a row selects the user's model, else the first failed one, else the only one, and sends nothing")
    func selection() async {
        list.toggle(openAI, tester: tester)
        #expect(list.openID == openAI.id)
        #expect(list.modelID(of: openAI) == nil)
        list.toggle(single, tester: tester)
        #expect(list.openID == single.id)
        #expect(list.modelID(of: single) == "translation-large")

        await run(second, fails: true)
        let requests = provider.requests.count
        list.toggle(openAI, tester: tester)
        #expect(list.modelID(of: openAI) == second)
        list.choose(first, of: openAI)
        list.toggle(openAI, tester: tester)
        #expect(list.openID == nil)
        list.toggle(openAI, tester: tester)
        #expect(list.modelID(of: openAI) == first)
        #expect(provider.requests.count == requests)
    }

    @Test("Testing a failed model again does not move the selection, whatever the result", arguments: [true, false])
    func testAgain(fails: Bool) async {
        await run(first, fails: true)
        await run(second, fails: true)
        list.toggle(openAI, tester: tester)
        #expect(tester.results(of: openAI, selected: list.modelID(of: openAI)).map(\.target.modelID) == [first, second])

        list.test(openAI, tester: tester)
        #expect(list.modelID(of: openAI) == first)
        #expect(tester.results(of: openAI, selected: first).first?.outcome == .running)
        end(fails: fails)
        await eventually { tester.summary(of: openAI) != .testing([first]) }
        #expect(list.modelID(of: openAI) == first)
        let results = tester.results(of: openAI, selected: first)
        #expect(results.map(\.target.modelID) == [first, second])
        #expect(results[0].outcome.isFailure == fails)
        // It stays the user's choice when the row is opened again.
        list.toggle(openAI, tester: tester)
        list.toggle(openAI, tester: tester)
        #expect(list.modelID(of: openAI) == first)
    }

    @Test("A choice whose model was removed is no longer used")
    func removedModel() async throws {
        list.toggle(openAI, tester: tester)
        list.choose(second, of: openAI)
        var draft = ServiceDraft(editing: openAI)
        draft.models.removeAll { $0.modelID == second }
        try await services.save(draft)
        #expect(list.modelID(of: services.profile(openAI.id)!) == nil)
    }

    @Test("The note about the text is open while there is no service, and closed the next time after one was added")
    func dataNote() {
        list.windowWillOpen(hasServices: false)
        #expect(list.showsDataNote)
        list.toggle(openAI, tester: tester)
        list.windowWillOpen(hasServices: true)
        #expect(!list.showsDataNote)
        #expect(list.openID == nil)
    }
}
