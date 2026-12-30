import AppKit
import Carbon.HIToolbox
import Testing
@testable import DuoLoom

/// Where the keyboard goes when DuoLoom gives up the foreground (decision D11), checked
/// between probe apps that stand in for the apps the user works in.
///
/// The probes (`scripts/focus-probe.swift`) log their own active and key state; this suite
/// asserts what DuoLoom can see and logs it with the prefix `DUOLOOM-D11`. Run it with
/// `scripts/test-focus-probes.sh`, which starts four probes. Like the other live tests it
/// uses in-process events: no physical key is pressed.
@Suite("Focus hand-back between probe apps (D11)", .serialized, .enabled(if: Live.isEnabled && FocusProbes.pids.count == 4))
struct FocusHandBackProbe {
    private let coordinator = Live.coordinator
    private var compose: ComposePanelController { coordinator.composeController }
    private var reading: ReadingWindowController { coordinator.readingController }
    private var frontmost: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

    init() async {
        await Live.resetWindows()
    }

    /// The panel is summoned, the reading window is opened from it and closed again.
    /// DuoLoom is now the active app with only the panel on screen.
    private func visitReadingWindowFromPanel(_ scenario: String) async {
        coordinator.showCompose()
        note(scenario, "panel summoned")
        coordinator.showReading()
        await eventually { reading.window.isKeyWindow }
        try? await Task.sleep(for: .milliseconds(300))
        NSApp.sendEvent(Live.keyEvent(kVK_ANSI_W, modifiers: .command))
        await eventually { !reading.window.isVisible }
        try? await Task.sleep(for: .milliseconds(300))
        note(scenario, "reading window opened from the panel and closed with ⌘W")
        // The panel takes the keyboard back by itself, no click needed.
        #expect(compose.panel.isKeyWindow)
        #expect(NSRunningApplication.current.isActive)
    }

    private func pressEscape(_ scenario: String) async {
        NSApp.sendEvent(Live.keyEvent(kVK_Escape))
        #expect(!compose.panel.isVisible)
        await watch(scenario, "after Esc", for: .milliseconds(1500))
        #expect(!NSRunningApplication.current.isActive)
        #expect(NSApp.isHidden)
    }

    @Test("Panel, reading window, close it, Esc: the app in front before gets the foreground back")
    func escAfterReading() async {
        let scenario = "esc"
        let probe = await FocusProbes.bringForward("A")
        await visitReadingWindowFromPanel(scenario)
        await pressEscape(scenario)
        #expect(frontmost == probe)

        // The hidden app still shows its panel, without becoming the active app.
        coordinator.showCompose()
        await watch(scenario, "panel summoned while the app is hidden", for: .milliseconds(600))
        #expect(compose.panel.isKeyWindow)
        #expect(compose.panel.occlusionState.contains(.visible))
        #expect(!NSApp.isHidden)
        #expect(!NSRunningApplication.current.isActive)
        #expect(frontmost == probe)
        compose.dismiss()
    }

    /// SPEC §7 clears the return target when the user switches away, so app A must not
    /// come forward here. The foreground goes to the app the user was in last.
    @Test("Summoned from A, the user switches to B and back: after Esc the foreground goes to B, not A")
    func escAfterSwitchingApps() async {
        let scenario = "a-b"
        await FocusProbes.bringForward("A")
        coordinator.showCompose()
        #expect(coordinator.composeModel.sourceApp != nil)
        let other = await FocusProbes.bringForward("B")
        #expect(coordinator.composeModel.sourceApp == nil)
        note(scenario, "panel summoned from A, user switched to B")

        await visitReadingWindowFromPanel(scenario)
        await pressEscape(scenario)
        #expect(frontmost == other)
    }

    @Test("The app in front before has quit meanwhile: the next app in line gets the foreground")
    func escAfterPreviousAppQuit() async {
        let scenario = "quit"
        let bystander = await FocusProbes.bringForward("C")
        await FocusProbes.bringForward("D")
        coordinator.showCompose()
        coordinator.showReading()
        await eventually { reading.window.isKeyWindow }
        await FocusProbes.quit("D")
        note(scenario, "probe D, in front before DuoLoom, has quit")
        NSApp.sendEvent(Live.keyEvent(kVK_ANSI_W, modifiers: .command))
        await eventually { !reading.window.isVisible }
        try? await Task.sleep(for: .milliseconds(300))

        await pressEscape(scenario)
        #expect(frontmost == bystander)
    }

    /// SPEC §2.4 with other apps in front: B is where the panel is summoned from, A is where
    /// the user goes while the translation is still running.
    @Test("The user goes to another app: only pinned windows stay in front of it, none takes the keyboard back, nothing is copied", arguments: [
        (compose: false, reading: false), (true, false), (false, true), (true, true),
    ])
    func pinnedWindowsBesideAnotherApp(_ pinned: (compose: Bool, reading: Bool)) async {
        let scenario = "pin-\(pinned.compose)-\(pinned.reading)"
        let model = coordinator.composeModel
        if pinned.compose { compose.pin.toggle() }
        if pinned.reading { reading.pin.toggle() }
        coordinator.showReading()
        await eventually { reading.window.isKeyWindow }
        await FocusProbes.bringForward("B")

        coordinator.showCompose()
        #expect(model.sourceApp != nil)
        // The panel reaches the screen about 50 ms after the call. Leaving before that puts
        // it in front of the window the user went to; no person is that fast.
        await eventually { Live.windowOrder().contains { $0.number == compose.panel.windowNumber } }
        try? await Task.sleep(for: .milliseconds(300))
        let writes = model.clipboardWriteCount
        compose.sourceView.replaceAllText(with: String(repeating: "先别合并这个 PR。", count: 60), cause: .paste)
        _ = model.performReturn()
        #expect(model.session.isInFlight)

        let other = await FocusProbes.bringForward("A")
        note(scenario, "user went to A with both windows open")
        FocusProbes.log(scenario, "order: \(FocusProbes.order(compose.panel, reading.window)) levels: \(compose.panel.level.rawValue) \(reading.window.level.rawValue)")
        #expect(compose.panel.isVisible)
        #expect(reading.window.isVisible)
        #expect(FocusProbes.isInFront(compose.panel, of: other) == pinned.compose)
        #expect(FocusProbes.isInFront(reading.window, of: other) == pinned.reading)
        #expect(model.sourceApp == nil)

        // The translation finishes while A has the keyboard.
        await eventually(timeout: .seconds(10)) { model.session.phase == .completed }
        #expect(model.session.phase == .completed)
        #expect(model.clipboardWriteCount == writes)
        #expect(frontmost == other)
        #expect(!compose.panel.isKeyWindow)
        #expect(!NSRunningApplication.current.isActive)

        // Going back to the panel brings it to the front and copies nothing afterwards.
        coordinator.showCompose()
        #expect(compose.panel.isKeyWindow)
        await eventually { FocusProbes.isInFront(compose.panel, of: other) }
        #expect(FocusProbes.isInFront(compose.panel, of: other))
        try? await Task.sleep(for: .milliseconds(300))
        #expect(model.clipboardWriteCount == writes)
        #expect(model.footer.action == .copy)
        #expect(frontmost == other)
    }

