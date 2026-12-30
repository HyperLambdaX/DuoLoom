import Foundation

/// An exact decimal number, so `2.0` equals `2` and no digit is ever rounded.
nonisolated struct ExactDecimal: Hashable, Sendable, CustomStringConvertible {
    private(set) var isNegative: Bool
    /// Without leading or trailing zeros. Empty for zero.
    private var digits: String
    /// Power of ten of the last digit.
    private var exponent: Int

    init(isNegative: Bool = false, integer: String, fraction: String = "") {
        let all = integer + fraction
        let significant = all.drop { $0 == "0" }
        let trailingZeros = significant.reversed().prefix { $0 == "0" }.count
        digits = String(significant.dropLast(trailingZeros))
        exponent = digits.isEmpty ? 0 : trailingZeros - fraction.count
        self.isNegative = isNegative && !digits.isEmpty
    }

    var magnitude: ExactDecimal {
        var copy = self
        copy.isNegative = false
        return copy
    }

    /// Times ten to the power of `power`.
    func shifted(by power: Int) -> ExactDecimal {
        var copy = self
        if !digits.isEmpty { copy.exponent += power }
        return copy
    }

    var description: String {
        guard !digits.isEmpty else { return "0" }
        let sign = isNegative ? "-" : ""
        guard exponent < 0 else { return sign + digits + String(repeating: "0", count: exponent) }
        let padded = String(repeating: "0", count: max(1 - exponent - digits.count, 0)) + digits
        return "\(sign)\(padded.dropLast(-exponent)).\(padded.suffix(-exponent))"
    }
}

/// The units of SPEC §5.1. Everything else is a unit this version does not know.
nonisolated enum MeasurementUnit: String, CaseIterable, Sendable {
    case ms, s, mm, cm, m, km, MB, GB, Hz, kHz

    /// Compared exactly.
    private var chineseNames: [String] {
        switch self {
        case .ms: ["毫秒"]
        case .s: ["秒"]
        case .mm: ["毫米"]
        case .cm: ["厘米"]
        case .m: ["米"]
        case .km: ["千米", "公里"]
        case .MB: ["兆字节"]
        case .GB: ["吉字节"]
        case .Hz: ["赫兹"]
        case .kHz: ["千赫兹"]
        }
    }

    /// Compared without regard to case.
    private var englishNames: [String] {
        func plurals(_ names: String...) -> [String] { names.flatMap { [$0, $0 + "s"] } }
        return switch self {
        case .ms: plurals("millisecond")
        case .s: plurals("second")
        case .mm: plurals("millimeter", "millimetre")
        case .cm: plurals("centimeter", "centimetre")
        case .m: plurals("meter", "metre")
        case .km: plurals("kilometer", "kilometre")
        case .MB: plurals("megabyte")
        case .GB: plurals("gigabyte")
        case .Hz: ["hertz"]
        case .kHz: ["kilohertz"]
        }
    }

    /// Longest first, so `毫米` is not read as something ending in `米`.
    static let chineseNames: [(name: String, unit: MeasurementUnit)] = allCases
        .flatMap { unit in unit.chineseNames.map { ($0, unit) } }
        .sorted { $0.0.count > $1.0.count }

    static let englishUnits: [String: MeasurementUnit] = Dictionary(
        uniqueKeysWithValues: allCases.flatMap { unit in unit.englishNames.map { ($0, unit) } }
    )

    /// Symbols are case-sensitive, names are not.
    init?(word: String) {
        if let unit = MeasurementUnit(rawValue: word) ?? Self.englishUnits[word.lowercased()] {
            self = unit
        } else {
            return nil
        }
    }

    // MARK: Units outside SPEC §5.1
    //
    // They are only recognised as the unit of a number, so that `2.5 GHz 到 3 GHz` is a range
    // like any other. Two different symbols are worth a look, nothing more.

    static let otherSymbols: Set<String> = [
        "ns", "us", "µs", "μs", "min", "mins", "h", "hr", "hrs", "sec", "secs", "msec", "msecs", "nm", "um", "µm", "μm", "dm",
        "bit", "kb", "kB", "KB", "KiB", "MiB", "GiB", "TiB", "TB", "PB", "kbps", "Mbps", "Gbps", "MHz", "GHz", "THz", "fps", "rpm",
        "mg", "g", "kg", "lb", "lbs", "mL", "ml", "L", "mV", "V", "kV", "mA", "A", "mW", "W", "kW", "MW", "kWh", "J", "kJ", "N",
        "Pa", "kPa", "MPa", "dB", "K", "px", "pt", "em", "rem", "deg", "rad",
    ]

    static let otherNames: Set<String> = [
        "percent", "minute", "minutes", "hour", "hours", "day", "days", "week", "weeks", "month", "months", "year", "years",
        "nanosecond", "nanoseconds", "microsecond", "microseconds", "nanometer", "nanometers", "micrometer", "micrometers",
        "byte", "bytes", "bits", "kilobyte", "kilobytes", "terabyte", "terabytes", "megahertz", "gigahertz", "times", "degree", "degrees",
        "gram", "grams", "kilogram", "kilograms", "pixel", "pixels", "point", "points", "frame", "frames",
    ]

    static let otherChineseNames = [
        "百分点", "千字节", "太字节", "兆赫兹", "吉赫兹", "平方米", "立方米", "平方公里", "分钟", "小时", "微秒", "纳秒", "微米", "纳米", "分米",
        "字节", "比特", "兆赫", "吉赫", "千克", "公斤", "毫克", "千瓦", "像素", "倍", "天", "周", "年", "度", "克", "吨", "帧", "兆",
    ]

    /// `MS` and `hz`: one of the units, but not as SPEC §5.1 writes it.
    static func isUnusualSpelling(_ word: String) -> Bool {
        allCases.contains { $0.rawValue.lowercased() == word.lowercased() }
    }
}

/// A number in a text with whatever is known about its unit.
nonisolated struct Quantity: Equatable, Sendable {
    enum Unit: Equatable, Sendable {
        case none
        case known(MeasurementUnit)
        /// Part of a unit such as `m/s` or `m²`, of which only the base is known.
        case compound(MeasurementUnit)
        /// Followed by something that this version does not compare. The symbol is given if it
        /// is written the same in every language.
        case unknown(symbol: String?)
    }

    /// `nil` for a notation that can be read in more than one way.
    var value: ExactDecimal?
    var unit = Unit.none
    /// Written with a decimal point.
    var hasFraction = false
    /// Scientific notation, a word such as `万`, or digits grouped in an unusual way. The
    /// value is only good for recognising the same number, not for calling it changed.
    var isUncertain = false
    /// A minus sign or a hyphen: it cannot be told which.
    var hasUnclearSign = false
    /// The clause speaks of a rate, such as `每秒 100 MB`.
    var isRate = false
    /// Named as a version, which is not a measurement.
    var isVersion = false
    var range: Range<Int>
    var text: String

    var knownUnit: MeasurementUnit? {
        if case .known(let unit) = unit { unit } else { nil }
    }

    /// `-1.5 m`, the notation of `fixtures.json`.
    var normalized: String {
        [value?.description ?? text, knownUnit?.rawValue].compactMap(\.self).joined(separator: " ")
    }
}

/// `1.5–2 m`, `从 5 增至 10 ms` or `between 1.5 and 2 m`, in the order in which it is written.
nonisolated struct QuantityRange: Equatable, Sendable {
    var start: Quantity
    var end: Quantity
    var range: Range<Int>
    var text: String
    /// Could be a subtraction or two separate numbers as well.
    var isAmbiguous = false

    var ends: [Quantity] { [start, end] }
}
