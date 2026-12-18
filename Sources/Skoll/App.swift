import AppKit
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Appearance.apply()
        NSApp.mainMenu = MainMenu.make()
        SystemNotifications.shared.start()
        // Draw the gradients now if they never were, so they are ready by the time a New Tab page shows.
        _ = Backgrounds.shared.current(dark: false)
        if Backgrounds.shared.provider == .grain { GrainGradients.prepareGrain() }
        let env = ProcessInfo.processInfo.environment
        let urls = env["SKOLL_URLS"]?
            .split(separator: ",")
            .compactMap { URL(string: String($0)) }
            ?? [URL(string: "https://www.apple.com")!]
        let session = Session.load()

        Task {
            // Cookie blocking and the like before the first page loads.
            await Privacy.apply()
            await Browser.shared.startProviders()
            await Extensions.shared.start()
            let controller: BrowserWindowController
            if let session {
                let controllers = session.windows.map { Browser.shared.openWindow(restoring: $0) }
                controller = controllers[controllers.count - 1]
            } else {
                controller = Browser.shared.openWindow(urls: urls)
            }
            NSApp.activate()
            launched = true
            openPendingURLs()
            // SKOLL_SETTINGS=websites opens Settings on that pane (for screenshots).
            if let name = env["SKOLL_SETTINGS"] { SettingsWindow.shared.show(SettingsPane(rawValue: name)) }
            if let output = env["SKOLL_SELFTEST"] {
                await SelfTest.run(in: controller, output: URL(fileURLWithPath: output))
            }
        }
    }

    /// Links opened with Skoll (`open -a Skoll.app https://…`) become new tabs in the front window.
    func application(_ application: NSApplication, open urls: [URL]) {
        pendingURLs += urls.filter { ["http", "https", "file", InternalPage.scheme].contains($0.scheme?.lowercased() ?? "") }
        if launched { openPendingURLs() }
    }

    /// Windows are restored asynchronously; links that arrive before then wait for them.
    private var launched = false
    private var pendingURLs: [URL] = []

    private func openPendingURLs() {
        guard !pendingURLs.isEmpty else { return }
        let urls = pendingURLs
        pendingURLs = []
        // Never in a private window: the link comes from outside it.
        guard let controller = Browser.shared.regularWindowController else { Browser.shared.openWindow(urls: urls); return }
        for (index, url) in urls.enumerated() {
            controller.state.newTab(url: url, activate: index == urls.count - 1)
        }
        controller.window?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Waits for "Clear history and website data when Skoll quits" before exiting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Privacy.isOn(Privacy.clearOnQuit) else { return .terminateNow }
        Task { @MainActor in
            await Privacy.clearIfAsked()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        Session.saveForQuit()
        // Unfinished downloads can't be resumed after a restart; don't leave partial files behind.
        for controller in Browser.shared.windowControllers {
            for tab in controller.state.tabs {
                for item in tab.downloads where item.state == .running || item.state == .paused {
                    item.cancel()
                }
            }
        }
    }
}

/// Process-wide browser state: data store, providers, content blocker, open windows.
final class Browser {
    static let shared = Browser()

    let dataStore = WKWebsiteDataStore.default()
    let providers = ProviderSettings()
    private(set) var windowControllers: [BrowserWindowController] = []

    /// Identify as Safari so sites that sniff for embedded web views (e.g. Google sign-in) behave.
    let userAgentSuffix: String = {
        let version = Bundle(path: "/Applications/Safari.app")?
            .infoDictionary?["CFBundleShortVersionString"] as? String ?? "26.0"
        return "Version/\(version) Safari/605.1.15"
    }()

