import AppKit
import SwiftUI
import WebKit

/// Tabs and selection for one browser window.
@Observable
final class WindowState: NSObject {
    var tabs: [Tab] = []
    var activeTabID: Tab.ID?
    /// The tab whose URL field is open, if any.
    var editingTabID: Tab.ID?
    /// The tab that was active when a blank tab was opened for typing: if that tab closes again
    /// without an address, this one becomes active again (not just its neighbour).
    @ObservationIgnored private var returnTo: (blank: Tab.ID, previous: Tab.ID)?

    @ObservationIgnored weak var controller: BrowserWindowController?

    /// What site icons are drawn in over a Grain Gradient (see `FaviconTint`); nil over other backgrounds.
    var iconInk: NSColor?

    /// The window's one New Tab page. It isn't in `tabs`: the sidebar draws it at the end of the
    /// list (or the top, in Settings), as the New Tab button while in the background and as a tab
    /// with the address field when shown. Going anywhere from it opens a regular tab; it stays, blank.
    let newTabEntry: Tab = {
        let tab = Tab()
        tab.isNewTabEntry = true
        return tab
    }()

    /// What a private window remembers; nil in the others (see `PrivateSession`).
    @ObservationIgnored let privateSession: PrivateSession?
    var isPrivate: Bool { privateSession != nil }

    init(isPrivate: Bool = false) {
        privateSession = isPrivate ? PrivateSession() : nil
        super.init()
        newTabEntry.windowState = self
    }

    var activeTab: Tab? { tab(activeTabID) }

    /// A tab by id, the New Tab page included.
    func tab(_ id: Tab.ID?) -> Tab? {
        guard let id else { return nil }
        return id == newTabEntry.id ? newTabEntry : tabs.first { $0.id == id }
    }

    /// Settings ▸ Tabs: the New Tab page at the top of the tab list instead of the end.
    static var newTabAtTop: Bool { UserDefaults.standard.object(forKey: "settings.newTabAtTop") as? Bool ?? true }
    /// `tabs` is in sidebar order: the pinned tabs, then Skoll's pages, then the regular tabs.
    var pinnedTabs: [Tab] { tabs.filter(\.isPinned) }
    var skollTabs: [Tab] { tabs.filter { $0.isSkollPage && !$0.isPinned } }
    var unpinnedTabs: [Tab] { tabs.filter { !$0.isPinned && !$0.isSkollPage } }

    /// Puts every tab in its section, with Skoll's pages in their fixed order and the others in the
    /// order they're in. Skoll's pages are never pinned.
    func arrangeSections() {
        for tab in tabs where tab.isPinned && tab.isSkollPage { tab.isPinned = false }
        let pages = skollTabs
        let arranged = pinnedTabs + InternalPage.sidebarOrder.flatMap { page in pages.filter { $0.internalPage == page } } + unpinnedTabs
        guard arranged.map(\.id) != tabs.map(\.id) else { return }
        tabs = arranged
        Session.scheduleSave()
    }

    /// A narrow tab's label: its site's name, and when the window has more than one tab of that
    /// site, the tab's letter ("Google Mail A", "Google Mail B").
    func siteLabel(for tab: Tab) -> String? {
        guard let name = tab.siteName else { return nil }
        guard tab.internalPage == nil else { return name }
        guard let index = tab.siteLetter?.index,
              tabs.contains(where: { $0 !== tab && $0.siteLetter?.site == name }) else { return name }
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return "\(name) \(index < letters.count ? String(letters[index]) : String(index + 1))"
    }

    /// Gives a tab that's new, or went to another site, the first letter no other tab of that site has.
    /// A tab keeps its letter otherwise, wherever it moves and whichever others open or close.
    func updateLetter(of tab: Tab) {
        guard tab.internalPage == nil, let name = tab.siteName else { tab.siteLetter = nil; return }
        let taken = Set(tabs.compactMap { $0 !== tab && $0.siteLetter?.site == name ? $0.siteLetter?.index : nil })
        if let letter = tab.siteLetter, letter.site == name, !taken.contains(letter.index) { return }
        let free = (0...taken.count).first { !taken.contains($0) } ?? taken.count
        tab.siteLetter = Tab.SiteLetter(site: name, index: free)
    }

    private var pinnedCount: Int { tabs.lazy.filter(\.isPinned).count }
    /// Where the regular tabs start in `tabs`.
    private var regularStart: Int { tabs.lazy.filter { $0.isPinned || $0.isSkollPage }.count }

