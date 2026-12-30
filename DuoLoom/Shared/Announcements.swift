import AppKit
import Observation
import SwiftUI

/// Reads a window's status aloud with VoiceOver. The status changes while the keyboard focus
/// stays in the editor, where VoiceOver would not notice it (SPEC §7).
///
/// Only the window that has the keyboard speaks. Each text is said once, and a request says
/// only once that it is running.
final class StatusAnnouncer {
    typealias Announce = (String, NSAccessibilityPriorityLevel) -> Void

    private let status: () -> (FooterStatus, FooterFinding?)
    private let isActive: () -> Bool
    private let announce: Announce
    private var last = FooterStatus.none
    private var lastText: String?

    init(status: @escaping () -> (FooterStatus, FooterFinding?), isActive: @escaping () -> Bool, announce: @escaping Announce) {
        self.status = status
        self.isActive = isActive
        self.announce = announce
        observe()
    }

    /// Speaks for `window`, which may belong to an app that is not active.
    convenience init(window: NSWindow, status: @escaping () -> (FooterStatus, FooterFinding?)) {
        self.init(status: status, isActive: { [weak window] in window?.isKeyWindow ?? false }) { [weak window] text, priority in
            guard let window else { return }
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: text, .priority: priority.rawValue,
            ])
        }
    }

    private func observe() {
        let (current, finding) = withObservationTracking(status) { [weak self] in
            // The change is reported before it happens. States that last less than one turn
            // of the main thread are never read.
            Task { @MainActor in self?.observe() }
        }
        let text = current.fullText(with: finding)
        defer { (last, lastText) = (current, text) }
        guard let text, text != lastText, isActive() else { return }
        switch (last, current) {
        case (.progress, .progress): break
        case (_, .progress): announce(text, .low)
        case (_, .success), (_, .warning): announce(text, .high)
        default: announce(text, .medium)
        }
    }
}

private struct AnnouncementPosterKey: EnvironmentKey {
    static let defaultValue: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
}

extension EnvironmentValues {
    var postAnnouncement: @MainActor (String) -> Void {
        get { self[AnnouncementPosterKey.self] }
        set { self[AnnouncementPosterKey.self] = newValue }
    }
}

private struct AnnouncementModifier<Trigger: Equatable>: ViewModifier {
    let message: String?
    let trigger: Trigger
    @Environment(\.postAnnouncement) private var post

    func body(content: Content) -> some View {
        content.onChange(of: trigger) { _, _ in
            if let message { post(message) }
        }
    }
}

extension View {
    /// Reads `message` aloud when it appears or changes while the focus is elsewhere.
    func announces(_ message: String?) -> some View {
        announces(message, when: message)
    }

    /// Reads `message` aloud only when `trigger` changes, so a label change elsewhere
    /// does not repeat an older result.
    func announces<Trigger: Equatable>(_ message: String?, when trigger: Trigger) -> some View {
        modifier(AnnouncementModifier(message: message, trigger: trigger))
    }
}
