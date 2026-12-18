import AppKit
import WebKit

/// Skoll's privacy settings, shown on the Privacy page beside the blocker extensions. Only what
/// WebKit lets a browser control: cross-site tracking prevention is always on in WebKit, and
/// iCloud Private Relay is Safari's alone, so neither has a switch here.
@MainActor
enum Privacy {
    static let fraudWarning = "settings.fraudWarning"
    static let httpsOnly = "settings.httpsOnly"
    static let blockCookies = "settings.blockCookies"
    static let clearOnQuit = "settings.clearOnQuit"
    static let autoplay = "settings.autoplay"

    /// Autoplay: "allow" (with sound), "muted" (only without sound, the default) or "never".
    /// WebKit takes it when a tab's page is made, so a change reaches tabs opened from then on.
    static var autoplayPolicy: String {
        let value = UserDefaults.standard.string(forKey: autoplay) ?? "muted"
        return ["allow", "muted", "never"].contains(value) ? value : "muted"
    }

    static var mediaRequiringUserAction: WKAudiovisualMediaTypes {
        switch autoplayPolicy {
        case "allow": []
        case "never": .all
        default: .audio
        }
    }

    private static let defaults: [String: Bool] = [fraudWarning: true, httpsOnly: false, blockCookies: false, clearOnQuit: false]

    static func isOn(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaults[key] ?? false
    }

    /// Where websites keep data: the default store and the containers'.
    private static func stores() async -> [WKWebsiteDataStore] {
        [Browser.shared.dataStore] + (await Containers.storesInUse()).map(\.store)
    }

    /// Applies the settings that live in WebKit rather than in Skoll's own code. Call at launch.
    static func apply() async {
        let privateStores = Browser.shared.windowControllers.flatMap { $0.state.privateSession?.allStores ?? [] }
        for store in await stores() + privateStores {
            await store.httpCookieStore.setCookiePolicy(isOn(blockCookies) ? .disallow : .allow)
        }
    }

    /// The Privacy page's commands (see `PageCommands`); these wait on the data store.
    static func run(_ command: String, args: [String: Any]) async throws -> String {
        switch command {
        case "privacy.get":
            var settings: [String: Any] = Dictionary(uniqueKeysWithValues: defaults.keys.map { ($0, isOn($0)) })
            settings[autoplay] = autoplayPolicy
            return PageCommands.json(settings)

        case "privacy.setAutoplay":
            guard let value = args["value"] as? String, ["allow", "muted", "never"].contains(value) else {
                throw PageCommands.Failure(description: "Unknown autoplay policy")
            }
            UserDefaults.standard.set(value, forKey: autoplay)
            return "true"

        case "privacy.set":
            guard let key = args["key"] as? String, defaults[key] != nil, let value = args["value"] as? Bool else {
                throw PageCommands.Failure(description: "Unknown setting")
            }
            UserDefaults.standard.set(value, forKey: key)
            if key == blockCookies { await apply() }
            return "true"

        case "privacy.sites":
            // One entry per website, with the containers that hold data for it.
            var sites: [String: (kinds: Set<String>, containers: [String])] = [:]
            for record in await records(in: Browser.shared.dataStore) {
                sites[record.displayName, default: ([], [])].kinds.formUnion(kinds(of: record))
            }
            for (container, store) in await Containers.storesInUse() {
                for record in await records(in: store) {
                    sites[record.displayName, default: ([], [])].kinds.formUnion(kinds(of: record))
                    sites[record.displayName]?.containers.append(container.name)
                }
            }
            return PageCommands.json(sites.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { name, site in
                ["name": name, "kinds": ["Cookies", "Storage", "Cache"].filter(site.kinds.contains),
                 "containers": site.containers] as [String: Any]
            })

        case "privacy.remove":
            let names = Set(args["names"] as? [String] ?? [])
            for store in await stores() {
                let matching = await records(in: store).filter { names.contains($0.displayName) }
                await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: matching)
            }
            return "true"

        // Site permissions (camera, microphone, location, notifications), shown with website data.
        case "privacy.permissions":
            let kinds = SitePermissions.Kind.allCases
            return PageCommands.json([
                "kinds": kinds.map { ["id": $0.rawValue, "title": $0.title, "symbol": $0.symbol, "defaults": $0.defaults.map(\.rawValue),
                                      "default": SitePermissions.defaultDecision($0).rawValue] as [String: Any] },
                "sites": kinds.flatMap { kind in SitePermissions.sites(kind).map {
                    ["origin": $0.key, "kind": kind.rawValue, "decision": $0.value.rawValue] } },
            ])

        case "privacy.setPermission":
            guard let kind = (args["kind"] as? String).flatMap(SitePermissions.Kind.init),
                  let decision = (args["decision"] as? String).flatMap(SitePermissions.Decision.init) else {
                throw PageCommands.Failure(description: "Unknown permission")
            }
            if let origin = args["origin"] as? String { SitePermissions.set(decision, for: origin, kind) }
            else { SitePermissions.setDefault(decision, kind) }
            return "true"

        case "privacy.clearAll":
            await clearWebsiteData()
            return "true"

        default:
            throw PageCommands.Failure(description: "Unknown command \(command)")
        }
    }

    /// The websites that store data, by name, leaving out Skoll's extensions: their storage holds
    /// things like Bitwarden's login, which clearing website data shouldn't touch.
    private static func records(in store: WKWebsiteDataStore) async -> [WKWebsiteDataRecord] {
        let extensions = Set(Extensions.shared.contexts.keys)
        return await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
            .filter { !extensions.contains($0.displayName.lowercased()) }
    }

    private static func kinds(of record: WKWebsiteDataRecord) -> [String] {
        let types = record.dataTypes
        var kinds: [String] = []
        if types.contains(WKWebsiteDataTypeCookies) { kinds.append("Cookies") }
        let storage: Set<String> = [WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage,
                                    WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeWebSQLDatabases,
                                    WKWebsiteDataTypeFileSystem, WKWebsiteDataTypeServiceWorkerRegistrations]
        if !types.isDisjoint(with: storage) { kinds.append("Storage") }
        let cache: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                                  WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeOfflineWebApplicationCache]
        if !types.isDisjoint(with: cache) { kinds.append("Cache") }
        return kinds
    }

    private static func clearWebsiteData() async {
        for store in await stores() {
            let all = await records(in: store)
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: all)
        }
    }

    /// "Clear history and website data when Skoll quits": the app waits for this before it exits.
    static func clearIfAsked() async {
        guard isOn(clearOnQuit) else { return }
        History.shared.clear()
        await clearWebsiteData()
    }
}
