import AppKit
import Carbon.HIToolbox
import Security
import Testing
@testable import DuoLoom

/// Checks on the running, sandboxed host app that need no window and no keyboard focus.
@Suite("Sandboxed host app (S01)")
struct SandboxEnvironmentTests {
    @Test("Hosted tests run inside the App Sandbox container")
    func hostIsSandboxed() {
        let environment = ProcessInfo.processInfo.environment
        #expect(environment["APP_SANDBOX_CONTAINER_ID"] == "io.github.hyperlambdax.duoloom")
        #expect(NSHomeDirectory().contains("/Library/Containers/io.github.hyperlambdax.duoloom"))
    }

    /// This is the test host's signature, not the shipping one: when Xcode builds the app
    /// for testing it adds temporary sandbox exceptions (read-only access to `/` and the
    /// test daemon's Mach services) and `get-task-allow`. The shipping entitlements are
    /// checked on the Release build with `codesign -d --entitlements -`.
    @Test("The test host is sandboxed, may only open outgoing connections, and has no file, device or automation entitlement")
    func entitlements() throws {
        let task = try #require(SecTaskCreateFromSelf(nil))
        func value(_ key: String) -> Any? {
            SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        }
        #expect(value("com.apple.security.app-sandbox") as? Bool == true)
        #expect(value("com.apple.security.network.client") as? Bool == true)
        for key in [
            "com.apple.security.network.server",
            "com.apple.security.automation.apple-events", "com.apple.security.files.user-selected.read-only",
            "com.apple.security.files.user-selected.read-write", "com.apple.security.device.audio-input",
            "com.apple.security.device.camera", "com.apple.security.temporary-exception.apple-events",
        ] {
            #expect(value(key) == nil, "unexpected entitlement \(key)")
        }
    }

