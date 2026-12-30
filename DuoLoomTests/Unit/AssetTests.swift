import AppKit
import Testing
@testable import DuoLoom

@Suite("Bundled artwork")
struct AssetTests {
    @Test("The menu bar mark is an 18 pt template image with 1x and 2x pixels")
    func menuBarMark() throws {
        let image = try #require(NSImage(named: "DuoSpark"))
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
        #expect(Set(image.representations.map(\.pixelsWide)) == [18, 36])
    }

    @Test("The app icon is compiled into the app")
    func appIcon() {
        #expect(NSImage(named: "AppIcon") != nil)
        #expect(Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String == "AppIcon")
    }
}
