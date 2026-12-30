// Shows which app is in front and whether this window gets the keyboard.
//
// Used to see where keyboard focus goes after a DuoLoom window closes (decision D11):
//
//   swift scripts/focus-probe.swift        # a window titled "Focus Probe A"
//   swift scripts/focus-probe.swift B      # a second one, for "summon from A, switch to B"
//
// Click into the field at the top, then use DuoLoom. The log lists, with timestamps,
// every change of the frontmost app, of this app's active state and of this window's key
// state, and counts the key presses that reach the field. The keys themselves are not
// recorded. The same lines go to standard output.
import AppKit

let arguments = CommandLine.arguments.dropFirst()
let label = arguments.first { !$0.hasPrefix("--") } ?? "A"
/// Automation only: show the window without taking the keyboard from the app in front.
let startsInBackground = arguments.contains("--background")
let notificationPrefix = "io.github.hyperlambdax.duoloom.focus-probe."

final class ProbeField: NSTextView {
    var onKey: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        onKey()
        super.keyDown(with: event)
    }
}

final class Probe: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    private let field = ProbeField(frame: NSRect(x: 12, y: 300, width: 496, height: 48))
    private let logView = NSTextView(frame: NSRect(x: 0, y: 0, width: 496, height: 276))
    private let formatter = DateFormatter()
    private var keyCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        formatter.dateFormat = "HH:mm:ss.SSS"
        window.title = "Focus Probe \(label)"
        window.delegate = self
        window.isReleasedWhenClosed = false

        field.font = .systemFont(ofSize: 20)
        field.isRichText = false
        field.autoresizingMask = [.width, .minYMargin]
        field.onKey = { [weak self] in self?.keyArrived() }

        logView.isEditable = false
        logView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.autoresizingMask = [.width]
        let scrollView = NSScrollView(frame: NSRect(x: 12, y: 12, width: 496, height: 276))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.autoresizingMask = [.width, .height]
        scrollView.documentView = logView

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 360))
        content.addSubview(field)
        content.addSubview(scrollView)
        window.contentView = content
        window.setFrameTopLeftPoint(NSPoint(x: label == "A" ? 80 : 640, y: 460))

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(frontmostChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(
            self, selector: #selector(comeForward), name: Notification.Name(notificationPrefix + "activate." + label),
            object: nil, suspensionBehavior: .deliverImmediately
        )
        distributed.addObserver(
            self, selector: #selector(toggleFullScreen), name: Notification.Name(notificationPrefix + "fullscreen." + label),
            object: nil, suspensionBehavior: .deliverImmediately
        )
        distributed.addObserver(
            self, selector: #selector(openDuoLoom), name: Notification.Name(notificationPrefix + "open." + label),
            object: nil, suspensionBehavior: .deliverImmediately
        )
        distributed.addObserver(
            self, selector: #selector(quit), name: Notification.Name(notificationPrefix + "quit." + label),
            object: nil, suspensionBehavior: .deliverImmediately
        )

        log("started, pid \(ProcessInfo.processInfo.processIdentifier)")
        if startsInBackground {
            window.makeFirstResponder(field)
            window.orderFrontRegardless()
        } else {
            comeForward()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidBecomeActive(_ notification: Notification) {
        log("this app is active")
    }

    func applicationDidResignActive(_ notification: Notification) {
        log("this app is no longer active")
    }

    func windowDidBecomeKey(_ notification: Notification) {
        log("this window has the keyboard (key window, field focused: \(window.firstResponder === field))")
    }

    func windowDidResignKey(_ notification: Notification) {
        log("this window lost the keyboard")
    }

    @objc private func frontmostChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        log("frontmost app → \(app?.localizedName ?? "unknown") (pid \(app?.processIdentifier ?? 0))")
    }

    /// Automation only: a test asks the probe to take the place of the app in front.
    @objc private func comeForward() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
    }

    /// Automation only: this app's window gets a Space of its own, or gives it up.
    @objc private func toggleFullScreen() {
        window.toggleFullScreen(nil)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        log("this window is in full screen")
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        log("this window has left full screen")
    }

    /// Automation only: opens DuoLoom while it is running, which sends it the same event as a
    /// click on its Dock icon.
    @objc private func openDuoLoom() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.hyperlambdax.duoloom")
        guard let url = running.first?.bundleURL else { return log("DuoLoom is not running") }
        log("opening DuoLoom")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func keyArrived() {
        keyCount += 1
        log("key press #\(keyCount) reached this window")
    }

    private func log(_ message: String) {
        let line = "\(formatter.string(from: Date()))  \(label)  \(message)"
        print(line)
        fflush(stdout)
        logView.textStorage?.append(NSAttributedString(string: line + "\n", attributes: [
            .font: logView.font ?? .monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ]))
        logView.scrollToEndOfDocument(nil)
    }
}

let app = NSApplication.shared
let probe = Probe()
app.delegate = probe
app.setActivationPolicy(.regular)
app.run()
