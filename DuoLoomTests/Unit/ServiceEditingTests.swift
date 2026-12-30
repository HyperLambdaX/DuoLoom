import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import DuoLoom

/// Answers only when it is told to, like a keychain that waits for the user.
private nonisolated final class SlowCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<CredentialIssue?, Never>?
    private var _saveCount = 0
    private var _deleteCount = 0

    var isAsked: Bool { lock.withLock { waiting != nil } }
    var saveCount: Int { lock.withLock { _saveCount } }
    var deleteCount: Int { lock.withLock { _deleteCount } }

    func answer(_ issue: CredentialIssue?) {
        lock.withLock { defer { waiting = nil }; return waiting }?.resume(returning: issue)
    }

    private func ask() async throws(CredentialIssue) {
        if let issue = await withCheckedContinuation({ continuation in lock.withLock { waiting = continuation } }) { throw issue }
    }

    func save(_ key: String, for binding: CredentialBinding) async throws(CredentialIssue) {
        lock.withLock { _saveCount += 1 }
        try await ask()
    }
    func key(for binding: CredentialBinding) async throws(CredentialIssue) -> String { "" }
    func delete(serviceID: UUID) async throws(CredentialIssue) {
        lock.withLock { _deleteCount += 1 }
        try await ask()
    }
}

@Suite("Service editor (U04, SPEC §2.5)")
struct ServiceEditingTests {
    private let credentials = SlowCredentialStore()
    private let services: ServiceStore
    private let editing: ServiceEditing

    init() {
        services = makeServices(credentials: credentials)
        editing = ServiceEditing(services: services, profile: SampleServices.openAI)
    }

    @Test("While the keychain works on a service, the editor says so and starts nothing else; after a failure everything typed is still there", arguments: [true, false])
    func busy(deletes: Bool) async {
        editing.draft.name = "Work"
        editing.draft.key = "sk-unused"
        let work = Task { deletes ? await editing.delete() : await editing.save() }
        #expect(await eventually { credentials.isAsked })
        #expect(editing.activity == (deletes ? .deleting : .saving))
        #expect(await !editing.save())
        #expect(await !editing.delete())
        #expect(editing.activity != nil && editing.problem == nil)
        credentials.answer(.denied)
        #expect(await !work.value)
        #expect(editing.activity == nil)
        #expect(editing.problem != nil)
        #expect(editing.draft.name == "Work" && editing.draft.key == "sk-unused")
        #expect(services.profile(SampleServices.openAI.id)?.name == "OpenAI")

        let again = Task { deletes ? await editing.delete() : await editing.save() }
        #expect(await eventually { credentials.isAsked })
        #expect(editing.problem == nil)
        credentials.answer(nil)
        #expect(await again.value)
        #expect(services.profile(SampleServices.openAI.id)?.name == (deletes ? nil : "Work"))
    }

    @Test("A model ID that is already in the list is not added and keeps the typed text")
    func duplicate() {
        let models = editing.draft.models
        editing.newModelID = " \(models[0].modelID) "
        #expect(editing.addModel() == .duplicate)
        #expect(editing.problem == "“\(models[0].modelID)” is listed twice.")
        #expect(editing.newModelID == " \(models[0].modelID) ")
        #expect(editing.draft.models == models)

        editing.newModelID = "gpt-next"
        #expect(editing.addModel() == .added)
        #expect(editing.problem == nil && editing.newModelID.isEmpty)
        #expect(editing.draft.models.last?.modelID == "gpt-next")
        #expect(editing.addModel() == .nothing)
    }

