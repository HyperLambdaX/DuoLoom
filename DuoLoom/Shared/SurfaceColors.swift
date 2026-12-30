import AppKit

/// Surface colours that differ between light and dark appearance.
extension NSColor {
    /// The warm white both windows share in light appearance (SPEC §2.1).
    private static let warmWhite = NSColor(srgbRed: 253 / 255, green: 251 / 255, blue: 249 / 255, alpha: 1)

    private static let charcoal = NSColor(srgbRed: 38 / 255, green: 39 / 255, blue: 43 / 255, alpha: 1)

    /// Title bar and source column of the reading window (SPEC §2.2).
    static let readingBackground = NSColor(name: "readingBackground") { appearance in
        appearance.isDark ? NSColor(srgbRed: 31 / 255, green: 32 / 255, blue: 35 / 255, alpha: 1) : .white
    }

    /// Sets the translation column apart from the source column.
    static let readingTranslationBackground = NSColor(name: "readingTranslationBackground") { appearance in
        appearance.isDark ? charcoal : warmWhite
    }

    /// The system draws the groups of a form on it, a little darker in light appearance and a little
    /// lighter in dark.
    static let settingsBackground = NSColor(name: "settingsBackground") { appearance in
        appearance.isDark ? NSColor(srgbRed: 35 / 255, green: 36 / 255, blue: 40 / 255, alpha: 1) : .white
    }

    /// The accent colour for the symbol of the recommended button. Yellow and other light choices of
    /// the user are darkened, dark ones lightened, until the symbol has a contrast of 3:1 on its
    /// button (SPEC §2.6).
    static let accentSymbol = NSColor(name: "accentSymbol") { appearance in
        var accent = NSColor.controlAccentColor
        appearance.performAsCurrentDrawingAppearance { accent = accent.usingColorSpace(.sRGB) ?? accent }
        return accent.readable(onDark: appearance.isDark)
    }

    /// The glass of a button in dark appearance is lighter than the window.
    nonisolated static let darkButton = NSColor(srgbRed: 70 / 255, green: 71 / 255, blue: 75 / 255, alpha: 1)

    nonisolated func readable(onDark isDark: Bool) -> NSColor {
        let surface = isDark ? Self.darkButton : .white
        if contrast(with: surface) >= 3 { return self }
        return (1...20).lazy.compactMap { self.blended(withFraction: CGFloat($0) / 20, of: isDark ? .white : .black) }
            .first { $0.contrast(with: surface) >= 3 } ?? self
    }

    /// Contrast ratio as defined by WCAG 2.
    nonisolated func contrast(with other: NSColor) -> CGFloat {
        let (light, dark) = (max(luminance, other.luminance), min(luminance, other.luminance))
        return (light + 0.05) / (dark + 0.05)
    }

    private nonisolated var luminance: CGFloat {
        guard let color = usingColorSpace(.sRGB) else { return 0 }
        func linear(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
    }

    /// The check mark in a button after it did its work.
    static let confirmingSymbol = NSColor(name: "confirmingSymbol") { appearance in
        appearance.isDark ? NSColor(srgbRed: 92 / 255, green: 226 / 255, blue: 186 / 255, alpha: 1)
            : NSColor(srgbRed: 0, green: 126 / 255, blue: 104 / 255, alpha: 1)
    }

    /// Text of a button that deletes something, readable on both button colours.
    static let destructiveText = NSColor(name: "destructiveText") { appearance in
        appearance.isDark ? NSColor(srgbRed: 1, green: 164 / 255, blue: 158 / 255, alpha: 1)
            : NSColor(srgbRed: 176 / 255, green: 36 / 255, blue: 36 / 255, alpha: 1)
    }

    /// The one surface of the compose panel on glass. It lets just enough through for the glass
    /// not to look pasted on, and not enough to grey the text over a dark editor (SPEC §2.1).
    static let composeSheet = NSColor(name: "composeSheet") { appearance in
        (appearance.isDark ? charcoal : warmWhite).withAlphaComponent(0.96)
    }

    /// The same surface with "Reduce transparency".
    static let composeSheetOpaque = NSColor(name: "composeSheetOpaque") { appearance in
        appearance.isDark ? charcoal : warmWhite
    }

    /// Status texts and quiet controls. The system's secondary colour has a contrast of about
    /// 4:1 on these surfaces, and SPEC §2.6 asks for 4.5:1.
    static let quietText = NSColor(name: "quietText") { appearance in
        appearance.isDark ? NSColor(srgbRed: 200 / 255, green: 205 / 255, blue: 216 / 255, alpha: 1)
            : NSColor(srgbRed: 82 / 255, green: 87 / 255, blue: 98 / 255, alpha: 1)
    }

    /// The translation of an earlier version of the draft: clearly not the current one, and still
    /// readable at 4.5:1, also on the background of code (SPEC §2.1).
    static let outdatedText = NSColor(name: "outdatedText") { appearance in
        appearance.isDark ? NSColor(srgbRed: 176 / 255, green: 180 / 255, blue: 190 / 255, alpha: 1)
            : NSColor(srgbRed: 102 / 255, green: 106 / 255, blue: 116 / 255, alpha: 1)
    }

    /// Bars that stand in for text which has not arrived.
    static let placeholderBar = NSColor(name: "placeholderBar") { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.11) : NSColor(srgbRed: 31 / 255, green: 44 / 255, blue: 74 / 255, alpha: 0.08)
    }

    /// Before macOS 26: opaque in light appearance, so nothing behind the panel tints it. Clear
    /// in dark appearance, where the system material shows.
    static let composeBackground = NSColor(name: "composeBackground") { appearance in
        appearance.isDark ? .clear : warmWhite
    }

    /// Behind code in a translation, light enough for both surfaces.
    nonisolated static let codeBackground = NSColor(name: "codeBackground") { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.1) : NSColor(white: 0, alpha: 0.055)
    }

    static let composeDivider = NSColor(name: "composeDivider") { appearance in
        appearance.isDark ? .separatorColor : NSColor(srgbRed: 232 / 255, green: 227 / 255, blue: 222 / 255, alpha: 1)
    }
}

extension NSAppearance {
    nonisolated var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}
