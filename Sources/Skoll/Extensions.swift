import AppKit
import WebKit

/// Web extensions, through WebKit's WKWebExtension API: Bitwarden's Safari build, loaded straight
/// from the installed Bitwarden app so it updates with it, and unpacked extensions in `folder`.
///
/// Spike: every permission the extension asks for is granted, and native messages (clipboard,
/// biometrics…) are only logged. Progress goes to ~/Library/Logs/Skoll/extensions.log.
final class Extensions: NSObject, WKWebExtensionControllerDelegate {
    static let shared = Extensions()

    /// The scheme of extension pages. WebKit's default is webkit-extension; extensions written
    /// for Safari expect Safari's (see `start`). Registered for match patterns in `init`.
    static let scheme = "safari-web-extension"

    static let bitwardenResources = URL(fileURLWithPath:
        "/Applications/Bitwarden.app/Contents/PlugIns/safari.appex/Contents/Resources", isDirectory: true)

    let controller: WKWebExtensionController
    private(set) var bitwarden: WKWebExtensionContext?
    /// An extension's UI on each provider page showing it, keyed by that page's web view.
    /// The extension pages laid over each Skoll page (Safety), by provider: they stay loaded while
    /// the page shows something else, so switching back is instant.
    private var panels: [ObjectIdentifier: [String: WKWebView]] = [:]
    /// The one panel showing over each page, if any.
    private var shownPanel: [ObjectIdentifier: String] = [:]

    /// The small windows extensions have open, such as Bitwarden's passkey picker.
    private var extensionWindows: [ExtensionWindow] = []
    /// The windows opened from the Extensions menu, by extension id. They stand in for a toolbar popup,
    /// so the extensions don't see them: "the current tab" stays the browser's.
    private var popupWindows: [String: ExtensionWindow] = [:]

    override init() {
        let configuration = WKWebExtensionController.Configuration.default()
        configuration.defaultWebsiteDataStore = Browser.shared.dataStore
        // The extension's own pages (background, popup) identify as Safari like Skoll's tabs do:
        // Bitwarden picks its Safari code paths from the user agent.
        let pages = configuration.webViewConfiguration ?? WKWebViewConfiguration()
        pages.applicationNameForUserAgent = Browser.shared.userAgentSuffix
        configuration.webViewConfiguration = pages
        WKWebExtension.MatchPattern.registerCustomURLScheme(Self.scheme)
        controller = WKWebExtensionController(configuration: configuration)
        super.init()
        controller.delegate = self
    }

    /// Unpacked extensions people add themselves: one folder each (manifest.json at its top),
    /// as Chrome and Firefox extensions come unzipped. Symlinks count.
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Skoll/Extensions", directoryHint: .isDirectory)

    /// Every loaded extension, by the id in `uniqueIdentifier`'s last part.
    private(set) var contexts: [String: WKWebExtensionContext] = [:]

    /// Loads the extensions and starts their background pages. Call before the first window opens.
    func start() async {
        let providers = Browser.shared.providers
        if FileManager.default.fileExists(atPath: Self.bitwardenResources.path) {
            bitwarden = await load(id: "bitwarden") { try await WKWebExtension(resourceBaseURL: Self.bitwardenResources) }
        } else {
            Self.log("Bitwarden.app not found")
        }
        // The password manager runs only while it's the one chosen on the Passwords page.
        if bitwarden != nil {
            providers.adopt("bitwarden", kind: .passwords)
            if providers.selected(.passwords) != "bitwarden" { setEnabled("bitwarden", false) }
        } else {
            providers.forget("bitwarden", kind: .passwords)
        }
        // Safari web extensions inside installed apps, loaded the way Safari finds them.
        for (id, path) in Self.appExtensions {
            guard let bundle = Bundle(path: path),
                  await load(id: id, { try await WKWebExtension(appExtensionBundle: bundle) }) != nil else {
                Self.log("\(id): not installed")
                if Self.blockers.contains(id) { providers.forget(id, kind: .adBlocker) }
                continue
            }
            if Self.blockers.contains(id) {
                providers.adopt(id, kind: .adBlocker)
                if !providers.isActive(id) { setEnabled(id, false) }
            }
        }
        await InstalledExtensions.shared.start()
    }

