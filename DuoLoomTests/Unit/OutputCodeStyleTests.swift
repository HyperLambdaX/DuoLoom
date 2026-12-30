import AppKit
import Testing
@testable import DuoLoom

@Suite("Code in the translation (SPEC §5.1, R07)")
struct OutputCodeStyleTests {
    private let scrollView: NSScrollView
    private let view: OutputTextView
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 260), styleMask: [.titled], backing: .buffered, defer: true
    )

    init() {
        (scrollView, view) = OutputTextView.makeScrollable(font: .systemFont(ofSize: 15), lineSpacing: 6)
        window.isReleasedWhenClosed = false
        scrollView.frame = window.contentView!.bounds
        window.contentView!.addSubview(scrollView)
    }

    /// The parts that look like code.
    private var styled: [String] {
        let storage = view.textStorage!
        var parts: [String] = []
        storage.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            parts.append((storage.string as NSString).substring(with: range))
            let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
            #expect(font?.isFixedPitch == true)
        }
        return parts
    }

    private func stream(_ pieces: [String]) {
        view.setText("")
        pieces.forEach(view.append)
    }

    @Test("Text appears at once, and becomes code when the closing delimiter arrives")
    func closingDelimiter() {
        stream(["Run `swi"])
        #expect(view.string == "Run `swi")
        #expect(styled.isEmpty)
        view.append("ft test")
        #expect(styled.isEmpty)
        view.append("` first.\n\n```sh\nswift build\n")
        #expect(styled == ["`swift test`"])
        view.append("``")
        #expect(styled == ["`swift test`"])
        view.append("`\nDone")
        #expect(styled == ["`swift test`", "```sh\nswift build\n```"])
        #expect(view.string == "Run `swift test` first.\n\n```sh\nswift build\n```\nDone")

        // What follows is ordinary text again.
        let storage = view.textStorage!
        let font = storage.attribute(.font, at: storage.length - 1, effectiveRange: nil) as? NSFont
        #expect(font?.pointSize == 15 && font?.isFixedPitch == false)
        #expect(storage.attribute(.paragraphStyle, at: 5, effectiveRange: nil) != nil)
    }

    @Test("A style is taken back when more text shows that it was not code")
    func correction() {
        stream(["a `b`"])
        #expect(styled == ["`b`"])
        view.append("` c")
        #expect(styled.isEmpty)
        // Inline code inside a fence that closes later becomes part of the block.
        stream(["```md\nuse `x` here\n"])
        #expect(styled == ["`x`"])
        view.append("```")
        #expect(styled == ["```md\nuse `x` here\n```"])
    }

    @Test("Any split of the stream gives the same characters and the same look", arguments: 1...9)
    func anySplit(_ size: Int) {
        let text = "先运行 `swift test`：\r\n\r\n```sh\r\nswift test --filter 中文\r\n```\n\n- `a` 和 ``b`c``\n- 未闭合 ` 的\n\n𠀀 `𠀀` 完"
        view.setText(text)
        let whole = NSAttributedString(attributedString: view.textStorage!)
        let scalars = Array(text.unicodeScalars)
        stream(stride(from: 0, to: scalars.count, by: size).map { start in
            String(String.UnicodeScalarView(scalars[start..<min(start + size, scalars.count)]))
        })
        #expect(view.string == text)
        #expect(view.textStorage!.isEqual(to: whole))
        #expect(styled == ["`swift test`", "```sh\r\nswift test --filter 中文\r\n```", "`a`", "``b`c``", "`𠀀`"])
    }

    @Test("Copying code takes plain text with its delimiters and nothing else")
    func plainCopy() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("duoloom.unit.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        view.privatePasteboard = pasteboard
        view.setText("Run `swift test` first.")
        view.mark([NSRange(location: 4, length: 12)])
        view.selectAll(nil)
        view.copy(nil)
        #expect(pasteboard.string(forType: .string) == "Run `swift test` first.")
        #expect(pasteboard.data(forType: .rtf) == nil)
        #expect(pasteboard.data(forType: .html) == nil)
    }

    @Test("Streaming code moves neither the selection nor the scroll position")
    func readerIsNotDisturbed() throws {
        view.setText((1...60).map { "第 \($0) 段有一点文字，还有 `code \($0)`。\n\n" }.joined())
        view.layoutManager!.ensureLayout(for: view.textContainer!)
        view.sizeToFit()
        view.scroll(NSPoint(x: 0, y: 300))
        let offset = scrollView.contentView.bounds.origin.y
        try #require(offset > 0)
        view.setSelectedRange(NSRange(location: 40, length: 6))
        for piece in ["```sh\n", "swift", " test\n", "``", "`\n", "结束 `x", "`"] {
            view.append(piece)
            view.layoutManager!.ensureLayout(for: view.textContainer!)
            #expect(scrollView.contentView.bounds.origin.y == offset)
            #expect(view.selectedRange() == NSRange(location: 40, length: 6))
        }
    }

    @Test("Marks change the display only and disappear with the next text")
    func marks() {
        view.setText("Wait 10 s, then 5 m.")
        let storage = NSAttributedString(attributedString: view.textStorage!)
        func marked(at location: Int) -> Bool {
            view.layoutManager!.temporaryAttribute(.underlineStyle, atCharacterIndex: location, effectiveRange: nil) != nil
        }
        // A place outside the text is ignored.
        view.mark([NSRange(location: 5, length: 4), NSRange(location: 16, length: 40)])
        #expect(marked(at: 5) && marked(at: 8) && marked(at: 18) && !marked(at: 9))
        #expect(view.textStorage!.isEqual(to: storage))
        view.mark([NSRange(location: 0, length: 4)])
        #expect(marked(at: 0) && !marked(at: 5))
        view.mark([])
        #expect(!marked(at: 0))
    }

    @Test("A long reply in small pieces stays fast to show")
    func longReply() {
        let paragraph = "这一段说明 `swift test` 的结果，延迟从 10 ms 降到 5 ms。\n\n```sh\nswift build --configuration release\n```\n\n- 第一项\n- 第二项\n\n"
        let pieces = String(repeating: paragraph, count: 250).split(by: 7)
        view.setText("")
        let clock = ContinuousClock()
        var slowest = Duration.zero
        let total = clock.measure {
            for piece in pieces { slowest = max(slowest, clock.measure { view.append(piece) }) }
        }
        #expect(view.string.utf16.count == paragraph.utf16.count * 250)
        // 5,000 pieces and more, unoptimised. A frame has 16 ms.
        #expect(total / pieces.count < .milliseconds(2), "\(total / pieces.count) each, \(slowest) at most")
        // The worst case: a block that has not been closed yet is looked at again each time.
        view.setText("```\n" + String(repeating: "let value = 1\n", count: 2000))
        let open = clock.measure { for _ in 0..<50 { view.append("let x = 2\n") } }
        #expect(open / 50 < .milliseconds(16), "\(open / 50)")
    }
}

private extension String {
    func split(by size: Int) -> [String] {
        let characters = Array(self)
        return stride(from: 0, to: characters.count, by: size).map { String(characters[$0..<min($0 + size, characters.count)]) }
    }
}
