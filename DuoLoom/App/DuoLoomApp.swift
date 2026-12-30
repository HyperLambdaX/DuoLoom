import SwiftUI

@main
struct DuoLoomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // With `MenuBarExtra(_:image:)` VoiceOver gets the name of the image file.
        MenuBarExtra {
            StatusMenu(coordinator: appDelegate.coordinator)
        } label: {
            Image("DuoSpark", label: Text("DuoLoom"))
        }
        .menuBarExtraStyle(.menu)
        .commands {
            AppCommands(coordinator: appDelegate.coordinator)
        }
    }
}

/// The menu bar entry: both windows, settings and quit.
struct StatusMenu: View {
    let coordinator: AppCoordinator

    var body: some View {
        WindowEntries(coordinator: coordinator)
        if coordinator.hotKeys.hasRegistrationFailure {
            Divider()
            Button("Shortcut Unavailable. Open Settings…") { coordinator.showSettings() }
        }
        Divider()
        Button("Settings…") { coordinator.showSettings() }
            .keyboardShortcut(",", modifiers: .command)
        Divider()
        Button("Quit DuoLoom") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }
}

/// Opens the two translation windows. A shortcut is shown only while it is actually
/// registered with the system (SPEC §2.3).
struct WindowEntries: View {
    let coordinator: AppCoordinator

    var body: some View {
        entry(.compose) { coordinator.showCompose() }
        entry(.reading) { coordinator.showReading() }
    }

    @ViewBuilder
    private func entry(_ action: HotKeyAction, perform: @escaping () -> Void) -> some View {
        if let combo = coordinator.hotKeys.registeredCombo(for: action), let key = combo.keyEquivalent {
            Button(action.title, action: perform)
                .keyboardShortcut(key, modifiers: combo.modifiers.eventModifiers)
        } else {
            Button(action.title, action: perform)
        }
    }
}

/// Additions to the main menu, which is visible while DuoLoom is the active app and supplies
/// the key equivalents for both translation windows.
struct AppCommands: Commands {
    let coordinator: AppCoordinator

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { coordinator.showSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            WindowEntries(coordinator: coordinator)
        }
        // In place of the standard Close, which is disabled for the compose panel.
        CommandGroup(replacing: .saveItem) {
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: .command)
        }
        CommandGroup(after: .pasteboard) {
            Button("Copy Translation") {
                NSApp.sendAction(#selector(TranslationWindowActions.copyTranslation(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .help) {}
    }
}
