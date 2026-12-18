import AppKit
import PublicSuffixList
import WebKit

/// One browser tab. Owns its web view lazily so background tabs can be unloaded later.
@Observable
final class Tab: NSObject, Identifiable {
    let id = UUID()
    var title = "New Tab"
    var url: URL? {
        didSet {
            // Going to or leaving one of Skoll's pages moves the tab in or out of their section.
            if InternalPage(url: oldValue) != internalPage { windowState?.arrangeSections() }
            if url?.host() != oldValue?.host() { windowState?.updateLetter(of: self) }
        }
    }
    /// Tells this tab from the window's others of the same site in a narrow sidebar (0 is A). Kept for
    /// as long as the tab is on that site (see `WindowState.updateLetter`).
    struct SiteLetter: Codable, Equatable {
        var site: String
        var index: Int
    }
    var siteLetter: SiteLetter?
    var isLoading = false
    var progress: Double = 0
    var canGoBack = false
    var canGoForward = false
    /// Everything on the page came over HTTPS (WebKit's `hasOnlySecureContent`).
    var hasOnlySecureContent = false
    var favicon: NSImage?
    /// Set once the page plays media with sound; drives the tab's media controls.
    var media: MediaState?
    @ObservationIgnored var mediaFrame: WKFrameInfo?
    /// The page moved on (in-page navigation, as YouTube does) since the media last started
    /// playing. Media that's paused after that is left over from the previous page, so its
    /// controls go away until something plays again.
    @ObservationIgnored var mediaIsLeftOver = false
    /// Downloads started from this tab, newest last; finished ones stay until dismissed.
    var downloads: [DownloadItem] = []
    /// Uploads the page made (reported by `TransferBridge`); finished ones stay until cleared.
    var uploads: [UploadItem] = []
    /// Camera and microphone as WebKit reports them (none / active / muted).
    var camera: WKMediaCaptureState = .none
    var microphone: WKMediaCaptureState = .none
    /// When the page started capturing; drives the call row's timer.
    var callStartedAt: Date?
    /// The page is sharing a screen or window (reported by `CallBridge`; WebKit has no API for it).
    var isSharingScreen = false { didSet { if isSharingScreen != oldValue { captureChanged() } } }
    @ObservationIgnored var callFrame: WKFrameInfo?
    /// The page holds the camera, microphone or a screen share, live or muted: the tab shows the call row.
    var isInCall: Bool { camera != .none || microphone != .none || isSharingScreen }
    /// Rich Tabs: rows folded (true) or unfolded (false) with the tab's chevron, until they go away. The others
    /// follow Settings ▸ Tabs (see `RichTabs`).
    var foldOverrides: [RichTabKind: Bool] = [:]
    /// What makes this a Rich Tab: the rows there are under the title, folded or not (on the New Tab tab: the favourite
    /// bookmarks). The find row isn't one of them: it stays until closed with its own x.
    var richKinds: Set<RichTabKind> {
        var kinds: Set<RichTabKind> = []
        // A call also plays sound; its row replaces the media row.
        if isInCall { kinds.insert(.call) } else if media != nil { kinds.insert(.media) }
        if showsNotificationRow { kinds.insert(.notifications) }
        if !transfers.isEmpty { kinds.insert(.transfers) }
        if !favoriteRows.isEmpty { kinds.insert(.favorites) }
        return kinds
    }
    var isRich: Bool { !richKinds.isEmpty }
    /// The rows showing under the title: there, and not folded away.
    var unfoldedKinds: Set<RichTabKind> {
        richKinds.filter { !(foldOverrides[$0] ?? !RichTabs.shared[unfolds: $0]) }
    }
    /// The chevron: folds every row there is now, or brings them all back.
    func setFolded(_ folded: Bool) {
        for kind in richKinds { foldOverrides[kind] = folded }
    }
    /// The New Tab tab's rows: the Favourites bookmarks folder, in its order.
    var favoriteRows: [Bookmarks.Item] { isNewTabEntry ? Bookmarks.shared.items(in: Bookmarks.favoritesID) : [] }
    /// Pinned tabs stay at the top of the sidebar, above the ruler, and don't scroll.
    var isPinned = false

    @ObservationIgnored weak var windowState: WindowState? {
        didSet { if let windowState { privateSession = windowState.privateSession } }
    }
    /// The private window's session, for a tab in one. Kept by the tab itself, so nothing it still
    /// does as its window goes away can end up in the regular data store.
    @ObservationIgnored private(set) var privateSession: PrivateSession?
    var isPrivate: Bool { privateSession != nil }
    /// The tab whose link (target=_blank, Cmd-click) opened this one.
    @ObservationIgnored weak var opener: Tab?
    @ObservationIgnored private(set) var webView: WKWebView?
    @ObservationIgnored var lastError: Error?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var pendingConfiguration: WKWebViewConfiguration?
    /// Set for tabs restored from the last session until their web view is created.
    @ObservationIgnored var restoredHistory: Data?
    @ObservationIgnored var needsInitialLoad = false
    /// The http page that was asked for over https instead (see `httpsUpgrade`), until that loads or fails.
    @ObservationIgnored var upgradedFrom: URL?

    /// The container whose cookies and storage the tab's web view uses (see `Containers`); nil: none.
    var container: UUID?
    /// Bumped when the tab gets another web view, so the window shows that one.
    private(set) var webViewSwaps = 0
    /// The tab's history in web views it had before, in other containers.
    @ObservationIgnored var trail = Trail()
    /// The main page's address that was last allowed to load, until it shows: what a redirect comes from.
    @ObservationIgnored private var requested: URL?

    init(url: URL? = nil, configuration: WKWebViewConfiguration? = nil) {
        self.url = url
        self.pendingConfiguration = configuration
        super.init()
        if let url { title = InternalPage(url: url)?.title ?? url.host() ?? url.absoluteString }
    }

    /// One of Skoll's own pages (skoll://bookmarks…).
    var internalPage: InternalPage? { InternalPage(url: url) }
    /// History, Bookmarks or Safety: listed above New Tab in a fixed order, not pinned or dragged.
    var isSkollPage: Bool { internalPage.map(InternalPage.sidebarOrder.contains) ?? false }