    /// A click back into the app the panel was summoned from cannot be simulated: that app is in front
    /// all the time and does not take the keyboard when it is activated again. Here the user comes
    /// back to it from another app. The click itself needs a person.
    @Test("I03: after the copy the user goes to other apps and back; the next summon starts a new text that returns there", arguments: [false, true])
    func nextTextAfterLeaving(isPinned: Bool) async throws {
        if isPinned { compose.pin.toggle() }
        let model = coordinator.composeModel
        let probe = await FocusProbes.bringForward("A")
        coordinator.showCompose()
        try #require(await eventually { compose.panel.isKeyWindow })
        #expect(model.sourceApp as? NSRunningApplication == probe)
        compose.sourceView.insertText("先别合并这个 PR，等 CI 通过再说。", replacementRange: NSRange(location: NSNotFound, length: 0))
        _ = model.performReturn()
        try #require(await eventually(timeout: .seconds(6)) { model.hasCurrentReceipt })
        let round = model.round.id, writes = model.clipboardWriteCount

        await FocusProbes.bringForward("B")
        try #require(await eventually { !compose.panel.isKeyWindow && model.sourceApp == nil })
        await FocusProbes.bringForward("A")
        #expect(compose.panel.isVisible)
        #expect(model.round.id == round)

        coordinator.showCompose()
        try #require(await eventually { compose.panel.isKeyWindow })
        #expect(model.round.id != round)
        #expect(model.sourceApp as? NSRunningApplication == probe)
        #expect(compose.sourceView.selectedRange() == NSRange(location: 0, length: compose.sourceView.string.utf16.count))
        compose.sourceView.insertText("好的，谢谢。", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(compose.sourceView.string == "好的，谢谢。")
        _ = model.performReturn()
        try #require(await eventually(timeout: .seconds(6)) { model.hasCurrentReceipt })
        #expect(model.clipboardWriteCount == writes + 1)
        #expect(model.footer.action == .returnToSource)
    }

    /// The panel stays open behind the app it was used for. DuoLoom is in front when the reading window
    /// closes, so the keyboard goes to the panel and not to that app (SPEC §7).
    @Test("I03: the panel left behind another app gets the keyboard when the reading window closes; the shortcut starts a new text there")
    func nextTextAfterReading() async throws {
        let model = coordinator.composeModel
        await FocusProbes.bringForward("A")
        coordinator.showCompose()
        try #require(await eventually { compose.panel.isKeyWindow })
        compose.sourceView.insertText("先别合并这个 PR，等 CI 通过再说。", replacementRange: NSRange(location: NSNotFound, length: 0))
        _ = model.performReturn()
        try #require(await eventually(timeout: .seconds(6)) { model.hasCurrentReceipt })
        let round = model.round.id
        await FocusProbes.bringForward("B")
        coordinator.showReading()
        try #require(await eventually { reading.window.isKeyWindow && frontmost == .current })
        NSApp.sendEvent(Live.keyEvent(kVK_ANSI_W, modifiers: .command))
        try #require(await eventually { !reading.window.isVisible && compose.panel.isKeyWindow })
        try? await Task.sleep(for: .milliseconds(300))

        coordinator.showCompose()
        try #require(await eventually { compose.panel.isKeyWindow })
        #expect(model.round.id != round)
        #expect(model.sourceApp == nil)
        compose.sourceView.insertText("好的，谢谢。", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(compose.sourceView.string == "好的，谢谢。")
    }

    @Test("I04, B13: from the panel to the reading window keeps the return target, and from there to another app clears it")
    func leavingFromTheReadingWindow() async throws {
        let model = coordinator.composeModel
        let probe = await FocusProbes.bringForward("A")
        coordinator.showCompose()
        coordinator.showReading()
        try #require(await eventually { reading.window.isKeyWindow && frontmost == .current })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(model.sourceApp as? NSRunningApplication == probe)
        await FocusProbes.bringForward("B")
        #expect(await eventually { model.sourceApp == nil })
    }

    @Test("Switching apps during a rapid summon leaves the keyboard in the new app")
    func switchDuringHandBack() async {
        let first = await FocusProbes.bringForward("A")
        coordinator.showReading()
        await eventually { reading.window.isKeyWindow && NSRunningApplication.current.isActive }
        reading.window.close()
        await eventually { frontmost == first }
        coordinator.showCompose()
        let second = await FocusProbes.bringForward("B")
        // Also after the longest wait: the summon is dropped, not postponed.
        try? await Task.sleep(for: HandBack.limit)
        note("switch", "B came forward during the summon")
        #expect(frontmost == second)
        #expect(!compose.panel.isKeyWindow)
        #expect(coordinator.composeModel.sourceApp == nil)
    }

    /// A real full-screen Space: the probe puts its own window into full screen. A regular app
    /// that becomes active could pull the user back to the desktop (SPEC §7).
    /// AppKit reports a menu as open and as being on the active Space also when it is on the
    /// desktop behind an app in full screen. Only the window list shows whether it can be seen.
    @Test("R05: menus open where their window is, also over another app in full screen", arguments: [false, true])
    func menus(isFullScreen: Bool) async throws {
        func menuWindows() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.level == .popUpMenu } }
        func check(_ name: String, in window: NSWindow, choose: [Int] = [], open: () -> Void) async {
            var shown = false, moved = false
            let probe = MenuProbe { _ in
                let own = menuWindows()
                shown = own.contains { FocusProbes.isOnScreen($0) && Live.isInFront($0, of: window) == true }
                moved = own.contains { $0.collectionBehavior.contains(.canJoinAllApplications) }
                choose.forEach { Live.postKey($0) }
                return choose.isEmpty
            }
            open()
            #expect(await eventually { probe.didOpen }, "\(name) did not open")
            await eventually(timeout: .seconds(4)) { probe.didClose }
            await settle()
            #expect(shown, "\(name) cannot be seen")
            #expect(moved == isFullScreen, "\(name)")
            #expect(menuWindows().isEmpty, "\(name) stays open")
            #expect(window.isKeyWindow, "\(name) took the keyboard")
        }

        let input = FocusProbes.realInputCount
        await FocusProbes.bringForward("A")
        if isFullScreen { await FocusProbes.setFullScreen("A", true) }
        let spaces = SpaceChanges()

        let panel = compose.panel
        coordinator.showCompose()
        await eventually { panel.isKeyWindow }
        try? await Task.sleep(for: .milliseconds(500))
        let bar = panel.frame.height - ComposeMetrics.topBarHeight / 2
        await check("style menu", in: panel, choose: [kVK_DownArrow, kVK_DownArrow, kVK_Return]) {
            Live.click(at: NSPoint(x: 235, y: bar), in: panel)
        }
        #expect(coordinator.composeModel.style != .natural)
        await check("model menu", in: panel) { Live.click(at: NSPoint(x: 355, y: bar), in: panel) }
        #expect(panel.firstResponder === compose.sourceView)
        compose.dismiss()
        await FocusProbes.bringForward("A")

        coordinator.showReading()
        await eventually { reading.window.isKeyWindow }
        try? await Task.sleep(for: .milliseconds(500))
        await check("model menu of the reading window", in: reading.window) {
            Live.click(at: NSPoint(x: 90, y: ReadingMetrics.bottomBarHeight / 2), in: reading.window)
        }
        await check("context menu", in: reading.window) {
            let view = reading.sourceView
            let point = view.convert(NSPoint(x: 40, y: 20), to: nil)
            guard let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: reading.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ), let menu = view.menu(for: event) else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }
        reading.window.close()
        await FocusProbes.bringForward("A")

