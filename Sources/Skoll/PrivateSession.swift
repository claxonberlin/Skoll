import Foundation
import WebKit

/// What a private window remembers, in memory only and for that window alone: its websites' cookies,
/// storage and cache, and the choices made in it. It starts empty, shares nothing with the other
/// windows (private ones included) and is gone when the window closes.
///
/// Everything that would otherwise be saved or shared asks for it: history, the session file, site
/// permissions, notifications, extensions and Skoll's own pages (see the uses of `isPrivate`).
@MainActor
final class PrivateSession {
    /// Containers work in here too, each with an in-memory store of its own.
    private var stores: [UUID?: WKWebsiteDataStore] = [:]
    var allStores: [WKWebsiteDataStore] { Array(stores.values) }

    func store(for container: UUID?) -> WKWebsiteDataStore {
        if let store = stores[container] { return store }
        let store = WKWebsiteDataStore.nonPersistent()
        stores[container] = store
        if Privacy.isOn(Privacy.blockCookies) { Task { await store.httpCookieStore.setCookiePolicy(.disallow) } }
        return store
    }

    /// Camera, microphone and location, as answered in this window.
    var permissions: [SitePermissions.Kind: [String: SitePermissions.Decision]] = [:]
    /// Hosts the user chose to visit over http anyway.
    var insecureHostsAllowed: Set<String> = []

    /// The window closed. The stores go with the last web view; emptying them doesn't wait for that.
    func end() {
        let closing = allStores
        stores = [:]
        permissions = [:]
        insecureHostsAllowed = []
        Task {
            for store in closing {
                await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            }
        }
    }

    /// Private windows have a background of their own, whatever is picked in Settings, so they can't
    /// be mistaken for the others. In the form of `Backgrounds.current`.
    static func background(dark: Bool) -> [String: Any] {
        ["kind": "solid", "color": dark ? [0.125, 0.10, 0.19] : [0.87, 0.84, 0.95]]
    }
}
