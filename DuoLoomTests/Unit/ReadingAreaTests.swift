import AppKit
import SwiftUI
import Testing
@testable import DuoLoom

/// The columns and bars of the real reading window, which is never shown.
@Suite("Reading window: columns, errors and the bottom bar (SPEC §2.2)", .disabled(if: Live.isEnabled))
struct ReadingAreaTests {
    private let provider = ScriptedProvider()
    private let pasteboard = FakePasteboard()
    private let scheduler = ManualScheduler()
    private let services = makeServices()
    private let model: ReadingModel
    private let reading: ReadingWindowController

    init() {
        let model = ReadingModel(pasteboard: pasteboard, services: services, provider: provider, verifier: TechnicalVerifier(), scheduler: scheduler)
        services.onChange = { [weak model] _ in model?.modelDidChange() }
        self.model = model
        reading = ReadingWindowController(
            model: model, services: services, preferences: Preferences(defaults: makeDefaults()),
            activation: AppActivation(), openSettings: { _ in }
        )
    }

    private var content: NSView { reading.window.contentView! }

    private func view<View: NSView>(_ type: View.Type) throws -> View {
        func find(in view: NSView) -> View? {
            (view as? View) ?? view.subviews.lazy.compactMap(find).first
        }
        return try #require(find(in: content))
    }

    private func resize(_ size: NSSize) {
        reading.window.setFrame(NSRect(origin: .zero, size: size), display: false)
        content.layoutSubtreeIfNeeded()
    }

