import AppKit
import SwiftUI
import WebKit

/// Spike toggle: which material sits behind the whole window.
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let state: WindowState
    private let rootView = RootView()
    var panelDrawsFill: Bool { rootView.content.drawsFill }
    var webHostCount: Int { rootView.content.hostCount }
    private var trafficLightGap: CGFloat?
    private var wasEditing = false
    private lazy var newTabRouter = NewTabRouter(controller: self)

    /// The New Tab page (skoll://newtab), shown for whichever blank tab is active. One per window,
    /// made when first needed and kept, so it's there at once for every new tab.
    private(set) lazy var newTabView: WKWebView = {
        let view = NewTabWebView(frame: .zero, configuration: Browser.shared.makeConfiguration(in: state.privateSession))
        view.navigationDelegate = newTabRouter
        view.uiDelegate = newTabRouter
        view.isInspectable = true
        // See-through (also past its edges while rubber-banding): the picture is drawn underneath.
        view.setValue(false, forKey: "drawsBackground")
        view.underPageBackgroundColor = .clear
        view.load(URLRequest(url: InternalPage.newTab.url))
        return view
    }()

    init(isPrivate: Bool = false) {
        state = WindowState(isPrivate: isPrivate)
        rootView.isPrivate = isPrivate
        let window = BrowserWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 640, height: 420)
        if isPrivate {
            // macOS would otherwise keep its title and a picture of it to reopen it with.
            window.isRestorable = false
            window.center()
        } else {
            window.setFrameAutosaveName("SkollMainWindow")
            if window.frame.origin == .zero { window.center() }
        }
        window.contentView = rootView
        window.pageArea = rootView.content
        window.tabbingMode = .disallowed

        super.init(window: window)
        window.delegate = self
        state.controller = self

        let sidebar = NSHostingView(rootView: SidebarView().environment(state).environment(Browser.shared.providers))
        sidebar.sizingOptions = []
        // No titlebar safe area: the nav row must share a baseline with the traffic lights.
        sidebar.safeAreaRegions = []
        rootView.install(sidebar: sidebar)
        rootView.onLayout = { [weak self] in self?.layoutTrafficLights() }
        observeTitlebar()
        observeActiveTab()
        observeTitle()
        observeBackdropSetting()
        observeAppearance()
        showInitialBackdrop()
    }

    /// The window's background straight away, from Swift: the New Tab page only asks for it once
    /// it's on screen, which could be long after the window opens on a website.
    private func showInitialBackdrop() {
        guard !hasBackdrop else { return }
        drawBackdrop()
    }

    /// Draws the background for the app's appearance now, without the New Tab page.
    private func drawBackdrop() {
        let dark = Appearance.isDark
        let background = state.isPrivate ? PrivateSession.background(dark: dark) : Backgrounds.shared.current(dark: dark)
        if let rgb = background["color"] as? [Double] {
            showBackdrop(nil, color: NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1))
        } else if let url = background["url"] as? String,
                  let data = Backgrounds.shared.image(url.replacingOccurrences(of: "/_background/", with: "")),
                  let image = NSImage(data: data) {
            showBackdrop(image, color: nil, grain: true)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The background picked in Settings: a gradient or plain colour under the whole window, sidebar
    /// included, or neither (System, Translucent), which leaves the window's own material. The New Tab page is
    /// see-through and its panel only an outline, so it runs on under the page.
    func showBackdrop(_ image: NSImage?, color: NSColor?, grain: Bool = false) {
        hasBackdrop = true
        rootView.windowBackdrop.show(image, color: color, grain: grain)
        rootView.windowBackdrop.isHidden = image == nil && color == nil
        rootView.content.translucentNewTab = true
        // Site icons take the gradient's colour, changing along with it.
        let ink = image != nil && grain ? Backgrounds.shared.iconInk(dark: Appearance.isDark) : nil
        if ink != state.iconInk { withAnimation(.easeInOut(duration: 0.9)) { state.iconInk = ink } }
    }

    private var hasBackdrop = false
    private var settingsObserver: NSObjectProtocol?
    private var appearanceObserver: NSKeyValueObservation?
    /// For the self-test: the picture or colour under the window.
    var backdropContents: (image: NSImage?, color: CGColor?) { rootView.windowBackdrop.shown }

    /// Light ↔ dark (the Mac's own switch at sundown, or Appearance ▸ Mode): every window's background
    /// changes from here. The New Tab page can't be relied on for it: behind a website it's hidden,
    /// and WebKit doesn't tell hidden pages until they're back on screen.
    private func observeAppearance() {
        var wasDark = Appearance.isDark
        appearanceObserver = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated {
                let dark = Appearance.isDark
                guard dark != wasDark else { return }
                wasDark = dark
                self?.drawBackdrop()
            }
        }
    }

    /// Another background picked in Settings: the New Tab page asks for it right away.
    private func observeBackdropSetting() {
        var signature = Backgrounds.settingsSignature
        settingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                let newSignature = Backgrounds.settingsSignature
                guard newSignature != signature, let self else { return }
                signature = newSignature
                self.rootView.updateMaterial()
                self.newTabView.evaluateJavaScript("dispatchEvent(new Event('skoll-background'))", completionHandler: nil)
                self.showInitialBackdrop()
            }
        }
    }

    // MARK: Active tab → web container

    private func observeActiveTab() {
        withObservationTracking {
            // The active tab, its address (a blank tab only gets a web view once it has one)
            // and whether its URL field is open all decide what the content area shows.
            _ = state.activeTab
            _ = state.activeTab?.url
            _ = state.activeTab?.webViewSwaps
            _ = state.editingTabID
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.showActiveTab()
                self.observeActiveTab()
            }
        }
        showActiveTab()
    }

    /// The window is named after its active tab. The title bar doesn't show it, but the Window menu,
    /// the Dock and Mission Control do.
    private func observeTitle() {
        let title = withObservationTracking {
            state.activeTab?.displayTitle ?? ""
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeTitle() }
        }
        let name = (title.isEmpty ? "New Tab" : Self.shortened(title)) + (state.isPrivate ? " (Private)" : "")
        guard let window, window.title != name else { return }
        window.title = name
        // Setting it resets the title bar: straight back, so the traffic lights never jump.
        layoutTrafficLights()
    }

    /// At most 45 characters, cut between words where possible: a long title makes the whole Window menu wide.
    private static func shortened(_ title: String, to limit: Int = 45) -> String {
        guard title.count > limit else { return title }
        var cut = title.prefix(limit - 1)
        // Not when that would drop much more than a word (one long word, or a language without spaces).
        if !title[cut.endIndex].isWhitespace, let space = cut.lastIndex(where: \.isWhitespace),
           cut.distance(from: cut.startIndex, to: space) > limit * 2 / 3 {
            cut = cut[..<space]
        }
        while let last = cut.last, last.isWhitespace || ",;:|–—-(".contains(last) { cut.removeLast() }
        return cut + "…"
    }

    private func showActiveTab() {
        if rootView.content.baseWebView == nil { rootView.content.baseWebView = newTabView }
        guard let tab = state.activeTab else { rootView.content.show(nil); return }
        // A blank new tab has no web view of its own until it gets an address: it shows the New Tab page.
        let isBlank = tab.url == nil && tab.webView == nil
        let webView = isBlank ? newTabView : tab.makeWebViewIfNeeded()
        let changed = rootView.content.show(webView)
        if isBlank, changed {
            // Favorites or history may have changed since it was last on screen.
            newTabView.evaluateJavaScript("dispatchEvent(new Event('skoll-refresh'))", completionHandler: nil)
        }
        let finishedEditing = wasEditing && state.editingTabID == nil
        wasEditing = state.editingTabID != nil
        // Move focus into the page only when the page itself changed or the URL field just closed,
        // so in-page URL changes never steal focus from a form the user is typing in.
        // A page in full screen is in a window of its own.
        if state.editingTabID == nil, changed || finishedEditing, webView.window === window {
            window?.makeFirstResponder(webView)
        }
    }

    // MARK: Traffic lights

    /// Moves the native traffic lights so their center lines up with the nav row.
    /// AppKit resets their position on resize, fullscreen and key changes, so this is re-applied from layout.
    func layoutTrafficLights() {
        guard let window, !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let mini = window.standardWindowButton(.miniaturizeButton),
              let zoom = window.standardWindowButton(.zoomButton),
              let titlebarView = close.superview,
              let container = titlebarView.superview
        else { return }

        let centerFromTop = Tokens.contentInset + Tokens.navRowHeight / 2
        let height = (centerFromTop * 2).rounded()
        let containerFrame = NSRect(
            x: 0, y: window.frame.height - height,
            width: rootView.sidebarWidth, height: height
        )
        if container.frame != containerFrame { container.frame = containerFrame }
        if titlebarView.frame != container.bounds { titlebarView.frame = container.bounds }

        let size = close.frame.size
        // Keep the system's own spacing between the buttons; measure it once before moving anything.
        if trafficLightGap == nil { trafficLightGap = mini.frame.minX - close.frame.maxX }
        let gap = trafficLightGap ?? 6
        let y = (height - centerFromTop - size.height / 2).rounded()
        for (index, button) in [close, mini, zoom].enumerated() {
            let origin = NSPoint(x: Tokens.trafficLightLeading + CGFloat(index) * (size.width + gap), y: y)
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }

    /// AppKit also lays the title bar out again by itself, as when the window's title changes: back to
    /// the full width, over the top of the page, where dragging then moves the window instead of
    /// selecting text. So it's put back whenever it or a button moves.
    private func observeTitlebar() {
        guard let close = window?.standardWindowButton(.closeButton),
              let titlebarView = close.superview, let container = titlebarView.superview else { return }
        for view in [close, titlebarView, container] {
            view.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(titlebarMoved), name: NSView.frameDidChangeNotification, object: view)
        }
    }

    /// Once AppKit is done: it moves the buttons after the bar, so placing them halfway wouldn't last.
    private var titlebarPlacementPending = false
    @objc private func titlebarMoved() {
        guard !titlebarPlacementPending else { return }
        titlebarPlacementPending = true
        DispatchQueue.main.async { [weak self] in
            self?.titlebarPlacementPending = false
            self?.layoutTrafficLights()
        }
    }

    func windowWillMove(_ notification: Notification) { (window as? BrowserWindow)?.noteMove() }
    func windowDidResize(_ notification: Notification) { layoutTrafficLights() }
    func windowDidBecomeKey(_ notification: Notification) {
        layoutTrafficLights()
        Extensions.shared.windowFocused(state)
    }
    func windowDidResignKey(_ notification: Notification) { layoutTrafficLights() }
    func windowDidExitFullScreen(_ notification: Notification) { layoutTrafficLights(); rootView.isFullScreen = false }
    func windowWillEnterFullScreen(_ notification: Notification) { rootView.isFullScreen = true }
    func windowWillClose(_ notification: Notification) {
        // Closing the last window quits Skoll: save it as the session to restore. Closing one of
        // several windows drops it from the session. Private windows have no part in it.
        if !state.isPrivate {
            let others = Browser.shared.windowControllers.filter { $0 !== self && !$0.state.isPrivate }
            Session.saveNow(windows: others.isEmpty ? [self] : others)
        }
        for tab in state.tabs { tab.tearDown() }
        Browser.shared.windowDidClose(self)
        if let session = state.privateSession {
            window?.undoManager?.removeAllActions()
            state.tabs = []
            session.end()
        }
    }
}

