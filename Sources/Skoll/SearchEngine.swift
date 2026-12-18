import Foundation

/// Settings ▸ General ▸ Search engine: where words typed in the address field are looked up.
enum SearchEngine: String, CaseIterable {
    case duckDuckGo = "DuckDuckGo"
    case ecosia = "Ecosia"
    case kagi = "Kagi"
    case startpage = "Startpage"

    static let key = "settings.searchEngine"
    static var current: SearchEngine {
        UserDefaults.standard.string(forKey: key).flatMap(SearchEngine.init(rawValue:)) ?? .duckDuckGo
    }

    /// The results page's address, up to the (percent-encoded) search itself.
    var address: String {
        switch self {
        case .duckDuckGo: "https://duckduckgo.com/?q="
        case .ecosia: "https://www.ecosia.org/search?q="
        case .kagi: "https://kagi.com/search?q="
        case .startpage: "https://www.startpage.com/sp/search?query="
        }
    }
}
