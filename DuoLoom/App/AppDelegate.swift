import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// SwiftUI wraps the delegate, so `NSApp.delegate` is not this object.
    private(set) static weak var shared: AppDelegate?

    let coordinator = AppCoordinator()

    override init() {
        super.init()
        Self.shared = self
    }

    /// LSUIElement starts us as an accessory. Create the two activating windows while they can
    /// still join another app's full-screen Space, then show the Dock icon once. Starting as a
    /// regular app and demoting it here briefly removed the icon during a cold launch.
    func applicationWillFinishLaunching(_ notification: Notification) {
        coordinator.createWindows()
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Draft text must never be written to disk, so window restoration stays off (SPEC §6).
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
        // Only "Open at Login" starts DuoLoom with a login session. Otherwise macOS would also
        // reopen it because it was running at the last logout, and its window would appear.
        NSApp.disableRelaunchOnLogin()
        coordinator.start()
        // SwiftUI adds a View menu even if there is nothing in it.
        NSApp.mainMenu?.items.first { $0.submenu?.items.isEmpty == true && $0.submenu !== NSApp.helpMenu }?.isHidden = true
        if !AppEnvironment.isRunningTests {
            coordinator.didLaunch(atLogin: Self.isLoginItemLaunch(NSAppleEventManager.shared().currentAppleEvent))
        }
    }

    /// Whether macOS started the app as a login item. Only the event of the launch says so.
    static func isLoginItemLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// A click on the Dock icon, or opening the app again while it is running. `flag` does not
    /// count the compose panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator.reopen()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [
            (HotKeyAction.compose.title, #selector(showCompose)), (HotKeyAction.reading.title, #selector(showReading)),
        ] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: "").target = self
        return menu
    }

    @objc private func showCompose() {
        coordinator.showCompose()
    }

    @objc private func showReading() {
        coordinator.showReading()
    }

    @objc private func showSettings() {
        coordinator.showSettings()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}
