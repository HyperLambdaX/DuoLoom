import AppKit
import Testing
@testable import DuoLoom

@Suite("Colours of symbols (SPEC §2.6)")
struct SymbolColorTests {
    @Test("Every accent colour of the system is readable on a button, and one that is already stays as it is", arguments: [true, false])
    func accents(isDark: Bool) throws {
        let surface = isDark ? NSColor.darkButton : .white
        try #require(NSAppearance(named: isDark ? .darkAqua : .aqua)).performAsCurrentDrawingAppearance {
            for accent in [NSColor.systemBlue, .systemPurple, .systemPink, .systemRed, .systemOrange, .systemYellow, .systemGreen, .systemGray] {
                let color = accent.usingColorSpace(.sRGB)!.readable(onDark: isDark)
                #expect(color.contrast(with: surface) >= 3)
                if accent.contrast(with: surface) >= 3 { #expect(color.contrast(with: accent) < 1.01) }
            }
        }
    }

    @Test("The check mark of a copied translation is readable")
    func check() throws {
        for isDark in [true, false] {
            try #require(NSAppearance(named: isDark ? .darkAqua : .aqua)).performAsCurrentDrawingAppearance {
                #expect(NSColor.confirmingSymbol.contrast(with: isDark ? .darkButton : .white) >= 4.5)
            }
        }
    }
}
