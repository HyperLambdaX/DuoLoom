import AppKit

/// What a window's bottom bar reports. Every case carries text so state is never
/// conveyed by colour alone (SPEC §7).
nonisolated enum FooterStatus: Equatable, Sendable {
    case none
    case info(String)
    case progress(String)
    case success(String)
    case warning(String)

    var text: String? {
        switch self {
        case .none: nil
        case .info(let text), .progress(let text), .success(let text), .warning(let text): text
        }
    }

    /// The status with everything the comparison found, for VoiceOver and the tooltip. The marks in
    /// the texts are only visible, so every finding is named.
    func fullText(with finding: FooterFinding?) -> String? {
        guard let finding else { return text }
        return finding.note == nil ? finding.details : [text, finding.details].compactMap(\.self).joined(separator: ". ")
    }
}

/// Text that goes with a status: what the comparison with the source found.
nonisolated struct FooterFinding: Equatable, Sendable {
    /// Shown behind the status, unless the status itself already says it.
    var note: String?
    /// The first place that changed, on a line of its own below the status.
    var place: String?
    /// Every place, for the tooltip and VoiceOver.
    var details: String
}

extension TranslationSession {
    /// A complete translation in which something technical has certainly changed.
    var heldStatus: FooterStatus? {
        review.flatMap { $0.pausesCopy ? .warning($0.headline ?? $0.note) : nil }
    }

    var heldFinding: FooterFinding? {
        review.flatMap { $0.pausesCopy ? FooterFinding(place: $0.place, details: $0.details) : nil }
    }

    /// Something that is worth a look but does not keep the translation from being used.
    var sideFinding: FooterFinding? {
        review.flatMap { $0.pausesCopy ? nil : FooterFinding(note: $0.note, details: $0.details) }
    }

    /// Status of stopped or failed work, or `nil` in any other phase. Text that already
    /// arrived stays visible and is marked incomplete (SPEC §4.1).
    var interruptedStatus: FooterStatus? {
        switch phase {
        case .stopped:
            .info(translation.isBlank ? "Stopped" : "Stopped. Translation incomplete.")
        case .failed(let failure):
            .warning(translation.isBlank ? failure.summary : "Translation incomplete. \(failure.summary)")
        default:
            nil
        }
    }

    /// Why the translation failed. Shown below what arrived of it, not as a status (SPEC §2.1).
    var failureText: String? {
        guard case .failed = phase else { return nil }
        return interruptedStatus?.text
    }

    /// A new translation is on its way, or will be once the input method has committed its
    /// text. Until then the window keeps the room of the last one (SPEC §2.1).
    var awaitsTranslation: Bool {
        isComposing || phase == .debouncing || isInFlight || (stoppedByComposition && !translation.isBlank)
    }

    /// Stopped, failed or outdated work that only the user starts again.
    var awaitsResubmit: Bool {
        switch phase {
        case .stopped, .failed, .stale: true
        default: false
        }
    }

    /// The window has no model, or the last failure is about the settings.
    var needsSettings: Bool {
        switch phase {
        case .unconfigured: true
        case .failed(let failure): failure.needsSettings
        default: false
        }
    }
}

/// A short message that temporarily replaces the status text.
nonisolated struct FooterHint: Equatable, Sendable {
    let status: FooterStatus
    /// The hint is about the running request and is no longer shown once that has ended.
    var endsWithRequest = false
}

/// The app that was frontmost when the compose window opened (SPEC §7).
protocol SourceApplication: AnyObject {
    var isTerminated: Bool { get }
    /// Asks the system to bring the app forward. Called at most once per return.
    func activateOnce()
}

extension NSRunningApplication: SourceApplication {
    func activateOnce() {
        if NSApp.isActive {
            NSApp.yieldActivation(to: self)
        }
        activate(options: [])
    }
}