    /// Skoll's pages load only when Skoll asks (typed, menus, links between its own pages), never
    /// because a web page navigated there.
    @ObservationIgnored private var allowsInternalNavigation = false

    /// The window's New Tab page (WindowState.newTabEntry): never closes, never loads anything itself.
    @ObservationIgnored var isNewTabEntry = false

    @discardableResult
    func makeWebViewIfNeeded() -> WKWebView {
        if let webView { return webView }
        if pendingConfiguration == nil, let url {
            container = needsInitialLoad
                ? Containers.match(url)?.id ?? Containers.container(container)?.id
                : Containers.destination(for: url, current: container ?? opener?.container, explicit: true)
        }
        let config = pendingConfiguration ?? Browser.shared.makeConfiguration(container: container, in: privateSession)
        pendingConfiguration = nil

        let view = TabWebView(frame: .zero, configuration: config)
        view.tab = self
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.allowsMagnification = true
        updateDrawsBackground(view, for: url)
        view.isInspectable = true
        webView = view
        observe(view)
        if needsInitialLoad {
            // A restored tab: bring back its back/forward list, or at least its page.
            needsInitialLoad = false
            if internalPage != nil { allowsInternalNavigation = true }
            if let history = restoredHistory {
                view.interactionState = history
            } else if let url {
                view.load(URLRequest(url: url))
            }
            restoredHistory = nil
        }
        return view
    }

    func load(_ url: URL) {
        if isNewTabEntry { windowState?.openFromNewTab(url); return }
        // Typed or picked: one of Skoll's pages that's open elsewhere is switched to, not opened twice.
        if let existing = windowState?.openElsewhere(url, except: self) {
            windowState?.closeIfBlank(self, switchingTo: existing)
            return
        }
        self.url = url
        needsInitialLoad = false
        if webView != nil {
            let destination = Containers.destination(for: url, current: container, explicit: true)
            if destination != container { cross(to: destination, loading: url); return }
        }
        if url.scheme?.lowercased() == InternalPage.scheme { allowsInternalNavigation = true }
        makeWebViewIfNeeded().load(URLRequest(url: url))
    }

    // MARK: Containers

    /// The tab's history on either side of its current web view: one stretch per web view it had.
    struct Trail: Codable {
        struct Stretch: Codable {
            var container: UUID?
            var url: URL
            var title: String
            /// The web view's `interactionState`.
            var history: Data?
            /// How many pages back its list went where the tab left it for the next stretch.
            var depth: Int
        }
        var back: [Stretch] = []
        var forward: [Stretch] = []
        /// `Stretch.depth` of the current web view, while there's something in `forward`.
        var depth = 0
        var isEmpty: Bool { back.isEmpty && forward.isEmpty }
    }

    /// An empty page at the bottom of the back list of a web view that took over from another. Going
    /// back to it (button, menu or swipe) brings that other one back (see `decidePolicyFor`).
    static let crossingURL = URL(string: "\(InternalPage.scheme)://\(InternalPage.newTab.rawValue)/_left")!

    /// Goes on to `url` in another container. A web view can't change its data store, so the tab gets a
    /// new one; what the old one had open goes on the trail, unless it's replaced (a reload).
    private func cross(to destination: UUID?, loading url: URL, replacing: Bool = false) {
        guard let old = webView else { return }
        var startsAtNewTab = false
        if !replacing, let page = old.backForwardList.currentItem?.url, page != Self.crossingURL {
            if InternalPage(url: page) == .newTab {
                startsAtNewTab = true
            } else if let stretch = currentStretch {
                trail.back = (trail.back + [stretch]).suffix(30)
                trail.forward = []
            }
        }
        discardWebView()
        container = destination
        self.url = url
        title = InternalPage(url: url)?.title ?? url.host() ?? url.absoluteString
        favicon = url.host().flatMap { IconStore.shared.cachedImage(for: $0) }
        needsInitialLoad = false
        restoredHistory = nil
        pendingConfiguration = Browser.shared.makeConfiguration(container: destination, in: privateSession)
        let view = makeWebViewIfNeeded()
        if startsAtNewTab || !trail.back.isEmpty {
            loadAfterNewTab = url
            allowsInternalNavigation = true
            view.load(URLRequest(url: startsAtNewTab ? InternalPage.newTab.url : Self.crossingURL))
        } else {
            if url.scheme?.lowercased() == InternalPage.scheme { allowsInternalNavigation = true }
            view.load(URLRequest(url: url))
        }
        webViewSwaps += 1
        Session.scheduleSave()
    }

    private var currentStretch: Trail.Stretch? {
        guard let webView, var item = webView.backForwardList.currentItem else { return nil }
        // Going back out: WebKit is on the empty page already, and the page being left is the next one.
        if item.url == Self.crossingURL, let next = webView.backForwardList.forwardList.first { item = next }
        return Trail.Stretch(container: container, url: item.url, title: item.title ?? title,
                             history: webView.interactionState as? Data,
                             depth: trail.forward.isEmpty ? webView.backForwardList.backList.count : trail.depth)
    }

    private func crossBack() {
        guard let here = currentStretch, let stretch = trail.back.popLast() else { return }
        trail.forward.append(here)
        resume(stretch)
    }

    private func crossForward() {
        guard let here = currentStretch, let stretch = trail.forward.popLast() else { return }
        trail.back.append(here)
        resume(stretch)
        skipsCrossing = true
    }

    /// The web view was left while going back to its empty first page, so that's where its history picks
    /// up: let it load once, then go on to the page after it.
    @ObservationIgnored private var skipsCrossing = false

    /// Brings back a stretch of history: a new web view in its container, on the page it was left at.
    private func resume(_ stretch: Trail.Stretch) {
        discardWebView()
        container = stretch.container
        trail.depth = stretch.depth
        url = stretch.url
        title = stretch.title
        favicon = stretch.url.host().flatMap { IconStore.shared.cachedImage(for: $0) }
        restoredHistory = stretch.history
        needsInitialLoad = true
        makeWebViewIfNeeded()
        webViewSwaps += 1
        Session.scheduleSave()
    }

