import Foundation

/// Finds text that clearly starts with `http://` or `https://`.
nonisolated enum LinkScanner {
    struct Link: Equatable, Sendable {
        /// Up to white space, a delimiter or an unbalanced closing bracket.
        let extent: Range<Int>
        /// Without surrounding Markdown marks and punctuation that ends a sentence.
        let range: Range<Int>
        /// The link as it would be if Chinese text follows it without a space. `nil` if it
        /// has only ASCII characters, so there is no doubt where it ends.
        let asciiRange: Range<Int>?
    }

    static func links(in text: TextUnits) -> [Link] {
        var links: [Link] = []
        var index = 0
        while index < text.count {
            guard text[index] == "h" || text[index] == "H",
                  let scheme = ["https://", "http://"].first(where: { text.hasPrefix($0, at: index, ignoringCase: true) })
            else {
                index += 1
                continue
            }
            let start = index
            index = end(in: text, from: start + scheme.utf16.count)
            guard index > start + scheme.utf16.count else { continue }
            let asciiEnd = text[start..<index].firstIndex { !$0.isASCII }
            links.append(Link(
                extent: start..<index, range: trimmed(start..<index, in: text),
                asciiRange: asciiEnd.map { trimmed(start..<$0, in: text) }
            ))
        }
        return links
    }

    private static func end(in text: TextUnits, from start: Int) -> Int {
        var index = start
        var openBrackets: [Unicode.Scalar] = []
        while index < text.count, !terminates(text[index]) {
            switch text[index] {
            case "(": openBrackets.append(")")
            case "[": openBrackets.append("]")
            case ")", "]":
                guard openBrackets.last == text[index] else { return index }
                openBrackets.removeLast()
            default: break
            }
            index += 1
        }
        return index
    }

    private static func terminates(_ unit: Unicode.Scalar) -> Bool {
        if unit.isLineBreak || unit.properties.isWhitespace || unit == TextUnits.mask { return true }
        if unit.isASCII { return ["<", ">", "\"", "`", "|", "\\"].contains(unit) }
        return unit.isPunctuation || unit.isSymbol
    }

    private static func trimmed(_ range: Range<Int>, in text: TextUnits) -> Range<Int> {
        var end = range.upperBound
        // `**https://example.org**`: the marks belong to the text around the link.
        let mark = text.unit(at: range.lowerBound - 1).flatMap { ["*", "_", "~"].contains($0) ? $0 : nil }
        while end > range.lowerBound, [".", ",", ";", ":", "!", "?", "'"].contains(text[end - 1]) || text[end - 1] == mark {
            end -= 1
        }
        return range.lowerBound..<end
    }
}