    /// `session`: the private window's, for a web view in one.
    func makeConfiguration(container: UUID? = nil, in session: PrivateSession? = nil) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = session?.store(for: container) ?? Containers.store(for: container)
        config.webExtensionController = Extensions.shared.controller
        config.mediaTypesRequiringUserActionForPlayback = Privacy.mediaRequiringUserAction
        InternalPages.shared.install(in: config)
        // Self-test bisecting: SKOLL_SKIP_BRIDGES=media,call,transfer,notification leaves those page scripts out.
        let skip = Set((ProcessInfo.processInfo.environment["SKOLL_SKIP_BRIDGES"] ?? "").split(separator: ",").map(String.init))
        if !skip.contains("media") { MediaBridge.install(in: config.userContentController) }
        if !skip.contains("call") { CallBridge.install(in: config.userContentController) }
        if !skip.contains("transfer") { TransferBridge.install(in: config.userContentController) }
        if !skip.contains("notification") { NotificationBridge.install(in: config.userContentController, isPrivate: session != nil) }
        config.upgradeKnownHostsToHTTPS = true
        config.applicationNameForUserAgent = userAgentSuffix
        config.preferences.isElementFullscreenEnabled = true
        // Background tabs aren't in the window, and WebKit stops such pages within seconds by default:
        // no new messages, counts or notifications until the tab is looked at. Throttled, they keep going.
        config.preferences.inactiveSchedulingPolicy = .throttle
        config.preferences.isFraudulentWebsiteWarningEnabled = Privacy.isOn(Privacy.fraudWarning)
        if ProcessInfo.processInfo.environment["SKOLL_SELFTEST"] != nil { SelfTest.installErrorLog(in: config.userContentController) }
        return config
    }

    /// Blockers that are real extensions start and stop with their switch on the Privacy page.
    func startProviders() async {
        providers.onChange = { [weak self] kind in
            guard let self else { return }
            switch kind {
            case .adBlocker: for id in Extensions.blockers { Extensions.shared.setEnabled(id, providers.isActive(id)) }
            case .passwords: Extensions.shared.setEnabled("bitwarden", providers.selected(.passwords) == "bitwarden")
            case .extensions: break
            }
        }
    }

    @discardableResult
    func openWindow(urls: [URL] = [], isPrivate: Bool = false) -> BrowserWindowController {
        let controller = BrowserWindowController(isPrivate: isPrivate)
        windowControllers.append(controller)
        Extensions.shared.windowOpened(controller.state)
        if urls.isEmpty {
            controller.state.newTab(editing: true)
        } else {
            // In the order given, top to bottom (new tabs go on top when the New Tab button is there).
            let indexed = Array(urls.enumerated())
            for (index, url) in WindowState.newTabAtTop ? indexed.reversed() : indexed {
                controller.state.newTab(url: url, activate: index == 0)
            }
        }
        controller.showWindow(nil)
        return controller
    }

    @discardableResult
    func openWindow(restoring snapshot: Session.WindowSnapshot) -> BrowserWindowController {
        let controller = BrowserWindowController()
        windowControllers.append(controller)
        Extensions.shared.windowOpened(controller.state)
        Session.restore(snapshot, into: controller)
        if controller.state.tabs.isEmpty { controller.state.newTab(editing: true) }
        controller.showWindow(nil)
        return controller
    }

    func windowDidClose(_ controller: BrowserWindowController) {
        windowControllers.removeAll { $0 === controller }
        Extensions.shared.windowClosed(controller.state)
    }

    var keyWindowController: BrowserWindowController? {
        // Main but not key: an extension's small window floats over it and has the keyboard.
        windowControllers.first { $0.window?.isKeyWindow == true }
            ?? windowControllers.first { $0.window?.isMainWindow == true } ?? windowControllers.first
    }

    /// The frontmost window that isn't private, if there is one: for links from other apps, Skoll's
    /// own pages and anything else that has no place in a private window.
    var regularWindowController: BrowserWindowController? {
        if let key = keyWindowController, !key.state.isPrivate { return key }
        let regular = windowControllers.filter { !$0.state.isPrivate }
        return NSApp.orderedWindows.lazy.compactMap { window in regular.first { $0.window === window } }.first ?? regular.first
    }
}
