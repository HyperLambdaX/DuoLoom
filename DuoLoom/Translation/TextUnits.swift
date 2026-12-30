import Foundation

/// A text as one scalar per UTF-16 code unit, so positions in it are positions in the text
/// views. The scanners only look for characters of the Basic Multilingual Plane; both
/// halves of any other character appear as U+FFFD. What is compared or shown is always cut
/// from the original string.
typealias TextUnits = [Unicode.Scalar]

extension String {
    nonisolated var units: TextUnits {
        utf16.map { Unicode.Scalar($0) ?? "\u{FFFD}" }
    }

    /// The part of the original text at `range` of its units.
    nonisolated func text(at range: Range<Int>) -> String {
        (self as NSString).substring(with: NSRange(range))
    }
}

extension TextUnits {
    /// Takes the place of code, links and options that were already recognised, so nothing
    /// is found twice and all positions stay valid.
    nonisolated static let mask: Unicode.Scalar = "\u{FFFC}"

    nonisolated mutating func hide(_ range: Range<Int>) {
        for index in range { self[index] = Self.mask }
    }

    nonisolated func unit(at index: Int) -> Unicode.Scalar? {
        indices.contains(index) ? self[index] : nil
    }

    nonisolated func hasPrefix(_ prefix: String, at index: Int, ignoringCase: Bool = false) -> Bool {
        var cursor = index
        for scalar in prefix.unicodeScalars {
            guard let unit = unit(at: cursor),
                  unit == scalar || ignoringCase && unit.isASCII && unit.properties.lowercaseMapping == scalar.properties.lowercaseMapping
            else { return false }
            cursor += 1
        }
        return true
    }

    /// The first position at or after `index` that is not a space or tab on the same line.
    nonisolated func skippingSpaces(from index: Int) -> Int {
        var cursor = index
        while cursor < count, self[cursor].isHorizontalSpace { cursor += 1 }
        return cursor
    }
}

extension Unicode.Scalar {
    nonisolated var isHorizontalSpace: Bool {
        self == " " || self == "\t" || self != "\n" && properties.generalCategory == .spaceSeparator
    }

    nonisolated var isLineBreak: Bool { self == "\n" || self == "\r" }

    nonisolated var isDigit: Bool { ("0"..."9").contains(self) }

    /// Latin and Greek letters, which form words with digits and hyphens. Han does not.
    nonisolated var isLetter: Bool {
        ("a"..."z").contains(self) || ("A"..."Z").contains(self) || self == "\u{B5}"
            || ("\u{C0}"..."\u{24F}").contains(self) && self != "\u{D7}" && self != "\u{F7}"
            || ("\u{370}"..."\u{3FF}").contains(self)
    }

    nonisolated var isWordUnit: Bool { isLetter || isDigit || self == "_" }

    nonisolated var isPunctuation: Bool {
        switch properties.generalCategory {
        case .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation,
             .otherPunctuation, .dashPunctuation, .connectorPunctuation: true
        default: false
        }
    }

    nonisolated var isSymbol: Bool {
        switch properties.generalCategory {
        case .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: self != "\u{FFFD}"
        default: false
        }
    }
}
