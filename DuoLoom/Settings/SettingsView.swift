import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// Captures the next key combination typed in the settings window. It uses a local event
/// monitor, which only sees events already delivered to DuoLoom, so no Input Monitoring
/// or Accessibility permission is involved (SPEC §7).
@Observable
final class ShortcutRecorder {
    private(set) var recordingAction: HotKeyAction?
    private(set) var messages: [HotKeyAction: String] = [:]

    @ObservationIgnored private let hotKeys: HotKeyCenter
    @ObservationIgnored private var monitor: Any?

    init(hotKeys: HotKeyCenter) {
        self.hotKeys = hotKeys
    }

    func toggle(_ action: HotKeyAction) {
        if recordingAction == action {
            stop()
        } else {
            start(action)
        }
    }

    /// Releases the global shortcuts while recording so the current combination can be
    /// typed again instead of opening a window. A pending "try it" could not be answered
    /// meanwhile, so those end too.
    func start(_ action: HotKeyAction) {
        stop()
        messages[action] = nil
        hotKeys.cancelTests()
        hotKeys.setSuspended(true)
        recordingAction = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        guard recordingAction != nil else { return }
        recordingAction = nil
        hotKeys.setSuspended(false)
    }

    func clearMessage(_ action: HotKeyAction) {
        messages[action] = nil
    }

    /// An issue message and a "try it" state never exist together for one action, so
    /// neither can hide the other in the row.
    func report(_ result: Result<Void, KeyComboIssue>, for action: HotKeyAction) {
        switch result {
        case .success:
            messages[action] = nil
        case .failure(let issue):
            hotKeys.cancelTest(action)
            messages[action] = issue.message
        }
    }

    /// "Try It": an older issue message is dropped first so the outcome is visible.
    func beginTest(_ action: HotKeyAction) {
        messages[action] = nil
        hotKeys.beginTest(action)
    }

    /// The settings window is no longer the key window, or shows another tab. Keys now belong
    /// elsewhere, so recording and a pending "try it" end and the next press of a global
    /// shortcut opens its window (SPEC §7).
    func stopListening() {
        stop()
        hotKeys.cancelWaitingTests()
    }

    /// The settings window closed: nothing stays behind waiting for a key press.
    func settingsWillClose() {
        stop()
        messages.removeAll()
        hotKeys.cancelTests()
    }

    private func handle(_ event: NSEvent) {
        guard let action = recordingAction else { return }
        let modifiers = KeyCombo.Modifiers(event.modifierFlags)
        if Int(event.keyCode) == kVK_Escape, modifiers.isEmpty {
            stop()
            return
        }
        let combo = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        // Restore the previous registrations first so a rejected combination leaves the
        // old shortcut working.
        stop()
        report(hotKeys.rebind(action, to: combo), for: action)
    }
}

nonisolated enum SettingsTab: CaseIterable, Hashable, Sendable {
    case general
    case services

    var title: String {
        switch self {
        case .general: "General"
        case .services: "Services"
        }
    }
}

/// Which tab is open. The windows can ask for one ("Set Up Provider").
@Observable
final class SettingsNavigation {
    var tab = SettingsTab.general
    @ObservationIgnored let services = ServiceList()
}

/// The tabs are in the title bar (`SettingsWindowController`).
struct SettingsView: View {
    static let size = CGSize(width: 580, height: 616)

    let coordinator: AppCoordinator
    let recorder: ShortcutRecorder
    let navigation: SettingsNavigation

    var body: some View {
        Group {
            switch navigation.tab {
            case .general:
                GeneralSettings(coordinator: coordinator, recorder: recorder)
            case .services:
                ServiceSettings(services: coordinator.services, tester: coordinator.connectionTester, list: navigation.services)
            }
        }
        .scrollContentBackground(.hidden)
        // A form that touches the title bar would scroll on below it, among the window's controls.
        .padding(.top, 1)
        .clipped()
        .frame(width: Self.size.width, height: Self.size.height)
        .background { WindowBackdrop(color: .settingsBackground).ignoresSafeArea() }
        // The recorder takes every key press, also on a tab that does not show it.
        .onChange(of: navigation.tab) { recorder.stopListening() }
    }
}

/// A message with a coloured symbol. Coloured text would be hard to read on these surfaces (SPEC §2.6).
struct SettingsNotice: View {
    let text: String
    var isWarning = true