    /// Lets go of the web view and everything that came from its page; the tab stays.
    private func discardWebView() {
        if let webView { Extensions.shared.removePanel(from: webView) }
        tearDown()
        requested = nil
        loadAfterNewTab = nil
        skipsCrossing = false
        lastError = nil
        media = nil
        mediaFrame = nil
        isSharingScreen = false
        callFrame = nil
        camera = .none
        microphone = .none
        captureChanged()
        isLoading = false
        progress = 0
        hasOnlySecureContent = false
        canGoBack = false
        canGoForward = !trail.forward.isEmpty
    }

    /// Going somewhere new drops what was ahead, in later web views too.
    private func updateForward() {
        guard let webView else { return }
        let list = webView.backForwardList
        guard list.currentItem?.url != Self.crossingURL else { return }
        if !trail.forward.isEmpty, list.backList.count > trail.depth || (list.backList.count < trail.depth && list.forwardList.isEmpty) {
            trail.forward = []
        }
        canGoForward = webView.canGoForward || !trail.forward.isEmpty
    }

    /// The container a navigation of the whole page has to happen in, if it's another than the tab's.
    /// `.some(nil)`: in none.
    private func crossing(for action: WKNavigationAction, to url: URL, in webView: WKWebView) -> UUID?? {
        // A form's contents would be lost on the way: it's sent from where it is.
        guard InternalPage(url: url) != .newTab, (action.request.httpMethod ?? "GET").uppercased() == "GET" else { return nil }
        let destination: UUID?
        switch action.navigationType {
        case .backForward, .reload:
            destination = Containers.match(url)?.id ?? Containers.container(container)?.id
        default:
            // Only the click itself is one: the redirects after it say so too.
            destination = Containers.destination(for: url, current: container, from: requested ?? webView.url,
                                                 explicit: action.navigationType == .linkActivated && requested == nil)
        }
        return destination == container ? nil : .some(destination)
    }

    /// A blank tab is showing the window's shared New Tab page; nothing is loaded in it yet.
    var isBlank: Bool { url == nil && webView == nil }

    /// Blank, or showing the New Tab page in its own web view (after going back to it).
    var showsNewTabPage: Bool { isBlank || internalPage == .newTab }

    /// Where to go once the New Tab page has committed (see `loadFromNewTab`).
    @ObservationIgnored private var loadAfterNewTab: URL?

    /// Opens an address chosen on the New Tab page of a blank tab. The tab first loads the New Tab
    /// page itself, so it's in the tab's back list: Back (or a swipe) returns to it.
    func loadFromNewTab(_ url: URL, title pickedTitle: String? = nil) {
        guard isBlank, InternalPage(url: url) != .newTab else { load(url); return }
        self.url = url
        // What was picked (a favourite's name and icon) until the site sends its own.
        title = pickedTitle ?? InternalPage(url: url)?.title ?? url.host() ?? url.absoluteString
        if let host = url.host() { favicon = IconStore.shared.cachedImage(for: host) }
        needsInitialLoad = false
        loadAfterNewTab = url
        allowsInternalNavigation = true
        makeWebViewIfNeeded().load(URLRequest(url: InternalPage.newTab.url))
    }

    func togglePlayback() { MediaBridge.send("toggle()", to: self) }
    func toggleMute() { MediaBridge.send("mute()", to: self) }
    func previousTrack() { MediaBridge.send("previous()", to: self) }
    func nextTrack() { MediaBridge.send("next()", to: self) }
    /// Sites whose player doesn't stay in full screen by itself (see `MediaBridge`), until Skoll quits.
    private static var wholePageFullScreenHosts: Set<String> = []
    /// Puts the video in full screen, or leaves it. A tab in the background comes forward first:
    /// only a page that's in a window can go full screen.
    func toggleFullScreen() {
        guard let media, let webView else { return }
        if media.isFullScreen { MediaBridge.send("fullScreen(false)", to: self); return }
        windowState?.activate(self)
        Task {
            @MainActor func wait(_ seconds: Int = 0, milliseconds: Int = 0, until done: @MainActor () -> Bool) async -> Bool {
                let deadline = ContinuousClock.now + .seconds(seconds) + .milliseconds(milliseconds)
                while !done() {
                    guard ContinuousClock.now < deadline else { return false }
                    try? await Task.sleep(for: .milliseconds(30))
                }
                return true
            }
            guard await wait(2, until: { webView.window != nil && !webView.isHiddenOrHasHiddenAncestor }) else { return }
            let host = webView.url?.host()
            let wholePage = host.map(Self.wholePageFullScreenHosts.contains) ?? false
            /// False when the page dropped out again on the way in.
            @MainActor func enter(wholePage: Bool) async -> Bool {
                // The page itself learns a little later that it's showing (again), and is refused until then.
                _ = try? await webView.callAsyncJavaScript("""
                    const end = Date.now() + 5000;
                    while (document.visibilityState !== "visible" && Date.now() < end) await new Promise((done) => setTimeout(done, 30));
                    """, contentWorld: .defaultClient)
                MediaBridge.send("fullScreen(true, \(wholePage))", to: self)
                guard await wait(2, until: { webView.fullscreenState != .notInFullscreen }) else { return true }   // refused
                _ = await wait(5, until: { [.inFullscreen, .notInFullscreen].contains(webView.fullscreenState) })
                guard webView.fullscreenState == .inFullscreen else { return false }
                // The player gets a moment to lay itself out.
                return await !wait(milliseconds: 400, until: { webView.fullscreenState != .inFullscreen })
            }
            if await !enter(wholePage: wholePage), !wholePage {
                if let host, !isPrivate { Self.wholePageFullScreenHosts.insert(host) }
                _ = await wait(5, until: { webView.fullscreenState == .notInFullscreen })
                _ = await enter(wholePage: true)
            }
            if webView.fullscreenState == .inFullscreen { MediaBridge.send("fillScreen()", to: self) }
        }
    }
    func seek(to fraction: Double) {
        let f = min(max(fraction, 0), 1)
        if var media, media.canSeek {
            // Show the new position right away; the page confirms with its next update.
            media.time = f * media.duration
            media.receivedAt = Date()
            self.media = media
        }
        MediaBridge.send("seek(\(f))", to: self)
    }

