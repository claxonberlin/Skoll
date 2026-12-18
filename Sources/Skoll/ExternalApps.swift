import AppKit
import WebKit

/// Links that belong to another app (mailto:, zoommtg:, bambustudioopen:, …). WebKit drops them
/// silently, so they're handed to the app macOS has registered for them, after asking.
@MainActor
enum ExternalApps {
    /// Whether `url` is for another app: a scheme neither WebKit nor Skoll loads itself.
    static func handles(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return !WKWebView.handlesURLScheme(scheme)
            && !["javascript", InternalPage.scheme, Extensions.scheme].contains(scheme)
    }

    /// Asks, then opens the link in its app. A clicked mail link opens right away. A page in a
    /// background tab can't ask, and one window asks one thing at a time.
    static func open(_ url: URL, for action: WKNavigationAction, in webView: WKWebView) {
        guard let window = webView.window, window.attachedSheet == nil else { return }
        let scheme = url.scheme?.lowercased() ?? ""
        let host = webView.url?.host() ?? ""
        let site = host.isEmpty ? "This page" : "“\(host)”"
        let alert = NSAlert()

        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            // Hidden frames are how pages check for an app: only a link of the page itself is reported.
            guard action.targetFrame?.isMainFrame != false else { return }
            alert.messageText = "No app can open this link"
            alert.informativeText = "\(site) wants to open a “\(scheme):” link, but no app on this Mac is set up for those. You may need to install the app first."
            alert.beginSheetModal(for: window)
            return
        }
        if scheme == "mailto", action.navigationType == .linkActivated {
            launch(url, with: app)
            return
        }
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        alert.messageText = "Open “\(name)”?"
        alert.informativeText = "\(site) wants to open a link in this app."
        alert.icon = NSWorkspace.shared.icon(forFile: app.path)
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { launch(url, with: app) }
        }
    }

    /// With the app that was named in the question, whatever is registered by now.
    private static func launch(_ url: URL, with app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
