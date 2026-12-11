import AppKit

/// Menu bar and keyboard shortcuts. Actions route to the key browser window.
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()
        let target = MenuTarget.shared

        main.addSubmenu("Skoll") {
            $0.addItem(withTitle: "About Skoll", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
            $0.addItem(.separator())
            $0.addItem(target.item("Settings…", ",", #selector(MenuTarget.showSettings)))
            $0.addItem(.separator())
            $0.addItem(withTitle: "Hide Skoll", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
            let hideOthers = $0.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            hideOthers.keyEquivalentModifierMask = [.command, .option]
            $0.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
            $0.addItem(.separator())
            $0.addItem(withTitle: "Quit Skoll", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        }

        main.addSubmenu("File") {
            $0.addItem(target.item("New Tab", "t", #selector(MenuTarget.newTab)))
            $0.addItem(target.item("New Window", "n", #selector(MenuTarget.newWindow)))
            $0.addItem(target.item("Open Location…", "l", #selector(MenuTarget.openLocation)))
            $0.addItem(.separator())
            $0.addItem(target.item("Close Tab", "w", #selector(MenuTarget.closeTab)))
            $0.addItem(target.item("Close Window", "W", #selector(MenuTarget.closeWindow)))
        }

        main.addSubmenu("Edit") {
            $0.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
            $0.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
            $0.addItem(.separator())
            $0.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
            $0.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
            $0.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            $0.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
            $0.addItem(.separator())
            $0.addItem(target.item("Find…", "f", #selector(MenuTarget.find)))
            $0.addItem(target.item("Find Next", "g", #selector(MenuTarget.findNext)))
            $0.addItem(target.item("Find Previous", "G", #selector(MenuTarget.findPrevious)))
            $0.addItem(target.item("Use Selection for Find", "e", #selector(MenuTarget.findSelection)))
        }

        main.addSubmenu("View") {
            $0.addItem(target.item("Reload", "r", #selector(MenuTarget.reload)))
            $0.addItem(.separator())
            // Appearance: follow the Mac, or always light or dark.
            for (title, value) in [("Auto", "auto"), ("Light", "light"), ("Dark", "dark")] {
                let item = target.item(title, "", #selector(MenuTarget.setAppearance(_:)))
                item.representedObject = value
                $0.addItem(item)
            }
            $0.addItem(.separator())
            // Sidebar width: three fixed sizes, shared by all windows.
            for size in SidebarSize.allCases {
                let item = target.item(size.title, "", #selector(MenuTarget.setSidebarSize(_:)))
                item.representedObject = size.rawValue
                $0.addItem(item)
            }
            $0.addItem(.separator())
            $0.addItem(target.item("Next Background", "", #selector(MenuTarget.nextBackground)))
            $0.addItem(target.item("Background Credits…", "", #selector(MenuTarget.backgroundCredits)))
            $0.addItem(.separator())
            $0.addItem(.separator())
            let fullScreen = NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            fullScreen.keyEquivalentModifierMask = [.command, .control]
            $0.addItem(fullScreen)
        }

        main.addSubmenu("History") {
            $0.addItem(target.item("Back", "[", #selector(MenuTarget.goBack)))
            $0.addItem(target.item("Forward", "]", #selector(MenuTarget.goForward)))
            $0.addItem(.separator())
            $0.addItem(target.item("Show All History", "y", #selector(MenuTarget.showHistory)))
            $0.addItem(.separator())
            $0.addItem(target.item("Clear History", "", #selector(MenuTarget.clearHistory)))
        }

        // Bookmarks: two fixed items, then the favorites and folders (rebuilt as the menu opens).
        main.addSubmenu("Bookmarks") {
            let show = target.item("Open Bookmarks", "b", #selector(MenuTarget.showBookmarks))
            show.keyEquivalentModifierMask = [.command, .option]
            $0.addItem(show)
            $0.addItem(target.item("Add Bookmark", "d", #selector(MenuTarget.toggleBookmark)))
            $0.delegate = BookmarksMenu.shared
        }

        // Safety: the active blockers, the password managers to pick from, and the Safety page
        // (rebuilt as it opens).
        main.addSubmenu("Safety") { $0.delegate = SafetyMenu.shared }

        main.addSubmenu("Window") {
            $0.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
            $0.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
            $0.addItem(.separator())
            let header = NSMenuItem(title: "Demo Windows", action: nil, keyEquivalent: "")
            header.isEnabled = false
            $0.addItem(header)
            for demo in DemoWindow.allCases {
                let item = target.item(demo.title, "", #selector(MenuTarget.openDemoWindow(_:)))
                item.representedObject = demo.rawValue
                item.indentationLevel = 1
                $0.addItem(item)
            }
            $0.addItem(.separator())
            // The project's test pages (TestPages/), served by `python3 TestPages/server.py`.
            let tests = NSMenuItem(title: "Test Pages", action: nil, keyEquivalent: "")
            tests.isEnabled = false
            $0.addItem(tests)
            for (title, file) in MenuTarget.testPages {
                let item = target.item(title, "", #selector(MenuTarget.openTestPage(_:)))
                item.representedObject = file
                item.indentationLevel = 1
                $0.addItem(item)
            }
        }
        return main
    }
}

private extension NSMenu {
    func addSubmenu(_ title: String, _ build: (NSMenu) -> Void) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        build(menu)
        item.submenu = menu
        addItem(item)
    }
}

final class MenuTarget: NSObject, NSMenuItemValidation {
    static let shared = MenuTarget()

    func item(_ title: String, _ key: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private var state: WindowState? { Browser.shared.keyWindowController?.state }

    @objc func showSettings() { SettingsWindow.shared.show() }
    @objc func newTab() { state?.newTab(editing: true) }
    @objc func newWindow() { Browser.shared.openWindow() }
    @objc func openLocation() { if let tab = state?.activeTab { state?.beginEditing(tab) } }
    @objc func closeTab() { if let tab = state?.activeTab { state?.close(tab) } }
    @objc func closeWindow() { Browser.shared.keyWindowController?.close() }
    @objc func reload() { state?.activeTab?.reloadOrStop() }
    @objc func goBack() { state?.activeTab?.goBack() }
    @objc func goForward() { state?.activeTab?.goForward() }
    @objc func clearHistory() { History.shared.clear() }
    @objc func showHistory() { state?.show(.history) }
    @objc func showBookmarks() { state?.show(.bookmarks) }

    /// ⌘D: adds the page to Unsorted, or removes the bookmark if it has one.
    @objc func toggleBookmark() {
        guard let tab = state?.activeTab, let url = tab.webView?.url ?? tab.url, tab.internalPage == nil else { return }
        if let existing = Bookmarks.shared.item(for: url) {
            Bookmarks.shared.remove([existing.id])
        } else {
            Bookmarks.shared.add(title: tab.title, url: url.absoluteString)
        }
    }

    @objc func openBookmark(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, let state else { return }
        if let tab = state.activeTab, tab.internalPage == nil || tab.showsNewTabPage { state.open(url, in: tab) } else { state.newTab(url: url) }
    }

    /// The Safety page, on the item the menu item names (an extension, or get-more), if any.
    @objc func showSafety(_ sender: NSMenuItem) {
        if state == nil { Browser.shared.openWindow() }
        state?.show(.safety, fragment: sender.representedObject as? String)
    }
    @objc func selectPasswordManager(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Browser.shared.providers.select(id, for: .passwords)
    }
    /// Cmd-F opens the find row (or unfolds it), or closes it if it's already showing.
    @objc func find() {
        guard let tab = state?.activeTab else { return }
        if tab.showsFindRow { tab.endFind() } else { tab.beginFind() }
    }
    @objc func findNext() { state?.activeTab?.findNext() }
    @objc func findPrevious() { state?.activeTab?.findPrevious() }
    @objc func findSelection() { state?.activeTab?.findSelection() }

    @objc func openDemoWindow(_ sender: NSMenuItem) {
        (sender.representedObject as? String).flatMap(DemoWindow.init(rawValue:))?.open()
    }

    @objc func setAppearance(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        UserDefaults.standard.set(value, forKey: Appearance.key)
        Appearance.apply()
    }

    @objc func setSidebarSize(_ sender: NSMenuItem) {
        guard let size = (sender.representedObject as? String).flatMap(SidebarSize.init(rawValue:)) else { return }
        UserDefaults.standard.set(size.rawValue, forKey: SidebarSize.key)
        for case let root as RootView in NSApp.windows.compactMap(\.contentView) { root.sidebarSize = size }
    }

    /// The New Tab page's next background picture (the hourly change, early).
    /// Opens the page of the New Tab picture's source (photographer, licence) in a new tab.
    @objc func backgroundCredits() {
        guard let controller = Browser.shared.keyWindowController,
              let link = Backgrounds.shared.current(dark: controller.newTabView.isDark)["link"] as? String,
              let url = URL(string: link) else { return }
        controller.state.newTab(url: url)
    }

    /// TestPages/, served on this Mac by TestPages/server.py.
    static let testPages: [(String, String)] = [
        ("Browser Basics", "basics.html"), ("Media", "media.html"), ("Calls", "call.html"),
        ("Downloads and Uploads", "transfers.html"), ("Notifications", "notifications.html"),
        ("Permissions", "permissions.html"), ("Find in Page", "find.html"), ("Login Form", "login.html"), ("Content Blocking", "dnr.html"),
    ]

    @objc func openTestPage(_ sender: NSMenuItem) {
        guard let file = sender.representedObject as? String,
              let url = URL(string: "http://localhost:8765/\(file)"),
              let controller = Browser.shared.keyWindowController else { return }
        controller.state.newTab(url: url)
    }

    @objc func nextBackground() {
        Backgrounds.shared.skip()
        Browser.shared.keyWindowController?.newTabView.evaluateJavaScript("dispatchEvent(new Event('skoll-refresh'))", completionHandler: nil)
    }


    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleBookmark) {
            let tab = state?.activeTab
            let url = tab?.webView?.url ?? tab?.url
            item.title = Bookmarks.shared.item(for: url) != nil ? "Remove Bookmark" : "Add Bookmark"
            return url != nil && tab?.internalPage == nil
        }
        if item.action == #selector(setAppearance(_:)) {
            item.state = (item.representedObject as? String) == Appearance.current ? .on : .off
        }
        if item.action == #selector(setSidebarSize(_:)) {
            item.state = (item.representedObject as? String) == SidebarSize.current.rawValue ? .on : .off
        }
        if item.action == #selector(nextBackground) {
            return state?.activeTab?.isNewTabEntry == true && ![.none, .translucent].contains(Backgrounds.shared.provider)
        }
        if item.action == #selector(backgroundCredits) {
            guard state?.activeTab?.isNewTabEntry == true, let view = Browser.shared.keyWindowController?.newTabView else { return false }
            return Backgrounds.shared.current(dark: view.isDark)["link"] != nil
        }
        switch item.action {
        case #selector(goBack): return state?.activeTab?.canGoBack == true
        case #selector(goForward): return state?.activeTab?.canGoForward == true
        case #selector(find), #selector(findNext), #selector(findPrevious), #selector(findSelection): return state?.activeTab?.url != nil
        default: return true
        }
    }
}

/// The Bookmarks menu below its two fixed items: Favorites, then a submenu per folder.
final class BookmarksMenu: NSObject, NSMenuDelegate {
    static let shared = BookmarksMenu()
    private static let fixedItems = 2

    func menuNeedsUpdate(_ menu: NSMenu) {
        while menu.items.count > Self.fixedItems { menu.removeItem(at: Self.fixedItems) }
        let bookmarks = Bookmarks.shared
        let favorites = bookmarks.items(in: Bookmarks.favoritesID)
        if !favorites.isEmpty {
            menu.addItem(.separator())
            for item in favorites { menu.addItem(entry(item)) }
        }
        let folders = bookmarks.children(of: nil)
        if !folders.isEmpty { menu.addItem(.separator()) }
        for folder in folders { menu.addItem(submenu(folder)) }
        let unsorted = bookmarks.items(in: Bookmarks.unsortedID)
        if !unsorted.isEmpty,
           let folder = bookmarks.folders.first(where: { $0.id == Bookmarks.unsortedID }) {
            menu.addItem(submenu(folder))
        }
    }

    private func submenu(_ folder: Bookmarks.Folder) -> NSMenuItem {
        let item = NSMenuItem(title: folder.title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: folder.special == "unsorted" ? "tray" : "folder", accessibilityDescription: nil)
        let menu = NSMenu(title: folder.title)
        for child in Bookmarks.shared.children(of: folder.id) { menu.addItem(submenu(child)) }
        let items = Bookmarks.shared.items(in: folder.id)
        if !items.isEmpty, !menu.items.isEmpty { menu.addItem(.separator()) }
        for bookmark in items { menu.addItem(entry(bookmark)) }
        if menu.items.isEmpty { menu.addItem(withTitle: "Empty", action: nil, keyEquivalent: "").isEnabled = false }
        item.submenu = menu
        return item
    }

    private func entry(_ bookmark: Bookmarks.Item) -> NSMenuItem {
        let item = MenuTarget.shared.item(bookmark.title, "", #selector(MenuTarget.openBookmark(_:)))
        item.representedObject = URL(string: bookmark.url)
        item.toolTip = bookmark.url
        if let host = URL(string: bookmark.url).flatMap(History.normalizedHost),
           let image = IconStore.shared.cachedImage(for: host) ?? IconStore.shared.cachedImage(for: "www." + host) {
            image.size = NSSize(width: 16, height: 16)
            item.image = image
        } else {
            item.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        }
        return item
    }
}

/// Safety: the active blockers, each opening its settings; the installed password managers and None
/// to pick from; then the Safety page.
final class SafetyMenu: NSObject, NSMenuDelegate {
    static let shared = SafetyMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        let target = MenuTarget.shared
        let providers = Browser.shared.providers
        menu.removeAllItems()
        func heading(_ title: String) {
            menu.addItem(NSMenuItem.sectionHeader(title: title))
        }

        heading(ProviderKind.adBlocker.title)
        let active = providers.installedOptions(.adBlocker).filter { providers.isActive($0.id) }
        for option in active {
            let item = target.item("\(option.name)…", "", #selector(MenuTarget.showSafety(_:)))
            item.representedObject = option.id
            menu.addItem(item)
        }
        if active.isEmpty {
            let none = NSMenuItem(title: "No Active Blockers", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }

        menu.addItem(.separator())
        heading(ProviderKind.passwords.title)
        let selected = providers.selected(.passwords)
        for option in providers.installedOptions(.passwords) + [ProviderKind.none] {
            let item = target.item(option.name, "", #selector(MenuTarget.selectPasswordManager(_:)))
            item.representedObject = option.id
            item.state = selected == option.id ? .on : .off
            menu.addItem(item)
        }
        let more = target.item("Get More Password Managers…", "", #selector(MenuTarget.showSafety(_:)))
        more.representedObject = "get-more"
        menu.addItem(more)

        menu.addItem(.separator())
        menu.addItem(target.item("Open Safety", "", #selector(MenuTarget.showSafety(_:))))
    }
}

/// View ▸ Auto / Light / Dark: Skoll follows the Mac's appearance, or keeps to one.
enum Appearance {
    static let key = "settings.appearance"
    static var current: String { UserDefaults.standard.string(forKey: key) ?? "auto" }

    static func apply() {
        NSApp.appearance = switch current {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
    }
}

/// View ▸ Auto / Small / Medium / Large Sidebar: the sidebar's width in every window. Auto picks
/// Small, Medium or Large by the window's width, and is the default.
enum SidebarSize: String, CaseIterable {
    case auto, small, medium, large
    static let key = "settings.sidebarSize"
    static var current: SidebarSize {
        UserDefaults.standard.string(forKey: key).flatMap(SidebarSize.init(rawValue:)) ?? .auto
    }

    var title: String {
        switch self {
        case .auto: "Auto Sidebar"
        case .small: "Small Sidebar"
        case .medium: "Medium Sidebar"
        case .large: "Large Sidebar"
        }
    }

    func width(windowWidth: CGFloat) -> CGFloat {
        switch self {
        case .auto:
            windowWidth >= Tokens.sidebarAutoLargeFrom ? Tokens.sidebarWidthLarge
                : windowWidth >= Tokens.sidebarAutoMediumFrom ? Tokens.sidebarWidth
                : Tokens.sidebarWidthSmall
        case .small: Tokens.sidebarWidthSmall
        case .medium: Tokens.sidebarWidth
        case .large: Tokens.sidebarWidthLarge
        }
    }
}

private extension NSView {
    var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}
