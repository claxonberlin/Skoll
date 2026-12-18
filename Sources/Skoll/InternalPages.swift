import AppKit
import WebKit

/// Skoll's own pages, written in HTML (Sources/Skoll/Pages) and served from the app bundle as
/// skoll://<page>/. They reach the app through the `skoll` message handler (see `PageCommands`).
enum InternalPage: String, CaseIterable {
    case newTab = "newtab"
    case bookmarks
    case history
    case safety

    static let scheme = "skoll"

    /// The pages with a fixed place in the sidebar, right above New Tab, top to bottom.
    static let sidebarOrder: [InternalPage] = [.history, .bookmarks, .safety]

    init?(url: URL?) {
        guard let url, url.scheme?.lowercased() == Self.scheme,
              let host = url.host()?.lowercased() else { return nil }
        // Tabs saved before Content Blocking, Privacy and Passwords became Safety (the page reads
        // the old name to select passwords or blockers).
        let current = ["content-blocking", "privacy", "passwords"].contains(host) ? "safety" : host
        guard let page = InternalPage(rawValue: current) else { return nil }
        self = page
    }

    var url: URL { URL(string: "\(Self.scheme)://\(rawValue)/")! }

    func url(fragment: String?) -> URL {
        guard let fragment else { return url }
        return URL(string: url.absoluteString + "#" + fragment) ?? url
    }

    var title: String {
        switch self {
        case .newTab: "New Tab"
        case .bookmarks: "Bookmarks"
        case .history: "History"
        case .safety: "Safety"
        }
    }

    /// Shown as the tab's favicon.
    var symbol: String {
        switch self {
        case .newTab: "square.grid.2x2"
        case .bookmarks: "book"
        case .history: "clock"
        case .safety: "checkmark.shield"
        }
    }

    var file: String { rawValue + ".html" }

    static func page(for kind: ProviderKind) -> InternalPage? {
        switch kind {
        case .adBlocker, .passwords: .safety
        case .extensions: nil
        }
    }
}

/// Serves skoll:// for every web view: the pages and their files, plus three generated routes:
///
/// - `/_icon/<host>`: the site's icon, fetched from the site itself (`IconStore`)
/// - `/_symbol/<name>.png`: an SF Symbol, which the pages use as a CSS mask
/// - `/_theme.css`: the system accent color
///
/// Only Skoll's own pages can load from it; a web page can't embed or probe skoll:// resources.
final class InternalPages: NSObject, WKURLSchemeHandler {
    static let shared = InternalPages()
    private let bridge = PageBridge()
    /// Tasks WebKit hasn't stopped yet: answering a stopped task raises an exception.
    private var running: Set<ObjectIdentifier> = []
    private var symbols: [String: Data] = [:]

