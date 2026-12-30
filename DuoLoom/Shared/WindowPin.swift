import Observation

/// "Keep on Top" for one window (SPEC §2.4). Each window has its own; a change is saved
/// at once and restored at the next launch. It says nothing about focus, the clipboard
/// or a running translation.
@Observable
final class WindowPin {
    private(set) var isPinned: Bool

    /// The window applies its level here.
    @ObservationIgnored var onChange: () -> Void = {}

    @ObservationIgnored private let mode: TranslationMode
    @ObservationIgnored private let preferences: Preferences

    init(mode: TranslationMode, preferences: Preferences) {
        self.mode = mode
        self.preferences = preferences
        isPinned = preferences.isPinned(mode)
    }

    func toggle() {
        isPinned.toggle()
        preferences.setPinned(isPinned, for: mode)
        onChange()
    }
}