    @discardableResult
    func newTab(
        url: URL? = nil,
        configuration: WKWebViewConfiguration? = nil,
        activate: Bool = true,
        editing: Bool = false,
        from opener: Tab? = nil
    ) -> Tab {
        // No address: that's the New Tab page, of which there's one.
        if url == nil, configuration == nil {
            if activate { showNewTab(editing: editing) }
            return newTabEntry
        }
        if let url, let existing = openElsewhere(url) { return existing }
        let tab = Tab(url: url, configuration: configuration)
        let previous = activeTabID
        add(tab, from: opener)
        if let url { tab.load(url) }
        if activate { self.activate(tab) }
        if editing {
            editingTabID = tab.id
            if activate, url == nil, let previous { returnTo = (tab.id, previous) }
        }
        return tab
    }

    /// Adds a new regular tab. Newer tabs go closer to the New Tab button (see `indexForNewTab`).
    private func add(_ tab: Tab, from opener: Tab? = nil) {
        tab.opener = opener
        insert(tab, at: indexForNewTab(from: opener))
    }

    /// Adds a tab from the last session, keeping the order they're restored in.
    func restore(_ tab: Tab) {
        insert(tab, at: tab.isPinned ? pinnedCount : tabs.count)
    }

    private func insert(_ tab: Tab, at index: Int) {
        tab.windowState = self
        tabs.insert(tab, at: index)
        updateLetter(of: tab)
        arrangeSections()
        Extensions.shared.tabOpened(tab)
        Session.scheduleSave()
    }

    /// Where a new tab goes: with the New Tab button at the top, above the tab it was opened from
    /// and above the ones opened from that tab earlier; with the button at the end, below them.
    /// Without an opener (or from a pinned tab or Skoll's pages, which have their own sections): right by the button.
    private func indexForNewTab(from opener: Tab?) -> Int {
        let atTop = Self.newTabAtTop
        guard let opener, !opener.isPinned, !opener.isSkollPage, let index = tabs.firstIndex(where: { $0 === opener }) else {
            return atTop ? regularStart : tabs.count
        }
        func cameFromOpener(_ tab: Tab) -> Bool {
            !tab.isPinned && !tab.isSkollPage && sequence(first: tab, next: \.opener).dropFirst().contains { $0 === opener }
        }
        if atTop {
            var start = index
            while start > 0, cameFromOpener(tabs[start - 1]) { start -= 1 }
            return start
        }
        var end = index + 1
        while end < tabs.count, cameFromOpener(tabs[end]) { end += 1 }
        return end
    }

    /// The tab next to this one on the side away from the New Tab button.
    func olderNeighbor(ofTabAt index: Int) -> Tab? {
        let neighbor = Self.newTabAtTop ? index + 1 : index - 1
        return tabs.indices.contains(neighbor) ? tabs[neighbor] : nil
    }

