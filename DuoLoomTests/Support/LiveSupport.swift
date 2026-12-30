import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import Testing
@testable import DuoLoom

/// Helpers for tests that drive the real, sandboxed app the test bundle is hosted in.
///
/// These tests show DuoLoom's windows and take keyboard focus, but they use an isolated
/// UserDefaults suite and a private pasteboard (see `AppEnvironment`), so the user's
/// settings and system clipboard are never touched.
enum Live {
    /// The live suite shows windows and takes keyboard focus for seconds at a time, so it
    /// only runs when asked for: `scripts/test-live.sh`, or
    /// `TEST_RUNNER_DUOLOOM_LIVE_TESTS=1 xcodebuild test …`. Keep your hands off the Mac
    /// while it runs: keys typed elsewhere would land in the test windows.
    nonisolated static let isEnabled = ProcessInfo.processInfo.environment["DUOLOOM_LIVE_TESTS"] == "1"

    /// Allows the live suite to switch the system input source to Pinyin when another one
    /// is current: `TEST_RUNNER_DUOLOOM_LIVE_SYSTEM_TESTS=1`.
    nonisolated static let systemTestsEnabled =
        ProcessInfo.processInfo.environment["DUOLOOM_LIVE_SYSTEM_TESTS"] == "1"

    /// Set when a helper process holds the compose shortcut exclusively before the app launches:
    /// `TEST_RUNNER_DUOLOOM_EXPECT_HOTKEY_CONFLICT=1`.
    nonisolated static let expectsHotKeyConflict =
        ProcessInfo.processInfo.environment["DUOLOOM_EXPECT_HOTKEY_CONFLICT"] == "1"

    static var coordinator: AppCoordinator {
        guard let coordinator = AppDelegate.shared?.coordinator else {
            fatalError("The test bundle must be hosted in DuoLoom.app")
        }
        return coordinator
    }

