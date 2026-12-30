import AppKit
import SwiftUI

/// Owns the single settings window. Its content is created on first use and kept afterwards.
final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    let recorder: ShortcutRecorder

    private unowned let coordinator: AppCoordinator
    let navigation = SettingsNavigation()
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    /// Shown and not closed since. `isVisible` is also false while the app is hidden.
    private(set) var isOpen = false
    private var sheetCandidatePanel: PinyinCandidatePanel?
    private let tabs = NSToolbarItemGroup(
        itemIdentifier: NSToolbarItem.Identifier("Tabs"), titles: SettingsTab.allCases.map(\.title), selectionMode: .selectOne,
        labels: SettingsTab.allCases.map(\.title), target: nil, action: nil
    )

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        recorder = ShortcutRecorder(hotKeys: coordinator.hotKeys)
        super.init()
        window.title = "DuoLoom Settings"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        // The tabs take the place of the title, which the window menu and VoiceOver still use.
        window.titleVisibility = .hidden
        tabs.target = self
        tabs.action = #selector(tabWasChosen)
        tabs.controlRepresentation = .expanded
        let toolbar = NSToolbar(identifier: "Settings")
        toolbar.delegate = self
        toolbar.centeredItemIdentifiers = [tabs.itemIdentifier]
        window.useUnifiedTitlebar(toolbar, color: .settingsBackground)
        followTab()
    }

    // MARK: Tabs

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [tabs.itemIdentifier] }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [tabs.itemIdentifier] }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        itemIdentifier == tabs.itemIdentifier ? tabs : nil
    }

    @objc private func tabWasChosen() {
        navigation.tab = SettingsTab.allCases[tabs.selectedIndex]
    }

    /// The other windows can ask for a tab too.
    private func followTab() {
        withObservationTracking {
            tabs.selectedIndex = SettingsTab.allCases.firstIndex(of: navigation.tab) ?? 0
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTab() }
        }
    }

    // MARK: Window

    /// A pinned DuoLoom window must not cover the settings the user is working in, so the
    /// window floats while it has the keyboard (SPEC §2.4).
    func windowDidBecomeKey(_ notification: Notification) {
        window.level = .floating
    }

    func windowDidResignKey(_ notification: Notification) {
        window.level = .normal
        recorder.stopListening()
    }

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        stopWatchingSheet()
        recorder.settingsWillClose()
        coordinator.activation.regularWindowWillClose(window)
    }

    // SwiftUI owns the service sheet's field editor. Observe editing there instead of
    // replacing that editor. A second composition in the same field moves the selection
    // without beginning another editing session.
    func windowWillBeginSheet(_ notification: Notification) {
        for name in [NSText.didBeginEditingNotification, NSTextView.didChangeSelectionNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(sheetEditorChanged), name: name, object: nil
            )
        }
    }

    @objc private func sheetEditorChanged(_ notification: Notification) {
        guard let editor = notification.object as? NSTextView, editor.isFieldEditor,
              let sheet = window.attachedSheet, editor.window === sheet, sheet.firstResponder === editor,
              let field = editor.delegate as? NSTextField, !(field is NSSecureTextField) else { return }
        if sheetCandidatePanel?.isTracking(editor) == true { return }
        sheetCandidatePanel?.stop()
        sheetCandidatePanel = PinyinCandidatePanel(editor: editor)
    }

    func windowDidEndSheet(_ notification: Notification) {
        stopWatchingSheet()
    }

    private func stopWatchingSheet() {
        NotificationCenter.default.removeObserver(self, name: NSText.didBeginEditingNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: nil)
        sheetCandidatePanel?.stop()
        sheetCandidatePanel = nil
    }

    var isVisible: Bool {
        window.isVisible
    }

    /// `tab` stays as it was when none is given.
    func show(_ tab: SettingsTab? = nil) {
        if let tab { navigation.tab = tab }
        if !isOpen { navigation.services.windowWillOpen(hasServices: !coordinator.services.profiles.isEmpty) }
        if window.contentViewController == nil {
            let hosting = NSHostingController(rootView: SettingsView(
                coordinator: coordinator, recorder: recorder, navigation: navigation
            ))
            hosting.sizingOptions = [.preferredContentSize]
            window.contentViewController = hosting
        }
        if !isOpen {
            window.center()
        }
        isOpen = true
        window.level = .floating
        coordinator.activation.bringForward(window)
    }
}
