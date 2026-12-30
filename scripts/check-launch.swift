// Checks what DuoLoom shows when it is opened (SPEC §7, "Dock 与启动"):
//
//   swift scripts/check-launch.swift build/DerivedData/Build/Products/Release/DuoLoom.app
//
// It launches the real app four ways and looks at the windows on screen and the app in
// front: as a login item, opened again while it is running (the event a click on the Dock
// icon sends), and opened by the user with a service and without one. Quit DuoLoom first. It
// takes the foreground for about 15 seconds and needs no permission. Nothing is typed, copied
// or translated. At least one service has to be set up; the run without one only pretends.
import AppKit

let bundleID = "io.github.hyperlambdax.duoloom"
guard CommandLine.arguments.count == 2 else {
    print("usage: swift scripts/check-launch.swift path/to/DuoLoom.app")
    exit(2)
}
let url = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
guard let bundle = Bundle(url: url), bundle.bundleIdentifier == bundleID,
      bundle.executableURL?.lastPathComponent == "DuoLoom" else {
    print("Expected a DuoLoom app bundle.")
    exit(2)
}

var failures = 0
@MainActor
func check(_ passed: Bool, _ what: String) {
    print(passed ? "PASS " : "FAIL ", what)
    if !passed { failures += 1 }
}

func matchesTarget(_ app: NSRunningApplication) -> Bool {
    app.bundleIdentifier == bundleID && app.bundleURL?.resolvingSymlinksInPath().path == url.path
}

func open(asLoginItem: Bool = false, withoutServices: Bool = false, reopening existing: NSRunningApplication? = nil) async throws -> NSRunningApplication {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.allowsRunningApplicationSubstitution = false
    if let existing {
        guard matchesTarget(existing), kill(existing.processIdentifier, 0) == 0 else {
            print("The test instance is gone. Refusing to open a different instance.")
            exit(2)
        }
    } else {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains(where: { kill($0.processIdentifier, 0) == 0 }) else {
            print("DuoLoom is running. Quit it first.")
            exit(2)
        }
        // Never adopt a user's instance that launched between the check and the open.
        configuration.createsNewApplicationInstance = true
        // Override only the argument domain of the new process, leaving saved preferences alone.
        configuration.arguments = ["-reading.isPinned", asLoginItem ? "NO" : "YES"]
            + (withoutServices ? ["-services.profiles", "<>"] : [])
    }
    if asLoginItem {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)), forKeyword: AEKeyword(keyAEPropData))
        configuration.appleEvent = event
    }
    let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    guard matchesTarget(app), existing == nil || app == existing else {
        print("Unexpected application instance. Refusing to terminate it.")
        exit(2)
    }
    try await Task.sleep(for: .seconds(2))
    return app
}

/// Both regular and pinned windows count. The menu bar icon is on another level.
/// Identify the reader by its minimum frame size (ReadingMetrics) and the settings by their width
/// (SettingsView) without reading titles.
@MainActor
func checkWindows(of app: NSRunningApplication, readerAt expected: NSWindow.Level?, isSettings: Bool = false) {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] else {
        check(false, "could not list windows")
        return
    }
    let levels = [NSWindow.Level.normal.rawValue, NSWindow.Level.floating.rawValue]
    let windows = list.filter { info in
        guard info[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
              let level = info[kCGWindowLayer as String] as? Int else { return false }
        return levels.contains(level)
    }
    guard let expected else {
        check(windows.isEmpty, "no window appears (\(windows.count))")
        return
    }
    check(windows.count == 1, "exactly one window appears (\(windows.count))")
    guard let window = windows.first else { return }
    let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
    if isSettings {
        check(bounds?.width == 580, "it has the width of the settings (\(bounds?.width ?? 0))")
    } else {
        check(bounds.map { $0.width >= 680 && $0.height >= 400 } == true, "it has reading-window dimensions")
    }
    check(window[kCGWindowLayer as String] as? Int == expected.rawValue, "it is on level \(expected.rawValue)")
}

func isInFront(_ app: NSRunningApplication) -> Bool {
    NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
}

@MainActor
func quit(_ app: NSRunningApplication) async throws {
    guard matchesTarget(app), NSRunningApplication(processIdentifier: app.processIdentifier) == app else {
        print("The test instance changed. Refusing to terminate it.")
        exit(2)
    }
    app.terminate()
    // `isTerminated` needs a run loop, which a script does not have.
    func isRunning() -> Bool { kill(app.processIdentifier, 0) == 0 }
    for _ in 0..<50 where isRunning() { try await Task.sleep(for: .milliseconds(100)) }
    check(!isRunning(), "it quits")
}

check(bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true,
      "the Dock icon is deferred until the app creates its full-screen auxiliary windows")
print("Started as a login item")
let loginApp = try await open(asLoginItem: true)
check(loginApp.activationPolicy == .regular, "it is an app with a Dock icon")
checkWindows(of: loginApp, readerAt: nil)
check(!isInFront(loginApp), "it does not stay in front (\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"))")

print("Opened again while it is running")
_ = try await open(reopening: loginApp)
checkWindows(of: loginApp, readerAt: .normal)
check(isInFront(loginApp), "it is in front")
_ = try await open(reopening: loginApp)
checkWindows(of: loginApp, readerAt: .normal)
try await quit(loginApp)

print("Opened by the user with Keep on Top")
let app = try await open()
check(app.activationPolicy == .regular, "it is an app with a Dock icon")
checkWindows(of: app, readerAt: .floating)
check(isInFront(app), "it is in front")
try await quit(app)

print("Opened by the user without a service")
let newApp = try await open(withoutServices: true)
checkWindows(of: newApp, readerAt: .floating, isSettings: true)
check(isInFront(newApp), "it is in front")
try await quit(newApp)

print(failures == 0 ? "All checks passed." : "\(failures) checks failed.")
exit(failures == 0 ? 0 : 1)