    /// Mutes at the capture level, so it works on every site; the site's own mute button
    /// doesn't change with it (it sees silence, or a black camera).
    func toggleMicrophone() {
        guard let webView, microphone != .none else { return }
        webView.setMicrophoneCaptureState(microphone == .active ? .muted : .active, completionHandler: nil)
    }

    func toggleCamera() {
        guard let webView, camera != .none else { return }
        webView.setCameraCaptureState(camera == .active ? .muted : .active, completionHandler: nil)
    }

    func stopSharingScreen() { CallBridge.send("stopScreen()", to: self) }

    /// Leave only uses standard web APIs: close the page's peer connections (others see you
    /// leave at once), stop all capture, then reload, which drops whatever is left and brings back
    /// the site's own consistent state (usually its lobby). No site-specific buttons: they break
    /// silently when a site changes. Some sites rejoin by themselves after a reload (Discord does);
    /// that's detected below and Leave is no longer offered there.
    func leaveCall() {
        guard let webView, canLeave else { return }
        leftHost = url?.host()
        leftAt = Date()
        CallBridge.send("hangUp()", to: self)
        webView.setMicrophoneCaptureState(.none, completionHandler: nil)
        webView.setCameraCaptureState(.none, completionHandler: nil)
        Task {
            // Let the close messages go out before the page goes away.
            try? await Task.sleep(for: .milliseconds(300))
            self.webView?.reload()
        }
    }