        let settings = coordinator.settingsController.window
        coordinator.showSettings(.services)
        await eventually { settings.isKeyWindow }
        try? await Task.sleep(for: .milliseconds(500))
        await check("picker in the settings", in: settings) {
            // The model of "Write in English".
            Live.click(at: NSPoint(x: 511, y: 550), in: settings)
        }
        settings.close()

        #expect(spaces.count == 0)
        #expect(FocusProbes.fillsScreen("A") == isFullScreen)
        #expect(FocusProbes.realInputCount == input, "Physical input during the test")
        if isFullScreen { await FocusProbes.setFullScreen("A", false) }
        await Live.resetWindows()
    }

    /// Moves the pointer, which needs no permission, and puts it back. The window server reports such a
    /// jump as entering the window, not always the first time, and sends no mouse movement. So every
    /// control is entered from outside, and a person still has to try it by hand. AppKit shows a
    /// tooltip once the pointer has rested for about 1.6 s.
    @Test("U03: only the status and the model menu have a tooltip, also over another app in full screen", arguments: [true, false])
    func tooltips(isFullScreen: Bool) async {
        func tooltip() -> NSWindow? {
            NSApp.windows.first { $0 is NSPanel && $0.isVisible && $0.ignoresMouseEvents && !$0.canBecomeKey }
        }
        func move(to point: NSPoint) {
            CGWarpMouseCursorPosition(CGPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y))
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        func isShown(over window: NSWindow) -> Bool { tooltip().map { Live.isInFront($0, of: window) == true } ?? false }
        func hover(at point: NSPoint, in window: NSWindow) async {
            move(to: NSPoint(x: window.frame.midX, y: window.frame.minY - 60))
            try? await Task.sleep(for: .milliseconds(500))
            move(to: window.convertPoint(toScreen: point))
            await eventually(timeout: .milliseconds(2500)) { tooltip() != nil }
        }
        func check(_ name: String, at point: NSPoint, in window: NSWindow) async {
            for _ in 1...3 where tooltip() == nil { await hover(at: point, in: window) }
            #expect(tooltip() != nil, "\(name) has no tooltip")
            #expect(await eventually(timeout: .milliseconds(500)) { isShown(over: window) }, "The tooltip of \(name) cannot be seen")
            #expect((tooltip()?.parent === window) == isFullScreen, "\(name)")
            // AppKit goes on with the same panel when the pointer moves to the next control.
            let panel = tooltip()
            panel?.orderOut(nil)
            panel?.orderFront(nil)
            #expect(await eventually(timeout: .milliseconds(500)) { isShown(over: window) }, "The tooltip after \(name) cannot be seen")
            #expect(window.isKeyWindow, "\(name)")
        }
        func leave(_ window: NSWindow) async {
            move(to: NSPoint(x: window.frame.midX, y: window.frame.minY - 60))
            #expect(await eventually { tooltip() == nil }, "The tooltip stays")
            #expect(window.childWindows?.isEmpty != false)
        }
        func checkNone(_ name: String, at point: NSPoint, in window: NSWindow) async {
            await hover(at: point, in: window)
            #expect(tooltip() == nil, "\(name) has a tooltip")
        }

        let input = FocusProbes.realInputCount, pointer = NSEvent.mouseLocation
        await FocusProbes.bringForward("A")
        if isFullScreen { await FocusProbes.setFullScreen("A", true) }
        let spaces = SpaceChanges()

        let panel = compose.panel
        coordinator.showCompose()
        await eventually { panel.isKeyWindow }
        compose.sourceView.replaceAllText(with: "先别合并这个 PR。", cause: .paste)
        _ = coordinator.composeModel.performReturn()
        #expect(await eventually { coordinator.composeModel.footer.status == .success("Copied") })
        let bar = panel.frame.height - ComposeMetrics.topBarHeight / 2
        let gear = panel.frame.width - ComposeMetrics.horizontalMargin - 15
        await check("status", at: NSPoint(x: ComposeMetrics.horizontalMargin + 30, y: ComposeMetrics.bottomBarHeight / 2), in: panel)
        await leave(panel)
        for (name, x) in [("direction", ComposeMetrics.horizontalMargin + 15), ("style menu", 235), ("pin", gear - 30), ("settings", gear)] {
            await checkNone(name, at: NSPoint(x: x, y: bar), in: panel)
        }
        await check("model menu", at: NSPoint(x: 355, y: bar), in: panel)
        compose.dismiss()
        #expect(await eventually { tooltip() == nil })
        #expect(panel.childWindows?.isEmpty != false)
        await FocusProbes.bringForward("A")

        coordinator.showReading()
        await eventually { reading.window.isKeyWindow }
        await check("model menu of the reading window", at: NSPoint(x: 90, y: ReadingMetrics.bottomBarHeight / 2), in: reading.window)
        await leave(reading.window)
        await checkNone("Paste & Translate", at: reading.pasteButtonPoint, in: reading.window)
        reading.window.close()
        move(to: pointer)
        await FocusProbes.bringForward("A")

        #expect(spaces.count == 0)
        #expect(FocusProbes.realInputCount == input, "Physical input during the test")
        if isFullScreen { await FocusProbes.setFullScreen("A", false) }
        await Live.resetWindows()
    }

    @Test("R05: over an app in full screen every window opens in its Space, and it stays in full screen", arguments: [
        (openOnDesktop: false, pinned: false), (true, false), (false, true),
    ])
    func overFullScreen(_ state: (openOnDesktop: Bool, pinned: Bool)) async {
        let scenario = "fullscreen-\(state.openOnDesktop)-\(state.pinned)"
        if state.pinned { reading.pin.toggle() }
        coordinator.showReading()
        await eventually { reading.window.isKeyWindow }
        if !state.openOnDesktop { reading.window.close() }
        let probe = await FocusProbes.bringForward("A")
        await FocusProbes.setFullScreen("A", true)
        let spaces = SpaceChanges()
        func expectUnchanged(_ window: NSWindow, _ event: String, sourceLocation: SourceLocation = #_sourceLocation) async {
            await eventually { window.isKeyWindow && FocusProbes.isOnScreen(window) }
            // Long enough for the animation to another Space.
            try? await Task.sleep(for: .milliseconds(1200))
            note(scenario, "\(event), Space changes: \(spaces.count)")
            #expect(spaces.count == 0, sourceLocation: sourceLocation)
            #expect(FocusProbes.fillsScreen("A"), sourceLocation: sourceLocation)
            #expect(window.isKeyWindow, sourceLocation: sourceLocation)
            #expect(FocusProbes.isOnScreen(window), sourceLocation: sourceLocation)
            #expect(FocusProbes.isInFront(window, of: probe), sourceLocation: sourceLocation)
        }

        coordinator.showCompose()
        await expectUnchanged(compose.panel, "panel summoned")
        #expect(compose.panel.firstResponder === compose.sourceView)
        #expect(frontmost == probe)
        #expect(coordinator.composeModel.sourceApp != nil)
        compose.dismiss()

        let settings = coordinator.settingsController.window
        for (window, show) in [(reading.window, coordinator.showReading), (settings, { coordinator.showSettings() })] {
            show()
            await expectUnchanged(window, "\(window.title) opened")
            window.close()
            await eventually { frontmost == probe }
            try? await Task.sleep(for: .milliseconds(1200))
            note(scenario, "\(window.title) closed, Space changes: \(spaces.count)")
            #expect(frontmost == probe)
            #expect(spaces.count == 0)
            #expect(FocusProbes.fillsScreen("A"))
        }
        await FocusProbes.setFullScreen("A", false)
    }

    /// Also run this test by itself in a fresh process. Once the input method has
    /// handled a composition, a failure on the first unhide can be hard to reproduce.
    @Test(
        "R05: the first letter after closing the reader starts Pinyin and keeps its candidate panel",
        .enabled("Requires system Pinyin") { await Live.canUsePinyin }
    )
    func firstPinyinAfterHandBack() async throws {
        let restore = await Live.usePinyin()
        defer { restore() }
        let input = FocusProbes.realInputCount
        let probe = await FocusProbes.bringForward("A")
        let window = compose.panel
        let editor = compose.sourceView
        let session = coordinator.composeModel.session
        let requests = session.startedRequestCount
        for delay in [Duration.zero, .milliseconds(420)] {
            coordinator.showReading()
            try #require(await eventually { reading.window.isKeyWindow && NSRunningApplication.current.isActive })
            try await Task.sleep(for: .milliseconds(230))
            Live.press(kVK_ANSI_W, modifiers: .command, in: reading.window)
            try #require(await eventually { NSApp.isHidden && !NSRunningApplication.current.isActive })
            // Exercise a shortcut both during the hand-back and after it has settled.
            try await Task.sleep(for: delay)
            coordinator.showCompose()
            func ready() -> Bool {
                window.isKeyWindow && window.isVisible && window.firstResponder === editor
                    && !NSApp.isHidden && frontmost == probe && FocusProbes.realInputCount == input
                    && Live.currentInputSourceID == Live.pinyinInputSourceID
            }
            try #require(await eventually(timeout: .milliseconds(400)) { ready() })
            await settle()
            let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            for (length, key) in [(1, kVK_ANSI_N), (2, kVK_ANSI_I)] {
                try #require(ready())
                Live.press(key, in: window)
                try await Task.sleep(for: .milliseconds(400))
                try #require(ready() && editor.hasMarkedText() && editor.markedRange().length == length)
                #expect(session.isComposing && session.sourceText.isEmpty)
                #expect(candidatePanel(in: window, editor: editor, excluding: before) != nil)
            }
            Live.press(kVK_Escape, in: window)
            try #require(await eventually { !editor.hasMarkedText() && editor.string.isEmpty })
            #expect(session.startedRequestCount == requests)
            compose.dismiss()
        }
    }

    @Test(
        "R05: system Pinyin shows candidates over another app in full screen, then removes them on Esc and Space",
        .enabled("Requires system Pinyin") { await Live.canUsePinyin }
    )
    func pinyinOverFullScreen() async {
        let restoreInputSource = await Live.usePinyin()
        defer { restoreInputSource() }
        let input = FocusProbes.realInputCount
        await FocusProbes.bringForward("A")
        await FocusProbes.setFullScreen("A", true)
        let spaces = SpaceChanges()

        coordinator.showCompose()
        await checkCandidates("compose", in: compose.panel, editor: compose.sourceView, input: input)
        compose.dismiss()

        if FocusProbes.realInputCount == input {
            await FocusProbes.bringForward("A")
            coordinator.showReading()
            await checkCandidates("reading", in: reading.window, editor: reading.sourceView, input: input)
            reading.window.close()
        }

        #expect(FocusProbes.realInputCount == input, "Physical input during the full-screen test")
        #expect(spaces.count == 0)
        #expect(FocusProbes.fillsScreen("A"))
        await FocusProbes.setFullScreen("A", false)
        await Live.resetWindows()
    }

    private func checkCandidates(_ label: String, in window: NSWindow, editor: NSTextView, input: UInt32) async {
        func ready() -> Bool {
            window.isKeyWindow && window.firstResponder === editor && window.isOnActiveSpace
                && Live.currentInputSourceID == Live.pinyinInputSourceID && FocusProbes.realInputCount == input
        }
        guard await eventually({ ready() }) else {
            Issue.record("\(label) did not get the keyboard with system Pinyin selected")
            return
        }
        await settle()
        // A first key during unhide can produce a short-lived panel. The IME may
        // replace it on the next key without starting a new composition.
        let initial = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        Live.press(kVK_ANSI_N, in: window)
        let first = await eventually {
            editor.hasMarkedText() && candidatePanel(in: window, editor: editor, excluding: initial) != nil
        }
        #expect(first, "\(label) should show the initial candidate")
        try? await Task.sleep(for: .milliseconds(450))
        guard ready(), editor.hasMarkedText() else {
            Issue.record("\(label) lost the first letter during unhide")
            return
        }
        Live.press(kVK_ANSI_I, in: window)
        try? await Task.sleep(for: .milliseconds(450))
        guard ready(), editor.markedRange().length == 2,
              let current = candidatePanel(in: window, editor: editor, excluding: initial) else {
            Issue.record("\(label) did not keep the candidate after the second letter")
            return
        }
        Live.press(kVK_Escape, in: window)
        #expect(await eventually { !editor.hasMarkedText() && !current.isVisible && current.parent == nil })

        // Once activation has settled, both the single- and two-letter candidate
        // panels should stay in front, including across successive compositions.
        for finish in [kVK_Escape, kVK_Space] {
            let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            var seen: [NSPanel] = []
            for (length, key) in [(1, kVK_ANSI_N), (2, kVK_ANSI_I)] {
                guard ready() else {
                    Issue.record("\(label) lost focus or system Pinyin before key \(length)")
                    return
                }
                Live.press(key, in: window)
                let shown = await eventually {
                    editor.hasMarkedText() && editor.markedRange().length == length
                        && candidatePanel(in: window, editor: editor, excluding: before) != nil
                }
                // Catch a panel that appeared on this Space for just one update.
                try? await Task.sleep(for: .milliseconds(400))
                guard shown, ready(), let panel = candidatePanel(in: window, editor: editor, excluding: before) else {
                    Issue.record("\(label) did not keep the candidate panel in front after key \(length)")
                    return
                }
                seen.append(panel)
            }
            Live.press(finish, in: window)
            let removed = await eventually {
                !editor.hasMarkedText() && seen.allSatisfy {
                    !$0.isVisible && $0.parent == nil && !FocusProbes.isOnScreen($0)
                }
            }
            #expect(removed && ready(), "\(label) should retain focus and release the candidate panel")
            let expected = finish == kVK_Escape ? editor.string.isEmpty
                : editor.string.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
            #expect(expected, "\(label) should cancel on Escape and commit a Han character on Space")
            guard removed && expected else { return }
        }
    }

    @Test(
        "R05: a Pinyin panel does not stay attached after switching windows or closing the reader",
        .enabled("Requires system Pinyin") { await Live.canUsePinyin }
    )
    func leavePinyinOverFullScreen() async {
        let restoreInputSource = await Live.usePinyin()
        defer { restoreInputSource() }
        let input = FocusProbes.realInputCount
        await FocusProbes.bringForward("A")
        await FocusProbes.setFullScreen("A", true)
        let spaces = SpaceChanges()

        func begin(in window: NSWindow, editor: NSTextView) async -> NSPanel? {
            guard await eventually({ window.isKeyWindow && window.firstResponder === editor }) else { return nil }
            try? await Task.sleep(for: .milliseconds(400))
            guard FocusProbes.realInputCount == input, Live.currentInputSourceID == Live.pinyinInputSourceID else { return nil }
            let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            Live.press(kVK_ANSI_N, in: window)
            await eventually { candidatePanel(in: window, editor: editor, excluding: before) != nil }
            return candidatePanel(in: window, editor: editor, excluding: before)
        }

        coordinator.showCompose()
        let first = await begin(in: compose.panel, editor: compose.sourceView)
        #expect(first != nil)
        coordinator.showReading()
        if let first { #expect(await eventually { first.parent == nil && !FocusProbes.isOnScreen(first) }) }

        let second = await begin(in: reading.window, editor: reading.sourceView)
        #expect(second != nil)
        reading.window.close()
        if let second { #expect(await eventually { second.parent == nil && !FocusProbes.isOnScreen(second) }) }
        compose.dismiss()
        #expect(spaces.count == 0)
        #expect(FocusProbes.realInputCount == input)
        await FocusProbes.setFullScreen("A", false)
        await Live.resetWindows()
    }

    @Test(
        "R05: switching to the desktop while composing in a pinned panel leaves no candidate window there",
        .enabled("Requires system Pinyin") { await Live.canUsePinyin }
    )
    func leaveFullScreenWhileComposing() async {
        let restoreInputSource = await Live.usePinyin()
        defer { restoreInputSource() }
        let input = FocusProbes.realInputCount
        await FocusProbes.bringForward("A")
        await FocusProbes.setFullScreen("A", true)
        let spaces = SpaceChanges()
        coordinator.showCompose()
        let window = compose.panel
        let editor = compose.sourceView
        await eventually { window.isKeyWindow && window.firstResponder === editor }
        try? await Task.sleep(for: .milliseconds(400))
        let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        if window.isKeyWindow, FocusProbes.realInputCount == input, Live.currentInputSourceID == Live.pinyinInputSourceID {
            Live.press(kVK_ANSI_N, in: window)
            await eventually { candidatePanel(in: window, editor: editor, excluding: before) != nil }
        }
        if let panel = candidatePanel(in: window, editor: editor, excluding: before) {
            compose.pin.toggle()
            #expect(editor.hasMarkedText())
            #expect(spaces.count == 0)
            await FocusProbes.bringForward("B")
            #expect(spaces.count == 1)
            #expect(!window.isKeyWindow)
            #expect(panel.parent == nil && !FocusProbes.isOnScreen(panel))
            await FocusProbes.bringForward("A")
        } else {
            Issue.record("No Pinyin panel to check before switching Spaces")
        }
        compose.dismiss()
        #expect(FocusProbes.realInputCount == input)
        if FocusProbes.fillsScreen("A") { await FocusProbes.setFullScreen("A", false) }
        await Live.resetWindows()
    }

    @Test(
        "R05: the service name field shows Pinyin candidates on the full-screen Space",
        .enabled("Requires system Pinyin") { await Live.canUsePinyin }
    )
    func serviceNamePinyin() async {
        let restore = await Live.usePinyin()
        defer { restore() }
        let input = FocusProbes.realInputCount
        await FocusProbes.bringForward("A")
        await FocusProbes.setFullScreen("A", true)
        let spaces = SpaceChanges()
        let settings = coordinator.settingsController.window
        coordinator.showSettings(.services)
        do {
            try #require(await eventually { settings.isKeyWindow && settings.isOnActiveSpace })
            try await Task.sleep(for: .milliseconds(500))
            try #require(input == FocusProbes.realInputCount)
            // Add Service… next to the title of the list.
            Live.click(at: NSPoint(x: 495, y: 427), in: settings)
            try #require(await eventually { settings.attachedSheet?.isKeyWindow == true })
            let sheet = try #require(settings.attachedSheet)
            try await Task.sleep(for: .milliseconds(400))
            func firstField(in view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable, !(field is NSSecureTextField) {
                    return field
                }
                for child in view.subviews {
                    if let field = firstField(in: child) { return field }
                }
                return nil
            }
            let content = try #require(sheet.contentView)
            let name = try #require(firstField(in: content))
            name.selectText(nil)
            await settle()
            let editor = try #require(name.currentEditor() as? NSTextView)
            try #require(sheet.firstResponder === editor && editor.isFieldEditor)
            for finish in [kVK_Space, kVK_Escape] {
                let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
                for key in [kVK_ANSI_N, kVK_ANSI_I] {
                    try #require(sheet.isKeyWindow && sheet.firstResponder === editor)
                    try #require(input == FocusProbes.realInputCount && Live.currentInputSourceID == Live.pinyinInputSourceID)
                    Live.press(key, in: sheet)
                    try await Task.sleep(for: .milliseconds(400))
                    try #require(candidatePanel(in: sheet, editor: editor, excluding: before) != nil)
                }
                let panel = try #require(candidatePanel(in: sheet, editor: editor, excluding: before))
                Live.press(finish, in: sheet)
                try #require(await eventually { !editor.hasMarkedText() && !panel.isVisible && panel.parent == nil })
                #expect(sheet.isKeyWindow && settings.attachedSheet === sheet)
            }
        } catch is CancellationError {
            Issue.record("Service editor test cancelled")
        } catch {
            // A failed requirement has already recorded the issue. Restore the Space below.
        }
        #expect(input == FocusProbes.realInputCount && spaces.count == 0 && FocusProbes.fillsScreen("A"))
        if let sheet = settings.attachedSheet { settings.endSheet(sheet) }
        settings.close()
        if FocusProbes.fillsScreen("A") { await FocusProbes.setFullScreen("A", false) }
        await Live.resetWindows()
    }

    /// The local panel can be visible to AppKit while absent from the current Space.
    /// Check its position and actual window order without reading any window's contents.
    private func candidatePanel(
        in window: NSWindow, editor: NSTextView, excluding before: Set<ObjectIdentifier>
    ) -> NSPanel? {
        guard editor.hasMarkedText() else { return nil }
        let line = editor.firstRect(forCharacterRange: editor.markedRange(), actualRange: nil)
        let nearby = line.insetBy(dx: 0, dy: -line.height)
        let matches = NSApp.windows.compactMap { $0 as? NSPanel }.filter {
            !before.contains(ObjectIdentifier($0)) && !$0.canBecomeKey && $0.isVisible
                && $0.isOnActiveSpace && $0.frame.intersects(nearby) && Live.isInFront($0, of: window) == true
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// The probe opens the running app, which sends it the event of a click on its Dock icon.
    @Test("Opening the running app from outside: the reading window without a window, otherwise the one used last")
    func openedFromOutside() async {
        let scenario = "open"
        await FocusProbes.bringForward("A")
        FocusProbes.openDuoLoom(from: "A")
        #expect(await eventually(timeout: .seconds(3)) { reading.window.isKeyWindow })
        note(scenario, "opened without a window")
        #expect(NSRunningApplication.current.isActive)
        #expect(!compose.panel.isVisible)

        await FocusProbes.bringForward("B")
        coordinator.showCompose()
        await FocusProbes.bringForward("A")
        FocusProbes.openDuoLoom(from: "A")
        #expect(await eventually(timeout: .seconds(3)) { compose.panel.isKeyWindow })
        note(scenario, "opened with both windows, the panel used last")
        #expect(compose.panel.isKeyWindow)
        #expect(reading.window.isVisible)
    }

    @Test("W04: after another app reopens DuoLoom, Copy still acts on the selected translation")
    func reopenWithTranslationSelected() async throws {
        await FocusProbes.bringForward("A")
        coordinator.showCompose()
        try #require(await eventually { compose.panel.isKeyWindow })
        compose.sourceView.replaceAllText(with: "先别合并这个 PR，等 CI 通过再说。", cause: .paste)
        _ = coordinator.composeModel.performReturn()
        try #require(await eventually(timeout: .seconds(6)) { coordinator.composeModel.session.phase == .completed })
        try #require(compose.outputView.string.hasPrefix("Please"))
        let board = NSPasteboard(name: Live.testPasteboardName)
        let count = board.changeCount
        let round = coordinator.composeModel.round.id
        let selection = NSRange(location: 0, length: 6)
        try #require(compose.panel.makeFirstResponder(compose.outputView))
        compose.outputView.setSelectedRange(selection)
        await FocusProbes.bringForward("B")
        try #require(!compose.panel.isKeyWindow)
        FocusProbes.openDuoLoom(from: "B")
        try #require(await eventually { NSRunningApplication.current.isActive && compose.panel.isKeyWindow })
        await settle()
        #expect(compose.panel.firstResponder === compose.outputView)
        #expect(compose.outputView.selectedRange() == selection)
        #expect(coordinator.composeModel.round.id == round)
        #expect(coordinator.composeModel.sourceApp == nil)
        #expect(board.changeCount == count)
        Live.press(kVK_ANSI_C, modifiers: .command, in: compose.panel)
        #expect(board.string(forType: .string) == "Please")
    }

    @Test("W04: a real reopen raises About alone and opens the reader only after About closes")
    func reopenWithAbout() async throws {
        coordinator.showReading()
        try #require(await eventually { reading.window.isKeyWindow && NSRunningApplication.current.isActive })
        NSApp.orderFrontStandardAboutPanel(nil)
        try #require(await eventually { NSApp.keyWindow != nil && NSApp.keyWindow !== reading.window })
        let about = try #require(NSApp.keyWindow)
        defer { if about.isVisible { about.close() } }
        reading.window.close()
        await settle()
        try #require(about.isKeyWindow && !reading.isOpen)
        await FocusProbes.bringForward("A")
        FocusProbes.openDuoLoom(from: "A")
        try #require(await eventually { NSRunningApplication.current.isActive && about.isKeyWindow })
        await settle()
        #expect(!reading.isOpen)
        #expect(!compose.panel.isVisible)

        about.close()
        await FocusProbes.bringForward("A")
        FocusProbes.openDuoLoom(from: "A")
        #expect(await eventually { reading.window.isKeyWindow })
        #expect(!about.isVisible)
    }

    /// The race found with decision D11: the app that gets the foreground back
    /// can take key focus from a panel summoned right afterwards. Each round closes the
    /// reading window and summons the panel at once. `dwell` is how long the reading
    /// window was open. The first half runs against the app the user left in front.
    @Test("Measurement: how often a panel summoned right after the hand-back keeps the keyboard")
    func resummonRightAfterHandBack() async {
        var results: [String] = []
        for target in ["front", "A"] {
            if target == "A" {
                await FocusProbes.bringForward("A")
            }
            for round in 1...3 {
                for dwell in [0, 300] {
                    let input = FocusProbes.realInputCount
                    coordinator.showReading()
                    await eventually { reading.window.isKeyWindow && NSRunningApplication.current.isActive }
                    try? await Task.sleep(for: .milliseconds(dwell))
                    NSApp.sendEvent(Live.keyEvent(kVK_ANSI_W, modifiers: .command))
                    await eventually { !NSRunningApplication.current.isActive }

                    let clock = ContinuousClock()
                    let start = clock.now
                    coordinator.showCompose()
                    let ready = await eventually(timeout: .milliseconds(400)) {
                        compose.panel.isKeyWindow && compose.panel.firstResponder === compose.sourceView
                    }
                    let delay = clock.now - start
                    var lostAfter: Duration?
                    let observationStart = clock.now
                    while clock.now - observationStart < .milliseconds(1000) {
                        if lostAfter == nil, !compose.panel.isKeyWindow {
                            lostAfter = clock.now - observationStart
                        }
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    let outcome = !ready ? "never ready" :
                        lostAfter.map { "lost after \($0.formatted(.units(allowed: [.milliseconds], width: .narrow)))" } ?? "kept"
                    let realInput = FocusProbes.realInputCount &- input
                    FocusProbes.log("resummon-\(target)", "round \(round) dwell \(dwell) ms: \(outcome)"
                        + " ready in \(delay.formatted(.units(allowed: [.milliseconds], width: .narrow)))"
                        + " | front=\(FocusProbes.name(frontmost)) real key and mouse presses=\(realInput)")
                    if realInput == 0 {
                        results.append(outcome)
                    }
                    compose.dismiss()
                    try? await Task.sleep(for: Live.handBackSettleTime)
                }
            }
        }
        let lost = results.filter { $0 != "kept" }.count
        FocusProbes.log("resummon", "lost the keyboard in \(lost) of \(results.count) undisturbed rounds")
        #expect(!results.isEmpty)
        #expect(lost == 0)
    }

    // MARK: Logging

    private var state: String {
        let workspace = NSWorkspace.shared
        return "front=\(FocusProbes.name(workspace.frontmostApplication))"
            + " menuBar=\(FocusProbes.name(workspace.menuBarOwningApplication))"
            + " selfActive=\(NSRunningApplication.current.isActive) hidden=\(NSApp.isHidden)"
            + " keyWindow=\(NSApp.keyWindow?.title ?? "none")"
            + " panel(visible=\(compose.panel.isVisible) key=\(compose.panel.isKeyWindow))"
            + " reading(visible=\(reading.window.isVisible))"
    }

    private func note(_ scenario: String, _ event: String) {
        FocusProbes.log(scenario, "\(event) | \(state)")
    }

    /// Logs the state now and again whenever it changes during `duration`.
    private func watch(_ scenario: String, _ event: String, for duration: Duration) async {
        var last = state
        FocusProbes.log(scenario, "\(event) | \(last)")
        let clock = ContinuousClock()
        let start = clock.now
        while clock.now - start < duration {
            try? await Task.sleep(for: .milliseconds(10))
            let current = state
            if current != last {
                last = current
                FocusProbes.log(scenario, "  +\((clock.now - start).formatted(.units(allowed: [.milliseconds], width: .narrow))) | \(current)")
            }
        }
    }
}

/// The probe apps started by `scripts/test-focus-probes.sh`, in the order A, B, C, D.
enum FocusProbes {
    nonisolated static let pids: [pid_t] = (ProcessInfo.processInfo.environment["DUOLOOM_FOCUS_PROBE_PIDS"] ?? "")
        .split(separator: ",").compactMap { pid_t($0) }

    private static let labels = ["A", "B", "C", "D"]
    private static let notificationPrefix = "io.github.hyperlambdax.duoloom.focus-probe."

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    static func name(_ app: NSRunningApplication?) -> String {
        guard let app else { return "none" }
        if app == .current { return "DuoLoom" }
        if let index = pids.firstIndex(of: app.processIdentifier) { return "Probe" + labels[index] }
        return app.localizedName ?? "pid \(app.processIdentifier)"
    }

    static func log(_ scenario: String, _ message: String) {
        print("DUOLOOM-D11 \(formatter.string(from: Date())) [\(scenario)] \(message)")
    }

    private static func app(_ label: String) -> NSRunningApplication? {
        NSRunningApplication(processIdentifier: pids[labels.firstIndex(of: label) ?? 0])
    }

    private static func post(_ command: String, to label: String) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(notificationPrefix + command + "." + label),
            object: nil, userInfo: nil, deliverImmediately: true
        )
    }

    /// Asks a probe to come to the front, as if the user had switched to that app, and
    /// waits until its activation has settled.
    @discardableResult
    static func bringForward(_ label: String) async -> NSRunningApplication? {
        let probe = app(label)
        post("activate", to: label)
        let arrived = await eventually(timeout: .seconds(3)) {
            NSWorkspace.shared.frontmostApplication == probe
        }
        #expect(arrived, "probe \(label) did not come forward")
        try? await Task.sleep(for: Live.handBackSettleTime)
        return probe
    }

    /// The windows of DuoLoom and the probes, front to back.
    static func order(_ panel: NSWindow, _ reading: NSWindow) -> String {
        Live.windowOrder().compactMap { window in
            if window.number == panel.windowNumber { return "panel" }
            if window.number == reading.windowNumber { return "reading" }
            return pids.firstIndex(of: window.pid).map { "Probe" + labels[$0] }
        }.joined(separator: " ")
    }

    /// Whether a DuoLoom window is in front of the probe's window.
    static func isInFront(_ window: NSWindow, of probe: NSRunningApplication?) -> Bool {
        let order = Live.windowOrder()
        guard let own = order.firstIndex(where: { $0.number == window.windowNumber }),
              let other = order.firstIndex(where: { $0.pid == probe?.processIdentifier })
        else {
            Issue.record("a window is not on screen")
            return false
        }
        return own < other
    }

    /// Whether the window is on screen in the Space that is shown now.
    static func isOnScreen(_ window: NSWindow) -> Bool {
        Live.windowOrder().contains { $0.number == window.windowNumber }
    }

    /// Whether a window of the probe has the size of a screen, as only one in full screen has.
    static func fillsScreen(_ label: String) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (list as? [[String: Any]] ?? []).contains { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == app(label)?.processIdentifier,
                  let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
            else { return false }
            return NSScreen.screens.contains { $0.frame.width == bounds.width && bounds.height >= $0.visibleFrame.height }
        }
    }

    /// Asks a probe to put its window into full screen, or back, and waits for the animation.
    static func setFullScreen(_ label: String, _ isOn: Bool) async {
        post("fullscreen", to: label)
        #expect(await eventually(timeout: .seconds(6)) { fillsScreen(label) == isOn })
        try? await Task.sleep(for: .seconds(2))
        #expect(fillsScreen(label) == isOn)
    }

    static func openDuoLoom(from label: String) {
        post("open", to: label)
    }

    /// Asks a probe to quit, as if the user had quit that app, and waits until it is gone.
    static func quit(_ label: String) async {
        let probe = app(label)
        post("quit", to: label)
        await eventually(timeout: .seconds(3)) { probe?.isTerminated ?? true }
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// Real key and mouse button presses in the login session so far. A count only.
    static var realInputCount: UInt32 {
        let state = CGEventSourceStateID.combinedSessionState
        return CGEventSource.counterForEventType(state, eventType: .keyDown)
            &+ CGEventSource.counterForEventType(state, eventType: .leftMouseDown)
            &+ CGEventSource.counterForEventType(state, eventType: .rightMouseDown)
    }
}

/// Counts how often another Space is shown.
private final class SpaceChanges: NSObject {
    private(set) var count = 0

    override init() {
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(activeSpaceDidChange), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
    }

    @objc private func activeSpaceDidChange() {
        count += 1
    }
}
