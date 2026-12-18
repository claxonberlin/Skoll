import AppKit
import WebKit

/// Test harness: waits for extensions, loads a few pages and records which
/// ad/tracker requests get out. Run with SKOLL_SELFTEST=/path/out.json.
/// SKOLL_PROBES (pages) and SKOLL_FETCH_PROBES (requests tried from each page) override the defaults.
enum SelfTest {
    static func run(in controller: BrowserWindowController, output: URL) async {
        let env = ProcessInfo.processInfo.environment
        var report: [String: Any] = [:]
        let state = controller.state
        // Extensions' rules compile in the background after loading: give them a moment.
        try? await Task.sleep(for: .seconds(Double(env["SKOLL_SELFTEST_WAIT"] ?? "") ?? 3))
        report["extensions"] = Extensions.shared.contexts.mapValues { context in
            ["loaded": context.isLoaded, "errors": context.errors.map(\.localizedDescription)] as [String: Any]
        }

        let probes = env["SKOLL_PROBES"]?.split(separator: ",").map(String.init)
            ?? ["https://www.wikipedia.org/"]
        let fetchProbes = env["SKOLL_FETCH_PROBES"]?.split(separator: ",").map(String.init)
            ?? [
                "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js",
                "https://securepubads.g.doubleclick.net/tag/js/gpt.js",
                "https://www.google-analytics.com/g/collect",
                "https://www.googletagmanager.com/gtm.js?id=GTM-XXXX",
                "https://connect.facebook.net/en_US/fbevents.js",
                "https://static.hotjar.com/c/hotjar-1.js",
                "https://www.gstatic.com/generate_204",
            ]

        // SKOLL_CLEAR_SITES=example.com,...: forget those sites' cookies and storage first, so a test starts fresh.
        if let sites = env["SKOLL_CLEAR_SITES"]?.split(separator: ",").map(String.init) {
            let store = state.tabs.first?.webView?.configuration.websiteDataStore ?? .default()
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            let records = await store.dataRecords(ofTypes: types)
            let matching = records.filter { record in sites.contains { record.displayName == $0 || record.displayName.hasSuffix("." + $0) } }
            await store.removeData(ofTypes: types, for: matching)
            report["cleared"] = matching.map(\.displayName)
        }

        var checks: [[String: Any]] = []
        for probe in probes {
            guard let url = URL(string: probe) else { continue }
            let tab = state.newTab(url: url)
            await waitForLoad(tab)
            var entry: [String: Any] = [
                "requested": probe,
                "finalURL": tab.webView?.url?.absoluteString ?? "nil",
                "title": tab.title,
            ]
            if let error = tab.lastError as NSError? {
                entry["error"] = "\(error.domain) \(error.code): \(error.localizedDescription)"
            }
            if let webView = tab.webView {
                var fetches: [String: String] = [:]
                for target in fetchProbes {
                    // fetch() rejects when a content blocker stops the request.
                    let result = try? await webView.callAsyncJavaScript("""
                        try {
                          await fetch(target + (target.includes('?') ? '&' : '?') + 'skoll=' + Date.now(), { mode: 'no-cors' });
                          return 'reached network';
                        } catch (e) { return 'blocked'; }
                    """, arguments: ["target": target], contentWorld: .page)
                    fetches[target] = result as? String ?? "eval failed"
                }
                entry["fetches"] = fetches
                // SKOLL_PROBE_SCRIPT: an async script body run in the page after load; its result is recorded.
                if let script = env["SKOLL_PROBE_SCRIPT"] {
                    do {
                        let value = try await webView.callAsyncJavaScript(script, contentWorld: .page)
                        entry["script"] = value.map { "\($0)" } ?? "undefined"
                    } catch { entry["script"] = "threw: \(error)" }
                }
                entry["pageErrors"] = (try? await webView.callAsyncJavaScript(
                    "return JSON.stringify(window.__skollErrors || [])", contentWorld: .page)) as? String ?? "eval failed"
                await snapshot(webView, "probe-\(checks.count)")
            }
            checks.append(entry)
        }
        report["checks"] = checks
        if env["SKOLL_PAGES_SELFTEST"] != nil { report["pages"] = await checkPages(in: controller) }
        if env["SKOLL_CONTAINERS_SELFTEST"] != nil { report["containers"] = await checkContainers(in: controller) }
        if env["SKOLL_PRIVATE_SELFTEST"] != nil { report["private"] = await checkPrivate(in: controller) }
        if env["SKOLL_APPEARANCE_SELFTEST"] != nil { report["appearance"] = await checkAppearance(in: controller) }
        if env["SKOLL_TITLEBAR_SELFTEST"] != nil { report["titlebar"] = await checkTitlebar(in: controller) }
        report["undoCloseTab"] = await checkUndoClose(in: controller)
        report["tabViews"] = state.tabs.map { tab -> String in
            guard let view = tab.webView else { return "(no view) \(tab.url?.absoluteString ?? "")" }
            let draws = (view.value(forKey: "drawsBackground") as? Bool).map { "\($0)" } ?? "?"
            return "\(view.url?.absoluteString ?? "nil") seeThrough=\((view as? TabWebView)?.isSeeThrough ?? false) drawsBackground=\(draws)"
        }
        report["openTabs"] = state.tabs.map { $0.webView?.url?.absoluteString ?? $0.url?.absoluteString ?? "(blank)" }

        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: output)
        }
        NSLog("Skoll self-test written to \(output.path)")
    }

    /// Containers. With SKOLL_CONTAINERS="A=127.0.0.1" and the test server running: a tab going from
    /// localhost (no container) to 127.0.0.1 and back. Without it: where Google's addresses go.
    private static func checkContainers(in controller: BrowserWindowController) async -> [String: Any] {
        let state = controller.state
        func name(_ id: UUID?) -> String { Containers.container(id)?.name ?? "-" }
        guard ProcessInfo.processInfo.environment["SKOLL_CONTAINERS"] != nil else {
            var routes: [String: String] = [:]
            for address in ["https://mail.google.com/mail/u/0/", "https://gmail.com/", "https://www.youtube.com/watch?v=1", "https://youtu.be/1",
                            "https://www.google.com/search?q=a", "https://google.nl/", "https://www.google.co.uk/maps/place/x", "https://maps.google.com/",
                            "https://docs.google.com/forms/d/1", "https://forms.gle/1", "https://calendar.google.com/", "https://accounts.google.com/signin",
                            "https://www.google.com/accounts/SetSID", "https://google.github.io/", "https://notgoogle.com/", "https://example.com/"] {
                routes[address] = Containers.match(URL(string: address)!)?.name ?? "-"
            }
            let gmail = Containers.googlePresets[0].id, mail = URL(string: "https://mail.google.com/")!, accounts = URL(string: "https://accounts.google.com/")!
            let company = URL(string: "https://login.company.example/")!
            func go(_ to: URL, _ from: URL?, _ explicit: Bool, _ current: UUID? = gmail) -> String {
                name(Containers.destination(for: to, current: current, from: from, explicit: explicit))
            }
            // The persistent kind of store, with extensions, under a throwaway name.
            let id = UUID()
            var persistent = "no"
            do {
                let config = Browser.shared.makeConfiguration()
                config.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
                let view = WKWebView(frame: .init(x: 0, y: 0, width: 400, height: 300), configuration: config)
                view.load(URLRequest(url: URL(string: "http://localhost:8765/basics.html")!))
                try? await Task.sleep(for: .seconds(2))
                persistent = view.title ?? "no title"
            }
            try? await Task.sleep(for: .seconds(1))
            try? await WKWebsiteDataStore.remove(forIdentifier: id)
            return ["routes": routes, "persistentStoreLoads": persistent, "moves": [
                "gmail → accounts": go(accounts, mail, false), "default → accounts": go(accounts, company, false, nil),
                "gmail → other site (link)": go(company, mail, true), "gmail → other site (redirect)": go(company, mail, false),
                "accounts → company login": go(company, accounts, false), "company login → accounts": go(accounts, company, false),
                "company login → link": go(company, company, true)]]
        }
        let plain = "http://localhost:8765/", boxed = "http://127.0.0.1:8765/"
        var steps: [String] = []
        let tab = state.newTab(url: URL(string: plain + "basics.html")!)
        func step(_ label: String) async {
            await waitForLoad(tab)
            let cookie = (try? await tab.webView?.evaluateJavaScript("document.cookie")) as? String ?? "?"
            steps.append("\(label): \(tab.webView?.url?.absoluteString ?? "nil") in=\(name(tab.container)) back=\(tab.canGoBack) forward=\(tab.canGoForward) trail=\(tab.trail.back.count)/\(tab.trail.forward.count) cookie=\(cookie)")
        }
        func run(_ script: String) async { _ = try? await tab.webView?.evaluateJavaScript(script + "; 0") }
        await step("start")
        await run("document.cookie = 'who=plain'")
        await run("location.href = '\(plain)find.html'")
        await step("second plain page")
        await run("location.href = '\(boxed)basics.html'")
        await step("into container")
        await run("document.cookie = 'who=boxed'")
        await run("location.href = '\(boxed)find.html'")
        await step("second boxed page")
        tab.goBack(); await step("back")
        tab.goBack(); await step("back out")
        tab.goBack(); await step("back to start")
        tab.goForward(); await step("forward")
        tab.goForward(); await step("forward into container")
        tab.goForward(); await step("forward again")
        await run("location.href = '\(plain)media.html'")
        await step("out to a new page")
        tab.goBack(); await step("back into container")
        // Saved and restored, as at the next launch.
        let saved = Tab(restoring: tab.url!, title: tab.title, history: tab.historyData, favicon: nil, container: tab.container, trail: tab.trail)
        state.restore(saved)
        state.activate(saved)
        await waitForLoad(saved)
        steps.append("restored: \(saved.webView?.url?.absoluteString ?? "nil") in=\(name(saved.container)) back=\(saved.canGoBack) forward=\(saved.canGoForward)")
        saved.goBack(); await waitForLoad(saved)
        saved.goBack(); await waitForLoad(saved)
        steps.append("restored, back twice: \(saved.webView?.url?.absoluteString ?? "nil") in=\(name(saved.container)) shown=\(saved.webView?.window != nil)")
        tab.goBack(); await step("back again")
        tab.goBack(); await step("back out again")
        await run("location.href = '\(plain)call.html'")
        await step("new page drops forward")
        // A page opened by script starts with its opener, then goes where it belongs.
        let before = Set(state.tabs.map(\.id))
        await run("window.open('\(boxed)basics.html')")
        try? await Task.sleep(for: .seconds(3))
        let popup = state.tabs.first { !before.contains($0.id) }
        steps.append("popup: \(popup?.webView?.url?.absoluteString ?? "nil") in=\(name(popup?.container))")
        let leaked = await Browser.shared.dataStore.httpCookieStore.allCookies().filter { $0.domain == "127.0.0.1" && $0.value == "boxed" }.count
        return ["steps": steps, "boxedCookiesInDefaultStore": leaked]
    }

    /// Private windows keep apart from the regular one and from each other, and leave nothing behind.
    /// Needs the test server (TestPages/server.py). Every entry should be true.
    private static func checkPrivate(in regular: BrowserWindowController) async -> [String: Any] {
        let page = URL(string: "http://localhost:8765/basics.html")!
        var result: [String: Any] = [:]
        func js(_ tab: Tab, _ script: String) async -> String {
            do { return try await tab.webView?.callAsyncJavaScript(script, contentWorld: .page).map { "\($0)" } ?? "nil" } catch { return "threw: \(error)" }
        }
        let read = "return document.cookie + '|' + (localStorage.getItem('skollPrivateTest') || '')"
        func write(_ value: String) -> String {
            "document.cookie = 'skollPrivateTest=\(value); max-age=600'; localStorage.setItem('skollPrivateTest', '\(value)'); return 'ok'"
        }
        let tab = regular.state.newTab(url: page)
        await waitForLoad(tab)
        _ = await js(tab, write("regular"))
        try? await Task.sleep(for: .seconds(2))

        // Blockers may leave localhost alone, so ads are tried on a real site.
        let site = URL(string: "https://example.com/")!
        let regularSite = regular.state.newTab(url: site)
        await waitForLoad(regularSite)
        try? await Task.sleep(for: .seconds(2))
        func visits() -> [String: Int] { History.shared.sites.mapValues(\.visits) }
        let visitsBefore = visits()
        let defaults = (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]) as NSDictionary
        let first = Browser.shared.openWindow(isPrivate: true), second = Browser.shared.openWindow(isPrivate: true)
        let a = first.state.newTab(url: page), b = second.state.newTab(url: page)
        await waitForLoad(a)
        await waitForLoad(b)
        let fresh = await js(a, read)
        result["starts empty"] = !fresh.contains("skollPrivateTest") && !fresh.contains("regular")
        _ = await js(a, write("private"))
        let own = await js(a, read), other = await js(b, read), main = await js(tab, read)
        result["keeps its own data"] = own.contains("skollPrivateTest=private") && own.hasSuffix("|private")
        result["second private window doesn't see it"] = !other.contains("private") && !other.contains("regular")
        result["regular window doesn't see it"] = main.contains("skollPrivateTest=regular") && main.hasSuffix("|regular")
        // Popups inherit it, and so does going on to another container.
        let before = Set(first.state.tabs.map(\.id))
        _ = try? await a.webView?.evaluateJavaScript("window.open('/find.html'); 0")
        try? await Task.sleep(for: .seconds(3))
        let popup = first.state.tabs.first { !before.contains($0.id) }
        result["popup stays private"] = popup?.webView?.configuration.websiteDataStore === a.webView?.configuration.websiteDataStore
        let container = first.state.privateSession?.store(for: Containers.googlePresets[0].id)
        result["containers in memory"] = container?.isPersistent == false && container !== a.webView?.configuration.websiteDataStore
        result["store in memory"] = a.webView?.configuration.websiteDataStore.isPersistent == false
            && first.newTabView.configuration.websiteDataStore.isPersistent == false

        let refused = (try? await first.newTabView.callAsyncJavaScript("""
            try { await window.webkit.messageHandlers.skoll.postMessage(JSON.stringify({cmd: 'history.get'})); return 'ANSWERED'; } catch (e) { return 'refused'; }
        """, contentWorld: .page)) as? String
        result["New Tab page can't read history"] = refused == "refused"
        let heading = (try? await first.newTabView.evaluateJavaScript("document.querySelector('h1')?.textContent")) as? String
        result["New Tab page says private"] = heading == "Private window"
        result["notifications refused"] = await js(a, "return await Notification.requestPermission()") == "denied"
        result["extensions with access"] = Extensions.shared.contexts.filter(\.value.hasAccessToPrivateData).keys.sorted()
        let privateSite = first.state.newTab(url: site)
        await waitForLoad(privateSite)
        result["ad request (regular / private)"] = [await js(regularSite, adProbe), await js(privateSite, adProbe)]
        await snapshot(first.newTabView, "private-newtab")

        let windows = Session.snapshot(of: Browser.shared.windowControllers).windows.count
        result["not in the session"] = windows == Browser.shared.windowControllers.count { !$0.state.isPrivate }
        result["no history"] = visits() == visitsBefore
        let now = (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]) as NSDictionary
        let changed = Set(now.allKeys.compactMap { $0 as? String }).filter { !((now[$0] as AnyObject).isEqual(defaults[$0])) }
        result["settings changed"] = changed.sorted()

        // A website can't reach Skoll's pages; the menu opens them in the regular window.
        let count = Browser.shared.windowControllers.count
        _ = try? await a.webView?.evaluateJavaScript("location.href = 'skoll://safety/'; 0")
        try? await Task.sleep(for: .seconds(1))
        result["website can't open Skoll's pages"] = a.webView?.url == page && Browser.shared.windowControllers.count == count
            && !Browser.shared.windowControllers.contains { $0.state.tabs.contains { $0.internalPage == .safety } }
        first.state.show(.bookmarks)
        result["Skoll's pages open in the regular window"] = regular.state.activeTab?.internalPage == .bookmarks
            && !first.state.tabs.contains { $0.isSkollPage }

        weak let session = first.state.privateSession
        let store = a.webView!.configuration.websiteDataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        result["had data while open"] = await !store.dataRecords(ofTypes: types).isEmpty
        first.close()
        try? await Task.sleep(for: .seconds(2))
        result["nothing left after closing"] = await store.dataRecords(ofTypes: types).isEmpty && (session?.allStores.isEmpty ?? true)
        result["other windows stay"] = Browser.shared.windowControllers.contains { $0 === second } && Browser.shared.windowControllers.contains { $0 === regular }
        let cookies = await Browser.shared.dataStore.httpCookieStore.allCookies().filter { $0.name == "skollPrivateTest" }
        result["regular cookies untouched"] = cookies.map(\.value) == ["regular"]
        _ = await js(tab, "document.cookie = 'skollPrivateTest=; max-age=0'; localStorage.removeItem('skollPrivateTest'); return 0")
        if ProcessInfo.processInfo.environment["SKOLL_PRIVATE_SELFTEST"] != "keep" { second.close() } else { second.state.showNewTab() }
        return result
    }

    /// Which trackers a page can reach. Not scripts a blocker may answer with a harmless stand-in.
    private static let adProbe = """
        const urls = ['https://www.google-analytics.com/g/collect', 'https://static.hotjar.com/c/hotjar-1.js', 'https://connect.facebook.net/en_US/fbevents.js',
                      'https://securepubads.g.doubleclick.net/gampad/ads'];
        const results = await Promise.all(urls.map((url) => fetch(url + '?skoll=' + Date.now(), { mode: 'no-cors' }).then(() => 'reached', () => 'blocked')));
        return results.join(' ');
        """

    /// Light ↔ dark changes the background of every window: two showing a website, the last one in
    /// front, and one on the New Tab page. For this run only; the picked mode isn't saved.
    private static func checkAppearance(in controller: BrowserWindowController) async -> [String: Any] {
        let site = URL(string: "https://example.com/")!
        controller.state.newTab(url: site)
        let windows = [controller, Browser.shared.openWindow(), Browser.shared.openWindow(urls: [site])]
        try? await Task.sleep(for: .seconds(4))
        func matches(_ window: BrowserWindowController, dark: Bool) -> Bool {
            let wanted = Backgrounds.shared.current(dark: dark), shown = window.backdropContents
            if let rgb = wanted["color"] as? [Double] {
                return shown.color == NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1).cgColor
            }
            guard let url = wanted["url"] as? String else { return shown.image == nil && shown.color == nil }
            let data = Backgrounds.shared.image(url.replacingOccurrences(of: "/_background/", with: ""))
            return shown.image != nil && shown.image?.tiffRepresentation == data.flatMap(NSImage.init(data:))?.tiffRepresentation
        }
        var result: [String: Any] = ["background": Backgrounds.shared.provider.rawValue]
        let before = NSApp.appearance
        for (step, dark) in [false, true, false, true].enumerated() {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            // Long enough for a New Tab page that catches up late to have had its say too.
            try? await Task.sleep(for: .seconds(4))
            result["\(step) \(dark ? "dark" : "light")"] = windows.map { matches($0, dark: dark) }
        }
        NSApp.appearance = before
        return result
    }

    /// The title bar must stay over the sidebar: over the page, dragging there would move the window
    /// instead of selecting text. Checked after each thing that makes AppKit lay it out again.
    private static func checkTitlebar(in controller: BrowserWindowController) async -> [String: Any] {
        guard let window = controller.window, let close = window.standardWindowButton(.closeButton),
              let container = close.superview?.superview, let frameView = window.contentView?.superview else { return ["error": "no title bar"] }
        controller.state.newTab(url: URL(string: "https://example.com/")!)
        try? await Task.sleep(for: .seconds(3))
        func measure() -> String {
            let size = window.frame.size
            // What a click lands on near the top of the page.
            let hit = frameView.hitTest(NSPoint(x: size.width * 0.6, y: size.height - 24))
            return "titlebar \(container.frame), closeButton \(close.frame.origin), hit \(hit.map { "\(type(of: $0)) movesWindow=\($0.mouseDownCanMoveWindow)" } ?? "nil")"
        }
        var result: [String: Any] = ["0 start": measure()]
        controller.state.activeTab?.title = "Another title"
        try? await Task.sleep(for: .milliseconds(30))
        result["1 title changed, at once"] = measure()
        try? await Task.sleep(for: .seconds(1))
        result["2 title changed, settled"] = measure()
        window.title = "Set directly"
        result["3 title set, same turn"] = measure()
        try? await Task.sleep(for: .seconds(1))
        result["4 title set, settled"] = measure()
        return result
    }

    /// Closing a tab and undoing it (⌘Z) brings it back at the same place, with the same address.
    private static func checkUndoClose(in controller: BrowserWindowController) async -> [String: Any] {
        let state = controller.state
        guard let url = URL(string: "https://example.org/"), let undo = controller.window?.undoManager else { return ["error": "no window"] }
        let tab = state.newTab(url: url)
        try? await Task.sleep(for: .seconds(3))
        let index = state.tabs.firstIndex { $0 === tab } ?? -1
        let count = state.tabs.count
        state.close(tab)
        let canUndo = undo.canUndo, name = undo.undoActionName
        undo.undo()
        try? await Task.sleep(for: .seconds(2))
        let back = state.tabs.indices.contains(index) ? state.tabs[index] : nil
        return ["undoName": name, "canUndo": canUndo, "countRestored": state.tabs.count == count,
                "sameIndex": back?.url?.host() == "example.org", "isActive": back?.id == state.activeTabID,
                "loadedURL": back?.webView?.url?.absoluteString ?? "nil"]
    }

    /// Skoll's own pages: each loads and renders through the bridge, icons and symbols are served,
    /// and a web page can neither call the bridge nor navigate to skoll://.
    private static func checkPages(in controller: BrowserWindowController) async -> [String: Any] {
        let state = controller.state
        let probe = """
            const n = (s) => document.querySelectorAll(s).length;
            await new Promise((r) => setTimeout(r, 2500));
            const status = (u) => fetch(u).then((r) => `${r.status} ${r.headers.get('content-type')}`).catch((e) => `error ${e}`);
            return JSON.stringify({
              title: document.title,
              rendered: { tiles: n('.tile'), widgets: n('.widget'), chips: n('.chip'), rows: n('.row'), visits: n('.visit'),
                          choices: n('.choice'), vault: n('.x-row'), cards: n('.card'), folders: n('.folder') },
              icon: await status('/_icon/github.com'), symbol: await status('/_symbol/book.png'), theme: await status('/_theme.css'),
              text: document.body.innerText.replace(/\\s+/g, ' ').slice(0, 160),
            });
        """
        var result: [String: Any] = [:]
        state.newTab(editing: true)
        try? await Task.sleep(for: .seconds(2))
        result["newtab"] = (try? await controller.newTabView.callAsyncJavaScript(probe, contentWorld: .page)) as? String ?? "eval failed"
        await snapshot(controller.newTabView, "newtab")
        // The New Tab page lets its background through, also after a page opened from it (that tab
        // shows its own copy of the New Tab page first) and back on a new tab.
        var fill = ["newtab": controller.panelDrawsFill]
        state.show(.safety); try? await Task.sleep(for: .seconds(2)); fill["safety"] = controller.panelDrawsFill
        state.newTab(); try? await Task.sleep(for: .seconds(2)); fill["backOnNewTab"] = controller.panelDrawsFill
        result["panelDrawsFill"] = fill
        for page in [InternalPage.bookmarks, .history, .safety] {
            state.show(page)
            guard let tab = state.activeTab else { continue }
            await waitForLoad(tab)
            result[page.rawValue] = (try? await tab.webView?.callAsyncJavaScript(probe, contentWorld: .page)) as? String ?? "eval failed"
            if let webView = tab.webView { await snapshot(webView, page.rawValue) }
        }
        // Safety shows only what's selected: each selection, by its address.
        for fragment in ["passwords", "blockers", "security", "data"] {
            state.show(.safety, fragment: fragment)
            guard let tab = state.activeTab, let webView = tab.webView else { continue }
            try? await Task.sleep(for: .seconds(2))
            result["safety#\(fragment)"] = (try? await webView.callAsyncJavaScript(
                "return document.querySelector('.choice.selected .name')?.textContent + ' | ' + document.querySelector('#app').className",
                contentWorld: .page)) as? String ?? "eval failed"
            await snapshot(webView, "safety-\(fragment)")
        }

        // Skoll's pages are one of a kind: asking again (new tab, typed, from a blank tab) switches to it.
        let tabCount = state.tabs.count
        state.newTab(url: InternalPage.bookmarks.url)
        let typed = state.newTab(editing: true)
        typed.load(InternalPage.bookmarks.url)
        let spare = state.newTab(editing: true)
        state.open(InternalPage.bookmarks.url, in: spare)
        try? await Task.sleep(for: .seconds(0.5))
        result["singlePages"] = [
            "bookmarkTabs": state.tabs.filter { $0.internalPage == .bookmarks }.count,
            "activeIsBookmarks": state.activeTab?.internalPage == .bookmarks,
            "tabsAdded": state.tabs.count - tabCount,
        ]

        // The window's one New Tab page: what's picked there opens in a tab of its own, and Back from
        // that tab's first page brings the New Tab page back (closing the tab) instead of a copy.
        if let history = state.tabs.first(where: { $0.internalPage == .history }) { state.close(history) }
        let entry = state.newTab(editing: true)
        let tabsBefore = state.tabs.count
        try? await Task.sleep(for: .seconds(1))
        state.open(InternalPage.history.url, in: entry)
        let opened = state.activeTab
        if let opened { await waitForLoad(opened) }
        result["newTab"] = [
            "isEntry": entry === state.newTabEntry,
            "openedOwnTab": opened !== entry && state.tabs.count == tabsBefore + 1,
            "backList": opened?.webView?.backForwardList.backList.map(\.url.absoluteString) ?? [],
        ] as [String: Any]
        opened?.goBack()
        try? await Task.sleep(for: .seconds(1.5))
        result["afterBack"] = [
            "activeIsEntry": state.activeTab === state.newTabEntry,
            "editing": state.editingTabID == state.newTabEntry.id,
            "tabClosed": state.tabs.count == tabsBefore,
        ]
        state.cancelEditing(closeIfBlank: false)
        result["afterDefocus"] = ["activeIsEntry": state.activeTab === state.newTabEntry, "editing": state.editingTabID != nil]
        // A web page must be refused by the bridge, and kept away from skoll://.
        let web = state.newTab(url: URL(string: "https://example.com/")!)
        await waitForLoad(web)
        result["webBridge"] = (try? await web.webView?.callAsyncJavaScript("""
            try { await window.webkit.messageHandlers.skoll.postMessage(JSON.stringify({cmd: 'bookmarks.get'})); return 'ANSWERED'; }
            catch (e) { return 'refused: ' + e; }
        """, contentWorld: .page)) as? String ?? "eval failed"
        _ = try? await web.webView?.callAsyncJavaScript("location.href = 'skoll://passwords/'", contentWorld: .page)
        try? await Task.sleep(for: .seconds(1.5))
        result["webNavigation"] = web.webView?.url?.absoluteString ?? "nil"
        // New Tab background: wait for the gradients to be drawn, then see what light and dark mode get.
        let drawingStarted = ContinuousClock.now
        while ContinuousClock.now - drawingStarted < .seconds(90), Backgrounds.shared.current(dark: false)["pending"] as? Bool == true {
            try? await Task.sleep(for: .seconds(2))
        }
        result["backgroundLight"] = Backgrounds.shared.current(dark: false).mapValues { "\($0)" }
        result["backgroundDark"] = Backgrounds.shared.current(dark: true).mapValues { "\($0)" }
        state.showNewTab(editing: false)
        try? await Task.sleep(for: .seconds(6))
        await snapshot(controller.newTabView, "newtab-background")

        result["bookmarkCount"] = Bookmarks.shared.items.count
        result["historySites"] = History.shared.sites.count
        return result
    }

    /// Records uncaught errors, rejections and console.error in window.__skollErrors, from the first line of every frame.
    static func installErrorLog(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: """
            (() => {
              const log = window.__skollErrors = [];
              const add = (kind, value) => { if (log.length < 200) log.push(kind + ': ' + String(value && (value.stack || value.message) || value).slice(0, 400)); };
              addEventListener('error', e => add('error', e.error || e.message + ' @ ' + e.filename + ':' + e.lineno));
              addEventListener('unhandledrejection', e => add('rejection', e.reason));
              const original = console.error;
              console.error = function (...args) { add('console', args.map(String).join(' ')); return original.apply(this, args); };
            })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
    }

    /// With SKOLL_PAGES_SNAPSHOTS=<folder>: a PNG of what the page shows.
    private static func snapshot(_ webView: WKWebView, _ name: String) async {
        guard let folder = ProcessInfo.processInfo.environment["SKOLL_PAGES_SNAPSHOTS"],
              let image = try? await webView.takeSnapshot(configuration: nil),
              let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
    }

    private static func waitForLoad(_ tab: Tab, timeout: Duration = .seconds(20)) async {
        try? await Task.sleep(for: .milliseconds(400))
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if !tab.isLoading { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        try? await Task.sleep(for: .milliseconds(600))
    }
}