/// A window that isn't moved by dragging in its page. AppKit takes a click in the top 32 points, where
/// a standard title bar would be, for one on the title bar whatever view is there, so dragging in a
/// field at the top of a page (YouTube's search) moved the window.
final class BrowserWindow: NSWindow {
    weak var pageArea: NSView?

    /// The window server can also move a window by itself, before the app gets the click. It only
    /// leaves a window alone that isn't movable, so this one isn't while the pointer is up there.
    var pointerOverPageTop = false {
        didSet { if pointerOverPageTop != oldValue { isMovable = !pointerOverPageTop } }
    }

    /// Shouldn't happen: tells which way is left if the window is moved by its page after all.
    fileprivate func noteMove() {
        guard NSEvent.pressedMouseButtons & 1 == 1, let pageArea else { return }
        let point = mouseLocationOutsideOfEventStream
        guard pageArea.bounds.contains(pageArea.convert(point, from: nil)) else { return }
        NSLog("Skoll: window moved by its page, %.0f points from the top, movable=%d key=%d overTop=%d by %@", frame.height - point.y,
              isMovable ? 1 : 0, isKeyWindow ? 1 : 0, pointerOverPageTop ? 1 : 0,
              Thread.callStackSymbols.prefix(16).joined(separator: " | "))
    }
    /// For the self-test: while set, drags are noted here instead of moving the window.
    var dragLog: [String]?

