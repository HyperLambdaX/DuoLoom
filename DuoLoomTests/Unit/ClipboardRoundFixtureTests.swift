import Foundation
import Testing
@testable import DuoLoom

/// Runs every sequence of `fixtures.json` › `clipboardRounds` through the real compose and
/// reading models. An event the test does not know fails the case instead of being skipped.
@Suite("Clipboard rounds from fixtures.json")
struct ClipboardRoundFixtureTests {
    private struct UnknownEvent: Error { let name: String }

    @Test("The frozen file has all 62 sequences")
    func count() {
        #expect(Fixtures.shared.clipboardRounds.count == 62)
    }

    @Test("Writes, returns, activations and the copied state match", arguments: Fixtures.shared.clipboardRounds)
    func sequence(_ fixture: Fixtures.ClipboardRoundCase) async throws {
        let rig = WindowRig()
        var version = 0
        for event in fixture.events {
            try await run(event, on: rig, version: &version)
        }
        #expect(rig.autoWrites == fixture.expectedAutoWrites)
        #expect(rig.manualWrites == fixture.expectedManualWrites)
        #expect(rig.returns == fixture.expectedReturns)
        #expect(rig.source.activationCount == fixture.expectedSourceActivations)
        #expect(rig.compose.hasCurrentReceipt == fixture.expectedCopied)
    }

    private func run(_ event: String, on rig: WindowRig, version: inout Int) async throws {
        switch event {
        case "open": rig.open()
        case "openDraft": rig.openDraft("旧草稿")
        case "close": rig.close()
        case "blur": rig.blur()
        case "visit": rig.visit()
        case "summon": rig.summon()
        case "refocus": rig.refocus()
        case "keyboardReturn": rig.keyboardReturns()
        case "hide": rig.hide()

        case "edit", "replaceSelection":
            version += 1
            rig.edit(event == "edit" ? rig.draft + "第 \(version) 版" : "覆盖成第 \(version) 版")
            try #require(rig.phase == .requesting)
        case "type":
            version += 1
            rig.type(rig.draft + "第 \(version) 版")
            try #require(rig.phase == .ready)
        case "submit":
            rig.pressReturn()
            try #require(rig.phase == .requesting)
        case "style":
            rig.compose.selectStyle(rig.compose.style == .natural ? .formal : .natural)
            try #require(rig.phase == .requesting)
        case "clear": rig.type("")
        case "retry":
            rig.compose.performCommandReturn()
            try #require(rig.phase == .requesting)
        case "mark": rig.compose.compositionDidBegin()
        case "cancelMark": rig.compose.compositionDidEnd(cancelled: true)

        case "success", "hold":
            try #require(rig.compose.session.isInFlight)
            rig.verifier.review = event == "hold" ? TranslationReview(note: "Units changed. Please check.", pausesCopy: true) : nil
            await rig.succeed()
            try #require(rig.phase == .completed)
        case "staleSuccess":
            rig.composeProvider.send("Late.", to: 0)
            rig.composeProvider.finish(0)
            await settle()

        case "return": rig.pressReturn()
        case "manualCopy": #expect(rig.copyTranslation())
        case "manualFailure":
            rig.pasteboard.failsWrites = true
            #expect(!rig.copyTranslation())
            rig.pasteboard.failsWrites = false
        case "externalCopy": rig.pasteboard.simulateExternalWrite()
        case "selectionCopy":
            rig.pasteboard.simulateExternalWrite("selection")
            rig.compose.recheckClipboard()
        case "readingCopy":
            rig.visit()
            await rig.translateInReading()
            #expect(rig.reading.copyTranslation())
            rig.refocus()

        case "switchOn": rig.compose.setAutoCopiesEnglish(true)
        case "switchOff": rig.compose.setAutoCopiesEnglish(false)
        case "sourceExit": rig.source.isTerminated = true
        // A menu of the panel and the candidate window leave the panel key, so the model is
        // not told about them. The live suite checks that part.
        case "menu", "candidateUI": break
        default: throw UnknownEvent(name: event)
        }
    }
}