    /// Builds a key event from a Core Graphics keyboard event, so it carries the same
    /// characters and layout data as a real key press. Nothing is posted to the system.
    static func keyEvent(_ keyCode: Int, modifiers: NSEvent.ModifierFlags = [], keyDown: Bool = true) -> NSEvent {
        guard let source = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: keyDown) else {
            fatalError("Could not create a keyboard event")
        }
        source.flags = CGEventFlags(rawValue: UInt64(modifiers.rawValue))
        guard let event = NSEvent(cgEvent: source) else {
            fatalError("Could not convert the keyboard event")
        }
        return event
    }

    /// Delivers a key press through `NSApplication.sendEvent`, the path real key events
    /// take: key equivalents are offered to the key window and the main menu, everything
    /// else goes to the first responder and through the active input method.
    ///
    /// This is an in-process event. It exercises the real responder chain and the real
    /// input method, but not the window server's routing or Carbon hot keys.
    static func press(_ keyCode: Int, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
        guard window.isKeyWindow else {
            Issue.record("\(window.title) is not the key window, so the key was not sent. Was the Mac in use during the test?")
            return
        }
        NSApp.sendEvent(keyEvent(keyCode, modifiers: modifiers))
    }

    // MARK: Mouse and menus

    /// Delivers a left click at `point` (window coordinates, origin at the bottom left)
    /// through `NSApplication.sendEvent`. If the click opens a menu, the call returns
    /// only after that menu has closed.
    static func click(at point: NSPoint, in window: NSWindow) {
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }
        NSApp.sendEvent(mouse(.leftMouseDown))
        NSApp.sendEvent(mouse(.leftMouseUp))
    }

    /// Clicks at `point` and, if a menu opens, runs `whileOpen` while it is tracking, then
    /// waits for the menu to close. Returns whether a menu opened.
    ///
    /// The menu is cancelled after `whileOpen` unless that returns `false`; then it is
    /// expected to close by itself (for example from key events posted to the event
    /// queue) and is cancelled after a second at the latest.
    @discardableResult
    static func openMenu(at point: NSPoint, in window: NSWindow, whileOpen: @escaping (NSMenu) -> Bool) async -> Bool {
        let probe = MenuProbe(whileOpen: whileOpen)
        click(at: point, in: window)
        guard await eventually(timeout: .milliseconds(1500), { probe.didOpen }) else { return false }
        await eventually(timeout: .seconds(4)) { probe.didClose }
        await settle()
        return true
    }

    /// Queues a key press for the event loop that is currently tracking a menu.
    static func postKey(_ keyCode: Int) {
        NSApp.postEvent(keyEvent(keyCode), atStart: false)
    }

    // MARK: Window order

    /// Window numbers of all apps' windows on screen, front to back, as the window server
    /// lists them. Window titles are not read and need no permission.
    static func windowOrder() -> [(number: Int, pid: pid_t)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (list as? [[String: Any]] ?? []).compactMap { info in
            guard let number = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t
            else { return nil }
            return (number, pid)
        }
    }

    /// Whether `window` is in front of `other`, or `nil` if one of them is not on screen.
    /// The window server applies a new order or level a moment after the call that
    /// changed it, so tests wait for the result with `eventually`.
    static func isInFront(_ window: NSWindow, of other: NSWindow) -> Bool? {
        let numbers = windowOrder().map(\.number)
        guard let first = numbers.firstIndex(of: window.windowNumber),
              let second = numbers.firstIndex(of: other.windowNumber)
        else { return nil }
        return first < second
    }

    // MARK: Input method

    static let pinyinInputSourceID = "com.apple.inputmethod.SCIM.ITABC"

    static var currentInputSourceID: String {
        let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        guard let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
        return Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
    }

    /// Whether tests can type through the system Pinyin input method: it is either the
    /// current input source already, or switching to it has been allowed explicitly.
    static var canUsePinyin: Bool {
        currentInputSourceID == pinyinInputSourceID || (systemTestsEnabled && pinyinInputSource() != nil)
    }

    private static func pinyinInputSource() -> TISInputSource? {
        let filter = [kTISPropertyInputSourceID as String: pinyinInputSourceID] as CFDictionary
        let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource]
        return sources?.first
    }

    /// Makes Pinyin the current input source if it is not already. Returns a closure that
    /// puts the previous input source back.
    static func usePinyin() async -> () -> Void {
        guard currentInputSourceID != pinyinInputSourceID else { return {} }
        // The user can change sources between test discovery and the first keystroke.
        guard systemTestsEnabled, let pinyin = pinyinInputSource() else {
            Issue.record("System Pinyin is no longer selected")
            return {}
        }
        let previous = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        guard TISSelectInputSource(pinyin) == noErr else {
            Issue.record("Could not select system Pinyin")
            return {}
        }
        #expect(await eventually { currentInputSourceID == pinyinInputSourceID })
        return { TISSelectInputSource(previous) }
    }

    static let testPasteboardName = NSPasteboard.Name("io.github.hyperlambdax.duoloom.tests")

    /// Brings every window back to a clean, hidden state between tests, with DuoLoom
    /// inactive: the compose panel is then exercised the way a global shortcut finds it.
    static func resetWindows() async {
        let coordinator = coordinator
        let log = activationLog
        coordinator.composeController.dismiss()
        coordinator.readingController.window.close()
        NSApp.windows.first { $0.title == "DuoLoom Settings" }?.close()
        coordinator.clearAllWindows()
        coordinator.composeModel.selectStyle(.natural)
        for pin in [coordinator.composeController.pin, coordinator.readingController.pin] where pin.isPinned {
            pin.toggle()
        }
        for profile in [SampleServices.openAI, SampleServices.deepSeek] where coordinator.services.profile(profile.id) == nil {
            try? await coordinator.services.save(ServiceDraft(editing: profile))
        }
        for mode in TranslationMode.allCases {
            coordinator.services.select(SampleServices.selection[mode]!, for: mode)
        }
        for action in HotKeyAction.allCases where !expectsHotKeyConflict {
            coordinator.hotKeys.restoreDefault(action)
        }
        coordinator.preferences.readingWindowFrame = nil
        coordinator.preferences.defaults.removeObject(forKey: Preferences.Key.composePositions)
        NSPasteboard(name: testPasteboardName).clearContents()

        // Closing a regular window may have scheduled a hand-back of the active status.
        await settle()
        if NSRunningApplication.current.isActive {
            coordinator.activation.yieldForeground()
            await eventually { !NSRunningApplication.current.isActive }
            log.lastDeactivation = ContinuousClock.now
        }
        // The app that gets the active status back finishes activating a little later and
        // can then take key focus, also from a compose panel shown in the meantime (see
        // `summonRightAfterHandBack`). Tests that are not about that race start after it
        // is over.
        if let last = log.lastDeactivation {
            try? await Task.sleep(until: last + handBackSettleTime)
        }
        // Keep each test independent of whether the previous one hid the app. Tests
        // for hand-back hide the app themselves, after setting up their source app.
        if NSApp.isHidden {
            NSApp.unhideWithoutActivation()
            #expect(await eventually { !NSApp.isHidden })
        }
    }

    /// Who is in front, for the message of a failure that can depend on it: a summon waits while
    /// DuoLoom is hidden or handing the foreground back.
    static var foreground: String {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "no app"
        let left = activationLog.lastDeactivation.map { "\(ContinuousClock.now - $0) ago" } ?? "never"
        return "\(front) in front, DuoLoom active: \(NSRunningApplication.current.isActive), "
            + "hidden: \(NSApp.isHidden), last left the front: \(left)"
    }

    static let handBackSettleTime: Duration = .milliseconds(1200)
    static let activationLog = ActivationLog()

    /// Real mouse button presses in the login session so far. A count only; used to tell
    /// whether a person clicked somewhere while a focus test was running.
    static var realMouseDownCount: UInt32 {
        let state = CGEventSourceStateID.combinedSessionState
        return CGEventSource.counterForEventType(state, eventType: .leftMouseDown)
            &+ CGEventSource.counterForEventType(state, eventType: .rightMouseDown)
    }
}

