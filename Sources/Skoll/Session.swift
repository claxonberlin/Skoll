import AppKit
import WebKit

/// Saves open windows and tabs (order, active tab, back/forward history, favicon) and restores
/// them on launch. Restored background tabs stay unloaded until they're first shown.
///
/// Written to ~/Library/Application Support/Skoll/session.json shortly after any tab change,
/// so a crash loses at most a second of changes.
enum Session {
    struct Snapshot: Codable {
        var windows: [WindowSnapshot]
    }

    struct WindowSnapshot: Codable {
        var frame: String?
        var activeIndex: Int?
        var tabs: [TabSnapshot]
    }

    struct TabSnapshot: Codable {
        var url: URL
        var title: String
        /// WKWebView's opaque `interactionState`: back/forward list and scroll position.
        var history: Data?
        var favicon: Data?
        /// Left out for regular tabs (and in sessions saved before pinning existed).
        var pinned: Bool?
    }

    /// Off when windows were opened for testing (SKOLL_URLS / SKOLL_SELFTEST), so a test run never
    /// replaces the user's session.
    static let isEnabled: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["SKOLL_URLS"] == nil && env["SKOLL_SELFTEST"] == nil
    }()

    private static let fileURL: URL = {
        let dir = URL.applicationSupportDirectory.appending(path: "Skoll", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "session.json")
    }()

    private static var pendingSave: Task<Void, Never>?

    // MARK: Restore

    static func load() -> Snapshot? {
        guard isEnabled, let data = try? Data(contentsOf: fileURL) else { return nil }
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.windows.contains(where: { !$0.tabs.isEmpty }) else { return nil }
        return snapshot
    }

    static func restore(_ snapshot: WindowSnapshot, into controller: BrowserWindowController) {
        let state = controller.state
        // The active tab by the saved order: Skoll's pages may move to their own section on the way in.
        var restored: [Tab] = []
        // Older sessions could hold New Tab pages in tabs; the window has its own now.
        for saved in snapshot.tabs where InternalPage(url: saved.url) != .newTab {
            let tab = Tab(restoring: saved.url, title: saved.title, history: saved.history,
                          favicon: saved.favicon.flatMap(NSImage.init(data:)))
            tab.isPinned = saved.pinned ?? false
            state.restore(tab)
            restored.append(tab)
        }
        let index = min(max(snapshot.activeIndex ?? 0, 0), restored.count - 1)
        if restored.indices.contains(index) { state.activate(restored[index]) }
        if let frame = snapshot.frame { controller.window?.setFrame(NSRectFromString(frame), display: false) }
    }

    // MARK: Save

    /// Coalesces bursts of changes (a page load changes the URL, title and history in quick succession).
    static func scheduleSave() {
        guard isEnabled else { return }
        pendingSave?.cancel()
        pendingSave = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    /// Saves synchronously: on quit, and when the last window closes (which also quits).
    static func saveNow(windows: [BrowserWindowController] = Browser.shared.windowControllers) {
        guard isEnabled else { return }
        pendingSave?.cancel()
        let snapshot = Snapshot(windows: windows.map(snapshot(of:)).filter { !$0.tabs.isEmpty })
        // Keep the last session if nothing restorable is open (e.g. only a blank new tab).
        guard !snapshot.windows.isEmpty, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func snapshot(of controller: BrowserWindowController) -> WindowSnapshot {
        let state = controller.state
        let tabs = state.tabs.compactMap { tab -> TabSnapshot? in
            guard let url = tab.webView?.url ?? tab.url else { return nil }
            return TabSnapshot(url: url, title: tab.title, history: tab.historyData, favicon: tab.faviconPNG,
                               pinned: tab.isPinned ? true : nil)
        }
        // Index among the saved tabs (blank tabs aren't saved).
        let saved = state.tabs.filter { ($0.webView?.url ?? $0.url) != nil }
        let active = saved.firstIndex { $0.id == state.activeTabID }
        return WindowSnapshot(frame: controller.window.map { NSStringFromRect($0.frame) },
                              activeIndex: active, tabs: tabs)
    }
}

extension Tab {
    /// A tab from a saved session: shows its title and favicon, loads only when first displayed.
    convenience init(restoring url: URL, title: String, history: Data?, favicon: NSImage?) {
        self.init(url: url)
        self.title = title
        self.favicon = favicon
        self.restoredHistory = history
        self.needsInitialLoad = true
    }

    var historyData: Data? {
        if let webView { return webView.interactionState as? Data }
        return restoredHistory   // never shown this launch: keep what was saved
    }

    var faviconPNG: Data? {
        guard let favicon, let tiff = favicon.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