    override func performDrag(with event: NSEvent) {
        let inPage = pageArea.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } ?? false
        dragLog?.append(inPage ? "refused" : "moves")
        guard !inPage, dragLog == nil else { return }
        super.performDrag(with: event)
    }
}

// MARK: - New Tab page

/// Links on the New Tab page open in the blank tab it stands in for (⌘-click: a new tab).
/// The New Tab page's web view: its right-click menu also offers the background's items.
final class NewTabWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let target = MenuTarget.shared
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(target.item("Next Background", "", #selector(MenuTarget.nextBackground)))
    }
}

final class NewTabRouter: NSObject, WKNavigationDelegate, WKUIDelegate {
    private weak var controller: BrowserWindowController?

    init(controller: BrowserWindowController) {
        self.controller = controller
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if InternalPage(url: url) == .newTab {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        guard action.targetFrame?.isMainFrame != false else { return }
        open(url, newTab: action.modifierFlags.contains(.command) || action.buttonNumber == 2,
             activate: action.modifierFlags.contains(.shift))
    }

    /// target=_blank and "Open Link in New Window".
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url { open(url, newTab: true, activate: true) }
        return nil
    }

    private func open(_ url: URL, newTab: Bool, activate: Bool) {
        guard let state = controller?.state else { return }
        if newTab {
            state.newTab(url: url, activate: activate, from: state.activeTab)
        } else if let tab = state.activeTab, tab.isBlank {
            state.open(url, in: tab)
        } else {
            state.newTab(url: url)
        }
    }