extension ReadingWindowController {
    /// "Write in English" in the title bar, left of the pin and the settings.
    var writeButtonPoint: NSPoint {
        NSPoint(x: window.frame.width - ReadingMetrics.barMargin - 82, y: window.frame.height - 26)
    }

    /// The middle of "Paste & Translate", in the window.
    var pasteButtonPoint: NSPoint {
        let pane = sourceView.enclosingScrollView!.superview!
        let x = pane.bounds.width - ReadingMetrics.barMargin - ReadingMetrics.pasteButtonWidth / 2
        return pane.convert(NSPoint(x: x, y: ReadingMetrics.headerHeight / 2), to: nil)
    }
}

/// Remembers when DuoLoom last stopped being the active app.
final class ActivationLog: NSObject {
    var lastDeactivation: ContinuousClock.Instant?

    override init() {
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(applicationDidDeactivate(_:)),
            name: NSWorkspace.didDeactivateApplicationNotification, object: nil
        )
    }

    @objc private func applicationDidDeactivate(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app == .current else { return }
        lastDeactivation = ContinuousClock.now
    }
}

/// Observes the next menu that starts tracking and runs a block while it is open.
final class MenuProbe: NSObject {
    private let whileOpen: (NSMenu) -> Bool
    private var menu: NSMenu?
    private(set) var didOpen = false
    private(set) var didClose = false

