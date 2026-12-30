import Foundation

nonisolated struct ServerSentEvent: Equatable, Sendable {
    /// The `event` field. Chat Completions uses none; `error` reports a failure.
    var name: String?
    var data: String
}

/// Splits a byte stream into server-sent events. Comments and other fields than `event` and
/// `data` are dropped, as the standard says.
///
/// Lines are decoded once they are complete, so characters that arrive split over several
/// packets are never torn apart. Every line has to be valid text, also one that is dropped:
/// a broken one means that something of the reply is missing.
nonisolated struct ServerSentEventParser: Sendable {
    struct InvalidText: Error {}

    private var line: [UInt8] = []
    private var name: String?
    private var data: [String] = []
    /// The event that is being read has a field of any kind.
    private var hasFields = false
    private var previousByteWasCR = false
    private var isFirstLine = true

    /// Bytes or an event are still waiting for their end. Whatever they contain does not
    /// count when the connection closes now.
    var hasUnfinishedEvent: Bool {
        !line.isEmpty || hasFields
    }

    /// Returns the event this byte completed, if any.
    mutating func receive(_ byte: UInt8) throws(InvalidText) -> ServerSentEvent? {
        defer { previousByteWasCR = byte == 0x0D }
        switch byte {
        case 0x0A where previousByteWasCR:
            return nil
        case 0x0A, 0x0D:
            defer { line.removeAll(keepingCapacity: true) }
            return try finishLine()
        default:
            line.append(byte)
            return nil
        }
    }

    private mutating func finishLine() throws(InvalidText) -> ServerSentEvent? {
        if isFirstLine {
            isFirstLine = false
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line.removeFirst(3) }
        }
        guard !line.isEmpty else {
            defer { (name, data, hasFields) = (nil, [], false) }
            // An error counts even when the service adds no details.
            guard !data.isEmpty || name == "error" else { return nil }
            return ServerSentEvent(name: name, data: data.joined(separator: "\n"))
        }
        guard String(validating: line, as: UTF8.self) != nil else { throw InvalidText() }
        guard line.first != UInt8(ascii: ":") else { return nil }
        hasFields = true
        let colon = line.firstIndex(of: UInt8(ascii: ":")) ?? line.endIndex
        var value = line[colon...].dropFirst()
        if value.first == UInt8(ascii: " ") { value.removeFirst() }
        switch String(decoding: line[..<colon], as: UTF8.self) {
        case "event": name = String(decoding: value, as: UTF8.self)
        case "data": data.append(String(decoding: value, as: UTF8.self))
        default: break
        }
        return nil
    }
}
