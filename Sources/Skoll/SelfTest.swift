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
