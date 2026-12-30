import Foundation

/// Finds numbers with their units, and pairs of numbers that form a range or a change
/// (SPEC §5.1). Works from left to right on text in which code, links and options are
/// already hidden, and never starts again inside something it has passed.
nonisolated struct QuantityScanner {
    private(set) var ranges: [QuantityRange] = []
    private(set) var singles: [Quantity] = []
    /// Decimals inside versions, paths, dates and names. They are not compared, but a
    /// number that turns up there was not lost.
    private(set) var embedded: [Quantity] = []
    /// Small numbers written as words, such as `five seconds`.
    private(set) var spelledOut: [Quantity] = []
    /// Two neighbouring singles joined in words that SPEC §5.1 does not list, such as
    /// `30 ms to under 10 ms` or `1.5 GB 上升到了 2 GB`. They stay singles. Such a pair only
    /// shows that a range of the other text was kept.
    private(set) var looseRanges: [QuantityRange] = []

    private let source: String
    private let text: TextUnits

    /// `hidden` has the same length as `source`.
    init(_ source: String, hidden: TextUnits) {
        self.source = source
        text = hidden.map(Self.halfWidth)
        scan()
        looseRanges = zip(singles, singles.dropFirst()).compactMap(looseRange)
    }

    /// Full-width digits, letters and signs count like their ordinary forms. Commas and
    /// colons do not: in Chinese text they are punctuation.
    private static func halfWidth(_ unit: Unicode.Scalar) -> Unicode.Scalar {
        guard ("\u{FF01}"..."\u{FF5D}").contains(unit), let plain = Unicode.Scalar(unit.value - 0xFEE0),
              plain.isWordUnit || ["-", ".", "/", "+", "="].contains(plain)
        else { return unit }
        return plain
    }

    private mutating func scan() {
        var index = 0
        while index < text.count {
            let isInsideWord = text.unit(at: index - 1)?.isWordUnit == true
            if !isInsideWord, let end = opaqueEnd(at: index) {
                index = scanOpaque(index..<end)
            } else if let first = number(at: index) {
                index = append(first)
            } else if let quantity = spelledOutInChinese(at: index) {
                spelledOut.append(quantity)
                index = quantity.range.upperBound
            } else {
                index += 1
            }
        }
    }

    /// Adds `first`, or the range it begins, and returns where to go on.
    private mutating func append(_ first: Quantity) -> Int {
        if let range = range(from: first) {
            ranges.append(range)
            return range.range.upperBound
        }
        singles.append(first)
        return first.range.upperBound
    }

    // MARK: Words, versions, paths and dates

    /// End of something that is skipped as a whole: a name, path, version, address or date.
    private func opaqueEnd(at index: Int) -> Int? {
        let unit = text[index]
        if unit.isLetter || unit == "_" { return wordEnd(from: index) }
        if unit == "/" || unit == "." || unit == "~" { return pathEnd(from: index) }
        guard unit.isDigit else { return nil }
        return dateOrVersionEnd(from: index) ?? identifierEnd(from: index)
    }

    /// `UTF-8`, `step-1.2`, `v1.2.3` and `src/main.swift` are one word each.
    private func wordEnd(from start: Int) -> Int {
        var index = start
        while let unit = text.unit(at: index) {
            if unit.isWordUnit {
                index += 1
            } else if ["-", ".", "/", "\\", "@"].contains(unit), text.unit(at: index + 1)?.isWordUnit == true {
                index += 2
            } else {
                break
            }
        }
        return index
    }

    /// `/usr/lib/python3.10`, `./build` and `~/tmp`.
    private func pathEnd(from start: Int) -> Int? {
        if let previous = text.unit(at: start - 1), !previous.isHorizontalSpace, !previous.isLineBreak, previous.isASCII, !previous.isPunctuation {
            return nil
        }
        var index = start
        while let unit = text.unit(at: index), unit == "." || unit == "~" { index += 1 }
        guard text.unit(at: index) == "/", let next = text.unit(at: index + 1), next.isLetter || next == "." || next == "_" else { return nil }
        while let unit = text.unit(at: index), unit.isWordUnit || ["-", ".", "/", "~", "@", "+", "%"].contains(unit) { index += 1 }
        while index > start, text[index - 1] == "." { index -= 1 }
        return index
    }

    private func digitsEnd(from start: Int) -> Int {
        var index = start
        while text.unit(at: index)?.isDigit == true { index += 1 }
        return index
    }

    /// `2026-12-22`, `10:30`, `1.2.3-beta` and `192.168.0.1`.
    private func dateOrVersionEnd(from start: Int) -> Int? {
        let first = digitsEnd(from: start)
        guard let separator = text.unit(at: first), text.unit(at: first + 1)?.isDigit == true else { return nil }
        let second = digitsEnd(from: first + 1)
        let hasThird = text.unit(at: second) == separator && text.unit(at: second + 1)?.isDigit == true
        switch separator {
        case ".":
            return hasThird ? wordEnd(from: start) : nil
        case "-", "/":
            guard hasThird, first - start <= 4, second - first <= 3 else { return nil }
            let third = digitsEnd(from: second + 1)
            guard third - second <= 5, text.unit(at: third) != "." || text.unit(at: third + 1)?.isDigit != true else { return nil }
            var end = wordEnd(from: third)
            // The time of an ISO 8601 date.
            while text.unit(at: end) == ":" || text.unit(at: end) == "+", text.unit(at: end + 1)?.isDigit == true { end = wordEnd(from: end + 1) }
            return end
        case ":":
            guard first - start <= 2, second - first == 3 else { return nil }
            var end = hasThird ? digitsEnd(from: second + 1) : second
            if hasThird, text.unit(at: end) == ".", text.unit(at: end + 1)?.isDigit == true { end = digitsEnd(from: end + 1) }
            return text.unit(at: end)?.isWordUnit == true ? nil : end
        default:
            return nil
        }
    }

    /// `3f2a9c` or `0x1F`: digits and letters mixed, but not a number with its unit.
    private func identifierEnd(from start: Int) -> Int? {
        let digits = digitsEnd(from: start)
        var letters = digits
        while let unit = text.unit(at: letters), unit.isLetter || unit == "_" { letters += 1 }
        guard letters > digits, text.unit(at: letters)?.isDigit == true, scientificExponent(at: digits) == nil else { return nil }
        return wordEnd(from: start)
    }

    /// Passes a word, except that `between A and B` and `five seconds` are looked into.
    private mutating func scanOpaque(_ range: Range<Int>) -> Int {
        let word = source.text(at: range).lowercased()
        if word == "between", let range = betweenRange(from: range) {
            ranges.append(range)
            return range.range.upperBound
        }
        if let quantity = spelledOut(word, at: range) {
            spelledOut.append(quantity)
        }
        for part in text[range].split(whereSeparator: { !$0.isDigit && $0 != "." }) {
            let numbers = part.split(separator: ".")
            guard numbers.count == 2, part.first != ".", part.last != "." else { continue }
            embedded.append(Quantity(
                value: ExactDecimal(integer: Self.string(numbers[0]), fraction: Self.string(numbers[1])),
                hasFraction: true, isUncertain: true, range: part.startIndex..<part.endIndex, text: source.text(at: range)
            ))
        }
        return range.upperBound
    }

    private static func string(_ units: some Sequence<Unicode.Scalar>) -> String {
        String(String.UnicodeScalarView(units))
    }

    private static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60,
    ]
    private static let chineseNumerals: [Unicode.Scalar: Int] = [
        "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
    ]

    /// `five seconds` and `five-second`.
    private func spelledOut(_ word: String, at range: Range<Int>) -> Quantity? {
        let parts = word.split(separator: "-", maxSplits: 1)
        guard let value = Self.numberWords[String(parts[0])] else { return nil }
        var quantity = Quantity(value: ExactDecimal(integer: "\(value)"), range: range, text: "")
        if parts.count == 2 {
            guard let unit = MeasurementUnit(word: String(parts[1])) else { return nil }
            quantity.unit = .known(unit)
        } else {
            attachUnit(to: &quantity)
        }
        quantity.text = source.text(at: quantity.range)
        return quantity.knownUnit == nil ? nil : quantity
    }

    /// `五秒`, but not the end of `十五秒`.
    private func spelledOutInChinese(at index: Int) -> Quantity? {
        guard let value = Self.chineseNumerals[text[index]],
              text.unit(at: index - 1).flatMap({ Self.chineseNumerals[$0] }) == nil
        else { return nil }
        var quantity = Quantity(value: ExactDecimal(integer: "\(value)"), range: index..<index + 1, text: "")
        attachUnit(to: &quantity)
        quantity.text = source.text(at: quantity.range)
        return quantity.knownUnit == nil ? nil : quantity
    }

    // MARK: Numbers

    private func isMinus(_ unit: Unicode.Scalar?) -> Bool { unit == "-" || unit == "\u{2212}" }

    /// Where a hyphen can only be a minus sign: at the start of a line, after white space, an
    /// opening bracket, an assignment, other punctuation or Chinese text.
    private func isSignBoundary(before index: Int) -> Bool {
        guard let previous = text.unit(at: index - 1) else { return true }
        if previous.isLineBreak || previous.properties.isWhitespace { return true }
        if previous == TextUnits.mask || previous.isWordUnit || isMinus(previous) { return false }
        switch previous.properties.generalCategory {
        case .closePunctuation: return false
        default: return previous != "%"
        }
    }

    /// A number at `index` with its sign and unit. `isEndOfRange` allows a sign directly after
    /// the word or mark that joins the two ends.
    private func number(at index: Int, isEndOfRange: Bool = false) -> Quantity? {
        var start = index
        var isNegative = false
        if isMinus(text.unit(at: start)) || text.unit(at: start) == "+" {
            guard isEndOfRange || isSignBoundary(before: start) else { return nil }
            isNegative = text[start] != "+"
            start += 1
        }
        let startsWithPoint = text.unit(at: start) == "." && (start > index || isSignBoundary(before: start))
        guard text.unit(at: startsWithPoint ? start + 1 : start)?.isDigit == true else { return nil }

        var quantity = Quantity(range: index..<start, text: "")
        var integer = "0"
        var end = start
        if !startsWithPoint {
            end = digitsEnd(from: start)
            integer = plain(start..<end)
            if let grouped = groupedEnd(from: start, firstGroup: end) {
                end = grouped.end
                integer = plain(start..<end)
                quantity.isUncertain = grouped.isUncertain
            }
        }
        var fraction = ""
        if text.unit(at: end) == ".", text.unit(at: end + 1)?.isDigit == true {
            let fractionEnd = digitsEnd(from: end + 1)
            fraction = plain(end + 1..<fractionEnd)
            end = fractionEnd
            quantity.hasFraction = true
        }
        quantity.value = ExactDecimal(isNegative: isNegative, integer: integer, fraction: fraction)
        if let european = europeanEnd(from: start) {
            end = european
            quantity.value = nil
            quantity.isUncertain = true
        }
        quantity.hasUnclearSign = start == index && !isEndOfRange && isMinus(text.unit(at: index - 1))
        quantity.isRate = isRateMentioned(before: index)
        quantity.range = index..<end
        if let exponent = scientificExponent(at: end) {
            scale(&quantity, by: exponent.power, end: exponent.end)
        }
        attachUnit(to: &quantity)
        if case .none = quantity.unit, let magnitude = magnitudeWord(at: quantity.range.upperBound) {
            scale(&quantity, by: magnitude.power, end: magnitude.end)
            attachUnit(to: &quantity)
        }
        quantity.isVersion = isNamedAsVersion(quantity)
        quantity.text = source.text(at: quantity.range)
        return quantity
    }

    private func plain(_ range: Range<Int>) -> String {
        Self.string(text[range].filter(\.isDigit))
    }

    private func scale(_ quantity: inout Quantity, by power: Int, end: Int) {
        quantity.value = quantity.value?.shifted(by: power)
        quantity.isUncertain = true
        quantity.range = quantity.range.lowerBound..<end
    }

    /// `1,000,000`: at most three digits, then groups of exactly three. Digits grouped with
    /// spaces could also be separate numbers.
    private func groupedEnd(from start: Int, firstGroup end: Int) -> (end: Int, isUncertain: Bool)? {
        guard end - start <= 3, text[start] != "0", let separator = text.unit(at: end),
              [",", " ", "\u{A0}", "\u{2009}", "\u{202F}"].contains(separator)
        else { return nil }
        var index = end
        while text.unit(at: index) == separator, digitsEnd(from: index + 1) == index + 4 { index += 4 }
        guard index > end, separator != "," || text.unit(at: index) != "," || text.unit(at: index + 1)?.isDigit != true else { return nil }
        return (index, separator != ",")
    }

    /// `1.234,56` is a grouped number in some countries and two numbers in others.
    private func europeanEnd(from start: Int) -> Int? {
        var index = digitsEnd(from: start)
        guard index - start <= 3, index > start, text[start] != "0" else { return nil }
        let first = index
        while text.unit(at: index) == ".", digitsEnd(from: index + 1) == index + 4 { index += 4 }
        guard index > first, text.unit(at: index) == "," else { return nil }
        let end = digitsEnd(from: index + 1)
        return (2...3).contains(end - index) && text.unit(at: end) != "." ? end : nil
    }

    /// `1.5e-3`, `1.5×10^3` or `1.5 × 10⁻³`, from the end of the mantissa.
    private func scientificExponent(at index: Int) -> (power: Int, end: Int)? {
        func exponent(from start: Int, allowsSuperscript: Bool) -> (power: Int, end: Int)? {
            let superscripts: [Unicode.Scalar: Character] = [
                "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4", "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9", "⁻": "-",
            ]
            var number = ""
            var end = start
            while let unit = text.unit(at: end), number.count < 5 {
                if allowsSuperscript, let digit = superscripts[unit] {
                    number.append(digit)
                } else if !allowsSuperscript, unit.isDigit || number.isEmpty && (isMinus(unit) || unit == "+") {
                    number.append(isMinus(unit) ? "-" : Character(unit))
                } else {
                    break
                }
                end += 1
            }
            guard let power = Int(number), text.unit(at: end)?.isWordUnit != true else { return nil }
            return (power, end)
        }
        if text.unit(at: index) == "e" || text.unit(at: index) == "E" {
            return exponent(from: index + 1, allowsSuperscript: false)
        }
        let sign = text.skippingSpaces(from: index)
        guard let times = text.unit(at: sign), ["×", "x", "X", "*", "·"].contains(times) else { return nil }
        let ten = text.skippingSpaces(from: sign + 1)
        guard text.unit(at: ten) == "1", text.unit(at: ten + 1) == "0" else { return nil }
        return text.unit(at: ten + 2) == "^"
            ? exponent(from: ten + 3, allowsSuperscript: false) : exponent(from: ten + 2, allowsSuperscript: true)
    }

    /// `万`, `million`, `k` and others, which translations often resolve.
    private func magnitudeWord(at index: Int) -> (power: Int, end: Int)? {
        let start = text.skippingSpaces(from: index)
        for (word, power) in [("万亿", 12), ("千万", 7), ("百万", 6), ("十万", 5), ("亿", 8), ("万", 4), ("千", 3), ("百", 2)]
        where text.hasPrefix(word, at: start) {
            return (power, start + word.utf16.count)
        }
        var end = start
        while text.unit(at: end)?.isLetter == true { end += 1 }
        guard end > start, text.unit(at: end)?.isWordUnit != true else { return nil }
        let word = source.text(at: start..<end)
        let powers = start == index
            ? ["k": 3, "K": 3, "w": 4, "W": 4, "M": 6, "B": 9, "bn": 9]
            : ["hundred": 2, "thousand": 3, "million": 6, "billion": 9, "trillion": 12]
        return (powers[word] ?? powers[word.lowercased()]).map { ($0, end) }
    }

    // MARK: Units

    /// Reads the unit after the number and extends its range over it.
    private func attachUnit(to quantity: inout Quantity) {
        let end = quantity.range.upperBound
        var start = text.skippingSpaces(from: end)
        // `a 5-second timeout`
        if start == end, text.unit(at: start) == "-", text.unit(at: start + 1)?.isLetter == true { start += 1 }

        if let (name, unit) = MeasurementUnit.chineseNames.first(where: { text.hasPrefix($0.name, at: start) }) {
            finish(&quantity, unit, end: start + name.utf16.count)
            return
        }
        if let name = MeasurementUnit.otherChineseNames.first(where: { text.hasPrefix($0, at: start) }) {
            quantity.unit = .unknown(symbol: nil)
            quantity.range = quantity.range.lowerBound..<start + name.utf16.count
            return
        }
        if let symbol = text.unit(at: start), ["%", "％", "‰", "°", "℃", "℉"].contains(symbol) {
            let end = symbol == "°" && ["C", "F"].contains(text.unit(at: start + 1)) ? start + 2 : start + 1
            quantity.unit = .unknown(symbol: nil)
            quantity.range = quantity.range.lowerBound..<end
            return
        }
        var wordEnd = start
        while text.unit(at: wordEnd)?.isLetter == true { wordEnd += 1 }
        let isAttached = start == end
        guard wordEnd > start else { return }
        let word = source.text(at: start..<wordEnd)
        if text.unit(at: wordEnd)?.isWordUnit != true {
            if let unit = MeasurementUnit(word: word) {
                finish(&quantity, unit, end: wordEnd)
                return
            }
            if magnitudeWord(at: end) != nil { return }
        } else {
            while text.unit(at: wordEnd)?.isWordUnit == true { wordEnd += 1 }
        }
        let isSymbol = MeasurementUnit.otherSymbols.contains(word) || MeasurementUnit.isUnusualSpelling(word)
        if isAttached || isSymbol || MeasurementUnit.otherNames.contains(word.lowercased()) {
            quantity.unit = .unknown(symbol: isSymbol ? word : nil)
            quantity.range = quantity.range.lowerBound..<wordEnd
        }
    }

    private func finish(_ quantity: inout Quantity, _ unit: MeasurementUnit, end: Int) {
        if let compoundEnd = compoundUnitEnd(from: end) {
            quantity.unit = .compound(unit)
            quantity.isRate = true
            quantity.range = quantity.range.lowerBound..<compoundEnd
        } else {
            quantity.unit = .known(unit)
            quantity.range = quantity.range.lowerBound..<end
        }
    }

    /// `m/s`, `m²`, `米每秒` and `metres per second` are not just metres.
    private func compoundUnitEnd(from index: Int) -> Int? {
        func wordEnd(from start: Int) -> Int {
            var end = start
            while let unit = text.unit(at: end), unit.isLetter || unit.isUnifiedHan && end - start < 2 { end += 1 }
            return end
        }
        guard let next = text.unit(at: index) else { return nil }
        if ["²", "³", "⁻", "^"].contains(next) {
            var end = index + 1
            while let unit = text.unit(at: end), unit.isDigit || isMinus(unit) || unit == "¹" || unit == "²" || unit == "³" { end += 1 }
            return end
        }
        let start = text.skippingSpaces(from: index)
        if text.unit(at: start) == "每" { return wordEnd(from: start + 1) }
        if ["/", "·", "*"].contains(next) {
            let unit = text.skippingSpaces(from: index + 1)
            let end = wordEnd(from: unit)
            return end > unit ? end : nil
        }
        guard start > index else { return nil }
        for word in ["per", "squared", "cubed"] where text.hasPrefix(word, at: start, ignoringCase: true) {
            let end = start + word.utf16.count
            guard text.unit(at: end)?.isWordUnit != true else { continue }
            return word == "per" ? wordEnd(from: text.skippingSpaces(from: end)) : end
        }
        return nil
    }

    /// Looks back a few words within the clause.
    private func isRateMentioned(before index: Int) -> Bool {
        var start = index
        while start > 0, index - start < 24, !text[start - 1].isLineBreak, !["。", "，", "；", ".", ";"].contains(text[start - 1]) { start -= 1 }
        let clause = source.text(at: start..<index).lowercased()
        return clause.contains("每") || clause.split(whereSeparator: { !$0.isLetter }).contains { $0 == "per" || $0 == "every" || $0 == "each" }
    }

    private func isNamedAsVersion(_ quantity: Quantity) -> Bool {
        guard quantity.hasFraction, quantity.unit == .none else { return false }
        if text.unit(at: text.skippingSpaces(from: quantity.range.upperBound)) == "版" { return true }
        var end = quantity.range.lowerBound
        while end > 0, text[end - 1].isHorizontalSpace || text[end - 1] == ":" || text[end - 1] == "：" { end -= 1 }
        let before = source.text(at: max(end - 8, 0)..<end).lowercased()
        return ["版", "版本", "版本号"].contains { before.hasSuffix($0) }
            || ["version", "versions", "ver", "release", "v"].contains { word in
                before.hasSuffix(word) && !(before.dropLast(word.count).last?.isLetter ?? false)
            }
    }

    // MARK: Ranges

    private static let symbols: Set<Unicode.Scalar> = ["-", "–", "~", "～"]
    private static let words = ["降至", "降到", "升至", "升到", "增至", "增到", "减至", "减到", "至", "到"]

    /// The range that begins with `first`, if a complete connecting word or mark and another
    /// number follow. Other text in between is never skipped.
    private func range(from first: Quantity) -> QuantityRange? {
        let end = first.range.upperBound
        let start = text.skippingSpaces(from: end)
        guard let mark = text.unit(at: start) else { return nil }
        if Self.symbols.contains(mark) {
            let next = text.skippingSpaces(from: start + 1)
            guard let second = number(at: next, isEndOfRange: true) else { return nil }
            var range = joined(first, second)
            if mark == "-" || mark == "–", start > end {
                // `5.0 - 3.0`, `10 ms - 2.5 times` and `1.5 -2.0` may not be ranges at all.
                range.isAmbiguous = next == start + 1 || isDescending(range) || first.unit != .none && second.unit == .none
            } else if mark == "-" {
                range.isAmbiguous = isDescending(range)
            }
            return range
        }
        if let word = Self.words.first(where: { text.hasPrefix($0, at: start) }) {
            return number(at: text.skippingSpaces(from: start + word.utf16.count), isEndOfRange: true).map { joined(first, $0) }
        }
        guard start > end, let second = numberAfterWord("to", at: start) else { return nil }
        return joined(first, second)
    }

    private func betweenRange(from word: Range<Int>) -> QuantityRange? {
        guard let first = number(at: text.skippingSpaces(from: word.upperBound), isEndOfRange: true) else { return nil }
        let end = first.range.upperBound
        let start = text.skippingSpaces(from: end)
        guard start > end, let second = numberAfterWord("and", at: start) else { return nil }
        return joined(first, second, from: word.lowerBound)
    }

    /// Everything between the two numbers has to be a few words of the same clause, one of
    /// which says that the first leads to the second or that both are limits.
    private func looseRange(_ first: Quantity, _ second: Quantity) -> QuantityRange? {
        let gap = first.range.upperBound..<second.range.lowerBound
        guard gap.count <= 24, !text[gap].contains(where: { $0.isLineBreak || $0 == TextUnits.mask || Self.clauseMarks.contains($0) }) else { return nil }
        let between = source.text(at: gap)
        let words = between.lowercased().split { !$0.isLetter }
        let lead = source.text(at: max(first.range.lowerBound - 12, 0)..<first.range.lowerBound).lowercased().split { !$0.isLetter }
        let trail = source.text(at: second.range.upperBound..<min(second.range.upperBound + 3, text.count))

        if words == ["from"], lead.last == "to" {
            // `to 5 ms from 10 ms` names the end first.
            var range = joined(first, second)
            swap(&range.start, &range.end)
            return range
        }
        let isChange = words.contains("to") || gap.count <= 10 && ["到", "至", "为", "→"].contains(where: between.contains)
        let isBetween = words.first == "and" && lead.last == "between"
            || ["和", "与", "、"].contains(between.trimmingCharacters(in: .whitespaces)) && trail.contains("之间")
        return isChange || isBetween ? joined(first, second) : nil
    }

    private static let clauseMarks: Set<Unicode.Scalar> = [",", ".", ";", "!", "?", "，", "。", "；", "！", "？"]

    private func numberAfterWord(_ word: String, at index: Int) -> Quantity? {
        guard text.hasPrefix(word, at: index, ignoringCase: true) else { return nil }
        let end = index + word.utf16.count
        let next = text.skippingSpaces(from: end)
        return next > end ? number(at: next, isEndOfRange: true) : nil
    }

    /// A unit or a word such as `万` that is only written once, at the end, counts for both.
    private func joined(_ first: Quantity, _ second: Quantity, from start: Int? = nil) -> QuantityRange {
        var first = first
        if first.unit == .none { first.unit = second.unit }
        if second.isUncertain, !first.isUncertain, let magnitude = trailingMagnitude(of: second) {
            first.value = first.value?.shifted(by: magnitude)
            first.isUncertain = true
        }
        first.isRate = first.isRate || second.isRate
        let range = (start ?? first.range.lowerBound)..<second.range.upperBound
        return QuantityRange(start: first, end: second, range: range, text: source.text(at: range))
    }

    private func trailingMagnitude(of quantity: Quantity) -> Int? {
        var index = quantity.range.lowerBound
        while let unit = text.unit(at: index), unit.isDigit || [".", ",", "+"].contains(unit) || isMinus(unit) { index += 1 }
        return magnitudeWord(at: index)?.power
    }

    private func isDescending(_ range: QuantityRange) -> Bool {
        guard let start = Double(range.start.value?.description ?? ""), let end = Double(range.end.value?.description ?? "") else { return false }
        return start >= end
    }
}

private extension Unicode.Scalar {
    nonisolated var isUnifiedHan: Bool { properties.isUnifiedIdeograph }
}
