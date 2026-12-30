import Foundation

/// Something technical that is not the same in source and translation.
nonisolated struct TechnicalDifference: Equatable, Sendable {
    enum Kind: Int, Comparable, Sendable {
        case code, links, options, numbers, units

        static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    enum Finding: Equatable, Sendable {
        /// Certain. Only this keeps a translation from being copied automatically.
        case changed
        /// The code is there, but no longer marked as code.
        case reformatted
        /// A link or option that the source does not have.
        case added
        /// Cannot be compared with certainty.
        case unclear
    }

    /// A place in one of the texts and what it says.
    struct Excerpt: Equatable, Sendable {
        let text: String
        let range: Range<Int>
    }

    let kind: Kind
    let finding: Finding
    var source: Excerpt?
    var translation: Excerpt?
}

/// Compares the technical content of a complete translation with its source, in the order
/// of SPEC §5.1. It covers literal text and values only and says nothing about the meaning.
nonisolated struct TechnicalComparison {
    private(set) var differences: [TechnicalDifference] = []

    private let source: TechnicalContent
    private let translation: TechnicalContent
    /// Parts of the translation that are source code without its delimiters.
    private var unmarkedCode: [Range<Int>] = []

    init(source: String, translation: String) {
        self.source = TechnicalContent(source)
        self.translation = TechnicalContent(translation)
        let unmatched = compareCode()
        let extra = unmatched.isEmpty ? nil : TechnicalContent(translation, onlyInside: unmatched)
        compareLiterals(.links, self.source.links, self.translation.links, inCode: extra?.links ?? [])
        compareLiterals(.options, self.source.options, self.translation.options, inCode: extra?.options ?? [])
        compareQuantities(inCode: extra)
    }

    private mutating func add(
        _ kind: TechnicalDifference.Kind, _ finding: TechnicalDifference.Finding,
        _ source: TechnicalDifference.Excerpt?, _ translation: TechnicalDifference.Excerpt?
    ) {
        differences.append(TechnicalDifference(kind: kind, finding: finding, source: source, translation: translation))
    }

    // MARK: Code

    /// Swift String equality normalizes Unicode. Code, options and URLs need literal equality.
    private static func identical(_ lhs: TechnicalContent.Literal, _ rhs: TechnicalContent.Literal) -> Bool {
        lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }

    private mutating func compareCode() -> [TechnicalContent.Literal] {
        var unmatchedCode = translation.code
        let missing = source.code.filter { unmatchedCode.removeFirst(where: Self.identical, $0) == nil }
        var changed: [TechnicalContent.Literal] = []
        for literal in missing {
            if let range = occurrenceInProse(of: literal.text) {
                unmarkedCode.append(range)
                add(.code, .reformatted, .init(text: literal.text, range: literal.range), .init(text: literal.text, range: range))
            } else {
                changed.append(literal)
            }
        }
        var candidates = unmatchedCode
        for literal in changed {
            let counterpart = candidates.isEmpty ? nil : candidates.removeFirst()
            let (before, after) = Self.firstDifference(literal, counterpart)
            add(.code, .changed, before, after)
        }
        return unmatchedCode
    }

    /// A complete occurrence, not a part of a longer word, option or path.
    private func occurrenceInProse(of literal: String) -> Range<Int>? {
        let text = translation.prose
        let pattern = literal.units
        guard let first = pattern.first, let last = pattern.last, pattern.count <= text.count else { return nil }
        func extends(_ unit: Unicode.Scalar?, _ beyond: Unicode.Scalar?) -> Bool {
            guard let unit else { return false }
            return unit.isWordUnit || unit == "-" || unit == "/" || unit == "." && beyond?.isWordUnit == true
        }
        for start in 0...(text.count - pattern.count) where text[start] == first && text[start..<start + pattern.count].elementsEqual(pattern) {
            let end = start + pattern.count
            if first.isWordUnit || first == "-", extends(text.unit(at: start - 1), text.unit(at: start - 2)) { continue }
            if last.isWordUnit, extends(text.unit(at: end), text.unit(at: end + 1)) { continue }
            let range = start..<end
            if unmarkedCode.contains(where: { $0.overlaps(range) }) { continue }
            // Removing markup must not turn a longer option value or URL into a match.
            func partial(_ token: TechnicalContent.Literal) -> Bool {
                guard token.range.overlaps(range) else { return false }
                if token.range.lowerBound < start { return true }
                // The following Han text may be part of the surrounding sentence.
                let minimumLength = token.shortText?.utf16.count ?? token.range.count
                return token.range.lowerBound + minimumLength > end
            }
            if translation.links.contains(where: partial) || translation.options.contains(where: partial) { continue }
            // TextUnits uses the same placeholders for all non-BMP characters.
            guard translation.source.text(at: range).utf8.elementsEqual(literal.utf8) else { continue }
            return range
        }
        return nil
    }

    /// Reduces two blocks of code to the lines that differ.
    private static func firstDifference(
        _ before: TechnicalContent.Literal, _ after: TechnicalContent.Literal?
    ) -> (TechnicalDifference.Excerpt, TechnicalDifference.Excerpt?) {
        guard let after else { return (.init(text: before.text, range: before.range), nil) }
        let old = before.text.split(separator: "\n", omittingEmptySubsequences: false)
        let new = after.text.split(separator: "\n", omittingEmptySubsequences: false)
        let top = zip(old, new).prefix { $0.utf8.elementsEqual($1.utf8) }.count
        let bottom = zip(old.dropFirst(top).reversed(), new.dropFirst(top).reversed()).prefix { $0.utf8.elementsEqual($1.utf8) }.count
        func excerpt(_ literal: TechnicalContent.Literal, _ lines: [Substring]) -> TechnicalDifference.Excerpt? {
            let changed = top..<lines.count - bottom
            guard !changed.isEmpty else { return nil }
            let text = lines[changed].joined(separator: "\n")
            // With CRLF in the text the positions of the lines are not known. Mark it all.
            guard literal.text.utf16.count == literal.range.count else { return .init(text: text, range: literal.range) }
            let start = literal.range.lowerBound + lines[..<top].reduce(0) { $0 + $1.utf16.count + 1 }
            return .init(text: text, range: start..<start + text.utf16.count)
        }
        return (excerpt(before, old) ?? .init(text: before.text, range: before.range), excerpt(after, new))
    }

    // MARK: Links and options

    private mutating func compareLiterals(
        _ kind: TechnicalDifference.Kind, _ expected: [TechnicalContent.Literal], _ found: [TechnicalContent.Literal],
        inCode: [TechnicalContent.Literal]
    ) {
        var unused = found.filter { literal in !unmarkedCode.contains { $0.overlaps(literal.range) } }
        // Each newly marked block may contain several tokens, even identical ones.
        // Consume each match once. Unrelated code is not an addition to the prose.
        var coded = inCode
        var missing = expected.filter {
            unused.removeFirst(where: Self.identical, $0) == nil && coded.removeFirst(where: Self.identical, $0) == nil
        }
        missing = missing.filter { literal in
            guard let match = unused.removeFirst(where: Self.agreesInShort, literal)
                    ?? coded.removeFirst(where: Self.agreesInShort, literal) else { return true }
            add(kind, .unclear, .init(text: literal.text, range: literal.range), .init(text: match.text, range: match.range))
            return false
        }
        let known = Set(expected.flatMap { [$0.text, $0.shortText].compactMap(\.self) })
        unused.removeAll { known.contains($0.text) }
        let candidates = unused + coded
        for (index, literal) in missing.enumerated() {
            let counterpart = index < candidates.count ? candidates[index] : nil
            add(kind, .changed, .init(text: literal.text, range: literal.range), counterpart.map { .init(text: $0.text, range: $0.range) })
        }
        for literal in unused.dropFirst(missing.count) {
            add(kind, .added, nil, .init(text: literal.text, range: literal.range))
        }
    }

    private static func agreesInShort(_ lhs: TechnicalContent.Literal, _ rhs: TechnicalContent.Literal) -> Bool {
        guard lhs.shortText != nil || rhs.shortText != nil else { return false }
        return (lhs.shortText ?? lhs.text) == (rhs.shortText ?? rhs.text)
    }

    // MARK: Numbers

    private enum Agreement { case same, unclear, different }

    private static func compare(_ source: Quantity, _ translation: Quantity) -> Agreement {
        guard let expected = source.value, let found = translation.value else {
            return source.text.filter({ !$0.isWhitespace }) == translation.text.filter({ !$0.isWhitespace }) ? .same : .unclear
        }
        let isSameValue = source.hasUnclearSign || translation.hasUnclearSign ? expected.magnitude == found.magnitude : expected == found
        guard isSameValue else { return .different }
        switch (source.unit, translation.unit) {
        case (.known(let lhs), .known(let rhs)): return lhs == rhs ? .same : .different
        case (.compound(let lhs), .compound(let rhs)): return lhs == rhs ? .same : .unclear
        // `每秒 100 MB` and `100 MB/s`.
        case (.known(let lhs), .compound(let rhs)), (.compound(let lhs), .known(let rhs)):
            return lhs == rhs && source.isRate && translation.isRate ? .same : .unclear
        case (.known, .none): return .different
        case (.unknown(let lhs?), .unknown(let rhs?)): return lhs == rhs ? .same : .unclear
        case (.none, .none), (.none, .unknown), (.unknown, .none), (.unknown, .unknown): return .same
        default: return .unclear
        }
    }

    private static func compare(_ source: QuantityRange, _ translation: QuantityRange) -> Agreement {
        let ends = zip(source.ends, translation.ends).map { compare($0, $1) }
        if ends.contains(.different) { return .different }
        return ends.contains(.unclear) ? .unclear : .same
    }

    private mutating func compareQuantities(inCode: TechnicalContent?) {
        // An unmarked copy of a source code literal has already been consumed.
        func available(_ range: Range<Int>) -> Bool {
            !unmarkedCode.contains { $0.overlaps(range) }
        }
        // Complete ranges first. Their ends are used up with them.
        var ranges = translation.ranges.filter { available($0.range) } + (inCode?.ranges ?? [])
        var missingRanges = source.requiredRanges.filter { ranges.removeFirst(where: { Self.compare($0, $1) == .same }, $0) == nil }
        missingRanges = missingRanges.filter { range in
            guard let match = ranges.removeFirst(where: { Self.compare($0, $1) == .unclear }, range) else { return true }
            add(.numbers, .unclear, Self.excerpt(range), Self.excerpt(match))
            return false
        }

        // The same range in other words. This comes before the single values, which could
        // otherwise use up one of its ends.
        var loose = translation.looseRanges.filter { available($0.range) } + (inCode?.looseRanges ?? [])
        var used: [Range<Int>] = []
        missingRanges = missingRanges.filter { range in
            guard let match = loose.removeFirst(where: { Self.compare($0, $1) == .same }, range) else { return true }
            loose.removeAll { $0.range.overlaps(match.range) }
            used.append(match.range)
            return false
        }

        // Then single values, those with a unit before those without.
        let unusedSingles = (translation.singles + (inCode?.singles ?? [])).filter { single in
            available(single.range) && !used.contains { $0.overlaps(single.range) }
        }
        var pool = (unusedSingles + ranges.flatMap(\.ends)).sorted { $0.range.lowerBound < $1.range.lowerBound }
        let singles = (source.requiredSingles + source.looseSingles).sorted { ($0.unit == .none ? 1 : 0) < ($1.unit == .none ? 1 : 0) }
        var missing = singles.filter { pool.removeFirst(where: { Self.compare($0, $1) == .same }, $0) == nil }
        missing = missing.filter { quantity in
            guard let match = pool.removeFirst(where: { Self.compare($0, $1) == .unclear }, quantity) else { return true }
            add(.numbers, .unclear, Self.excerpt(quantity), Self.excerpt(match))
            return false
        }
        var elsewhere = (translation.spelledOut + translation.embedded).filter { available($0.range) }
        missing = missing.filter { elsewhere.removeFirst(where: { Self.compare($0, $1) == .same }, $0) == nil }

        for range in missingRanges {
            // A subtraction may have been written differently, and a unit that is not known
            // here can keep the other text from being read as a range.
            var separate = pool.filter { single in !ranges.contains { $0.range.overlaps(single.range) } }
            let hasUnknownUnit = if case .unknown = range.start.unit { true } else { false }
            if range.isAmbiguous || hasUnknownUnit,
               range.ends.allSatisfy({ separate.removeFirst(where: { Self.compare($0, $1) != .different }, $0) != nil }) {
                pool.removeAll { single in !separate.contains(single) && !ranges.contains { $0.range.overlaps(single.range) } }
                add(.numbers, .unclear, Self.excerpt(range), nil)
                continue
            }
            let isUncertain = range.ends.contains(where: \.isUncertain)
            let counterpart = ranges.isEmpty ? separateEnds(of: range, in: pool) : Self.excerpt(ranges[0])
            let hasOtherUnits = ranges.first.map { zip(range.ends, $0.ends).contains { $0.knownUnit != $1.knownUnit } } ?? false
            if let used = ranges.first {
                ranges.removeFirst()
                pool.removeAll { used.range.overlaps($0.range) }
            }
            add(hasOtherUnits ? .units : .numbers, isUncertain ? .unclear : .changed, Self.excerpt(range), counterpart)
        }
        for quantity in missing.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            let index = pool.firstIndex { $0.value?.magnitude == quantity.value?.magnitude }
                ?? pool.firstIndex { $0.knownUnit != nil && $0.knownUnit == quantity.knownUnit }
                ?? pool.firstIndex { $0.hasFraction || $0.knownUnit != nil }
            let counterpart = index.map { pool.remove(at: $0) }
            let isLoose = if case .compound = quantity.unit { !quantity.hasFraction } else { false }
            let hasOtherUnit = counterpart.map { $0.knownUnit != quantity.knownUnit } ?? false
            add(
                hasOtherUnit ? .units : .numbers, quantity.isUncertain || isLoose ? .unclear : .changed,
                Self.excerpt(quantity), counterpart.map(Self.excerpt)
            )
        }
    }

    /// The translation has both ends but not as a range, as in `1.5 and 2 m`.
    private func separateEnds(of range: QuantityRange, in pool: [Quantity]) -> TechnicalDifference.Excerpt? {
        guard let start = pool.first(where: { $0.value == range.start.value }),
              let end = pool.first(where: { $0.value == range.end.value && $0.range != start.range })
        else { return nil }
        let span = min(start.range.lowerBound, end.range.lowerBound)..<max(start.range.upperBound, end.range.upperBound)
        return span.count <= 40 ? .init(text: translation.source.text(at: span), range: span) : nil
    }

    private static func excerpt(_ quantity: Quantity) -> TechnicalDifference.Excerpt {
        .init(text: quantity.text, range: quantity.range)
    }

    private static func excerpt(_ range: QuantityRange) -> TechnicalDifference.Excerpt {
        .init(text: range.text, range: range.range)
    }
}

private extension Array {
    /// Removes and returns the first element that `matches` accepts for `other`, so that
    /// every element is used only once.
    nonisolated mutating func removeFirst(where matches: (Element, Element) -> Bool, _ other: Element) -> Element? {
        firstIndex { matches(other, $0) }.map { remove(at: $0) }
    }
}
