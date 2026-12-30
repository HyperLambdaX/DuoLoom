import AppKit
import SwiftUI

/// The one colour behind a window with a title bar, title bar included. It is opaque, except that
/// on macOS 26 and in dark appearance the title bar lets a little of the desktop through, less and
/// less towards its lower edge (SPEC §2.6).
final class WindowBackdropView: NSView {
    private static let topOpacity: CGFloat = 0.84

    private let color: NSColor
    private let material = NSVisualEffectView()
    private let sheet = NSView()
    private let gradient = CAGradientLayer()

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        material.material = .underWindowBackground
        material.blendingMode = .behindWindow
        sheet.wantsLayer = true
        sheet.layer?.addSublayer(gradient)
        addSubview(material)
        addSubview(sheet)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    private var isTranslucent: Bool {
        guard #available(macOS 26.0, *) else { return false }
        return effectiveAppearance.isDark && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
        material.isHidden = !isTranslucent
        gradient.colors = [color.withAlphaComponent(isTranslucent ? Self.topOpacity : 1).cgColor, color.cgColor]
    }

    override func layout() {
        super.layout()
        let titlebar = NSRect(x: 0, y: 0, width: bounds.width, height: safeAreaInsets.top)
        material.frame = titlebar
        sheet.frame = titlebar
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = sheet.bounds
        let top: CGFloat = sheet.layer?.contentsAreFlipped() == true ? 0 : 1
        gradient.startPoint = CGPoint(x: 0.5, y: top)
        gradient.endPoint = CGPoint(x: 0.5, y: 1 - top)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    @objc private func displayOptionsDidChange() {
        needsDisplay = true
    }
}

/// `WindowBackdropView` behind SwiftUI content.
struct WindowBackdrop: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> WindowBackdropView {
        WindowBackdropView(color: color)
    }

    func updateNSView(_ nsView: WindowBackdropView, context: Context) {}
}

extension NSWindow {
    /// The system's tall title bar on the backdrop of the content. A toolbar decides the height and
    /// where the system puts the window controls and the title.
    func useUnifiedTitlebar(_ toolbar: NSToolbar, color: NSColor) {
        styleMask.insert(.fullSizeContentView)
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        backgroundColor = color
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.allowsDisplayModeCustomization = false
        self.toolbar = toolbar
        toolbarStyle = .unified
    }
}
