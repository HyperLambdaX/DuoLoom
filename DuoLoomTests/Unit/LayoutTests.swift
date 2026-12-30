import AppKit
import Testing
@testable import DuoLoom

@Suite("Compose layout")
struct ComposeLayoutTests {
    private func layout(source: CGFloat = 30, translation: CGFloat = 0, note: CGFloat = 0, max: CGFloat = 800) -> ComposeLayout {
        ComposeLayout(ComposeLayout.Input(
            width: ComposeMetrics.panelWidth, sourceContentHeight: source, translationContentHeight: translation,
            noteHeight: note, maximumHeight: max
        ))
    }

    @Test("Without a translation the panel holds the bars and the draft only")
    func compact() {
        let layout = layout()
        #expect(layout.divider == nil && layout.translation == nil && layout.note == nil)
        #expect(layout.source.minY == 44)
        #expect(layout.totalHeight == 124)
    }

    @Test("One source line and two translation lines are about 200 pt high (SPEC §2.1)")
    func reference() {
        let layout = layout(translation: 53)
        #expect(layout.divider?.minY == 82)
        #expect(layout.translation?.minY == 91)
        #expect(layout.translation?.height == 53)
        #expect(layout.bottomBar.minY == 150)
        #expect(layout.totalHeight == 200)
    }

    @Test("Past the height limit the text areas scroll instead of growing the panel")
    func heightLimit() {
        let tall = layout(source: 600, translation: 900, max: 600)
        #expect(tall.totalHeight == 600)
        #expect(tall.source.height < 600)
        #expect((tall.translation?.height ?? 0) < 900)
        #expect(tall.source.height >= 150)

        let shortSource = layout(source: 30, translation: 900, max: 600)
        #expect(shortSource.source.height == 30)
        #expect(shortSource.totalHeight == 600)

        let sourceOnly = layout(source: 2000, max: 600)
        #expect(sourceOnly.totalHeight == 600)
    }

    @Test("An explanation stands below what arrived, or in its place, and is never cut off")
    func note() {
        let alone = layout(note: 32)
        #expect(alone.translation == nil)
        #expect(alone.note?.minY == 91)
        #expect(alone.note?.height == 32)

        let below = layout(translation: 53, note: 32)
        #expect(below.note?.minY == below.translation.map { $0.maxY + ComposeMetrics.gapTranslationToNote })
        #expect(below.bottomBar.minY > below.note?.maxY ?? .infinity)

        let long = layout(translation: 900, note: 32, max: 600)
        #expect(long.totalHeight == 600)
        #expect(long.note?.height == 32)
    }

    @Test("The room of a withdrawn translation stays until the next one is complete (U02)")
    func heldHeight() {
        var held = HeldHeight()
        func lay(_ natural: CGFloat, waits: Bool, limit: CGFloat = .infinity) -> CGFloat {
            let height = min(held.wanted(natural, whileWaiting: waits), limit)
            held.record(height, natural: natural, whileWaiting: waits)
            return height
        }
        // Five lines, then withdrawn, requested and the first line of the next one.
        #expect(lay(125, waits: false) == 125)
        #expect([0, 0, 25, 25].map { lay($0, waits: true) } == [125, 125, 125, 125])
        // It ends with three lines.
        #expect(lay(75, waits: false) == 75)
        // The next one grows to seven lines and keeps them when it is withdrawn halfway.
        #expect([0, 100, 175, 0].map { lay($0, waits: true) } == [75, 100, 175, 175])
        // A long draft leaves less room for a moment.
        #expect(lay(0, waits: true, limit: 90) == 90)
        #expect(lay(0, waits: true) == 175)
        // Nothing to wait for.
        #expect(lay(0, waits: false) == 0)
        #expect(lay(0, waits: true) == 0)
    }

    @Test("What did not fit before is not more room later")
    func heldHeightOfScrolledText() {
        var held = HeldHeight()
        held.record(300, natural: 900, whileWaiting: false)
        #expect(held.wanted(0, whileWaiting: true) == 300)
    }

