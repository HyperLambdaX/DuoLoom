import Foundation

/// The two fixed directions of the product (SPEC §1).
nonisolated enum TranslationMode: String, CaseIterable, Codable, Sendable {
    /// Chinese or mixed draft to English, shown in the compose window.
    case compose
    /// English to Simplified Chinese, shown in the reading window.
    case reading

    /// Only the compose window applies a writing style (SPEC §5.2).
    func effectiveStyle(savedID: String?) -> ComposeStyle? {
        switch self {
        case .compose: ComposeStyle.resolve(savedID: savedID)
        case .reading: nil
        }
    }

    /// Whether a pause or a paste is enough to translate. Otherwise only the user submits the
    /// text, because a pause while thinking would send unfinished drafts (SPEC §1, §3.2).
    var translatesByItself: Bool { self == .reading }

    func instruction(style: ComposeStyle?) -> TranslationInstruction {
        switch self {
        case .compose: .compose(style ?? .default)
        case .reading: .reading
        }
    }
}

/// Everything a provider needs for one request, frozen when the request starts (SPEC §3.3).
nonisolated struct TranslationRequest: Equatable, Sendable {
    let instruction: TranslationInstruction
    let sourceText: String
    let target: ServiceTarget
    /// Only for messages to the user.
    let serviceName: String

    var style: ComposeStyle? {
        if case .compose(let style) = instruction { style } else { nil }
    }
}

nonisolated enum TranslationChunk: Equatable, Sendable {
    /// The request is on its way. The time limits count from here.
    case sent
    /// Progress without visible text, such as model reasoning. Never displayed or copied.
    case reasoning
    /// A piece of the translation.
    case content(String)
    /// The model is done. The reply still needs its proper end.
    case stop
    /// The provider confirmed that the translation is complete. Nothing after it counts.
    case finished
}

/// Why a translation failed, in words for the user.
nonisolated struct TranslationFailure: Error, Equatable, Sendable {
    let summary: String
    /// Trying again without changing the settings will most likely fail again.
    var needsSettings = false

    static func message(_ summary: String) -> TranslationFailure {
        TranslationFailure(summary: summary)
    }

    static func settings(_ summary: String) -> TranslationFailure {
        TranslationFailure(summary: summary, needsSettings: true)
    }
}

/// A streaming translation backend. A translation is complete only after `.finished`; a
/// stream that ends without it was cut off, and throwing means it failed (SPEC §5.3).
nonisolated protocol TranslationProvider: Sendable {
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<TranslationChunk, any Error>
}
