import AppKit

/// The only gateway the app uses for the system clipboard (SPEC §6).
///
/// Reading `changeCount` never reads clipboard content. Content is read only for an
/// explicit paste command and is counted so tests can prove nothing else reads it.
protocol PasteboardClient: AnyObject {
    var changeCount: Int { get }
    var contentReadCount: Int { get }
    /// The change count after DuoLoom itself last wrote, or `nil` before that. If it is still the
    /// current one, nobody else has copied anything since.
    var ownChangeCount: Int? { get }
    /// A window of DuoLoom has just copied or cut a selection.
    func recordOwnWrite()
    /// Reads plain text for a paste the user just asked for.
    func readString() -> String?
    /// Writes plain text only and returns the change count of this write, or `nil` when the
    /// system rejects it. A failed write can still have cleared the clipboard.
    func writeString(_ string: String) -> Int?
}

final class SystemPasteboard: NSObject, PasteboardClient {
    private let pasteboard: NSPasteboard
    private var countBeforeCommand: Int?
    private lazy var pasteCommandReader = PasteCommandReader()
    private(set) var contentReadCount = 0
    private(set) var ownChangeCount: Int?
    /// A menu Copy or Cut actually wrote, even in a window without our text views.
    var onMenuWrite: () -> Void = {}

    init(_ pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuWillSend(_:)), name: NSMenu.willSendActionNotification, object: nil)
        center.addObserver(self, selector: #selector(menuDidSend(_:)), name: NSMenu.didSendActionNotification, object: nil)
    }

    // The fields of the settings are SwiftUI's own and report nothing. ⌘C, ⌘X and the menus all send
    // the commands of a menu item, so they are recognised there, in any window. Without a selection
    // nothing is written, and the clipboard still holds what another app copied.
    @objc private func menuWillSend(_ notification: Notification) {
        let action = (notification.userInfo?["MenuItem"] as? NSMenuItem)?.action
        let copies = action == #selector(NSText.copy(_:)) || action == #selector(NSText.cut(_:))
        countBeforeCommand = copies ? pasteboard.changeCount : nil
    }

    @objc private func menuDidSend(_ notification: Notification) {
        guard let before = countBeforeCommand else { return }
        countBeforeCommand = nil
        guard before != pasteboard.changeCount else { return }
        recordOwnWrite()
        onMenuWrite()
    }

    var changeCount: Int { pasteboard.changeCount }

    func recordOwnWrite() {
        ownChangeCount = pasteboard.changeCount
    }

    func readString() -> String? {
        contentReadCount += 1
        guard pasteboard === NSPasteboard.general else {
            return pasteboard.string(forType: .string)
        }
        return pasteCommandReader.read()
    }

    /// The count comes from taking ownership of the pasteboard, not from reading it later.
    /// If another app writes in between, its count is never mistaken for this write.
    func writeString(_ string: String) -> Int? {
        let changeCount = pasteboard.clearContents()
        ownChangeCount = changeCount
        return pasteboard.setString(string, forType: .string) ? changeCount : nil
    }
}

/// Reads the general pasteboard by sending AppKit's own paste command to a hidden text
/// view instead of calling `NSPasteboard` directly.
///
/// Since macOS 15.4 the system may ask the user before an app reads the general
/// pasteboard programmatically, while access that is "user originated and paste related"
/// is always allowed. "Paste & Translate" is such a request, so it goes through the same
/// `paste` action as ⌘V. The text is handed back immediately and never kept here.
private final class PasteCommandReader {
    private let textView: NSTextView = {
        let view = NSTextView(usingTextLayoutManager: false)
        view.isRichText = false
        view.allowsUndo = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        return view
    }()

    func read() -> String? {
        textView.string = ""
        NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: textView, from: nil)
        let text = textView.string
        textView.string = ""
        return text.isEmpty ? nil : text
    }
}
