import AppKit

/// Fixed measurements of the compose panel, in points (SPEC §2.1). One source line and two
/// translation lines give about 200 pt.
nonisolated enum ComposeMetrics {
    static let panelWidth: CGFloat = 520
    static let minimumScreenMargin: CGFloat = 16
    /// Concentric with the 30 pt capsules, which are 7 pt from the edge.
    static let cornerRadius: CGFloat = 22

    /// Left and right margin of text, divider and controls.
    static let horizontalMargin: CGFloat = 16
    static let controlHeight: CGFloat = 30
    static let topBarHeight: CGFloat = 44
    /// The bottom bar grows when its status needs more than two lines.
    static let bottomBarHeight: CGFloat = 50
    static let barFontSize: CGFloat = 13
    /// Left and right inset of the text areas. The text itself starts 5 pt further in.
    static let textInset: CGFloat = horizontalMargin - 5

    static let gapSourceToDivider: CGFloat = 8
    static let dividerThickness: CGFloat = 1
    static let gapDividerToTranslation: CGFloat = 8
    static let gapTranslationToBottomBar: CGFloat = 6
    static let gapTranslationToNote: CGFloat = 4

    static let textContainerInset = NSSize(width: 0, height: 4)
    static let sourceFontSize: CGFloat = 16
    static let translationFontSize: CGFloat = 18
    static let translationLineSpacing: CGFloat = 3

    /// Share of the screen's visible height the panel may use before the text scrolls.
    static let maximumHeightFraction: CGFloat = 0.6
    /// Distance from the top of the visible area, as a share of its height.
    static let topOffsetFraction: CGFloat = 0.2
}

/// Vertical arrangement of the compose panel in a flipped (top-left origin) coordinate
/// space. The panel is as tall as its content until it reaches `maximumHeight`; beyond
/// that the two text areas share the remaining space and scroll.
nonisolated struct ComposeLayout: Equatable {
    struct Input: Equatable {
        var width: CGFloat
        var sourceContentHeight: CGFloat
        /// 0 without a translation or a place kept for one.
        var translationContentHeight: CGFloat = 0
        /// Height of the explanation below a failed translation, or 0.
        var noteHeight: CGFloat = 0
        var bottomBarHeight = ComposeMetrics.bottomBarHeight
        var maximumHeight: CGFloat
    }

    var topBar: CGRect
    var source: CGRect
    var divider: CGRect?
    var translation: CGRect?
    var note: CGRect?
    var bottomBar: CGRect
    var totalHeight: CGFloat

    init(_ input: Input) {
        typealias M = ComposeMetrics
        let textWidth = input.width - M.textInset * 2
        let hasTranslation = input.translationContentHeight > 0, hasNote = input.noteHeight > 0
        let noteHeight = input.noteHeight + (hasTranslation && hasNote ? M.gapTranslationToNote : 0)
        let chrome = M.topBarHeight + input.bottomBarHeight
            + (hasTranslation || hasNote
                ? M.gapSourceToDivider + M.dividerThickness + M.gapDividerToTranslation + M.gapTranslationToBottomBar + noteHeight
                : 0)
        let budget = max(input.maximumHeight - chrome, 0)

        var sourceHeight = input.sourceContentHeight
        var translationHeight = input.translationContentHeight
        if sourceHeight + translationHeight > budget {
            let sourceCap = hasTranslation ? max(budget * 0.4, budget - translationHeight) : budget
            sourceHeight = min(sourceHeight, floor(sourceCap))
            translationHeight = min(translationHeight, budget - sourceHeight)
        }

        topBar = CGRect(x: 0, y: 0, width: input.width, height: M.topBarHeight)
        source = CGRect(x: M.textInset, y: topBar.maxY, width: textWidth, height: sourceHeight)
        var cursor = source.maxY
        if hasTranslation || hasNote {
            cursor += M.gapSourceToDivider
            divider = CGRect(
                x: M.horizontalMargin, y: cursor, width: input.width - M.horizontalMargin * 2,
                height: M.dividerThickness
            )
            cursor += M.dividerThickness + M.gapDividerToTranslation
            if hasTranslation {
                translation = CGRect(x: M.textInset, y: cursor, width: textWidth, height: translationHeight)
                cursor += translationHeight
            }
            if hasNote {
                cursor += noteHeight - input.noteHeight
                note = CGRect(
                    x: M.horizontalMargin, y: cursor, width: input.width - M.horizontalMargin * 2, height: input.noteHeight
                )
                cursor += input.noteHeight
            }
            cursor += M.gapTranslationToBottomBar
        }
        bottomBar = CGRect(x: 0, y: cursor, width: input.width, height: input.bottomBarHeight)
        totalHeight = bottomBar.maxY
    }
}