    /// The pages folder: in the app bundle, or `SKOLL_PAGES_DIR` while working on the pages.
    static let directory: URL = {
        if let dev = ProcessInfo.processInfo.environment["SKOLL_PAGES_DIR"] {
            return URL(fileURLWithPath: dev, isDirectory: true)
        }
        return (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appending(path: "Pages", directoryHint: .isDirectory)
    }()

    func install(in configuration: WKWebViewConfiguration) {
        configuration.setURLSchemeHandler(self, forURLScheme: InternalPage.scheme)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "skoll")
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        running.insert(ObjectIdentifier(task))
        guard let url = task.request.url, let page = InternalPage(url: url),
              task.request.mainDocumentURL.map({ $0.scheme?.lowercased() == InternalPage.scheme }) ?? true
        else { return finish(task, status: 403) }

        let path = url.path(percentEncoded: false)
        if url == Tab.crossingURL {
            finish(task, data: Data("<!DOCTYPE html><title></title>".utf8), mime: "text/html; charset=utf-8")
        } else if path.hasPrefix("/_icon/") {
            let host = String(path.dropFirst("/_icon/".count)).lowercased()
            Task {
                let icon = await IconStore.shared.icon(for: host)
                guard self.running.contains(ObjectIdentifier(task)) else { return }
                if let icon {
                    self.finish(task, data: icon.data, mime: icon.mime, cache: true)
                } else {
                    self.finish(task, status: 404)
                }
            }
        } else if path.hasPrefix("/_symbol/") {
            let name = String(path.dropFirst("/_symbol/".count)).replacingOccurrences(of: ".png", with: "")
            if let png = symbolPNG(name) { finish(task, data: png, mime: "image/png", cache: true) } else { finish(task, status: 404) }
        } else if path.hasPrefix("/_background/") {
            if let data = Backgrounds.shared.image(String(path.dropFirst("/_background/".count))) {
                finish(task, data: data, mime: path.hasSuffix(".png") ? "image/png" : "image/jpeg", cache: true)
            } else {
                finish(task, status: 404)
            }
        } else if path == "/_theme.css" {
            finish(task, data: Data(Self.themeCSS().utf8), mime: "text/css")
        } else {
            let relative = path.isEmpty || path == "/" ? page.file : String(path.dropFirst())
            let file = Self.directory.appending(path: relative).standardizedFileURL
            guard file.path.hasPrefix(Self.directory.standardizedFileURL.path + "/"),
                  let data = try? Data(contentsOf: file) else { return finish(task, status: 404) }
            finish(task, data: data, mime: Self.mime(for: file.pathExtension))
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.remove(ObjectIdentifier(task))
    }

    private func finish(_ task: any WKURLSchemeTask, data: Data = Data(), mime: String = "text/plain",
                        status: Int = 200, cache: Bool = false) {
        guard running.remove(ObjectIdentifier(task)) != nil, let url = task.request.url else { return }
        var headers = ["Content-Type": mime, "Content-Length": String(data.count)]
        headers["Cache-Control"] = cache ? "max-age=86400" : "no-cache"
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private static func mime(for ext: String) -> String {
        switch ext.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "json": "application/json; charset=utf-8"
        case "png": "image/png"
        case "svg": "image/svg+xml"
        default: "application/octet-stream"
        }
    }

    // MARK: Generated routes

    /// The symbol drawn on a square canvas at 2x, so `mask-size: contain` centers it.
    private func symbolPNG(_ name: String) -> Data? {
        if let cached = symbols[name] { return cached }
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." }),
              let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
              let image = base.withSymbolConfiguration(.init(pointSize: 48, weight: .medium)) else { return nil }
        let size = image.size
        let side = ceil(max(size.width, size.height))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side * 2), pixelsHigh: Int(side * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        NSGraphicsContext.restoreGraphicsState()
        let png = rep.representation(using: .png, properties: [:])
        symbols[name] = png
        return png
    }

    /// The accent color in light and dark, as the system draws it.
    private static func themeCSS() -> String {
        func components(_ appearance: NSAppearance.Name) -> [Double] {
            var result: [Double] = [10, 132, 255]
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                if let c = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
                    result = [c.redComponent, c.greenComponent, c.blueComponent].map { ($0 * 255).rounded() }
                }
            }
            return result
        }
        func css(_ c: [Double]) -> String { c.map { String(Int($0)) }.joined(separator: ", ") }
        let light = components(.aqua), dark = components(.darkAqua)
        return """
        :root { --accent: rgb(\(css(light))); --accent-rgb: \(css(light)); --accent-fill: rgb(\(css(fill(light)))); }
        @media (prefers-color-scheme: dark) { :root { --accent: rgb(\(css(dark))); --accent-rgb: \(css(dark)); --accent-fill: rgb(\(css(fill(dark)))); } }
        """
    }

    /// The accent darkened just enough for white text on it to reach 4.8:1 (WCAG asks 4.5; the
    /// margin covers a button's brighter hover).
    private static func fill(_ c: [Double]) -> [Double] {
        func luminance(_ c: [Double]) -> Double {
            let l = c.map { v -> Double in
                let s = v / 255
                return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        var color = c
        while 1.05 / (luminance(color) + 0.05) < 4.8, color.contains(where: { $0 > 0 }) {
            color = color.map { ($0 * 0.96).rounded(.down) }
        }
        return color
    }
}

// MARK: - Bridge

/// Messages from Skoll's pages: `{cmd, args}` as JSON, answered with JSON. Anything else that
/// calls `webkit.messageHandlers.skoll` (a web page) is refused.
private final class PageBridge: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol.lowercased() == InternalPage.scheme,
              let text = message.body as? String,
              let body = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let command = body["cmd"] as? String
        else { return (nil, "Not allowed") }
        let args = body["args"] as? [String: Any] ?? [:]
        // A private window only ever shows the New Tab page, which needs no more than this there.
        if PageCommands.context(of: message.webView)?.0.isPrivate == true,
           !["window.isPrivate", "background.get", "background.show", "open"].contains(command) { return (nil, "Not allowed") }
        do {
            if command.hasPrefix("privacy.") { return (try await Privacy.run(command, args: args), nil) }
            if command.hasPrefix("containers.") { return (try await Containers.run(command, args: args), nil) }
            return (try PageCommands.run(command, args: args, from: message.webView), nil)
        } catch {
            return (nil, String(describing: error))
        }
    }
}

