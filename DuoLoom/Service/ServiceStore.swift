import Foundation
import Observation

/// The services the user set up and the model each window uses (SPEC §5.2).
///
/// Profiles and selections live in the preferences, keys only in the credential store. A
/// change that affects the model of a window is reported for that window alone; nothing is
/// translated again by itself.
@Observable
final class ServiceStore {
    private(set) var profiles: [ServiceProfile]
    private var selection: [TranslationMode: ModelReference]

    /// The model of this window changed, or what a request to it depends on.
    @ObservationIgnored var onChange: (TranslationMode) -> Void = { _ in }
    /// Any profile changed or was deleted.
    @ObservationIgnored var onProfilesChange: () -> Void = {}

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let credentials: CredentialStore

    init(preferences: Preferences, credentials: CredentialStore) {
        self.preferences = preferences
        self.credentials = credentials
        profiles = preferences.serviceProfiles
        selection = preferences.modelSelection
    }

    // MARK: Models

    /// The models of all services, grouped as in the menus.
    var groups: [(profile: ServiceProfile, title: String, options: [ModelOption])] {
        profiles.map { profile in
            var title = "\(profile.name) · \(displayAddress(for: profile))"
            if let label = duplicateServiceLabel(for: profile) {
                title += " · \(label)"
            }
            return (profile, title, profile.models.compactMap { option(profile, $0.modelID) })
        }
    }

    /// Older configurations may contain multiple accounts with the same name and endpoint.
    var hasDuplicateServices: Bool {
        var names: [ServiceEndpoint: Set<String>] = [:]
        return profiles.contains { profile in
            !names[profile.endpoint, default: []].insert(profile.name).inserted
        }
    }

    /// A temporary label shared by the menus, service rows and test announcements.
    /// Number indistinguishable unbound accounts by their position in the whole group so
    /// selecting a model in another account doesn't shift the remaining numbers.
    func duplicateServiceLabel(for profile: ServiceProfile) -> String? {
        let ids = profiles.compactMap { $0.name == profile.name && $0.endpoint == profile.endpoint ? $0.id : nil }
        guard ids.count > 1, let index = ids.firstIndex(of: profile.id) else { return nil }
        let compose = model(for: .compose)?.id.serviceID
        let reading = model(for: .reading)?.id.serviceID
        switch (compose == profile.id, reading == profile.id) {
        case (true, true): return "Write & Read"
        case (true, false): return "Write in English"
        case (false, true): return "Read in Chinese"
        case (false, false):
            let hasUnboundPeer = ids.contains { $0 != profile.id && $0 != compose && $0 != reading }
            return hasUnboundPeer ? "Account \(index + 1)" : nil
        }
    }

    /// True when another service renders with the same display address (e.g. two accounts on
    /// `api.openai.com` with different names), so VoiceOver includes the service name too.
    func sharesDisplayAddress(with profile: ServiceProfile) -> Bool {
        let address = displayAddress(for: profile)
        return profiles.contains { $0.id != profile.id && displayAddress(for: $0) == address }
    }

    /// The host usually identifies a service. Show the path only where names and hosts collide.
    func displayAddress(for profile: ServiceProfile) -> String {
        let host = profile.endpoint.host
        let matches = profiles.filter { $0.name == profile.name && $0.endpoint.host == host }
        guard matches.contains(where: { $0.endpoint != profile.endpoint }) else { return host }
        return profile.endpoint.hostAndBasePath
    }

    func displayAddress(for option: ModelOption) -> String {
        guard let service = profile(option.id.serviceID) else { return option.host }
        return displayAddress(for: service)
    }

    /// The model this window uses. `nil` until one is chosen, and again once that model or
    /// its service was deleted. Another one is never picked silently.
    func model(for mode: TranslationMode) -> ModelOption? {
        selection[mode].flatMap(option)
    }

    func option(_ reference: ModelReference) -> ModelOption? {
        profile(reference.serviceID).flatMap { option($0, reference.modelID) }
    }

    func profile(_ id: UUID) -> ServiceProfile? {
        profiles.first { $0.id == id }
    }

    /// Only affects the window of this mode.
    func select(_ reference: ModelReference, for mode: TranslationMode) {
        guard option(reference) != nil, selection[mode] != reference else { return }
        reportingChanges { selection[mode] = reference }
    }

    private func option(_ profile: ServiceProfile, _ modelID: String) -> ModelOption? {
        guard let target = profile.target(modelID: modelID),
              let model = profile.models.first(where: { $0.modelID == modelID })
        else { return nil }
        return ModelOption(target: target, serviceName: profile.name, shortName: model.shortName)
    }

    // MARK: Services

    /// Adds or changes a service. The key is stored first; if that fails nothing else
    /// changes. `modes` start using the first model of the service.
    func save(_ draft: ServiceDraft, useFor modes: Set<TranslationMode> = []) async throws {
        var profile = try draft.validated()
        if profiles.contains(where: { $0.id != profile.id && $0.name == profile.name && $0.endpoint == profile.endpoint }) {
            throw ServiceDraft.Issue.duplicateService(profile.name)
        }
        let hasNewKey = !draft.trimmedKey.isEmpty
        if hasNewKey {
            // Work that is under way holds the old key. It ends before the key changes.
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
                reportingChanges { profiles[index].revision += 1 }
            }
            try await credentials.save(
                draft.trimmedKey,
                for: CredentialBinding(serviceID: profile.id, type: profile.type, endpoint: profile.endpoint)
            )
        }
        reportingChanges {
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
                // Counted from what is stored now, not from what the editor opened with: a
                // failed attempt moved it on, and work with the old key may have started since.
                let old = profiles[index]
                let isSameTarget = !hasNewKey && old.type == profile.type && old.endpoint == profile.endpoint
                    && old.endPolicy == profile.endPolicy
                profile.revision = old.revision + (isSameTarget ? 0 : 1)
                profiles[index] = profile
            } else {
                profiles.append(profile)
            }
            for mode in modes {
                selection[mode] = ModelReference(serviceID: profile.id, modelID: profile.models[0].modelID)
            }
        }
    }

    /// Deletes a service and its key. Windows that used it have no model afterwards. If the
    /// key cannot be deleted the service stays, so the key is never left behind unseen.
    func delete(_ id: UUID) async throws {
        try await credentials.delete(serviceID: id)
        reportingChanges { profiles.removeAll { $0.id == id } }
    }

    private func reportingChanges(_ change: () -> Void) {
        let before = TranslationMode.allCases.map { model(for: $0)?.target }
        let previousProfiles = profiles
        change()
        for mode in TranslationMode.allCases where selection[mode].flatMap(option) == nil { selection[mode] = nil }
        preferences.serviceProfiles = profiles
        preferences.modelSelection = selection
        if profiles != previousProfiles { onProfilesChange() }
        for (mode, old) in zip(TranslationMode.allCases, before) where model(for: mode)?.target != old {
            onChange(mode)
        }
    }
}
