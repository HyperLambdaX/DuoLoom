import Foundation

/// What the comparison of a finished translation with its source found.
nonisolated struct TranslationReview: Equatable, Sendable {
    /// What changed and the first place, short enough for the status line.
    var note: String
    /// The two parts of the note of a certain difference: what changed, and where.
    var headline: String?
    var place: String?
    /// Every place, for the tooltip and VoiceOver.
    var details: String
    /// The difference is certain, so the user has to look at the translation and copy it
    /// (SPEC §5.1). It is still complete.
    var pausesCopy: Bool
    var sourceMarks: [NSRange] = []
    var translationMarks: [NSRange] = []

    /// `nil` if there is nothing to look at.
    init?(_ differences: [TechnicalDifference]) {
        guard !differences.isEmpty else { return nil }
        let changed = differences.filter { $0.finding == .changed }
        pausesCopy = !changed.isEmpty
        let reported = changed.isEmpty ? differences : changed
        let lead = changed.isEmpty ? "" : Self.headline(Set(changed.map(\.kind)).sorted()) + " "
        let more = reported.count - 1
        let first = reported[0].summary + (more > 0 ? ", and \(more) more" : "")
        note = lead + first
        if !changed.isEmpty { (headline, place) = (lead.trimmingCharacters(in: .whitespaces), first) }
        details = lead + (changed + differences.filter { $0.finding != .changed }).map(\.summary).joined(separator: "\n")

        let marked = differences.filter { $0.finding != .reformatted }
        sourceMarks = marked.compactMap { $0.source.map { NSRange($0.range) } }
        translationMarks = marked.compactMap { $0.translation.map { NSRange($0.range) } }
    }

    init(note: String, pausesCopy: Bool) {
        self.note = note
        details = note
        self.pausesCopy = pausesCopy
    }

    /// `Units changed. Please check.` is the wording of SPEC §5.1.
    private static func headline(_ kinds: [TechnicalDifference.Kind]) -> String {
        let names = kinds.map { "\($0)" }
        let list = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names.last! : names[0]
        return list.prefix(1).uppercased() + list.dropFirst() + " changed. Please check."
    }
}

extension TechnicalDifference {
    /// One line such as `1000 ms → 1 s`.
    nonisolated var summary: String {
        let (before, after) = Self.shortened(source?.text ?? "", translation?.text ?? "")
        return switch finding {
        case .changed where translation == nil: "\(before) is missing"
        case .changed where before == after && !before.utf8.elementsEqual(after.utf8): "Unicode changed in \(before)"
        case .changed: before == after ? "Spacing changed in \(before)" : "\(before) → \(after)"
        case .reformatted: "Code formatting changed: \(before)"
        case .added: "Not in the source: \(after)"
        case .unclear: translation == nil ? "Please check \(before)" : "Please check \(before) → \(after)"
        }
    }

    private nonisolated static let maximumLength = 32

    /// Both texts on one line. Long ones are cut around the first difference.
    private nonisolated static func shortened(_ before: String, _ after: String) -> (String, String) {
        let old = Array(before.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        let new = Array(after.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        let difference = zip(old, new).prefix { $0 == $1 }.count
        func cut(_ text: [Character]) -> String {
            guard text.count > maximumLength else { return String(text) }
            let start = max(0, min(difference - maximumLength / 2, text.count - maximumLength))
            let end = min(start + maximumLength, text.count)
            return (start > 0 ? "…" : "") + String(text[start..<end]) + (end < text.count ? "…" : "")
        }
        return (cut(old), cut(new))
    }
}

/// Compares a finished translation with its source.
nonisolated protocol TranslationVerifier: Sendable {
    func verify(source: String, translation: String) async -> TranslationReview?
}

/// The comparison of SPEC §5.1, away from the main thread.
nonisolated struct TechnicalVerifier: TranslationVerifier {
    @concurrent func verify(source: String, translation: String) async -> TranslationReview? {
        TranslationReview(TechnicalComparison(source: source, translation: translation).differences)
    }
}
