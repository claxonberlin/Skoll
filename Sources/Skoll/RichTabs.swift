import Foundation
import Observation

/// A Rich Tab has more than a title: rows with controls under it, which fold in and out with its
/// chevron. These are the things that make a tab rich. (The find row isn't one:
/// it follows the tab to the background and back.)
enum RichTabKind: String, CaseIterable {
    case media, call, notifications, transfers, favorites

    var name: String {
        switch self {
        case .media: "Media"
        case .call: "Calls"
        case .notifications: "Notifications"
        case .transfers: "Downloads and uploads"
        case .favorites: "Favourites under New Tab"
        }
    }
    /// Media plays in many tabs at once, so its row waits behind the chevron unless asked for.
    fileprivate var unfoldsByDefault: Bool { self != .media }
    fileprivate var key: String { "settings.unfoldRichTabs.\(rawValue)" }
}

/// Settings ▸ Tabs ▸ Rich Tabs: what unfolds by itself when it comes up, and what stays folded.
/// The tab's chevron overrides it for as long as the row is there (see `Tab.foldOverrides`).
@Observable
final class RichTabs {
    static let shared = RichTabs()

    private var unfolds: [RichTabKind: Bool]

    private init() {
        unfolds = Dictionary(uniqueKeysWithValues: RichTabKind.allCases.map {
            ($0, UserDefaults.standard.object(forKey: $0.key) as? Bool ?? $0.unfoldsByDefault)
        })
    }

    subscript(unfolds kind: RichTabKind) -> Bool {
        get { unfolds[kind] ?? kind.unfoldsByDefault }
        set {
            unfolds[kind] = newValue
            UserDefaults.standard.set(newValue, forKey: kind.key)
        }
    }
}