    @Test("The kept height depends on the draft as it is now, not on what was deleted on the way there")
    func heldHeightFollowsSource() {
        var held = HeldHeight()
        held.record(197, natural: 197, whileWaiting: false, confirmedSourceHeight: 116)
        func height(at source: CGFloat) -> CGFloat {
            held.adjustForConfirmedSource(source, sourceLineHeight: 18, minimumTranslationLine: 30)
            held.record(held.height, natural: 0, whileWaiting: true, confirmedSourceHeight: source)
            return held.height
        }
        let down = [116, 80, 44, 26].map { height(at: $0) }
        #expect(down[0] == 197 && down[1] == 197 && down[2] < 197 && down[3] < down[2])
        #expect([44, 80, 116, 134].map { height(at: $0) } == [down[2], 197, 197, 197])
        // Text of the next translation that needs more room than was left takes over.
        #expect(height(at: 26) == down[3])
        held.record(101, natural: 101, whileWaiting: true, confirmedSourceHeight: 26)
        #expect(height(at: 116) == 101)
    }

    @Test("A confirmed sharp deletion narrows held height regardless of order; 1-2 line deletes keep it and streaming growth stays held")
    func heldHeightNarrowsOnLargeShrink() {
        // 6 lines = 116 pt (18 pt per line + 8 pt inset), 1 line = 26 pt.
        var oneShot = HeldHeight()
        oneShot.record(197, natural: 197, whileWaiting: false, confirmedSourceHeight: 116)
        oneShot.adjustForConfirmedSource(26, sourceLineHeight: 18, minimumTranslationLine: 30)

        var stepByStep = HeldHeight()
        stepByStep.record(197, natural: 197, whileWaiting: false, confirmedSourceHeight: 116)
        // Deleting 1 line (116 -> 98) or 2 lines (116 -> 80) keeps the full 197 pt height.
        stepByStep.adjustForConfirmedSource(98, sourceLineHeight: 18, minimumTranslationLine: 30)
        #expect(stepByStep.wanted(0, whileWaiting: true) == 197)
        stepByStep.adjustForConfirmedSource(80, sourceLineHeight: 18, minimumTranslationLine: 30)
        #expect(stepByStep.wanted(0, whileWaiting: true) == 197)
        // Deleting down to 1 line matches the one-shot deletion exactly.
        stepByStep.adjustForConfirmedSource(26, sourceLineHeight: 18, minimumTranslationLine: 30)
        #expect(stepByStep.wanted(0, whileWaiting: true) == oneShot.wanted(0, whileWaiting: true))
        #expect(oneShot.height >= 30 && oneShot.height < 80)

        // Streaming growth beyond the narrowed height updates the active held height and baseline.
        oneShot.record(101, natural: 101, whileWaiting: true, confirmedSourceHeight: 26)
        #expect(oneShot.wanted(0, whileWaiting: true) == 101)
        oneShot.adjustForConfirmedSource(26, sourceLineHeight: 18, minimumTranslationLine: 30)
        #expect(oneShot.wanted(0, whileWaiting: true) == 101)

        // Deleting 2 lines from a 3-line draft (62 -> 26) still counts as a 2-line edit and stays steady.
        var threeLines = HeldHeight()
        threeLines.record(197, natural: 197, whileWaiting: false, confirmedSourceHeight: 62)
        threeLines.adjustForConfirmedSource(26, sourceLineHeight: 18, minimumTranslationLine: 30)
        #expect(threeLines.wanted(0, whileWaiting: true) == 197)

        // Replacing the whole draft drops the held height outright.
        oneShot.reset()
        #expect(oneShot.height == 0 && oneShot.ceiling == 0 && oneShot.sourceBaseline == 0)
        #expect(oneShot.wanted(0, whileWaiting: true) == 0)
        #expect(oneShot.wanted(30, whileWaiting: true) == 30)
    }
}

