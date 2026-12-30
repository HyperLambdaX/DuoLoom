import AppKit

/// With a Dock icon, AppKit can put the local Pinyin panel on the ordinary desktop
/// while the editor is over another app's full-screen Space. A child shares the
/// editor's Space without taking focus. Never change a panel already on this Space.
final class PinyinCandidatePanel: NSObject {
    private static let pinyin = "com.apple.inputmethod.SCIM.ITABC"
    private weak var editor: NSTextView?
    private weak var host: NSWindow?
    private weak var panel: NSPanel?
    private var originalLevel: NSWindow.Level = .normal
    private var originalBehavior: NSWindow.CollectionBehavior = []
    private let existing: Set<ObjectIdentifier>
    private var observer: CFRunLoopObserver?
    private(set) var leftEditor = false

    func isTracking(_ editor: NSTextView) -> Bool {
        observer != nil && self.editor === editor
    }

    init?(editor: NSTextView) {
        guard let host = editor.window, host.isKeyWindow, host.firstResponder === editor,
              editor.inputContext?.selectedKeyboardInputSource == Self.pinyin else { return nil }
        self.editor = editor
        self.host = host
        existing = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        super.init()

        // The input method can deliver its panel after keyDown returns. Inspect our
        // windows when AppKit finishes processing events, without scheduling wakeups.
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0
        ) { [weak self] observer, _ in
            MainActor.assumeIsolated {
                guard let self else { CFRunLoopObserverInvalidate(observer); return }
                self.findPanel()
            }
        }
        self.observer = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            center.addObserver(self, selector: #selector(didLeave), name: name, object: host)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didLeave), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
    }

    private func findPanel() {
        guard let host, let editor, host.isKeyWindow, host.isOnActiveSpace,
              editor.window === host, host.firstResponder === editor, editor.hasMarkedText(),
              let context = editor.inputContext, context === NSTextInputContext.current,
              context.selectedKeyboardInputSource == Self.pinyin else { stop(); return }

        // AppKit can withdraw a panel and supply a different one for the next
        // keystroke without ending the composition. Follow the replacement only.
        if let panel {
            if panel.parent === host && panel.isVisible { return }
            detach()
        }

        // System Pinyin uses the Dock window level for the local panel on this OS.
        // It has no public identifier. Require a unique new, non-focusable panel
        // adjacent to the start of the marked line. Leave ambiguous cases alone.
        let panels = NSApp.windows.compactMap { $0 as? NSPanel }.filter {
            !existing.contains(ObjectIdentifier($0)) && $0.isVisible && $0.parent == nil
                && !$0.canBecomeKey && !$0.canBecomeMain && !$0.styleMask.contains(.titled)
                && $0.level.rawValue == Int(CGWindowLevelForKey(.dockWindow))
                && $0.collectionBehavior.isEmpty
        }
        guard !panels.isEmpty else { return }
        let line = editor.firstRect(forCharacterRange: editor.markedRange(), actualRange: nil)
        let matches = panels.filter { Self.isAdjacent($0.frame, to: line) }
        guard let candidate = matches.first else { return }
        guard matches.count == 1, !candidate.isOnActiveSpace else { stop(); return }

        originalLevel = candidate.level
        originalBehavior = candidate.collectionBehavior
        panel = candidate
        host.addChildWindow(candidate, ordered: .above)
    }

    static func isAdjacent(_ frame: NSRect, to line: NSRect) -> Bool {
        guard line.height > 0, frame.minX <= line.minX, line.minX <= frame.maxX else { return false }
        let gap = max(frame.minY - line.maxY, line.minY - frame.maxY)
        return (0...line.height).contains(gap)
    }

    @objc private func didLeave(_ notification: Notification) {
        leftEditor = true
        stop()
    }

    func stop() {
        if let observer { CFRunLoopObserverInvalidate(observer) }
        observer = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        detach()
    }

    private func detach() {
        guard let panel else { return }
        self.panel = nil
        if let host, panel.parent === host {
            // Simply detaching can leave the panel showing on the ordinary desktop.
            if panel.isVisible { panel.orderOut(nil) }
            if panel.parent === host { host.removeChildWindow(panel) }
        }
        guard panel.parent == nil else { return }
        // Adding a child changes both properties. AppKit may reuse this panel.
        panel.level = originalLevel
        panel.collectionBehavior = originalBehavior
    }
}