    /// The call row offers Leave only where it's known to work.
    var canLeave = true
    @ObservationIgnored private var leftHost: String?
    @ObservationIgnored private var leftAt: Date?
    /// Capture starting again this soon after Leave means the site rejoined on its own.
    private static let rejoinWindow: TimeInterval = 10
    private static let rejoiningHostsKey = "SkollSitesThatRejoinCalls"
    private static var rejoiningHosts: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: rejoiningHostsKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: rejoiningHostsKey) }
    }

    /// Called when a call starts: notices a site that rejoined after Leave, and decides whether
    /// this tab's call row offers Leave. It only counts as the site rejoining if you haven't
    /// clicked or typed in the page since Leave; otherwise you rejoined yourself.
    private func checkLeaveSupport() {
        let host = url?.host()
        let left = leftAt
        let recentlyLeft = left.map { Date().timeIntervalSince($0) < Self.rejoinWindow } ?? false
        let leftThisSite = recentlyLeft && leftHost == host
        leftAt = nil
        leftHost = nil
        canLeave = host.map { !Self.rejoiningHosts.contains($0) } ?? true
        guard leftThisSite, let left, let host, let webView else { return }
        let leftMs = Int(left.timeIntervalSince1970 * 1000)
        webView.evaluateJavaScript("window.__skollCall ? window.__skollCall.inputSince(\(leftMs)) : true",
                                   in: nil, in: CallBridge.world) { [weak self] result in
            guard case .success(let value) = result, value as? Bool == false else { return }
            if self?.isPrivate == false { Self.rejoiningHosts.insert(host) }
            self?.canLeave = false
        }
    }

    /// Sites drop and retake the microphone during a call (Discord does when you mute in it), so
    /// the timer keeps running if capture comes back within this time.
    private static let callGap: Duration = .seconds(10)
    @ObservationIgnored private var callEndTask: Task<Void, Never>?

    private func captureChanged() {
        if isInCall {
            // A new call, or capture right after Leave (a rejoin, possibly within the timer's grace).
            if callStartedAt == nil || leftAt != nil { checkLeaveSupport() }
            callEndTask?.cancel()
            callEndTask = nil
            if callStartedAt == nil { callStartedAt = Date() }
        } else if leftAt != nil {
            // You left: the next call is a new one, timer from zero.
            callEndTask?.cancel()
            callEndTask = nil
            callStartedAt = nil
        } else if callStartedAt != nil, callEndTask == nil {
            callEndTask = Task { [weak self] in
                try? await Task.sleep(for: Self.callGap)
                guard let self, !Task.isCancelled else { return }
                if !self.isInCall { self.callStartedAt = nil }
                self.callEndTask = nil
            }
        }
    }

    /// Single-page sites change the address without loading a new document, so `didCommit`
    /// never clears the media controls. Hide them if nothing is playing; if the old media is still
    /// playing (a site may pause it a moment later, or keep it going in a mini player) they stay
    /// until it pauses.
    private func pageChangedWithMedia() {
        mediaIsLeftOver = true
        if media?.isPlaying == false { media = nil }
    }

    /// Same page apart from the fragment (#section links don't count as leaving).
    private static func samePage(_ a: URL?, _ b: URL) -> Bool {
        guard let a else { return false }
        var ca = URLComponents(url: a, resolvingAgainstBaseURL: false)
        var cb = URLComponents(url: b, resolvingAgainstBaseURL: false)
        ca?.fragment = nil
        cb?.fragment = nil
        return ca?.url == cb?.url
    }

    // MARK: Find in page

    /// The find row is showing under the title.
    var isFinding = false
    var findQuery = ""
    /// Matches on the page for the query; nil before searching (or with an empty field).
    var findCount: Int?
    var findFound: Bool? { findCount.map { $0 > 0 } }
    /// Bumped to put focus back in the find field (Cmd-F while the row is already open).
    var findFocusRequest = 0
    /// The find row folded away because the tab went to the background; the chevron brings it back.
    var findFolded = false
    /// The find row is open and showing (not folded away).
    var showsFindRow: Bool { isFinding && !findFolded }
    /// A row shows under the title (find, call, media, notifications, transfers), unfolded.
    var isUnfolded: Bool { showsFindRow || !unfoldedKinds.isEmpty }

    /// Opens the find row, or unfolds it, puts the cursor in it and searches for the page's selection.
    func beginFind() {
        isFinding = true
        findFolded = false
        findFocusRequest += 1
        findSelection()
    }

    func endFind() {
        isFinding = false
        findFolded = false
        findCount = nil
        if let webView {
            FindBridge.clear(in: webView)
            webView.window?.makeFirstResponder(webView)
        }
    }

    /// Case-insensitive, wraps around, scrolls to the match and marks every match in orange.
    func find(_ query: String, mode: FindBridge.Mode = .next) {
        findQuery = query
        guard let webView else { findCount = nil; return }
        Task {
            let result = await FindBridge.run(query, mode: mode, in: webView)
            // Typing fires searches quickly; only the latest query counts.
            guard query == self.findQuery else { return }
            self.findCount = query.isEmpty ? nil : result?.count
        }
    }

    /// Searches for the text selected in the page, if any. Not for a selection over several lines:
    /// matches never span blocks, so it could only come up empty.
    private func findSelection() {
        guard let webView else { return }
        let before = findQuery
        webView.evaluateJavaScript("getSelection().toString()", in: nil, in: FindBridge.world) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, case .success(let value) = result,
                      let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty, !text.contains(where: \.isNewline),
                      // Closed again, or typed in, before the page answered.
                      self.showsFindRow, self.findQuery == before else { return }
                self.find(text, mode: .type)
                self.findFocusRequest += 1
            }
        }
    }

    func findNext() { if showsFindRow { find(findQuery) } }
    func findPrevious() { if showsFindRow { find(findQuery, mode: .previous) } }

    // MARK: Notifications

    /// Notifications the page showed (Notifications API), newest last. They stay until dismissed with
    /// the row's x; a newer one with the same tag replaces an older one.
    var notifications: [WebNotification] = []
    /// Badging API (`navigator.setAppBadge`): nil when not set, -1 for a badge without a number.
    private(set) var appBadge: Int?
    /// The unread count in the title ("(3) Inbox"), once proven to be one (see `TitleCounter`).
    private(set) var titleCount: Int?
    private var titleCounter = TitleCounter()
    /// The site's count when the row was dismissed; it comes back when the count changes.
    private var notificationsDismissedAt: Int?

    /// The site's own unread count, if it shows one: the app badge first, then the title. -1: a dot.
    var siteUnreadCount: Int? {
        if let appBadge { return appBadge }
        if let titleCount, titleCount > 0 { return titleCount }
        return nil
    }

    var showsNotificationRow: Bool {
        !notifications.isEmpty || (siteUnreadCount != nil && siteUnreadCount != notificationsDismissedAt)
    }

    /// The number on the row's badge: the site's count if it has one, else the notifications waiting.
    /// nil means a dot (an app badge without a number).
    var unreadBadge: Int? {
        if let count = siteUnreadCount { return count < 0 ? nil : count }
        return notifications.count
    }

    /// The title without the count, while the notification row shows it.
    var displayTitle: String {
        guard titleCount != nil, unfoldedKinds.contains(.notifications), let base = titleCounter.base, !base.isEmpty
        else { return title }
        return base
    }

    /// The site's name for a narrow tab: the domain without public suffix, first letter
    /// capitalized, then its nearest meaningful subdomain, capitalized too ("mail.google.com" →
    /// "Google Mail", "bbc.co.uk" → "Bbc"). Generic subdomains (www, m, language codes) are left
    /// out ("en.m.wikipedia.org" → "Wikipedia"). IP addresses as they are; nil without a host
    /// (blank tabs, file: pages).
    var siteName: String? {
        if let internalPage { return internalPage.title }
        guard let host = url?.host()?.lowercased(), !host.isEmpty else { return nil }
        if host.contains(":") || host.allSatisfy({ $0.isNumber || $0 == "." }) { return host }
        var name = host
        if let (suffix, _) = PublicSuffixList.parsePublicSuffix(host), host.count > suffix.count + 1 {
            name = String(host.dropLast(suffix.count + 1))
        }
        var labels = name.split(separator: ".").map(String.init)
        let domain = labels.popLast() ?? name
        let subdomain = labels.last { !Self.isGenericSubdomain($0) }
        return [domain, subdomain].compactMap { $0 }.map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    /// Where the active tab really is, shown under its title: the host split so the registrable
    /// domain ("ing.nl") can stand out from the part before it ("mijn."), and whether the page is
    /// secure. Nil for blank tabs and Skoll's own pages.
    struct Address {
        let prefix: String
        let domain: String
        let isSecure: Bool
        let isFile: Bool
    }

    var address: Address? {
        guard let url, internalPage == nil, !showsNewTabPage else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "file" {
            return Address(prefix: "", domain: url.lastPathComponent, isSecure: true, isFile: true)
        }
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        var prefix = "", domain = host
        if !host.contains(":"), !host.allSatisfy({ $0.isNumber || $0 == "." }),
           let (suffix, _) = PublicSuffixList.parsePublicSuffix(host), host.count > suffix.count + 1 {
            let labels = host.dropLast(suffix.count + 1).split(separator: ".")
            if let last = labels.last {
                domain = "\(last).\(suffix)"
                prefix = String(host.dropLast(domain.count))
            }
        }
        if let port = url.port { domain += ":\(port)" }
        return Address(prefix: prefix, domain: domain,
                       isSecure: scheme == "https" && hasOnlySecureContent, isFile: false)
    }

    /// Who the page's certificate was issued to and by whom, for the context menu. Nil without
    /// a certificate (http, files, Skoll's pages).
    var certificate: (subject: String, issuer: String?)? {
        guard let trust = webView?.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first,
              let subject = SecCertificateCopySubjectSummary(leaf) as String?
        else { return nil }
        let issuer = chain.dropFirst().first.flatMap { SecCertificateCopySubjectSummary($0) as String? }
        return (subject, issuer)
    }

    private static let genericSubdomains: Set<String> = ["www", "m", "mobile", "amp", "web"]
    private static let languageCodes = Set(Locale.LanguageCode.isoLanguageCodes.map(\.identifier))

    /// Says nothing about which part of the site it is: www, www2, m, mobile, a language code.
    private static func isGenericSubdomain(_ label: String) -> Bool {
        if genericSubdomains.contains(label) { return true }
        if label.hasPrefix("www"), label.dropFirst(3).allSatisfy(\.isNumber) { return true }
        // "en", "de", "pt-br", "zh_hans"
        let language = label.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? label
        return language.count == 2 && languageCodes.contains(language)
    }

    func received(_ notification: WebNotification) {
        if !notification.tag.isEmpty { notifications.removeAll { $0.tag == notification.tag } }
        notifications.append(notification)
        if notifications.count > 50 { notifications.removeFirst(notifications.count - 50) }
        notificationsDismissedAt = nil
        SystemNotifications.shared.post(notification, from: self)
    }

    /// The page closed one of its notifications: it leaves Notification Center, as a browser's
    /// would, but stays in the row until dismissed there.
    func pageClosedNotification(document: String, pageID: Int) {
        guard let notification = notifications.first(where: { $0.document == document && $0.pageID == pageID })
        else { return }
        SystemNotifications.shared.remove([notification], from: self)
    }

    func setAppBadge(_ count: Int?) {
        let old = siteUnreadCount
        appBadge = count
        unreadCountChanged(from: old)
    }

    private func setTitleCount(_ count: Int?) {
        let old = siteUnreadCount
        titleCount = count
        unreadCountChanged(from: old)
    }

    /// A new site count brings back a row dismissed at the old one.
    private func unreadCountChanged(from old: Int?) {
        if siteUnreadCount != old { notificationsDismissedAt = nil }
    }

    /// Clicking the row or the notification in Notification Center: the page hears `click`, as with a
    /// system notification (sites usually open what it's about). It stays in the row.
    func open(_ notification: WebNotification) {
        NotificationBridge.click(notification, in: self)
    }

    /// The row's x: closes the page's notifications, takes them out of Notification Center, and hides
    /// the row until something new comes in.
    func dismissNotifications() {
        NotificationBridge.dismissAll(Set(notifications.compactMap(\.document)), in: self)
        SystemNotifications.shared.remove(notifications, from: self)
        notifications.removeAll()
        notificationsDismissedAt = siteUnreadCount
    }

    var notificationOrigin: String? { url.flatMap(NotificationBridge.origin(of:)) }

    func goBack() { webView?.goBack() }
    func goForward() {
        updateForward()
        if let webView, !trail.forward.isEmpty, webView.backForwardList.backList.count >= trail.depth { crossForward() } else { webView?.goForward() }
    }
    func reloadOrStop() {
        guard let webView else { if let url { load(url) }; return }
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }

    func tearDown() {
        observations.removeAll()
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        if let webView, webView.fullscreenState != .notInFullscreen {
            // Out of full screen first, or its empty space stays behind. The page lives until then.
            webView.closeAllMediaPresentations { webView.removeFromSuperview() }
        } else {
            webView?.removeFromSuperview()
        }
        webView = nil
    }

    // MARK: KVO → observable properties

    private func observe(_ view: WKWebView) {
        observations = [
            view.observe(\.title) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    // The New Tab page passed through on the way keeps its title to itself.
                    guard let self, self.loadAfterNewTab == nil else { return }
                    if let title = view.title, !title.isEmpty {
                        self.title = title
                        self.setTitleCount(self.titleCounter.update(title))
                        Extensions.shared.tabChanged(self, .title)
                        Session.scheduleSave()
                    }
                }
            },
            view.observe(\.url) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self, let url = view.url else { return }
                    // Passing through the New Tab page: the tab already shows where it's going.
                    if url == Self.crossingURL || (self.loadAfterNewTab != nil && InternalPage(url: url) == .newTab) { return }
                    let previous = self.url
                    self.url = url
                    self.updateForward()
                    // Back to the New Tab page: ready to search, as in a new tab.
                    if self.loadAfterNewTab == nil, InternalPage(url: url) == .newTab, InternalPage(url: previous) != .newTab,
                       let state = self.windowState, state.activeTab === self {
                        state.beginEditing(self)
                    }
                    if self.media != nil, !Self.samePage(previous, url) { self.pageChangedWithMedia() }
                    Extensions.shared.tabChanged(self, .URL)
                    Session.scheduleSave()
                }
            },
            view.observe(\.isLoading) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isLoading = view.isLoading
                    Extensions.shared.tabChanged(self, .loading)
                }
            },
            view.observe(\.estimatedProgress) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.progress = view.estimatedProgress }
            },
            view.observe(\.canGoBack) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoBack = view.canGoBack }
            },
            view.observe(\.canGoForward) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.updateForward() }
            },
            view.observe(\.hasOnlySecureContent) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.hasOnlySecureContent = view.hasOnlySecureContent }
            },
            view.observe(\.cameraCaptureState) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.camera = view.cameraCaptureState
                    self.captureChanged()
                }
            },
            view.observe(\.microphoneCaptureState) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.microphone = view.microphoneCaptureState
                    self.captureChanged()
                }
            },
        ]
    }


    // MARK: Favicon

    /// Reads the icon URL from the page in an isolated content world and fetches it
    /// with a cookieless ephemeral session (no third-party favicon service).
    private func fetchFavicon() async {
        guard let webView, internalPage == nil else { return }
        let script = """
        (() => {
          const link = document.querySelector('link[rel~="icon"][sizes="32x32"], link[rel~="icon"], link[rel="apple-touch-icon"]');
          return link ? link.href : new URL('/favicon.ico', location.href).href;
        })()
        """
        guard let href = try? await webView.evaluateJavaScript(script, contentWorld: .defaultClient) as? String,
              let iconURL = URL(string: href),
              let (data, _) = try? await URLSession(configuration: .ephemeral).data(from: iconURL),
              let image = NSImage(data: data)
        else { return }
        favicon = image
        if !isPrivate { History.shared.setIcon(image, for: webView.url) }
    }
}

