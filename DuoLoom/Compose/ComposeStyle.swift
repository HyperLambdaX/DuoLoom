import Foundation

/// The five built-in writing styles of the compose window (SPEC §5.1).
///
/// The raw value is the fixed ID stored as `composeStyleID`. The reading window and
/// connection tests never use a writing style.
nonisolated enum ComposeStyle: String, CaseIterable, Identifiable, Sendable {
    case natural
    case prompt
    case casual
    case formal
    case academic

    static let `default`: ComposeStyle = .natural

    var id: String { rawValue }

    /// The name shown in the menu and in the top bar.
    var title: String {
        switch self {
        case .natural: "Natural"
        case .prompt: "Prompt"
        case .casual: "Casual"
        case .formal: "Formal"
        case .academic: "Academic"
        }
    }

    /// Resolves a stored preference. Missing, empty or unknown IDs use the default.
    static func resolve(savedID: String?) -> ComposeStyle {
        savedID.flatMap(ComposeStyle.init(rawValue:)) ?? .default
    }
}
