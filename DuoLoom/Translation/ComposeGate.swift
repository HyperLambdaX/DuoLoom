import Foundation

/// Decides whether a confirmed compose draft may be submitted (SPEC §3.1).
///
/// The check runs on a private copy: closed code fences, closed inline code and
/// recognisable HTTP(S) URLs are removed, the rest is NFC-normalised and searched for at
/// least one `Unified_Ideograph` scalar. The editor text, the request body and the copied
/// result are never altered by this step.
nonisolated enum ComposeGate {
    enum Verdict: Equatable, Sendable {
        /// Empty or whitespace only.
        case blank
        /// Has content but no translatable Han character.
        case noChinese
        case translatable
    }

    static func evaluate(_ text: String) -> Verdict {
        guard !text.isBlank else { return .blank }
        var units = text.units
        for span in CodeScanner.spans(in: units) { units.hide(span.range) }
        for link in LinkScanner.links(in: units) { units.hide(link.extent) }

        let candidate = String(decoding: zip(text.utf16, units).map { unit, visible in
            visible == TextUnits.mask ? 0x20 : unit
        }, as: UTF16.self).precomposedStringWithCanonicalMapping
        let hasIdeograph = candidate.unicodeScalars.contains { $0.properties.isUnifiedIdeograph }
        return hasIdeograph ? .translatable : .noChinese
    }
}