// MARK: - WebKit delegates

extension Tab: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        lastError = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        upgradedFrom = nil
        requested = nil
        updateForward()
        // A new document: an extension's UI laid over the Passwords page goes with the old one.
        Extensions.shared.removePanel(from: webView)
        // Skoll's pages show a symbol instead of a favicon.
        if InternalPage(url: webView.url) != nil { favicon = nil }
        // New document: any media controls belonged to the old one.
        media = nil
        mediaFrame = nil
        mediaIsLeftOver = false
        isSharingScreen = false
        callFrame = nil
        // A new document: uploads still running belonged to the old one and stopped with it.
        uploads.removeAll { $0.phase == .running }
        // Its notifications stay, but the page that could react to a click is gone; counts start over.
        for index in notifications.indices { notifications[index].document = nil }
        titleCounter.reset()
        titleCount = nil
        appBadge = nil
        notificationsDismissedAt = nil
        if isFinding { findCount = nil }
    }

    /// The New Tab page has loaded completely (so Back finds a whole page, not one stopped halfway):
    /// go on to what was picked on it.
    private func continueFromNewTab(_ webView: WKWebView) -> Bool {
        guard let next = loadAfterNewTab else { return false }
        loadAfterNewTab = nil
        if next.scheme?.lowercased() == InternalPage.scheme { allowsInternalNavigation = true }
        webView.load(URLRequest(url: next))
        return true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if InternalPage(url: webView.url) == .newTab, continueFromNewTab(webView) { return }
        if webView.url == Self.crossingURL {
            if skipsCrossing { skipsCrossing = false; webView.goForward() }
            return
        }
        skipsCrossing = false
        if !isPrivate { History.shared.recordVisit(webView.url) }
        // The find row stays open across pages: search the new one too.
        if isFinding, !findQuery.isEmpty { find(findQuery, mode: .restart) }
        Task { await fetchFavicon(); Session.scheduleSave() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        requested = nil
        if continueFromNewTab(webView) { return }
        lastError = error
        if let insecure = upgradedFrom {
            upgradedFrom = nil
            let nsError = error as NSError
            guard nsError.domain == NSURLErrorDomain, nsError.code != NSURLErrorCancelled else { return }
            askToContinueInsecurely(to: insecure, in: webView)
        }
    }

    /// Skoll's own pages paint their own background, light or dark: their web view draws no white
    /// canvas first, which would flash before a dark page appears. Websites keep the white canvas,
    /// which pages without a background colour of their own rely on.
    private func updateDrawsBackground(_ webView: WKWebView, for url: URL?) {
        let page = url == Self.crossingURL ? nil : InternalPage(url: url)
        webView.setValue(url == nil || page == nil, forKey: "drawsBackground")
        // These pages let the window's background through (their pane, or all of History).
        (webView as? TabWebView)?.isSeeThrough = [.safety, .bookmarks, .history].contains(page)
        // Leaving its own copy of the New Tab page changes the panel's fill too.
        (webView as? TabWebView)?.refreshContainerFill()
    }

    // MARK: HTTPS only

    /// Hosts the user chose to visit over http anyway, until Skoll quits.
    private static var insecureHostsAllowed: Set<String> = []

    /// The https address to load instead of `url`, when "Only connect over HTTPS" is on. Hosts on
    /// this Mac or the local network (localhost, *.local, *.test, private addresses) are left alone.
    static func httpsUpgrade(for url: URL, in session: PrivateSession? = nil) -> URL? {
        guard UserDefaults.standard.bool(forKey: "settings.httpsOnly"),
              url.scheme?.lowercased() == "http",
              let host = url.host()?.lowercased(), !host.isEmpty,
              !(session?.insecureHostsAllowed ?? insecureHostsAllowed).contains(host), !isLocal(host),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        components.scheme = "https"
        if components.port == 80 { components.port = nil }
        return components.url
    }

    private static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local")
            || host.hasSuffix(".test") || host.hasSuffix(".internal") || host.hasSuffix(".lan") { return true }
        if host.contains(":") { return host == "::1" || host.hasPrefix("fe80") || host.hasPrefix("fc") || host.hasPrefix("fd") }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 127 || parts[0] == 10 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 169 && parts[1] == 254)
    }

    /// The site has no working https: say so, and let the user go on over http for this site.
    private func askToContinueInsecurely(to url: URL, in webView: WKWebView) {
        guard let window = webView.window, let host = url.host()?.lowercased() else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(host)” doesn’t support a secure connection"
        alert.informativeText = "Anyone on your network could see or change what you send and receive on this site. Only continue if you don’t enter passwords or personal details."
        alert.addButton(withTitle: "Go Back")
        alert.addButton(withTitle: "Continue Over HTTP")
        alert.beginSheetModal(for: window) { [privateSession] response in
            guard response == .alertSecondButtonReturn else { return }
            if let privateSession { privateSession.insecureHostsAllowed.insert(host) } else { Self.insecureHostsAllowed.insert(host) }
            webView.load(URLRequest(url: url))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if continueFromNewTab(webView) { return }
        lastError = error
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        // Back to before this web view took over from one in another container.
        if action.navigationType == .backForward, action.targetFrame?.isMainFrame == true, action.request.url == Self.crossingURL, !skipsCrossing {
            decisionHandler(.cancel)
            DispatchQueue.main.async { if self.webView === webView { self.crossBack() } }
            return
        }
        // Back to the New Tab page this tab came from: the window's New Tab page takes over.
        if action.navigationType == .backForward, action.targetFrame?.isMainFrame == true,
           InternalPage(url: action.request.url) == .newTab, action.request.url != Self.crossingURL, let windowState {
            decisionHandler(.cancel)
            DispatchQueue.main.async { windowState.backToNewTab(from: self) }
            return
        }
        if let url = action.request.url, url.scheme?.lowercased() == InternalPage.scheme,
           action.targetFrame?.isMainFrame == true, action.navigationType != .backForward, action.navigationType != .reload,
           // A website in a private window can't bring up another window this way: refused below.
           !isPrivate, WindowState.focusOpenPage(url, except: self) != nil {
            // A link to one of Skoll's pages that's open in another tab: go there instead.
            allowsInternalNavigation = false
            decisionHandler(.cancel)
            return
        }
        if action.request.url?.scheme?.lowercased() == InternalPage.scheme {
            let allowed = allowsInternalNavigation
                || action.navigationType == .backForward || action.navigationType == .reload
                || (internalPage != nil && action.targetFrame?.isMainFrame == true)
            allowsInternalNavigation = false
            guard allowed else { decisionHandler(.cancel); return }
        }
        // A link for another app (mailto:, zoommtg:, …), from the page or a frame in it.
        if let url = action.request.url, ExternalApps.handles(url) {
            decisionHandler(.cancel)
            ExternalApps.open(url, for: action, in: webView)
            return
        }
        // Only connect over HTTPS: a page asked for over http is asked for over https instead.
        if action.targetFrame?.isMainFrame == true, let url = action.request.url,
           let secure = Self.httpsUpgrade(for: url, in: privateSession) {
            decisionHandler(.cancel)
            // The https page sent us straight back to http: the site has no working https.
            if let tried = upgradedFrom, tried.host()?.lowercased() == url.host()?.lowercased() {
                upgradedFrom = nil
                askToContinueInsecurely(to: url, in: webView)
                return
            }
            upgradedFrom = url
            webView.load(URLRequest(url: secure))
            return
        }
        if action.targetFrame?.isMainFrame == true, let url = action.request.url {
            updateDrawsBackground(webView, for: url)
        }
        // <a download> links, blob and data downloads.
        if action.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        // Cmd-click opens links in a background tab (Cmd-Shift-click focuses it).
        if action.navigationType == .linkActivated,
           action.modifierFlags.contains(.command),
           let url = action.request.url,
           let windowState {
            windowState.newTab(url: url, activate: action.modifierFlags.contains(.shift), from: self)
            decisionHandler(.cancel)
            return
        }
        // On to a website in another container, or out of one: in a new web view.
        if action.targetFrame?.isMainFrame == true, let url = action.request.url {
            if let destination = crossing(for: action, to: url, in: webView) {
                decisionHandler(.cancel)
                let replacing = action.navigationType == .backForward || action.navigationType == .reload
                DispatchQueue.main.async {
                    if self.webView === webView { self.cross(to: destination, loading: url, replacing: replacing) }
                }
                return
            }
            if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { requested = url }
        }
        decisionHandler(.allow)
    }

    /// Anything the page can't display, or that the server marks as an attachment, is downloaded.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        // A PDF opened as a page goes to Downloads and opens in the Mac's PDF app (see below).
        if navigationResponse.isForMainFrame, Self.isPDF(navigationResponse.response) {
            decisionHandler(.download)
            return
        }
        if navigationResponse.isForMainFrame || navigationResponse.canShowMIMEType == false,
           disposition.hasPrefix("attachment") || !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        startDownload(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        startDownload(download, opensWhenDone: Self.isPDF(navigationResponse.response))
    }

    private static func isPDF(_ response: URLResponse) -> Bool {
        response.mimeType?.lowercased() == "application/pdf"
            || (response.mimeType == "application/octet-stream" && response.url?.pathExtension.lowercased() == "pdf")
    }

    /// target=_blank and window.open become tabs.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // A link for another app needs no tab.
        if let url = navigationAction.request.url, ExternalApps.handles(url) {
            ExternalApps.open(url, for: navigationAction, in: webView)
            return nil
        }
        guard let windowState else { return nil }
        let tab = windowState.newTab(configuration: configuration, from: self)
        // The page that opened it decides its data store, so it starts in the same container.
        tab.container = container
        tab.requested = webView.url
        return tab.makeWebViewIfNeeded()
    }

    func webViewDidClose(_ webView: WKWebView) {
        windowState?.close(self)
    }

    /// Camera and microphone: the site's saved choice, or a sheet on the tab's window (see
    /// `SitePermissions`, edited in Settings ▸ Websites).
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        let kinds: [SitePermissions.Kind] = switch type {
        case .camera: [.camera]
        case .microphone: [.microphone]
        default: [.camera, .microphone]
        }
        SitePermissions.request(kinds, for: origin, in: webView, session: privateSession, decisionHandler: decisionHandler)
    }

    /// Location (navigator.geolocation): the same, per site. macOS then asks once whether Skoll
    /// itself may use Location Services.
    func webView(
        _ webView: WKWebView,
        requestGeolocationPermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        SitePermissions.request([.location], for: origin, in: webView, session: privateSession, decisionHandler: decisionHandler)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? "This page says"
        alert.informativeText = message
        guard let window = webView.window else { completionHandler(); return }
        alert.beginSheetModal(for: window) { _ in completionHandler() }
    }

    /// A page's file picker (<input type=file>): the open panel, as a sheet on the tab's window.
    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        panel.resolvesAliases = true
        panel.prompt = "Choose"
        if let host = frame.securityOrigin.host.isEmpty ? nil : frame.securityOrigin.host {
            panel.message = "Choose \(parameters.allowsMultipleSelection ? "files" : "a file") for \(host)"
        }
        guard let window = webView.window else { completionHandler(nil); return }
        panel.beginSheetModal(for: window) { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }

    /// window.prompt(): a sheet with a text field, filled in with the page's default text.
    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (String?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? "This page says"
        alert.informativeText = prompt
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard let window = webView.window else { completionHandler(nil); return }
        alert.beginSheetModal(for: window) { response in
            completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }

    /// A site asking for a user name and password itself (HTTP authentication: routers, NAS boxes,
    /// some company sites): a login sheet. Everything else, certificates included, is WebKit's.
    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let methods = [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM]
        let space = challenge.protectionSpace
        guard methods.contains(space.authenticationMethod), let window = webView.window else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Log in to \(space.host)"
        var details: [String] = []
        if challenge.previousFailureCount > 0 { details.append("The user name or password was incorrect.") }
        if let realm = space.realm, !realm.isEmpty { details.append("The site says: “\(realm)”") }
        if !space.receivesCredentialSecurely { details.append("Your password will be sent unencrypted.") }
        alert.informativeText = details.joined(separator: "\n")

        let user = NSTextField(string: challenge.proposedCredential?.user ?? "")
        user.placeholderString = "User name"
        let password = NSSecureTextField(string: "")
        password.placeholderString = "Password"
        for field in [user, password] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        let stack = NSStackView(views: [user, password])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 52)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Log In")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = user.stringValue.isEmpty ? user : password
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(user: user.stringValue, password: password.stringValue,
                                                            persistence: .forSession))
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        guard let window = webView.window else { completionHandler(false); return }
        alert.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn) }
    }
}
