import Foundation
import Testing
@testable import DuoLoom

@Suite("Service address (R10, SPEC §5.3)")
struct ServiceEndpointTests {
    @Test("Addresses that mean the same lead to the same final address", arguments: [
        "https://example.com/gateway/v1", "https://example.com/gateway/v1/", "https://example.com/gateway/v1///",
        "https://example.com/gateway/v1/chat/completions", "https://example.com/gateway/v1/chat/completions/",
        " https://EXAMPLE.com:443/gateway/v1\n", "HTTPS://example.com/gateway/v1",
    ])
    func equivalent(_ address: String) throws {
        let endpoint = try ServiceEndpoint(baseURL: address)
        #expect(endpoint.url.absoluteString == "https://example.com/gateway/v1/chat/completions")
        #expect(endpoint.host == "example.com")
    }

    @Test("The path is kept as it is, and only whole segments count as the suffix", arguments: [
        ("https://api.deepseek.com", "https://api.deepseek.com/chat/completions"),
        ("https://api.openai.com/v1", "https://api.openai.com/v1/chat/completions"),
        ("https://example.com:8443/", "https://example.com:8443/chat/completions"),
        ("https://example.com/completions", "https://example.com/completions/chat/completions"),
        ("https://example.com/my-chat/completions", "https://example.com/my-chat/completions/chat/completions"),
        ("https://example.com/chat/completions2", "https://example.com/chat/completions2/chat/completions"),
        ("https://example.com/a%2Fb/V1", "https://example.com/a%2Fb/V1/chat/completions"),
        ("https://[::1]:8443/v1", "https://[::1]:8443/v1/chat/completions"),
    ])
    func paths(_ address: String, _ expected: String) throws {
        #expect(try ServiceEndpoint(baseURL: address).url.absoluteString == expected)
    }

    @Test("Everything that is not a plain HTTPS address is refused", arguments: [
        ("http://example.com/v1", ServiceEndpoint.Issue.notHTTPS), ("ftp://example.com", .notHTTPS),
        ("https://user:secret@example.com/v1", .hasCredentials), ("https://user@example.com", .hasCredentials),
        ("https://@example.com", .hasCredentials),
        ("https://example.com/v1?key=1", .hasQueryOrFragment), ("https://example.com/v1?", .hasQueryOrFragment),
        ("https://example.com/v1#a", .hasQueryOrFragment),
        ("", .notAnAddress), ("example.com/v1", .notAnAddress), ("https://", .notAnAddress),
        ("https:///v1", .notAnAddress), ("https://exa mple.com", .notAnAddress), ("https://example.com/a/../v1", .notAnAddress),
    ])
    func refused(_ address: String, _ issue: ServiceEndpoint.Issue) {
        #expect(throws: issue) { try ServiceEndpoint(baseURL: address) }
    }

    @Test("A stored address is checked again when it is read")
    func decoding() throws {
        let endpoint = try ServiceEndpoint(baseURL: "https://example.com/v1")
        let data = try JSONEncoder().encode([endpoint])
        #expect(try JSONDecoder().decode([ServiceEndpoint].self, from: data) == [endpoint])
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode([ServiceEndpoint].self, from: Data(#"["http://example.com/v1"]"#.utf8))
        }
    }
}

@Suite("Services and models (P02, R06, B15)")
struct ServiceStoreTests {
    private let defaults = makeDefaults()
    private let credentials = MemoryCredentialStore()
    private let changes = Changes()

    private final class Changes {
        var modes: [TranslationMode] = []
    }

    private func makeStore() -> ServiceStore {
        let store = ServiceStore(preferences: Preferences(defaults: defaults), credentials: credentials)
        store.onChange = { [changes] in changes.modes.append($0) }
        return store
    }

    private func draft(_ type: ServiceType = .deepSeek, key: String = "sk-first-key") -> ServiceDraft {
        var draft = ServiceDraft(type: type)
        if type == .custom {
            draft.name = "Gateway"
            draft.setAddress("https://gateway.example.com/v1")
            draft.models = [ModelConfiguration(modelID: "fast"), ModelConfiguration(modelID: "pro")]
        }
        draft.key = key
        return draft
    }

