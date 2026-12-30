import Carbon.HIToolbox
import Foundation
import Observation

nonisolated enum HotKeyAction: String, CaseIterable, Codable, Sendable, Identifiable {
    case compose
    case reading

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compose: "Write in English"
        case .reading: "Read in Chinese"
        }
    }

    /// SPEC §1: ⌃⌥A opens the compose window, ⌃⌥S opens the reading window. Option
    /// alone would take ⌥A and ⌥S away from terminals and IDEs.
    var defaultCombo: KeyCombo {
        switch self {
        case .compose: KeyCombo(keyCode: kVK_ANSI_A, modifiers: [.control, .option])
        case .reading: KeyCombo(keyCode: kVK_ANSI_S, modifiers: [.control, .option])
        }
    }

    fileprivate var registrationID: UInt32 {
        switch self {
        case .compose: 1
        case .reading: 2
        }
    }

    fileprivate init?(registrationID: UInt32) {
        guard let action = Self.allCases.first(where: { $0.registrationID == registrationID }) else {
            return nil
        }
        self = action
    }
}

/// What the user chose for an action. Persisted only when it differs from the default.
nonisolated enum HotKeyBinding: Equatable, Codable, Sendable {
    case combo(KeyCombo)
    case disabled
}

nonisolated enum HotKeyStatus: Equatable, Sendable {
    /// The system accepted the registration.
    case registered
    /// The user turned the shortcut off.
    case disabled
    /// The system refused the registration; the menu bar entry still works.
    case failed(OSStatus)
    /// Temporarily released, for example while recording a new shortcut.
    case suspended
}

nonisolated enum HotKeyTestState: Equatable, Sendable {
    case idle
    case waiting
    case triggered
    case timedOut
}

/// Owns the two global shortcuts: persistence, registration, conflict reporting and the
/// "try it" check required by SPEC §7.
@Observable
final class HotKeyCenter {
    private(set) var bindings: [HotKeyAction: HotKeyBinding] = [:]
    private(set) var statuses: [HotKeyAction: HotKeyStatus] = [:]
    private(set) var testStates: [HotKeyAction: HotKeyTestState] = [:]

    @ObservationIgnored var onTrigger: (HotKeyAction) -> Void = { _ in }

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let registrar: HotKeyRegistering
    @ObservationIgnored private let scheduler: DelayScheduler
    @ObservationIgnored private var testTimeouts: [HotKeyAction: ScheduledWork] = [:]
    @ObservationIgnored private var isSuspended = false

    static let testTimeout: Duration = .seconds(8)

    init(
        preferences: Preferences, registrar: HotKeyRegistering,
        scheduler: DelayScheduler = TaskDelayScheduler()
    ) {
        self.preferences = preferences
        self.registrar = registrar
        self.scheduler = scheduler
        for action in HotKeyAction.allCases {
            bindings[action] = preferences.hotKeyBinding(for: action) ?? .combo(action.defaultCombo)
            testStates[action] = .idle
        }
        registrar.onHotKey = { [weak self] id in
            guard let action = HotKeyAction(registrationID: id) else { return }
            self?.handleTrigger(action)
        }
    }

    // MARK: Queries

    func combo(for action: HotKeyAction) -> KeyCombo? {
        if case .combo(let combo) = bindings[action] { return combo }
        return nil
    }

    func status(for action: HotKeyAction) -> HotKeyStatus {
        statuses[action] ?? .disabled
    }

    /// The combination that is actually live, used to label menu items.
    func registeredCombo(for action: HotKeyAction) -> KeyCombo? {
        status(for: action) == .registered ? combo(for: action) : nil
    }

    func isDefault(_ action: HotKeyAction) -> Bool {
        bindings[action] == .combo(action.defaultCombo)
    }

    var hasRegistrationFailure: Bool {
        statuses.values.contains { if case .failed = $0 { true } else { false } }
    }

    // MARK: Lifecycle

    /// Registers every enabled shortcut and records the result per action.
    func start() {
        for action in HotKeyAction.allCases {
            register(action)
        }
    }

    /// Releases the shortcuts while the user records a new one, then restores them.
    func setSuspended(_ suspended: Bool) {
        guard suspended != isSuspended else { return }
        isSuspended = suspended
        for action in HotKeyAction.allCases {
            if suspended {
                registrar.unregister(id: action.registrationID)
                if combo(for: action) != nil { statuses[action] = .suspended }
            } else {
                register(action)
            }
        }
    }

    // MARK: Editing

    /// Binds `combo` to `action`. On failure the previous binding stays in effect.
    @discardableResult
    func rebind(_ action: HotKeyAction, to combo: KeyCombo) -> Result<Void, KeyComboIssue> {
        if let issue = combo.staticIssue() { return .failure(issue) }
        for other in HotKeyAction.allCases where other != action {
            if self.combo(for: other) == combo { return .failure(.duplicate(other)) }
        }

        let previous = bindings[action]
        bindings[action] = .combo(combo)
        guard !isSuspended else {
            statuses[action] = .suspended
            persist(action)
            return .success(())
        }

        let status = registrar.register(combo, id: action.registrationID)
        guard status == noErr else {
            bindings[action] = previous
            register(action)
            return .failure(.registrationFailed(status))
        }
        statuses[action] = .registered
        persist(action)
        cancelTest(action)
        return .success(())
    }

    func disable(_ action: HotKeyAction) {
        registrar.unregister(id: action.registrationID)
        bindings[action] = .disabled
        statuses[action] = .disabled
        persist(action)
        cancelTest(action)
    }

    @discardableResult
    func restoreDefault(_ action: HotKeyAction) -> Result<Void, KeyComboIssue> {
        rebind(action, to: action.defaultCombo)
    }

    // MARK: Try it

    /// The next press of the action's shortcut is reported here instead of opening a window,
    /// so the user can confirm the key really reaches the app.
    func beginTest(_ action: HotKeyAction) {
        guard status(for: action) == .registered else { return }
        cancelTest(action)
        testStates[action] = .waiting
        testTimeouts[action] = scheduler.schedule(after: Self.testTimeout) { [weak self] in
            guard let self, self.testStates[action] == .waiting else { return }
            self.testStates[action] = .timedOut
        }
    }

    func cancelTest(_ action: HotKeyAction) {
        testTimeouts.removeValue(forKey: action)?.cancel()
        testStates[action] = .idle
    }

    func cancelTests() {
        for action in HotKeyAction.allCases {
            cancelTest(action)
        }
    }

    /// Ends the tests that would still take the next key press. Results stay.
    func cancelWaitingTests() {
        for action in HotKeyAction.allCases where testStates[action] == .waiting {
            cancelTest(action)
        }
    }

    // MARK: Private

    private func handleTrigger(_ action: HotKeyAction) {
        if testStates[action] == .waiting {
            testTimeouts.removeValue(forKey: action)?.cancel()
            testStates[action] = .triggered
            return
        }
        onTrigger(action)
    }

    private func register(_ action: HotKeyAction) {
        guard let combo = combo(for: action) else {
            registrar.unregister(id: action.registrationID)
            statuses[action] = .disabled
            return
        }
        guard !isSuspended else {
            statuses[action] = .suspended
            return
        }
        let status = registrar.register(combo, id: action.registrationID)
        statuses[action] = status == noErr ? .registered : .failed(status)
    }

    private func persist(_ action: HotKeyAction) {
        let binding = bindings[action]
        preferences.setHotKeyBinding(isDefault(action) ? nil : binding, for: action)
    }
}