    /// Reloads the page if its web content process goes away.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.load(URLRequest(url: InternalPage.newTab.url))
    }
}

// MARK: - Root layout


/// Background material + sidebar on the left + inset, rounded web content on the right.
final class RootView: NSView {
    let content = WebContainerView()
    /// The gradient or colour under the whole window (Settings ▸ Appearance), over the window's material.
    let windowBackdrop = BackdropView()
    private var background: NSVisualEffectView?
    /// A private window has a plain colour of its own instead of the background from Settings.
    var isPrivate = false
    private var provider: Backgrounds.Provider { isPrivate ? .solid : Backgrounds.shared.provider }
    /// System style: macOS's own effect (as under the App Store's sidebar) runs a live, mirrored
    /// and blurred copy of the page's edge on under the sidebar. It holds the content panel
    /// in that style only: it clips the panel's shadow, which the others show.
    private let bleed = BleedView()
    /// System's material over that copy, with a hole for the panel, so only a hint of colour is left.
    private let bleedVeil = BleedVeil()
    /// Not under a see-through page (New Tab, Bookmarks…): that has nothing to bleed, and shares the
    /// window's material with the sidebar.
    private var bleeds: Bool { provider == .system && !content.isSeeThrough }
    private var sidebar: NSView?

    /// Shared by all windows and kept across launches (Appearance ▸ Sidebar).
    var sidebarSize: SidebarSize = .current {
        didSet { needsLayout = true }
    }
    /// The width the sidebar is heading for; Auto follows this window's width.
    private var targetSidebarWidth: CGFloat { sidebarSize.width(windowWidth: bounds.width) }
    /// The sidebar's width on screen: eases to the target when it changes, set straight away on
    /// the first layout (no animation as a window opens).
    private(set) var sidebarWidth: CGFloat = 0
    private var widthAnimation: (from: CGFloat, to: CGFloat, start: CFTimeInterval)?
    private var displayLink: CADisplayLink?
    var onLayout: (() -> Void)?
    var isFullScreen = false { didSet { content.isFullScreen = isFullScreen; needsLayout = true } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        windowBackdrop.isHidden = true
        addSubview(windowBackdrop)
        bleed.automaticallyPlacesContentView = false
        bleed.isHidden = true
        addSubview(bleed)
        addSubview(content)
        bleedVeil.isHidden = true
        addSubview(bleedVeil)
        content.onSeeThroughChange = { [weak self] in self?.needsLayout = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    func install(sidebar: NSView) {
        self.sidebar = sidebar
        addSubview(sidebar, positioned: .above, relativeTo: bleedVeil)
    }

    /// The window's background: the System or Translucent material behind the sidebar and around the content.
    func setBackground() {
        background?.removeFromSuperview()
        let effect = NSVisualEffectView()
        effect.blendingMode = .behindWindow
        // Stay translucent when Skoll isn't frontmost (Zen does the same); inactive windows
        // otherwise fall back to flat gray.
        effect.state = .active
        effect.material = provider.material
        window?.isOpaque = true
        window?.backgroundColor = .windowBackgroundColor
        addSubview(effect, positioned: .below, relativeTo: windowBackdrop)
        background = effect
        needsLayout = true
    }

    /// Puts the content panel in the effect view for System, or straight in the window for the others.
    private func placeContent() {
        let isSystem = provider == .system
        guard isSystem != (bleed.contentView === content) else { return }
        if isSystem {
            content.removeFromSuperview()
            bleed.contentView = content
        } else {
            bleed.contentView = nil
            addSubview(content, positioned: .below, relativeTo: bleed)
        }
        bleed.isHidden = !isSystem
    }

    /// System or Translucent picked in Settings.
    func updateMaterial() {
        background?.material = provider.material
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setBackground()
    }

    /// Starts easing the sidebar to its target width if that changed.
    private func updateSidebarWidth() {
        guard bounds.width > 0 else { return }
        let target = targetSidebarWidth
        if sidebarWidth == 0 || window?.isVisible != true {
            sidebarWidth = target
            return
        }
        guard target != (widthAnimation?.to ?? sidebarWidth) else { return }
        widthAnimation = (sidebarWidth, target, CACurrentMediaTime())
        if displayLink == nil {
            let link = displayLink(target: self, selector: #selector(stepSidebarWidth(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    @objc private func stepSidebarWidth(_ link: CADisplayLink) {
        guard let animation = widthAnimation else { return }
        let t = min(1, (CACurrentMediaTime() - animation.start) / Tokens.sidebarResizeDuration)
        // Ease out (cubic): quick at first, settling gently.
        let eased = 1 - pow(1 - t, 3)
        sidebarWidth = (animation.from + (animation.to - animation.from) * eased).rounded()
        if t >= 1 {
            sidebarWidth = animation.to
            widthAnimation = nil
            link.invalidate()
            displayLink = nil
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        updateSidebarWidth()
        background?.frame = bounds
        windowBackdrop.frame = bounds
        sidebar?.frame = NSRect(x: 0, y: 0, width: sidebarWidth, height: bounds.height)
        // Experiment: a 2 pt inset from the window's top, right and bottom edges (none in full screen).
        let inset = isFullScreen ? 0 : Tokens.webInset
        let panel = NSRect(
            x: sidebarWidth,
            y: inset,
            width: max(bounds.width - sidebarWidth - inset, 0),
            height: max(bounds.height - inset * 2, 0)
        ).integral
        placeContent()
        let bleeds = self.bleeds
        bleed.frame = bleeds ? bounds : panel
        // `convert`: the effect view counts from the top, the window from the bottom.
        content.frame = content.superview === self ? panel : bleed.convert(panel, from: self)
        bleedVeil.isHidden = !bleeds
        if bleeds {
            bleedVeil.frame = bounds
            bleedVeil.setHole(panel, radius: isFullScreen ? 0 : Tokens.webCornerRadius)
        }
        onLayout?()
    }
}

/// Counts from the top, as WebKit does: otherwise macOS lines the copy up with the bottom of the
/// page's layers, which reach past the panel, and it sits too high and scrolls out of step.
private final class BleedView: NSBackgroundExtensionView {
    override var isFlipped: Bool { true }
}

/// The window's material laid over the page's copy under the sidebar (and around the panel), but
/// not over the panel itself. Never takes clicks.
private final class BleedVeil: NSVisualEffectView {
    private var hole: (insets: NSEdgeInsets, radius: CGFloat)?

    init() {
        super.init(frame: .zero)
        blendingMode = .withinWindow
        state = .active
        material = Backgrounds.Provider.system.material
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Cuts the panel out with a mask that stretches in the middle, so it's only redrawn when the
    /// margins change (the sidebar's width), not with the window's size.
    func setHole(_ panel: NSRect, radius: CGFloat) {
        let insets = NSEdgeInsets(top: bounds.maxY - panel.maxY, left: panel.minX, bottom: panel.minY, right: bounds.maxX - panel.maxX)
        if let hole, NSEdgeInsetsEqual(hole.insets, insets), hole.radius == radius { return }
        hole = (insets, radius)
        let size = NSSize(width: insets.left + insets.right + radius * 2 + 1, height: insets.top + insets.bottom + radius * 2 + 1)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            rect.fill()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSBezierPath(roundedRect: NSRect(x: insets.left, y: insets.bottom, width: radius * 2 + 1, height: radius * 2 + 1),
                         xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: insets.top + radius, left: insets.left + radius,
                                       bottom: insets.bottom + radius, right: insets.right + radius)
        image.resizingMode = .stretch
        maskImage = image
    }
}
