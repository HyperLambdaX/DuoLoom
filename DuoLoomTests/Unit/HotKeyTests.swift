import Carbon.HIToolbox
import Foundation
import Testing
@testable import DuoLoom

/// Registrar that can refuse chosen combinations, like a shortcut owned by another app.
final class FakeRegistrar: HotKeyRegistering {
    var onHotKey: ((UInt32) -> Void)?
    var refused: Set<KeyCombo> = []
    private(set) var registered: [UInt32: KeyCombo] = [:]

    func register(_ combo: KeyCombo, id: UInt32) -> OSStatus {
        registered[id] = nil
        guard !refused.contains(combo) else { return OSStatus(eventHotKeyExistsErr) }
        registered[id] = combo
        return noErr
    }

    func unregister(id: UInt32) {
        registered[id] = nil
    }

    /// Simulates the system delivering a press of `combo`.
    func press(_ combo: KeyCombo) {
        for (id, registeredCombo) in registered where registeredCombo == combo {
            onHotKey?(id)
        }
    }
}

@Suite("Key combinations")
struct KeyComboTests {
    private let optionA = KeyCombo(keyCode: kVK_ANSI_A, modifiers: .option)

    @Test("Defaults are ⌃⌥A for compose and ⌃⌥S for reading (SPEC 1.1.7)")
    func defaults() {
        #expect(HotKeyAction.compose.defaultCombo == KeyCombo(keyCode: kVK_ANSI_A, modifiers: [.control, .option]))
        #expect(HotKeyAction.reading.defaultCombo == KeyCombo(keyCode: kVK_ANSI_S, modifiers: [.control, .option]))
        #expect(HotKeyAction.compose.defaultCombo.displayString == "⌃⌥A")
        #expect(HotKeyAction.reading.defaultCombo.displayString == "⌃⌥S")
        #expect(HotKeyAction.compose.defaultCombo.staticIssue() == nil)
        #expect(HotKeyAction.reading.defaultCombo.staticIssue() == nil)
    }

    @Test("Display uses the standard modifier order and key symbols")
    func display() {
        let all: KeyCombo.Modifiers = [.command, .shift, .option, .control]
        #expect(KeyCombo(keyCode: kVK_ANSI_K, modifiers: all).displayString == "⌃⌥⇧⌘K")
        #expect(KeyCombo(keyCode: kVK_Return, modifiers: .command).displayString == "⌘↩")
        #expect(KeyCombo(keyCode: kVK_F5, modifiers: .control).displayString == "⌃F5")
        #expect(KeyCombo(keyCode: kVK_Space, modifiers: [.control, .option]).displayString == "⌃⌥Space")
    }

    @Test("A combination needs ⌘, ⌃ or ⌥ and must not shadow standard shortcuts")
    func staticValidation() {
        #expect(KeyCombo(keyCode: kVK_ANSI_A, modifiers: []).staticIssue() == .missingModifier)
        #expect(KeyCombo(keyCode: kVK_ANSI_A, modifiers: .shift).staticIssue() == .missingModifier)
        #expect(KeyCombo(keyCode: kVK_ANSI_C, modifiers: .command).staticIssue() == .reserved)
        #expect(KeyCombo(keyCode: kVK_ANSI_C, modifiers: [.command, .shift]).staticIssue() == .reserved)
        #expect(optionA.staticIssue() == nil)
        #expect(KeyCombo(keyCode: kVK_ANSI_E, modifiers: [.control, .command]).staticIssue() == nil)
    }

    @Test("Bindings round-trip through UserDefaults")
    func persistence() {
        let preferences = Preferences(defaults: makeDefaults())
        #expect(preferences.hotKeyBinding(for: .compose) == nil)
        let custom = HotKeyBinding.combo(KeyCombo(keyCode: kVK_ANSI_E, modifiers: [.control, .option]))
        preferences.setHotKeyBinding(custom, for: .compose)
        preferences.setHotKeyBinding(.disabled, for: .reading)
        #expect(preferences.hotKeyBinding(for: .compose) == custom)
        #expect(preferences.hotKeyBinding(for: .reading) == .disabled)
        preferences.setHotKeyBinding(nil, for: .compose)
        #expect(preferences.hotKeyBinding(for: .compose) == nil)
    }
}

