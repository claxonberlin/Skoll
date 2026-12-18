import AppKit
import WebKit

/// One notification a page showed through the Notifications API.
struct WebNotification: Identifiable, Equatable {
    let id = UUID()
    /// The page that showed it, while that page is still loaded: clicking then reaches its listeners.
    var document: String?
    let pageID: Int
    let title: String
    let body: String
    let tag: String
    /// The page asked for no sound.
    var silent = false
    let date = Date()
}

/// Skoll implements the standard notification APIs itself, in the page's own world, and shows what
/// pages send in the tab's notification row. WKWebView has a `Notification` object, but it offers
/// apps no way to grant permission or receive what's shown, and it has no Push or Badging API.
///
/// - Notifications API (`new Notification`, `ServiceWorkerRegistration.showNotification`): the
///   latest one shows in the row and each goes to Notification Center (`SystemNotifications`);
///   clicking either fires the notification's `click` event, as clicking a system notification does. Permission is asked once per site, as a sheet, and only after a click
///   or key press in the page (Safari's rule), so sites can't prompt on load.
/// - Badging API (`navigator.setAppBadge`): the count in the row's badge.
/// - The "(3) Page" count many sites put in the title (see `TitleCounter`): the badge too.
enum NotificationBridge {
    static let handlerName = "skollNotify"
    private static let router = NotificationMessageRouter()
    /// First line of the page script, to find it among a controller's scripts when permissions change.
    private static let marker = "// skoll-notifications\n"

    /// Private windows get no notifications: macOS would keep them in Notification Center. Their pages
    /// see a site that was never asked, and asking is turned down; saved choices aren't passed on.
    static func install(in controller: WKUserContentController, isPrivate: Bool = false) {
        controller.addUserScript(userScript(permissions: isPrivate ? [:] : permissions))
        controller.addScriptMessageHandler(router, contentWorld: .page, name: handlerName)
    }

    // MARK: Permissions

    enum Permission: String { case granted, denied, `default` }