@Suite("Reading window layout")
struct ReadingLayoutTests {
    // LiveAppTests renders the same case in the app's own window and checks that
    // the process has a single ReadingWindow, so do not create a second one then.
    @Test("Render long labels at the minimum frame without opening the reading window", .disabled(if: Live.isEnabled))
    func minimumLongLabels() async throws {
        let services = makeServices()
        let model = ReadingModel(
            pasteboard: FakePasteboard(), services: services, provider: ScriptedProvider(), scheduler: ManualScheduler()
        )
        services.onChange = { [weak model] _ in model?.modelDidChange() }
        let reading = ReadingWindowController(
            model: model, services: services, preferences: Preferences(defaults: makeDefaults()),
            activation: AppActivation(), openSettings: { _ in }
        )
        reading.window.appearance = NSAppearance(named: .aqua)
        reading.sourceView.replaceAllText(with: MockTranslationProvider.readingDemoSource, cause: .edit)
        try await WindowSnapshot.saveMinimumReading(reading, services: services)
        #expect(!reading.window.isVisible)
    }
}

@Suite("Window placement")
struct WindowPlacementTests {
    private let screen = CGRect(x: 0, y: 60, width: 2560, height: 1350)
    private let secondary = CGRect(x: 2560, y: 200, width: 1920, height: 1050)

    @Test("The compose panel opens centred in the upper part of the given screen")
    func composeAnchor() {
        let width = WindowPlacement.composeWidth(in: secondary)
        #expect(width == 520)
        let anchor = WindowPlacement.composeAnchor(width: width, in: secondary)
        #expect(anchor.x == secondary.midX - 260)
        #expect(anchor.y == secondary.maxY - 210)
        #expect(anchor.y - secondary.height * ComposeMetrics.maximumHeightFraction >= secondary.minY)
    }

    @Test("A narrow screen shrinks the panel instead of letting it overflow")
    func narrowScreen() {
        let narrow = CGRect(x: 0, y: 0, width: 500, height: 800)
        #expect(WindowPlacement.composeWidth(in: narrow) == 468)
    }

    @Test("Frames are moved back inside the visible area and shrunk if needed")
    func clamp() {
        let offRight = CGRect(x: 2400, y: 500, width: 640, height: 300)
        #expect(WindowPlacement.clamp(offRight, to: screen) == CGRect(x: 1920, y: 500, width: 640, height: 300))

        let belowDock = CGRect(x: 100, y: -40, width: 640, height: 300)
        #expect(WindowPlacement.clamp(belowDock, to: screen).minY == 60)

        let oversized = CGRect(x: -500, y: -500, width: 4000, height: 3000)
        #expect(WindowPlacement.clamp(oversized, to: screen) == screen)

        let inside = CGRect(x: 300, y: 300, width: 960, height: 620)
        #expect(WindowPlacement.clamp(inside, to: screen) == inside)
    }

    @Test("A saved frame is restored on the screen that still contains it")
    func bestScreen() {
        let onSecondary = CGRect(x: 2700, y: 300, width: 960, height: 620)
        #expect(WindowPlacement.bestVisibleFrame(for: onSecondary, among: [screen, secondary]) == secondary)
        // The secondary display was disconnected: fall back to the remaining screen.
        #expect(WindowPlacement.bestVisibleFrame(for: onSecondary, among: [screen]) == screen)
        #expect(WindowPlacement.bestVisibleFrame(for: onSecondary, among: []) == nil)
    }

    @Test("Reading window geometry round-trips through preferences")
    func geometryPersistence() {
        let preferences = Preferences(defaults: makeDefaults())
        #expect(preferences.readingWindowFrame == nil)
        #expect(preferences.readingSplitRatio == nil)

        preferences.readingWindowFrame = CGRect(x: 10, y: 20, width: 960, height: 620)
        preferences.readingSplitRatio = 0.42
        #expect(preferences.readingWindowFrame == CGRect(x: 10, y: 20, width: 960, height: 620))
        #expect(preferences.readingSplitRatio == 0.42)

        preferences.defaults.set(7.0, forKey: Preferences.Key.readingSplitRatio)
        #expect(preferences.readingSplitRatio == nil)
    }
}
