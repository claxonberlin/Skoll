import AppKit
import WebKit

/// The nested rounded rectangle: clips the active web view, draws a hairline edge and a soft shadow.
final class WebContainerView: NSView {
    private let clip = NSView()
    private let edge = HairlineView()
    /// The New Tab picture, drawn under the see-through New Tab page: WebKit's own rubber-banding
    /// moves only the page's content over it, and the page's frosted cards blur it.
    let backdrop = BackdropView()
    private weak var webView: WKWebView?

    var isFullScreen = false { didSet { updateGeometry() } }
    /// New Tab background "Translucent" (or a gradient under the whole window): while a New Tab page
    /// shows, the panel has no fill or shadow, just an outline like the sidebar's dividers, so the
    /// window's material runs under the page. Any view showing the New Tab page counts, not just the
    /// one that asked: a tab opened from the New Tab page shows its own copy first, then moves on.
    var translucentNewTab = false { didSet { updateGeometry() } }
    private var seeThrough: Bool {
        (translucentNewTab && (webView === baseWebView || InternalPage(url: webView?.url) == .newTab))
            || (webView as? TabWebView)?.isSeeThrough == true
    }

    func refreshFill() { updateGeometry() }
    /// For the self-test: whether the panel is drawing its own fill.
    var drawsFill: Bool { clip.layer?.backgroundColor != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowOpacity = 1
        layer?.shadowRadius = 3
        layer?.shadowOffset = CGSize(width: 0, height: -0.5)

        clip.wantsLayer = true
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        clip.addSubview(backdrop)
        addSubview(clip)

        edge.wantsLayer = true
        edge.layer?.cornerCurve = .continuous
        addSubview(edge)
        updateGeometry()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    /// A web view that always stays in place underneath (the window's New Tab page): showing it
    /// just uncovers it, already drawn, instead of adding it back and flashing a blank frame first.
    var baseWebView: WKWebView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let baseWebView else { return }
            baseWebView.frame = clip.bounds
            baseWebView.autoresizingMask = [.width, .height]
            clip.addSubview(baseWebView, positioned: .above, relativeTo: backdrop)
        }
    }

    /// Shows the given web view; returns whether the displayed view changed.
    @discardableResult
    func show(_ newWebView: WKWebView?) -> Bool {
        guard newWebView !== webView else { return false }
        if webView !== baseWebView { webView?.removeFromSuperview() }
        webView = newWebView
        if let newWebView, newWebView !== baseWebView {
            newWebView.frame = clip.bounds
            newWebView.autoresizingMask = [.width, .height]
            clip.addSubview(newWebView)
        }
        // The New Tab page stays in place, already drawn, but hidden behind other pages: see-through
        // pages (Privacy, Passwords, History, Bookmarks) would show it otherwise.
        baseWebView?.isHidden = newWebView !== baseWebView
        updateGeometry()
        return true
    }

    override func layout() {
        super.layout()
        clip.frame = bounds
        edge.frame = bounds
        webView?.frame = clip.bounds
        baseWebView?.frame = clip.bounds
        backdrop.frame = clip.bounds
        updateGeometry()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateGeometry()
    }

    private func updateGeometry() {
        // Experiment: 2 pt inset, all four corners equal and concentric with the window's corners.
        let radius = isFullScreen ? 0 : Tokens.webCornerRadius
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        clip.layer?.cornerRadius = radius
        clip.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        clip.layer?.backgroundColor = seeThrough ? nil : (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).cgColor

        edge.isHidden = isFullScreen
        edge.layer?.cornerRadius = radius
        // Translucent: 1 pt of the label colour, as the pinned-tab dividers and background-tab outlines.
        edge.layer?.borderWidth = seeThrough ? 1 : hairline
        edge.layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(seeThrough ? 0.13 : 0.10)
                                        : NSColor.black.withAlphaComponent(0.10)).cgColor
        edge.layer?.backgroundColor = nil

        // A shadow fills under the panel too, so with no fill it would tint the page: none then.
        layer?.shadowOpacity = seeThrough ? 0 : 1
        layer?.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.35 : 0.08).cgColor
        layer?.shadowPath = isFullScreen ? nil : CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
}

/// Draws on top of the web view but never takes clicks.
private final class HairlineView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}


/// The New Tab background behind the page: a photo filling the view (crossfading when it changes)
/// under a light or dark veil, or a plain colour, or nothing.
final class BackdropView: NSView {
    private let picture = CALayer()
    private let veil = CAGradientLayer()
    /// Film grain over Grain Gradients: one noise grain per device pixel, overlay-blended.
    private let grain = CALayer()
    private var grainSize = CGSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        layer?.addSublayer(picture)
        layer?.addSublayer(veil)
        veil.isHidden = true
        grain.compositingFilter = "overlayBlendMode"
        grain.contentsGravity = .topLeft
        grain.masksToBounds = true
        grain.isHidden = true
        layer?.addSublayer(grain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ image: NSImage?, color: NSColor?, grain showGrain: Bool = false) {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.9
        picture.add(fade, forKey: "fade")
        picture.contents = image
        layer?.backgroundColor = color?.cgColor
        // The gradients are made to sit behind the page as they are: no veil, just grain.
        veil.isHidden = image == nil || showGrain
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grain.isHidden = !showGrain
        CATransaction.commit()
        updateVeil()
        updateGrain()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        veil.frame = bounds
        grain.frame = bounds
        CATransaction.commit()
        updateGrain()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        grainSize = .zero
        updateGrain()
    }

    /// Makes the noise once, as big as the screen, so resizing the window never redraws it.
    private func updateGrain() {
        guard !grain.isHidden else { return }
        let scale = window?.backingScaleFactor ?? 2
        let screen = window?.screen?.frame.size ?? bounds.size
        let needed = CGSize(width: max(screen.width, bounds.width) * scale, height: max(screen.height, bounds.height) * scale)
        guard needed.width > grainSize.width || needed.height > grainSize.height else { return }
        // Shared by all windows and made in the background; until it's ready the picture shows without it.
        guard let image = GrainGradients.grain(atLeast: needed, ready: { [weak self] _ in self?.updateGrain() }) else { return }
        grainSize = CGSize(width: image.width, height: image.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grain.contentsScale = scale
        grain.contents = image
        CATransaction.commit()
        updateVeil()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVeil()
    }

    /// Softens the photo, more at the top and bottom, so the page stays legible.
    private func updateVeil() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let tint = { (alpha: CGFloat) in NSColor(white: dark ? 0 : 1, alpha: alpha).cgColor }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Core Animation's y axis points up: the first colour is the bottom.
        veil.colors = dark ? [tint(0.4), tint(0.15), tint(0.35)] : [tint(0.3), tint(0.12), tint(0.28)]
        veil.locations = [0, 0.6, 1]
        // Grain reads stronger on dark colours; ease it off there.
        grain.opacity = dark ? 0.16 : 0.22
        CATransaction.commit()
    }
}