    /// SwiftUI draws the buttons itself, so the test uses their keys. The disabled buttons are visible in
    /// the renders only.
    @Test("A duplicate prevents saving; while saving or deleting neither Return nor Esc invokes a button", arguments: [false, true])
    func form(deletes: Bool) async throws {
        editing.newModelID = SampleServices.openAI.models[0].modelID
        editing.draft.name = "Work"
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 598), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ServiceEditor(editing: editing))
        try await Task.sleep(for: .milliseconds(200))
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
        }
        func areFieldsEnabled() -> Set<Bool> { Set(fields(in: window.contentView!).map(\.isEnabled)) }
        func pressReturn() -> Bool { window.performKeyEquivalent(with: Live.keyEvent(kVK_Return)) }
        func pressEscape() -> Bool { window.performKeyEquivalent(with: Live.keyEvent(kVK_Escape)) }

        #expect(pressReturn())
        #expect(await eventually { editing.problem != nil })
        #expect(editing.activity == nil && !credentials.isAsked)
        #expect(services.profile(SampleServices.openAI.id)?.name == "OpenAI")
        #expect(areFieldsEnabled() == [true])

        editing.newModelID = ""
        editing.draft.key = "sk-unused"
        await settle()
        if deletes {
            Task { await editing.delete() }
        } else {
            #expect(pressReturn())
        }
        #expect(await eventually { credentials.isAsked })
        #expect(await eventually { areFieldsEnabled() == [false] })
        // Wait for SwiftUI to drop the button shortcuts too, and verify repeated keys never
        // trigger a second credential call or dismiss the form.
        #expect(await eventually { !pressReturn() && !pressEscape() })
        _ = pressReturn()
        _ = pressEscape()
        await settle()
        #expect(credentials.saveCount == (deletes ? 0 : 1))
        #expect(credentials.deleteCount == (deletes ? 1 : 0))
        #expect(editing.activity == (deletes ? .deleting : .saving))
        #expect(window.contentView != nil)
        #expect(editing.draft.name == "Work" && editing.draft.key == "sk-unused")
        credentials.answer(.denied)
        #expect(await eventually { areFieldsEnabled() == [true] })
        #expect(editing.activity == nil && editing.problem != nil)
        #expect(editing.draft.name == "Work" && editing.draft.key == "sk-unused")
    }

    @Test("P1-01: removing the first, middle or last model from the form does not trigger an exclusivity crash")
    func removeModelsFromForm() async throws {
        editing.draft.models = [
            ModelConfiguration(modelID: "first-model"),
            ModelConfiguration(modelID: "middle-model"),
            ModelConfiguration(modelID: "last-model"),
        ]
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 598),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ServiceEditor(editing: editing))
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))

        func removeButtons() -> [NSButton] {
            func buttons(in view: NSView) -> [NSButton] {
                ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
            }
            // The borderless minus buttons sit in top-to-bottom order on the right side of the Models section.
            return buttons(in: window.contentView!)
                .filter { $0.title.isEmpty && $0.bounds.width < 30 && $0.convert($0.bounds, to: nil).minX > 400 }
                .sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        }

        // Remove middle, then first, then last through the real SwiftUI button actions.
        let initial = removeButtons()
        try #require(initial.count == 3)
        initial[1].performClick(nil)
        #expect(await eventually { editing.draft.models.map(\.modelID) == ["first-model", "last-model"] })

        #expect(await eventually { removeButtons().count == 2 })
        let afterMiddle = removeButtons()
        try #require(afterMiddle.count == 2)
        afterMiddle[0].performClick(nil)
        #expect(await eventually { editing.draft.models.map(\.modelID) == ["last-model"] })

        #expect(await eventually { removeButtons().count == 1 })
        let afterFirst = removeButtons()
        try #require(afterFirst.count == 1)
        afterFirst[0].performClick(nil)
        #expect(await eventually { editing.draft.models.isEmpty })
    }

    @Test("P2-04: saving a second service with the same name and normalized address prompts for a distinct name")
    func duplicateServiceRequiresDistinctName() async {
        let second = ServiceEditing(services: services, profile: nil)
        second.draft.name = " OpenAI "
        second.draft.key = "sk-second"
        #expect(await !second.save())
        #expect(!credentials.isAsked)
        #expect(second.lastIssue == .duplicateService("OpenAI"))
        #expect(second.problem?.contains("OpenAI Personal") == true)
        #expect(services.profiles.filter { $0.name == "OpenAI" }.count == 1)

        // Renaming lets the second account save normally.
        second.draft.name = "OpenAI Work"
        let saving = Task { await second.save() }
        #expect(await eventually { credentials.isAsked })
        credentials.answer(nil)
        #expect(await saving.value)
        #expect(services.profile(second.draft.id)?.name == "OpenAI Work")
    }
}