    /// The Safety page's blockers, from their installed apps: id → the app extension's bundle.
    static let appExtensions: [(String, String)] = [
        ("ublock", "/Applications/uBlock Origin Lite.app/Contents/PlugIns/uBlock Origin Lite Extension.appex"),
    ]

    /// One extension. `id` keeps its storage and origin stable across launches.
    private func load(id: String, _ make: () async throws -> WKWebExtension) async -> WKWebExtensionContext? {
        // Self-test bisecting: SKOLL_SKIP_EXTENSIONS=ublock,bitwarden leaves those out.
        if ProcessInfo.processInfo.environment["SKOLL_SKIP_EXTENSIONS"]?.split(separator: ",").contains(Substring(id)) == true { return nil }
        do {
            let ext = try await make()
            Self.log("Loaded \(ext.displayName ?? "?") \(ext.version ?? "?"), manifest v\(ext.manifestVersion), background: \(ext.hasBackgroundContent), persistent: \(ext.hasPersistentBackgroundContent)")
            for error in ext.errors { Self.log("Extension error: \(error.localizedDescription)") }

            let context = WKWebExtensionContext(for: ext)
            // Stable, so the extension's storage (a login, say) survives restarts.
            context.uniqueIdentifier = "app.skoll.extension.\(id)"
            // A fixed origin too (the extension's pages keep web storage per origin), with the
            // scheme Safari uses: Bitwarden's inline menu only draws itself on chrome-extension:,
            // moz-extension: or safari-web-extension: pages, and stays blank on webkit-extension:.
            if let base = URL(string: "\(Self.scheme)://\(id)/") { context.baseURL = base }
            context.isInspectable = true
            for permission in ext.requestedPermissions.union(ext.optionalPermissions) {
                context.setPermissionStatus(.grantedExplicitly, for: permission)
            }
            for pattern in ext.allRequestedMatchPatterns {
                context.setPermissionStatus(.grantedExplicitly, for: pattern)
            }
            // Private windows: only content blockers. Anything else runs on data it keeps and shares with
            // the other windows, so it doesn't get to see them.
            context.hasAccessToPrivateData = Self.blockers.contains(id)
            try controller.load(context)
            contexts[id] = context
            Self.log("Context loaded at \(context.baseURL)")
            if ext.hasBackgroundContent {
                context.loadBackgroundContent { error in
                    Self.log(error.map { "Background failed (\(id)): \($0.localizedDescription)" } ?? "Background page running (\(id))")
                    for error in context.errors { Self.log("Context error: \(error.localizedDescription)") }
                }
            }
            for error in context.errors { Self.log("Context error (\(id)): \(error.localizedDescription)") }
            return context
        } catch {
            Self.log("Loading \(id) failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// uBlock's toolbar button: the Safety page, on the blockers.
    func showContentBlockingPage() {
        if Browser.shared.keyWindowController == nil { Browser.shared.openWindow() }
        Browser.shared.keyWindowController?.state.show(.safety, fragment: "blockers")
    }

    /// Content blockers among the extensions: provider id → extension id.
    static let blockers: Set<String> = ["ublock"]

    /// A blocker turned off on the Privacy page stops running: its rules come off every tab.
    /// Loads or unloads a provider's extension: a blocker turned off, or a password manager not chosen.
    func setEnabled(_ id: String, _ active: Bool) {
        guard let context = contexts[id], context.isLoaded != active else { return }
        do {
            if !active { for window in extensionWindows where window.context === context { window.close() } }
            if !active { popupWindows[id]?.close() }
            if active { try controller.load(context) } else { try controller.unload(context) }
            // A panel of an unloaded extension is dead: it's made again when the extension is back.
            if !active { for key in panels.keys { panels[key]?.removeValue(forKey: id)?.removeFromSuperview() } }
            Self.log("\(id) \(active ? "turned on" : "turned off")")
        } catch {
            Self.log("Turning \(id) \(active ? "on" : "off") failed: \(error.localizedDescription)")
        }
    }

    // MARK: The Extensions menu

    /// The extensions on the Safety page, by id. `InstalledExtensions` has all the others.
    static let safetyIDs = Set((ProviderKind.adBlocker.catalog + ProviderKind.passwords.catalog).map(\.id))

    func load(_ entry: InstalledExtensions.Entry) async -> Bool {
        if contexts[entry.id] != nil { return true }
        return await load(id: entry.id) { entry.webExtension } != nil
    }

    /// Stops the extension and lets go of it; its storage stays for when it's turned on again.
    func unload(_ id: String) {
        setEnabled(id, false)
        contexts[id] = nil
    }

    /// What an extension shows in its window: its toolbar popup, or its options page without one.
    func popupURL(for id: String) -> URL? { contexts[id].flatMap(popupURL) }

    private func popupURL(for context: WKWebExtensionContext) -> URL? {
        let manifest = context.webExtension.manifest
        let action = (manifest["action"] ?? manifest["browser_action"] ?? manifest["page_action"]) as? [String: Any]
        if let popup = action?["default_popup"] as? String, !popup.isEmpty,
           let url = URL(string: popup, relativeTo: context.baseURL) { return url.absoluteURL }
        return context.optionsPageURL
    }

    /// Opens the extension's own UI in a small window, or brings that window forward.
    func showPopupWindow(for id: String) {
        if let open = popupWindows[id] { return open.show(focused: true) }
        guard let context = contexts[id], context.isLoaded, let url = popupURL(for: context),
              let pages = context.webViewConfiguration else { return }
        let window = ExtensionWindow(context: context, configuration: pages, url: url, frame: .null,
                                     over: Browser.shared.keyWindowController?.window, isPopup: true)
        popupWindows[id] = window
        window.onClose = { [weak self] _ in self?.popupWindows[id] = nil }
        window.show(focused: true)
    }

    /// Bitwarden has no popup in Skoll: wherever it would open one, the Safety page opens on it.
    func showPasswordsPage() {
        if Browser.shared.keyWindowController == nil { Browser.shared.openWindow() }
        Browser.shared.keyWindowController?.state.show(.safety, fragment: "passwords")
    }

    // MARK: The Passwords page

    /// Lays the extension's own UI (Bitwarden's popup, in its full-size "popout" layout) over the
    /// Passwords page's manager area. `cssRect` is that area in the page's CSS pixels. Returns false
    /// when there's no such extension, so the page shows its built-in UI instead.
    func showPanel(for providerID: String, in host: WKWebView, cssRect: CGRect) -> Bool {
        guard let context = contexts[providerID], context.isLoaded,
              let configuration = context.webViewConfiguration,
              let page = providerID == "bitwarden"
                ? URL(string: "popup/index.html?uilocation=popout", relativeTo: context.baseURL)
                : context.optionsPageURL
        else { return false }
        let key = ObjectIdentifier(host)
        let panel: WKWebView
        if let existing = panels[key]?[providerID] {
            panel = existing
        } else {
            panel = WKWebView(frame: .zero, configuration: configuration)
            panel.isInspectable = true
            // No white canvas before the extension paints: the page behind it shows instead.
            panel.setValue(false, forKey: "drawsBackground")
            host.addSubview(panel)
            panels[key, default: [:]][providerID] = panel
            panel.load(URLRequest(url: page))
        }
        // Only the selected one shows.
        for (id, view) in panels[key] ?? [:] { view.isHidden = id != providerID }
        shownPanel[key] = providerID
        let scale = host.pageZoom
        var frame = CGRect(x: cssRect.minX * scale, y: cssRect.minY * scale,
                           width: cssRect.width * scale, height: cssRect.height * scale)
        if !host.isFlipped { frame.origin.y = host.bounds.height - frame.maxY }
        panel.frame = frame.integral
        return true
    }

    /// Unloads every panel over the page: it navigated away.
    func removePanel(from host: WKWebView) {
        let key = ObjectIdentifier(host)
        for view in (panels.removeValue(forKey: key) ?? [:]).values { view.removeFromSuperview() }
        shownPanel[key] = nil
    }

    /// The page shows something else on its right side: the panels hide but stay loaded.
    func hidePanels(in host: WKWebView) {
        let key = ObjectIdentifier(host)
        for view in (panels[key] ?? [:]).values { view.isHidden = true }
        shownPanel[key] = nil
    }

    /// Hides the shown panel without unloading it, while the page shows a modal dialog: the panel
    /// is a view above the page, so it would cover the dialog.
    func setPanelHidden(_ hidden: Bool, in host: WKWebView) {
        let key = ObjectIdentifier(host)
        guard let id = shownPanel[key] else { return }
        panels[key]?[id]?.isHidden = hidden
    }

    // MARK: Windows and tabs → WebKit

    func windowOpened(_ state: WindowState) {
        controller.didOpenWindow(state)
        controller.didFocusWindow(state)
    }
    func windowClosed(_ state: WindowState) {
        controller.didCloseWindow(state)
        // Nothing left to float over.
        if Browser.shared.windowControllers.isEmpty { for window in extensionWindows { window.close() } }
    }
    func windowFocused(_ state: WindowState?) { controller.didFocusWindow(state) }
    func tabOpened(_ tab: Tab) { controller.didOpenTab(tab) }
    func tabClosed(_ tab: Tab) { controller.didCloseTab(tab, windowIsClosing: false) }
    func tabActivated(_ tab: Tab, previous: Tab?) { controller.didActivateTab(tab, previousActiveTab: previous) }
    func tabChanged(_ tab: Tab, _ properties: WKWebExtension.TabChangedProperties) {
        controller.didChangeTabProperties(properties, for: tab)
    }

    // MARK: Delegate

    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        // WebKit wants the focused window first; the order is also the one Bitwarden refocuses by.
        let front = Browser.shared.keyWindowController
        let visible = Browser.shared.windowControllers.filter { !$0.state.isPrivate || extensionContext.hasAccessToPrivateData }
        let browsers = visible.filter { $0 === front } + visible.filter { $0 !== front }
        let own = extensionWindows.filter { $0.context === extensionContext }
        return own.filter(\.isKey) + browsers.map(\.state) + own.filter { !$0.isKey }
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        extensionWindows.first { $0.isKey && $0.context === extensionContext } ?? window(for: extensionContext)
    }

    /// The front window, or nil when that's a private one the extension may not see.
    private func window(for context: WKWebExtensionContext) -> WindowState? {
        guard let state = Browser.shared.keyWindowController?.state, !state.isPrivate || context.hasAccessToPrivateData else { return nil }
        return state
    }

    /// windows.create: a popup gets a small window of its own (Bitwarden's passkey picker and unlock
    /// prompt, which it waits for), anything else a browser window.
    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        guard configuration.windowType == .popup, let url = configuration.tabURLs.first,
              url.scheme == extensionContext.baseURL.scheme, url.host() == extensionContext.baseURL.host(),
              let pages = extensionContext.webViewConfiguration else {
            completionHandler(Browser.shared.openWindow(urls: configuration.tabURLs).state, nil)
            return
        }
        // The path only: the rest can hold the site's address and session ids.
        Self.log("Opening a window for \(extensionContext.webExtension.displayName ?? "?"): \(url.path)")
        let window = ExtensionWindow(context: extensionContext, configuration: pages, url: url,
                                     frame: configuration.frame, over: Browser.shared.keyWindowController?.window)
        extensionWindows.append(window)
        window.onClose = { [weak self] window in
            self?.extensionWindows.removeAll { $0 === window }
            window.context.didCloseTab(window.tab, windowIsClosing: true)
            window.context.didCloseWindow(window)
        }
        extensionContext.didOpenWindow(window)
        extensionContext.didOpenTab(window.tab)
        window.show(focused: configuration.shouldBeFocused)
        completionHandler(window, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let state = (configuration.window as? WindowState) ?? window(for: extensionContext) ?? Browser.shared.regularWindowController?.state,
              let url = configuration.url else {
            completionHandler(nil, nil)
            return
        }
        let tab = state.newTab(url: url, activate: configuration.shouldBeActive)
        completionHandler(tab, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        if let url = extensionContext.optionsPageURL, let state = Browser.shared.regularWindowController?.state {
            state.newTab(url: url)
        }
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        Self.log("Granting permissions: \(permissions.map(\.rawValue).sorted())")
        completionHandler(permissions, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        completionHandler(urls, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        completionHandler(matchPatterns, nil)
    }

    /// The toolbar popup: the Safety page for what's on it, a small window for the other extensions.
    func webExtensionController(_ controller: WKWebExtensionController,
                                presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        action.closePopup()
        if context === bitwarden { showPasswordsPage() }
        else if let id = contexts.first(where: { $0.value === context })?.key, !Self.safetyIDs.contains(id) { showPopupWindow(for: id) }
        else { showContentBlockingPage() }
        completionHandler(nil)
    }

    /// Bitwarden's native messages. In Safari they go to its own app extension
    /// (SafariWebExtensionHandler.swift); here Skoll answers the same commands. Biometrics can't
    /// work: the keys are in Bitwarden's keychain group. Unlock uses the master password or a PIN.
    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
                                toApplicationWithIdentifier applicationIdentifier: String?,
                                for extensionContext: WKWebExtensionContext) async throws -> Any? {
        // Other extensions' apps can't be reached, and these commands (the clipboard) aren't for them.
        guard extensionContext === bitwarden else {
            Self.log("Native message refused: \(extensionContext.webExtension.displayName ?? "?")")
            throw CocoaError(.featureUnsupported)
        }
        let body = message as? [String: Any] ?? [:]
        let command = body["command"] as? String ?? ""
        switch command {
        case "sleep":
            // The Safari build's vault-timeout loop: wait, then it checks whether to lock.
            try await Task.sleep(for: .seconds(10))
            return body
        case "copyToClipboard":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body["data"] as? String ?? "", forType: .string)
            return body
        case "readFromClipboard":
            return NSPasteboard.general.string(forType: .string) ?? ""
        case "showPopover":
            showPasswordsPage()
            return body
        default:
            Self.log("Native message not handled: \(command)")
            return nil
        }
    }

    // MARK: Log

    static let logURL: URL = {
        let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appending(path: "Logs/Skoll", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "extensions.log")
    }()

    static func log(_ line: String) {
        let text = "\(Date().formatted(date: .omitted, time: .standard))  \(line)\n"
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: logURL)
        }
    }
}

// MARK: - Tab

extension Tab: WKWebExtensionTab {
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { windowState }
    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        windowState?.tabs.firstIndex { $0 === self } ?? NSNotFound
    }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func title(for context: WKWebExtensionContext) -> String? { title }
    func isPinned(for context: WKWebExtensionContext) -> Bool { isPinned }
    func url(for context: WKWebExtensionContext) -> URL? { webView?.url ?? url }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !isLoading }
    func isSelected(for context: WKWebExtensionContext) -> Bool { windowState?.activeTabID == id }
    func isPlayingAudio(for context: WKWebExtensionContext) -> Bool { media?.isPlaying == true }

    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        windowState?.activate(self)
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        windowState?.close(self)
        completionHandler(nil)
    }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        load(url)
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if fromOrigin { webView?.reloadFromOrigin() } else { webView?.reload() }
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        goBack()
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        goForward()
        completionHandler(nil)
    }
}

// MARK: - Window

extension WindowState: WKWebExtensionWindow {
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        activeTab === newTabEntry ? nil : activeTab
    }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window = controller?.window else { return .normal }
        if window.styleMask.contains(.fullScreen) { return .fullscreen }
        if window.isMiniaturized { return .minimized }
        return .normal
    }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { isPrivate }
    func frame(for context: WKWebExtensionContext) -> CGRect { controller?.window?.frame ?? .null }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { controller?.window?.screen?.frame ?? .null }

    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        controller?.window?.makeKeyAndOrderFront(nil)
        completionHandler(nil)
    }
}
