import Foundation

/// The things a user picks a provider for. Blockers and Passwords share the Safety page
/// (skoll://safety) and have a menu each.
enum ProviderKind: String, CaseIterable, Identifiable {
    case adBlocker, passwords, extensions
    var id: String { rawValue }

    var title: String {
        switch self {
        case .adBlocker: "Blockers"
        case .passwords: "Passwords"
        case .extensions: "Extensions"
        }
    }

    var symbol: String {
        switch self {
        case .adBlocker: "shield"
        case .passwords: "key"
        case .extensions: "puzzlepiece.extension"
        }
    }

    /// What can be installed: real extensions only, found in their installed apps (Extensions.start).
    var catalog: [ProviderOption] {
        switch self {
        case .adBlocker: [
            // Real extensions only: found installed in /Applications (Extensions.appExtensions).
            ProviderOption(id: "ublock", name: "uBlock Origin Lite", detail: "Lightweight, efficient blocking",
                           developer: "Raymond Hill", symbol: "checkerboard.shield", accent: "#8a1c1c",
                           store: "macappstore://apps.apple.com/app/id6745342698"),
        ]
        case .passwords: [
            ProviderOption(id: "bitwarden", name: "Bitwarden", detail: "Open-source password manager",
                           developer: "Bitwarden Inc.", symbol: "lock.shield", accent: "#175ddc",
                           store: "macappstore://apps.apple.com/app/id1352778147"),
        ]
        case .extensions: [
            ProviderOption(id: "webextensions", name: "Web Extensions", detail: "Coming later", available: false),
        ]
        }
    }

    static let none = ProviderOption(id: "none", name: "None", detail: nil)

    /// The catalog plus "None".
    var options: [ProviderOption] { catalog + [Self.none] }

    var defaultOptionID: String { "none" }
}

struct ProviderOption: Identifiable, Hashable {
    let id: String
    let name: String
    let detail: String?
    var developer = ""
    var symbol = "puzzlepiece.extension"
    /// The provider's own color, for its app on the provider page.
    var accent = "#0a84ff"
    var available = true
    /// Where to get it when it isn't installed (an App Store link).
    var store: String? = nil
}

/// The user's chosen and installed providers, persisted in UserDefaults. Password managers are
/// one-at-a-time (`select`); several content blockers can be active at once (`setActive`).
@Observable
final class ProviderSettings {
    private(set) var selection: [ProviderKind: String] = [:]
    private(set) var installed: [ProviderKind: Set<String>] = [:]
    /// Content blockers in use, in the order they were turned on: each is an extension.
    private(set) var activeBlockers: [String] = []
    @ObservationIgnored var onChange: ((ProviderKind) -> Void)?

    private static let activeKey = "provider.active.adBlocker"

    init() {
        for kind in ProviderKind.allCases {
            selection[kind] = UserDefaults.standard.string(forKey: "provider.\(kind.rawValue)") ?? kind.defaultOptionID
            installed[kind] = Set(UserDefaults.standard.stringArray(forKey: Self.installedKey(kind)) ?? [])
        }
        // Providers are installed when their app is: Extensions.start adopts them. Drop old mock ones.
        for kind in ProviderKind.allCases {
            installed[kind] = (installed[kind] ?? []).filter { id in kind.catalog.contains { $0.id == id } }
        }
        if let chosen = selection[.passwords], chosen != "none", !isInstalled(chosen, .passwords) { selection[.passwords] = "none" }
        if let saved = UserDefaults.standard.stringArray(forKey: Self.activeKey) {
            activeBlockers = saved.filter { isInstalled($0, .adBlocker) }
        } else if let old = selection[.adBlocker], isInstalled(old, .adBlocker) {
            // From when there was a single blocker to pick.
            activeBlockers = [old]
        }
    }

    private static func installedKey(_ kind: ProviderKind) -> String { "provider.installed.\(kind.rawValue)" }

    /// The provider in use; for content blocking, the first active blocker.
    func selected(_ kind: ProviderKind) -> String {
        if kind == .adBlocker { return activeBlockers.first ?? "none" }
        return selection[kind] ?? kind.defaultOptionID
    }

    func selectedOption(_ kind: ProviderKind) -> ProviderOption {
        kind.options.first { $0.id == selected(kind) } ?? ProviderKind.none
    }

    func select(_ optionID: String, for kind: ProviderKind) {
        guard kind != .adBlocker, optionID == "none" || isInstalled(optionID, kind) else { return }
        selection[kind] = optionID
        UserDefaults.standard.set(optionID, forKey: "provider.\(kind.rawValue)")
        onChange?(kind)
    }

    // MARK: Content blockers (several at once)

    var blockingEnabled: Bool { !activeBlockers.isEmpty }

    func isActive(_ id: String) -> Bool { activeBlockers.contains(id) }

    func setActive(_ id: String, _ active: Bool) {
        guard isInstalled(id, .adBlocker), active != isActive(id) else { return }
        if active { activeBlockers.append(id) } else { activeBlockers.removeAll { $0 == id } }
        UserDefaults.standard.set(activeBlockers, forKey: Self.activeKey)
        onChange?(.adBlocker)
    }

    // MARK: Installed (their apps are on this Mac)

    func isInstalled(_ id: String, _ kind: ProviderKind) -> Bool {
        kind.catalog.contains { $0.id == id } && installed[kind]?.contains(id) == true
    }

    /// Installed options in catalog order.
    func installedOptions(_ kind: ProviderKind) -> [ProviderOption] {
        kind.catalog.filter { isInstalled($0.id, kind) }
    }

    /// A real extension found installed: it shows as installed, and the first time also as the
    /// active blocker.
    func adopt(_ id: String, kind: ProviderKind) {
        installed[kind, default: []].insert(id)
        save(kind)
        let key = "provider.adopted.v2.\(id)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        if kind == .adBlocker {
            setActive(id, true)
        } else if selected(kind) == "none" {
            select(id, for: kind)
        }
    }

    /// A provider whose app is gone stops being installed, and in use.
    func forget(_ id: String, kind: ProviderKind) {
        guard installed[kind]?.contains(id) == true else { return }
        if kind == .adBlocker { setActive(id, false) } else if selected(kind) == id { select("none", for: kind) }
        installed[kind]?.remove(id)
        save(kind)
    }

    private func save(_ kind: ProviderKind) {
        UserDefaults.standard.set(Array(installed[kind] ?? []).sorted(), forKey: Self.installedKey(kind))
    }
}
