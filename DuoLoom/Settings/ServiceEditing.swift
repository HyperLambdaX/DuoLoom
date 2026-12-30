import Foundation
import Observation

/// What the service editor holds until it is saved, and what it is doing. While a service is being
/// saved or deleted nothing can be changed or called off: the work would go on after the editor was
/// closed (SPEC §2.5).
@Observable
final class ServiceEditing {
    enum Activity {
        case saving
        case deleting

        var title: String {
            switch self {
            case .saving: "Saving…"
            case .deleting: "Deleting…"
            }
        }
    }

    enum AddResult {
        case nothing
        case added
        case duplicate
    }

    var draft: ServiceDraft
    /// The windows that start using the first model of a new service.
    var useFor: Set<TranslationMode>
    /// The model ID in "Add Model" that is not in the list yet.
    var newModelID = ""
    private(set) var problem: String?
    private(set) var lastIssue: ServiceDraft.Issue?
    private(set) var activity: Activity?

    @ObservationIgnored private let services: ServiceStore

    init(services: ServiceStore, profile: ServiceProfile?) {
        self.services = services
        draft = profile.map(ServiceDraft.init(editing:)) ?? ServiceDraft(type: .openAI)
        useFor = profile == nil ? Set(TranslationMode.allCases.filter { services.model(for: $0) == nil }) : []
    }

    @discardableResult
    func addModel() -> AddResult {
        let id = newModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return .nothing }
        guard !draft.models.contains(where: { $0.modelID == id }) else {
            problem = ServiceDraft.Issue.duplicateModel(id).message
            return .duplicate
        }
        // Known models keep their documented settings, others start with the defaults.
        draft.models.append(draft.type.suggestedModels.first { $0.modelID == id } ?? ModelConfiguration(modelID: id))
        newModelID = ""
        problem = nil
        lastIssue = nil
        return .added
    }

    func removeModel(id: String) {
        draft.models.removeAll { $0.id == id }
    }

    /// Returns whether the service was saved. If not, `problem` says why and the draft is still there.
    func save() async -> Bool {
        guard activity == nil else { return false }
        problem = nil
        lastIssue = nil
        return await run(.saving) {
            do {
                try await services.save(draft, useFor: useFor)
                return nil
            } catch let issue as ServiceDraft.Issue {
                if case .keyNeededForNewAddress = issue { draft.key = "" }
                lastIssue = issue
                return issue.message
            } catch {
                return error as? CredentialIssue == .denied
                    ? "macOS did not allow DuoLoom to replace the key. Try again and allow it."
                    : "The key could not be saved in the keychain. Try again."
            }
        }
    }

    /// Returns whether the service was deleted.
    func delete() async -> Bool {
        guard activity == nil, let profile = draft.original else { return false }
        problem = nil
        return await run(.deleting) {
            do {
                try await services.delete(profile.id)
                return nil
            } catch {
                return "“\(profile.name)” was not deleted because macOS did not allow removing its key. Try again and allow it."
            }
        }
    }

    private func run(_ newActivity: Activity, _ work: () async -> String?) async -> Bool {
        activity = newActivity
        problem = await work()
        activity = nil
        return problem == nil
    }
}
