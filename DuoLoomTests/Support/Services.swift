import AppKit
@testable import DuoLoom

/// The two sample services and their selection in a store of their own.
func makeServices(
    defaults: UserDefaults = makeDefaults(), credentials: CredentialStore = MemoryCredentialStore()
) -> ServiceStore {
    let preferences = Preferences(defaults: defaults)
    SampleServices.install(in: preferences)
    return ServiceStore(preferences: preferences, credentials: credentials)
}

extension SampleServices {
    static func reference(_ profile: ServiceProfile, _ index: Int) -> ModelReference {
        ModelReference(serviceID: profile.id, modelID: profile.models[index].modelID)
    }

    /// The second OpenAI model, which no window uses at first.
    static let otherModel = reference(openAI, 1)

    /// The model a window uses at first.
    static func model(for mode: TranslationMode) -> ModelOption {
        let profile = mode == .compose ? openAI : deepSeek
        return ModelOption(
            target: profile.target(modelID: selection[mode]!.modelID)!, serviceName: profile.name,
            shortName: profile.models[0].shortName
        )
    }
}

extension TranslationRequest {
    static func sample(
        _ instruction: TranslationInstruction = .compose(.natural), _ text: String = "你好", target: ServiceTarget? = nil
    ) -> TranslationRequest {
        TranslationRequest(
            instruction: instruction, sourceText: text,
            target: target ?? SampleServices.model(for: .compose).target, serviceName: "OpenAI"
        )
    }
}

extension AppEnvironment {
    /// Mock translations, keys in memory. The services are those in `defaults`.
    static func mock(defaults: UserDefaults, pasteboard: NSPasteboard) -> AppEnvironment {
        AppEnvironment(
            defaults: defaults, pasteboard: pasteboard, credentials: MemoryCredentialStore(),
            provider: MockTranslationProvider()
        )
    }
}
