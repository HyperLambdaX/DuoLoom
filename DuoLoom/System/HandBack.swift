import Darwin

/// The time after `AppActivation.yieldForeground()` in which the app that takes over can
/// still take the keyboard from a panel shown in the meantime.
///
/// That app takes the keyboard shortly after it came to the front, so the wait counts from
/// that switch and not from hiding DuoLoom. Measured on macOS 27.2.1 with VS Code taking
/// over and no wait at all: it came to the front 4 to 44 ms after DuoLoom hid itself and
/// took the keyboard from the panel 4 to 37 ms after that, in 13 of 14 rounds.
nonisolated struct HandBack {
    /// About twice the longest time measured from the switch to the loss of the keyboard.
    static let settling: Duration = .milliseconds(80)
    /// The panel never waits longer than this after DuoLoom hid itself.
    static let limit: Duration = .milliseconds(200)

    private let start: ContinuousClock.Instant
    private var frontApp: (pid: pid_t, since: ContinuousClock.Instant)?

    init(start: ContinuousClock.Instant) {
        self.start = start
    }

    /// When a panel can be shown without losing the keyboard to the app that takes over.
    var ready: ContinuousClock.Instant {
        let latest = start + Self.limit
        return frontApp.map { min($0.since + Self.settling, latest) } ?? latest
    }

    /// Records that an app came to the front. The first one is the system's choice. Returns
    /// `true` for a later one: the user went on to another app.
    mutating func appDidActivate(_ pid: pid_t, at now: ContinuousClock.Instant) -> Bool {
        guard pid != frontApp?.pid else { return false }
        defer { frontApp = (pid, now) }
        return frontApp != nil
    }
}
