import AppKit
import SwiftUI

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

        // Site: everything that acts on the current tab, in the words of its right-click menu (TabMenu).
        main.addSubmenu("Site") {
            $0.addItem(target.item("New Tab", "t", #selector(MenuTarget.newTab)))
            $0.addItem(target.item("Edit Address…", "l", #selector(MenuTarget.editAddress)))
            $0.addItem(target.item("Copy Address", "", #selector(MenuTarget.copyAddress)))
            $0.addItem(.separator())
            $0.addItem(target.item("Back", "[", #selector(MenuTarget.goBack)))
            $0.addItem(target.item("Forward", "]", #selector(MenuTarget.goForward)))
            $0.addItem(target.item("Reload", "r", #selector(MenuTarget.reload)))
            $0.addItem(.separator())
            $0.addItem(target.item("Find in Page…", "f", #selector(MenuTarget.find)))
            $0.addItem(target.item("Find Next", "g", #selector(MenuTarget.findNext)))
            $0.addItem(target.item("Find Previous", "G", #selector(MenuTarget.findPrevious)))
            $0.addItem(.separator())
            $0.addItem(target.item("Pin Tab", "", #selector(MenuTarget.togglePin)))
            $0.addItem(target.item("Close Tab", "w", #selector(MenuTarget.closeTab)))
        }

        main.addSubmenu("Edit") {
            $0.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
            $0.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
            $0.addItem(.separator())
            $0.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
            $0.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
            $0.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            $0.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        }

        main.addSubmenu("Appearance") {
            // Follow the Mac, or always light or dark.
            $0.addItem(.sectionHeader(title: "Mode"))
            for (title, value) in Appearance.modes {
                let item = target.item(title, "", #selector(MenuTarget.setAppearance(_:)))
                item.representedObject = value
                $0.addItem(item)
            }
            $0.addItem(.separator())
            // Sidebar width: three fixed sizes, shared by all windows.
            $0.addItem(.sectionHeader(title: "Sidebar"))
            for size in SidebarSize.allCases {
                let item = target.item(size.title, "", #selector(MenuTarget.setSidebarSize(_:)))
                item.representedObject = size.rawValue
                $0.addItem(item)
            }
            $0.addItem(.separator())
            $0.addItem(.sectionHeader(title: "Background"))
            $0.addItem(target.item("Next Background", "", #selector(MenuTarget.nextBackground)))
        }

        main.addSubmenu("History") {
            $0.addItem(target.item("Open History", "H", #selector(MenuTarget.showHistory)))
            $0.addItem(.separator())
            $0.addItem(target.item("Clear History…", "", #selector(MenuTarget.clearHistory)))
        }

        // Bookmarks: Open, Add and Favourite, then the favorites and folders (rebuilt as the menu opens).
        main.addSubmenu("Bookmarks") {
            $0.addItem(target.item("Open Bookmarks", "B", #selector(MenuTarget.showBookmarks)))
            $0.addItem(.separator())
            $0.addItem(target.item("Add Bookmark", "d", #selector(MenuTarget.toggleBookmark)))
            $0.addItem(target.item("Add to Favourites", "", #selector(MenuTarget.toggleFavorite)))
            $0.delegate = BookmarksMenu.shared
        }

        // Safety: the Safety page, then the active blockers and the password managers to pick from
        // (rebuilt as it opens).
        main.addSubmenu("Safety") {
            $0.addItem(target.item("Open Safety", "S", #selector(MenuTarget.showSafety(_:))))
            $0.addItem(.separator())
            $0.delegate = SafetyMenu.shared
        }

        // Extensions: the installed ones that aren't on the Safety page (rebuilt as it opens).
        main.addSubmenu("Extensions") { $0.delegate = ExtensionsMenu.shared }

        main.addSubmenu("Window") {
            $0.addItem(target.item("New Window", "n", #selector(MenuTarget.newWindow)))
            $0.addItem(target.item("New Private Window", "N", #selector(MenuTarget.newPrivateWindow)))
            $0.addItem(target.item("Close Window", "W", #selector(MenuTarget.closeWindow)))
            $0.addItem(.separator())
            $0.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
            $0.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
            let fullScreen = NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            fullScreen.keyEquivalentModifierMask = [.command, .control]
            $0.addItem(fullScreen)
            // macOS lists the open windows below, by title (see BrowserWindowController.observeTitle).
            NSApp.windowsMenu = $0
        }

        // Develop: shown while Settings ▸ Developer ▸ Show Develop menu is on.
        let develop = main.addSubmenu("Develop") {
            $0.addItem(.sectionHeader(title: "Demo Windows"))
            for demo in DemoWindow.allCases {
                let item = target.item(demo.title, "", #selector(MenuTarget.openDemoWindow(_:)))
                item.representedObject = demo.rawValue
                $0.addItem(item)
            }
            $0.addItem(.separator())
            // The project's test pages (TestPages/), served by `python3 TestPages/server.py`.
            $0.addItem(.sectionHeader(title: "Test Pages"))
            for (title, file) in MenuTarget.testPages {
                let item = target.item(title, "", #selector(MenuTarget.openTestPage(_:)))
                item.representedObject = file
                $0.addItem(item)
            }
        }
        target.showDevelopMenu(develop)
        return main
    }
}

private extension NSMenu {
    @discardableResult
    func addSubmenu(_ title: String, _ build: (NSMenu) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        build(menu)
        item.submenu = menu
        addItem(item)
        return item
    }
}

final class MenuTarget: NSObject, NSMenuItemValidation {
    static let shared = MenuTarget()

    func item(_ title: String, _ key: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private var developItem: NSMenuItem?

    /// Keeps the Develop menu's visibility in step with its setting.
    func showDevelopMenu(_ item: NSMenuItem) {
        developItem = item
        updateDevelopMenu()
        NotificationCenter.default.addObserver(
            self, selector: #selector(defaultsChanged), name: UserDefaults.didChangeNotification, object: nil)
    }

    /// Posted on whichever thread changed the setting.
    @objc private func defaultsChanged() {
        DispatchQueue.main.async { MenuTarget.shared.updateDevelopMenu() }
    }

    private func updateDevelopMenu() {
        let hidden = !UserDefaults.standard.bool(forKey: "settings.developer")
        if developItem?.isHidden != hidden { developItem?.isHidden = hidden }
    }

    private var state: WindowState? { Browser.shared.keyWindowController?.state }

    @objc func showSettings() { SettingsWindow.shared.show() }
    @objc func newTab() { state?.newTab(editing: true) }
    @objc func newWindow() { Browser.shared.openWindow() }
    @objc func newPrivateWindow() { Browser.shared.openWindow(isPrivate: true) }
    @objc func editAddress() { if let tab = state?.activeTab { state?.beginEditing(tab) } }
    @objc func closeTab() { if let tab = state?.activeTab { state?.close(tab) } }
    @objc func copyAddress() {
        guard let url = state?.activeTab?.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
    @objc func togglePin() {
        guard let state, let tab = state.activeTab else { return }
        withAnimation(.snappy(duration: 0.25)) { state.setPinned(!tab.isPinned, tab) }
    }
    @objc func closeWindow() { Browser.shared.keyWindowController?.close() }
    @objc func reload() { state?.activeTab?.reloadOrStop() }
    @objc func goBack() { state?.activeTab?.goBack() }
    @objc func goForward() { state?.activeTab?.goForward() }
    /// Asks first, in the History page's words: nothing brings the history back.
    @objc func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "Clear all history?"
        alert.informativeText = "Every site you visited will be forgotten, along with the suggestions they give in the address field."
        alert.addButton(withTitle: "Clear History").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { History.shared.clear() }
    }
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

    /// Puts the page in Favourites, bookmarked or not; a favourite goes back to Unsorted, as on the
    /// Bookmarks page.
    @objc func toggleFavorite() {
        guard let tab = state?.activeTab, let url = tab.webView?.url ?? tab.url, tab.internalPage == nil else { return }
        if let existing = Bookmarks.shared.item(for: url) {
            let folder = existing.folder == Bookmarks.favoritesID ? Bookmarks.unsortedID : Bookmarks.favoritesID
            Bookmarks.shared.update(existing.id, folder: folder, before: .some(nil))
        } else {
            Bookmarks.shared.add(title: tab.title, url: url.absoluteString, folder: Bookmarks.favoritesID)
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
    /// The extension's own UI, in a small window.
    @objc func showExtension(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Extensions.shared.showPopupWindow(for: id)
    }
    /// One that's off: asks first.
    @objc func turnOnExtension(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        InstalledExtensions.shared.askToTurnOn(id)
    }
    @objc func showExtensionSettings() { SettingsWindow.shared.show(.extensions) }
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

    @objc func openDemoWindow(_ sender: NSMenuItem) {
        (sender.representedObject as? String).flatMap(DemoWindow.init(rawValue:))?.open()
    }

    @objc func setAppearance(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        Appearance.set(value)
    }

    @objc func setSidebarSize(_ sender: NSMenuItem) {
        guard let size = (sender.representedObject as? String).flatMap(SidebarSize.init(rawValue:)) else { return }
        SidebarSize.set(size)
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

    /// The New Tab page's next gradient (the hourly change, early).
    @objc func nextBackground() {
        Backgrounds.shared.skip()
        // The gradient fills every window, whatever tab it shows.
        for controller in Browser.shared.windowControllers {
            controller.newTabView.evaluateJavaScript("dispatchEvent(new Event('skoll-background'))", completionHandler: nil)
        }
    }


    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleFavorite) {
            let tab = state?.activeTab
            let url = tab?.webView?.url ?? tab?.url
            let isFavorite = Bookmarks.shared.item(for: url)?.folder == Bookmarks.favoritesID
            item.title = isFavorite ? "Remove from Favourites" : "Add to Favourites"
            return url != nil && tab?.internalPage == nil
        }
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
            return Backgrounds.shared.canSkip
        }
        let tab = state?.activeTab
        switch item.action {
        case #selector(reload):
            item.title = tab?.isLoading == true ? "Stop Loading" : "Reload"
            return tab?.url != nil
        case #selector(copyAddress):
            return tab?.address.map { !$0.isFile } ?? false
        case #selector(togglePin):
            // A blank tab can't be pinned (see TabMenu), nor can Skoll's pages.
            item.title = tab?.isPinned == true ? "Unpin Tab" : "Pin Tab"
            return tab.map { $0.isPinned || ($0.url != nil && !$0.isSkollPage) } ?? false
        case #selector(find):
            item.title = tab?.showsFindRow == true ? "Hide Find" : "Find in Page…"
            return tab?.url != nil
        case #selector(goBack): return state?.activeTab?.canGoBack == true
        case #selector(goForward): return state?.activeTab?.canGoForward == true
        case #selector(findNext), #selector(findPrevious): return tab?.showsFindRow == true
        default: return true
        }
    }
}

/// The Bookmarks menu below its fixed items (Open, a divider, Add, Add to Favourites): Favorites, then a submenu per folder.
final class BookmarksMenu: NSObject, NSMenuDelegate {
    static let shared = BookmarksMenu()
    private static let fixedItems = 4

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

/// The Safety menu below its fixed items (Open, a divider): the active blockers, each opening its
/// settings, then the installed password managers and None to pick from.
final class SafetyMenu: NSObject, NSMenuDelegate {
    static let shared = SafetyMenu()
    private static let fixedItems = 2

    func menuNeedsUpdate(_ menu: NSMenu) {
        let target = MenuTarget.shared
        let providers = Browser.shared.providers
        while menu.items.count > Self.fixedItems { menu.removeItem(at: Self.fixedItems) }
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
    }
}

/// The Extensions menu: its Settings page, then every installed extension without a place on the Safety page, by name. One that's
/// on opens its window; one that's off (its name ends in …) asks to be turned on. Settings turns them off.
final class ExtensionsMenu: NSObject, NSMenuDelegate {
    static let shared = ExtensionsMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        let installed = InstalledExtensions.shared
        menu.removeAllItems()
        menu.addItem(MenuTarget.shared.item("Settings…", "", #selector(MenuTarget.showExtensionSettings)))
        menu.addItem(.separator())
        for entry in installed.entries {
            let isOn = installed.isOn(entry.id)
            let item = MenuTarget.shared.item(isOn ? entry.name : "\(entry.name)…", "",
                                              isOn ? #selector(MenuTarget.showExtension(_:)) : #selector(MenuTarget.turnOnExtension(_:)))
            item.representedObject = entry.id
            item.image = entry.icon(Tokens.Icon.medium)
                ?? NSImage(systemSymbolName: ProviderKind.extensions.symbol, accessibilityDescription: nil)
            // Nothing to show for an extension without a page of its own.
            if isOn, Extensions.shared.popupURL(for: entry.id) == nil { item.action = nil }
            menu.addItem(item)
        }
        if installed.entries.isEmpty {
            let none = NSMenuItem(title: "No Extensions Installed", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
    }
}

/// Appearance ▸ Mode, also in Settings: Skoll follows the Mac's appearance, or keeps to one.
enum Appearance {
    static let key = "settings.appearance"
    static let modes = [("Auto", "auto"), ("Light", "light"), ("Dark", "dark")]
    static var current: String { UserDefaults.standard.string(forKey: key) ?? "auto" }

    static func set(_ mode: String) {
        UserDefaults.standard.set(mode, forKey: key)
        apply()
    }

    /// Whether the whole app is dark now, by the Mac's appearance or the picked mode.
    static var isDark: Bool { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    static func apply() {
        NSApp.appearance = switch current {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
    }
}

/// Appearance ▸ Sidebar, also in Settings: the sidebar's width in every window. Auto picks
/// Small, Medium or Large by the window's width, and is the default.
enum SidebarSize: String, CaseIterable {
    case auto, small, medium, large
    static let key = "settings.sidebarSize"
    static var current: SidebarSize {
        UserDefaults.standard.string(forKey: key).flatMap(SidebarSize.init(rawValue:)) ?? .auto
    }

    static func set(_ size: SidebarSize) {
        UserDefaults.standard.set(size.rawValue, forKey: key)
        for case let root as RootView in NSApp.windows.compactMap(\.contentView) { root.sidebarSize = size }
    }

    var title: String {
        switch self {
        case .auto: "Auto"
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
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
