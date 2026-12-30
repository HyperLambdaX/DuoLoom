import AppKit

/// Makes tooltips visible over another app in full screen, where AppKit opens them on the ordinary
/// desktop like the menus (`FullScreenMenus`). Ordering a tooltip again does not bring it across. As a
/// child of its window it shares that window's Space.
///
/// A tooltip that is on screen is left alone, so nothing changes on the desktop.
final class FullScreenTooltips: NSObject {
    /// A tooltip on the desktop is on screen well before this.
    private static let grace: TimeInterval = 0.05

    /// AppKit shows all tooltips in one panel. Adding a child changes its level and behaviour.
    private var moved: (panel: NSWindow, level: NSWindow.Level, behavior: NSWindow.CollectionBehavior)?

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didUpdate), name: NSWindow.didUpdateNotification, object: nil)
        center.addObserver(
            self, selector: #selector(didChangeOcclusion), name: NSWindow.didChangeOcclusionStateNotification, object: nil
        )
    }

    /// AppKit updates the panel just before it orders it in. The panel is above the menus and
    /// ignores the mouse, as no other window of DuoLoom does.
    @objc private func didUpdate(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow, !panel.isVisible, panel.ignoresMouseEvents else { return }
        if panel === moved?.panel { putBack() }
        guard panel.level.rawValue > NSWindow.Level.popUpMenu.rawValue else { return }
        perform(#selector(bringAcross), with: panel, afterDelay: Self.grace, inModes: [.common])
    }

    /// The pointer can have left the window again by now. AppKit may still go on with this panel for
    /// the next control without hiding it, so it is brought across all the same.
    @objc private func bringAcross(_ panel: NSWindow) {
        let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        guard moved == nil, panel.isVisible, !FullScreenMenus.windowsOnScreen().contains(panel.windowNumber),
              let window = NSApp.window(withWindowNumber: number) ?? NSApp.keyWindow else { return }
        moved = (panel, panel.level, panel.collectionBehavior)
        window.addChildWindow(panel, ordered: .above)
    }

    @objc private func didChangeOcclusion(_ notification: Notification) {
        guard let panel = moved?.panel, notification.object as? NSWindow === panel, !panel.isVisible else { return }
        putBack()
    }

    /// AppKit uses the panel again for the next tooltip, which can be on the desktop.
    private func putBack() {
        guard let moved else { return }
        self.moved = nil
        moved.panel.parent?.removeChildWindow(moved.panel)
        moved.panel.level = moved.level
        moved.panel.collectionBehavior = moved.behavior
    }
}
