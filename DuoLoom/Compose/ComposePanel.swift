import AppKit

/// The compact floating compose window.
///
/// A borderless, non-activating panel: it becomes the key window and receives typing
/// without activating DuoLoom, so the source app keeps its place, no other DuoLoom
/// window is pulled forward and the current Space, including another app's full-screen
/// Space, is never switched (SPEC §7).
final class ComposePanel: NSPanel {
    var onCloseRequest: () -> Void = {}
    var onSettingsRequest: () -> Void = {}
    var onCopyTranslationRequest: () -> Void = {}
    /// The user clicks in the panel, before the click does anything.
    var onClick: () -> Void = {}
    /// The user starts to drag the panel by one of its bars.
    var onDrag: () -> Void = {}

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: ComposeMetrics.panelWidth, height: 200),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        title = "Write"
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Taking the keyboard from another window of DuoLoom, AppKit leaves the input method connected to
    /// the text there. With system Pinyin every key was then lost in the panel, also Return, once any
    /// key had been pressed in the reading window (measured on macOS 27.2.1).
    override func becomeKey() {
        if let context = NSTextInputContext.current, (context.client as? NSView)?.window !== self {
            context.deactivate()
        }
        super.becomeKey()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onClick() }
        super.sendEvent(event)
    }

    override func performDrag(with event: NSEvent) {
        onDrag()
        super.performDrag(with: event)
    }

    /// A borderless panel has no close button, so the standard close command is routed here.
    override func performClose(_ sender: Any?) {
        onCloseRequest()
    }

    /// Esc reaching the panel itself, for example while a button has keyboard focus.
    override func cancelOperation(_ sender: Any?) {
        onCloseRequest()
    }

    /// The panel can be key while DuoLoom is not the active app, so its own commands are
    /// handled here and the remaining key equivalents (undo, cut, copy, paste, select all)
    /// are offered to the main menu explicitly. Editing shortcuts then behave the same
    /// whether or not AppKit consults the menu of an inactive app.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        if event.isCopyTranslationShortcut {
            onCopyTranslationRequest()
            return true
        }
        if event.isCommand("w") {
            onCloseRequest()
            return true
        }
        if event.isCommand(",") {
            onSettingsRequest()
            return true
        }
        guard event.type == .keyDown else { return false }
        return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
    }
}

/// The compose panel on system glass (SPEC §2.6). The glass shows along the edge; bars and texts
/// share one surface on top of it that is almost opaque.
@available(macOS 26.0, *)
final class GlassBackdropView: NSView {
    /// Width of the edge where only the glass is.
    private static let rim: CGFloat = 1
    private let glass = NSGlassEffectView()
    /// Glass draws a shadow of its own, which the window would cut off along its frame. The
    /// panel has the shadow of a window instead.
    private let clip = NSView()
    private let sheet: SheetView
    private let content: NSView

    init(cornerRadius: CGFloat, content: NSView) {
        self.content = content
        sheet = SheetView(cornerRadius: cornerRadius - Self.rim)
        super.init(frame: .zero)
        glass.cornerRadius = cornerRadius
        clip.wantsLayer = true
        clip.layer?.cornerRadius = cornerRadius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        clip.addSubview(glass)
        for view in [clip, sheet, content] {
            addSubview(view)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        clip.frame = bounds
        glass.frame = clip.bounds
        sheet.frame = bounds.insetBy(dx: Self.rim, dy: Self.rim)
        content.frame = bounds
    }

    @objc private func displayOptionsDidChange() {
        sheet.needsDisplay = true
    }

    private final class SheetView: NSView {
        init(cornerRadius: CGFloat) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = cornerRadius
            layer?.cornerCurve = .continuous
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override var wantsUpdateLayer: Bool { true }

        override func updateLayer() {
            let options = NSWorkspace.shared
            let color = options.accessibilityDisplayShouldReduceTransparency ? NSColor.composeSheetOpaque : .composeSheet
            layer?.backgroundColor = color.cgColor
            layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.6).cgColor
            layer?.borderWidth = options.accessibilityDisplayShouldIncreaseContrast ? 1 : 0
        }
    }
}

/// Background of the compose panel before macOS 26: one opaque warm white surface in light
/// appearance and the frosted system material in dark appearance. As the panel's content view
/// its rounded mask also shapes the window and its shadow.
final class ComposeBackdropView: NSVisualEffectView {
    private let content: NSView

    init(cornerRadius: CGFloat, content: NSView) {
        self.content = content
        super.init(frame: .zero)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        maskImage = Self.maskImage(cornerRadius: cornerRadius)
        let surface = SurfaceView(cornerRadius: cornerRadius)
        for view in [surface, content] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        updateContentAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateContentAppearance()
    }

    /// Views inside an effect view use vibrant colours that are meant to blend with the
    /// material. On the opaque light surface they only look washed out.
    private func updateContentAppearance() {
        content.appearance = effectiveAppearance.isDark ? nil : NSAppearance(named: .aqua)
    }

    private static func maskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }
}

/// The colour shared by the bars and both text areas. The mask of the effect view does not
/// clip subviews, so the surface rounds its own corners.
private final class SurfaceView: NSView {
    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.composeBackground.cgColor
    }
}

/// Hairline highlight along the panel edge. Purely decorative and click-through.
final class PanelEdgeView: NSView {
    private let cornerRadius: CGFloat

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(effectiveAppearance.isDark ? 0.16 : 0.55).setStroke()
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius - 0.5,
            yRadius: cornerRadius - 0.5
        )
        path.lineWidth = 1
        path.stroke()
    }
}

/// Lays out the compose panel's chrome and text areas from a `ComposeLayout`.
final class ComposeContentView: NSView {
    let topBar: NSView
    let sourceScrollView: NSScrollView
    let divider = NSBox()
    let translationScrollView: NSScrollView
    let placeholder: NSView
    let note: NSView
    let bottomBar: NSView

    init(
        topBar: NSView, sourceScrollView: NSScrollView, translationScrollView: NSScrollView,
        placeholder: NSView, note: NSView, bottomBar: NSView
    ) {
        self.topBar = topBar
        self.sourceScrollView = sourceScrollView
        self.translationScrollView = translationScrollView
        self.placeholder = placeholder
        self.note = note
        self.bottomBar = bottomBar
        super.init(frame: .zero)
        divider.boxType = .custom
        divider.borderWidth = 0
        divider.fillColor = .composeDivider
        for view in [divider, translationScrollView, placeholder, note] {
            view.isHidden = true
        }
        for view in [topBar, sourceScrollView, divider, translationScrollView, placeholder, note, bottomBar] {
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func apply(_ layout: ComposeLayout, showsPlaceholder: Bool) {
        topBar.frame = layout.topBar
        sourceScrollView.frame = layout.source
        bottomBar.frame = layout.bottomBar
        for (view, frame) in [
            (divider, layout.divider), (translationScrollView, layout.translation),
            (placeholder, showsPlaceholder ? layout.translation : nil), (note, layout.note),
        ] as [(NSView, CGRect?)] {
            view.isHidden = frame == nil
            if let frame { view.frame = frame }
        }
    }
}