    private func edit(_ store: ServiceStore, _ id: UUID, _ change: (inout ServiceDraft) -> Void) async throws {
        var draft = ServiceDraft(editing: try #require(store.profile(id)))
        change(&draft)
        try await store.save(draft)
    }

    @Test("Nothing is set up at first, and a new service is only used where the user says so")
    func firstService() async throws {
        let store = makeStore()
        #expect(store.profiles.isEmpty)
        #expect(TranslationMode.allCases.allSatisfy { store.model(for: $0) == nil })

        try await store.save(draft(), useFor: [.reading])
        #expect(store.model(for: .compose) == nil)
        #expect(store.model(for: .reading)?.displayName == "DeepSeek · Flash")
        #expect(changes.modes == [.reading])
    }

    @Test("Services and choices survive a relaunch; the key is in the credential store and nowhere in the preferences")
    func persistence() async throws {
        let store = makeStore()
        let new = draft(.custom, key: "sk-secret-key-value")
        try await store.save(new, useFor: [.compose, .reading])
        store.select(ModelReference(serviceID: new.id, modelID: "pro"), for: .reading)

        let relaunched = makeStore()
        #expect(relaunched.profiles == store.profiles)
        #expect(relaunched.model(for: .compose)?.modelID == "fast")
        #expect(relaunched.model(for: .reading)?.modelID == "pro")
        #expect(credentials.keys == [new.id: "sk-secret-key-value"])

        for key in [Preferences.Key.serviceProfiles, Preferences.Key.modelSelection] {
            let stored = String(decoding: try #require(defaults.data(forKey: key)), as: UTF8.self)
            #expect(!stored.contains("sk-secret"))
        }
    }

    @Test("R06: two models of one service share one key, and changing one window's model leaves the other alone")
    func sharedService() async throws {
        let store = makeStore()
        let new = draft(.custom)
        try await store.save(new, useFor: [.compose, .reading])
        #expect(credentials.keys.count == 1)
        let reading = store.model(for: .reading)
        changes.modes = []

        store.select(ModelReference(serviceID: new.id, modelID: "pro"), for: .compose)
        store.select(ModelReference(serviceID: new.id, modelID: "pro"), for: .compose)
        #expect(changes.modes == [.compose])
        #expect(store.model(for: .reading) == reading)
        #expect(credentials.keys.count == 1)
    }

    @Test("R06: a new address or type needs the key again; the stored one never moves along", arguments: ["address", "type"])
    func newTargetNeedsKey(_ change: String) async throws {
        let store = makeStore()
        let new = draft(.custom)
        try await store.save(new, useFor: [.compose])
        let before = store.profiles
        func retarget(_ draft: inout ServiceDraft) {
            if change == "address" { draft.setAddress("https://other.example.com/v1") } else { draft.setType(.openAI) }
        }

        await #expect(throws: ServiceDraft.Issue.self) { try await edit(store, new.id) { retarget(&$0) } }
        #expect(store.profiles == before)

        try await edit(store, new.id) { retarget(&$0); $0.key = "sk-second-key" }
        #expect(credentials.keys == [new.id: "sk-second-key"])
        // The models of another type are other models, so the window has to choose again.
        #expect((store.model(for: .compose) == nil) == (change == "type"))
        let target = try #require(store.profiles[0].target(modelID: store.profiles[0].models[0].modelID))
        #expect(target.revision > before[0].revision)
        #expect(try await credentials.key(for: target.credentialBinding) == "sk-second-key")
    }

    @Test("P05: a key that was typed but not saved does not go along to another type or address", arguments: [true, false])
    func typedKeyStays(_ isSaved: Bool) async throws {
        let store = makeStore()
        var draft = draft(.custom, key: "sk-saved")
        if isSaved {
            try await store.save(draft)
            draft = ServiceDraft(editing: store.profiles[0])
        }
        draft.key = "sk-for-gateway"
        let stored = credentials.keys

        var other = draft
        other.setAddress("https://other.example.com/v1")
        // Leaving the field sets the same text again. That is not entering it.
        other.key = "sk-for-gateway"
        await #expect(throws: ServiceDraft.Issue.keyNeededForNewAddress(host: "other.example.com")) { try await store.save(other) }
        other = draft
        other.setType(.openAI)
        #expect(other.key.isEmpty)
        await #expect(throws: ServiceDraft.Issue.self) { try await store.save(other) }
        #expect(credentials.keys == stored)

        // The same address, written differently or typed again, is no change.
        draft.setAddress("https://other.example.com/v1")
        draft.setAddress("https://GATEWAY.example.com:443/v1/")
        try await store.save(draft)
        #expect(credentials.keys == [draft.id: "sk-for-gateway"])
    }

    @Test("P05: a key can be typed before the address, and again after the address changed")
    func keyBeforeAddress() async throws {
        let store = makeStore()
        var draft = ServiceDraft(type: .custom)
        draft.name = "Gateway"
        draft.models = [ModelConfiguration(modelID: "fast")]
        draft.key = "sk-first"
        draft.setAddress("https://gateway.example.com/v1")
        try await store.save(draft)
        #expect(credentials.keys == [draft.id: "sk-first"])

        draft = ServiceDraft(editing: store.profiles[0])
        draft.setAddress("https://other.example.com/v1")
        draft.key = "sk-second"
        try await store.save(draft)
        #expect(credentials.keys == [draft.id: "sk-second"])
        #expect(store.profiles[0].endpoint.host == "other.example.com")
    }

    @Test("Another type brings its own models and name; the saved type brings back what was saved")
    func newType() async throws {
        let store = makeStore()
        let new = draft(.openAI)
        try await store.save(new, useFor: [.compose, .reading])
        try await edit(store, new.id) { $0.models.removeFirst(); $0.models[0].reasoning = .high }
        store.select(ModelReference(serviceID: new.id, modelID: "gpt-6.1-terra"), for: .compose)
        let saved = store.profiles[0]

        var draft = ServiceDraft(editing: saved)
        draft.setType(.deepSeek)
        #expect(draft.name == "DeepSeek")
        #expect(draft.models == ServiceType.deepSeek.suggestedModels)
        draft.setType(.custom)
        #expect(draft.name.isEmpty && draft.address.isEmpty && draft.models.isEmpty)
        draft.setType(.openAI)
        #expect(draft == ServiceDraft(editing: saved))

        draft.setType(.deepSeek)
        draft.key = "sk-deepseek"
        try await store.save(draft)
        #expect(store.profiles[0].name == "DeepSeek")
        #expect(store.profiles[0].endpoint.host == "api.deepseek.com")
        #expect(TranslationMode.allCases.allSatisfy { store.model(for: $0) == nil })

        // A name of the user's own stays.
        try await edit(store, new.id) { $0.name = "Work"; $0.setType(.openAI); $0.key = "sk-openai" }
        #expect(store.profiles[0].name == "Work")
    }

    @Test("The revision never goes back and never repeats, also after an attempt that failed")
    func revisions() async throws {
        let store = makeStore()
        let new = draft(.custom)
        try await store.save(new, useFor: [.compose])
        var seen = [store.profiles[0].revision]
        func note() {
            #expect(store.profiles[0].revision > seen.last!)
            seen.append(store.profiles[0].revision)
        }

        var draft = ServiceDraft(editing: store.profiles[0])
        draft.key = "sk-second"
        for _ in 0..<2 {
            credentials.issue = .denied
            await #expect(throws: CredentialIssue.denied) { try await store.save(draft) }
            credentials.issue = nil
            note()
        }
        try await store.save(draft)
        note()

        // Only the name is saved after another failure.
        credentials.issue = .denied
        try? await store.save(draft)
        credentials.issue = nil
        note()
        draft.key = ""
        draft.name = "Renamed"
        try await store.save(draft)
        #expect(store.profiles[0].revision == seen.last)
        #expect(store.profiles[0].name == "Renamed")
    }

    @Test("P05: an address changed in the preferences alone does not get the key")
    func tamperedPreferences() async throws {
        let store = makeStore()
        try await store.save(draft(.custom), useFor: [.compose])
        let text = String(decoding: defaults.data(forKey: Preferences.Key.serviceProfiles)!, as: UTF8.self)
        let tampered = text.replacingOccurrences(of: "gateway.example.com", with: "evil.example.com")
        #expect(tampered != text)
        defaults.set(Data(tampered.utf8), forKey: Preferences.Key.serviceProfiles)

        let target = try #require(makeStore().model(for: .compose)?.target)
        #expect(target.endpoint.host == "evil.example.com")
        await #expect(throws: CredentialIssue.boundElsewhere) { try await credentials.key(for: target.credentialBinding) }
    }

    @Test("An entry that cannot be read does not take the other services with it")
    func damagedPreferences() async throws {
        let store = makeStore()
        try await store.save(draft(.custom))
        try await store.save(draft(.openAI), useFor: [.compose])
        let text = String(decoding: defaults.data(forKey: Preferences.Key.serviceProfiles)!, as: UTF8.self)
        // JSON written by Foundation escapes slashes.
        let damaged = text.replacingOccurrences(of: #"https:\/\/gateway"#, with: #"http:\/\/gateway"#)
        #expect(damaged != text)
        defaults.set(Data(damaged.utf8), forKey: Preferences.Key.serviceProfiles)
        #expect(makeStore().profiles.map(\.type) == [.openAI])
        #expect(makeStore().model(for: .compose)?.modelID == "gpt-6-luna")
    }

    @Test("Deleting a service or a model leaves the window without one; no other model steps in")
    func deletion() async throws {
        let store = makeStore()
        let first = draft(.custom), second = draft(.deepSeek)
        try await store.save(first, useFor: [.compose, .reading])
        try await store.save(second)
        store.select(ModelReference(serviceID: first.id, modelID: "pro"), for: .reading)
        changes.modes = []

        try await edit(store, first.id) { $0.models.removeAll { $0.modelID == "pro" } }
        #expect(changes.modes == [.reading])
        #expect(store.model(for: .reading) == nil)
        #expect(store.model(for: .compose)?.modelID == "fast")

        try await store.delete(first.id)
        #expect(store.model(for: .compose) == nil)
        #expect(credentials.keys.keys.sorted { $0.uuidString < $1.uuidString } == [second.id])
        #expect(makeStore().model(for: .compose) == nil)
    }

    @Test("When the Keychain refuses, a service is neither added, changed nor deleted")
    func keychainRefuses() async throws {
        let store = makeStore()
        let new = draft(.custom)
        try await store.save(new, useFor: [.compose])
        credentials.issue = .denied

        await #expect(throws: CredentialIssue.denied) { try await store.save(draft(.openAI)) }
        await #expect(throws: CredentialIssue.denied) {
            try await edit(store, new.id) { $0.name = "Renamed"; $0.key = "sk-other" }
        }
        await #expect(throws: CredentialIssue.denied) { try await store.delete(new.id) }
        #expect(store.profiles.map(\.name) == ["Gateway"])
        credentials.issue = nil
        #expect(credentials.keys == [new.id: "sk-first-key"])
    }

    @Test("B15: what a change invalidates: a name nothing, the end rule or key the whole service, a role one model")
    func scopeOfChanges() async throws {
        let store = makeStore()
        let new = draft(.custom)
        try await store.save(new, useFor: [.compose])
        store.select(ModelReference(serviceID: new.id, modelID: "pro"), for: .reading)
        func modesChanged(by change: (inout ServiceDraft) -> Void) async throws -> [TranslationMode] {
            changes.modes = []
            try await edit(store, new.id, change)
            return changes.modes
        }

        #expect(try await modesChanged { $0.name = "Renamed"; $0.models[0].name = "Fast" } == [])
        #expect(store.model(for: .compose)?.displayName == "Renamed · Fast")
        #expect(try await modesChanged { $0.models[0].role = .developer } == [.compose])
        #expect(try await modesChanged { $0.models[1].timeouts = .reasoning } == [.reading])
        #expect(try await modesChanged { $0.allowsCleanEOF = true } == [.compose, .reading])
        // Before the key changes and again afterwards.
        #expect(try await modesChanged { $0.key = "sk-first-key" } == [.compose, .reading, .compose, .reading])
        #expect(try await modesChanged { _ in } == [])
    }

    @Test("B15: the end rule returns to strict with a new address or type, and official services never relax it")
    func endPolicyReset() throws {
        var draft = draft(.custom)
        draft.allowsCleanEOF = true
        draft.setAddress("https://gateway.example.com/v1/")
        #expect(draft.allowsCleanEOF)
        draft.setAddress("https://gateway.example.com/v2")
        #expect(!draft.allowsCleanEOF)
        draft.allowsCleanEOF = true
        draft.setType(.openAI)
        #expect(!draft.allowsCleanEOF)

        draft.allowsCleanEOF = true
        draft.key = "sk-openai"
        #expect(try draft.validated().effectiveEndPolicy == .strict)
    }

    @Test("Incomplete or contradictory entries are refused with a reason")
    func validation() {
        func issue(_ change: (inout ServiceDraft) -> Void) -> ServiceDraft.Issue? {
            var draft = draft(.custom)
            change(&draft)
            do throws(ServiceDraft.Issue) { _ = try draft.validated() } catch { return error }
            return nil
        }
        #expect(issue { _ in } == nil)
        #expect(issue { $0.name = " " } == .missingName)
        #expect(issue { $0.setAddress("http://gateway.example.com") } == .address(.notHTTPS))
        #expect(issue { $0.key = " \n" } == .missingKey)
        #expect(issue { $0.key = "sk-a\nHost: x" } == .invalidKey)
        #expect(issue { $0.key = "密钥" } == .invalidKey)
        #expect(issue { $0.key = " sk-a\n" } == nil)
        #expect(issue { $0.models = [ModelConfiguration(modelID: " ")] } == .missingModel)
        #expect(issue { $0.models.append(ModelConfiguration(modelID: "fast ")) } == .duplicateModel("fast"))
    }
}