    init(whileOpen: @escaping (NSMenu) -> Bool) {
        self.whileOpen = whileOpen
        super.init()
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(menuDidBeginTracking(_:)),
            name: NSMenu.didBeginTrackingNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(menuDidEndTracking(_:)),
            name: NSMenu.didEndTrackingNotification, object: nil
        )
    }

    @objc private func menuDidBeginTracking(_ notification: Notification) {
        guard menu == nil, let menu = notification.object as? NSMenu else { return }
        self.menu = menu
        didOpen = true
        // Menu tracking runs its own run loop mode, so the callback is scheduled for it.
        perform(#selector(inspect), with: nil, afterDelay: 0.3, inModes: [.eventTracking, .common])
    }

    @objc private func menuDidEndTracking(_ notification: Notification) {
        guard let menu, notification.object as? NSMenu === menu else { return }
        didClose = true
    }

    @objc private func inspect() {
        guard let menu, !didClose else { return }
        if whileOpen(menu) {
            menu.cancelTracking()
        } else {
            perform(#selector(cancel), with: nil, afterDelay: 1, inModes: [.eventTracking, .common])
        }
    }

    @objc private func cancel() {
        guard !didClose else { return }
        menu?.cancelTracking()
    }
}

/// Renders a window's view hierarchy to a PNG inside the sandbox container.
///
/// This is an in-process, off-screen render used to check layout and typography. It is not
/// a screen capture: the window server's blur behind the compose panel and the window
/// shadow are not part of it, so a flat backdrop colour stands in for the desktop.
enum WindowSnapshot {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DuoLoomSnapshots")

    /// Adds a service with a long name, or finds it, and returns its model.
    static func longModel(in services: ServiceStore) async throws -> ModelReference {
        let modelID = "translation-large-2026-12-01-long-context"
        if let profile = services.profiles.first(where: { $0.name == "Internal Gateway" }) {
            return ModelReference(serviceID: profile.id, modelID: modelID)
        }
        var draft = ServiceDraft(type: .custom)
        draft.name = "Internal Gateway"
        draft.setAddress("https://gateway.example.com/v1")
        draft.key = "unused"
        draft.models = [ModelConfiguration(modelID: modelID, name: "Translation Large long context preview")]
        try await services.save(draft)
        return ModelReference(serviceID: draft.id, modelID: modelID)
    }

    /// The minimum in SPEC §2.2 includes the title bar. Check the frame and the long
    /// model-change status before saving, both for the visible and the hidden window.
    static func saveMinimumReading(_ reading: ReadingWindowController, services: ServiceStore) async throws {
        reading.pin.toggle()
        services.select(try await longModel(in: services), for: .reading)
        let window = reading.window
        window.setFrame(NSRect(origin: window.frame.origin, size: window.minSize), display: true)
        try await Task.sleep(for: .milliseconds(200))
        try #require(window.frame.size == NSSize(width: 680, height: 400))
        try #require(reading.pin.isPinned)
        try #require(reading.model.footer.status == .info("Model changed"))
        try save(window, name: "reading-minimum-long-labels")
    }

    /// What is on screen: system glass, the blur and the shadow included. `save` cannot draw
    /// glass and leaves a panel with an accent-coloured glass button blank. Only for a window that
    /// is visible; capturing the process's own windows needs no permission.
    static func captureOnScreen(_ window: NSWindow, name: String) async throws {
        let content = try await SCShareableContent.currentProcess
        let id = CGWindowID(window.windowNumber)
        var found: SCWindow?
        for candidate in content.windows where candidate.windowID == id { found = candidate }
        let target = try #require(found)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(target.frame.width + 80) * 2
        configuration.height = Int(target.frame.height + 80) * 2
        configuration.showsCursor = false
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.ignoreShadowsSingleWindow = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: configuration
        )
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("\(name).png"))
    }

    @discardableResult
    static func save(_ window: NSWindow, name: String, backdrop: NSColor? = nil) throws -> URL {
        guard let view = window.contentView?.superview ?? window.contentView else {
            throw CocoaError(.fileWriteUnknown)
        }
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let bounds = view.bounds
        guard let capture = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        view.cacheDisplay(in: bounds, to: capture)

        let scale = CGFloat(capture.pixelsWide) / bounds.width
        let margin: CGFloat = backdrop == nil ? 0 : 40
        let size = NSSize(width: bounds.width + margin * 2, height: bounds.height + margin * 2)
        guard let canvas = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        canvas.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: canvas) else {
            throw CocoaError(.fileWriteUnknown)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        if let backdrop {
            backdrop.setFill()
            NSRect(origin: .zero, size: size).fill()
        }
        capture.draw(in: NSRect(x: margin, y: margin, width: bounds.width, height: bounds.height))
        NSGraphicsContext.restoreGraphicsState()

        guard let data = canvas.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(name).png")
        try data.write(to: url)
        return url
    }
}