    /// Pinning moves the tab to the end of the pinned tabs; unpinning, to the top of the regular ones.
    func setPinned(_ pinned: Bool, _ tab: Tab) {
        guard tab.isPinned != pinned, let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: index)
        tab.isPinned = pinned
        tabs.insert(tab, at: pinnedCount)
        arrangeSections()
        Session.scheduleSave()
    }

    func activate(_ tab: Tab) {
        guard activeTabID != tab.id else { return }
        if editingTabID == newTabEntry.id, tab !== newTabEntry {
            editingTabID = nil  // the New Tab page goes back to being the button
        } else if editingTabID != nil, editingTabID != tab.id {
            cancelEditing(closeIfBlank: false)
        }
        let previous = activeTab
        activeTabID = tab.id
        if tab !== newTabEntry { Extensions.shared.tabActivated(tab, previous: previous === newTabEntry ? nil : previous) }
        Session.scheduleSave()
    }

    /// Applies a drag reorder in the pinned or the regular tabs: moves the given tabs, in their
    /// current order, before `position`'s tab (or to the end of that section). A tab dropped into
    /// the other section takes its pinned state.
    func moveTabs(_ ids: [Tab.ID], to position: ReorderDifference<Tab.ID, ReorderableSingleCollectionIdentifier>.Destination.Position,
                  pinned: Bool) {
        let moving = tabs.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return }
        let rest = tabs.filter { !ids.contains($0.id) }
        var section = rest.filter { $0.isPinned == pinned }
        let others = rest.filter { $0.isPinned != pinned }
        switch position {
        case .before(let anchor):
            section.insert(contentsOf: moving, at: section.firstIndex { $0.id == anchor } ?? section.endIndex)
        case .end:
            section.append(contentsOf: moving)
        }
        let reordered = pinned ? section + others : others + section
        let changesPin = moving.contains { $0.isPinned != pinned }
        guard changesPin || reordered.map(\.id) != tabs.map(\.id) else { return }
        for tab in moving { tab.isPinned = pinned }
        tabs = reordered
        arrangeSections()
        Session.scheduleSave()
    }

    func close(_ tab: Tab) {
        if tab.isNewTabEntry { leaveNewTab(); return }
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        let wasActive = tab.id == activeTabID
        if editingTabID == tab.id { editingTabID = nil }
        rememberClosed(tab, at: index)
        tabs.remove(at: index)
        // Tabs it opened now count as opened from where it came from, so they stay grouped.
        for child in tabs where child.opener === tab { child.opener = tab.opener }
        Extensions.shared.tabClosed(tab)
        tab.tearDown()
        Session.scheduleSave()

        if tabs.isEmpty {
            activeTabID = nil
            newTab(editing: true)
        } else if wasActive {
            activeTabID = nil
            if returnTo?.blank == tab.id, let previous = tabs.first(where: { $0.id == returnTo?.previous }) {
                activate(previous)
            } else {
                activate(tabs[min(index, tabs.count - 1)])
            }
        }
        if returnTo?.blank == tab.id { returnTo = nil }
    }

    /// Undo (⌘Z, "Undo Close Tab") brings a closed tab back where it was, in front, with its
    /// back/forward list. Tabs that never showed a page (one opened only to download a file) aren't kept.
    private func rememberClosed(_ tab: Tab, at index: Int) {
        guard let url = tab.webView?.url ?? tab.url, let undo = controller?.window?.undoManager else { return }
        if let webView = tab.webView, webView.backForwardList.currentItem == nil { return }
        let title = tab.title, history = tab.historyData, favicon = tab.favicon, pinned = tab.isPinned
        let container = tab.container, trail = tab.trail, letter = tab.siteLetter
        undo.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated {
                let restored = Tab(restoring: url, title: title, history: history, favicon: favicon, container: container, trail: trail)
                restored.isPinned = pinned
                restored.siteLetter = letter
                restored.windowState = state
                // Pinned tabs stay among the pinned ones, regular tabs among the regular ones.
                let pinnedCount = state.pinnedCount
                let at = pinned ? min(index, pinnedCount) : min(max(index, pinnedCount), state.tabs.count)
                state.tabs.insert(restored, at: at)
                state.updateLetter(of: restored)  // its old letter, unless that's taken by now
                state.arrangeSections()
                Extensions.shared.tabOpened(restored)
                Session.scheduleSave()
                state.activate(restored)
            }
        }
        undo.setActionName("Close Tab")
    }

    /// Loads an address in a tab (the New Tab page's tiles, Skoll's pages), closing its URL field.
    /// From a blank tab, Back returns to the New Tab page.
    func open(_ url: URL, in tab: Tab) {
        if tab.isNewTabEntry { openFromNewTab(url); return }
        if let existing = openElsewhere(url, except: tab) {
            closeIfBlank(tab, switchingTo: existing)
            return
        }
        if editingTabID == tab.id { editingTabID = nil }
        if returnTo?.blank == tab.id { returnTo = nil }
        activate(tab)
        if tab.isBlank { tab.loadFromNewTab(url) } else { tab.load(url) }
    }

    /// Shows one of Skoll's pages: the tab that already has it, the New Tab page in front, or a new tab.
    func show(_ page: InternalPage, fragment: String? = nil) {
        let url = page.url(fragment: fragment)
        if openElsewhere(url) != nil {
            return
        } else if let tab = activeTab, tab.showsNewTabPage {
            open(url, in: tab)
        } else {
            newTab(url: url)
        }
    }

    /// Skoll's pages are one of a kind, across all windows: asking for one that's already open
    /// (a link, a menu, a typed address) switches to its tab instead, bringing its window forward.
    /// A fragment (#get-more, #adguard) is passed on to it. Returns that tab, or nil if there's none.
    @discardableResult
    static func focusOpenPage(_ url: URL, except: Tab? = nil) -> Tab? {
        guard let page = InternalPage(url: url), page != .newTab else { return nil }
        for controller in Browser.shared.windowControllers {
            guard let tab = controller.state.tabs.first(where: { $0 !== except && $0.internalPage == page }) else { continue }
            if controller.window?.isKeyWindow == false { controller.window?.makeKeyAndOrderFront(nil) }
            controller.state.activate(tab)
            // Pointing the open page elsewhere (#passwords, #data=site) replaces its address: Back
            // still leaves the page for the one before it.
            if url.fragment != nil, tab.webView?.url != url {
                let target = String(data: (try? JSONEncoder().encode(url.absoluteString)) ?? Data(), encoding: .utf8) ?? "\"\""
                tab.webView?.evaluateJavaScript("location.replace(\(target))", completionHandler: nil)
            }
            return tab
        }
        return nil
    }

    /// The tab in which an address opens instead of here: the one that already shows that page of
    /// Skoll's (see `focusOpenPage`). From a private window, always one in a regular window: these
    /// pages show and keep what private windows stay out of.
    func openElsewhere(_ url: URL, except: Tab? = nil) -> Tab? {
        if let open = Self.focusOpenPage(url, except: except) { return open }
        guard isPrivate, let page = InternalPage(url: url), page != .newTab else { return nil }
        let controller = Browser.shared.regularWindowController ?? Browser.shared.openWindow()
        controller.window?.makeKeyAndOrderFront(nil)
        return controller.state.newTab(url: url)
    }

    /// A blank tab that only served to get somewhere goes away once that place is another tab.
    func closeIfBlank(_ tab: Tab, switchingTo other: Tab) {
        if editingTabID == tab.id { editingTabID = nil }
        if returnTo?.blank == tab.id { returnTo = nil }
        if tab.isBlank, tab !== other, tabs.count > 1, tabs.contains(where: { $0 === tab }) { close(tab) }
    }

    // MARK: New Tab page

    /// Brings the New Tab page forward, ready to type when `editing`; Esc goes back to where you were.
    func showNewTab(editing: Bool = true) {
        let previous = activeTabID
        activate(newTabEntry)
        if editing { editingTabID = newTabEntry.id }
        if let previous, previous != newTabEntry.id { returnTo = (newTabEntry.id, previous) }
    }

    /// Back to the tab you came from (Esc, or the New Tab page's close button).
    func leaveNewTab() {
        if editingTabID == newTabEntry.id { editingTabID = nil }
        guard activeTabID == newTabEntry.id else { return }
        let back = returnTo.flatMap { saved in tabs.first { $0.id == saved.previous } } ?? tabs.last
        returnTo = nil
        if let back { activate(back) } else { editingTabID = newTabEntry.id }  // nowhere to go back to
    }

    /// What's picked or typed on the New Tab page opens in a tab of its own, with the New Tab page
    /// in its back list; the New Tab page stays behind, blank.
    func openFromNewTab(_ url: URL, title: String? = nil) {
        if editingTabID == newTabEntry.id { editingTabID = nil }
        returnTo = nil
        if openElsewhere(url) != nil { return }
        let tab = Tab()
        add(tab)
        activate(tab)
        tab.loadFromNewTab(url, title: title)
    }

    /// Back from the first page of a tab that came from the New Tab page: the New Tab page itself,
    /// not a second copy in that tab. The tab has served its purpose and closes.
    func backToNewTab(from tab: Tab) {
        showNewTab(editing: true)
        returnTo = nil
        close(tab)
    }

    func beginEditing(_ tab: Tab) {
        activate(tab)
        editingTabID = tab.id
    }

    /// Commits typed input from the URL field of the editing tab.
    func commitEditing(_ input: String) {
        guard let tab = tab(editingTabID) else { return }
        editingTabID = nil
        guard let url = URLResolver.resolve(input) else {
            if tab.isNewTabEntry { editingTabID = tab.id } else { cancelEditingIfBlank(tab) }
            return
        }
        if returnTo?.blank == tab.id { returnTo = nil }
        tab.load(url)
    }

    /// Closes the URL field. A blank tab closes with it (Esc, clicking another tab), unless
    /// `closeIfBlank` is false: clicking into its New Tab page keeps it.
    func cancelEditing(closeIfBlank: Bool = true) {
        guard let tab = tab(editingTabID) else { editingTabID = nil; return }
        // The New Tab page's field stays as long as the page is shown; Esc goes back to the last tab.
        if tab.isNewTabEntry {
            if closeIfBlank { leaveNewTab() }
            return
        }
        editingTabID = nil
        if closeIfBlank { cancelEditingIfBlank(tab) } else if returnTo?.blank == tab.id { returnTo = nil }
    }

    /// A brand-new tab that never got an address disappears on Esc.
    private func cancelEditingIfBlank(_ tab: Tab) {
        if tab.url == nil, tab.webView == nil, tabs.count > 1 { close(tab) }
    }
}

// MARK: - Address parsing

enum URLResolver {
    static func resolve(_ raw: String) -> URL? {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }

        if let url = URL(string: input), let scheme = url.scheme?.lowercased(),
           ["http", "https", "file", "about", InternalPage.scheme].contains(scheme) {
            return url
        }
        let looksLikeHost = !input.contains(" ")
            && (input.contains(".") || input.hasPrefix("localhost") || input.contains(":"))
        if looksLikeHost, let url = URL(string: "https://" + input), url.host() != nil {
            return url
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=#?")
        let query = input.addingPercentEncoding(withAllowedCharacters: allowed) ?? input
        return URL(string: SearchEngine.current.address + query)
    }
}
