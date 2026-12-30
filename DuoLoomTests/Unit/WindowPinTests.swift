import Foundation
import Testing
@testable import DuoLoom

@Suite("Keep on Top (SPEC §2.4)")
struct WindowPinTests {
    @Test("Both windows start unpinned, change independently and keep their choice at the next launch")
    func independentAndPersistent() {
        let defaults = makeDefaults()
        let compose = WindowPin(mode: .compose, preferences: Preferences(defaults: defaults))
        let reading = WindowPin(mode: .reading, preferences: Preferences(defaults: defaults))
        #expect(!compose.isPinned)
        #expect(!reading.isPinned)

        var changes: [Bool] = []
        reading.onChange = { changes.append(reading.isPinned) }
        reading.toggle()
        #expect(reading.isPinned)
        #expect(!compose.isPinned)
        #expect(changes == [true])
        #expect(defaults.object(forKey: "reading.isPinned") as? Bool == true)
        #expect(defaults.object(forKey: "compose.isPinned") == nil)

        func relaunched(_ mode: TranslationMode) -> WindowPin {
            WindowPin(mode: mode, preferences: Preferences(defaults: defaults))
        }
        #expect(relaunched(.reading).isPinned)
        #expect(!relaunched(.compose).isPinned)

        compose.toggle()
        reading.toggle()
        #expect(changes == [true, false])
        #expect(relaunched(.compose).isPinned)
        #expect(!relaunched(.reading).isPinned)
    }

    @Test("An empty string and the word 'pinned' read as unpinned", arguments: ["", "pinned"])
    func unpinnedStrings(_ stored: String) {
        let defaults = makeDefaults()
        defaults.set(stored, forKey: Preferences.Key.isPinned(.compose))
        #expect(!Preferences(defaults: defaults).isPinned(.compose))
    }

    @Test("UserDefaults reads YES, the string '1' and the number 2 as pinned")
    func convertedValues() {
        let defaults = makeDefaults()
        let preferences = Preferences(defaults: defaults)
        let key = Preferences.Key.isPinned(.reading)
        for value in ["YES", "1", 2] as [Any] {
            defaults.set(value, forKey: key)
            #expect(preferences.isPinned(.reading))
        }
    }
}