@Suite("Hot key centre (W04)")
struct HotKeyCenterTests {
    private let defaultA = KeyCombo(keyCode: kVK_ANSI_A, modifiers: [.control, .option])
    private let defaultS = KeyCombo(keyCode: kVK_ANSI_S, modifiers: [.control, .option])
    private let controlOptionE = KeyCombo(keyCode: kVK_ANSI_E, modifiers: [.control, .option])

    private func makeCenter(defaults: UserDefaults = makeDefaults()) -> (HotKeyCenter, FakeRegistrar, ManualScheduler, Preferences) {
        let registrar = FakeRegistrar()
        let scheduler = ManualScheduler()
        let preferences = Preferences(defaults: defaults)
        return (HotKeyCenter(preferences: preferences, registrar: registrar, scheduler: scheduler), registrar, scheduler, preferences)
    }

    @Test("Both defaults register and route to their window")
    func defaultsRegister() {
        let (center, registrar, _, _) = makeCenter()
        var triggered: [HotKeyAction] = []
        center.onTrigger = { triggered.append($0) }
        center.start()

        #expect(center.status(for: .compose) == .registered)
        #expect(center.status(for: .reading) == .registered)
        #expect(center.registeredCombo(for: .compose) == defaultA)
        #expect(!center.hasRegistrationFailure)

        registrar.press(defaultA)
        registrar.press(defaultS)
        #expect(triggered == [.compose, .reading])
    }

    @Test("A refused default is reported, hidden from menus and recoverable by rebinding")
    func conflictAndRecovery() {
        let (center, registrar, _, preferences) = makeCenter()
        registrar.refused = [defaultA]
        center.start()

        #expect(center.status(for: .compose) == .failed(OSStatus(eventHotKeyExistsErr)))
        #expect(center.registeredCombo(for: .compose) == nil)
        #expect(center.combo(for: .compose) == defaultA)
        #expect(center.status(for: .reading) == .registered)
        #expect(center.hasRegistrationFailure)

        #expect(center.rebind(.compose, to: controlOptionE) == .success(()))
        #expect(center.status(for: .compose) == .registered)
        #expect(center.registeredCombo(for: .compose) == controlOptionE)
        #expect(!center.hasRegistrationFailure)
        #expect(preferences.hotKeyBinding(for: .compose) == .combo(controlOptionE))
    }

    @Test("A rejected new combination keeps the previous shortcut working")
    func rejectedRebindKeepsPrevious() {
        let (center, registrar, _, preferences) = makeCenter()
        center.start()
        registrar.refused = [controlOptionE]

        #expect(center.rebind(.compose, to: controlOptionE) == .failure(.registrationFailed(OSStatus(eventHotKeyExistsErr))))
        #expect(center.registeredCombo(for: .compose) == defaultA)
        #expect(preferences.hotKeyBinding(for: .compose) == nil)
    }

    @Test("The two windows cannot share a combination")
    func noDuplicates() {
        let (center, _, _, _) = makeCenter()
        center.start()
        #expect(center.rebind(.compose, to: defaultS) == .failure(.duplicate(.reading)))
        #expect(center.rebind(.reading, to: defaultA) == .failure(.duplicate(.compose)))
        #expect(center.rebind(.compose, to: KeyCombo(keyCode: kVK_ANSI_V, modifiers: .command)) == .failure(.reserved))
        #expect(center.registeredCombo(for: .compose) == defaultA)
    }

    @Test("Disable, restore default and persistence across launches")
    func disableAndRestore() {
        let defaults = makeDefaults()
        let (center, registrar, _, _) = makeCenter(defaults: defaults)
        var triggered: [HotKeyAction] = []
        center.onTrigger = { triggered.append($0) }
        center.start()

        center.disable(.compose)
        #expect(center.status(for: .compose) == .disabled)
        registrar.press(defaultA)
        #expect(triggered.isEmpty)

        let (relaunched, _, _, _) = makeCenter(defaults: defaults)
        relaunched.start()
        #expect(relaunched.status(for: .compose) == .disabled)
        #expect(relaunched.status(for: .reading) == .registered)

        #expect(relaunched.restoreDefault(.compose) == .success(()))
        #expect(relaunched.registeredCombo(for: .compose) == defaultA)
        #expect(Preferences(defaults: defaults).hotKeyBinding(for: .compose) == nil)
    }

