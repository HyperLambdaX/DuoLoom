#if DEBUG
import Foundation

/// Two services for the test host, which translates with `MockTranslationProvider`. Nothing
/// is ever sent to their addresses and no key is stored for them.
nonisolated enum SampleServices {
    static let openAI = ServiceProfile(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "OpenAI", type: .openAI,
        endpoint: endpoint(.openAI), models: ServiceType.openAI.suggestedModels
    )
    static let deepSeek = ServiceProfile(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, name: "DeepSeek", type: .deepSeek,
        endpoint: endpoint(.deepSeek), models: ServiceType.deepSeek.suggestedModels
    )

    static let selection: [TranslationMode: ModelReference] = [
        .compose: ModelReference(serviceID: openAI.id, modelID: openAI.models[0].modelID),
        .reading: ModelReference(serviceID: deepSeek.id, modelID: deepSeek.models[0].modelID),
    ]

    @MainActor static func install(in preferences: Preferences) {
        preferences.serviceProfiles = [openAI, deepSeek]
        preferences.modelSelection = selection
    }

    private static func endpoint(_ type: ServiceType) -> ServiceEndpoint {
        try! ServiceEndpoint(baseURL: type.officialBaseURL!)
    }
}

/// Keeps keys in memory, for tests.
nonisolated final class MemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [UUID: (binding: CredentialBinding, key: String)] = [:]
    private var storedIssue: CredentialIssue?

    /// Every call fails with this while it is set.
    var issue: CredentialIssue? {
        get { lock.withLock { storedIssue } }
        set { lock.withLock { storedIssue = newValue } }
    }

    var keys: [UUID: String] {
        lock.withLock { entries.mapValues(\.key) }
    }

    func save(_ key: String, for binding: CredentialBinding) async throws(CredentialIssue) {
        if let issue { throw issue }
        lock.withLock { entries[binding.serviceID] = (binding, key) }
    }

    func key(for binding: CredentialBinding) async throws(CredentialIssue) -> String {
        if let issue { throw issue }
        guard let entry = lock.withLock({ entries[binding.serviceID] }) else { throw .missing }
        guard entry.binding == binding else { throw .boundElsewhere }
        return entry.key
    }

    func delete(serviceID: UUID) async throws(CredentialIssue) {
        if let issue { throw issue }
        lock.withLock { entries[serviceID] = nil }
    }
}
#endif
