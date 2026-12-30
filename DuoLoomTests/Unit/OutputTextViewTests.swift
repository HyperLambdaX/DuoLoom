import AppKit
import Carbon.HIToolbox
import Testing
@testable import DuoLoom

/// Exercise the real output-to-draft forwarding path without showing the panel.
@Suite("Return in the compose translation (SPEC §2.3)")
struct OutputTextViewTests {
    private let provider = ScriptedProvider()
    private let scheduler = ManualScheduler()
    private let pasteboard = FakePasteboard()
    private let sourceApp = FakeSourceApp()
    private let controller: ComposePanelController

    init() {
        let preferences = Preferences(defaults: makeDefaults())
        let services = makeServices()
        let model = ComposeModel(
            preferences: preferences, pasteboard: pasteboard, services: services,
            provider: provider, scheduler: scheduler
        )
        controller = ComposePanelController(
            model: model, services: services, preferences: preferences, activation: AppActivation(),
            openReading: {}, openSettings: { _ in }
        )
        model.isOperationTarget = { true }
        model.panelDidOpen(sourceApp: sourceApp)
        controller.sourceView.replaceAllText(with: "原文", cause: .edit)
    }

    private func pressReturn(_ modifiers: NSEvent.ModifierFlags, keypad: Bool = false, isHeld: Bool = false) throws {
        let panel = controller.panel
        try #require(panel.makeFirstResponder(controller.outputView))
        let characters = keypad ? "\u{3}" : "\r"
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: keypad ? modifiers.union(.numericPad) : modifiers,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: isHeld,
            keyCode: UInt16(keypad ? kVK_ANSI_KeypadEnter : kVK_Return)
        ))
        controller.outputView.keyDown(with: event)
    }

    private func finishTranslation() async throws {
        try pressReturn([])
        provider.send("Source")
        provider.finish()
        await eventually { controller.model.session.phase == .completed }
        try #require(controller.model.hasCurrentReceipt)
    }

    @Test("A line break after copying edits the draft and leaves the round open",
          arguments: [NSEvent.ModifierFlags.shift, .option], [false, true])
    func lineBreakAfterCopy(modifiers: NSEvent.ModifierFlags, keypad: Bool) async throws {
        try await finishTranslation()
        controller.sourceView.setSelectedRange(NSRange(location: 1, length: 0))
        try pressReturn(modifiers, keypad: keypad)

        #expect(controller.panel.firstResponder === controller.sourceView)
        #expect(controller.sourceView.string == "原\n文")
        #expect(controller.outputView.string == "Source" && controller.outputView.isOutdated)
        #expect(controller.model.receipt == nil)
        #expect(controller.model.round.isOpen)
        #expect(controller.model.sourceApp === sourceApp)
        #expect(sourceApp.activationCount == 0)
        #expect(pasteboard.writes == ["Source"])
        #expect(provider.requests.count == 1)
        #expect(controller.model.session.phase == .ready)
    }

    @Test("Shift-Return breaks the line and submits nothing; Return then submits the whole draft")
    func lineBreakBeforeSubmitting() throws {
        controller.sourceView.setSelectedRange(NSRange(location: 1, length: 0))
        try pressReturn(.shift)
        scheduler.advance(by: .seconds(5))
        #expect(provider.requests.isEmpty)
        try pressReturn([])
        #expect(provider.requests.map(\.sourceText) == ["原\n文"])
    }

    @Test("I01: a Return key held down submits once and does not close the panel when the translation arrives", arguments: [NSEvent.ModifierFlags(), .command])
    func heldReturn(modifiers: NSEvent.ModifierFlags) async throws {
        try pressReturn(modifiers)
        try pressReturn(modifiers, isHeld: true)
        provider.send("Source")
        provider.finish()
        await eventually { controller.model.session.phase == .completed }
        try pressReturn(modifiers, isHeld: true)
        #expect(provider.requests.count == 1)
        #expect(controller.model.round.isOpen)
        #expect(controller.model.hasCurrentReceipt)
        try pressReturn([])
        #expect(!controller.model.round.isOpen)
        #expect(sourceApp.activationCount == 1)
    }

    @Test("A line break replaces a selected draft like any other edit")
    func replaceSelection() throws {
        controller.sourceView.selectAll(nil)
        try pressReturn(.shift)
        #expect(controller.sourceView.string == "\n")
        #expect(controller.model.session.phase == .empty)
        #expect(controller.model.round.isOpen)
        scheduler.advance(by: .seconds(1))
        #expect(provider.requests.isEmpty)
    }

    @Test("Plain and Command Return keep their commands after copying",
          arguments: [NSEvent.ModifierFlags(), .command], [false, true])
    func returnCommands(modifiers: NSEvent.ModifierFlags, keypad: Bool) async throws {
        try await finishTranslation()
        try pressReturn(modifiers, keypad: keypad)
        #expect(controller.sourceView.string == "原文")
        #expect(controller.model.round.isOpen == modifiers.contains(.command))
        #expect(sourceApp.activationCount == (modifiers.contains(.command) ? 0 : 1))
        #expect(provider.requests.count == (modifiers.contains(.command) ? 2 : 1))
    }
}