    @Test("Recording suspends the shortcuts and resuming restores them")
    func suspension() {
        let (center, registrar, _, _) = makeCenter()
        var triggered: [HotKeyAction] = []
        center.onTrigger = { triggered.append($0) }
        center.start()

        center.setSuspended(true)
        #expect(center.status(for: .compose) == .suspended)
        registrar.press(defaultA)
        #expect(triggered.isEmpty)

        center.setSuspended(false)
        #expect(center.status(for: .compose) == .registered)
        registrar.press(defaultA)
        #expect(triggered == [.compose])
    }

    @Test("Try it: the next press is reported instead of opening the window")
    func tryIt() {
        let (center, registrar, scheduler, _) = makeCenter()
        var triggered: [HotKeyAction] = []
        center.onTrigger = { triggered.append($0) }
        center.start()

        center.beginTest(.compose)
        #expect(center.testStates[.compose] == .waiting)
        registrar.press(defaultA)
        #expect(center.testStates[.compose] == .triggered)
        #expect(triggered.isEmpty)

        registrar.press(defaultA)
        #expect(triggered == [.compose])

        center.beginTest(.reading)
        scheduler.advance(by: HotKeyCenter.testTimeout)
        #expect(center.testStates[.reading] == .timedOut)
    }
}

/// The state behind one shortcut row of the settings window. No window and no key events:
/// the recorder's event monitor is installed but never fed.
@Suite("Shortcut settings (W04)")
struct ShortcutRecorderTests {
    private let defaultA = KeyCombo(keyCode: kVK_ANSI_A, modifiers: [.control, .option])
    private let defaultS = KeyCombo(keyCode: kVK_ANSI_S, modifiers: [.control, .option])
    private let registrar = FakeRegistrar()
    private let scheduler = ManualScheduler()
    private let center: HotKeyCenter
    private let recorder: ShortcutRecorder

    init() {
        center = HotKeyCenter(
            preferences: Preferences(defaults: makeDefaults()), registrar: registrar, scheduler: scheduler
        )
        recorder = ShortcutRecorder(hotKeys: center)
        center.start()
    }

    @Test("Trying a shortcut after a rejected recording shows the test feedback, not the old error")
    func tryAfterRejectedRecording() {
        recorder.report(center.rebind(.compose, to: defaultS), for: .compose)
        #expect(recorder.messages[.compose] == KeyComboIssue.duplicate(.reading).message)
        #expect(center.registeredCombo(for: .compose) == defaultA)

        recorder.beginTest(.compose)
        #expect(recorder.messages[.compose] == nil)
        #expect(center.testStates[.compose] == .waiting)
        registrar.press(defaultA)
        #expect(center.testStates[.compose] == .triggered)
        #expect(recorder.messages[.compose] == nil)

        recorder.beginTest(.compose)
        scheduler.advance(by: HotKeyCenter.testTimeout)
        #expect(center.testStates[.compose] == .timedOut)
        #expect(recorder.messages[.compose] == nil)

        // A later rejection replaces the test feedback in turn.
        recorder.report(center.rebind(.compose, to: defaultS), for: .compose)
        #expect(recorder.messages[.compose] == KeyComboIssue.duplicate(.reading).message)
        #expect(center.testStates[.compose] == .idle)
    }

    @Test("Closing the settings window ends recording and a pending try, so the next press opens the window")
    func closingSettings() {
        var triggered: [HotKeyAction] = []
        center.onTrigger = { triggered.append($0) }
        recorder.report(center.rebind(.reading, to: defaultA), for: .reading)
        recorder.beginTest(.compose)

        recorder.settingsWillClose()
        #expect(center.testStates[.compose] == .idle)
        #expect(recorder.messages.isEmpty)
        registrar.press(defaultA)
        #expect(triggered == [.compose])
        scheduler.advance(by: HotKeyCenter.testTimeout)
        #expect(center.testStates[.compose] == .idle)

        recorder.start(.reading)
        #expect(center.status(for: .compose) == .suspended)
        recorder.settingsWillClose()
        #expect(recorder.recordingAction == nil)
        #expect(center.status(for: .compose) == .registered)
        #expect(center.status(for: .reading) == .registered)
    }

