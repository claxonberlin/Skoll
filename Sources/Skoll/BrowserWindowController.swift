import AppKit
import SwiftUI
import WebKit

/// Spike toggle: which material sits behind the whole window.
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let state = WindowState()
    private let rootView = RootView()
    var panelDrawsFill: Bool { rootView.content.drawsFill }
    private var trafficLightGap: CGFloat?
    private var wasEditing = false
    private lazy var newTabRouter = NewTabRouter(controller: self)

    /// The New Tab page (skoll://newtab), shown for whichever blank tab is active. One per window,
    /// made when first needed and kept, so it's there at once for every new tab.
    private(set) lazy var newTabView: WKWebView = {
        let view = NewTabWebView(frame: .zero, configuration: Browser.shared.makeConfiguration())
        view.navigationDelegate = newTabRouter
        view.uiDelegate = newTabRouter
        view.isInspectable = true
        // See-through (also past its edges while rubber-banding): the picture is drawn underneath.
        view.setValue(false, forKey: "drawsBackground")
        view.underPageBackgroundColor = .clear
        view.load(URLRequest(url: InternalPage.newTab.url))
        return view
    }()

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 640, height: 420)
        window.setFrameAutosaveName("SkollMainWindow")
        if window.frame.origin == .zero { window.center() }
        window.contentView = rootView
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
        showWindowGradient()
    }

    /// The window-wide Grain Gradient straight away, from Swift: the New Tab page only asks for
    /// its picture once it's on screen, which could be long after the window opens on a website.
    private func showWindowGradient() {
        guard lastBackdrop == nil, Backgrounds.gradientUnderSidebar, Backgrounds.shared.provider == .grain,
              let window else { return }
        let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let background = Backgrounds.shared.current(dark: dark)
        guard background["grain"] as? Bool == true, let url = background["url"] as? String,
              let data = Backgrounds.shared.image(url.replacingOccurrences(of: "/_background/", with: "")),
              let image = NSImage(data: data) else { return }
        showBackdrop(image, color: nil, grain: true, page: newTabView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The New Tab page's picture (or plain colour), drawn under the page.
    /// `translucent`: the New Tab page that asked for the window's material instead of a picture.
    /// `translucent`: the page asked for the window's material instead of a picture.
    /// A Grain Gradient with "under the sidebar" on goes under the whole window instead of the
    /// panel, and the page lets it through, as in Translucent.
    func showBackdrop(_ image: NSImage?, color: NSColor?, grain: Bool = false, translucent: Bool = false, page: WKWebView?) {
        lastBackdrop = (image, color, grain, translucent, page)
        let windowWide = grain && image != nil && Backgrounds.gradientUnderSidebar
        if windowWide {
            rootView.windowBackdrop.show(image, color: color, grain: true)
            rootView.content.backdrop.show(nil, color: nil)
        } else {
            rootView.windowBackdrop.show(nil, color: nil)
            rootView.content.backdrop.show(image, color: color, grain: grain)
        }
        rootView.windowBackdrop.isHidden = !windowWide
        rootView.content.translucentNewTab = translucent || windowWide
    }

    private var lastBackdrop: (image: NSImage?, color: NSColor?, grain: Bool, translucent: Bool, page: WKWebView?)?
    private var settingsObserver: NSObjectProtocol?

    /// Settings ▸ "under the sidebar" toggled: move the picture now, without waiting for the next one.
    private func observeBackdropSetting() {
        var wasUnder = Backgrounds.gradientUnderSidebar
        settingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                let under = Backgrounds.gradientUnderSidebar
                guard under != wasUnder, let self else { return }
                wasUnder = under
                guard let last = self.lastBackdrop else { self.showWindowGradient(); return }
                self.showBackdrop(last.image, color: last.color, grain: last.grain, translucent: last.translucent, page: last.page)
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
        let name = title.isEmpty ? "New Tab" : Self.shortened(title)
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
        if state.editingTabID == nil, changed || finishedEditing {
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

    func windowDidResize(_ notification: Notification) { layoutTrafficLights() }
    func windowDidBecomeKey(_ notification: Notification) { layoutTrafficLights() }
    func windowDidResignKey(_ notification: Notification) { layoutTrafficLights() }
    func windowDidExitFullScreen(_ notification: Notification) { layoutTrafficLights(); rootView.isFullScreen = false }
    func windowWillEnterFullScreen(_ notification: Notification) { rootView.isFullScreen = true }
    func windowWillClose(_ notification: Notification) {
        // Closing the last window quits Skoll: save it as the session to restore. Closing one of
        // several windows drops it from the session.
        let others = Browser.shared.windowControllers.filter { $0 !== self }
        Session.saveNow(windows: others.isEmpty ? [self] : others)
        for tab in state.tabs { tab.tearDown() }
        Browser.shared.windowDidClose(self)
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
        menu.addItem(target.item("Background Credits…", "", #selector(MenuTarget.backgroundCredits)))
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
    /// A Grain Gradient under the whole window (Settings ▸ Tabs), over the window's material.
    let windowBackdrop = BackdropView()
    private var background: NSView?
    private var sidebar: NSView?

    /// Shared by all windows and kept across launches (View ▸ Auto / Small / Medium / Large Sidebar).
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
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    func install(sidebar: NSView) {
        self.sidebar = sidebar
        addSubview(sidebar, positioned: .above, relativeTo: windowBackdrop)
    }

    /// The window's background: under-window vibrancy behind the sidebar and around the content.
    func setBackground() {
        background?.removeFromSuperview()
        let effect = NSVisualEffectView()
        effect.blendingMode = .behindWindow
        // Stay translucent when Skoll isn't frontmost (Zen does the same); inactive windows
        // otherwise fall back to flat gray.
        effect.state = .active
        effect.material = .underWindowBackground
        window?.isOpaque = true
        window?.backgroundColor = .windowBackgroundColor
        addSubview(effect, positioned: .below, relativeTo: windowBackdrop)
        background = effect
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
        content.frame = NSRect(
            x: sidebarWidth,
            y: inset,
            width: max(bounds.width - sidebarWidth - inset, 0),
            height: max(bounds.height - inset * 2, 0)
        ).integral
        onLayout?()
    }
}
