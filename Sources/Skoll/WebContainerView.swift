import AppKit
import WebKit

/// The nested rounded rectangle: clips the active web view, draws a hairline edge and a soft shadow.
final class WebContainerView: NSView {
    private let clip = NSView()
    private let edge = HairlineView()
    private weak var webView: WKWebView?
    /// Holds the web view shown, unless that's `baseWebView`.
    private weak var host: WebViewHost?
    /// For the self-test.
    var hostCount: Int { clip.subviews.count { $0 is WebViewHost } }

    var isFullScreen = false { didSet { updateGeometry() } }
    /// The window has its background (a gradient, a colour or its own material): while a New Tab page
    /// shows, the panel has no fill or shadow, just an outline like the sidebar's dividers, so the
    /// background runs under the page. Any view showing the New Tab page counts, not just the
    /// one that asked: a tab opened from the New Tab page shows its own copy first, then moves on.
    var translucentNewTab = false { didSet { updateGeometry() } }
    private var seeThrough: Bool {
        (translucentNewTab && (webView === baseWebView || (InternalPage(url: webView?.url) == .newTab && webView?.url != Tab.crossingURL)))
            || (webView as? TabWebView)?.isSeeThrough == true
    }

    /// The panel has no fill of its own now (see `seeThrough`); `onSeeThroughChange` runs when that changes.
    private(set) var isSeeThrough = false { didSet { if isSeeThrough != oldValue { onSeeThroughChange?() } } }
    var onSeeThroughChange: (() -> Void)?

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
            clip.addSubview(baseWebView, positioned: .below, relativeTo: nil)
        }
    }

    /// Shows the given web view; returns whether the displayed view changed.
    @discardableResult
    func show(_ newWebView: WKWebView?) -> Bool {
        guard newWebView !== webView else { return false }
        host?.leave()
        host = nil
        webView = newWebView
        if let newWebView, newWebView !== baseWebView {
            // Still in full screen since this tab was last shown: its holder is here, with the stand-in.
            let parked = clip.subviews.lazy.compactMap { $0 as? WebViewHost }.first { $0.webView === newWebView }
            let host = parked ?? WebViewHost(newWebView)
            host.frame = clip.bounds
            host.autoresizingMask = [.width, .height]
            host.isParked = false
            clip.addSubview(host)
            self.host = host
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
        for case let host as WebViewHost in clip.subviews { host.frame = clip.bounds }
        baseWebView?.frame = clip.bounds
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

    // MARK: The top of the page

    /// The strip macOS could take for a title bar, with room to spare: while the pointer is over it the
    /// window can't be moved (see `BrowserWindow.pointerOverPageTop`).
    private var topStrip: NSRect {
        let height = min(60, bounds.height)
        return NSRect(x: 0, y: isFlipped ? 0 : bounds.height - height, width: bounds.width, height: height)
    }
    private var topTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let topTracking { removeTrackingArea(topTracking) }
        // Always: the click that brings the window to the front could drag it too.
        let area = NSTrackingArea(rect: topStrip, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        topTracking = area
        // The strip may have moved under the pointer, or away from it. Not halfway a selection.
        guard let window, NSEvent.pressedMouseButtons == 0 else { return }
        setPointerOverTop(topStrip.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) { setPointerOverTop(true) }
    override func mouseExited(with event: NSEvent) { setPointerOverTop(false) }

    private func setPointerOverTop(_ isOver: Bool) { (window as? BrowserWindow)?.pointerOverPageTop = isOver }

    private func updateGeometry() {
        let seeThrough = self.seeThrough
        isSeeThrough = seeThrough
        // Experiment: 2 pt inset, all four corners equal and concentric with the window's corners.
        let radius = isFullScreen ? 0 : Tokens.webCornerRadius
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        clip.layer?.cornerRadius = radius
        clip.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        clip.layer?.backgroundColor = seeThrough ? nil : (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).cgColor

        edge.isHidden = isFullScreen
        edge.layer?.cornerRadius = radius
        // See-through: 1 pt of the label colour, as the pinned-tab dividers and background-tab outlines.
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


/// The background behind the whole window: a Grain Gradient filling the view (crossfading
/// when it changes), or a plain colour, or nothing.
final class BackdropView: NSView {
    private let picture = CALayer()
    /// Film grain over Grain Gradients: one noise grain per device pixel, overlay-blended.
    private let grain = CALayer()
    private var grainSize = CGSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        layer?.addSublayer(picture)
        grain.compositingFilter = "overlayBlendMode"
        grain.contentsGravity = .topLeft
        grain.masksToBounds = true
        grain.isHidden = true
        layer?.addSublayer(grain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// For the self-test.
    var shown: (image: NSImage?, color: CGColor?) { (picture.contents as? NSImage, layer?.backgroundColor) }

    func show(_ image: NSImage?, color: NSColor?, grain showGrain: Bool = false) {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.9
        picture.add(fade, forKey: "fade")
        picture.contents = image
        layer?.backgroundColor = color?.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grain.isHidden = !showGrain
        CATransaction.commit()
        updateGrainOpacity()
        updateGrain()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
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
        updateGrainOpacity()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateGrainOpacity()
    }

    private func updateGrainOpacity() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Grain reads stronger on dark colours; ease it off there.
        grain.opacity = dark ? 0.16 : 0.22
        CATransaction.commit()
    }
}

/// A web view's place in the window. When a page goes full screen, WebKit moves the web view to a
/// window (and space) of its own and puts a stand-in where it was, to come back to. Taking the web
/// view out then would blank the full screen space, so when another tab shows meanwhile, the place
/// stays, hidden, until the page is back from full screen.
private final class WebViewHost: NSView {
    private(set) weak var webView: WKWebView?
    var isParked = false { didSet { isHidden = isParked } }

    init(_ webView: WKWebView) {
        self.webView = webView
        super.init(frame: webView.frame)
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    /// Another tab shows: out of the window, or out of sight while the page is in full screen.
    func leave() {
        isParked = true
        removeIfDone()
    }

    /// WebKit takes its stand-in away as the last step of leaving full screen.
    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        DispatchQueue.main.async { [weak self] in self?.removeIfDone() }
    }

    private func removeIfDone() {
        guard isParked else { return }
        if let webView, webView.superview === self {
            // The stand-in is still here: WebKit isn't finished.
            guard subviews.allSatisfy({ $0 === webView }) else { return }
            webView.removeFromSuperview()
        } else if !subviews.isEmpty {
            return
        }
        removeFromSuperview()
    }
}
