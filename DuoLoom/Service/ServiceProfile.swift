import Foundation

/// The kinds of cloud services DuoLoom talks to. All use Chat Completions (SPEC §1).
nonisolated enum ServiceType: String, Codable, CaseIterable, Sendable {
    case openAI
    case deepSeek
    case custom

    var title: String {
        switch self {
        case .openAI: "OpenAI"
        case .deepSeek: "DeepSeek"
        case .custom: "Custom"
        }
    }

    /// The address of the official services is fixed. `nil` means the user supplies one.
    var officialBaseURL: String? {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .deepSeek: "https://api.deepseek.com"
        case .custom: nil
        }
    }

    /// Models offered when a service is added, with the settings their documentation asks
    /// for (checked in December 2026). Reasoning is off where the model allows that:
    /// translating a draft gains little from it and waits longer.
    var suggestedModels: [ModelConfiguration] {
        switch self {
        case .openAI: [
            ModelConfiguration(modelID: "gpt-6-luna", name: "GPT-6 Luna", role: .developer, reasoning: .off),
            ModelConfiguration(modelID: "gpt-6.1-terra", name: "GPT-6.1 Terra", role: .developer, reasoning: .off),
            ModelConfiguration(
                modelID: "gpt-6.2-sol", name: "GPT-6.2 Sol", role: .developer, reasoning: .low, timeouts: .reasoning
            ),
        ]
        case .deepSeek: [
            ModelConfiguration(modelID: "deepseek-flash", name: "Flash", reasoning: .off),
            ModelConfiguration(modelID: "deepseek-v4-pro", name: "V4 Pro", reasoning: .off),
        ]
        case .custom: []
        }
    }
}

/// When a reply counts as complete (SPEC §5.3).
nonisolated enum EndPolicy: String, Codable, Sendable {
    /// `finish_reason: stop`, then `[DONE]`.
    case strict
    /// As above, but the connection may end normally without `[DONE]`.
    case allowsCleanEOF
}

/// The role of the one fixed instruction. Never guessed from a model's name.
nonisolated enum InstructionRole: String, Codable, CaseIterable, Sendable {
    case system
    case developer
}

/// `reasoning_effort` of a request. Both official services understand this parameter.
nonisolated enum ReasoningSetting: String, Codable, CaseIterable, Sendable {
    /// The parameter is left out.
    case modelDefault
    case off
    case low
    case medium
    case high

    var parameter: String? {
        switch self {
        case .modelDefault: nil
        case .off: "none"
        case .low, .medium, .high: rawValue
        }
    }

    var title: String {
        switch self {
        case .modelDefault: "Model Default"
        case .off: "Off"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }
}

/// How long to wait for a model (SPEC §5.4). Only the wait for the first output differs.
nonisolated enum TimeoutPolicy: String, Codable, CaseIterable, Sendable {
    case standard
    case reasoning

    var firstProgress: Duration {
        switch self {
        case .standard: .seconds(30)
        case .reasoning: .seconds(90)
        }
    }

    static let activity: Duration = .seconds(45)
    static let total: Duration = .seconds(300)
}

/// How requests to one model are made.
nonisolated struct ModelConfiguration: Codable, Hashable, Identifiable, Sendable {
    var modelID: String
    /// Short name for the menus. Empty means the model ID is shown.
    var name = ""
    var role = InstructionRole.system
    var reasoning = ReasoningSetting.modelDefault
    var timeouts = TimeoutPolicy.standard

    var id: String { modelID }
    var shortName: String { name.isBlank ? modelID : name }
}

/// One connection the user set up. The API key is not part of it: it is kept in the
/// Keychain under the profile's ID (SPEC §5.2, §6).
nonisolated struct ServiceProfile: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var type: ServiceType
    var endpoint: ServiceEndpoint
    /// What the user chose. Only `effectiveEndPolicy` counts.
    var endPolicy = EndPolicy.strict
    var models: [ModelConfiguration]
    /// Changes when the type, the address, the end policy or the key changes, so nothing
    /// started before survives, also when a value is changed back.
    var revision = 0

    /// Official services always use the strict rule.
    var effectiveEndPolicy: EndPolicy {
        type == .custom ? endPolicy : .strict
    }

    func target(modelID: String) -> ServiceTarget? {
        models.first { $0.modelID == modelID }.map { model in
            ServiceTarget(
                serviceID: id, type: type, endpoint: endpoint, endPolicy: effectiveEndPolicy, revision: revision,
                modelID: model.modelID, role: model.role, reasoning: model.reasoning, timeouts: model.timeouts
            )
        }
    }
}

/// Everything a request depends on besides its text. A request keeps the target it started
/// with; as soon as the current one differs, its results no longer count (SPEC §3.3).
/// Names are not part of it.
nonisolated struct ServiceTarget: Hashable, Sendable {
    let serviceID: UUID
    let type: ServiceType
    let endpoint: ServiceEndpoint
    let endPolicy: EndPolicy
    let revision: Int
    let modelID: String
    let role: InstructionRole
    let reasoning: ReasoningSetting
    let timeouts: TimeoutPolicy

    /// What the stored key is tied to.
    var credentialBinding: CredentialBinding {
        CredentialBinding(serviceID: serviceID, type: type, endpoint: endpoint)
    }
}

/// A model as the menus show it.
nonisolated struct ModelOption: Hashable, Identifiable, Sendable {
    let target: ServiceTarget
    let serviceName: String
    let shortName: String

    var id: ModelReference { ModelReference(serviceID: target.serviceID, modelID: target.modelID) }
    var modelID: String { target.modelID }
    var host: String { target.endpoint.host }
    var displayName: String { "\(serviceName) · \(shortName)" }
}

/// Which model a window uses, as stored in the preferences.
nonisolated struct ModelReference: Codable, Hashable, Sendable {
    let serviceID: UUID
    let modelID: String
}