    private static let permissionsKey = "SkollNotificationPermissions"
    private static var permissions: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: permissionsKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: permissionsKey) }
    }

    static func permission(for origin: String) -> Permission {
        SitePermissions.lookup(permissions, origin).flatMap(Permission.init) ?? .default
    }

    /// Every site's choice, for Settings ▸ Websites.
    static var allPermissions: [String: Permission] { permissions.compactMapValues(Permission.init) }

    /// Saves the choice, applies it to pages that load from now on, and tells pages already showing.
    static func setPermission(_ permission: Permission, for origin: String) {
        var all = permissions
        all[origin] = permission == .default ? nil : permission.rawValue
        permissions = all
        refreshScripts()
        for tab in allTabs where !tab.isPrivate && tab.url.flatMap(Self.origin(of:)).map({ SitePermissions.candidates($0).contains(origin) }) == true {
            tab.webView?.evaluateJavaScript(
                "document.dispatchEvent(new Event('skoll-notify-permission-\(permission.rawValue)'))",
                in: nil, in: .page) { _ in }
        }
    }

    /// One prompt at a time per site; a second request while it's open gets the same answer.
    private static var pendingRequests: [String: Task<Permission, Never>] = [:]

    fileprivate static func requestPermission(for origin: String, host: String, in tab: Tab) async -> Permission {
        if tab.isPrivate { return .denied }
        let current = permission(for: origin)
        guard current == .default else { return current }
        // Settings ▸ Websites ▸ Notifications: "Deny" for sites without a choice of their own.
        if SitePermissions.defaultDecision(.notifications) == .deny { return .denied }
        if let pending = pendingRequests[origin] { return await pending.value }
        guard let window = tab.webView?.window ?? tab.windowState?.controller?.window else { return .default }
        let task = Task<Permission, Never> {
            let alert = NSAlert()
            alert.messageText = "Allow “\(host)” to send notifications?"
            alert.informativeText = "They show under its tab in the sidebar. You can change this from the tab’s menu."
            alert.addButton(withTitle: "Allow")
            alert.addButton(withTitle: "Don’t Allow")
            let response = await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
            return response == .alertFirstButtonReturn ? .granted : .denied
        }
        pendingRequests[origin] = task
        let answer = await task.value
        pendingRequests[origin] = nil
        setPermission(answer, for: origin)
        return answer
    }

    // MARK: Origins

    /// Same form as `location.origin`: scheme://host, plus the port unless it's the scheme's default.
    static func origin(scheme: String, host: String, port: Int?) -> String {
        let defaultPort = scheme == "https" ? 443 : scheme == "http" ? 80 : nil
        guard let port, port != 0, port != defaultPort else { return "\(scheme)://\(host)" }
        return "\(scheme)://\(host):\(port)"
    }

    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host()?.lowercased() else { return nil }
        return origin(scheme: scheme, host: host, port: url.port)
    }

    fileprivate static func origin(of security: WKSecurityOrigin) -> String {
        origin(scheme: security.protocol.lowercased(), host: security.host.lowercased(), port: security.port)
    }

    // MARK: Talking to the page

    /// Fires the notification's `click` event in the page that showed it.
    static func click(_ notification: WebNotification, in tab: Tab) {
        guard let document = notification.document else { return }
        dispatch("skoll-notify-click-\(document)-\(notification.pageID)", in: tab)
    }

    /// The user dismissed the row: the page's open notifications close (their `close` event fires).
    static func dismissAll(_ documents: Set<String>, in tab: Tab) {
        for document in documents { dispatch("skoll-notify-dismiss-\(document)", in: tab) }
    }

    private static func dispatch(_ event: String, in tab: Tab) {
        tab.webView?.evaluateJavaScript("document.dispatchEvent(new Event('\(event)'))", in: nil, in: .page) { _ in }
    }

    fileprivate static var allTabs: [Tab] { Browser.shared.windowControllers.flatMap { $0.state.tabs } }

    // MARK: Page script

    private static func userScript(permissions: [String: String]) -> WKUserScript {
        let data = (try? JSONSerialization.data(withJSONObject: permissions)) ?? Data("{}".utf8)
        let json = String(decoding: data, as: UTF8.self)
        return WKUserScript(source: marker + pageScript.replacingOccurrences(of: "__SKOLL_PERMISSIONS__", with: json),
                            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }

    /// Pages read `Notification.permission` synchronously while they load, so each page's script
    /// carries the saved choices. When they change, every web view gets the new script for its next
    /// page (WKUserContentController can only remove all scripts, so the others are put back).
    private static func refreshScripts() {
        let script = userScript(permissions: permissions)
        var seen = Set<ObjectIdentifier>()
        for tab in allTabs where !tab.isPrivate {
            guard let controller = tab.webView?.configuration.userContentController,
                  seen.insert(ObjectIdentifier(controller)).inserted else { continue }
            let others = controller.userScripts.filter { !$0.source.hasPrefix(marker) }
            controller.removeAllUserScripts()
            for other in others { controller.addUserScript(other) }
            controller.addUserScript(script)
        }
    }

    /// Runs in the page's world (it replaces `window.Notification`), top frame only, secure pages only
    /// (as the standard requires). Messages it sends can only change its own tab's row, and Skoll
    /// checks the site's permission before showing anything.
    private static let pageScript = #"""
    (() => {
      if (window.__skollNotifyHooked || !window.isSecureContext) return;
      Object.defineProperty(window, "__skollNotifyHooked", { value: true });
      const channel = window.webkit && webkit.messageHandlers && webkit.messageHandlers.skollNotify;
      if (!channel) return;

      const saved = __SKOLL_PERMISSIONS__;
      // A site's choice covers its subdomains (as in SitePermissions.candidates), closest first.
      const lookup = () => {
        let host = location.hostname;
        const port = location.port ? `:${location.port}` : "";
        for (;;) {
          const hit = saved[`${location.protocol}//${host}${port}`];
          if (hit) return hit;
          const dot = host.indexOf(".");
          if (dot < 0 || !host.slice(dot + 1).includes(".")) return null;
          host = host.slice(dot + 1);
        }
      };
      let permission = lookup() || "default";
      const doc = Array.from(crypto.getRandomValues(new Uint8Array(8)), (b) => b.toString(16).padStart(2, "0")).join("");
      const post = (message) => channel.postMessage(message);
      const disguise = (fn, name) => {
        Object.defineProperty(fn, "name", { value: name });
        fn.toString = () => "function " + name + "() { [native code] }";
        return fn;
      };
      const fire = (target, type) => {
        const event = new Event(type, { cancelable: type === "click" });
        const handler = target["on" + type];
        if (typeof handler === "function") {
          try { handler.call(target, event); } catch (e) { setTimeout(() => { throw e; }); }
        }
        target.dispatchEvent(event);
      };
      const resolve = (url) => {
        if (url == null || url === "") return "";
        try { return new URL(String(url), location.href).href; } catch (e) { return ""; }
      };

      const live = new Map();       // id → notification on show
      const statuses = new Set();   // WeakRefs to PermissionStatus objects handed out
      let nextID = 1;
      let pending = null;

      const setPermission = (value) => {
        if (value === permission) return;
        permission = value;
        for (const ref of statuses) {
          const status = ref.deref();
          if (status) fire(status, "change"); else statuses.delete(ref);
        }
      };
      for (const value of ["granted", "denied", "default"]) {
        document.addEventListener("skoll-notify-permission-" + value, () => setPermission(value));
      }
      document.addEventListener("skoll-notify-dismiss-" + doc, () => {
        for (const notification of [...live.values()]) notification.close();
      });

      class Notification extends EventTarget {
        #id = nextID++;
        #title;
        #options;
        #closed = false;

        constructor(title, options) {
          super();
          if (arguments.length < 1) {
            throw new TypeError("Failed to construct 'Notification': 1 argument required, but only 0 present.");
          }
          const o = options == null ? {} : options;
          this.#title = String(title);
          this.#options = {
            body: o.body == null ? "" : String(o.body),
            tag: o.tag == null ? "" : String(o.tag),
            icon: resolve(o.icon), image: resolve(o.image), badge: resolve(o.badge),
            data: o.data === undefined ? null : o.data,
            dir: ["ltr", "rtl"].includes(o.dir) ? o.dir : "auto",
            lang: o.lang == null ? "" : String(o.lang),
            requireInteraction: !!o.requireInteraction,
            silent: o.silent == null ? null : !!o.silent,
            renotify: !!o.renotify,
            timestamp: typeof o.timestamp === "number" ? o.timestamp : Date.now(),
          };
          this.onclick = this.onshow = this.onerror = this.onclose = null;
          setTimeout(() => this.#show(), 0);
        }

        #show() {
          if (this.#closed) return;
          if (permission !== "granted") { fire(this, "error"); return; }
          const tag = this.#options.tag;
          if (tag) {
            // A notification with the same tag replaces the old one.
            for (const [id, other] of live) {
              if (other.tag === tag) { live.delete(id); fire(other, "close"); }
            }
          }
          const id = this.#id;
          live.set(id, this);
          // Clicked in the row or in Notification Center. It stays open unless the page closes it.
          document.addEventListener("skoll-notify-click-" + doc + "-" + id, () => {
            if (live.has(id)) fire(this, "click");
          });
          post({ type: "show", doc, id, title: this.#title, body: this.#options.body, tag,
                 silent: this.#options.silent === true });
          fire(this, "show");
        }

        close() {
          if (this.#closed) return;
          this.#closed = true;
          if (!live.delete(this.#id)) return;
          post({ type: "close", doc, id: this.#id });
          setTimeout(() => fire(this, "close"), 0);
        }

        get title() { return this.#title; }
        get body() { return this.#options.body; }
        get tag() { return this.#options.tag; }
        get icon() { return this.#options.icon; }
        get image() { return this.#options.image; }
        get badge() { return this.#options.badge; }
        get data() { return this.#options.data; }
        get dir() { return this.#options.dir; }
        get lang() { return this.#options.lang; }
        get requireInteraction() { return this.#options.requireInteraction; }
        get silent() { return this.#options.silent; }
        get renotify() { return this.#options.renotify; }
        get timestamp() { return this.#options.timestamp; }

        static get permission() { return permission; }

        static requestPermission(callback) {
          // The callback runs before the promise resolves, as the standard says: sites that use both
          // (Discourse) look at what the callback did as soon as the promise is done.
          const finish = (value) => {
            if (typeof callback === "function") {
              try { callback(value); } catch (e) { setTimeout(() => { throw e; }); }
            }
            return value;
          };
          if (permission !== "default") return Promise.resolve(permission).then(finish);
          // As in Safari: only a click or key press in the page can ask.
          if (navigator.userActivation && !navigator.userActivation.isActive) {
            return Promise.resolve(permission).then(finish);
          }
          if (!pending) {
            pending = post({ type: "request" }).then(
              (value) => { pending = null; if (value !== "default") setPermission(value); return permission; },
              () => { pending = null; return permission; });
          }
          return pending.then(finish);
        }
      }
      disguise(Notification, "Notification");
      Object.defineProperty(window, "Notification", { value: Notification, writable: true, configurable: true });

      // Sites that show notifications through their service worker.
      const registration = window.ServiceWorkerRegistration && ServiceWorkerRegistration.prototype;
      if (registration) {
        registration.showNotification = disguise(function (title, options) {
          if (permission !== "granted") {
            return Promise.reject(new TypeError("No notification permission has been granted for this origin."));
          }
          new Notification(title, options);
          return Promise.resolve();
        }, "showNotification");
        registration.getNotifications = disguise(function () {
          return Promise.resolve([...live.values()]);
        }, "getNotifications");
      }

      // navigator.permissions.query({ name: "notifications" }) agrees with Notification.permission.
      const permissions = window.Permissions && Permissions.prototype;
      if (permissions && permissions.query) {
        const query = permissions.query;
        class PermissionStatus extends EventTarget {
          constructor() { super(); this.onchange = null; }
          get name() { return "notifications"; }
          get state() { return permission === "default" ? "prompt" : permission; }
        }
        permissions.query = disguise(function (descriptor) {
          if (descriptor && descriptor.name === "notifications") {
            const status = new PermissionStatus();
            statuses.add(new WeakRef(status));
            return Promise.resolve(status);
          }
          return query.apply(this, arguments);
        }, "query");
      }

      // Badging API: a number (or just a dot, with no argument) on the tab.
      const nav = window.Navigator && Navigator.prototype;
      if (nav) {
        nav.setAppBadge = disguise(function (contents) {
          let count = -1;
          if (contents !== undefined) {
            count = Number(contents);
            if (!Number.isFinite(count) || count < 0) {
              return Promise.reject(new TypeError("The badge count must be a non-negative number."));
            }
            count = Math.min(Math.floor(count), 999999);
          }
          post({ type: "badge", doc, count });
          return Promise.resolve();
        }, "setAppBadge");
        nav.clearAppBadge = disguise(function () {
          post({ type: "badge", doc, count: 0 });
          return Promise.resolve();
        }, "clearAppBadge");
      }
    })();
    """#
}

/// Routes the page script's messages to the tab that owns the web view (see `MediaMessageRouter`).
private final class NotificationMessageRouter: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String,
              let webView = message.webView,
              let tab = NotificationBridge.allTabs.first(where: { $0.webView === webView })
        else { return (nil, nil) }
        let security = message.frameInfo.securityOrigin
        let origin = NotificationBridge.origin(of: security)
        // The page's random id for its document; only hex, since it goes back into event names.
        let document = (body["doc"] as? String).flatMap { $0.allSatisfy(\.isHexDigit) && $0.count <= 32 ? $0 : nil }

        switch type {
        case "request":
            let answer = await NotificationBridge.requestPermission(for: origin, host: security.host, in: tab)
            return (answer.rawValue, nil)
        case "show":
            guard !tab.isPrivate, NotificationBridge.permission(for: origin) == .granted,
                  let document, let id = body["id"] as? Int else { break }
            tab.received(WebNotification(document: document, pageID: id,
                                         title: Self.clean(body["title"]), body: Self.clean(body["body"]),
                                         tag: Self.clean(body["tag"]), silent: body["silent"] as? Bool ?? false))
        case "close":
            guard let document, let id = body["id"] as? Int else { break }
            tab.pageClosedNotification(document: document, pageID: id)
        case "badge":
            guard let count = body["count"] as? Int else { break }
            tab.setAppBadge(count == 0 ? nil : count)
        default:
            break
        }
        return (nil, nil)
    }

    /// One line, at most 500 characters: the row only ever shows the start.
    private static func clean(_ value: Any?) -> String {
        let text = (value as? String ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
        return String(text.trimmingCharacters(in: .whitespaces).prefix(500))
    }
}

/// Many sites show an unread count at the start of the title ("(3) Inbox"), or after its first
/// word ("Inbox (3) - Mail"). That's a convention, not a standard, so a title only counts once it
/// has shown itself to be a counter on this page: the number appeared, changed or went away while
/// the rest stayed the same, or stayed the same while the rest changed. A page simply titled
/// "(500) Days of Summer" never does either.
struct TitleCounter {
    private var previous: (base: String, count: Int?)?
    private(set) var isProven = false
    /// The title without its count, once proven.
    private(set) var base: String?

    mutating func reset() { self = TitleCounter() }

    /// The count in the title (0 when there's none), or nil while the title isn't known to be a counter.
    mutating func update(_ title: String) -> Int? {
        let parsed = Self.parse(title)
        if !isProven, let previous {
            let numberMoved = previous.base == parsed.base && previous.count != parsed.count
            let numberStayed = parsed.count != nil && previous.count == parsed.count && previous.base != parsed.base
            isProven = numberMoved || numberStayed
        }
        previous = parsed
        guard isProven else { return nil }
        base = parsed.base
        return parsed.count ?? 0
    }

    private static let pattern = /(?:^|\s)[(\[](\d{1,6})\+?[)\]](?=\s|$)/

    static func parse(_ title: String) -> (base: String, count: Int?) {
        guard let match = title.firstMatch(of: pattern) else { return (normalized(title), nil) }
        var rest = title
        rest.removeSubrange(match.range)
        return (normalized(rest), Int(match.output.1))
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
