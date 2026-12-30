import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import DuoLoom

/// Drives the real app the tests are hosted in: sandboxed, ad-hoc signed, with its real
/// windows, responder chain, main menu and Carbon hot key registrations.
///
/// Keys are delivered in-process through `NSApplication.sendEvent`, so they pass through
/// the real key-equivalent handling and the real input method. What these tests cannot do
/// is press physical keys: delivery of the global shortcuts by the window server, the
/// candidate window, full-screen Spaces and multiple displays still need a person at the Mac.
@Suite("Live app in the sandbox", .serialized, .enabled(if: Live.isEnabled))
struct LiveAppTests {
    private let coordinator = Live.coordinator
    private let noRange = NSRange(location: NSNotFound, length: 0)
    private let draft = "先别合并这个 PR，等 CI 通过再说。"
    private let translation = "Please wait for CI to pass before merging this PR."
    private let backdrop = NSColor(calibratedRed: 0.66, green: 0.68, blue: 0.82, alpha: 1)

    private var compose: ComposePanelController { coordinator.composeController }
    private var reading: ReadingWindowController { coordinator.readingController }
    private var composeModel: ComposeModel { coordinator.composeModel }
    private var readingModel: ReadingModel { coordinator.readingModel }
    private var testPasteboard: NSPasteboard { NSPasteboard(name: Live.testPasteboardName) }
    private var draftRange: NSRange { NSRange(location: 0, length: (draft as NSString).length) }

    init() async {
        await Live.resetWindows()
    }

    /// Opens the compose panel, enters the sample draft and waits for the mock translation.
    private func translateDraftInCompose() async {
        coordinator.showCompose()
        // Let AppKit attach the input method before the first edit. In a cold host,
        // inserting a draft in the summon turn can bypass Pinyin even after translation.
        await settle()
        submit(draft)
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
    }

    /// Types a draft into the compose panel and submits it.
    private func submit(_ text: String) {
        compose.sourceView.insertText(text, replacementRange: noRange)
        #expect(!composeModel.performReturn().collapses)
    }

    /// The window has the keyboard up to 20 ms before the system has DuoLoom in front. No person
    /// goes on that fast.
    private func showReading() async {
        coordinator.showReading()
        await eventually {
            reading.window.isKeyWindow && NSWorkspace.shared.frontmostApplication == .current && !NSApp.isHidden
        }
    }

    // MARK: W01

    @Test("W01: the compose panel opens ready to type without activating DuoLoom, is reused, and opening reads and sends nothing")
    func composeOpens() async {
        let panel = compose.panel
        let frontmost = NSWorkspace.shared.frontmostApplication
        let requests = composeModel.session.startedRequestCount
        let reads = coordinator.pasteboard.contentReadCount
        let writes = composeModel.clipboardWriteCount
        let generalCount = NSPasteboard.general.changeCount
        #expect(!panel.isVisible)
        #expect(frontmost != .current, "another app must be in front, as when a global shortcut is pressed")

        coordinator.showCompose()
        #expect(panel.isVisible)
        #expect(panel.isKeyWindow)
        #expect(panel.firstResponder === compose.sourceView)
        #expect(composeModel.round.isOpen)
        // The panel takes key focus only. The other app stays frontmost and keeps the menu bar.
        #expect(!NSRunningApplication.current.isActive)
        #expect(NSWorkspace.shared.frontmostApplication == frontmost)
        #expect(NSWorkspace.shared.menuBarOwningApplication == frontmost)

        // The first key after opening lands in the draft: committed by a keyboard layout,
        // or as marked text when an input method is active.
        Live.press(kVK_ANSI_N, in: panel)
        #expect(compose.sourceView.string == "n")
        if compose.sourceView.hasMarkedText() {
            Live.press(kVK_Escape, in: panel)
            await eventually { !compose.sourceView.hasMarkedText() }
            #expect(panel.isVisible)
        }
        compose.clearContent()

        compose.sourceView.insertText("abc", replacementRange: noRange)
        compose.sourceView.setSelectedRange(NSRange(location: 1, length: 1))
        coordinator.showCompose()
        coordinator.showCompose()
        // AppKit can keep the panels that other tests had on the screen.
        #expect(NSApp.windows.filter { $0 is ComposePanel && $0.isVisible } == [panel])
        #expect(panel.isKeyWindow)
        #expect(compose.sourceView.string == "abc")
        #expect(compose.sourceView.selectedRange() == NSRange(location: 1, length: 1))

        #expect(composeModel.session.startedRequestCount == requests)
        #expect(coordinator.pasteboard.contentReadCount == reads)
        #expect(composeModel.clipboardWriteCount == writes)
        #expect(NSPasteboard.general.changeCount == generalCount)
    }

    @Test("W01: the reading window opens ready to type or paste, is reused, and opening reads and sends nothing")
    func readingOpens() async {
        let window = reading.window
        let requests = readingModel.session.startedRequestCount
        let reads = coordinator.pasteboard.contentReadCount
        #expect(!window.isVisible)

        await showReading()
        #expect(window.isVisible)
        #expect(window.isKeyWindow)
        #expect(NSRunningApplication.current.isActive)
        #expect(window.firstResponder === reading.sourceView)
        #expect(window.title == "Side-by-Side Translation")
        #expect(window.frame.size == ReadingMetrics.defaultSize)
        #expect(window.minSize == ReadingMetrics.minimumSize)
        #expect(window.styleMask.contains(.resizable))

        reading.sourceView.insertText("Hello", replacementRange: noRange)
        reading.sourceView.setSelectedRange(NSRange(location: 1, length: 2))
        coordinator.showReading()
        #expect(NSApp.windows.filter { $0 is ReadingWindow }.count == 1)
        #expect(reading.sourceView.selectedRange() == NSRange(location: 1, length: 2))

        readingModel.performEscape()
        #expect(readingModel.session.startedRequestCount == requests)
        #expect(coordinator.pasteboard.contentReadCount == reads)
    }

    @Test("Summoning the compose panel stays fast (30 runs after warm-up)")
    func summonLatency() {
        let clock = ContinuousClock()
        var samples: [Duration] = []
        for index in 0..<32 {
            let before = Live.foreground
            let start = clock.now
            coordinator.showCompose()
            let ready = compose.panel.isKeyWindow && compose.panel.firstResponder === compose.sourceView
            let elapsed = clock.now - start
            #expect(ready, "round \(index), before the summon: \(before)")
            compose.dismiss()
            if index >= 2 { samples.append(elapsed) }
        }
        samples.sort()
        let p95 = samples[Int(Double(samples.count - 1) * 0.95)]
        print("DUOLOOM-MEASURE summon-to-ready in-process: median=\(samples[samples.count / 2]) p95=\(p95) max=\(samples.last!)")
        #expect(p95 < .milliseconds(200))
    }

    // MARK: W02

    @Test("W02: after the copy, Return hides the panel, keeps the draft and hands back to the source app")
    func copyThenReturn() async throws {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let expectedSource = frontmost == .current ? nil : frontmost
        let generalCount = NSPasteboard.general.changeCount
        let writesBefore = composeModel.clipboardWriteCount
        #expect(expectedSource != nil, "another app must be in front for this test")

        coordinator.showCompose()
        #expect(compose.panel.isKeyWindow)
        #expect(composeModel.sourceApp as? NSRunningApplication == expectedSource)
        let requests = composeModel.session.startedRequestCount
        compose.sourceView.insertText(draft, replacementRange: noRange)
        try? await Task.sleep(for: .milliseconds(700))
        #expect(composeModel.session.phase == .ready)
        #expect(composeModel.session.startedRequestCount == requests)
        try WindowSnapshot.save(compose.panel, name: "compose-ready", backdrop: backdrop)
        Live.press(kVK_Return, in: compose.panel)
        #expect(composeModel.session.startedRequestCount == requests + 1)

        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        #expect(compose.panel.isKeyWindow, "the panel lost key status while translating; was the Mac in use?")
        #expect(compose.outputView.string == translation)
        #expect(composeModel.footer.status == .success("Copied"))
        #expect(composeModel.footer.action == (expectedSource == nil ? .collapse : .returnToSource))
        #expect(testPasteboard.string(forType: .string) == translation)
        #expect(composeModel.clipboardWriteCount == writesBefore + 1)
        try WindowSnapshot.save(compose.panel, name: "compose-copied", backdrop: backdrop)

        Live.press(kVK_Return, in: compose.panel)
        #expect(!compose.panel.isVisible)
        #expect(!composeModel.round.isOpen)
        #expect(composeModel.sourceApp == nil)
        #expect(compose.sourceView.string == draft)
        if let expectedSource {
            await eventually { NSWorkspace.shared.frontmostApplication == expectedSource }
            #expect(NSWorkspace.shared.frontmostApplication == expectedSource)
            #expect(!NSRunningApplication.current.isActive)
        }

        // The app never pastes: the clipboard holds the translation for the user's own ⌘V.
        #expect(testPasteboard.string(forType: .string) == translation)
        #expect(NSPasteboard.general.changeCount == generalCount)

        // Summoning again restores the draft, selects it and starts a new round.
        coordinator.showCompose()
        #expect(compose.sourceView.string == draft)
        #expect(compose.sourceView.selectedRange() == draftRange)
        #expect(composeModel.round.isOpen)
        #expect(composeModel.receipt == nil)
        #expect(composeModel.clipboardWriteCount == writesBefore + 1)
    }

    @Test("Esc and ⌘W close the compose panel, end the round and keep the draft")
    func composeCloseKeys() async {
        await translateDraftInCompose()
        Live.press(kVK_Escape, in: compose.panel)
        #expect(!compose.panel.isVisible)
        #expect(!composeModel.round.isOpen)
        #expect(compose.sourceView.string == draft)

        coordinator.showCompose()
        Live.press(kVK_ANSI_W, modifiers: .command, in: compose.panel)
        #expect(!compose.panel.isVisible)
        #expect(compose.sourceView.string == draft)
    }

    @Test("Standard editing shortcuts reach the draft while DuoLoom is not the active app")
    func editingShortcuts() {
        coordinator.showCompose()
        let view = compose.sourceView
        #expect(!NSRunningApplication.current.isActive)
        view.insertText("草稿", replacementRange: noRange)

        Live.press(kVK_ANSI_Z, modifiers: .command, in: compose.panel)
        #expect(view.string.isEmpty)
        Live.press(kVK_ANSI_Z, modifiers: [.command, .shift], in: compose.panel)
        #expect(view.string == "草稿")

        Live.press(kVK_ANSI_A, modifiers: .command, in: compose.panel)
        #expect(view.selectedRange() == NSRange(location: 0, length: 2))

        // ⌘A then ⌫ clears this window and keeps the round with its return target.
        let round = composeModel.round.id, source = composeModel.sourceApp
        Live.press(kVK_Delete, in: compose.panel)
        #expect(view.string.isEmpty)
        #expect(composeModel.round.id == round)
        #expect(composeModel.sourceApp === source)

        view.insertText("第一行", replacementRange: noRange)
        Live.press(kVK_Return, modifiers: .shift, in: compose.panel)
        #expect(view.string == "第一行\n")
        #expect(compose.panel.isVisible)
    }

    @Test("⇧⌘C copies the complete translation from either window")
    func copyTranslationShortcut() async {
        await translateDraftInCompose()
        testPasteboard.clearContents()
        #expect(!composeModel.hasCurrentReceipt)

        Live.press(kVK_ANSI_C, modifiers: [.command, .shift], in: compose.panel)
        #expect(testPasteboard.string(forType: .string) == translation)
        #expect(composeModel.hasCurrentReceipt)

        await showReading()
        reading.sourceView.replaceAllText(with: "Run `swift test` only after CI passes.", cause: .paste)
        await eventually(timeout: .seconds(6)) { readingModel.session.phase == .completed }
        #expect(testPasteboard.string(forType: .string) == translation)
        Live.press(kVK_ANSI_C, modifiers: [.command, .shift], in: reading.window)
        #expect(testPasteboard.string(forType: .string) == "只有在 CI 通过之后才运行 `swift test`。")
    }

    // MARK: R01 and input method handling

