import Foundation
import Testing
@testable import DuoLoom

@Suite("Compose style (F01)")
struct ComposeStyleTests {
    @Test("fixtures.json styleResolution", arguments: Fixtures.shared.styleResolution)
    func resolvesFixture(_ fixture: Fixtures.StyleResolutionCase) throws {
        let instruction: TranslationInstruction = switch fixture.context {
        case "compose": TranslationMode.compose.instruction(style: TranslationMode.compose.effectiveStyle(savedID: fixture.savedID))
        case "reading": TranslationMode.reading.instruction(style: TranslationMode.reading.effectiveStyle(savedID: fixture.savedID))
        case "connectionTest": .connectionTest
        default: throw CocoaError(.featureUnsupported)
        }
        let style = TranslationRequest.sample(instruction).style
        #expect(style?.rawValue == fixture.expectedStyleID)
        #expect(style?.title == fixture.expectedLabel)
    }

    @Test("Menu order, fixed IDs and names follow SPEC §5.1")
    func catalogue() {
        #expect(ComposeStyle.allCases.map(\.rawValue) == ["natural", "prompt", "casual", "formal", "academic"])
        #expect(ComposeStyle.allCases.map(\.title) == ["Natural", "Prompt", "Casual", "Formal", "Academic"])
        #expect(ComposeStyle.default == .natural)
    }

    @Test("The preference stores only the fixed ID and survives a new Preferences instance")
    func persistence() {
        let defaults = makeDefaults()
        #expect(Preferences(defaults: defaults).composeStyle == .natural)
        #expect(defaults.object(forKey: Preferences.Key.composeStyleID) == nil)

        Preferences(defaults: defaults).composeStyle = .formal
        #expect(defaults.string(forKey: Preferences.Key.composeStyleID) == "formal")
        #expect(Preferences(defaults: defaults).composeStyle == .formal)
    }

    @Test("Missing, empty, unknown or mistyped stored values fall back to natural")
    func invalidStoredValues() {
        let invalid: [Any?] = [nil, "", "unrecognized", "Natural", " formal", 42, ["formal"], Data([1])]
        for stored in invalid {
            let defaults = makeDefaults()
            defaults.set(stored, forKey: Preferences.Key.composeStyleID)
            #expect(Preferences(defaults: defaults).composeStyle == .natural, "stored value: \(String(describing: stored))")
        }
    }
}