    private func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: content) }

    /// Moves the divider so that the translation is `width` wide.
    private func narrowTranslation(to width: CGFloat) throws {
        let split = try view(NSSplitView.self)
        split.setPosition(split.bounds.width - split.dividerThickness - width, ofDividerAt: 0)
        content.layoutSubtreeIfNeeded()
    }

    /// Lets the window follow the model.
    private func layOut() async {
        await settle()
        content.layoutSubtreeIfNeeded()
    }

    /// How far each column is from its end.
    private var restBelow: [CGFloat] {
        ([reading.sourceView, reading.outputView] as [NSTextView]).map {
            $0.frame.maxY - ($0.enclosingScrollView?.contentView.bounds.maxY ?? 0)
        }
    }

    private func lines(_ count: Int) -> String {
        Array(repeating: "一行译文", count: count).joined(separator: "\n")
    }

    @Test("U03: a failure is explained in the translation column, below what arrived, and is no part of it",
          arguments: [("", false), ("一行译文", false), ("long", false), ("long", true)])
    func failure(_ partial: String, isSmall: Bool) async throws {
        resize(isSmall ? ReadingMetrics.minimumSize : ReadingMetrics.defaultSize)
        let partial = partial == "long" ? lines(60) : partial
        reading.sourceView.replaceAllText(with: "Hello", cause: .paste)
        if !partial.isEmpty { provider.send(partial) }
        let reason = "macOS did not allow reading the key. Allow it, or enter the key again."
        provider.fail(TranslationFailure.settings(reason))
        await eventually { !model.session.isInFlight }
        await settle()
        content.layoutSubtreeIfNeeded()

        let note = try view(TranslationNoteView.self), scroll = try #require(reading.outputView.enclosingScrollView)
        #expect(!note.isHiddenOrHasHiddenAncestor)
        #expect(note.text == (partial.isEmpty ? "" : "Translation incomplete. ") + reason)
        #expect(note.frame.height >= note.height(forWidth: note.frame.width))
        let place = frame(note), bar = content.bounds.maxY - ReadingMetrics.bottomBarHeight
        #expect(place.maxY <= bar)
        #expect(place.minX > content.bounds.midX - 1)
        if partial.isEmpty {
            #expect(place.minY == frame(scroll).minY + ReadingMetrics.textInset)
        } else if partial.count > 100 {
            // The text scrolls above it.
            #expect(frame(scroll).maxY <= place.minY)
            #expect(frame(scroll).height > 60)
        } else {
            let text = reading.outputView.contentHeight - ReadingMetrics.textInset
            #expect(place.minY == frame(scroll).minY + text + ReadingMetrics.noteGap)
        }

        #expect(model.footer.status == .none)
        #expect(model.footer.showsSettingsButton && model.footer.canRetry && !model.footer.canCopy)
        #expect(!model.copyTranslation())
        #expect(pasteboard.writes.isEmpty)
        #expect(reading.outputView.string == partial)
        reading.outputView.selectAll(nil)
        #expect(reading.outputView.selectedRange().length == partial.utf16.count)

        // Trying again takes the explanation away and gives the text its room back.
        model.performCommandReturn()
        #expect(await eventually { note.isHiddenOrHasHiddenAncestor })
        #expect(abs(frame(scroll).maxY - bar) < 1)
    }

    @Test("U03: a long explanation scrolls by itself; it never reaches the bottom bar and leaves a long text most of the column",
          arguments: ["", "short", "long"])
    func longFailure(_ partial: String) async throws {
        resize(ReadingMetrics.minimumSize)
        try narrowTranslation(to: ReadingMetrics.minimumPaneWidth)
        reading.sourceView.replaceAllText(with: "Hello", cause: .paste)
        if !partial.isEmpty { provider.send(partial == "short" ? "一行译文" : lines(60)) }
        provider.fail(TranslationFailure.settings(
            "Translation Gateway for Engineering and Documentation rejected the request for organization/technical-translation-large-2026-06-production (400): "
                + String(repeating: "当前请求包含模型暂不支持的参数，", count: 10) + "… Check the model settings."
        ))
        await eventually { !model.session.isInFlight }
        await layOut()

        let note = try view(ReadingNoteView.self), scroll = try #require(reading.outputView.enclosingScrollView)
        let bar = content.bounds.maxY - ReadingMetrics.bottomBarHeight
        let column = bar - frame(scroll).minY
        #expect(frame(note).maxY == bar)
        #expect(!note.isHidden)
        // All of it can be reached.
        let all = try #require(note.scrollView.documentView)
        #expect(all.frame.height == note.height(forWidth: note.bounds.width))
        #expect(all.frame.height > note.bounds.height)
        note.scrollView.contentView.scroll(to: NSPoint(x: 0, y: all.frame.height - note.bounds.height))
        #expect(note.scrollView.contentView.bounds.maxY == all.frame.maxY)

        switch partial {
        case "": #expect(frame(note).minY == frame(scroll).minY)
        case "short":
            // The text is complete and the explanation has the rest.
            #expect(note.showsLine)
            #expect(frame(scroll).height == reading.outputView.contentHeight)
            #expect(frame(note).height > column * ReadingMetrics.noteShare)
        default:
            #expect(note.showsLine)
            #expect(frame(note).height <= column * ReadingMetrics.noteShare)
            #expect(frame(scroll).height >= column / 2)
            #expect(frame(scroll).maxY == frame(note).minY)
            reading.outputView.scrollToEndOfDocument(nil)
            #expect(restBelow[1] < 1)
        }
        #expect(!model.footer.canCopy)
        reading.outputView.selectAll(nil)
        #expect(reading.outputView.selectedRange().length == reading.outputView.string.utf16.count)

        // With more room it stands below the text again.
        resize(NSSize(width: 1100, height: 900))
        await layOut()
        if partial != "long" {
            #expect(all.frame.height == note.bounds.height)
            #expect(!note.showsLine)
        }
    }

    @Test("U03: laying out a long note again keeps a reader just above the end of the translation")
    func readingAboveNote() throws {
        resize(ReadingMetrics.minimumSize)
        try narrowTranslation(to: ReadingMetrics.minimumPaneWidth)
        let scroll = try #require(reading.outputView.enclosingScrollView)
        let pane = try #require(scroll.superview as? ReadingPaneView)
        let note = try view(ReadingNoteView.self)
        reading.outputView.setText(lines(60))
        note.note.text = String(repeating: "A long explanation. ", count: 100)
        pane.layoutContent()
        try #require(note.showsLine && note.frame.height > 80)
        let clip = scroll.contentView
        let end = reading.outputView.frame.maxY - clip.bounds.height
        for gap: CGFloat in [0, 20, 50, 80, 200] {
            clip.scroll(to: NSPoint(x: 0, y: end - gap))
            let before = clip.bounds
            pane.layoutContent()
            #expect(clip.bounds == before)
        }
    }

    @Test("U03: copying, or pasting nothing, leaves the bottom bar and the last lines where they are", arguments: ["copy", "paste", "failed copy"])
    func positionAfterFeedback(_ action: String) async throws {
        resize(ReadingMetrics.minimumSize)
        try narrowTranslation(to: ReadingMetrics.minimumPaneWidth)
        services.select(try await WindowSnapshot.longModel(in: services), for: .reading)
        let more = String(repeating: "\nMore text", count: 40)
        reading.sourceView.replaceAllText(
            with: "Run `swift test --filter ImporterTests` after 1000 ms, see https://a.example/a/long/path/to/x." + more, cause: .paste
        )
        provider.send("请在 1 s 后运行 `swift build --filter ImporterTests`，见 https://b.example/a/long/path/to/y。" + more)
        provider.finish()
        #expect(await eventually { model.footer.finding?.place != nil })
        await layOut()
        let status = model.footer.status, bar = try view(ReadingSplitView.self).bottomInset
        #expect(bar > ReadingMetrics.bottomBarHeight)
        reading.sourceView.scrollToEndOfDocument(nil)
        reading.outputView.scrollToEndOfDocument(nil)

        func check() async throws {
            await layOut()
            #expect(restBelow.allSatisfy { abs($0) < 1 })
        }
        try await check()
        switch action {
        case "copy": #expect(model.copyTranslation())
        case "paste":
            pasteboard.content = nil
            reading.pasteAndTranslate()
        default:
            pasteboard.failsWrites = true
            #expect(!model.copyTranslation())
        }
        try await check()
        #expect(try view(ReadingSplitView.self).bottomInset == bar)
        if action != "failed copy" {
            #expect(model.feedback != nil)
            #expect(model.footer.status == status)
        }
        scheduler.advance(by: .seconds(3))
        try await check()
        #expect(model.footer.status == status)
        #expect(try view(ReadingSplitView.self).bottomInset == bar)
    }

    @Test("P2-01: a failed copy keeps the bottom bar height and preserves scroll positions just above the end")
    func failedCopyKeepsNearEndPositions() async throws {
        resize(ReadingMetrics.minimumSize)
        try narrowTranslation(to: ReadingMetrics.minimumPaneWidth)
        services.select(try await WindowSnapshot.longModel(in: services), for: .reading)
        let more = String(repeating: "\nMore text", count: 40)
        reading.sourceView.replaceAllText(
            with: "Run `swift test --filter ImporterTests` after 1000 ms, see https://a.example/a/long/path/to/x." + more, cause: .paste
        )
        provider.send("请在 1 s 后运行 `swift build --filter ImporterTests`，见 https://b.example/a/long/path/to/y。" + more)
        provider.finish()
        #expect(await eventually { model.footer.finding?.place != nil })
        await layOut()
        let bar = try view(ReadingSplitView.self).bottomInset
        #expect(bar > ReadingMetrics.bottomBarHeight)

        let sourceClip = try #require(reading.sourceView.enclosingScrollView).contentView
        let outputClip = try #require(reading.outputView.enclosingScrollView).contentView
        pasteboard.failsWrites = true

        for gap: CGFloat in [0, 5, 10, 20, 40] {
            sourceClip.scroll(to: NSPoint(x: 0, y: reading.sourceView.frame.maxY - sourceClip.bounds.height - gap))
            outputClip.scroll(to: NSPoint(x: 0, y: reading.outputView.frame.maxY - outputClip.bounds.height - gap))
            await layOut()
            let before = restBelow
            #expect(!model.copyTranslation())
            await layOut()
            #expect(try view(ReadingSplitView.self).bottomInset == bar)
            #expect(zip(restBelow, before).allSatisfy { abs($0 - $1) < 1 })

            scheduler.advance(by: .seconds(3))
            await layOut()
            #expect(try view(ReadingSplitView.self).bottomInset == bar)
            #expect(zip(restBelow, before).allSatisfy { abs($0 - $1) < 1 })
        }
    }

    @Test("P2-02: empty paste feedback and copy failure hint time out independently; retrying copy clears the failure")
    func emptyPasteKeepsCopyFailureHint() async {
        reading.sourceView.replaceAllText(with: "Hello", cause: .paste)
        provider.send("你好")
        provider.finish()
        #expect(await eventually { model.session.hasCompleteResult })

        pasteboard.failsWrites = true
        #expect(!model.copyTranslation())
        #expect(model.footer.status == .warning("Copy failed. Try again."))

        scheduler.advance(by: .seconds(1))
        pasteboard.content = nil
        reading.pasteAndTranslate()
        #expect(model.feedback == .nothingToPaste)
        #expect(model.footer.status == .warning("Copy failed. Try again."))

        // Two seconds later (3 s after failed copy), the bar restores while the paste button still shows its warning.
        scheduler.advance(by: .seconds(2))
        #expect(model.footer.status == .success("Translated"))
        #expect(model.feedback == .nothingToPaste)

        // One second later (3 s after empty paste), the button feedback clears.
        scheduler.advance(by: .seconds(1))
        #expect(model.feedback == nil)

        // A successful retry copy clears an active failure hint immediately.
        #expect(!model.copyTranslation())
        #expect(model.footer.status == .warning("Copy failed. Try again."))
        pasteboard.failsWrites = false
        #expect(model.copyTranslation())
        #expect(model.feedback == .copied)
        #expect(model.footer.status == .success("Translated"))
    }

    @Test("A reader in the middle of a text stays there when the bottom bar grows")
    func positionInTheMiddle() async throws {
        resize(ReadingMetrics.minimumSize)
        services.select(try await WindowSnapshot.longModel(in: services), for: .reading)
        reading.sourceView.replaceAllText(with: "Wait 1000 ms and run `swift test`." + String(repeating: "\nMore", count: 60), cause: .paste)
        provider.send("请等待 1 s，再运行 `swift build`。" + String(repeating: "\n更多", count: 60))
        await layOut()
        let clip = try #require(reading.outputView.enclosingScrollView).contentView
        clip.scroll(to: NSPoint(x: 0, y: 200))
        provider.finish()
        #expect(await eventually { model.footer.finding?.place != nil })
        await layOut()
        #expect(clip.bounds.minY == 200)
    }

    @Test("U01: the controls on the right end 12 pt from the edge, and the titles fit in the narrowest columns", arguments: [true, false])
    func headers(isSmall: Bool) async throws {
        resize(isSmall ? ReadingMetrics.minimumSize : ReadingMetrics.defaultSize)
        for (width, title, button) in [
            (ReadingMetrics.minimumPaneWidth, "English", ReadingMetrics.pasteButtonWidth),
            (ReadingMetrics.minimumPaneWidth, "Simplified Chinese", ReadingMetrics.copyButtonWidth),
        ] {
            let text = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: ReadingMetrics.barFontSize, weight: .semibold)]).width
            #expect(ReadingMetrics.margin(windowWidth: isSmall ? 680 : 960) + ceil(text) + 8 + button + ReadingMetrics.barMargin <= width + (isSmall ? 0 : 4))
        }
        // The buttons say something else after a click and keep their size.
        func sizes() -> [CGSize] {
            [NSHostingController(rootView: AnyView(ReadingPasteButton(model: model) {})), NSHostingController(rootView: AnyView(ReadingCopyButton(model: model) {}))]
                .map { $0.sizeThatFits(in: NSSize(width: 400, height: 100)) }
        }
        let before = sizes()
        #expect(before.map(\.width) == [ReadingMetrics.pasteButtonWidth, ReadingMetrics.copyButtonWidth])
        _ = model.clipboardTextForPaste()
        #expect(model.feedback == .nothingToPaste)
        #expect(sizes() == before)
        #expect(reading.sourceView.textContainerInset.width == ReadingMetrics.margin(windowWidth: isSmall ? 680 : 960) - 5)
    }

    @Test("A double click on the divider gives both columns the same width again")
    func balancedColumns() throws {
        resize(ReadingMetrics.defaultSize)
        try narrowTranslation(to: 300)
        let split = try view(ReadingSplitView.self)
        #expect(split.subviews[1].frame.width == 300)
        split.onDividerDoubleClick()
        #expect(abs(split.subviews[0].frame.width - split.subviews[1].frame.width) <= 1)
    }

    @Test("U01: the columns start below the title bar and end above the bottom bar; the last line can be read")
    func columns() async throws {
        resize(ReadingMetrics.defaultSize)
        reading.sourceView.replaceAllText(with: "Hello", cause: .paste)
        provider.send(lines(60))
        provider.finish()
        await eventually { !model.session.isInFlight }
        await settle()
        content.layoutSubtreeIfNeeded()
        let split = try view(NSSplitView.self), scroll = try #require(reading.outputView.enclosingScrollView)
        let titlebar = reading.window.frame.height - reading.window.contentLayoutRect.height
        #expect(titlebar > 30)
        #expect(frame(split).minY == titlebar)
        #expect(frame(split).maxY == content.bounds.maxY)
        #expect(frame(scroll).minY == titlebar + ReadingMetrics.headerHeight)
        #expect(frame(scroll).maxY == content.bounds.maxY - ReadingMetrics.bottomBarHeight)

        // More text follows, so the last lines fade. At the end nothing does.
        #expect(scroll.layer?.mask != nil)
        reading.outputView.scrollToEndOfDocument(nil)
        #expect(scroll.layer?.mask == nil)
    }

    @Test("U03: at 680 pt every button of the bottom bar stays in one line, also with a long model name and the longest status")
    func narrowBar() async throws {
        services.select(try await WindowSnapshot.longModel(in: services), for: .reading)
        let bar = NSHostingController(rootView: ReadingBottomBar(model: model, services: services, openServices: {}))
        func size() -> (minimum: CGFloat, height: CGFloat) {
            let height = bar.sizeThatFits(in: NSSize(width: ReadingMetrics.minimumSize.width, height: .greatestFiniteMagnitude)).height
            return (bar.sizeThatFits(in: .zero).width, height)
        }
        reading.sourceView.replaceAllText(with: "Hello", cause: .paste)
        provider.fail(TranslationFailure.settings("Denied"))
        #expect(await eventually { model.footer.canRetry && model.footer.showsSettingsButton })
        #expect(size().minimum <= ReadingMetrics.minimumSize.width)
        #expect(size().height <= ReadingMetrics.bottomBarHeight)

        reading.sourceView.replaceAllText(with: "Run `swift test --filter ImporterTests` after 1000 ms, see https://a.example/x.", cause: .paste)
        provider.send("请在 1 s 后运行 `swift build --filter ImporterTests`，见 https://b.example/y。")
        provider.finish()
        #expect(await eventually { model.footer.finding?.place != nil })
        #expect(size().minimum <= ReadingMetrics.minimumSize.width)
        // The status needs more lines there, and the window's bar grows with it.
        let height = size().height
        #expect(height > ReadingMetrics.bottomBarHeight)
        resize(ReadingMetrics.minimumSize)
        await settle()
        content.layoutSubtreeIfNeeded()
        let scroll = try #require(reading.outputView.enclosingScrollView)
        #expect(abs(frame(scroll).maxY - (content.bounds.maxY - ceil(height))) < 1)
    }

    @Test("Short service names leave no extra space on the left, while long ones keep at least a 40 pt floor")
    func menuLabelWidth() {
        func width(of view: some View, in size: NSSize = NSSize(width: 400, height: 100)) -> CGFloat {
            NSHostingController(rootView: view).sizeThatFits(in: size).width
        }
        for name in ["AI", "Kimi", "GLM", "Groq", "OpenAI", "DeepSeek"] {
            let split = width(of: MenuLabel(text: "Flash", fontSize: ReadingMetrics.barFontSize, serviceName: name))
            let plain = width(of: MenuLabel(text: "\(name) · Flash", fontSize: ReadingMetrics.barFontSize))
            #expect(abs(split - plain) <= 4, "Unexpected extra width for \(name): split=\(split), plain=\(plain)")
        }
        let aiWidth = width(of: MenuLabel(text: "Flash", fontSize: ReadingMetrics.barFontSize, serviceName: "AI"))
        let openAIWidth = width(of: MenuLabel(text: "Flash", fontSize: ReadingMetrics.barFontSize, serviceName: "OpenAI"))
        #expect(openAIWidth - aiWidth > 20)

        let shortFloor = width(
            of: MinimumWidth(limit: 40) { Text("AI").font(.system(size: ReadingMetrics.barFontSize)).lineLimit(1) },
            in: NSSize(width: 0, height: 100)
        )
        #expect(shortFloor < 25)
        let longFloor = width(
            of: MinimumWidth(limit: 40) {
                Text("Translation Gateway for Engineering").font(.system(size: ReadingMetrics.barFontSize)).lineLimit(1)
            },
            in: NSSize(width: 0, height: 100)
        )
        #expect(longFloor >= 28 && longFloor <= 40.5)

        let capped = width(of: WidthLimit(width: ReadingMetrics.modelMenuMaximumWidth) {
            MenuLabel(
                text: "Translation Large · 2026",
                fontSize: ReadingMetrics.barFontSize,
                serviceName: "Translation Gateway for Engineering and Documentation"
            )
        })
        #expect(capped <= ReadingMetrics.modelMenuMaximumWidth)
    }

    @Test("Copying is confirmed for a moment, and another model withdraws the translation")
    func statuses() async {
        reading.sourceView.replaceAllText(with: "Hello", cause: .paste)
        provider.send("你好")
        provider.finish()
        #expect(await eventually { model.footer.canCopy })
        #expect(model.copyTranslation())
        #expect(model.feedback == .copied)
        services.select(SampleServices.otherModel, for: .reading)
        #expect(model.feedback == nil)
        #expect(model.footer.status == .info("Model changed"))
        #expect(model.footer.canRetry && !model.footer.canCopy)
        #expect(reading.outputView.string.isEmpty)
    }
}