    /// Keep the keys back-to-back. Plain "ni" looks identical but would turn the next
    /// Escape or Return into a window command instead of an input method command.
    private func replaceSelectionWithPinyin() async throws {
        let view = compose.sourceView
        Live.press(kVK_ANSI_A, modifiers: .command, in: compose.panel)
        try #require(view.selectedRange().length == view.string.utf16.count && !view.string.isEmpty)
        Live.press(kVK_ANSI_N, in: compose.panel)
        let first = view.markedRange()
        Live.press(kVK_ANSI_I, in: compose.panel)
        try #require(first == NSRange(location: 0, length: 1))
        try #require(await eventually {
            view.markedRange() == NSRange(location: 0, length: 2) && view.string == "ni"
        })
    }

    @Test(
        "R01 (system Pinyin, in-process keys): select all, start composing, Esc — nothing is lost, sent or written",
        .enabled { await Live.canUsePinyin }
    )
    func composeCancelWithPinyin() async throws {
        let restoreInputSource = await Live.usePinyin()
        defer { restoreInputSource() }
        await translateDraftInCompose()
        let view = compose.sourceView
        let requests = composeModel.session.startedRequestCount
        let writes = composeModel.clipboardWriteCount
        let generalCount = NSPasteboard.general.changeCount
        #expect(composeModel.footer.status == .success("Copied"))
        let typography = NSAttributedString(attributedString: view.textStorage!)
        let panelHeight = compose.panel.frame.height
        #expect((typography.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == ComposeMetrics.sourceFontSize)

        try #require(view.string == draft)
        try await replaceSelectionWithPinyin()
        // The temporary text is not a clear: the result stays and nothing can be triggered.
        #expect(composeModel.session.isComposing)
        #expect(compose.outputView.string == translation)
        #expect(!composeModel.footer.isActionEnabled)
        // The style cannot be changed while composing: the menu does not even open.
        let menuOpened = await Live.openMenu(at: styleMenuPoint, in: compose.panel) { _ in true }
        #expect(!menuOpened)
        composeModel.selectStyle(.formal)
        #expect(composeModel.style == .natural)
        try #require(view.hasMarkedText())

        Live.press(kVK_Escape, in: compose.panel)
        try #require(await eventually { !view.hasMarkedText() })
        #expect(compose.panel.isVisible)
        #expect(composeModel.round.isOpen)
        #expect(view.string == draft)
        #expect(view.selectedRange() == draftRange)
        // The draft comes back in its own font, so the panel has the height it had.
        #expect(view.textStorage!.isEqual(to: typography))
        #expect(compose.panel.frame.height == panelHeight)
        #expect(!composeModel.session.isComposing)
        #expect(compose.outputView.string == translation)
        #expect(composeModel.footer.status == .success("Copied"))

        try? await Task.sleep(for: .milliseconds(800))
        #expect(composeModel.session.phase == .completed)
        #expect(composeModel.session.startedRequestCount == requests)
        #expect(composeModel.clipboardWriteCount == writes)
        #expect(NSPasteboard.general.changeCount == generalCount)
        #expect(compose.panel.isVisible)
    }

    @Test(
        "With system Pinyin, Return and Space during composition only commit text and never act as window commands",
        .enabled { await Live.canUsePinyin }
    )
    func compositionKeysWithPinyin() async throws {
        let restoreInputSource = await Live.usePinyin()
        defer { restoreInputSource() }
        await translateDraftInCompose()
        let view = compose.sourceView
        #expect(composeModel.hasCurrentReceipt)

        // With a valid copy receipt a Return that reached the app would hide the panel.
        try await replaceSelectionWithPinyin()
        Live.press(kVK_Return, in: compose.panel)
        try #require(await eventually { !view.hasMarkedText() })
        #expect(compose.panel.isVisible)
        #expect(composeModel.round.isOpen)
        #expect(view.string == "ni")
        #expect(composeModel.footer.status == .info("No Chinese text detected"))
        #expect(compose.outputView.string.isEmpty)

        // Space picks a candidate: the committed Chinese text waits for a Return of its own.
        let requests = composeModel.session.startedRequestCount
        try await replaceSelectionWithPinyin()
        #expect(composeModel.session.startedRequestCount == requests)
        Live.press(kVK_Space, in: compose.panel)
        try #require(await eventually { !view.hasMarkedText() })
        #expect(compose.panel.isVisible)
        #expect(ComposeGate.evaluate(view.string) == .translatable)
        #expect(composeModel.session.phase == .ready)
        #expect(composeModel.session.startedRequestCount == requests)
        await settle()
        Live.press(kVK_Return, in: compose.panel)
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        #expect(composeModel.session.startedRequestCount == requests + 1)
    }

    // MARK: R04

    @Test("R04: Esc in the reading window handles one layer per press and never closes it")
    func readingEscape() async {
        await showReading()
        let window = reading.window
        let view = reading.sourceView
        let writes = testPasteboard.changeCount
        let requests = readingModel.session.startedRequestCount

        // Idle.
        Live.press(kVK_Escape, in: window)
        #expect(window.isVisible)
        #expect(readingModel.session.phase == .empty)

        // Composing: Esc only cancels the composition.
        if Live.canUsePinyin {
            let restoreInputSource = await Live.usePinyin()
            Live.press(kVK_ANSI_N, in: window)
            await eventually { view.hasMarkedText() }
            #expect(view.hasMarkedText())
            Live.press(kVK_Escape, in: window)
            await eventually { !view.hasMarkedText() }
            restoreInputSource()
            #expect(view.string.isEmpty)
            #expect(window.isVisible)
            #expect(readingModel.session.phase == .empty)
        }

        // Waiting for the pause after an edit: Esc cancels the pending translation.
        view.insertText("The fix looks good.", replacementRange: noRange)
        #expect(readingModel.session.phase == .debouncing)
        Live.press(kVK_Escape, in: window)
        #expect(readingModel.session.phase == .stale(.interrupted))
        try? await Task.sleep(for: .milliseconds(700))
        #expect(readingModel.session.startedRequestCount == requests)
        #expect(window.isVisible)

        // Generating: ⌘Return starts, Esc stops.
        Live.press(kVK_Return, modifiers: .command, in: window)
        #expect(readingModel.session.startedRequestCount == requests + 1)
        await eventually(timeout: .seconds(3)) { readingModel.session.phase == .streaming }
        Live.press(kVK_Escape, in: window)
        #expect(readingModel.session.phase == .stopped)
        #expect(window.isVisible)

        // Idle again, with a stopped result: nothing happens.
        Live.press(kVK_Escape, in: window)
        #expect(readingModel.session.phase == .stopped)
        #expect(window.isVisible)

        // Return is a line break here, never a command.
        Live.press(kVK_Return, in: window)
        #expect(view.string.hasSuffix("\n"))
        readingModel.performEscape()

        #expect(testPasteboard.changeCount == writes)
        #expect(window.isVisible)
    }

    // MARK: Focus and layout

    @Test("A translation that finishes after the user left for the reading window neither copies nor takes focus back", arguments: [false, true])
    func completionWhileAwayDoesNotCopyOrStealFocus(isPinned: Bool) async {
        if isPinned { compose.pin.toggle() }
        coordinator.showCompose()
        let source = composeModel.sourceApp
        #expect(source != nil)
        let writes = composeModel.clipboardWriteCount
        submit(draft)

        await showReading()
        #expect(!compose.panel.isKeyWindow)

        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        #expect(compose.outputView.string == translation)
        #expect(compose.panel.isVisible)
        #expect(!compose.panel.isKeyWindow)
        #expect(reading.window.isKeyWindow)
        #expect(composeModel.clipboardWriteCount == writes)
        #expect(testPasteboard.string(forType: .string) == nil)
        #expect(composeModel.footer.action == .copy)

        // Coming back copies nothing either. The next version is copied, and the app the panel was
        // summoned from is still the one to go back to: DuoLoom's own windows are no other app.
        let round = composeModel.round.id
        coordinator.showCompose()
        #expect(compose.panel.isKeyWindow)
        #expect(composeModel.round.id == round)
        #expect(composeModel.clipboardWriteCount == writes)
        #expect(composeModel.sourceApp === source)
        submit("好")
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        #expect(composeModel.clipboardWriteCount == writes + 1)
        #expect(composeModel.footer.action == .returnToSource)
    }

    @Test("I04: from the panel to the reading window and the settings and back keeps the draft and the return target; Return goes there")
    func visitOwnWindows() async throws {
        coordinator.showCompose()
        let source = try #require(composeModel.sourceApp as? NSRunningApplication)
        compose.sourceView.insertText(draft, replacementRange: noRange)
        compose.sourceView.setSelectedRange(NSRange(location: 2, length: 3))
        await showReading()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(composeModel.sourceApp === source)
        coordinator.showSettings(.general)
        let settings = coordinator.settingsController.window
        try #require(await eventually { settings.isKeyWindow })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(composeModel.sourceApp === source)
        settings.close()

        // Not finished yet, so the summon only brings it back.
        coordinator.showCompose()
        try #require(await eventually { compose.panel.isKeyWindow })
        #expect(compose.sourceView.selectedRange() == NSRange(location: 2, length: 3))
        _ = composeModel.performReturn()
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        try #require(composeModel.hasCurrentReceipt)

        // Finished: from the reading window the next text starts, still with the app to go back to.
        let round = composeModel.round.id
        await showReading()
        Live.click(at: reading.writeButtonPoint, in: reading.window)
        try #require(await eventually { compose.panel.isKeyWindow })
        #expect(composeModel.round.id != round)
        #expect(compose.sourceView.selectedRange() == draftRange)
        #expect(composeModel.sourceApp === source)
        submit("好的，谢谢。")
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        #expect(composeModel.footer.action == .returnToSource)
        Live.press(kVK_Return, in: compose.panel)
        #expect(await eventually { NSWorkspace.shared.frontmostApplication == source })
        #expect(!compose.panel.isVisible)
    }

    /// Closing another window of DuoLoom gives the keyboard to the panel that was left open.
    @Test("I03: with the keyboard back by itself, the shortcut starts the next text; after a click or the Dock icon it goes on with this one", arguments: ["reading", "settings"], ["shortcut", "click", "Dock"])
    func keyboardBackByItself(from other: String, _ way: String) async throws {
        await translateDraftInCompose()
        try #require(composeModel.hasCurrentReceipt)
        let source = composeModel.sourceApp, round = composeModel.round.id
        let end = NSRange(location: draftRange.length, length: 0)
        let window = other == "reading" ? reading.window : coordinator.settingsController.window
        if other == "reading" { await showReading() } else { coordinator.showSettings(.general) }
        try #require(await eventually { window.isKeyWindow })
        await settle()
        Live.press(kVK_ANSI_W, modifiers: .command, in: window)
        try #require(await eventually { compose.panel.isKeyWindow })
        await settle()
        #expect(composeModel.round.id == round && composeModel.sourceApp === source)
        #expect(composeModel.footer.action == .returnToSource)
        #expect(compose.sourceView.selectedRange() == end)

        switch way {
        case "click":
            let view = compose.outputView
            Live.click(at: view.convert(NSPoint(x: view.bounds.maxX - 8, y: 12), to: nil), in: compose.panel)
        case "Dock":
            coordinator.reopen()
            try #require(await eventually { compose.panel.isKeyWindow })
        default: break
        }
        coordinator.showCompose()
        try #require(await eventually { compose.panel.isKeyWindow })
        #expect((composeModel.round.id != round) == (way == "shortcut"))
        #expect(compose.sourceView.selectedRange() == (way == "shortcut" ? draftRange : end))
        #expect(composeModel.sourceApp === source)
        compose.sourceView.insertText("好的，谢谢。", replacementRange: noRange)
        #expect(compose.sourceView.string == (way == "shortcut" ? "" : draft) + "好的，谢谢。")
    }

    @Test("I03: hidden with ⌘H after the copy, the shortcut starts the next text; the Dock icon goes on with this one", arguments: [true, false])
    func hiddenAfterCopy(byDock: Bool) async throws {
        await translateDraftInCompose()
        try #require(composeModel.hasCurrentReceipt)
        let round = composeModel.round.id
        NSApp.hide(nil)
        try #require(await eventually { NSApp.isHidden })
        await settle()
        if byDock { coordinator.reopen() } else { coordinator.showCompose() }
        try #require(await eventually { compose.panel.isKeyWindow })
        #expect((composeModel.round.id != round) == !byDock)
        #expect(compose.sourceView.selectedRange() == (byDock ? NSRange(location: draftRange.length, length: 0) : draftRange))
    }

    /// AppKit left the input method connected to the reading window: after any key there, the panel got
    /// no key at all, neither letters nor Return. See `ComposePanel.becomeKey()`.
    @Test("With system Pinyin, the panel gets the keys after the reading window was typed in, and the reading window gets them back",
          .enabled { await Live.canUsePinyin }, arguments: ["composed", "arrow key", "still composing"])
    func keysAfterReadingWindow(_ way: String) async throws {
        let restoreInputSource = await Live.usePinyin()
        defer { restoreInputSource() }
        await showReading()
        await settle()
        let source = reading.sourceView, view = compose.sourceView
        if way == "arrow key" {
            Live.press(kVK_LeftArrow, in: reading.window)
        } else {
            Live.press(kVK_ANSI_N, in: reading.window)
            try #require(await eventually { source.hasMarkedText() })
            if way == "composed" {
                Live.press(kVK_Escape, in: reading.window)
                await eventually { !source.hasMarkedText() }
            }
        }
        coordinator.showCompose()
        try #require(await eventually { compose.panel.isKeyWindow })
        await settle()
        Live.press(kVK_ANSI_N, in: compose.panel)
        #expect(await eventually { view.hasMarkedText() && view.string == "n" })
        Live.press(kVK_Escape, in: compose.panel)
        await eventually { !view.hasMarkedText() }
        view.insertText(draft, replacementRange: noRange)
        Live.press(kVK_Return, in: compose.panel)
        #expect(await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed })

        await showReading()
        await settle()
        Live.press(kVK_ANSI_I, in: reading.window)
        #expect(await eventually { source.hasMarkedText() })
        #expect(source.string == (way == "still composing" ? "ni" : "i"))
        Live.press(kVK_Escape, in: reading.window)
        await eventually { !source.hasMarkedText() }
    }

    @Test("I07: the button in the title bar of the reading window opens the panel and moves no text; the title fits at the smallest width")
    func writeButton() async throws {
        await showReading()
        reading.sourceView.replaceAllText(with: "Hello world", cause: .paste)
        await eventually(timeout: .seconds(6)) { readingModel.session.phase == .completed }
        let output = reading.outputView.string
        reading.window.setContentSize(ReadingMetrics.minimumSize)
        await settle()
        try WindowSnapshot.save(reading.window, name: "reading-write-button")
        Live.click(at: reading.writeButtonPoint, in: reading.window)
        #expect(await eventually { compose.panel.isKeyWindow })
        #expect(compose.sourceView.string.isEmpty)
        #expect(reading.sourceView.string == "Hello world" && reading.outputView.string == output)
        #expect(reading.window.isVisible)
        #expect(composeModel.sourceApp == nil)
    }

    @Test("I05: after a copy in another app the shortcut selects the source of the open reading window, and ⌘V replaces it")
    func nextTextInReading() async {
        await showReading()
        reading.sourceView.replaceAllText(with: "Hello world", cause: .paste)
        await eventually(timeout: .seconds(6)) { readingModel.session.phase == .completed }
        reading.sourceView.setSelectedRange(NSRange(location: 5, length: 0))

        // A translation of the panel is no new text to read.
        coordinator.showCompose()
        submit(draft)
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        #expect(composeModel.hasCurrentReceipt)
        await showReading()
        #expect(reading.sourceView.selectedRange() == NSRange(location: 5, length: 0))

        coordinator.showCompose()
        testPasteboard.clearContents()
        testPasteboard.setString("Can we fix the memory leak？", forType: .string)
        let requests = readingModel.session.startedRequestCount
        await showReading()
        #expect(reading.sourceView.selectedRange() == NSRange(location: 0, length: 11))
        #expect(readingModel.session.startedRequestCount == requests)
        Live.press(kVK_ANSI_V, modifiers: .command, in: reading.window)
        #expect(reading.sourceView.string == "Can we fix the memory leak？")
        #expect(readingModel.session.startedRequestCount == requests + 1)
    }

    @Test("I06: opened by the user, DuoLoom shows the services while there is none, and the reading window otherwise; at login nothing")
    func launch() async throws {
        let settings = coordinator.settingsController
        coordinator.didLaunch(atLogin: false)
        #expect(await eventually { reading.window.isKeyWindow })
        #expect(!settings.isVisible)
        reading.window.close()

        for profile in coordinator.services.profiles { try await coordinator.services.delete(profile.id) }
        coordinator.didLaunch(atLogin: false)
        #expect(await eventually { settings.window.isKeyWindow })
        #expect(settings.navigation.tab == .services)
        #expect(!reading.isOpen && !compose.panel.isVisible)
        settings.window.close()

        coordinator.didLaunch(atLogin: true)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(!settings.isVisible && !reading.isOpen && !compose.panel.isVisible)
    }

    @Test("The compose panel grows downward with its content, stops at 60% of the screen and then scrolls")
    func composePanelHeight() throws {
        coordinator.showCompose()
        let panel = compose.panel
        let visibleFrame = try #require(panel.screen?.visibleFrame)
        let top = panel.frame.maxY
        let emptyHeight = panel.frame.height
        #expect(panel.frame.width == ComposeMetrics.panelWidth)
        #expect(abs(panel.frame.midX - visibleFrame.midX) <= 1)
        #expect(abs(top - (visibleFrame.maxY - visibleFrame.height * ComposeMetrics.topOffsetFraction)) <= 1)

        compose.sourceView.insertText("第一行\n第二行\n第三行", replacementRange: noRange)
        #expect(panel.frame.height > emptyHeight)
        #expect(panel.frame.maxY == top)

        compose.sourceView.insertText(String(repeating: "\n很长的草稿", count: 120), replacementRange: noRange)
        let limit = floor(visibleFrame.height * ComposeMetrics.maximumHeightFraction)
        #expect(panel.frame.height == limit)
        #expect(panel.frame.maxY == top)
        #expect(visibleFrame.contains(panel.frame))
        let scrollView = try #require(compose.sourceView.enclosingScrollView)
        #expect(compose.sourceView.frame.height > scrollView.contentSize.height)

        compose.clearContent()
        #expect(panel.frame.height == emptyHeight)
        #expect(panel.frame.maxY == top)
    }

    @Test("The reading window restores its last frame and split ratio")
    func readingGeometry() async throws {
        await showReading()
        let window = reading.window
        let visibleFrame = try #require(window.screen?.visibleFrame)
        let frame = NSRect(x: visibleFrame.minX + 80, y: visibleFrame.minY + 90, width: 820, height: 540)
        window.setFrame(frame, display: true)
        let splitView = try #require(reading.sourceView.enclosingScrollView?.superview?.superview as? NSSplitView)
        splitView.setPosition(300, ofDividerAt: 0)
        let ratio = try #require(coordinator.preferences.readingSplitRatio)
        #expect(abs(ratio - 300 / 819) < 0.005)

        window.performClose(nil)
        #expect(coordinator.preferences.readingWindowFrame == frame)
        await showReading()
        #expect(window.frame == frame)
        #expect(abs(splitView.subviews[0].frame.width - 300) <= 1)

        // A saved frame that no longer fits is brought back inside the visible area.
        window.performClose(nil)
        coordinator.preferences.readingWindowFrame = NSRect(x: visibleFrame.maxX - 100, y: visibleFrame.minY - 300, width: 820, height: 540)
        await showReading()
        #expect(visibleFrame.contains(window.frame))
        #expect(window.frame.size == frame.size)

        coordinator.preferences.readingSplitRatio = nil
    }

    @Test("W04: a new shortcut is recorded from a key press, Esc cancels, and conflicts are explained")
    func shortcutRecording() {
        let hotKeys = coordinator.hotKeys
        let recorder = ShortcutRecorder(hotKeys: hotKeys)
        coordinator.showCompose()

        recorder.start(.compose)
        #expect(recorder.recordingAction == .compose)
        #expect(hotKeys.status(for: .compose) == .suspended)
        Live.press(kVK_ANSI_E, modifiers: [.control, .option], in: compose.panel)
        #expect(recorder.recordingAction == nil)
        #expect(hotKeys.combo(for: .compose) == KeyCombo(keyCode: kVK_ANSI_E, modifiers: [.control, .option]))
        #expect(hotKeys.status(for: .compose) == .registered)
        #expect(hotKeys.status(for: .reading) == .registered)
        // The key press was consumed by the recorder, not typed into the draft.
        #expect(compose.sourceView.string.isEmpty)

        // The other window cannot take the same combination; its own shortcut keeps working.
        recorder.start(.reading)
        Live.press(kVK_ANSI_E, modifiers: [.control, .option], in: compose.panel)
        #expect(recorder.messages[.reading] == KeyComboIssue.duplicate(.compose).message)
        #expect(hotKeys.registeredCombo(for: .reading) == HotKeyAction.reading.defaultCombo)

        // A bare key is refused; Esc leaves the binding as it was.
        recorder.start(.reading)
        Live.press(kVK_ANSI_K, in: compose.panel)
        #expect(recorder.messages[.reading] == KeyComboIssue.missingModifier.message)
        recorder.start(.reading)
        Live.press(kVK_Escape, in: compose.panel)
        #expect(recorder.recordingAction == nil)
        #expect(compose.panel.isVisible)
        #expect(hotKeys.registeredCombo(for: .reading) == HotKeyAction.reading.defaultCombo)

        #expect(hotKeys.restoreDefault(.compose) == .success(()))
    }

    // MARK: W03

    @Test("W03: both windows keep their own content; the divider, resizing and streaming leave it alone")
    func independentWindows() async throws {
        await translateDraftInCompose()

        await showReading()
        let window = reading.window
        let source = String(repeating: MockTranslationProvider.readingDemoSource + "\n\n", count: 12)
        reading.sourceView.replaceAllText(with: source, cause: .paste)
        await eventually(timeout: .seconds(3)) { readingModel.session.phase == .streaming }

        // Opening the reading window did not touch the compose window's content.
        #expect(compose.sourceView.string == draft)
        #expect(compose.outputView.string == translation)
        #expect(composeModel.session.phase == .completed)
        #expect(composeModel.sourceApp != nil)

        // The reader scrolls in the source while the translation is still arriving.
        let sourceClip = try #require(reading.sourceView.enclosingScrollView?.contentView)
        let outputClip = try #require(reading.outputView.enclosingScrollView?.contentView)
        reading.sourceView.scroll(NSPoint(x: 0, y: 120))
        let sourceOffset = sourceClip.bounds.origin.y
        #expect(sourceOffset > 0)

        await eventually(timeout: .seconds(20)) { readingModel.session.phase == .completed }
        #expect(sourceClip.bounds.origin.y == sourceOffset)
        #expect(outputClip.bounds.origin.y == 0)
        #expect(readingModel.footer.status == .success("Translated"))
        let readingTranslation = reading.outputView.string
        #expect(readingTranslation.contains("模拟译文"))
        #expect(readingTranslation == readingModel.session.translation)

        // Move the divider, then resize the window: the split ratio follows.
        let splitView = try #require(reading.sourceView.enclosingScrollView?.superview?.superview as? NSSplitView)
        #expect(splitView.bounds.width == ReadingMetrics.defaultSize.width)
        splitView.setPosition(320, ofDividerAt: 0)
        #expect(abs(splitView.subviews[0].frame.width - 320) < 1)
        var frame = window.frame
        frame.size = NSSize(width: 1100, height: 700)
        window.setFrame(frame, display: true)
        #expect(abs(splitView.subviews[0].frame.width / (splitView.bounds.width - 1) - 320 / 959) < 0.01)
        frame.size = ReadingMetrics.minimumSize
        window.setFrame(frame, display: true)
        #expect(splitView.subviews.allSatisfy { $0.frame.width >= ReadingMetrics.minimumPaneWidth })

        #expect(reading.sourceView.string == source)
        #expect(reading.outputView.string == readingTranslation)
        #expect(compose.sourceView.string == draft)
        #expect(compose.outputView.string == translation)

        // Going back to the compose panel does not disturb the reading window either.
        coordinator.showCompose()
        #expect(compose.panel.isKeyWindow)
        #expect(reading.outputView.string == readingTranslation)
        #expect(readingModel.session.phase == .completed)
    }

    @Test("Paste and translate replaces the text once, resets both columns to the top and translates")
    func pasteAndTranslate() async throws {
        await showReading()
        let filler = String(repeating: "Old paragraph that will be replaced.\n\n", count: 80)
        reading.sourceView.replaceAllText(with: filler, cause: .edit)
        readingModel.performEscape()
        reading.sourceView.scrollToEndOfDocument(nil)
        let clip = try #require(reading.sourceView.enclosingScrollView?.contentView)
        #expect(clip.bounds.origin.y > 0)

        // Nothing usable on the clipboard: content, scroll position and requests stay as they were.
        testPasteboard.clearContents()
        let offset = clip.bounds.origin.y
        let requests = readingModel.session.startedRequestCount
        reading.pasteAndTranslate()
        #expect(reading.sourceView.string == filler)
        #expect(clip.bounds.origin.y == offset)
        #expect(readingModel.session.startedRequestCount == requests)

        testPasteboard.setString(MockTranslationProvider.readingDemoSource, forType: .string)
        reading.pasteAndTranslate()
        #expect(reading.sourceView.string == MockTranslationProvider.readingDemoSource)
        #expect(clip.bounds.origin.y == 0)
        #expect(readingModel.session.startedRequestCount == requests + 1)
        #expect(readingModel.session.isInFlight)

        await eventually(timeout: .seconds(6)) { readingModel.session.phase == .completed }
        #expect(reading.outputView.string == MockTranslationProvider.readingDemoTranslation)
        // The reading window never copies on its own.
        #expect(testPasteboard.string(forType: .string) == MockTranslationProvider.readingDemoSource)

        reading.window.performClose(nil)
        #expect(!reading.window.isVisible)
        #expect(reading.sourceView.string == MockTranslationProvider.readingDemoSource)
    }

    @Test("B07: with long texts, Paste & Translate goes to the top once and then leaves scrolling to the reader")
    func pasteLongText() async throws {
        await showReading()
        let old = String(repeating: "Old paragraph that will be replaced.\n\n", count: 80)
        reading.sourceView.replaceAllText(with: old, cause: .paste)
        await eventually(timeout: .seconds(20)) { readingModel.session.phase == .completed }
        reading.sourceView.scrollToEndOfDocument(nil)
        reading.outputView.scrollToEndOfDocument(nil)
        let sourceClip = try #require(reading.sourceView.enclosingScrollView?.contentView)
        let outputClip = try #require(reading.outputView.enclosingScrollView?.contentView)
        #expect(sourceClip.bounds.origin.y > 0 && outputClip.bounds.origin.y > 0)

        testPasteboard.clearContents()
        testPasteboard.setString(String(repeating: MockTranslationProvider.readingDemoSource + "\n\n", count: 20), forType: .string)
        Live.click(at: reading.pasteButtonPoint, in: reading.window)
        #expect(await eventually { readingModel.session.isInFlight })
        #expect(sourceClip.bounds.origin.y == 0 && outputClip.bounds.origin.y == 0)
        await eventually(timeout: .seconds(10)) { reading.outputView.frame.height > outputClip.bounds.height + 200 }
        #expect(sourceClip.bounds.origin.y == 0 && outputClip.bounds.origin.y == 0)
        reading.outputView.scroll(NSPoint(x: 0, y: 160))
        reading.outputView.scroll(NSPoint(x: 0, y: 60))
        await eventually(timeout: .seconds(20)) { readingModel.session.phase == .completed }
        #expect(outputClip.bounds.origin.y == 60)
        #expect(sourceClip.bounds.origin.y == 0)
    }

    // MARK: Technical comparison (M4)

    @Test("B06, R07: a translation with another unit is not copied by itself; the button copies it as plain text")
    func heldTranslation() async throws {
        coordinator.showCompose()
        let count = testPasteboard.changeCount
        submit("先跑 `swift test`，等 1000 ms 后重试。")
        #expect(await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed })
        #expect(composeModel.footer.fullText == "Units changed. Please check. 1000 ms → 1 s")
        #expect(testPasteboard.changeCount == count)
        Live.press(kVK_Return, in: compose.panel)
        #expect(compose.panel.isVisible)

        // The places are marked in both texts, and the editor still has the keyboard.
        for (view, text) in [(compose.sourceView as NSTextView, "1000 ms"), (compose.outputView, "1 s")] {
            let location = (view.string as NSString).range(of: text).location
            #expect(view.layoutManager?.temporaryAttribute(.underlineStyle, atCharacterIndex: location, effectiveRange: nil) != nil)
        }
        #expect(compose.panel.firstResponder === compose.sourceView)

        Live.click(at: NSPoint(x: compose.panel.frame.width - 90, y: ComposeMetrics.bottomBarHeight / 2), in: compose.panel)
        #expect(await eventually { composeModel.hasCurrentReceipt })
        #expect(testPasteboard.string(forType: .string) == "Run `swift test` first, then retry after 1 s.")
        #expect(testPasteboard.types?.contains(.rtf) != true)

        // The next edit takes the marks away.
        compose.sourceView.insertText("好", replacementRange: noRange)
        let location = (compose.sourceView.string as NSString).range(of: "1000 ms").location
        #expect(compose.sourceView.layoutManager?.temporaryAttribute(.underlineStyle, atCharacterIndex: location, effectiveRange: nil) == nil)
    }

    @Test("T04: after Paste & Translate during a composition, one ⌘Z brings back the committed text, not the letters")
    func undoPasteWhileComposing() async {
        await showReading()
        let view = reading.sourceView
        view.insertText("Hello world", replacementRange: noRange)
        view.selectAll(nil)
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: noRange)
        #expect(view.hasMarkedText())
        testPasteboard.clearContents()
        testPasteboard.setString("Pasted text", forType: .string)
        Live.click(at: reading.pasteButtonPoint, in: reading.window)
        #expect(await eventually { view.string == "Pasted text" })
        #expect(!view.hasMarkedText())

        Live.press(kVK_ANSI_Z, modifiers: .command, in: reading.window)
        #expect(view.string == "Hello world")
        #expect(readingModel.session.sourceText == "Hello world")
        Live.press(kVK_ANSI_Z, modifiers: [.command, .shift], in: reading.window)
        #expect(view.string == "Pasted text")
    }

    @Test("P02: without a service the panel keeps the draft and Set Up Provider opens the services in the settings")
    func setUpProvider() async throws {
        for profile in coordinator.services.profiles { try await coordinator.services.delete(profile.id) }
        coordinator.showCompose()
        compose.sourceView.insertText(draft, replacementRange: noRange)
        try await Task.sleep(for: .milliseconds(700))
        #expect(composeModel.session.phase == .unconfigured)
        #expect(composeModel.footer.action == .setUpProvider)
        Live.press(kVK_Return, in: compose.panel)
        #expect(compose.panel.isVisible)
        #expect(!coordinator.settingsController.isVisible)

        Live.click(at: NSPoint(x: 455, y: ComposeMetrics.bottomBarHeight / 2), in: compose.panel)
        #expect(await eventually { coordinator.settingsController.isVisible })
        #expect(coordinator.settingsController.navigation.tab == .services)
        #expect(compose.panel.isVisible)
        #expect(compose.sourceView.string == draft)
        let settings = try #require(NSApp.windows.first { $0.title == "DuoLoom Settings" })
        try await Task.sleep(for: .milliseconds(300))
        try WindowSnapshot.save(settings, name: "settings-window-services")
        settings.close()
    }

    @Test("⌘V is recognised as a paste: the reading window translates at once, the compose panel waits for Return")
    func pasteShortcut() async {
        // The editors work on the private test pasteboard (`AppEnvironment`), not on the
        // system clipboard.
        coordinator.showCompose()
        let composeRequests = composeModel.session.startedRequestCount
        testPasteboard.clearContents()
        testPasteboard.setString("Can we fix the memory leak？", forType: .string)
        Live.press(kVK_ANSI_V, modifiers: .command, in: compose.panel)
        #expect(compose.sourceView.string == "Can we fix the memory leak？")
        #expect(composeModel.footer.status == .info("No Chinese text detected"))
        #expect(composeModel.session.startedRequestCount == composeRequests)

        Live.press(kVK_ANSI_A, modifiers: .command, in: compose.panel)
        testPasteboard.clearContents()
        testPasteboard.setString(draft, forType: .string)
        Live.press(kVK_ANSI_V, modifiers: .command, in: compose.panel)
        #expect(compose.sourceView.string == draft)
        #expect(composeModel.session.startedRequestCount == composeRequests)
        #expect(composeModel.session.phase == .ready)
        Live.press(kVK_Return, in: compose.panel)
        #expect(composeModel.session.startedRequestCount == composeRequests + 1)
        #expect(composeModel.session.isInFlight)
        compose.dismiss()

        await showReading()
        let readingRequests = readingModel.session.startedRequestCount
        testPasteboard.clearContents()
        testPasteboard.setString("Can we fix the memory leak？", forType: .string)
        Live.press(kVK_ANSI_V, modifiers: .command, in: reading.window)
        #expect(reading.sourceView.string == "Can we fix the memory leak？")
        #expect(readingModel.session.startedRequestCount == readingRequests + 1)
        await eventually(timeout: .seconds(6)) { readingModel.session.phase == .completed }
        #expect(reading.outputView.string == "我们能修复这个内存泄漏吗？")
        // The pasted English is still on the clipboard: the reading window never copies by itself.
        #expect(testPasteboard.string(forType: .string) == "Can we fix the memory leak？")
    }

    @Test("Line breaks from the translation reach the draft through the responder chain")
    func lineBreaksFromTranslation() async throws {
        await translateDraftInCompose()
        try #require(composeModel.hasCurrentReceipt)
        let requests = composeModel.session.startedRequestCount
        let writes = composeModel.clipboardWriteCount
        for modifiers in [NSEvent.ModifierFlags.shift, .option] {
            for key in [kVK_Return, kVK_ANSI_KeypadEnter] {
                let previous = compose.sourceView.string
                compose.sourceView.setSelectedRange(NSRange(location: (previous as NSString).length, length: 0))
                try #require(compose.panel.makeFirstResponder(compose.outputView))
                Live.press(key, modifiers: modifiers, in: compose.panel)
                try #require(compose.panel.isKeyWindow)
                #expect(compose.panel.firstResponder === compose.sourceView)
                #expect(compose.sourceView.string == previous + "\n")
                #expect(composeModel.receipt == nil)
                #expect(composeModel.session.startedRequestCount == requests)
                #expect(composeModel.clipboardWriteCount == writes)
            }
        }
    }

    @Test("⌘, opens the single settings window from either window; typing in the translation continues in the draft")
    func settingsShortcutAndTypingRedirect() async throws {
        coordinator.showCompose()
        #expect(compose.panel.makeFirstResponder(compose.outputView))
        Live.press(kVK_ANSI_X, in: compose.panel)
        #expect(compose.panel.firstResponder === compose.sourceView)
        #expect(compose.sourceView.string == "x")
        if compose.sourceView.hasMarkedText() {
            Live.press(kVK_Escape, in: compose.panel)
            await eventually { !compose.sourceView.hasMarkedText() }
        }

        Live.press(kVK_ANSI_Comma, modifiers: .command, in: compose.panel)
        let settings = try #require(NSApp.windows.first { $0.title == "DuoLoom Settings" })
        await eventually { settings.isKeyWindow }
        #expect(settings.isKeyWindow)
        // Leaving for the settings window keeps the compose panel open.
        #expect(compose.panel.isVisible)
        settings.close()

        await showReading()
        Live.press(kVK_ANSI_Comma, modifiers: .command, in: reading.window)
        await eventually { settings.isKeyWindow }
        #expect(settings.isKeyWindow)
        #expect(NSApp.windows.filter { $0.title == "DuoLoom Settings" }.count == 1)
        settings.close()
    }

    /// The app that gets the foreground back finishes activating a moment later and would
    /// take key focus from a panel shown in the meantime, so the panel waits (`HandBack`).
    /// This runs against whatever app is in front. If it fails with a slower app, measure
    /// that app before changing the wait (decision D11).
    @Test("A panel summoned immediately after hand-back receives the first letter and keeps focus")
    func summonRightAfterHandBack() async {
        await showReading()
        reading.window.close()
        await eventually { !NSRunningApplication.current.isActive }
        let clicks = Live.realMouseDownCount

        coordinator.showCompose()
        let ready = await eventually(timeout: .milliseconds(400)) {
            compose.panel.isKeyWindow && compose.panel.firstResponder === compose.sourceView
        }
        #expect(ready)
        if ready {
            Live.press(kVK_ANSI_N, in: compose.panel)
            #expect(compose.sourceView.string == "n")
            if compose.sourceView.hasMarkedText() {
                Live.press(kVK_Escape, in: compose.panel)
            }
        }
        try? await Task.sleep(for: .milliseconds(600))
        let keptKeyFocus = compose.panel.isKeyWindow
        // DuoLoom hid itself a moment ago. That is not the system hiding an open panel.
        if keptKeyFocus { #expect(composeModel.round.isOpen && composeModel.sourceApp != nil) }
        let realClicks = Live.realMouseDownCount &- clicks
        let other = NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown"
        print("DUOLOOM-MEASURE summon right after hand-back to \(other): keptKeyFocus=\(keptKeyFocus) realMouseDowns=\(realClicks)")

        // A real click elsewhere would also take key focus; then the run says nothing.
        guard realClicks == 0 else { return }
        #expect(keptKeyFocus)
    }

    @Test("A newer reading-window request cancels a panel waiting for hand-back")
    func readingSupersedesPendingCompose() async {
        await showReading()
        reading.window.close()
        await eventually { !NSRunningApplication.current.isActive }
        coordinator.showCompose()
        coordinator.showReading()
        try? await Task.sleep(for: .milliseconds(400))
        #expect(reading.window.isKeyWindow)
        #expect(!compose.panel.isVisible)
        #expect(!composeModel.round.isOpen)
    }

    @Test("A same-turn summon after Esc survives the system's initial foreground change")
    func summonDuringHandBack() async throws {
        coordinator.showCompose()
        await showReading()
        reading.window.close()
        await eventually { compose.panel.isKeyWindow && NSRunningApplication.current.isActive }
        try #require(compose.panel.isKeyWindow && NSRunningApplication.current.isActive)
        compose.dismiss()
        // Do not first wait for NSWorkspace to report the next app.
        coordinator.showCompose()
        let ready = await eventually(timeout: .milliseconds(400)) {
            compose.panel.isKeyWindow && compose.panel.firstResponder === compose.sourceView
        }
        try #require(ready)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(compose.panel.isKeyWindow)
        #expect(!NSRunningApplication.current.isActive)
        #expect(composeModel.round.isOpen)
        #expect(composeModel.sourceApp != nil)
    }

    /// The system reports the app in front, the active state and the hiding one after the other.
    private func hasGivenBack(to app: NSRunningApplication?) -> Bool {
        NSWorkspace.shared.frontmostApplication == app && !NSRunningApplication.current.isActive && NSApp.isHidden
    }

    /// Without the hand-back DuoLoom stayed the active app without a window here (measured
    /// with no real input: still active three seconds after the panel was hidden).
    /// `FocusHandBackProbe` checks the same flow between probe apps.
    @Test("D11: Esc in the panel after a visit to the reading window gives the foreground back")
    func focusReturnsAfterHidingPanelWhileActive() async {
        let origin = NSWorkspace.shared.frontmostApplication
        #expect(origin != .current)

        // The user opens the reading window from the panel and closes it again. The panel
        // is still on screen, so DuoLoom stays the active app, and the panel takes the
        // keyboard back by itself.
        coordinator.showCompose()
        await showReading()
        Live.press(kVK_ANSI_W, modifiers: .command, in: reading.window)
        await eventually { !reading.window.isVisible && compose.panel.isKeyWindow }
        #expect(compose.panel.isVisible)
        #expect(compose.panel.isKeyWindow)
        #expect(NSRunningApplication.current.isActive)

        // System Pinyin swallows a key sent in the turn in which the panel got the keyboard.
        await settle()
        Live.press(kVK_Escape, in: compose.panel)
        #expect(!compose.panel.isVisible)
        await eventually { hasGivenBack(to: origin) }
        #expect(!NSRunningApplication.current.isActive)
        #expect(NSWorkspace.shared.frontmostApplication == origin)
        // DuoLoom hid itself and activated nothing: the system chose the app.
        #expect(NSApp.isHidden)

        // The hidden app shows its panel again without becoming active.
        try? await Task.sleep(for: Live.handBackSettleTime)
        coordinator.showCompose()
        #expect(await eventually { !NSApp.isHidden && compose.panel.isKeyWindow })
        #expect(!NSRunningApplication.current.isActive)
        #expect(NSWorkspace.shared.frontmostApplication == origin)
    }

    @Test("D11: closing the last regular window gives the foreground back, and the window opens again afterwards")
    func focusReturnsAfterClosingReadingWindow() async {
        let origin = NSWorkspace.shared.frontmostApplication
        #expect(origin != .current)

        await showReading()
        #expect(NSRunningApplication.current.isActive)
        #expect(reading.window.isKeyWindow)

        Live.press(kVK_ANSI_W, modifiers: .command, in: reading.window)
        await eventually { !reading.window.isVisible && hasGivenBack(to: origin) }
        #expect(!reading.window.isVisible)
        #expect(!NSRunningApplication.current.isActive)
        #expect(NSWorkspace.shared.frontmostApplication == origin)
        #expect(NSApp.isHidden)

        // Opening the reading window from the hidden state activates and unhides the app.
        try? await Task.sleep(for: Live.handBackSettleTime)
        await showReading()
        #expect(reading.window.isKeyWindow)
        #expect(NSRunningApplication.current.isActive)
        #expect(!NSApp.isHidden)
    }

    @Test("A queued hand-back does not hide a regular window reopened in the same turn", arguments: [false, true])
    func reopenBeforeHandBack(settings: Bool) async throws {
        func openWindow() {
            if settings { coordinator.showSettings() } else { coordinator.showReading() }
        }

        openWindow()
        let window = try #require(settings ? NSApp.windows.first { $0.title == "DuoLoom Settings" } : reading.window)
        await eventually { window.isKeyWindow && NSRunningApplication.current.isActive }
        try #require(window.isKeyWindow && NSRunningApplication.current.isActive)

        // No suspension between closing and reopening the same NSWindow.
        window.close()
        openWindow()
        await settle()
        #expect(!NSApp.isHidden)
        #expect(window.isVisible)
        #expect(window.isKeyWindow)
        #expect(NSRunningApplication.current.isActive)
    }

    // MARK: Dock (SPEC §7)

    /// What the Dock sends for a click. `FocusHandBackProbe` checks the same with the real event.
    private func clickDockIcon() async {
        _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
        await settle()
    }

    @Test("W04: the Dock icon opens the reading window if none is open, otherwise the one used last, and reads and sends nothing")
    func dockIcon() async {
        let requests = (composeModel.session.startedRequestCount, readingModel.session.startedRequestCount)
        let reads = coordinator.pasteboard.contentReadCount
        await clickDockIcon()
        await eventually { reading.window.isKeyWindow }
        #expect(reading.window.isKeyWindow)
        #expect(reading.window.firstResponder === reading.sourceView)
        #expect(!compose.panel.isVisible)

        // The panel is used last. Its round, draft and selection stay.
        coordinator.showCompose()
        compose.sourceView.insertText("Hello", replacementRange: noRange)
        compose.sourceView.setSelectedRange(NSRange(location: 1, length: 2))
        let roundID = composeModel.round.id
        await clickDockIcon()
        #expect(compose.panel.isKeyWindow)
        #expect(composeModel.round.id == roundID)
        #expect(compose.sourceView.selectedRange() == NSRange(location: 1, length: 2))
        #expect(reading.window.isVisible)

        // Then the reading window. The panel stays open behind it.
        await showReading()
        await clickDockIcon()
        #expect(reading.window.isKeyWindow)
        #expect(compose.panel.isVisible)
        #expect(composeModel.session.startedRequestCount == requests.0)
        #expect(readingModel.session.startedRequestCount == requests.1)
        #expect(coordinator.pasteboard.contentReadCount == reads)
    }

    @Test("The Dock icon with only the compose panel or the settings open does not open the reading window")
    func dockIconWithOneWindow() async {
        coordinator.showCompose()
        await clickDockIcon()
        #expect(compose.panel.isKeyWindow)
        #expect(!reading.window.isVisible)
        compose.dismiss()

        let settings = coordinator.settingsController.window
        coordinator.showSettings()
        await eventually { settings.isKeyWindow }
        await clickDockIcon()
        #expect(settings.isKeyWindow)
        #expect(!reading.window.isVisible)
        #expect(!compose.panel.isVisible)
    }

    @Test("The Dock icon brings back windows after the app was hidden, and a reading window from the Dock")
    func dockIconAfterHiding() async {
        await showReading()
        coordinator.showSettings()
        let settings = coordinator.settingsController.window
        await eventually { settings.isKeyWindow }
        NSApp.hide(nil)
        await eventually { NSApp.isHidden }
        await clickDockIcon()
        await eventually { settings.isKeyWindow }
        #expect(settings.isKeyWindow)
        #expect(reading.window.isVisible)
        settings.close()

        reading.window.miniaturize(nil)
        #expect(await eventually(timeout: .seconds(3)) { reading.window.isMiniaturized })
        await clickDockIcon()
        #expect(await eventually(timeout: .seconds(3)) { reading.window.isKeyWindow && !reading.window.isMiniaturized })
    }

    @Test("W01, W04: the Dock keeps a reading selection for Copy, an explicit summon restores the source for Paste")
    func readingSelectionOnReopen() async throws {
        await showReading()
        let source = reading.sourceView, output = reading.outputView
        source.replaceAllText(with: "Hello world", cause: .paste)
        try #require(await eventually { readingModel.session.phase == .completed })
        let sourceRange = NSRange(location: 6, length: 5)
        let selected = NSRange(location: 0, length: 1)
        source.setSelectedRange(sourceRange)
        try #require(reading.window.makeFirstResponder(output))
        output.setSelectedRange(selected)
        let requests = readingModel.session.startedRequestCount
        let reads = coordinator.pasteboard.contentReadCount
        await clickDockIcon()
        #expect(reading.window.firstResponder === output)
        #expect(output.selectedRange() == selected)
        Live.press(kVK_ANSI_C, modifiers: .command, in: reading.window)
        #expect(testPasteboard.string(forType: .string) == (output.string as NSString).substring(with: selected))
        await showReading()
        #expect(reading.window.firstResponder === source)
        #expect(source.selectedRange() == sourceRange)
        #expect(readingModel.session.startedRequestCount == requests)
        #expect(coordinator.pasteboard.contentReadCount == reads)
        testPasteboard.clearContents()
        testPasteboard.setString("again", forType: .string)
        #expect(NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil))
        #expect(source.string == "Hello again")
    }

    @Test("W04: reopening preserves the active translation selection, but a new round starts in the draft")
    func dockTranslationSelection() async throws {
        await translateDraftInCompose()
        try #require(compose.outputView.string == translation)
        let selection = NSRange(location: 0, length: 6)
        try #require(compose.panel.makeFirstResponder(compose.outputView))
        compose.outputView.setSelectedRange(selection)
        let round = composeModel.round.id
        let requests = composeModel.session.startedRequestCount
        let reads = coordinator.pasteboard.contentReadCount
        let count = testPasteboard.changeCount
        await clickDockIcon()
        #expect(compose.panel.firstResponder === compose.outputView)
        #expect(compose.outputView.selectedRange() == selection)
        #expect(composeModel.round.id == round)
        #expect(composeModel.session.startedRequestCount == requests)
        #expect(coordinator.pasteboard.contentReadCount == reads)
        #expect(testPasteboard.changeCount == count)
        Live.press(kVK_ANSI_C, modifiers: .command, in: compose.panel)
        #expect(testPasteboard.string(forType: .string) == "Please")

        compose.dismiss()
        coordinator.showCompose()
        #expect(await eventually { compose.panel.isKeyWindow })
        #expect(compose.panel.firstResponder === compose.sourceView)
        #expect(compose.sourceView.selectedRange() == draftRange)
        // A gray selection left in the translation must not steal Copy from the source.
        compose.sourceView.setSelectedRange(NSRange(location: 0, length: 2))
        await clickDockIcon()
        Live.press(kVK_ANSI_C, modifiers: .command, in: compose.panel)
        #expect(testPasteboard.string(forType: .string) == "先别")
    }

    @Test("W01: a shortcut gives the draft the keyboard, also when text in the translation is selected")
    func summonWithTranslationSelected() async throws {
        await translateDraftInCompose()
        let selection = NSRange(location: 0, length: 6)
        try #require(compose.panel.makeFirstResponder(compose.outputView))
        compose.outputView.setSelectedRange(selection)
        let round = composeModel.round.id
        coordinator.showCompose()
        await settle()
        #expect(compose.panel.firstResponder === compose.sourceView)
        #expect(compose.outputView.selectedRange() == selection)
        #expect(composeModel.round.id == round)

        testPasteboard.clearContents()
        testPasteboard.setString("另外，", forType: .string)
        compose.sourceView.setSelectedRange(NSRange(location: 0, length: 0))
        Live.press(kVK_ANSI_V, modifiers: .command, in: compose.panel)
        #expect(compose.sourceView.string == "另外，" + draft)
    }

    @Test("W04: closing Settings while hidden restores the next most recent open window")
    func dockAfterClosingSettingsWhileHidden() async throws {
        await showReading()
        coordinator.showCompose()
        try #require(await eventually { compose.panel.isKeyWindow })
        coordinator.showSettings()
        let settings = coordinator.settingsController.window
        try #require(await eventually { settings.isKeyWindow })
        NSApp.hide(nil)
        try #require(await eventually { NSApp.isHidden })
        settings.close()
        await settle()
        await clickDockIcon()
        #expect(await eventually { compose.panel.isKeyWindow && reading.window.isVisible })
        #expect(!settings.isVisible)

        // An ordered-out panel is still allocated, but no longer a reopen target.
        compose.dismiss()
        await clickDockIcon()
        #expect(await eventually { reading.window.isKeyWindow })
        #expect(!compose.panel.isVisible)
    }

    @Test("The Dock menu opens both windows and the settings")
    func dockMenu() async throws {
        let menu = try #require(NSApp.delegate?.applicationDockMenu?(NSApp))
        #expect(menu.items.map(\.title) == ["Write in English", "Read in Chinese", "", "Settings…"])
        let origin = NSWorkspace.shared.frontmostApplication

        menu.performActionForItem(at: 0)
        await settle()
        #expect(compose.panel.isKeyWindow)
        // Unlike the icon the menu does not make DuoLoom the app in front, so there is one to return to.
        #expect(NSWorkspace.shared.frontmostApplication == origin)
        #expect(composeModel.sourceApp != nil)
        compose.dismiss()

        menu.performActionForItem(at: 1)
        #expect(await eventually { reading.window.isKeyWindow })
        menu.performActionForItem(at: 3)
        #expect(await eventually { coordinator.settingsController.window.isKeyWindow })
    }

    // MARK: Keep on Top (SPEC §2.4)

    private func expectInFront(
        _ window: NSWindow, of other: NSWindow, _ expected: Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await eventually { Live.isInFront(window, of: other) == expected }
        // Still true once everything has settled.
        try? await Task.sleep(for: .milliseconds(150))
        #expect(Live.isInFront(window, of: other) == expected, sourceLocation: sourceLocation)
    }

    @Test("Each window is pinned on its own; the panel floats while it has the keyboard, and only a pinned one afterwards", arguments: [
        (compose: false, reading: false), (true, false), (false, true), (true, true),
    ])
    func pinCombinations(_ pinned: (compose: Bool, reading: Bool)) async throws {
        if pinned.compose { compose.pin.toggle() }
        if pinned.reading { reading.pin.toggle() }

        let before = Live.foreground
        coordinator.showCompose()
        try #require(compose.panel.isKeyWindow, "before the summon: \(before)")
        #expect(compose.panel.level == .floating)
        await showReading()
        #expect(compose.panel.isVisible)
        #expect(compose.panel.level == (pinned.compose ? .floating : .normal))
        #expect(reading.window.level == (pinned.reading ? .floating : .normal))
        #expect(reading.window.isKeyWindow)
        // Only a panel that is pinned alone stays in front of the window the user went to.
        await expectInFront(compose.panel, of: reading.window, pinned.compose && !pinned.reading)

        // Settings are not covered by a pinned window while they are in use.
        coordinator.showSettings(.general)
        let settings = try #require(NSApp.windows.first { $0.title == "DuoLoom Settings" })
        await eventually { settings.isKeyWindow }
        await expectInFront(settings, of: compose.panel, true)
        await expectInFront(settings, of: reading.window, true)
        settings.close()

        // Clicking the panel, not only summoning it, brings it to the front.
        compose.panel.makeKeyAndOrderFront(nil)
        #expect(compose.panel.isKeyWindow)
        #expect(compose.panel.level == .floating)
        if !pinned.compose {
            await expectInFront(compose.panel, of: reading.window, true)
        }
        await showReading()
        coordinator.showCompose()
        await expectInFront(compose.panel, of: reading.window, true)

        // Pinned or not, Esc hides the panel and ⌘W closes the reading window.
        Live.press(kVK_Escape, in: compose.panel)
        #expect(!compose.panel.isVisible)
        #expect(compose.panel.level == .floating)
        await showReading()
        Live.press(kVK_Escape, in: reading.window)
        #expect(reading.window.isVisible)
        Live.press(kVK_ANSI_W, modifiers: .command, in: reading.window)
        await eventually { !reading.window.isVisible }

        // Reopening keeps each choice.
        #expect(compose.pin.isPinned == pinned.compose)
        #expect(reading.pin.isPinned == pinned.reading)
        await showReading()
        #expect(reading.window.level == (pinned.reading ? .floating : .normal))
    }

    @Test("The choice is restored for a new launch without opening a window")
    func pinRestoredAtLaunch() {
        let defaults = coordinator.preferences.defaults
        reading.pin.toggle()
        let windows = NSApp.windows.filter(\.isVisible).count

        let relaunched = AppCoordinator(environment: .mock(defaults: defaults, pasteboard: testPasteboard))
        #expect(relaunched.readingController.pin.isPinned)
        #expect(relaunched.readingController.window.level == .floating)
        #expect(!relaunched.composeController.pin.isPinned)
        #expect(!relaunched.readingController.window.isVisible)
        #expect(!relaunched.composeController.panel.isVisible)
        #expect(NSApp.windows.filter(\.isVisible).count == windows)
    }

    @Test("Clicking the pin keeps the keyboard, selection, copy receipt and return target, and sends, reads or writes nothing")
    func pinClickIsInternal() async {
        await translateDraftInCompose()
        let selection = NSRange(location: 2, length: 3)
        compose.sourceView.setSelectedRange(selection)
        let requests = composeModel.session.startedRequestCount
        let reads = coordinator.pasteboard.contentReadCount
        let count = testPasteboard.changeCount
        let round = composeModel.round
        let source = composeModel.sourceApp
        #expect(source != nil)
        #expect(composeModel.hasCurrentReceipt)

        for expected in [true, false] {
            Live.click(at: pinPoint, in: compose.panel)
            await eventually { compose.pin.isPinned == expected }
            #expect(compose.pin.isPinned == expected)
            #expect(coordinator.preferences.isPinned(.compose) == expected)
            #expect(!coordinator.preferences.isPinned(.reading))
            #expect(compose.panel.isKeyWindow)
            #expect(compose.panel.firstResponder === compose.sourceView)
            #expect(compose.sourceView.selectedRange() == selection)
            #expect(composeModel.round == round)
            #expect(composeModel.sourceApp === source)
            #expect(composeModel.hasCurrentReceipt)
            #expect(composeModel.footer.action == .returnToSource)
            #expect(composeModel.session.startedRequestCount == requests)
            #expect(coordinator.pasteboard.contentReadCount == reads)
            #expect(testPasteboard.changeCount == count)
        }

        // While a translation is running the click does not cancel it either.
        composeModel.performCommandReturn()
        #expect(composeModel.session.isInFlight)
        Live.click(at: pinPoint, in: compose.panel)
        await eventually { compose.pin.isPinned }
        #expect(composeModel.session.startedRequestCount == requests + 1)
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        #expect(composeModel.hasCurrentReceipt)

        // A pinned panel still collapses and hands back on Return.
        Live.press(kVK_Return, in: compose.panel)
        #expect(!compose.panel.isVisible)
        #expect(!composeModel.round.isOpen)
        #expect(composeModel.sourceApp == nil)
    }

    @Test("With system Pinyin, clicking the pin keeps the composition", .enabled { await Live.canUsePinyin })
    func pinClickKeepsComposition() async {
        let restoreInputSource = await Live.usePinyin()
        defer { restoreInputSource() }
        coordinator.showCompose()
        // A key in the same turn as the summon can bypass the input method.
        await settle()
        let view = compose.sourceView
        Live.press(kVK_ANSI_N, in: compose.panel)
        Live.press(kVK_ANSI_I, in: compose.panel)
        await eventually { view.hasMarkedText() && view.string == "ni" }

        Live.click(at: pinPoint, in: compose.panel)
        await eventually { compose.pin.isPinned }
        #expect(compose.pin.isPinned)
        #expect(view.hasMarkedText())
        #expect(view.string == "ni")
        #expect(compose.panel.firstResponder === view)

        // The composition goes on: Space picks a candidate.
        Live.press(kVK_Space, in: compose.panel)
        await eventually { !view.hasMarkedText() }
        #expect(ComposeGate.evaluate(view.string) == .translatable)
    }

    // MARK: W04

    @Test("W04: with a shortcut disabled or rebound, both windows still open from the menu actions")
    func menuEntriesWithoutShortcuts() async {
        let hotKeys = coordinator.hotKeys
        hotKeys.disable(.compose)
        hotKeys.disable(.reading)
        #expect(hotKeys.registeredCombo(for: .compose) == nil)
        #expect(hotKeys.registeredCombo(for: .reading) == nil)

        coordinator.showCompose()
        #expect(compose.panel.isKeyWindow)
        await showReading()
        #expect(reading.window.isKeyWindow)

        // Rebinding registers a different real combination with the system.
        let custom = KeyCombo(keyCode: kVK_ANSI_E, modifiers: [.control, .option, .command])
        #expect(hotKeys.rebind(.compose, to: custom) == .success(()))
        #expect(hotKeys.status(for: .compose) == .registered)
        #expect(hotKeys.rebind(.reading, to: custom) == .failure(.duplicate(.compose)))
        #expect(hotKeys.restoreDefault(.reading) == .success(()))
        #expect(hotKeys.restoreDefault(.compose) == .success(()))
        #expect(hotKeys.registeredCombo(for: .compose) == HotKeyAction.compose.defaultCombo)
    }

    @Test(
        "W04: a default shortcut owned exclusively by another process is reported and can be replaced",
        .enabled(if: Live.expectsHotKeyConflict)
    )
    func externalHotKeyConflict() {
        let hotKeys = coordinator.hotKeys
        #expect(hotKeys.status(for: .compose) == .failed(OSStatus(eventHotKeyExistsErr)))
        #expect(hotKeys.registeredCombo(for: .compose) == nil)
        #expect(hotKeys.hasRegistrationFailure)
        #expect(hotKeys.status(for: .reading) == .registered)

        // The menu bar action still opens the window.
        coordinator.showCompose()
        #expect(compose.panel.isKeyWindow)

        let custom = KeyCombo(keyCode: kVK_ANSI_E, modifiers: [.control, .option, .command])
        #expect(hotKeys.rebind(.compose, to: custom) == .success(()))
        #expect(hotKeys.status(for: .compose) == .registered)
        #expect(!hotKeys.hasRegistrationFailure)

        // The default is still taken, so restoring it fails and the working shortcut stays.
        #expect(hotKeys.restoreDefault(.compose) == .failure(.registrationFailed(OSStatus(eventHotKeyExistsErr))))
        #expect(hotKeys.registeredCombo(for: .compose) == custom)
        hotKeys.disable(.compose)
    }

    // MARK: F01

    @Test("F01: the style survives closing the panel, a new launch, a model switch and clearing both windows")
    func stylePersistence() {
        let defaults = coordinator.preferences.defaults
        #expect(composeModel.style == .natural)
        coordinator.showCompose()

        for style in ComposeStyle.allCases.reversed() {
            composeModel.selectStyle(style)
            #expect(composeModel.style == style)
            #expect(defaults.string(forKey: "composeStyleID") == style.rawValue)
        }
        composeModel.selectStyle(.formal)

        compose.dismiss()
        coordinator.showCompose()
        #expect(composeModel.style == .formal)

        coordinator.services.select(SampleServices.otherModel, for: .compose)
        coordinator.clearAllWindows()
        #expect(composeModel.style == .formal)

        // A second coordinator on the same store stands in for quitting and relaunching.
        let relaunched = AppCoordinator(environment: .mock(defaults: defaults, pasteboard: testPasteboard))
        #expect(relaunched.composeModel.style == .formal)

        for invalid in ["unrecognized", ""] {
            defaults.set(invalid, forKey: "composeStyleID")
            let fallback = AppCoordinator(environment: .mock(defaults: defaults, pasteboard: testPasteboard))
            #expect(fallback.composeModel.style == .natural)
        }
        defaults.removeObject(forKey: "composeStyleID")
        let firstLaunch = AppCoordinator(environment: .mock(defaults: defaults, pasteboard: testPasteboard))
        #expect(firstLaunch.composeModel.style == .natural)
    }

    /// Points in the compose panel's top bar, measured from the bottom-left of the panel.
    private func topBarPoint(x: CGFloat) -> NSPoint {
        NSPoint(x: x, y: compose.panel.frame.height - ComposeMetrics.topBarHeight / 2)
    }

    private var styleMenuPoint: NSPoint { topBarPoint(x: 235) }
    private var modelMenuPoint: NSPoint { topBarPoint(x: 355) }
    private var pinPoint: NSPoint { topBarPoint(x: 459) }

    @Test("F01: Tab and Space operate the style menu and pin with macOS Keyboard Navigation",
          .enabled { await NSApplication.shared.isFullKeyboardAccessEnabled }, arguments: [false, true])
    func topBarKeyboardNavigation(withTranslation: Bool) async throws {
        let panel = compose.panel
        let editor = compose.sourceView
        if withTranslation {
            await translateDraftInCompose()
            try #require(composeModel.hasCurrentReceipt)
            editor.setSelectedRange(NSRange(location: 2, length: 3))
        } else {
            coordinator.showCompose()
        }
        try #require(await eventually { panel.isKeyWindow && panel.firstResponder === editor })
        await settle()
        let selection = editor.selectedRange()
        let round = composeModel.round
        let source = composeModel.sourceApp
        let requests = composeModel.session.startedRequestCount
        let changes = testPasteboard.changeCount

        // Empty panel: Open Reader, style, model, pin, settings. After translation
        // go backwards from the editor to avoid the output and footer controls.
        func tab(_ count: Int) async throws {
            for _ in 0..<count {
                Live.press(kVK_Tab, modifiers: withTranslation ? .shift : [], in: panel)
                await settle()
                // Keep Swift Testing from reflecting the entire AppKit responder chain.
                let moved = panel.isKeyWindow && panel.firstResponder !== editor
                try #require(moved)
            }
        }
        func space() {
            Live.press(kVK_Space, in: panel)
            NSApp.sendEvent(Live.keyEvent(kVK_Space, keyDown: false))
        }

        try await tab(withTranslation ? 4 : 2)
        var styles: [String] = []
        let probe = MenuProbe { menu in
            styles = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title)
            Live.postKey(kVK_Escape)
            return false
        }
        space()
        try #require(await eventually { probe.didOpen && probe.didClose && panel.firstResponder === editor })
        await settle()
        #expect(styles == ComposeStyle.allCases.map(\.title))
        #expect(composeModel.style == .natural)
        #expect(editor.selectedRange() == selection)

        try await tab(withTranslation ? 2 : 4)
        for pinned in [true, false] {
            space()
            try #require(await eventually { compose.pin.isPinned == pinned })
            await settle()
            #expect(coordinator.preferences.isPinned(.compose) == pinned)
        }
        #expect(panel.isKeyWindow)
        #expect(editor.string == (withTranslation ? draft : ""))
        #expect(editor.selectedRange() == selection)
        #expect(composeModel.sourceApp === source)
        #expect(composeModel.round == round)
        #expect(composeModel.hasCurrentReceipt == withTranslation)
        #expect(composeModel.session.startedRequestCount == requests)
        #expect(testPasteboard.changeCount == changes)
    }

    @Test("F01: the style menu lists the five styles with the current one checked; opening, cancelling or reselecting changes nothing")
    func styleMenuContent() async throws {
        await translateDraftInCompose()
        let requests = composeModel.session.startedRequestCount
        let writes = composeModel.clipboardWriteCount
        let source = composeModel.sourceApp
        #expect(composeModel.hasCurrentReceipt)

        var titles: [String] = []
        var checked: [String] = []
        var panelWasKey = false
        let opened = await Live.openMenu(at: styleMenuPoint, in: compose.panel) { menu in
            let items = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }
            titles = items.map(\.title)
            checked = items.filter { $0.state == .on }.map(\.title)
            panelWasKey = compose.panel.isKeyWindow
            for window in NSApp.windows where window.isVisible && String(describing: type(of: window)).contains("Menu") {
                _ = try? WindowSnapshot.save(window, name: "compose-style-menu", backdrop: NSColor(calibratedWhite: 0.9, alpha: 1))
            }
            return true
        }
        #expect(opened)
        #expect(titles == ComposeStyle.allCases.map(\.title))
        #expect(checked == [ComposeStyle.natural.title])
        // Using this window's menu is not leaving the window.
        #expect(panelWasKey)
        #expect(composeModel.sourceApp === source)

        // Reselecting the current style.
        await Live.openMenu(at: styleMenuPoint, in: compose.panel) { menu in
            if let index = menu.items.firstIndex(where: { $0.title == ComposeStyle.natural.title }) {
                menu.performActionForItem(at: index)
            }
            return true
        }
        await settle()

        #expect(composeModel.style == .natural)
        #expect(composeModel.session.phase == .completed)
        #expect(composeModel.hasCurrentReceipt)
        #expect(compose.outputView.string == translation)
        #expect(composeModel.session.startedRequestCount == requests)
        #expect(composeModel.clipboardWriteCount == writes)
        #expect(compose.panel.isKeyWindow)
        #expect(compose.panel.firstResponder === compose.sourceView)
        #expect(compose.sourceView.string == draft)
    }

    @Test("F01: a style is chosen with the mouse or with the arrow keys and Return; Esc only closes the menu")
    func styleMenuSelection() async {
        coordinator.showCompose()
        compose.sourceView.insertText(draft, replacementRange: noRange)
        let defaults = coordinator.preferences.defaults

        // Mouse: pick Formal.
        await Live.openMenu(at: styleMenuPoint, in: compose.panel) { menu in
            if let index = menu.items.firstIndex(where: { $0.title == ComposeStyle.formal.title }) {
                menu.performActionForItem(at: index)
            }
            return true
        }
        await eventually { composeModel.style == .formal }
        #expect(composeModel.style == .formal)
        #expect(defaults.string(forKey: "composeStyleID") == "formal")
        #expect(compose.panel.isKeyWindow)
        #expect(compose.panel.firstResponder === compose.sourceView)

        // The menu now checks the new style.
        var checked: [String] = []
        await Live.openMenu(at: styleMenuPoint, in: compose.panel) { menu in
            checked = menu.items.filter { $0.state == .on }.map(\.title)
            return true
        }
        #expect(checked == [ComposeStyle.formal.title])

        // Keyboard: Esc closes the menu and nothing else.
        await Live.openMenu(at: styleMenuPoint, in: compose.panel) { _ in
            Live.postKey(kVK_Escape)
            return false
        }
        await settle()
        #expect(compose.panel.isVisible)
        #expect(composeModel.round.isOpen)
        #expect(composeModel.style == .formal)

        // Keyboard: arrow down to an item and confirm with Return.
        await Live.openMenu(at: styleMenuPoint, in: compose.panel) { _ in
            Live.postKey(kVK_DownArrow)
            Live.postKey(kVK_DownArrow)
            Live.postKey(kVK_Return)
            return false
        }
        await eventually { composeModel.style != .formal }
        #expect(composeModel.style != .formal)
        #expect(defaults.string(forKey: "composeStyleID") == composeModel.style.rawValue)
        #expect(compose.panel.isVisible)
        #expect(compose.sourceView.string == draft)
        print("DUOLOOM-MEASURE style chosen with Down, Down, Return: \(composeModel.style.rawValue)")
    }

    @Test("F01: after a menu of the top bar closes, pasting goes to the draft, also with text in the translation selected", arguments: [
        "another style", "Esc", "model menu",
    ])
    func menusReturnToTheDraft(_ way: String) async {
        await translateDraftInCompose()
        let panel = compose.panel, source = compose.sourceView, output = compose.outputView
        source.setSelectedRange(NSRange(location: draftRange.length, length: 0))
        output.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(panel.makeFirstResponder(output))

        let opened = await Live.openMenu(at: way == "model menu" ? modelMenuPoint : styleMenuPoint, in: panel) { menu in
            if way == "another style", let index = menu.items.firstIndex(where: { $0.title == ComposeStyle.formal.title }) {
                menu.performActionForItem(at: index)
            }
            if way == "Esc" { Live.postKey(kVK_Escape) }
            return way != "Esc"
        }
        #expect(opened)
        #expect((composeModel.style == .formal) == (way == "another style"))
        #expect(panel.isKeyWindow && panel.firstResponder === source)
        #expect(source.selectedRange() == NSRange(location: draftRange.length, length: 0))
        testPasteboard.clearContents()
        testPasteboard.setString("另外，谢谢。", forType: .string)
        #expect(NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil))
        #expect(source.string == draft + "另外，谢谢。")
    }

    @Test("The context menu of the translation leaves the selection and the focus there, to copy again with ⌘C")
    func contextMenuKeepsTheSelection() async throws {
        await translateDraftInCompose()
        let panel = compose.panel, output = compose.outputView
        output.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(panel.makeFirstResponder(output))
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: output.convert(NSPoint(x: 20, y: 12), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1
        ))
        let menu = try #require(output.menu(for: event))
        let probe = MenuProbe { _ in true }
        NSMenu.popUpContextMenu(menu, with: event, for: output)
        #expect(await eventually { probe.didOpen && probe.didClose })
        await settle()
        #expect(panel.isKeyWindow && panel.firstResponder === output)
        #expect(output.selectedRange() == NSRange(location: 0, length: 4))
    }

    @Test("F01: the style menu is left of the model menu; switching the model keeps the style and the other window's model")
    func modelMenu() async {
        composeModel.selectStyle(.casual)
        await translateDraftInCompose()
        let readingModelOption = coordinator.services.model(for: .reading)

        var titles: [String] = []
        var checked: [String] = []
        await Live.openMenu(at: modelMenuPoint, in: compose.panel) { menu in
            titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
            checked = menu.items.filter { $0.state == .on }.map(\.title)
            if let index = menu.items.firstIndex(where: { $0.title.contains("deepseek-v4-pro") }) {
                menu.performActionForItem(at: index)
            }
            return true
        }
        #expect(titles.contains("OpenAI · api.openai.com"))
        #expect(titles.contains("GPT-6.1 Terra (gpt-6.1-terra)"))
        #expect(titles.last == "Manage Services…")
        #expect(checked == ["GPT-6 Luna (gpt-6-luna)"])

        await eventually { coordinator.services.model(for: .compose)?.modelID == "deepseek-v4-pro" }
        #expect(coordinator.services.model(for: .compose)?.modelID == "deepseek-v4-pro")
        #expect(coordinator.services.model(for: .reading) == readingModelOption)
        #expect(composeModel.style == .casual)
        #expect(composeModel.footer.status == .info("Model changed"))
        #expect(compose.sourceView.string == draft)
    }

    @Test("The compose panel's buttons work with the mouse: open the reading window, copy, return")
    func composeButtons() async {
        await translateDraftInCompose()
        #expect(composeModel.hasCurrentReceipt)

        // The icon next to the title only opens the reading window: no text is moved.
        Live.click(at: topBarPoint(x: 84), in: compose.panel)
        await eventually { reading.window.isKeyWindow }
        #expect(reading.window.isVisible)
        #expect(reading.sourceView.string.isEmpty)
        #expect(reading.outputView.string.isEmpty)
        #expect(compose.sourceView.string == draft)
        #expect(compose.outputView.string == translation)
        #expect(compose.panel.isVisible)
        let source = composeModel.sourceApp as? NSRunningApplication
        reading.window.close()

        // The panel gets the keyboard back as it was. Its button still leads to the app before.
        #expect(await eventually { compose.panel.isKeyWindow })
        #expect(source != nil)
        #expect(composeModel.footer.action == .returnToSource)
        Live.click(at: NSPoint(x: 455, y: ComposeMetrics.bottomBarHeight / 2), in: compose.panel)
        await eventually { !compose.panel.isVisible }
        #expect(!compose.panel.isVisible)
        #expect(await eventually { NSWorkspace.shared.frontmostApplication == source })
    }

    @Test("F02, U02: switching style in the open panel translates again in the same place and copies the result")
    func styleSwitchInPanel() async throws {
        await translateDraftInCompose()
        let requests = composeModel.session.startedRequestCount
        let writes = composeModel.clipboardWriteCount
        let count = testPasteboard.changeCount
        let frame = compose.panel.frame

        composeModel.selectStyle(.formal)
        #expect(composeModel.session.startedRequestCount == requests + 1)
        #expect(compose.sourceView.string == draft)
        #expect(compose.outputView.string.isEmpty)
        #expect(composeModel.footer.action == .stop)
        #expect(testPasteboard.changeCount == count)
        #expect(compose.panel.isKeyWindow)
        #expect(compose.panel.firstResponder === compose.sourceView)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(compose.panel.frame == frame)
        try WindowSnapshot.save(compose.panel, name: "compose-style-switched", backdrop: backdrop)

        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        #expect(compose.outputView.string == "Please refrain from merging this pull request until CI has passed.")
        #expect(composeModel.session.startedRequestCount == requests + 1)
        #expect(composeModel.clipboardWriteCount == writes + 1)
        #expect(composeModel.hasCurrentReceipt)

        // A draft that comes back is not handled yet: the style is for the next text. Return
        // translates once with the new style.
        compose.dismiss()
        coordinator.showCompose()
        await eventually { compose.panel.isKeyWindow }
        composeModel.selectStyle(.casual)
        try? await Task.sleep(for: .milliseconds(700))
        #expect(composeModel.footer.status == .info("Style changed"))
        #expect(composeModel.footer.action == .retranslate)
        #expect(composeModel.session.startedRequestCount == requests + 1)
        Live.press(kVK_Return, in: compose.panel)
        Live.press(kVK_Return, modifiers: .command, in: compose.panel)
        #expect(compose.panel.isVisible)
        #expect(composeModel.session.startedRequestCount == requests + 2)
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        #expect(composeModel.clipboardWriteCount == writes + 2)

        // The reading window has no style and is unaffected.
        #expect(readingModel.session.requestContext().style == nil)
    }

    @Test("U01: the panel's controls look active while it has the keyboard, although DuoLoom is not the active app")
    func controlsFollowTheKeyboard() async throws {
        final class Log { var state: ControlActiveState? }
        struct Probe: View {
            let log: Log
            @Environment(\.controlActiveState) private var state
            var body: some View {
                Color.clear.onChange(of: state, initial: true) { log.state = state }
            }
        }
        let log = Log(), probe = NSHostingView(rootView: Probe(log: log))
        compose.panel.contentView?.addSubview(probe)
        defer { probe.removeFromSuperview() }
        coordinator.showCompose()
        #expect(await eventually { compose.panel.isKeyWindow && log.state == .key })
        await translateDraftInCompose()
        try await Task.sleep(for: .milliseconds(300))
        try await WindowSnapshot.captureOnScreen(compose.panel, name: "screen-compose-key")
        compose.panel.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(300))
        try await WindowSnapshot.captureOnScreen(compose.panel, name: "screen-compose-key-dark")
        compose.panel.appearance = nil
        await showReading()
        #expect(await eventually { log.state == .inactive })
        try await Task.sleep(for: .milliseconds(300))
        try await WindowSnapshot.captureOnScreen(compose.panel, name: "screen-compose-inactive")
    }

    // MARK: Leaving, hiding and copying (M2)

    @Test("When the app is hidden both windows' work is cancelled; the compose round stays open and comes back as it was, ready to be submitted", arguments: [false, true])
    func systemHide(isEmpty: Bool) async {
        await showReading()
        reading.sourceView.insertText("Hello world", replacementRange: noRange)
        reading.sourceView.setSelectedRange(NSRange(location: 2, length: 3))
        coordinator.showCompose()
        if !isEmpty {
            compose.sourceView.insertText(draft, replacementRange: noRange)
            compose.sourceView.setSelectedRange(NSRange(location: 2, length: 3))
        }
        let requests = (composeModel.session.startedRequestCount, readingModel.session.startedRequestCount)
        let roundID = composeModel.round.id

        NSApp.hide(nil)
        await eventually { NSApp.isHidden }
        #expect(NSApp.isHidden)
        await settle()
        #expect(!compose.panel.isVisible)
        #expect(composeModel.round.id == roundID)
        #expect(composeModel.sourceApp == nil)
        try? await Task.sleep(for: .milliseconds(700))
        #expect(composeModel.session.startedRequestCount == requests.0)
        #expect(readingModel.session.startedRequestCount == requests.1)
        #expect(readingModel.session.phase == .stale(.interrupted))

        coordinator.showCompose()
        await eventually { compose.panel.isKeyWindow }
        #expect(compose.panel.isVisible)
        #expect(composeModel.round.id == roundID)
        #expect(composeModel.sourceApp == nil)
        #expect(compose.sourceView.string == (isEmpty ? "" : draft))
        if !isEmpty { #expect(compose.sourceView.selectedRange() == NSRange(location: 2, length: 3)) }

        // The reading window is still open as well: its shortcut only brings it back.
        NSApp.hide(nil)
        await eventually { NSApp.isHidden }
        await showReading()
        #expect(compose.panel.isVisible)
        #expect(!compose.panel.isFloatingPanel)
        #expect(reading.sourceView.selectedRange() == NSRange(location: 2, length: 3))

        coordinator.showCompose()
        compose.sourceView.selectAll(nil)
        submit(draft + "。")
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        #expect(composeModel.footer.action == .collapse)
        #expect(testPasteboard.string(forType: .string) == compose.outputView.string)
    }

    @Test("Leaving for the reading window while system Pinyin is composing keeps the round and starts no new text on return", .enabled { await Live.canUsePinyin })
    func leaveWhileComposing() async {
        let restoreInputSource = await Live.usePinyin()
        defer { restoreInputSource() }
        coordinator.showCompose()
        // A key in the same turn as the summon can bypass the input method.
        await settle()
        Live.press(kVK_ANSI_N, in: compose.panel)
        Live.press(kVK_ANSI_I, in: compose.panel)
        await eventually { compose.sourceView.hasMarkedText() }
        #expect(compose.sourceView.hasMarkedText())
        #expect(composeModel.session.isComposing)
        let round = composeModel.round.id

        await showReading()
        await settle()
        #expect(composeModel.sourceApp != nil)
        coordinator.showCompose()
        #expect(await eventually { compose.panel.isKeyWindow })
        #expect(composeModel.round.id == round)
    }

    @Test("C02: ⌘C on the translation copies the selection and the bar drops the copied state at once")
    func copySelectionShortcut() async {
        let generalCount = NSPasteboard.general.changeCount
        await translateDraftInCompose()
        #expect(composeModel.footer.status == .success("Copied"))
        compose.panel.makeFirstResponder(compose.outputView)
        compose.outputView.setSelectedRange(NSRange(location: 0, length: 6))
        Live.press(kVK_ANSI_C, modifiers: .command, in: compose.panel)
        #expect(testPasteboard.string(forType: .string) == "Please")
        #expect(composeModel.receipt == nil)
        #expect(composeModel.footer.action == .copy)

        Live.press(kVK_Return, in: compose.panel)
        #expect(compose.panel.isVisible)
        Live.press(kVK_ANSI_C, modifiers: [.command, .shift], in: compose.panel)
        #expect(testPasteboard.string(forType: .string) == translation)
        #expect(composeModel.footer.status == .success("Copied"))
        #expect(NSPasteboard.general.changeCount == generalCount)
    }

    @Test("B13: when the source app quits, the button changes to Dismiss")
    func sourceQuits() async throws {
        await translateDraftInCompose()
        let source = try #require(composeModel.sourceApp as? NSRunningApplication)
        #expect(composeModel.footer.action == .returnToSource)
        // The notification is simulated. The other app keeps running.
        func post(_ app: NSRunningApplication) {
            NSWorkspace.shared.notificationCenter.post(
                name: NSWorkspace.didTerminateApplicationNotification, object: NSWorkspace.shared,
                userInfo: [NSWorkspace.applicationUserInfoKey: app]
            )
        }
        post(.current)
        #expect(composeModel.footer.action == .returnToSource)
        post(source)
        #expect(composeModel.footer.action == .collapse)
        #expect(composeModel.hasCurrentReceipt)
    }

    @Test("U04: the tabs are in the title bar, a service opens in its row, and deleting it has to be confirmed")
    func settingsTabsAndDeletion() async throws {
        let controller = coordinator.settingsController, settings = controller.window
        let list = controller.navigation.services, profile = SampleServices.openAI
        coordinator.showSettings(.general)
        await eventually { settings.isKeyWindow }
        try? await Task.sleep(for: .milliseconds(400))
        #expect(!list.showsDataNote)
        func form(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap(form).first
        }
        // Scrolled, the settings do not run in below the window's controls.
        let scroll = try #require(settings.contentView.flatMap(form))
        #expect(scroll.convert(scroll.bounds, to: nil).maxY <= settings.contentLayoutRect.maxY)
        func click(_ x: CGFloat, fromTop y: CGFloat) async {
            Live.click(at: NSPoint(x: x, y: settings.frame.height - y), in: settings)
            try? await Task.sleep(for: .milliseconds(300))
        }
        try await WindowSnapshot.captureOnScreen(settings, name: "screen-settings-general")
        await click(settings.frame.width / 2 + 35, fromTop: 26)
        #expect(controller.navigation.tab == .services)
        // A row opens and closes without a request; so does the note.
        await click(200, fromTop: 280)
        #expect(list.openID == profile.id)
        try await WindowSnapshot.captureOnScreen(settings, name: "screen-settings-services")
        #expect(coordinator.connectionTester.summary(of: profile) == nil)

        // The models of a window are grouped by service; those to test are listed by their whole ID.
        func menuTitles(_ x: CGFloat, fromTop y: CGFloat) async -> [String] {
            var titles: [String] = []
            let opened = await Live.openMenu(at: NSPoint(x: x, y: settings.frame.height - y), in: settings) { menu in
                titles = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title)
                return true
            }
            #expect(opened)
            return titles
        }
        let models = await menuTitles(530, fromTop: 118)
        #expect(models == [
            "OpenAI · api.openai.com", "GPT-6 Luna", "GPT-6.1 Terra", "GPT-6.2 Sol", "DeepSeek · api.deepseek.com", "Flash", "V4 Pro",
        ])
        #expect(await menuTitles(60, fromTop: 332) == profile.models.map(\.modelID))

        func button(_ title: String, in window: NSWindow) -> NSButton? {
            func find(in view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.title == title { return button }
                return view.subviews.lazy.compactMap(find).first
            }
            return window.contentView.flatMap(find)
        }
        await click(520, fromTop: 332)
        try #require(await eventually { settings.attachedSheet != nil })
        let editor = try #require(settings.attachedSheet)
        try? await Task.sleep(for: .milliseconds(400))
        for answer in ["Cancel", "Delete"] {
            Live.click(at: NSPoint(x: 75, y: 30), in: editor)
            try #require(await eventually { editor.attachedSheet != nil })
            try? await Task.sleep(for: .milliseconds(300))
            let question = try #require(editor.attachedSheet)
            #expect(coordinator.services.profile(profile.id) != nil)
            try #require(button(answer, in: question)).performClick(nil)
            await eventually { editor.attachedSheet == nil }
            await settle()
            #expect((coordinator.services.profile(profile.id) == nil) == (answer == "Delete"))
        }
        #expect(await eventually { settings.attachedSheet == nil })
        settings.close()
    }

    @Test("P06: clearing both windows from the settings empties them and starts the round again without a return target")
    func clearBothWindows() async {
        await translateDraftInCompose()
        let count = testPasteboard.changeCount
        await showReading()
        reading.sourceView.insertText("Hello", replacementRange: noRange)
        coordinator.showSettings()
        coordinator.clearAllWindows()
        try? await Task.sleep(for: .milliseconds(700))
        for (source, output) in [(compose.sourceView, compose.outputView), (reading.sourceView, reading.outputView)] {
            #expect(source.string.isEmpty)
            #expect(output.string.isEmpty)
            #expect(source.undoManager?.canUndo != true)
        }
        #expect(composeModel.round.isOpen)
        #expect(composeModel.sourceApp == nil)
        #expect(composeModel.session.phase == .empty)
        #expect(readingModel.session.phase == .empty)
        #expect(testPasteboard.changeCount == count)
        #expect(testPasteboard.string(forType: .string) == translation)
    }

    // MARK: Renders for visual review

    @Test("Render the windows in light and dark appearance for visual review")
    func snapshots() async throws {
        let darkBackdrop = NSColor(calibratedRed: 0.16, green: 0.17, blue: 0.24, alpha: 1)
        coordinator.showCompose()
        try WindowSnapshot.save(compose.panel, name: "compose-empty", backdrop: backdrop)

        submit(draft)
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        compose.panel.appearance = NSAppearance(named: .darkAqua)
        try? await Task.sleep(for: .milliseconds(200))
        try WindowSnapshot.save(compose.panel, name: "compose-copied-dark", backdrop: darkBackdrop)

        // The old translation while the draft is edited, in both appearances.
        compose.sourceView.setSelectedRange(NSRange(location: draftRange.length, length: 0))
        compose.sourceView.insertText("谢谢。", replacementRange: noRange)
        try? await Task.sleep(for: .milliseconds(200))
        try await WindowSnapshot.captureOnScreen(compose.panel, name: "screen-compose-outdated-dark")
        compose.panel.appearance = nil
        try? await Task.sleep(for: .milliseconds(200))
        try await WindowSnapshot.captureOnScreen(compose.panel, name: "screen-compose-outdated")

        // The longest labels: style, a model name that has to give way, a two-line status
        // and several lines of text.
        compose.pin.toggle()
        composeModel.selectStyle(.academic)
        coordinator.services.select(try await WindowSnapshot.longModel(in: coordinator.services), for: .compose)
        compose.sourceView.replaceAllText(
            with: "请先检查这个模块有没有内存泄漏，等我确认后再修改代码。\n如果需要，顺便看一下启动时的日志。\n改完以后再跑一遍全部测试。", cause: .paste
        )
        _ = composeModel.performReturn()
        await eventually(timeout: .seconds(6)) { composeModel.session.phase == .completed }
        testPasteboard.clearContents()
        _ = composeModel.performReturn()
        try WindowSnapshot.save(compose.panel, name: "compose-long-labels", backdrop: backdrop)

        await showReading()
        // Earlier tests moved the divider; the renders show the default, even split.
        let splitView = try #require(reading.sourceView.enclosingScrollView?.superview?.superview as? NSSplitView)
        splitView.setPosition(((splitView.bounds.width - splitView.dividerThickness) / 2).rounded(), ofDividerAt: 0)
        coordinator.services.select(SampleServices.selection[.reading]!, for: .reading)
        reading.sourceView.replaceAllText(with: MockTranslationProvider.readingDemoSource, cause: .paste)
        await eventually(timeout: .seconds(6)) { readingModel.session.phase == .completed }
        try WindowSnapshot.save(reading.window, name: "reading-translated")
        try await WindowSnapshot.captureOnScreen(reading.window, name: "screen-reading-key")
        reading.window.appearance = NSAppearance(named: .darkAqua)
        try? await Task.sleep(for: .milliseconds(200))
        try WindowSnapshot.save(reading.window, name: "reading-translated-dark")
        reading.window.appearance = nil

        try await WindowSnapshot.saveMinimumReading(reading, services: coordinator.services)

        coordinator.showSettings()
        let settings = try #require(NSApp.windows.first { $0.title == "DuoLoom Settings" })
        await eventually { settings.isKeyWindow }
        try? await Task.sleep(for: .milliseconds(300))
        try WindowSnapshot.save(settings, name: "settings")
        settings.close()
    }
}
