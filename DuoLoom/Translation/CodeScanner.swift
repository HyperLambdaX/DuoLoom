import Foundation

/// A piece of code with an opening and a closing delimiter.
nonisolated struct CodeSpan: Equatable, Sendable {
    /// Including the delimiters. A fenced block spans whole lines.
    let range: Range<Int>
    /// What the delimiters enclose. For a block, the lines between the two fences.
    let content: Range<Int>
    let isBlock: Bool
}

/// Finds closed Markdown code: fenced blocks and inline code. Anything without its closing
/// delimiter is ordinary text (SPEC §3.1, §5.1). Deciding whether a draft can be submitted,
/// showing a translation and comparing it with its source all use these rules.
///
/// Fences may be indented by any amount, because lists indent them. Inline code ends with
/// its paragraph, list item, heading, quote or table row, so a stray backtick cannot pair up
/// with one much further on.
nonisolated enum CodeScanner {
    struct Result: Equatable, Sendable {
        var spans: [CodeSpan] = []
        /// More text at the end cannot change anything found before this position. It is a
        /// line start outside code, so a later scan can begin here.
        var settledEnd = 0
    }

    static func spans(in text: TextUnits) -> [CodeSpan] {
        scan(text).spans
    }

    /// Scans from `start`, which is 0 or the `settledEnd` of an earlier scan.
    static func scan(_ text: TextUnits, from start: Int = 0) -> Result {
        var result = Result()
        var block = start
        var line = start
        /// Start of the paragraph with the first fence that is not closed. Until it is, its
        /// backticks may pair up with others in that paragraph.
        var openBlock: Int?
        /// The shortest fence of each marker that was not closed. Longer ones are not either.
        var unclosed: [Unicode.Scalar: Int] = [:]
        var settled: Int?

        func settle() {
            if settled == nil { settled = min(block, openBlock ?? block) }
        }

        while line < text.count {
            let (end, next) = lineEnd(in: text, from: line)
            // The last line can still grow into something else.
            if next == nil { settle() }
            let following = next ?? text.count
            if let fence = openingFence(in: text, line..<end) {
                if fence.length < unclosed[fence.marker] ?? .max {
                    if let closing = closingFence(in: text, from: following, for: fence) {
                        if closing.next == nil { settle() }
                        result.spans += inlineCode(in: text, block..<line)
                        let content = following..<max(following, closing.contentEnd)
                        result.spans.append(CodeSpan(range: line..<closing.end, content: content, isBlock: true))
                        line = closing.next ?? text.count
                        block = line
                        continue
                    }
                    unclosed[fence.marker] = fence.length
                }
                openBlock = openBlock ?? block
            }
            if text[line..<end].allSatisfy(\.isHorizontalSpace) || startsBlock(in: text, line..<end) {
                result.spans += inlineCode(in: text, block..<line)
                block = line
            }
            line = following
        }
        result.spans += inlineCode(in: text, block..<text.count)
        settle()
        result.settledEnd = settled ?? text.count
        return result
    }

    // MARK: Lines

    /// End of the line without its break, and the start of the next one. Without a break, or
    /// with a trailing CR that may be half of CRLF, the line is not finished.
    private static func lineEnd(in text: TextUnits, from start: Int) -> (end: Int, next: Int?) {
        var end = start
        while end < text.count, !text[end].isLineBreak { end += 1 }
        guard end < text.count else { return (end, nil) }
        guard text[end] == "\r" else { return (end, end + 1) }
        guard end + 1 < text.count else { return (end, nil) }
        return (end, text[end + 1] == "\n" ? end + 2 : end + 1)
    }

    /// List items, headings, quotes and table rows.
    private static func startsBlock(in text: TextUnits, _ line: Range<Int>) -> Bool {
        var index = line.lowerBound
        while index < line.upperBound, text[index].isHorizontalSpace { index += 1 }
        guard index < line.upperBound else { return false }
        func isFollowedBySpace(_ position: Int) -> Bool {
            position < line.upperBound && text[position].isHorizontalSpace
        }
        switch text[index] {
        case ">", "|": return true
        case "-", "*", "+": return isFollowedBySpace(index + 1)
        case "#":
            while index < line.upperBound, text[index] == "#" { index += 1 }
            return isFollowedBySpace(index)
        case "0"..."9":
            while index < line.upperBound, text[index].isDigit { index += 1 }
            return index < line.upperBound && (text[index] == "." || text[index] == ")") && isFollowedBySpace(index + 1)
        default: return false
        }
    }

    // MARK: Fences

    private struct Fence {
        let marker: Unicode.Scalar
        let length: Int
        let end: Int
    }

    private static func fence(in text: TextUnits, _ line: Range<Int>) -> Fence? {
        var index = line.lowerBound
        while index < line.upperBound, text[index].isHorizontalSpace { index += 1 }
        guard index < line.upperBound, text[index] == "`" || text[index] == "~" else { return nil }
        let start = index
        while index < line.upperBound, text[index] == text[start] { index += 1 }
        return index - start >= 3 ? Fence(marker: text[start], length: index - start, end: index) : nil
    }

    private static func openingFence(in text: TextUnits, _ line: Range<Int>) -> Fence? {
        guard let fence = fence(in: text, line),
              fence.marker != "`" || !text[fence.end..<line.upperBound].contains("`")
        else { return nil }
        return fence
    }

    private static func closingFence(
        in text: TextUnits, from start: Int, for open: Fence
    ) -> (contentEnd: Int, end: Int, next: Int?)? {
        var line = start
        var contentEnd = start
        while line < text.count {
            let (end, next) = lineEnd(in: text, from: line)
            if let fence = fence(in: text, line..<end), fence.marker == open.marker, fence.length >= open.length,
               text[fence.end..<end].allSatisfy(\.isHorizontalSpace) {
                return (contentEnd, end, next)
            }
            guard let next else { return nil }
            contentEnd = end
            line = next
        }
        return nil
    }

    // MARK: Inline code

    /// Spans between two runs of backticks of the same length.
    private static func inlineCode(in text: TextUnits, _ block: Range<Int>) -> [CodeSpan] {
        var runs: [Range<Int>] = []
        var index = block.lowerBound
        while index < block.upperBound {
            guard text[index] == "`" else {
                index += 1
                continue
            }
            let start = index
            while index < block.upperBound, text[index] == "`" { index += 1 }
            runs.append(start..<index)
        }
        guard runs.count > 1 else { return [] }

        var closing = [Int?](repeating: nil, count: runs.count)
        var lastOfLength: [Int: Int] = [:]
        for position in runs.indices.reversed() {
            closing[position] = lastOfLength[runs[position].count]
            lastOfLength[runs[position].count] = position
        }
        var spans: [CodeSpan] = []
        var position = 0
        while position < runs.count {
            guard let end = closing[position] else {
                position += 1
                continue
            }
            spans.append(CodeSpan(
                range: runs[position].lowerBound..<runs[end].upperBound,
                content: runs[position].upperBound..<runs[end].lowerBound, isBlock: false
            ))
            position = end + 1
        }
        return spans
    }
}
