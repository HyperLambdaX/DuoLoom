import AppKit

/// Makes menus visible over another app in full screen.
///
/// With a Dock icon, AppKit opens every menu on the ordinary desktop, also when its window is on
/// another app's full-screen Space. The menu then tracks the mouse and the keyboard, but nobody can
/// see it. AppKit treats the panel of system Pinyin the same way (`PinyinCandidatePanel`).
///
/// A menu that is on screen is left alone, so nothing changes on the desktop.
final class FullScreenMenus: NSObject {
    /// A menu on the desktop is on screen well before this. Nothing in AppKit tells whether
    /// the current Space belongs to another app's full-screen window.
    private static let grace: TimeInterval = 0.05

    private var menu: NSMenu?
    private var observer: CFRunLoopObserver?
    private var known: Set<ObjectIdentifier> = []
    private var pending: [NSWindow] = []

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didBeginTracking), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(didEndTracking), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    /// The windows of a menu and of its submenus appear while it is being tracked. They are
    /// looked for whenever AppKit has finished processing events, without scheduling wakeups.
    @objc private func didBeginTracking(_ notification: Notification) {
        guard menu == nil, let menu = notification.object as? NSMenu else { return }
        self.menu = menu
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0
        ) { [weak self] observer, _ in
            MainActor.assumeIsolated {
                guard let self else { CFRunLoopObserverInvalidate(observer); return }
                self.findWindows()
            }
        }
        self.observer = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    @objc private func didEndTracking(_ notification: Notification) {
        guard notification.object as? NSMenu === menu else { return }
        if let observer { CFRunLoopObserverInvalidate(observer) }
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        observer = nil
        menu = nil
        known = []
        pending = []
    }

    private func findWindows() {
        let new = NSApp.windows.filter {
            $0.isVisible && $0.level == .popUpMenu && !known.contains(ObjectIdentifier($0))
        }
        guard !new.isEmpty else { return }
        known.formUnion(new.map(ObjectIdentifier.init))
        pending += new
        perform(#selector(bringAcross), with: nil, afterDelay: Self.grace, inModes: [.common, .eventTracking])
    }

    @objc private func bringAcross() {
        let windows = pending.filter(\.isVisible)
        pending = []
        // `isOnActiveSpace` is true for a menu that nobody can see. Since macOS 26 a menu consists
        // of two windows, and only the one with the glass is ever on screen.
        let shown = Self.windowsOnScreen()
        guard !windows.isEmpty, !windows.contains(where: { shown.contains($0.windowNumber) }) else { return }
        for window in windows {
            window.collectionBehavior.insert(.canJoinAllApplications)
            window.orderFrontRegardless()
        }
    }

    /// The numbers of the windows in the Space that is shown now. This needs no permission.
    static func windowsOnScreen() -> Set<Int> {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return Set((list as? [[String: Any]] ?? []).compactMap { $0[kCGWindowNumber as String] as? Int })
    }
}