    var body: some View {
        Label {
            Text(text).foregroundStyle(Color(nsColor: .labelColor))
        } icon: {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isWarning ? .orange : .mint)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension Text {
    /// Explanations and states in the settings. The system's secondary colour is too light (SPEC §2.6).
    func quiet() -> Text {
        foregroundStyle(Color(nsColor: .quietText))
    }
}

private struct GeneralSettings: View {
    let coordinator: AppCoordinator
    let recorder: ShortcutRecorder
    @State private var showsCleared = false
    /// Counts the clicks, so that the last one decides when the explanation comes back.
    @State private var clearCount = 0

    var body: some View {
        Form {
            Section {
                ForEach(HotKeyAction.allCases) { action in
                    ShortcutRow(action: action, hotKeys: coordinator.hotKeys, recorder: recorder)
                }
            } header: {
                Text("Global Shortcuts")
            } footer: {
                Text("A shortcut with ⌥ alone takes over a special character of the ABC keyboard (⌥A types å), so include ⌃ or ⌘ as well. The menu bar always works.").quiet()
            }

            Section("Clipboard") {
                Toggle(isOn: autoCopy) {
                    Text("Auto-Copy English")
                    Text("Copies each finished translation in Write in English, unless you switched away or copied something else meanwhile. You can always copy with ⇧⌘C.").quiet()
                }
            }

            Section("Startup") {
                LoginItemToggle()
            }

            Section {
                LabeledContent {
                    Button("Clear Both Windows") {
                        coordinator.clearAllWindows()
                        showsCleared = true
                        clearCount += 1
                    }
                    .announces(showsCleared ? "Cleared." : nil)
                    .task(id: clearCount) {
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled { showsCleared = false }
                    }
                } label: {
                    Text("Window Contents")
                    // The explanation keeps its place, so the row does not change its height.
                    Text("Removes the source text, translation and undo history of both windows. The system clipboard is not affected.").quiet()
                        .opacity(showsCleared ? 0 : 1)
                        .accessibilityHidden(showsCleared)
                        .overlay(alignment: .topLeading) {
                            if showsCleared { SettingsNotice(text: "Cleared.", isWarning: false).font(.callout) }
                        }
                }
            } header: {
                Text("Privacy")
            } footer: {
                Text("Drafts and translations stay in memory until you quit.").quiet()
            }
        }
        .formStyle(.grouped)
    }

    private var autoCopy: Binding<Bool> {
        Binding(
            get: { coordinator.composeModel.autoCopiesEnglish },
            set: { coordinator.composeModel.setAutoCopiesEnglish($0) }
        )
    }
}

/// One shortcut: record, try, disable and restore the default (SPEC §7).
private struct ShortcutRow: View {
    let action: HotKeyAction
    let hotKeys: HotKeyCenter
    let recorder: ShortcutRecorder

    private var isRecording: Bool { recorder.recordingAction == action }

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Button(action: { recorder.toggle(action) }) {
                    Text(recordButtonTitle)
                        .frame(minWidth: 96)
                }
                .accessibilityHint(isRecording ? "Press Esc to cancel" : "Click, then press the new shortcut")
                .accessibilityLabel("Shortcut for \(action.title)")
                .accessibilityValue(recordButtonTitle)

                Button("Try It") { recorder.beginTest(action) }
                    .disabled(hotKeys.status(for: action) != .registered || isRecording)
                    .accessibilityHint("Press the current shortcut once to check that it reaches DuoLoom")

                Menu {
                    Button("Turn Off") {
                        recorder.stop()
                        recorder.clearMessage(action)
                        hotKeys.disable(action)
                    }
                    .disabled(hotKeys.combo(for: action) == nil)
                    Button("Restore Default (\(action.defaultCombo.displayString))") {
                        recorder.stop()
                        recorder.report(hotKeys.restoreDefault(action), for: action)
                    }
                    .disabled(hotKeys.isDefault(action) && hotKeys.status(for: action) == .registered)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More actions for the \(action.title) shortcut")
            }
        } label: {
            Text(action.title)
            statusText
        }
        .announces(recorder.messages[action] ?? testText)
    }

    private var recordButtonTitle: String {
        if isRecording { return "Press Shortcut…" }
        return hotKeys.combo(for: action)?.displayString ?? "Not Set"
    }

    private var testText: String? {
        switch hotKeys.testStates[action] ?? .idle {
        case .waiting: "Press \(hotKeys.combo(for: action)?.displayString ?? "") once…"
        case .triggered: "Received. The shortcut works."
        case .timedOut: "Nothing received. Another tool may be using it. Choose another one."
        case .idle: nil
        }
    }

    @ViewBuilder private var statusText: some View {
        if let message = recorder.messages[action] {
            SettingsNotice(text: message)
        } else if isRecording {
            Text("Press the new shortcut, or Esc to cancel.").quiet()
        } else if let testText {
            switch hotKeys.testStates[action] {
            case .triggered: SettingsNotice(text: testText, isWarning: false)
            case .timedOut: SettingsNotice(text: testText)
            default: Text(testText).quiet()
            }
        } else {
            registrationText
        }
    }

    @ViewBuilder private var registrationText: some View {
        switch hotKeys.status(for: action) {
        case .registered:
            Text(hotKeys.isDefault(action) ? "Registered (default)" : "Registered").quiet()
        case .disabled:
            Text("Off. You can still open the window from the menu bar.").quiet()
        case .suspended:
            Text("Paused while recording.").quiet()
        case .failed(let status):
            SettingsNotice(text: "The system refused this shortcut (error \(status)). Another app may be using it. The menu bar still works. Choose another shortcut.")
        }
    }
}