enum PageCommands {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Runs one command and returns its result as a JSON string.
    static func run(_ command: String, args: [String: Any], from webView: WKWebView?) throws -> String {
        let bookmarks = Bookmarks.shared
        let history = History.shared
        let providers = Browser.shared.providers

        func string(_ key: String) throws -> String {
            guard let value = args[key] as? String else { throw Failure(description: "Missing \(key)") }
            return value
        }
        func kind() throws -> ProviderKind {
            guard let kind = ProviderKind(rawValue: try string("kind")) else { throw Failure(description: "Unknown kind") }
            return kind
        }

        switch command {
        case "bookmarks.get":
            return encode(bookmarks.snapshot)
        case "bookmarks.add":
            let item = bookmarks.add(title: try string("title"), url: try string("url"),
                                     folder: args["folder"] as? String ?? Bookmarks.unsortedID)
            return encode(item)
        case "bookmarks.update":
            // "before": an item id to move in front of; null moves to the end; absent keeps the place.
            let move: String?? = args.keys.contains("before") ? .some(args["before"] as? String) : .none
            bookmarks.update(try string("id"), title: args["title"] as? String, url: args["url"] as? String,
                             folder: args["folder"] as? String, before: move)
            return "true"
        case "bookmarks.remove":
            bookmarks.remove(Set(args["ids"] as? [String] ?? []))
            return "true"
        case "folders.add":
            return encode(bookmarks.addFolder(title: try string("title"), parent: args["parent"] as? String))
        case "folders.update":
            bookmarks.updateFolder(try string("id"), title: args["title"] as? String)
            return "true"
        case "folders.remove":
            bookmarks.removeFolder(try string("id"))
            return "true"

        case "history.get":
            return encode(["sites": history.pageSites])
        case "history.remove":
            history.remove(hosts: Set(args["hosts"] as? [String] ?? []))
            return "true"
        case "history.clear":
            if let days = args["days"] as? Int { history.clear(lastDays: days) } else { history.clear() }
            return "true"
        case "history.clearDay":
            history.clear(day: try string("day"))
            return "true"

        case "providers.get":
            let kind = try kind()
            let options = kind.catalog.map { option -> [String: Any] in
                ["id": option.id, "name": option.name, "developer": option.developer, "detail": option.detail ?? "",
                 "symbol": option.symbol, "accent": option.accent,
                 "store": option.store ?? "", "installed": providers.isInstalled(option.id, kind),
                 "extension": Extensions.shared.contexts[option.id] != nil]
            }
            return json(["selected": providers.selected(kind), "active": kind == .adBlocker ? providers.activeBlockers : [],
                         "options": options])
        case "providers.select":
            providers.select(try string("id"), for: try kind())
            return "true"
        case "providers.activate", "providers.deactivate":
            providers.setActive(try string("id"), command == "providers.activate")
            return "true"

        case "window.isPrivate":
            return context(of: webView)?.0.isPrivate == true ? "true" : "false"
        case "background.get":
            if context(of: webView)?.0.isPrivate == true { return json(PrivateSession.background(dark: Appearance.isDark)) }
            // By the app, not `args.dark`: a hidden page can still think it's in the previous appearance.
            return json(Backgrounds.shared.current(dark: Appearance.isDark))
        case "background.show":
            // The New Tab page's background goes under its whole window.
            guard let (state, _) = context(of: webView), let controller = state.controller else { return "false" }
            let image = (args["path"] as? String).flatMap { Backgrounds.shared.image($0) }.flatMap(NSImage.init(data:))
            let color = (args["color"] as? [Double]).flatMap { $0.count == 3 ? NSColor(srgbRed: $0[0], green: $0[1], blue: $0[2], alpha: 1) : nil }
            // A New Tab page reloaded in a tab has its own web view: it must be see-through too.
            webView?.setValue(false, forKey: "drawsBackground")
            webView?.underPageBackgroundColor = .clear
            controller.showBackdrop(image, color: color, grain: args["grain"] as? Bool ?? false)
            return "true"

        case "providers.getApp":
            // Installing means getting the app: its extension shows up once it's installed.
            guard let option = try kind().catalog.first(where: { $0.id == (args["id"] as? String) }),
                  let link = option.store, let url = URL(string: link) else { return "false" }
            NSWorkspace.shared.open(url)
            return "true"

        case "prefs.get":
            return UserDefaults.standard.string(forKey: "page." + (try string("key"))) ?? "null"
        case "prefs.set":
            let value = args["value"] ?? NSNull()
            UserDefaults.standard.set(json(value), forKey: "page." + (try string("key")))
            return "true"

        case "clipboard.write":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(try string("text"), forType: .string)
            return "true"

        case "open":
            guard let url = URL(string: try string("url")), ["http", "https", InternalPage.scheme].contains(url.scheme?.lowercased() ?? ""),
                  let (state, tab) = context(of: webView) else { throw Failure(description: "Can't open") }
            if args["newTab"] as? Bool == true {
                state.newTab(url: url, activate: args["background"] as? Bool != true, from: tab)
            } else if let tab {
                state.open(url, in: tab)
            }
            return "true"

        // The Passwords page leaves room for the active manager's own UI, when that's an
        // installed extension: Skoll lays the extension's page over it (see `Extensions`).
        case "extension.place":
            guard let webView,
                  let rect = ["x", "y", "width", "height"].map({ (args[$0] as? NSNumber)?.doubleValue }) as [Double?]?,
                  let x = rect[0], let y = rect[1], let width = rect[2], let height = rect[3]
            else { return "false" }
            let shown = Extensions.shared.showPanel(for: try string("id"), in: webView,
                                                    cssRect: CGRect(x: x, y: y, width: width, height: height))
            return shown ? "true" : "false"
        case "extension.remove":
            if let webView { Extensions.shared.hidePanels(in: webView) }
            return "true"
        case "extension.hidden":
            if let webView { Extensions.shared.setPanelHidden(args["hidden"] as? Bool ?? false, in: webView) }
            return "true"

        default:
            throw Failure(description: "Unknown command \(command)")
        }
    }

    /// The window (and tab) a page's web view belongs to; the New Tab page acts for the active tab.
    static func context(of webView: WKWebView?) -> (WindowState, Tab?)? {
        guard let webView else { return nil }
        for controller in Browser.shared.windowControllers {
            if controller.newTabView === webView { return (controller.state, controller.state.activeTab) }
            if let tab = controller.state.tabs.first(where: { $0.webView === webView }) { return (controller.state, tab) }
        }
        return nil
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    static func encode<T: Encodable>(_ value: T) -> String {
        (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) else { return "null" }
        return String(data: data, encoding: .utf8) ?? "null"
    }
}