    @Test("Recording ends when the settings window loses key focus, and starting one ends a pending try")
    func recordingBoundaries() {
        recorder.beginTest(.compose)
        recorder.start(.reading)
        #expect(recorder.recordingAction == .reading)
        #expect(center.testStates[.compose] == .idle)
        #expect(center.status(for: .reading) == .suspended)

        recorder.stopListening()
        #expect(recorder.recordingAction == nil)
        #expect(center.status(for: .compose) == .registered)
        #expect(center.status(for: .reading) == .registered)
        #expect(center.combo(for: .reading) == defaultS)
    }

    @Test("U04: a pending try ends when the keyboard goes elsewhere, so the first press opens the window; a result stays")
    func leavingDuringTry() {
        var triggered: [HotKeyAction] = []
        center.onTrigger = { triggered.append($0) }
        recorder.beginTest(.compose)
        recorder.stopListening()
        #expect(center.testStates[.compose] == .idle)
        registrar.press(defaultA)
        #expect(triggered == [.compose])
        scheduler.advance(by: HotKeyCenter.testTimeout)
        #expect(center.testStates[.compose] == .idle)

        recorder.beginTest(.reading)
        registrar.press(defaultS)
        recorder.stopListening()
        #expect(center.testStates[.reading] == .triggered)
        #expect(triggered == [.compose])
    }

    /// The way out when another tool needs a default combination for itself.
    @Test("Both shortcuts can move to other combinations, which then replace the defaults everywhere")
    func rebindBoth() {
        let defaults = makeDefaults()
        let registrar = FakeRegistrar()
        let center = HotKeyCenter(preferences: Preferences(defaults: defaults), registrar: registrar, scheduler: scheduler)
        var triggered: [HotKeyAction] = []
        center.onTrigger = { triggered.append($0) }
        center.start()
        let customA = KeyCombo(keyCode: kVK_ANSI_A, modifiers: [.control, .option, .command])
        let customS = KeyCombo(keyCode: kVK_ANSI_S, modifiers: .option)

        #expect(center.rebind(.compose, to: customA) == .success(()))
        #expect(center.rebind(.reading, to: customS) == .success(()))
        #expect(center.registeredCombo(for: .compose)?.displayString == "⌃⌥⌘A")
        #expect(center.registeredCombo(for: .reading)?.displayString == "⌥S")
        #expect(!center.isDefault(.compose))

        // The defaults are released: DuoLoom no longer takes ⌃⌥A and ⌃⌥S.
        registrar.press(defaultA)
        registrar.press(defaultS)
        #expect(triggered.isEmpty)
        registrar.press(customA)
        registrar.press(customS)
        #expect(triggered == [.compose, .reading])

        let relaunched = HotKeyCenter(preferences: Preferences(defaults: defaults), registrar: FakeRegistrar(), scheduler: scheduler)
        relaunched.start()
        #expect(relaunched.registeredCombo(for: .compose) == customA)
        #expect(relaunched.registeredCombo(for: .reading) == customS)
    }

    /// Someone who never changed a shortcut has nothing stored, so a new default applies
    /// to them at the next launch. A stored choice is kept, also when it is the old default.
    @Test("Only a customised shortcut is stored; everyone else follows the default")
    func storedBindingsOutliveADefaultChange() {
        let defaults = makeDefaults()
        let preferences = Preferences(defaults: defaults)
        let center = HotKeyCenter(preferences: preferences, registrar: FakeRegistrar(), scheduler: scheduler)
        center.start()
        #expect(preferences.hotKeyBinding(for: .compose) == nil)
        #expect(center.registeredCombo(for: .compose) == defaultA)

        let optionA = KeyCombo(keyCode: kVK_ANSI_A, modifiers: .option)
        #expect(center.rebind(.compose, to: optionA) == .success(()))
        #expect(preferences.hotKeyBinding(for: .compose) == .combo(optionA))
        let relaunched = HotKeyCenter(preferences: Preferences(defaults: defaults), registrar: FakeRegistrar(), scheduler: scheduler)
        relaunched.start()
        #expect(relaunched.registeredCombo(for: .compose) == optionA)
        #expect(relaunched.registeredCombo(for: .reading) == defaultS)

        #expect(relaunched.restoreDefault(.compose) == .success(()))
        #expect(Preferences(defaults: defaults).hotKeyBinding(for: .compose) == nil)
    }
}

extension Result where Success == Void, Failure: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.success, .success): true
        case (.failure(let a), .failure(let b)): a == b
        default: false
        }
    }
}
