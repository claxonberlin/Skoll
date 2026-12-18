import AppKit
import WebKit

/// What each website may use, as chosen in its permission sheet or in Settings ▸ Websites. A site
/// that has no choice yet gets the kind's default: ask (the sheet), allow or deny.
///
/// Camera, microphone and location are kept here. Notifications keep their own per-site choice in
/// `NotificationBridge`, because pages read it synchronously while they load; Settings edits both.
@MainActor
enum SitePermissions {
    enum Kind: String, CaseIterable, Identifiable {
        case camera, microphone, location, notifications
        var id: String { rawValue }

        var title: String {
            switch self {
            case .camera: "Camera"
            case .microphone: "Microphone"
            case .location: "Location"
            case .notifications: "Notifications"
            }
        }

        var symbol: String {
            switch self {
            case .camera: "video"
            case .microphone: "mic"
            case .location: "location"
            case .notifications: "bell.badge"
            }
        }

        /// "your camera", "your location", "send notifications"
        var phrase: String {
            switch self {
            case .camera: "your camera"
            case .microphone: "your microphone"
            case .location: "your location"
            case .notifications: "notifications"
            }
        }

        /// Notifications can't be allowed for every site: a site has to ask.
        var defaults: [Decision] { self == .notifications ? [.ask, .deny] : [.ask, .allow, .deny] }
    }

    enum Decision: String, CaseIterable {
        case ask, allow, deny
        var title: String { rawValue.capitalized }
    }

    // MARK: Per-site choices

    private static func key(_ kind: Kind) -> String { "permissions.\(kind.rawValue)" }
    private static func defaultKey(_ kind: Kind) -> String { "permissions.\(kind.rawValue).default" }

    /// The sites with a choice of their own, by origin ("https://meet.jit.si").
    static func sites(_ kind: Kind) -> [String: Decision] {
        if kind == .notifications {
            return NotificationBridge.allPermissions.compactMapValues {
                switch $0 { case .granted: .allow; case .denied: .deny; case .default: nil }
            }
        }
        let saved = UserDefaults.standard.dictionary(forKey: key(kind)) as? [String: String] ?? [:]
        return saved.compactMapValues(Decision.init)
    }

    /// `.ask` forgets the site's choice: it gets the default again.
    static func set(_ decision: Decision, for origin: String, _ kind: Kind) {
        if kind == .notifications {
            NotificationBridge.setPermission(decision == .allow ? .granted : decision == .deny ? .denied : .default, for: origin)
            return
        }
        var saved = UserDefaults.standard.dictionary(forKey: key(kind)) as? [String: String] ?? [:]
        saved[origin] = decision == .ask ? nil : decision.rawValue
        UserDefaults.standard.set(saved, forKey: key(kind))
    }

    static func defaultDecision(_ kind: Kind) -> Decision {
        UserDefaults.standard.string(forKey: defaultKey(kind)).flatMap(Decision.init) ?? .ask
    }

    static func setDefault(_ decision: Decision, _ kind: Kind) {
        UserDefaults.standard.set(decision.rawValue, forKey: defaultKey(kind))
    }

    /// The site's own choice, or else the kind's default.
    static func decision(for origin: String, _ kind: Kind) -> Decision {
        lookup(sites(kind), origin) ?? defaultDecision(kind)
    }

    /// The origin and the sites it belongs to, closest first: https://meet.jit.si, then https://jit.si.
    /// A choice saved for a site covers its subdomains, unless one has a choice of its own.
    static func candidates(_ origin: String) -> [String] {
        guard let url = URL(string: origin), let scheme = url.scheme, var host = url.host() else { return [origin] }
        let port = url.port.map { ":\($0)" } ?? ""
        var list = [origin]
        while let dot = host.firstIndex(of: "."), host[host.index(after: dot)...].contains(".") {
            host = String(host[host.index(after: dot)...])
            list.append("\(scheme)://\(host)\(port)")
        }
        return list
    }

    static func lookup<Value>(_ saved: [String: Value], _ origin: String) -> Value? {
        candidates(origin).lazy.compactMap { saved[$0] }.first
    }

    static func origin(_ origin: WKSecurityOrigin) -> String {
        NotificationBridge.origin(scheme: origin.protocol, host: origin.host, port: origin.port)
    }

    // MARK: Asking

    /// Decides a request for one or more kinds at once (a call wants camera and microphone):
    /// any denied kind denies it, all allowed grants it, otherwise one sheet asks, and the answer is
    /// kept for each kind asked about.
    /// In a private window (`session`), saved choices don't count and the answer lasts as long as the window.
    static func request(_ kinds: [Kind], for origin: WKSecurityOrigin, in webView: WKWebView, session: PrivateSession? = nil,
                        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        let key = self.origin(origin)
        let decisions = kinds.map { kind in
            guard let session else { return decision(for: key, kind) }
            return lookup(session.permissions[kind] ?? [:], key) ?? defaultDecision(kind)
        }
        if decisions.contains(.deny) { decisionHandler(.deny); return }
        if decisions.allSatisfy({ $0 == .allow }) { decisionHandler(.grant); return }
        guard let window = webView.window else { decisionHandler(.deny); return }

        let asked = zip(kinds, decisions).filter { $0.1 == .ask }.map(\.0)
        let what = asked.map(\.phrase).joined(separator: " and ").replacingOccurrences(of: "your camera and your", with: "your camera and")
        let alert = NSAlert()
        alert.messageText = "Allow “\(origin.host)” to use \(what)?"
        alert.informativeText = session == nil ? "You can change this in Settings ▸ Websites." : "Your choice is forgotten when you close this private window."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don’t Allow")
        alert.beginSheetModal(for: window) { response in
            let allowed = response == .alertFirstButtonReturn
            for kind in asked {
                let choice: Decision = allowed ? .allow : .deny
                if let session { session.permissions[kind, default: [:]][key] = choice } else { set(choice, for: key, kind) }
            }
            decisionHandler(allowed ? .grant : .deny)
        }
    }
}