    /// Extra menu bars (other displays, full-screen Spaces) mirror the entry in windows
    /// without a button, so the button is what counts.
    @Test("There is one menu bar entry, named DuoLoom, with the DuoSpark template image")
    func menuBarEntry() throws {
        func buttons(in view: NSView) -> [NSStatusBarButton] {
            (view as? NSStatusBarButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        let found = NSApp.windows.compactMap(\.contentView).flatMap(buttons)
        #expect(found.count == 1)
        let button = try #require(found.first)
        let image = try #require(button.image)
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
        #expect(button.accessibilityTitle() == "DuoLoom")

        // Light only: the render has a white background, so a white icon would not show.
        let window = try #require(button.window)
        window.appearance = NSAppearance(named: .aqua)
        try WindowSnapshot.save(window, name: "menu-bar-light", backdrop: NSColor(calibratedWhite: 0.92, alpha: 1))
        window.appearance = nil
    }

    @Test("DuoLoom has a Dock icon and a main menu with both windows, one way to close them and no empty menu")
    func dockIconAndMainMenu() async throws {
        // Launch Services must not add a Dock tile before the full-screen windows are created.
        #expect(Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true)
        #expect(NSRunningApplication.current.activationPolicy == .regular)
        let mainMenu = try #require(NSApp.mainMenu)
        func titles(_ name: String) throws -> [String] {
            let menu = try #require(mainMenu.items.first { $0.title == name }?.submenu)
            menu.delegate?.menuNeedsUpdate?(menu)
            return menu.items.filter { !$0.isHidden }.map(\.title)
        }
        #expect(mainMenu.items.filter { !$0.isHidden }.map(\.title) == ["DuoLoom", "File", "Edit", "Window", "Help"])
        #expect(try titles("File") == ["Write in English", "Read in Chinese", "", "Close Window"])
        #expect(try titles("DuoLoom").contains("Hide DuoLoom"))
        #expect(try titles("Edit").contains("Copy Translation"))
    }

    /// `scripts/check-launch.swift` starts the app with this event.
    @Test("Only the launch event of a login item counts as a start at login")
    func loginItemLaunch() {
        func event(_ id: AEEventID, _ reason: OSType?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(
                eventClass: kCoreEventClass, eventID: id, targetDescriptor: nil,
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
            )
            if let reason {
                event.setParam(NSAppleEventDescriptor(enumCode: reason), forKeyword: keyAEPropData)
            }
            return event
        }
        #expect(AppDelegate.isLoginItemLaunch(event(kAEOpenApplication, keyAELaunchedAsLogInItem)))
        #expect(!AppDelegate.isLoginItemLaunch(event(kAEOpenApplication, nil)))
        #expect(!AppDelegate.isLoginItemLaunch(event(kAEOpenApplication, keyAELaunchedAsServiceItem)))
        #expect(!AppDelegate.isLoginItemLaunch(event(kAEReopenApplication, keyAELaunchedAsLogInItem)))
        #expect(!AppDelegate.isLoginItemLaunch(nil))
    }

    @Test("None of the privacy permissions the product must not depend on is granted")
    func noPrivacyPermissions() {
        #expect(!AXIsProcessTrusted())
        #expect(!CGPreflightScreenCaptureAccess())
        #expect(!CGPreflightListenEventAccess())
        #expect(!CGPreflightPostEventAccess())
    }

    @Test("W01: the defaults ⌃⌥A and ⌃⌥S are accepted by the system inside the sandbox", .disabled(if: Live.expectsHotKeyConflict))
    func defaultHotKeysRegister() {
        let hotKeys = Live.coordinator.hotKeys
        #expect(HotKeyAction.compose.defaultCombo.displayString == "⌃⌥A")
        #expect(HotKeyAction.reading.defaultCombo.displayString == "⌃⌥S")
        #expect(hotKeys.combo(for: .compose) == HotKeyAction.compose.defaultCombo)
        #expect(hotKeys.combo(for: .reading) == HotKeyAction.reading.defaultCombo)
        #expect(hotKeys.status(for: .compose) == .registered)
        #expect(hotKeys.status(for: .reading) == .registered)
    }

    /// The way out when another tool needs a default combination for itself. The system
    /// refuses a combination this process already holds, so being able to take a default
    /// again shows it was released. Whether the keys then reach the other tool needs a
    /// physical press.
    @Test("W04: moving the shortcuts elsewhere registers the new combinations and releases the defaults", .disabled(if: Live.expectsHotKeyConflict))
    func rebindReleasesDefaults() {
        func canRegister(_ combo: KeyCombo) -> Bool {
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(
                combo.keyCode, combo.modifiers.rawValue, EventHotKeyID(signature: 0x5445_5354, id: 99),
                GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference
            )
            if let reference { UnregisterEventHotKey(reference) }
            return status == noErr
        }
        let hotKeys = Live.coordinator.hotKeys
        let composeDefault = HotKeyAction.compose.defaultCombo
        let readingDefault = HotKeyAction.reading.defaultCombo
        #expect(!canRegister(composeDefault))
        #expect(!canRegister(readingDefault))

        #expect(hotKeys.rebind(.compose, to: KeyCombo(keyCode: kVK_ANSI_A, modifiers: [.control, .option, .command])) == .success(()))
        #expect(hotKeys.rebind(.reading, to: KeyCombo(keyCode: kVK_ANSI_S, modifiers: [.control, .option, .command])) == .success(()))
        #expect(hotKeys.status(for: .compose) == .registered)
        #expect(hotKeys.status(for: .reading) == .registered)
        #expect(canRegister(composeDefault))
        #expect(canRegister(readingDefault))

        #expect(hotKeys.restoreDefault(.compose) == .success(()))
        #expect(hotKeys.restoreDefault(.reading) == .success(()))
        #expect(!canRegister(composeDefault))
        #expect(!canRegister(readingDefault))
    }

    /// The installed app and the test host share a bundle ID, so `UserDefaults.standard`
    /// holds whatever the user's own DuoLoom saved. It is neither expected to be empty
    /// nor read here beyond a key only this test uses.
    @Test("The test host keeps its settings in a store of its own")
    func isolatedEnvironment() {
        #expect(AppEnvironment.isRunningTests)
        let defaults = Live.coordinator.preferences.defaults
        #expect(defaults !== UserDefaults.standard)

        let key = "tests.isolationProbe"
        defaults.set(true, forKey: key)
        defer { defaults.removeObject(forKey: key) }
        #expect(defaults.bool(forKey: key))
        #expect(UserDefaults.standard.object(forKey: key) == nil)
    }

    @Test("A Debug build that is started by hand does not change the settings of the Release build")
    func debugDefaults() {
        let key = "tests.isolationProbe.debug"
        AppEnvironment.userDefaults.set(true, forKey: key)
        defer { AppEnvironment.userDefaults.removeObject(forKey: key) }
        #expect(AppEnvironment.userDefaults.bool(forKey: key))
        #expect(UserDefaults.standard.object(forKey: key) == nil)
    }
}
