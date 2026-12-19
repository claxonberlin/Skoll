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
        // On its own: it loads no pages and waits for nothing.
        if env["SKOLL_LETTERS_SELFTEST"] != nil {
            report["letters"] = checkLetters()
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: output) }
            return
        }
        if let pages = env["SKOLL_VIDEO_SELFTEST"] {
            report["video"] = await checkVideoFullScreen(pages.split(separator: ",").compactMap { URL(string: String($0)) })
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: output) }
            return
        }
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
        if env["SKOLL_FULLSCREEN_SELFTEST"] != nil { report["fullscreen"] = await checkFullScreen(in: controller) }
        if let sites = env["SKOLL_MEDIA_SELFTEST"] { report["media"] = await checkMediaStops(in: controller, sites: sites.split(separator: ",").compactMap { URL(string: String($0)) }.filter { $0.scheme != nil }) }
        if env["SKOLL_EXTENSIONS_SELFTEST"] != nil { report["extensionsMenu"] = await checkExtensionsMenu() }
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

    /// The Extensions menu and Settings page: their entries, an extension's window, and turning each one
    /// on and off (without the question, which would wait for an answer).
    private static func checkExtensionsMenu() async -> [String: Any] {
        let installed = InstalledExtensions.shared
        var result: [String: Any] = ["menu bar": NSApp.mainMenu?.items.map(\.title) ?? []]
        guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == "Extensions" })?.submenu else { return result }
        func titles() -> [String] {
            menu.delegate?.menuNeedsUpdate?(menu)
            return menu.items.map { $0.isSeparatorItem ? "-" : $0.title + ($0.submenu.map { " > \($0.items.map(\.title))" } ?? "") }
        }
        func until(_ done: () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(8)
            while !done(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        }
        result["menu"] = titles()
        let startedOn = installed.running
        result["on at launch"] = startedOn.sorted()
        for entry in installed.entries {
            var report: [String: Any] = ["question": entry.accessExplanation, "access": entry.access]
            report["turned on"] = await installed.turnOn(entry.id)
            report["menu while on"] = titles()
            func panels() -> [NSWindow] { NSApp.windows.filter { $0 is NSPanel && $0.title == entry.name && $0.isVisible } }
            if let item = menu.items.first(where: { $0.title == entry.name }), let action = item.action {
                NSApp.sendAction(action, to: item.target, from: item)
                await until { (panels().first?.contentView as? WKWebView)?.isLoading == false && panels().first?.contentView?.frame.width != 380 }
                NSApp.sendAction(action, to: item.target, from: item)
                report["windows after two clicks"] = panels().count
                if let view = panels().first?.contentView as? WKWebView {
                    // Late content included: until the text has been the same for a second.
                    _ = try? await view.callAsyncJavaScript("""
                        let last = null, since = Date.now();
                        const end = since + 8000;
                        while (Date.now() < end && Date.now() - since < 1000) {
                          const text = document.body.innerText;
                          if (text !== last) { last = text; since = Date.now(); }
                          await new Promise((r) => setTimeout(r, 50));
                        }
                        """, contentWorld: .page)
                    report["overflow"] = (try? await view.callAsyncJavaScript(
                        "const r = document.scrollingElement; return [r.scrollWidth - innerWidth, r.scrollHeight - innerHeight].join()",
                        contentWorld: .page)) as? String ?? "eval failed"
                    report["window"] = "\(view.url?.absoluteString ?? "nil") \(view.frame.size)"
                    await snapshot(view, "extension-\(entry.id)")
                }
            }
            installed.turnOff(entry.id)
            report["windows after turning off"] = panels().count
            report["loaded after turning off"] = Extensions.shared.contexts[entry.id] != nil
            report["menu while off"] = titles()
            if startedOn.contains(entry.id) { report["turned on again"] = await installed.turnOn(entry.id) }
            result[entry.id] = report
        }
        // The Settings page, through the menu's own item.
        if let item = menu.items.first, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        func settings() -> NSWindow? { NSApp.windows.first { $0.toolbar?.identifier == "SkollSettings" && $0.isVisible } }
        await until { settings()?.contentView?.alphaValue == 1 }
        result["settings"] = settings().map { "\($0.title) \($0.frame.size)" } ?? "not shown"
        if let folder = ProcessInfo.processInfo.environment["SKOLL_PAGES_SNAPSHOTS"], let view = settings()?.contentView,
           let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appending(path: "settings-extensions.png"))
        }
        return result
    }

    /// The letters of tabs of one site in a narrow sidebar. Every entry should be true. The tabs are
    /// added as from a saved session, so nothing loads.
    private static func checkLetters() -> [String: Bool] {
        let window = Browser.shared.openWindow(), state = window.state
        var result: [String: Bool] = [:]
        func add(_ address: String, to state: WindowState) -> Tab {
            let tab = Tab(restoring: URL(string: address)!, title: address, history: nil, favicon: nil)
            state.restore(tab)
            return tab
        }
        func label(_ tab: Tab) -> String { state.siteLabel(for: tab) ?? "nil" }
        let a = add("https://letters.example/a", to: state)
        result["alone: no letter"] = label(a) == "Letters"
        let b = add("https://letters.example/b", to: state), other = add("https://other.example/", to: state)
        result["A and B"] = [a, b, other].map(label) == ["Letters A", "Letters B", "Other"]
        let c = add("https://letters.example/c", to: state)
        state.tabs.reverse()
        result["kept when moved"] = [a, b, c].map(label) == ["Letters A", "Letters B", "Letters C"]
        state.close(b)
        result["kept when B closes"] = [a, c].map(label) == ["Letters A", "Letters C"]
        let d = add("https://letters.example/d", to: state)
        result["new tab takes B"] = [a, c, d].map(label) == ["Letters A", "Letters C", "Letters B"]
        a.url = URL(string: "https://letters.example/another-page")
        result["kept on the same site"] = label(a) == "Letters A"
        a.url = URL(string: "https://other.example/2")
        result["another site: first free there"] = [other, a].map(label) == ["Other A", "Other B"]
        let e = add("https://letters.example/e", to: state)
        result["A free again"] = [c, d, e].map(label) == ["Letters C", "Letters B", "Letters A"]
        // Saved and restored, as after a restart.
        let before = state.tabs.map(label)
        if let saved = Session.snapshot(of: [window]).windows.first, let data = try? JSONEncoder().encode(saved),
           let snapshot = try? JSONDecoder().decode(Session.WindowSnapshot.self, from: data) {
            let copy = Browser.shared.openWindow()
            Session.restore(Session.WindowSnapshot(frame: nil, activeIndex: nil, tabs: snapshot.tabs), into: copy)
            result["kept after a restart"] = copy.state.tabs.map { copy.state.siteLabel(for: $0) ?? "nil" } == before
        }
        state.close(d)
        state.close(c)
        result["last one left: no letter"] = label(e) == "Letters"
        result["still A next to a new one"] = label(add("https://letters.example/f", to: state)) == "Letters B" && label(e) == "Letters A"
        return result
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
                            "https://www.google.com/accounts/SetSID", "https://google.github.io/", "https://notgoogle.com/", "https://example.com/",
                            "https://www.facebook.com/me", "https://www.messenger.com/", "https://www.threads.com/@a", "https://www.instagram.com/a/",
                            "https://web.whatsapp.com/", "https://www.meta.ai/", "https://accountscenter.instagram.com/",
                            "https://www.facebook.com/v19.0/dialog/oauth?client_id=1", "https://www.facebook.com/login.php?next=https%3A%2F%2Fwww.facebook.com%2Fv19.0%2Fdialog%2Foauth",
                            "https://www.facebook.com/login.php?next=https%3A%2F%2Fwww.facebook.com%2Fme", "https://www.facebook.com/login/"] {
                routes[address] = Containers.match(URL(string: address)!)?.name ?? "-"
            }
            let gmail = Containers.googlePresets[0].id, mail = URL(string: "https://mail.google.com/")!, accounts = URL(string: "https://accounts.google.com/")!
            let company = URL(string: "https://login.company.example/")!
            func go(_ to: URL, _ from: URL?, _ explicit: Bool, _ current: UUID? = gmail) -> String {
                name(Containers.destination(for: to, current: current, from: from, explicit: explicit))
            }
            let instagram = Containers.metaPresets[1].id, insta = URL(string: "https://www.instagram.com/")!
            let dialog = URL(string: "https://www.facebook.com/v19.0/dialog/oauth?client_id=1")!, step = URL(string: "https://www.facebook.com/two_step_verification/")!
            let metaMoves = [
                "site → Facebook login": go(dialog, company, false, nil), "login → next step": go(step, dialog, false, nil),
                "next step → another": go(URL(string: "https://www.facebook.com/privacy/consent/")!, step, false, nil),
                "login → site": go(company, step, false, nil), "site → facebook.com link": go(step, company, true, nil),
                "typed facebook.com": go(step, nil, true, nil), "instagram → Facebook login": go(dialog, insta, false, instagram),
                "instagram's login → next step": go(step, dialog, false, instagram), "instagram's login → instagram": go(insta, step, false, instagram),
                "instagram → facebook.com link": go(step, insta, true, instagram), "instagram → other site": go(company, insta, true, instagram),
            ]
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
            return ["routes": routes, "metaMoves": metaMoves, "persistentStoreLoads": persistent, "moves": [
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
        await waitForLoad(controller.state.newTab(url: URL(string: "https://example.com/")!))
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
        result["drags"] = await checkDrags(in: controller)
        return result
    }

    /// Drags in a text field at the very top of a page and in the sidebar, in the key window and in
    /// one behind it: what AppKit wanted to move the window by, what it was allowed to, and the text selected.
    private static func checkDrags(in controller: BrowserWindowController) async -> [String: Any] {
        guard let window = controller.window as? BrowserWindow, let webView = controller.state.activeTab?.webView else { return ["error": "no page"] }
        _ = try? await webView.callAsyncJavaScript("""
            const field = document.createElement('input');
            field.id = 'top'; field.value = 'text to select by dragging over it';
            field.style.cssText = 'position: fixed; left: 100px; top: 2px; width: 300px; height: 40px; font: 16px monospace';
            document.body.append(field);
            """, contentWorld: .page)
        let other = Browser.shared.openWindow()
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        func wait(_ condition: () async -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                if await condition() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
        var result: [String: Any] = [:]
        let pageX = webView.convert(NSPoint.zero, to: nil).x + 120
        for isKey in [true, false] {
            for (place, x, top) in [("page 8", pageX, 8.0), ("page 24", pageX, 24), ("page 36", pageX, 36), ("sidebar 24", 90, 24)] {
                NSApp.activate()
                let front = isKey ? window : other.window
                front?.makeKeyAndOrderFront(nil)
                let ready = await wait { front?.isKeyWindow == true }
                _ = try? await webView.evaluateJavaScript("document.getElementById('top').setSelectionRange(0, 0); document.getElementById('top').blur(); 0")
                window.dragLog = []
                var finished = false
                let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { finished = true; return $0 }
                let start = NSPoint(x: x, y: window.frame.height - top)
                NSApp.postEvent(event(.leftMouseDown, start), atStart: false)
                for step in 1...6 { NSApp.postEvent(event(.leftMouseDragged, NSPoint(x: start.x + Double(step) * 15, y: start.y)), atStart: false) }
                NSApp.postEvent(event(.leftMouseUp, NSPoint(x: start.x + 90, y: start.y)), atStart: false)
                let arrived = await wait { finished }
                if let monitor { NSEvent.removeMonitor(monitor) }
                func selected() async -> Int {
                    (try? await webView.evaluateJavaScript("document.getElementById('top').selectionEnd - document.getElementById('top').selectionStart")) as? Int ?? -1
                }
                if isKey, place.hasPrefix("page") { _ = await wait { await selected() > 0 } }
                result["\(isKey ? "key" : "behind") \(place)"] = "ready=\(ready) arrived=\(arrived) drags=\(window.dragLog ?? []) selected=\(await selected())"
            }
        }
        window.dragLog = nil
        // Pointer over the top of the page and away again: movable follows, the title bar stays put.
        let bar = window.standardWindowButton(.closeButton)?.superview?.superview
        for isOver in [true, false] {
            let crossing = NSEvent.enterExitEvent(with: isOver ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
            if isOver { window.pageArea?.mouseEntered(with: crossing) } else { window.pageArea?.mouseExited(with: crossing) }
            let movable = window.isMovable
            try? await Task.sleep(for: .milliseconds(100))
            result["pointer \(isOver ? "over" : "off") page top"] = "movable=\(movable) bar=\(bar?.frame ?? .zero) strips=\(window.pageArea?.trackingAreas.map(\.rect) ?? [])"
        }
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

    /// Switching tabs while a page is in full screen: it stays there, and comes back to its own tab.
    /// Takes over the screen for a few seconds.
    private static func checkFullScreen(in controller: BrowserWindowController) async -> [String: Any] {
        let state = controller.state
        var steps: [String] = []
        func until(_ done: () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(10)
            while !done(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        }
        let other = state.newTab(url: URL(string: "https://example.com/")!)
        await waitForLoad(other)
        let tab = state.newTab(url: URL(string: "https://example.org/")!)
        await waitForLoad(tab)
        guard let view = tab.webView else { return ["error": "no web view"] }
        func note(_ name: String) {
            let place = view.window == nil ? "none" : view.window === controller.window ? "browser" : "full screen"
            steps.append("\(name): window=\(place) state=\(view.fullscreenState.rawValue) hidden=\(view.isHiddenOrHasHiddenAncestor) "
                + "size=\(Int(view.frame.width))x\(Int(view.frame.height)) hosts=\(controller.webHostCount)")
        }
        func enter() async {
            _ = try? await view.callAsyncJavaScript("await document.documentElement.requestFullscreen()", contentWorld: .page)
            await until { view.fullscreenState == .inFullscreen }
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(700)) }
        note("start")
        await enter(); note("entered")
        state.activeTabID = other.id
        await settle(); note("other tab")
        state.activeTabID = tab.id
        await settle(); note("back to tab")
        state.activeTabID = other.id
        await settle()
        _ = try? await view.callAsyncJavaScript("await document.exitFullscreen()", contentWorld: .page)
        await until { view.fullscreenState == .notInFullscreen && view.window == nil }
        note("left behind another tab")
        steps.append("other tab shown: \(other.webView?.window === controller.window)")
        state.activeTabID = tab.id
        await settle(); note("shown again")
        await enter(); note("entered again")
        _ = try? await view.callAsyncJavaScript("await document.exitFullscreen()", contentWorld: .page)
        await until { view.fullscreenState == .notInFullscreen && view.window === controller.window }
        await settle(); note("left in its own tab")
        await enter()
        func fullScreenWindows() -> Int { NSApp.windows.count { $0 !== controller.window && $0.isVisible && $0.styleMask.contains(.fullScreen) } }
        let open = fullScreenWindows()
        state.close(tab)
        await until { fullScreenWindows() == 0 }
        steps.append("closed in full screen: windows \(open) -> \(fullScreenWindows()) hosts=\(controller.webHostCount)")
        return ["steps": steps]
    }

    /// The media row follows sound that stops, however the page does it. Needs the test server.
    /// `sites`: real pages whose first video is played, paused and scrolled away from as well.
    private static func checkMediaStops(in controller: BrowserWindowController, sites: [URL]) async -> [String: Any] {
        let state = controller.state
        var result: [String: Any] = [:]
        func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(seconds)
            while !done(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            return done()
        }
        func run(_ script: String, in tab: Tab) async -> String {
            do { return try await tab.webView?.callAsyncJavaScript(script, contentWorld: .page).map { "\($0)" } ?? "none" } catch { return "threw: \(error)" }
        }
        let make = "const a = window.a = document.createElement('audio'); a.src = tone(60, 330); a.volume = 0.05;"
        let shadow = "const h = document.createElement('div'); document.body.append(h); const root = h.attachShadow({ mode: 'open' });"
        func frame(_ host: String) -> String {
            "const f = window.f = document.createElement('iframe'); f.allow = 'autoplay'; f.src = 'http://\(host):8765/media.html'; const loaded = new Promise((r) => f.onload = r); document.body.append(f); await loaded; const answer = new Promise((r) => addEventListener('message', (e) => r(e.data), { once: true })); f.contentWindow.postMessage('play', '*'); const said = await answer; if (said !== 'playing') return said;"
        }
        let cases: [(String, start: String, stop: String)] = [
            ("in the page, paused", "\(make) document.body.append(a); await a.play();", "a.pause()"),
            ("in the page, removed", "\(make) document.body.append(a); await a.play();", "a.remove()"),
            ("in the page, reset", "\(make) document.body.append(a); await a.play();", "a.removeAttribute('src'); a.load()"),
            ("not in the page, reset", "\(make) await a.play();", "a.removeAttribute('src'); a.load()"),
            ("in a component, paused", "\(make) \(shadow) root.append(a); await a.play();", "a.pause()"),
            ("in a component, removed", "\(make) \(shadow) root.append(a); await a.play();", "a.getRootNode().host.remove()"),
            ("moved into a component, paused", "\(make) document.body.append(a); await a.play(); \(shadow) root.append(a); await a.play();", "a.pause()"),
            ("in a component, unmuted later", "\(make) \(shadow) a.muted = true; a.autoplay = true; root.append(a); await new Promise((r) => a.addEventListener('playing', r)); a.dispatchEvent(new MouseEvent('click', { bubbles: true, composed: true })); a.muted = false;", "a.pause()"),
            ("in a frame, removed", frame("localhost"), "window.f.remove()"),
            ("in another site's frame, removed", frame("127.0.0.1"), "window.f.remove()"),
        ]
        for (name, start, stop) in cases {
            let tab = state.newTab(url: URL(string: "http://localhost:8765/media.html")!)
            await waitForLoad(tab)
            let started = await run(start + " return 'ok'", in: tab)
            let shown = await until(5) { tab.media?.isPlaying == true }
            let stopped = await run(stop + "; return 'ok'", in: tab)
            let followed = await until(2) { tab.media?.isPlaying != true }
            result[name] = "\(shown && followed ? "PASS" : "FAIL") row=\(shown) stopped=\(followed)" + (started == "ok" && stopped == "ok" ? "" : " \(started) \(stopped)")
            state.close(tab)
        }
        for site in sites {
            let tab = state.newTab(url: site)
            await waitForLoad(tab)
            try? await Task.sleep(for: .seconds(3))
            var steps: [String] = []
            func note(_ step: String) async {
                let page = await run("""
                    const v = window.__v; if (!v) return 'no video';
                    return JSON.stringify({ paused: v.paused, muted: v.muted, time: +v.currentTime.toFixed(1), connected: v.isConnected, src: v.currentSrc.slice(0, 40), all: window.__videos().map((x) => (x === v ? '*' : '') + (x.paused ? 'paused' : 'playing') + (x.muted ? ' muted' : '')) });
                    """, in: tab)
                steps.append("\(step): row=\(tab.media.map { $0.isPlaying ? "playing" : "stopped" } ?? "none") page=\(page)")
            }
            steps.append(await run("""
                window.__videos = () => { const out = []; const walk = (r) => { for (const e of r.querySelectorAll('*')) { if (e instanceof HTMLVideoElement) out.push(e); if (e.shadowRoot) walk(e.shadowRoot); } }; walk(document); return out; };
                for (let i = 0; i < 20 && !window.__videos().length; i++) { scrollBy(0, 600); await new Promise((r) => setTimeout(r, 500)); }
                const v = window.__v = window.__videos()[0]; if (!v) return document.title + ': no video';
                v.scrollIntoView({ block: 'center' }); await new Promise((r) => setTimeout(r, 1500));
                const root = v.getRootNode();
                v.volume = 0.01; v.muted = false; if (v.paused) v.play().catch(() => 0);
                return `${location.href.split('?')[0]} video in ${root.host ? root.host.tagName : 'document'}`;
                """, in: tab))
            _ = await until(8) { tab.media?.isPlaying == true }; await note("playing")
            _ = await run("window.__v.pause(); return 0", in: tab)
            _ = await until(2) { tab.media?.isPlaying != true }; await note("paused")
            _ = await run("window.__v.play().catch(() => 0); return 0", in: tab)
            _ = await until(4) { tab.media?.isPlaying == true }; await note("again")
            _ = await run("scrollBy(0, 4000); return 0", in: tab)
            _ = await until(4) { tab.media?.isPlaying != true }; await note("scrolled away")
            result[site.absoluteString] = steps
            state.close(tab)
        }
        return result
    }

    /// The media row's full screen button on each page's first video, in a private window (so nothing
    /// is remembered), from a background tab. Takes over the screen for a few seconds a page.
    /// TestPages/player.html has the cases.
    private static func checkVideoFullScreen(_ pages: [URL]) async -> [String: Any] {
        let window = Browser.shared.openWindow(isPrivate: true), state = window.state
        var result: [String: Any] = [:]
        func until(_ seconds: Double = 10, _ done: () async -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(seconds)
            while ContinuousClock.now < deadline {
                if await done() { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }
        for page in pages {
            var entry: [String: Any] = [:]
            NSApp.activate()
            window.window?.makeKeyAndOrderFront(nil)
            guard await until(5, { window.window?.occlusionState.contains(.visible) == true }) else {
                result["stopped"] = "the window isn't visible (covered, or the screen is locked or asleep)"
                break
            }
            let tab = state.newTab(url: page)
            await waitForLoad(tab)
            guard let view = tab.webView else { continue }
            let look = """
                let doc = document;
                const frame = document.querySelector('iframe#player');
                if (frame) { try { doc = frame.contentDocument ?? doc; } catch {} }
                const v = doc.querySelector('video'), f = doc.fullscreenElement, r = v?.getBoundingClientRect();
                return JSON.stringify({ element: f ? f.tagName + '#' + f.id : 'none', paused: v?.paused, time: Math.round(v?.currentTime ?? -1),
                  fills: r ? Math.max(r.width / doc.defaultView.innerWidth, r.height / doc.defaultView.innerHeight).toFixed(2) : '-' });
                """
            func looks() async -> String { (try? await view.callAsyncJavaScript(look, contentWorld: .page)) as? String ?? "failed" }
            _ = try? await view.callAsyncJavaScript("""
                let doc = document;
                const frame = document.querySelector('iframe#player');
                if (frame) doc = frame.contentDocument;
                const v = doc.querySelector('video'); v.muted = false; v.volume = 0.01; v.play(); return 0;
                """, contentWorld: .page)
            if let script = ProcessInfo.processInfo.environment["SKOLL_PROBE_SCRIPT"], page.host() != "localhost" {
                entry["script"] = (try? await view.callAsyncJavaScript(script, contentWorld: .page)) as? String ?? "failed"
            }
            entry["media row"] = await until { tab.media != nil }
            await snapshot(view, "video-before-\(page.fragment ?? page.host() ?? "page")")
            entry["button"] = await until(2) { tab.media?.canFullScreen == true }
            // A site's player may still reload or pause itself at first: go on once it has really played.
            if page.host() != "localhost" {
                entry["settled"] = await until(20) {
                    _ = try? await view.callAsyncJavaScript("const v = document.querySelector('video'); if (v?.paused) v.play(); return 0", contentWorld: .page)
                    return tab.media.map { $0.canFullScreen && $0.isPlaying && $0.time > 3 } ?? false
                }
            }
            entry["before"] = await looks()
            if tab.media?.canFullScreen == true {
                state.showNewTab(editing: false)
                _ = await until { view.window == nil || view.isHiddenOrHasHiddenAncestor }
                // What happens on the way, the site's own calls included.
                _ = try? await view.callAsyncJavaScript("""
                    const log = window.__fsLog = [], start = performance.now();
                    const name = (e) => e ? (e.tagName ?? e.nodeName) + '#' + (e.id ?? '') : 'none';
                    const note = (m) => log.push(Math.round(performance.now() - start) + ' ' + m);
                    for (const type of ['fullscreenchange', 'fullscreenerror'])
                      document.addEventListener(type, (e) => note(type + ' ' + name(e.target) + ' now ' + name(document.fullscreenElement)), true);
                    for (const [proto, names] of [[Document.prototype, ['exitFullscreen', 'webkitExitFullscreen', 'webkitCancelFullScreen']],
                                                  [Element.prototype, ['requestFullscreen', 'webkitRequestFullscreen', 'webkitRequestFullScreen']]])
                      for (const n of names) {
                        const old = proto[n];
                        if (old) proto[n] = function () { note('page calls ' + n + ' on ' + name(this)); return old.apply(this, arguments); };
                      }
                    return 0;
                    """, contentWorld: .page)
                var states = ["\(view.fullscreenState.rawValue)"]
                tab.toggleFullScreen()
                entry["1 entered"] = await until {
                    let now = "\(view.fullscreenState.rawValue)\(view.window == nil ? " no window" : "")\(view.isHiddenOrHasHiddenAncestor ? " hidden" : "")"
                    if states.last != now { states.append(now) }
                    return view.fullscreenState == .inFullscreen && tab.media?.isFullScreen == true
                }
                entry["WebKit states"] = states
                entry["events"] = (try? await view.callAsyncJavaScript("return window.__fsLog.join(' | ')", contentWorld: .page)) as? String ?? "failed"
                entry["refusal"] = (try? await view.callAsyncJavaScript("return window.__skollMedia.refusal", in: tab.mediaFrame, contentWorld: MediaBridge.world)).map { "\($0)" } ?? "none"
                try? await Task.sleep(for: .milliseconds(1200))
                entry["2 in full screen"] = await looks()
                await snapshot(view, "video-\(page.fragment ?? page.host() ?? "page")")
                tab.toggleFullScreen()
                entry["3 left"] = await until { view.fullscreenState == .notInFullscreen && tab.media?.isFullScreen == false && view.window === window.window }
                entry["4 after"] = await looks()
            }
            result[page.absoluteString] = entry
            state.close(tab)
        }
        return result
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
