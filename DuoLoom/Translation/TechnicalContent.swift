import Foundation

/// The parts of a text that a translation has to keep character by character or in value:
/// closed code, links, long options and numbers (SPEC §5.1). What was recognised first is
/// hidden from the later steps, so nothing counts twice.
nonisolated struct TechnicalContent: Sendable {
    /// A piece of text that has to come back unchanged.
    struct Literal: Equatable, Sendable {
        let text: String
        let range: Range<Int>
        /// Where Chinese text follows without a space, the shorter reading of the literal.
        var shortText: String?
    }

    let source: String
    private(set) var code: [Literal] = []
    private(set) var links: [Literal] = []
    private(set) var options: [Literal] = []
    private(set) var ranges: [QuantityRange] = []
    private(set) var singles: [Quantity] = []
    private(set) var embedded: [Quantity] = []
    private(set) var spelledOut: [Quantity] = []
    private(set) var looseRanges: [QuantityRange] = []
    /// The text without its code.
    let prose: TextUnits

    /// A second pass over newly marked code can account for tokens that were plain
    /// text in the source. Keep the original offsets, including any CRLF line breaks.
    init(_ source: String, onlyInside blocks: [Literal]? = nil) {
        self.source = source
        let units = source.units
        var visible = units
        if let blocks {
            // A sign at the start of a block is unambiguous. Quotes and values
            // cannot extend into another block.
            visible = TextUnits(repeating: "\n", count: units.count)
            for block in blocks {
                visible[block.range] = units[block.range]
            }
        } else {
            for span in CodeScanner.spans(in: units) {
                visible.hide(span.range)
                if let literal = Self.codeLiteral(span, in: source, units: units) { code.append(literal) }
            }
        }
        prose = visible

        for link in LinkScanner.links(in: visible) {
            links.append(Literal(
                text: source.text(at: link.range), range: link.range,
                shortText: link.asciiRange.map { source.text(at: $0) }
            ))
        }
        for link in links { visible.hide(link.range) }

        options = Self.options(in: source, visible)
        for option in options { visible.hide(option.range) }

        let quantities = QuantityScanner(source, hidden: visible)
        ranges = quantities.ranges
        singles = quantities.singles
        embedded = quantities.embedded
        spelledOut = quantities.spelledOut
        looseRanges = quantities.looseRanges
    }

    // MARK: What has to come back

    /// A range counts unless both ends are whole numbers without a unit (SPEC §5.1 rule 2).
    var requiredRanges: [QuantityRange] {
        ranges.filter { range in range.ends.contains { $0.hasFraction || $0.knownUnit != nil } }
    }

    /// Whole numbers without a unit are too often reworded, and versions are not measurements.
    var requiredSingles: [Quantity] {
        singles.filter { ($0.hasFraction || $0.knownUnit != nil) && !$0.isVersion }
    }

    /// Values with a unit such as `m/s`: worth a look if they do not come back, no more.
    var looseSingles: [Quantity] {
        singles.filter { quantity in
            if case .compound = quantity.unit { !quantity.hasFraction } else { false }
        }
    }

    // MARK: Literals

    /// The text between the delimiters. One space next to each delimiter belongs to the
    /// Markdown, as in ``` `` `a` `` ```.
    private static func codeLiteral(_ span: CodeSpan, in source: String, units: TextUnits) -> Literal? {
        var range = span.content
        if !span.isBlock, range.count > 2, units[range.lowerBound] == " ", units[range.upperBound - 1] == " ",
           !units[range].allSatisfy({ $0 == " " }) {
            range = range.lowerBound + 1..<range.upperBound - 1
        }
        guard !units[range].allSatisfy(\.properties.isWhitespace) else { return nil }
        return Literal(text: source.text(at: range).replacingOccurrences(of: "\r\n", with: "\n"), range: range)
    }

    /// `--dry-run` and `--mode=fast`: two hyphens and an ASCII letter, not in the middle of a
    /// word. The value behind the equals sign belongs to it, a separate argument does not.
    private static func options(in source: String, _ text: TextUnits) -> [Literal] {
        var options: [Literal] = []
        var index = 0
        while index < text.count {
            guard text[index] == "-", text.unit(at: index + 1) == "-", let first = text.unit(at: index + 2), first.isASCII, first.isLetter,
                  text.unit(at: index - 1).map({ !$0.isWordUnit && $0 != "-" }) ?? true
            else {
                index += 1
                continue
            }
            let start = index
            index += 2
            while let unit = text.unit(at: index) {
                let continues = unit.isASCII && unit.isWordUnit
                    || (unit == "-" || unit == ".") && text.unit(at: index + 1).map { $0.isASCII && $0.isWordUnit } == true
                guard continues else { break }
                index += 1
            }
            var short: String?
            if text.unit(at: index) == "=" {
                let end = valueEnd(in: text, from: index + 1)
                let quote = text.unit(at: index + 1)
                let quoted = (quote == "\"" || quote == "'") && end > index + 2 && text[end - 1] == quote
                if !quoted, let other = text[index..<end].firstIndex(where: { !$0.isASCII }) {
                    short = source.text(at: start..<other)
                }
                index = end
            }
            options.append(Literal(text: source.text(at: start..<index), range: start..<index, shortText: short))
        }
        return options
    }

    /// A quoted value ends with its quote, any other one before white space, a bracket that
    /// was not opened in it, Chinese punctuation or punctuation that ends a sentence.
    private static func valueEnd(in text: TextUnits, from start: Int) -> Int {
        if let quote = text.unit(at: start), quote == "\"" || quote == "'",
           let end = text[(start + 1)...].firstIndex(where: { $0 == quote || $0.isLineBreak }), text[end] == quote {
            return end + 1
        }
        var index = start
        var openBrackets: [Unicode.Scalar] = []
        loop: while let unit = text.unit(at: index), !unit.properties.isWhitespace, unit != TextUnits.mask,
                    unit.isASCII || !unit.isPunctuation {
            switch unit {
            case "(": openBrackets.append(")")
            case "[": openBrackets.append("]")
            case "{": openBrackets.append("}")
            case "<": openBrackets.append(">")
            case ")", "]", "}", ">":
                guard openBrackets.popLast() == unit else { break loop }
            case ",":
                if text.unit(at: index + 1) == "-", text.unit(at: index + 2) == "-" { break loop }
            default: break
            }
            index += 1
        }
        while index > start, [".", ",", ";", ":", "!", "?", "*"].contains(text[index - 1]) { index -= 1 }
        return index
    }
}
