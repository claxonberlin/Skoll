import AppKit
import SwiftUI
import WebKit

/// A tab's right-click menu, described once: the sidebar row shows it as a SwiftUI context menu,
/// and the page shows the same menu when its empty background is right-clicked (`TabWebView`).
enum TabMenu {
    enum Entry {
        /// Greyed-out information, with or without a symbol.
        case info(String, symbol: String? = nil)
        case action(String, symbol: String? = nil, () -> Void)
        case divider
    }

    @MainActor
    static func entries(for tab: Tab, in state: WindowState?) -> [Entry] {
        var entries: [Entry] = []
        // Where the page really is, since its title can say anything.
        if let address = tab.address, !address.isFile {
            entries.append(.info(address.prefix + address.domain,
                                 symbol: address.isSecure ? "lock.fill" : "lock.slash.fill"))
            if !address.isSecure {
                entries.append(.info(tab.url?.scheme?.lowercased() == "https"
                                     ? "Not Secure: part of this page wasn’t loaded over HTTPS"
                                     : "Not Secure: this page wasn’t loaded over HTTPS"))
            } else if let certificate = tab.certificate {
                entries.append(.info("Certificate for \(certificate.subject)"))
                if let issuer = certificate.issuer { entries.append(.info("Issued by \(issuer)")) }
            }
            if let container = Containers.container(tab.container) {
                entries.append(.info("\(container.name) container", symbol: "shippingbox.fill"))
            }
            entries.append(.action("Copy Address", symbol: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tab.url?.absoluteString ?? "", forType: .string)
            })
            // Safety ▸ Websites, searched for this site, every match unfolded. Not from a private window:
            // the site isn't listed there, and its name would end up in a regular tab's address.
            if !tab.isPrivate { entries.append(.action("Manage Permissions…", symbol: "hand.raised") {
                if let state { state.show(.safety, fragment: "data=\(address.domain)") }
                else { Browser.shared.openWindow(); Browser.shared.keyWindowController?.state.show(.safety, fragment: "data=\(address.domain)") }
            }) }
            if Containers.container(tab.container) != nil {
                entries.append(.action("Manage Containers…", symbol: "shippingbox") { state?.show(.safety, fragment: "containers") })
            }
            entries.append(.divider)
        }
        if tab.url != nil {
            entries.append(.action(tab.isLoading ? "Stop Loading" : "Reload", symbol: tab.isLoading ? "xmark" : "arrow.clockwise") { tab.reloadOrStop() })
            entries.append(.action(tab.showsFindRow ? "Hide Find" : "Find in Page…", symbol: "magnifyingglass") {
                if tab.showsFindRow {
                    tab.endFind()
                } else {
                    state?.activate(tab)
                    tab.beginFind()
                }
            })
        }
        if tab.transfers.contains(where: { !$0.isActive }) {
            entries.append(.action("Clear Finished Transfers", symbol: "arrow.up.arrow.down") { tab.clearFinishedTransfers() })
        }
        if tab.showsNotificationRow {
            entries.append(.action("Dismiss Notifications", symbol: "bell.badge") { tab.dismissNotifications() })
        }
        if !tab.isPrivate, let origin = tab.notificationOrigin, let host = tab.url?.host() {
            if NotificationBridge.permission(for: origin) == .granted {
                entries.append(.action("Turn Off Notifications from \(host)", symbol: "bell.slash") { NotificationBridge.setPermission(.denied, for: origin) })
            } else {
                entries.append(.action("Allow Notifications from \(host)", symbol: "bell") { NotificationBridge.setPermission(.granted, for: origin) })
            }
        }
        entries.append(.divider)
        // A blank tab can't be pinned: it closes again when left without an address.
        // Skoll's pages have their own fixed place.
        if let state, tab.isPinned || (tab.url != nil && !tab.isSkollPage) {
            entries.append(.action(tab.isPinned ? "Unpin Tab" : "Pin Tab", symbol: tab.isPinned ? "pin.slash" : "pin") {
                withAnimation(.snappy(duration: 0.25)) { state.setPinned(!tab.isPinned, tab) }
            })
        }
        if let state {
            entries.append(.action("Close Tab", symbol: "xmark.square") { state.close(tab) })
        }
        return entries
    }

    /// The same entries as AppKit menu items.
    @MainActor
    static func items(for tab: Tab, in state: WindowState?) -> [NSMenuItem] {
        entries(for: tab, in: state).map { entry in
            switch entry {
            case let .info(title, symbol):
                // Disabled outright: WebKit's menu doesn't auto-enable, so a missing action alone
                // would still look clickable.
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.isEnabled = false
                if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
                return item
            case let .action(title, symbol, run):
                let item = MenuAction.item(title, run)
                if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
                return item
            case .divider:
                return .separator()
            }
        }
    }
}

/// The SwiftUI side of `TabMenu`, for `.contextMenu`.
struct TabMenuContent: View {
    let entries: [TabMenu.Entry]

    var body: some View {
        ForEach(entries.indices, id: \.self) { index in
            switch entries[index] {
            case let .info(title, symbol):
                if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
            case let .action(title, symbol, run):
                if let symbol {
                    Button(action: run) { Label(title, systemImage: symbol).labelStyle(.titleAndIcon) }
                } else {
                    Button(title, action: run)
                }
            case .divider:
                Divider()
            }
        }
    }
}

/// Runs a menu item's closure. The item keeps it alive as its `representedObject` (`target` is weak).
private final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire(_ sender: Any?) { run() }

    static func item(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(fire), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        return item
    }
}

/// A tab's web view. Right-clicking the page's empty background (no link, image, media, text field
/// or selection under the pointer) shows the tab's own menu instead of WebKit's Back/Forward/Reload.
final class TabWebView: WKWebView {
    /// The page draws no fill of its own, so the panel under it shouldn't either.
    var isSeeThrough = false {
        didSet {
            guard isSeeThrough != oldValue else { return }
            underPageBackgroundColor = isSeeThrough ? .clear : nil
            refreshContainerFill()
        }
    }

    /// The panel's fill depends on what this view shows (see `WebContainerView.seeThrough`).
    func refreshContainerFill() {
        var view = superview
        while let v = view, !(v is WebContainerView) { view = v.superview }
        (view as? WebContainerView)?.refreshFill()
    }

    weak var tab: Tab?

    /// What WebKit puts in the menu for the bare page; anything else means something specific was clicked.
    private static let backgroundItems: Set<String> = [
        "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
        "WKMenuItemIdentifierReload", "WKMenuItemIdentifierStop",
        "WKMenuItemIdentifierInspectElement",
    ]

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let tab else { return }
        let items = menu.items.filter { !$0.isSeparatorItem }
        guard !items.isEmpty, items.allSatisfy({ Self.backgroundItems.contains($0.identifier?.rawValue ?? "") })
        else { return }
        menu.removeAllItems()
        for item in TabMenu.items(for: tab, in: tab.windowState) { menu.addItem(item) }
    }
}