/// Keeps the room of a withdrawn translation until the next one is complete, so the panel does
/// not shrink and grow with every edit (SPEC §2.1). Replacing the whole draft resets it outright;
/// a confirmed sharp deletion narrows the active held height proportionally without losing the
/// original baseline or reacting to uncommitted composition text, and undoing it widens it again.
nonisolated struct HeldHeight: Equatable {
    /// Height currently kept for the translation area while waiting.
    private(set) var height: CGFloat = 0
    /// Settled translation height that `sourceBaseline` belongs to, used as the ceiling when
    /// narrowing across sequential deletions without ratcheting.
    private(set) var ceiling: CGFloat = 0
    /// Confirmed source height when `ceiling` was recorded.
    private(set) var sourceBaseline: CGFloat = 0

    /// Drops the remembered height when a new draft replaces the whole previous one.
    mutating func reset() {
        height = 0
        ceiling = 0
        sourceBaseline = 0
    }

    /// The height to ask for when the content needs `natural`.
    func wanted(_ natural: CGFloat, whileWaiting waits: Bool) -> CGFloat {
        waits ? max(height, natural) : natural
    }

    /// The height for a finished translation while only the draft changes. At the limit of the
    /// screen it stays as it was, also when a shorter draft leaves more room.
    func kept(_ natural: CGFloat) -> CGFloat {
        ceiling > 0 ? min(natural, ceiling) : natural
    }

    /// Fits the held height to the confirmed draft as it is now: narrower after a sharp deletion,
    /// the whole `ceiling` after small edits, one or two deleted lines, or once the text is back
    /// (SPEC §2.1).
    mutating func adjustForConfirmedSource(
        _ sourceHeight: CGFloat, sourceLineHeight: CGFloat, minimumTranslationLine: CGFloat
    ) {
        guard ceiling > 0, sourceBaseline > 0, sourceHeight > 0 else { return }
        let dropped = sourceBaseline - sourceHeight
        let ratio = sourceHeight / sourceBaseline
        guard ratio < 0.65, dropped > sourceLineHeight * 2.2 else {
            height = ceiling
            return
        }
        let scaled = ceil(ceiling * ratio * 1.35)
        let floor = max(minimumTranslationLine, ceil(sourceHeight * 1.25))
        height = min(ceiling, max(scaled, floor))
    }

    /// Records what was laid out. While waiting it only follows growth beyond the current
    /// held height (updating the baseline when a newer translation takes over); once settled
    /// it records the new baseline from the confirmed draft.
    mutating func record(
        _ laidOut: CGFloat, natural: CGFloat, whileWaiting waits: Bool,
        confirmedSourceHeight: CGFloat? = nil
    ) {
        if waits {
            let grown = min(natural, laidOut)
            if grown > height {
                height = grown
                ceiling = grown
                if let confirmedSourceHeight {
                    sourceBaseline = confirmedSourceHeight
                }
            }
        } else {
            height = laidOut
            ceiling = laidOut
            sourceBaseline = laidOut > 0 ? (confirmedSourceHeight ?? 0) : 0
        }
    }
}

/// Screen placement rules shared by both windows (SPEC §7).
nonisolated enum WindowPlacement {
    /// Width of the compose panel on a screen with the given visible frame.
    static func composeWidth(in visibleFrame: CGRect) -> CGFloat {
        min(ComposeMetrics.panelWidth, visibleFrame.width - ComposeMetrics.minimumScreenMargin * 2)
    }

    /// Top-left anchor for a freshly opened compose panel: where the user dragged it on this display,
    /// or horizontally centred and in the upper part of the visible area. Coordinates use AppKit's
    /// bottom-left origin.
    static func composeAnchor(width: CGFloat, in visibleFrame: CGRect, dragged position: CGPoint? = nil) -> CGPoint {
        if let position { return CGPoint(x: visibleFrame.minX + position.x, y: visibleFrame.maxY - position.y) }
        return CGPoint(
            x: (visibleFrame.midX - width / 2).rounded(),
            y: (visibleFrame.maxY - visibleFrame.height * ComposeMetrics.topOffsetFraction).rounded()
        )
    }

    /// Moves, and if necessary shrinks, `frame` so it lies inside `visibleFrame`.
    static func clamp(_ frame: CGRect, to visibleFrame: CGRect) -> CGRect {
        var result = frame
        result.size.width = min(result.width, visibleFrame.width)
        result.size.height = min(result.height, visibleFrame.height)
        result.origin.x = min(max(result.minX, visibleFrame.minX), visibleFrame.maxX - result.width)
        result.origin.y = min(max(result.minY, visibleFrame.minY), visibleFrame.maxY - result.height)
        return result
    }

    /// Picks the visible frame that best contains `frame`, falling back to the first one.
    static func bestVisibleFrame(for frame: CGRect, among visibleFrames: [CGRect]) -> CGRect? {
        visibleFrames.max { lhs, rhs in
            lhs.intersection(frame).area < rhs.intersection(frame).area
        }
    }
}

private extension CGRect {
    nonisolated var area: CGFloat {
        isNull ? 0 : width * height
    }
}
