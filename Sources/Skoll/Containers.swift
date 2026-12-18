import Foundation
import PublicSuffixList
import WebKit

/// Containers: groups of websites with cookies, storage and cache of their own, so YouTube can't see
/// that you're logged in to Gmail. Each has its own `WKWebsiteDataStore`; websites in no container
/// share the default one. Edited on Safety ▸ Containers.
///
/// A web view keeps its data store for life, so a tab going from one container to another gets a new
/// web view (see `Tab.cross`).
struct SiteContainer: Codable, Identifiable, Equatable {
    /// Also names the container's data store, so it never changes.
    var id: UUID
    var name: String
    /// What belongs here: "youtube.com" (subdomains included), "google.com/maps" (with a path), or
    /// "google.*" (under any country's ending). The most specific one wins.
    var sites: [String]

    /// Containers Skoll comes with, one set per company, each with a switch of its own.
    enum Group: String, CaseIterable {
        case google, meta
    }
    /// Which set it's from (they have fixed ids), or nil for one the user made.
    @MainActor var group: Group? { Group.allCases.first { Containers.presets($0).contains { $0.id == id } } }
}

@MainActor
enum Containers {
    private static let listKey = "containers.list"
    /// Set once the saved list has had the Meta containers: it may be from before they existed, and
    /// ones removed since mustn't come back.
    private static let hasMetaKey = "containers.hasMeta"

    // MARK: The list

    private static func preset(_ number: String, _ name: String, _ sites: [String]) -> SiteContainer {
        SiteContainer(id: UUID(uuidString: "5C0115E0-0000-4000-8000-0000000000\(number)")!, name: name, sites: sites)
    }

    static let googlePresets: [SiteContainer] = [
        preset("01", "Gmail", ["mail.google.com", "gmail.com"]),
        preset("02", "YouTube", ["youtube.com", "youtu.be", "youtubekids.com", "youtube-nocookie.com"]),
        preset("03", "Google Search", ["www.google.*"]),
        preset("04", "Google Maps", ["maps.google.*", "www.google.*/maps", "maps.app.goo.gl"]),
        // Forms, Sheets and Slides live on docs.google.com and open each other's files.
        preset("05", "Google Docs", ["docs.google.com", "drive.google.com", "sheets.google.com", "slides.google.com", "forms.google.com", "forms.gle"]),
        // Calendar, Photos, Meet…
        preset("06", "Other Google", ["google.*"]),
    ]

    static let metaPresets: [SiteContainer] = [
        // Messenger runs on your Facebook account, and Threads on your Instagram one.
        preset("11", "Facebook", ["facebook.com", "fb.com", "fb.me", "fb.watch", "messenger.com", "m.me"]),
        preset("12", "Instagram", ["instagram.com", "instagr.am", "ig.me", "threads.com", "threads.net"]),
        preset("13", "WhatsApp", ["whatsapp.com", "wa.me"]),
        // Meta AI, Quest…
        preset("14", "Other Meta", ["meta.com", "meta.ai", "oculus.com"]),
    ]

    static func presets(_ group: SiteContainer.Group) -> [SiteContainer] {
        switch group {
        case .google: googlePresets
        case .meta: metaPresets
        }
    }

    private(set) static var all: [SiteContainer] = loadList() {
        didSet {
            guard testList == nil, let data = try? JSONEncoder().encode(all) else { return }
            UserDefaults.standard.set(data, forKey: listKey)
            UserDefaults.standard.set(true, forKey: hasMetaKey)
        }
    }

    /// For the self-test: SKOLL_CONTAINERS="A=127.0.0.1;B=localhost" replaces the list. Nothing is
    /// saved, and the containers' data stays in memory.
    private static let testList: [SiteContainer]? = ProcessInfo.processInfo.environment["SKOLL_CONTAINERS"].map {
        $0.split(separator: ";").compactMap { entry in
            let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            return SiteContainer(id: UUID(), name: parts[0], sites: parts[1].split(separator: ",").map(String.init))
        }
    }

    private static func loadList() -> [SiteContainer] {
        if let testList { return testList }
        guard let data = UserDefaults.standard.data(forKey: listKey),
              let saved = try? JSONDecoder().decode([SiteContainer].self, from: data) else { return googlePresets + metaPresets }
        return UserDefaults.standard.bool(forKey: hasMetaKey) ? saved : saved + metaPresets
    }

    /// settings.isolateGoogle, settings.isolateMeta
    private static func key(_ group: SiteContainer.Group) -> String { "settings.isolate\(group.rawValue.capitalized)" }
    static func isolates(_ group: SiteContainer.Group) -> Bool { UserDefaults.standard.object(forKey: key(group)) as? Bool ?? true }

    /// The containers in use: Google's and Meta's only while their switch is on.
    static var active: [SiteContainer] { all.filter { $0.group.map(isolates) ?? true } }

    static func container(_ id: UUID?) -> SiteContainer? {
        guard let id else { return nil }
        return active.first { $0.id == id }
    }

    // MARK: Data stores

    private static var stores: [UUID: WKWebsiteDataStore] = [:]

