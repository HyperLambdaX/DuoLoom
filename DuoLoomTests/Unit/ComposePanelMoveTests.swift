import AppKit
import Testing
@testable import DuoLoom

@Suite("Compose panel after a move (SPEC §2.1, §7)")
struct ComposePanelMoveTests {
    private func makeController(_ board: NSPasteboard, defaults: UserDefaults = makeDefaults()) -> ComposePanelController {
        AppCoordinator(environment: AppEnvironment.mock(defaults: defaults, pasteboard: board)).composeController
    }

    /// The move notification itself has to lead to a new layout. There is one real display,
    /// so the panel starts with the height of an imaginary taller one. It is on screen for a
    /// moment, but fully transparent, click-through, behind everything and without focus.
    @Test("Moving the panel lays it out again for the display it is on")
    func moveNotification() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = makeController(board)
        let panel = controller.panel
        controller.sourceView.string = String(repeating: "Line\n", count: 200)
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        let visibleFrame = try #require(panel.screen?.visibleFrame)
        let limit = floor(visibleFrame.height * ComposeMetrics.maximumHeightFraction)
        var taller = visibleFrame
        taller.size.height *= 1.5
        controller.relayout(visibleFrame: taller)
        try #require(panel.frame.height > limit)

        panel.setFrameOrigin(NSPoint(x: visibleFrame.minX + 20, y: visibleFrame.minY + 20))
        // If someone holds the mouse button at this moment, the layout waits for its release.
        await eventually { panel.frame.height == limit }
        #expect(panel.frame.height == limit)
        #expect(visibleFrame.contains(panel.frame))
        #expect(!panel.isKeyWindow)
    }

    /// The panel is on screen for a moment, as in the test above. Nobody holds the mouse button, so
    /// the drag ends at once.
    @Test("I08: a dragged panel opens in the same place again, also after a restart; growing and a click on the bar change nothing")
    func remembersDraggedPosition() async throws {
        let board = NSPasteboard.withUniqueName(), defaults = makeDefaults()
        defer { board.releaseGlobally() }
        let controller = makeController(board, defaults: defaults)
        let panel = controller.panel
        func corner(_ panel: NSPanel) -> CGPoint { CGPoint(x: panel.frame.minX, y: panel.frame.maxY) }
        controller.placeForOpening()
        let standard = corner(panel)
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        let area = try #require(panel.screen?.visibleFrame)

        // A click on the bar without a move.
        panel.onDrag()
        try await Task.sleep(for: .milliseconds(150))
        #expect(defaults.dictionary(forKey: Preferences.Key.composePositions) == nil)

        // Dragged to the lower part of the screen.
        let dragged = CGPoint(x: area.minX + 40, y: area.minY + panel.frame.height + 30)
        panel.onDrag()
        panel.setFrameTopLeftPoint(dragged)
        #expect(await eventually { defaults.dictionary(forKey: Preferences.Key.composePositions) != nil })
        #expect(corner(panel) == dragged)

        // A long draft has no room below and pushes the panel up. That is not where the user put it.
        controller.sourceView.string = String(repeating: "Line\n", count: 20)
        controller.relayout()
        #expect(corner(panel).y > dragged.y)
        controller.sourceView.string = ""
        controller.relayout()
        controller.placeForOpening()
        #expect(corner(panel) == dragged)

        let relaunched = makeController(board, defaults: defaults)
        relaunched.placeForOpening()
        #expect(corner(relaunched.panel) == dragged)
        let other = makeController(board)
        other.placeForOpening()
        #expect(corner(other.panel) == standard)
    }

    @Test("I08: closed right after the drag, the panel still opens where it was dragged", arguments: [false, true])
    func closedRightAfterTheDrag(opensAtOnce: Bool) async throws {
        let board = NSPasteboard.withUniqueName(), defaults = makeDefaults()
        defer { board.releaseGlobally() }
        let controller = makeController(board, defaults: defaults)
        let panel = controller.panel
        controller.placeForOpening()
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderBack(nil)
        let dragged = CGPoint(x: panel.frame.minX - 150, y: panel.frame.maxY - 100)
        panel.onDrag()
        panel.setFrameTopLeftPoint(dragged)
        panel.orderOut(nil)
        if !opensAtOnce { #expect(await eventually { defaults.dictionary(forKey: Preferences.Key.composePositions) != nil }) }
        controller.placeForOpening()
        #expect(CGPoint(x: panel.frame.minX, y: panel.frame.maxY) == dragged)
        try await Task.sleep(for: .milliseconds(150))
        controller.placeForOpening()
        #expect(CGPoint(x: panel.frame.minX, y: panel.frame.maxY) == dragged)
    }

    @Test("I08: a last position that arrives only after the panel was closed is remembered too")
    func moveArrivesAfterClosing() async throws {
        let board = NSPasteboard.withUniqueName(), defaults = makeDefaults()
        defer { board.releaseGlobally() }
        let controller = makeController(board, defaults: defaults)
        let panel = controller.panel
        controller.placeForOpening()
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderBack(nil)
        let dragged = CGPoint(x: panel.frame.minX - 150, y: panel.frame.maxY - 100)
        panel.onDrag()
        controller.dismiss()
        try #require(!panel.isVisible)
        panel.setFrameTopLeftPoint(dragged)
        #expect(await eventually { defaults.dictionary(forKey: Preferences.Key.composePositions) != nil })
        controller.placeForOpening()
        #expect(CGPoint(x: panel.frame.minX, y: panel.frame.maxY) == dragged)
    }

    enum AfterDrag: String, CaseIterable {
        case waitWhileVisible, waitWhileHidden, reopenImmediately, startNextText
    }

    @Test("I08: an unreported final move survives hiding or starting the next text",
          arguments: AfterDrag.allCases, [false, true])
    func unreportedMove(_ after: AfterDrag, reportsIntermediateMove: Bool) async throws {
        let board = NSPasteboard.withUniqueName(), defaults = makeDefaults()
        defer { board.releaseGlobally() }
        let controller = makeController(board, defaults: defaults)
        let panel = controller.panel
        controller.placeForOpening()
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        let dragged = CGPoint(x: panel.frame.minX - 150, y: panel.frame.maxY - 100)
        panel.onDrag()
        if reportsIntermediateMove {
            panel.setFrameTopLeftPoint(CGPoint(x: dragged.x + 55, y: dragged.y + 30))
        }
        panel.delegate = nil
        panel.setFrameTopLeftPoint(dragged)
        panel.delegate = controller
        try #require(CGPoint(x: panel.frame.minX, y: panel.frame.maxY) == dragged)

        if after == .waitWhileHidden || after == .reopenImmediately { panel.orderOut(nil) }
        if after == .waitWhileVisible || after == .waitWhileHidden {
            #expect(await eventually { defaults.dictionary(forKey: Preferences.Key.composePositions) != nil })
        }
        controller.placeForOpening()
        #expect(CGPoint(x: panel.frame.minX, y: panel.frame.maxY) == dragged)

        // A late callback must not mistake a subsequent frame change for part of the drag.
        panel.orderOut(nil)
        panel.setFrameTopLeftPoint(CGPoint(x: dragged.x + 90, y: dragged.y + 50))
        try await Task.sleep(for: .milliseconds(150))
        let relaunched = makeController(board, defaults: defaults)
        relaunched.placeForOpening()
        #expect(CGPoint(x: relaunched.panel.frame.minX, y: relaunched.panel.frame.maxY) == dragged)
    }

    @Test("I08: text that grows and pushes the panel up during a click on the bar or a drag does not change the place", arguments: [false, true])
    func growsDuringTheDrag(isMoved: Bool) async throws {
        let board = NSPasteboard.withUniqueName(), defaults = makeDefaults()
        defer { board.releaseGlobally() }
        let controller = makeController(board, defaults: defaults)
        let panel = controller.panel
        func saved() -> CGPoint? {
            (defaults.dictionary(forKey: Preferences.Key.composePositions)?.values.first as? String).map(NSPointFromString)
        }
        controller.placeForOpening()
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        let area = try #require(panel.screen?.visibleFrame)
        let low = CGPoint(x: area.minX + 45, y: area.minY + panel.frame.height + 40)
        panel.onDrag()
        panel.setFrameTopLeftPoint(low)
        #expect(await eventually { saved() != nil })
        let first = try #require(saved())
        #expect(first == CGPoint(x: 45, y: area.maxY - low.y))
        try await Task.sleep(for: .milliseconds(100))

        panel.onDrag()
        if isMoved { panel.setFrameTopLeftPoint(CGPoint(x: low.x + 30, y: low.y - 10)) }
        controller.sourceView.string = String(repeating: "Line\n", count: 20)
        controller.relayout()
        #expect(panel.frame.maxY > low.y)
        try await Task.sleep(for: .milliseconds(150))
        #expect(saved() == (isMoved ? CGPoint(x: 75, y: first.y + 10) : first))
    }

    @Test("I08: every display has its own place, measured from the corner of its visible area")
    func positionByDisplay() {
        let preferences = Preferences(defaults: makeDefaults())
        preferences.setComposePosition(CGPoint(x: 40, y: 500), onDisplay: "A")
        preferences.setComposePosition(CGPoint(x: 8.5, y: 12), onDisplay: "B")
        #expect(preferences.composePosition(onDisplay: "A") == CGPoint(x: 40, y: 500))
        #expect(preferences.composePosition(onDisplay: "B") == CGPoint(x: 8.5, y: 12))
        #expect(preferences.composePosition(onDisplay: "C") == nil)
        let area = CGRect(x: 2560, y: 100, width: 1440, height: 858)
        #expect(WindowPlacement.composeAnchor(width: 520, in: area, dragged: CGPoint(x: 40, y: 500)) == CGPoint(x: 2600, y: 458))
        #expect(WindowPlacement.composeAnchor(width: 520, in: area) == CGPoint(x: 3020, y: 786))
    }

    @Test("A long draft shrinks on a shorter display and grows back without another edit")
    func moveBetweenScreens() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = makeController(board)
        let panel = controller.panel
        let draft = controller.sourceView
        let scroll = try #require(draft.enclosingScrollView)
        let tall = NSRect(x: 0, y: 60, width: 2560, height: 1350)
        let short = NSRect(x: 2560, y: 100, width: 1440, height: 858)
        draft.string = String(repeating: "Line\n", count: 100)
        draft.setSelectedRange(NSRange(location: 10, length: 4))

        // Simulate the final top-left position and destination visible frame off screen.
        panel.setFrameTopLeftPoint(NSPoint(x: 300, y: 1100))
        controller.relayout(visibleFrame: tall)
        #expect(panel.frame.height == 810)
        let originalHeight = scroll.frame.height

        panel.setFrameTopLeftPoint(NSPoint(x: 3700, y: 900))
        controller.relayout(visibleFrame: short)
        #expect(panel.frame.height == 514)
        #expect(panel.frame.maxY == 900)
        #expect(panel.frame.maxX == short.maxX)
        #expect(short.contains(panel.frame))
        #expect(scroll.frame.height == originalHeight - (810 - 514))
        #expect(draft.contentHeight > scroll.frame.height)

        panel.setFrameTopLeftPoint(NSPoint(x: 300, y: 600))
        controller.relayout(visibleFrame: tall)
        #expect(panel.frame.height == 810)
        #expect(panel.frame.minY == tall.minY)
        #expect(tall.contains(panel.frame))
        #expect(scroll.frame.height == originalHeight)
        #expect(draft.selectedRange() == NSRange(location: 10, length: 4))
        #expect(!panel.isVisible)
    }
}
