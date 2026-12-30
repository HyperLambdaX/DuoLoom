import AppKit

/// Fades the last lines of a scroll view out while there is more text below. At the end of the
/// text the fade is gone, so the last line can be read (SPEC §2.2).
final class ScrollFade: NSObject {
    private let scrollView: NSScrollView
    private let height: CGFloat
    private let mask = CAGradientLayer()

    init(_ scrollView: NSScrollView, height: CGFloat) {
        self.scrollView = scrollView
        self.height = height
        super.init()
        scrollView.wantsLayer = true
        mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        scrollView.documentView?.postsFrameChangedNotifications = true
        for (name, object) in [
            (NSView.boundsDidChangeNotification, clip), (NSView.frameDidChangeNotification, clip),
            (NSView.frameDidChangeNotification, scrollView.documentView),
        ] {
            NotificationCenter.default.addObserver(self, selector: #selector(update), name: name, object: object)
        }
    }

    var isShown: Bool { scrollView.layer?.mask != nil }

    /// Also to be called when the view is first drawn: until then its layer does not know which way
    /// is up.
    @objc func update() {
        guard let layer = scrollView.layer, let document = scrollView.documentView else { return }
        guard document.frame.maxY - scrollView.contentView.bounds.maxY > 1, layer.bounds.height > height else {
            layer.mask = nil
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = layer.bounds
        mask.locations = [0, NSNumber(value: 1 - height / layer.bounds.height), 1]
        let top: CGFloat = layer.contentsAreFlipped() ? 0 : 1
        mask.startPoint = CGPoint(x: 0.5, y: top)
        mask.endPoint = CGPoint(x: 0.5, y: 1 - top)
        layer.mask = mask
        CATransaction.commit()
    }
}