    /// The data store of a container, or the default one.
    static func store(for id: UUID?) -> WKWebsiteDataStore {
        guard let id else { return Browser.shared.dataStore }
        if let store = stores[id] { return store }
        let store = testList == nil ? WKWebsiteDataStore(forIdentifier: id) : .nonPersistent()
        stores[id] = store
        if Privacy.isOn(Privacy.blockCookies) { Task { await store.httpCookieStore.setCookiePolicy(.disallow) } }
        return store
    }

    /// Every container's store that may hold something, also of those switched off.
    static func storesInUse() async -> [(container: SiteContainer, store: WKWebsiteDataStore)] {
        let saved = Set(await WKWebsiteDataStore.allDataStoreIdentifiers)
        return all.filter { stores[$0.id] != nil || saved.contains($0.id) }.map { ($0, store(for: $0.id)) }
    }

    // MARK: Which container an address belongs in

    /// Signing in happens in the container of whoever asked for it: with a container of their own,
    /// the login would never reach the site. The /accounts and /a paths pass logins on (for
    /// companies' own sign-in pages too).
    private static let signInSites = ["accounts.google.*", "accounts.youtube.com", "consent.google.*", "consent.youtube.com",
                                      "www.google.*/accounts", "www.google.*/a"]
    /// Meta's login for other websites ("Log in with Facebook") is on the same domain as the site
    /// itself: only these addresses start one. What follows stays with it (see `destination`).
    private static func isMetaSignIn(_ url: URL) -> Bool {
        if matches(["instagram.com/oauth", "threads.com/oauth", "threads.net/oauth"], url) { return true }
        guard matches(["facebook.com"], url) else { return false }
        var path = url.path(percentEncoded: false).split(separator: "/")
        // /v19.0/dialog/oauth
        if let first = path.first, first.hasPrefix("v"), first.dropFirst().first?.isNumber == true { path.removeFirst() }
        if path.first == "dialog" || path.first == "oidc" { return true }
        // The login page, on its way to one of those.
        guard path.first == "login.php" || path.first == "login",
              let next = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "next" })?.value
        else { return false }
        return URL(string: next).map { $0.path(percentEncoded: false).hasPrefix("/login") ? false : isMetaSignIn($0) } ?? false
    }

    private static func isSignIn(_ url: URL) -> Bool { matches(signInSites, url) || isMetaSignIn(url) }

    /// Likewise when asked for from inside a container: the account's settings, and the servers that
    /// hand out attachments and files to whoever is logged in.
    private static let companionSites = ["myaccount.google.com", "googleusercontent.com", "usercontent.google.com"]

    /// The container an address belongs in by itself.
    static func match(_ url: URL) -> SiteContainer? {
        guard isWeb(url), !isSignIn(url) else { return nil }
        var best: (score: Int, container: SiteContainer)?
        for container in active {
            guard let score = container.sites.compactMap({ specificity($0, url) }).max(), score > best?.score ?? -1 else { continue }
            best = (score, container)
        }
        return best?.container
    }

    /// The container (nil: none) to load `url` in, for a tab that's in `current` now.
    /// - from: the address that led there, if a page did.
    /// - explicit: a clicked link or a typed address, not a redirect, form or script.
    static func destination(for url: URL, current: UUID?, from: URL? = nil, explicit: Bool) -> UUID? {
        let current = container(current)?.id
        switch url.scheme?.lowercased() {
        case "http", "https": break
        case "file", InternalPage.scheme: return nil
        default: return current   // about:blank, blob:, data:… belong to the page that made them
        }
        if isSignIn(url) { return current }
        if current != nil, matches(companionSites, url) { return current }
        if let match = match(url) {
            // The later steps of such a login (password, code, consent): a page of Meta's that's outside
            // its own container is only there for that.
            if match.group == .meta, match.id != current, let from, isMetaSignIn(from) || Self.match(from)?.id == match.id { return current }
            return match.id
        }
        // Any other website leaves the container, except midway through signing in: a company's
        // login page that Google sent us to has to hand its answer back in here.
        if current != nil, !explicit, let from, isWeb(from), match(from)?.id != current { return current }
        return nil
    }

    private static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    private static func matches(_ sites: [String], _ url: URL) -> Bool {
        sites.contains { specificity($0, url) != nil }
    }

    /// How precisely a site pattern fits an address: a longer path first, then more host labels.
    /// Nil when it doesn't.
    private static func specificity(_ pattern: String, _ url: URL) -> Int? {
        guard var host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        let parts = pattern.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let site = parts[0], path = parts.count > 1 && !parts[1].isEmpty ? "/" + parts[1] : ""
        if let (suffix, icann) = PublicSuffixList.parsePublicSuffix(host), host.count > suffix.count + 1 {
            var name = String(host.dropLast(suffix.count + 1))
            // A bare "google.com" is the same place as www.google.com.
            if !name.contains("."), Int(name) == nil { name = "www." + name }
            if site.hasSuffix(".*") {
                // "google.*": only real country endings, not google.github.io.
                guard icann else { return nil }
                host = name + ".*"
            } else if site.contains(where: \.isLetter) {
                host = name + "." + suffix
            }
        }
        guard host == site || host.hasSuffix("." + site) else { return nil }
        if !path.isEmpty {
            let full = url.path(percentEncoded: false)
            guard full == path || full.hasPrefix(path + "/") else { return nil }
        }
        return path.count * 1000 + site.split(separator: ".").count
    }

    // MARK: Editing

    /// "https://www.Example.com/" as typed or pasted → "example.com". Nil if it isn't a site.
    static func normalize(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = text.range(of: "://") {
            text = String(text[range.upperBound...])
            if text.hasPrefix("www.") { text = String(text.dropFirst(4)) }
        }
        text = String(text.prefix { $0 != "?" && $0 != "#" })
        while text.hasSuffix("/") { text.removeLast() }
        let site = text.prefix { $0 != "/" }
        let labels = site.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1 || site == "localhost", !labels.contains(where: \.isEmpty),
              site.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "*" }),
              // A * only stands for the ending.
              !labels.dropLast().contains(where: { $0.contains("*") }), labels.last == "*" || labels.last?.contains("*") == false
        else { return nil }
        return text
    }

    private static let everything = WKWebsiteDataStore.allWebsiteDataTypes()

    /// What websites that now have a container left in the default store: from before they had one, or
    /// from "Sign in with Google" or "Log in with Facebook" on other websites.
    private static func leftovers() async -> [WKWebsiteDataRecord] {
        await Browser.shared.dataStore.dataRecords(ofTypes: everything).filter { record in
            // Records go by registrable domain: google.com covers every Google container.
            let name = record.displayName.lowercased()
            return name.contains(".") && active.contains { container in
                container.sites.contains { pattern in
                    let site = String(pattern.prefix { $0 != "/" })
                    if site.hasSuffix(".*") {
                        guard let (suffix, icann) = PublicSuffixList.parsePublicSuffix(name), icann else { return false }
                        return site == name.dropLast(suffix.count) + "*" || site.hasSuffix("." + name.dropLast(suffix.count) + "*")
                    }
                    return site == name || site.hasSuffix("." + name) || name.hasSuffix("." + site)
                }
            }
        }
    }

    /// Commands from the Containers page (see `PageCommands`).
    static func run(_ command: String, args: [String: Any]) async throws -> String {
        func id() throws -> UUID {
            guard let id = (args["id"] as? String).flatMap(UUID.init) else { throw PageCommands.Failure(description: "Missing id") }
            return id
        }
        func group() throws -> SiteContainer.Group {
            guard let group = (args["group"] as? String).flatMap(SiteContainer.Group.init) else { throw PageCommands.Failure(description: "Unknown group") }
            return group
        }
        switch command {
        case "containers.get":
            return PageCommands.json([
                "groups": SiteContainer.Group.allCases.map { group in
                    ["id": group.rawValue, "on": isolates(group), "edited": all.filter { $0.group == group } != presets(group)] as [String: Any]
                },
                "containers": all.map { ["id": $0.id.uuidString, "name": $0.name, "sites": $0.sites, "group": $0.group?.rawValue ?? ""] as [String: Any] },
            ])

        case "containers.outside":
            return PageCommands.json(await leftovers().map(\.displayName).sorted())

        case "containers.clearOutside":
            await Browser.shared.dataStore.removeData(ofTypes: everything, for: leftovers())
            return "true"

        case "containers.isolate":
            UserDefaults.standard.set(args["value"] as? Bool ?? true, forKey: key(try group()))
            return "true"

        case "containers.save":
            let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let typed = (args["sites"] as? [String] ?? []).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if let bad = typed.first(where: { normalize($0) == nil }) {
                return PageCommands.json(["error": "“\(bad)” isn’t a website address"])
            }
            guard !name.isEmpty else { return PageCommands.json(["error": "Give the container a name"]) }
            guard !typed.isEmpty else { return PageCommands.json(["error": "Add at least one website"]) }
            var sites: [String] = []
            for site in typed.compactMap(normalize) where !sites.contains(site) { sites.append(site) }
            if args["id"] is String {
                let id = try id()
                guard let index = all.firstIndex(where: { $0.id == id }) else { throw PageCommands.Failure(description: "No such container") }
                all[index].name = name
                all[index].sites = sites
                return PageCommands.json(["id": id.uuidString])
            }
            let new = SiteContainer(id: UUID(), name: name, sites: sites)
            all.append(new)
            return PageCommands.json(["id": new.id.uuidString])

        case "containers.clear":
            await store(for: try id()).removeData(ofTypes: everything, modifiedSince: .distantPast)
            return "true"

        case "containers.remove":
            let id = try id()
            guard all.contains(where: { $0.id == id }) else { return "true" }
            await store(for: id).removeData(ofTypes: everything, modifiedSince: .distantPast)
            all.removeAll { $0.id == id }
            return "true"

        case "containers.reset":
            let group = try group()
            all = SiteContainer.Group.allCases.flatMap { other in other == group ? presets(other) : all.filter { $0.group == other } }
                + all.filter { $0.group == nil }
            return "true"

        default:
            throw PageCommands.Failure(description: "Unknown command \(command)")
        }
    }
}
