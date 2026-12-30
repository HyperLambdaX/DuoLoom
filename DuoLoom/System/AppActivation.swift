import AppKit

/// Brings DuoLoom's regular windows (reading, settings) to the front and gives the
/// foreground up again when DuoLoom's last window goes away.
///
/// The compose panel is a non-activating panel and never makes DuoLoom the active app, but
/// the reading and settings windows do, and macOS leaves an app active after its last window
/// closed: no window is key and typing goes nowhere.
final class AppActivation: NSObject {
    /// Closing a window while hidden does not give the next one the keyboard. Keep
    /// the order ourselves, without retaining system windows such as About.
    private struct WindowReference {
        weak var window: NSWindow?
    }
    private var history: [WindowReference] = []
    var recentWindows: [NSWindow] { history.compactMap(\.window) }

    private var handBack: HandBack?
    private var pendingPanel: Task<Void, Never>?

    override init() {
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(applicationDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: nil
        )
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard var window = notification.object as? NSWindow else { return }
        while let parent = window.sheetParent { window = parent }
        // Ignore menus, popovers and other transient windows.
        guard window is ComposePanel || window.styleMask.contains([.titled, .closable]) else { return }
        history.removeAll { $0.window == nil || $0.window === window }
        history.insert(WindowReference(window: window), at: 0)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        history.removeAll { $0.window == nil || $0.window === window }
    }

    private func cancelPendingPanel() {
        pendingPanel?.cancel()
        pendingPanel = nil
    }

    /// Finish unhiding before making the panel key. Activating a text input context
    /// in the middle of unhide can commit the first Pinyin letter or dismiss its
    /// candidate panel. Unhide and the foreground hand-back can proceed together.
    ///
    /// A newer summon, a regular window, a click (also in another window of the same app)
    /// or a switch to another app supersedes a waiting summon.
    func showPanelWhenReady(_ show: @escaping @MainActor () -> Void) {
        cancelPendingPanel()
        let hidden = NSApp.isHidden
        if hidden { NSApp.unhideWithoutActivation() }
        guard isHandingBack || hidden else {
            handBack = nil
            show()
            return
        }
        let clicks = Self.mouseDownCount
        let origin = isHandingBack ? nil : NSWorkspace.shared.frontmostApplication
        let deadline = ContinuousClock.now + HandBack.limit
        pendingPanel = Task { [weak self] in
            while !Task.isCancelled, ContinuousClock.now < deadline,
                  self?.isHandingBack == true || NSApp.isHidden {
                try? await Task.sleep(for: .milliseconds(5), tolerance: .milliseconds(1))
            }
            guard let self, !Task.isCancelled else { return }
            pendingPanel = nil
            handBack = nil
            guard clicks == Self.mouseDownCount else { return }
            if let origin, origin != NSWorkspace.shared.frontmostApplication { return }
            show()
        }
    }

    private var isHandingBack: Bool {
        handBack.map { ContinuousClock.now < $0.ready } ?? false
    }

    @objc private func applicationDidActivate(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app != .current, handBack?.appDidActivate(app.processIdentifier, at: .now) == true
        else { return }
        cancelPendingPanel()
    }

    /// Counts only. No event tap, event contents or keyboard monitoring.
    private static var mouseDownCount: UInt32 {
        let state = CGEventSourceStateID.combinedSessionState
        return CGEventSource.counterForEventType(state, eventType: .leftMouseDown)
            &+ CGEventSource.counterForEventType(state, eventType: .rightMouseDown)
            &+ CGEventSource.counterForEventType(state, eventType: .otherMouseDown)
    }

    /// Activates DuoLoom and makes `window` key, in response to a shortcut, a menu
    /// command or a button. Activating also unhides the app after `yieldForeground()`.
    func bringForward(_ window: NSWindow) {
        cancelPendingPanel()
        handBack = nil
        (LegacyActivation() as ForcedActivation).activateRegardless()
        window.makeKeyAndOrderFront(nil)
    }

    /// Call when a regular window is closing. If DuoLoom is active and none of its
    /// windows is left on screen, it gives up the foreground.
    func regularWindowWillClose(_ closing: NSWindow) {
        Task { @MainActor [weak self] in
            // Both regular windows are reused. A new summon may already have reopened this one.
            // If the panel has given up the foreground since, a second time would drop a new summon.
            guard let self, NSApp.isActive, !isHandingBack, !closing.isVisible,
                  !Self.hasVisibleWindow(otherThan: closing)
            else { return }
            yieldForeground()
        }
    }

    /// Call after the compose panel was hidden. If DuoLoom is active and none of its
    /// windows is left on screen, it gives up the foreground. DuoLoom can be active here
    /// because the user visited the reading or settings window from the panel.
    ///
    /// The system-wide state is checked on purpose: `NSApp.isActive` is also true while
    /// the non-activating panel is key and another app is in front.
    func composePanelDidHide(_ panel: NSWindow) {
        guard NSRunningApplication.current.isActive, !Self.hasVisibleWindow(otherThan: panel) else { return }
        yieldForeground()
    }

    /// Hides the app, so the system makes the next app in line active, as it does when
    /// any app is hidden or quits. With no window on screen nothing else changes.
    ///
    /// DuoLoom does not pick that app and activates nothing itself. Activating a specific
    /// app is reserved for Return with a valid copy receipt and a valid source (SPEC
    /// §4.2). Measured: the keyboard goes to the app that was in front before DuoLoom,
    /// which is the one the user switched to last and not necessarily the one the panel
    /// was summoned from; if that app has quit, to the next one. The app stays hidden
    /// until one of its windows is shown again.
    func yieldForeground() {
        cancelPendingPanel()
        handBack = HandBack(start: .now)
        NSApp.hide(nil)
    }

    private static func hasVisibleWindow(otherThan closing: NSWindow) -> Bool {
        NSApp.windows.contains { window in
            window !== closing && window.isVisible
                && (window.styleMask.contains(.titled) || window is ComposePanel)
        }
    }
}

private protocol ForcedActivation {
    func activateRegardless()
}

/// `NSApplication.activate()` is a cooperative request on macOS 14 and later. Called
/// while DuoLoom was in the background it was ignored on macOS 27.2.1: the window
/// appeared but never became key. That was measured from the test host without a real
/// key press; whether the request succeeds after a real global shortcut press could not
/// be tested. The older call activated every time, so it is used on purpose. Routing it
/// through a protocol witness keeps this single deprecated use from producing a build
/// warning.
private struct LegacyActivation: ForcedActivation {
    @available(macOS, deprecated: 14.0)
    func activateRegardless() {
        NSApp.activate(ignoringOtherApps: true)
    }
}
