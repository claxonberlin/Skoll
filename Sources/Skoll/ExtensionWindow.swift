import AppKit
import WebKit

/// A small window an extension opened for itself (windows.create with type "popup"), such as
/// Bitwarden's passkey picker and its unlock prompt. It floats over the browser window it was opened
/// from, holds one extension page, and is visible only to the extension that opened it.
///
/// Also the window Skoll opens for an extension picked in the Extensions menu (`isPopup`): it stands
/// on its own, takes the size of its page, and no extension sees it.
final class ExtensionWindow: NSObject, WKWebExtensionWindow, NSWindowDelegate, WKNavigationDelegate {
    let context: WKWebExtensionContext
    let tab: ExtensionWindowTab
    private let panel: Panel
    private let isPopup: Bool
    private var userResized = false
    /// Called once, when the window has closed for whatever reason.
    var onClose: ((ExtensionWindow) -> Void)?

    var isKey: Bool { panel.isKeyWindow }

    init(context: WKWebExtensionContext, configuration: WKWebViewConfiguration, url: URL, frame: CGRect, over parent: NSWindow?,
         isPopup: Bool = false) {
        self.context = context
        self.isPopup = isPopup
        tab = ExtensionWindowTab(configuration: configuration)
        panel = Panel(contentRect: CGRect(x: 0, y: 0, width: 380, height: 570),
                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        tab.owner = self
        panel.title = context.webExtension.displayName ?? ""
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = tab.view
        panel.delegate = self
        panel.setFrame(Self.placed(frame, size: panel.frame.size, over: parent), display: false)
        if isPopup {
            // Beside a full-screen browser window too.
            panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
            tab.view.navigationDelegate = self
        } else {
            parent?.addChildWindow(panel, ordered: .above)
        }
        tab.view.load(URLRequest(url: url))
    }

    func show(focused: Bool) {
        if focused { panel.makeKeyAndOrderFront(nil) } else { panel.orderFront(nil) }
    }

    func close() { panel.close() }

    /// The frame the extension asked for, its unspecified (NaN) parts filled in, kept on the screen.
    private static func placed(_ asked: CGRect, size: CGSize, over parent: NSWindow?) -> CGRect {
        func value(_ number: CGFloat, or fallback: CGFloat) -> CGFloat { number.isFinite ? number : fallback }
        let screen = (parent?.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let around = parent?.frame ?? screen
        let width = min(max(value(asked.width, or: size.width), 200), screen.width)
        let height = min(max(value(asked.height, or: size.height), 150), screen.height)
        let x = value(asked.minX, or: around.midX - width / 2)
        let y = value(asked.minY, or: around.midY - height / 2)
        return CGRect(x: min(max(x, screen.minX), screen.maxX - width),
                      y: min(max(y, screen.minY), screen.maxY - height), width: width, height: height)
    }

    // MARK: WKNavigationDelegate (popups only)

    /// Popups are written to be sized by their content. Some fill in late (a list from the network), so
    /// the window follows what's added in the first seconds, unless the user has resized it.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.navigationDelegate = nil
        Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(10)
            await self?.fitToPage(first: true)
            while self != nil, ContinuousClock.now < deadline {
                // Resolves with the page's next change, or fails when the window is gone.
                guard (try? await webView.callAsyncJavaScript("""
                    await new Promise((changed) => new MutationObserver((_, observer) => {
                      observer.disconnect();
                      setTimeout(changed, 50);
                    }).observe(document, { childList: true, subtree: true, characterData: true }));
                    return true;
                    """, contentWorld: .defaultClient)) != nil else { return }
                guard ContinuousClock.now < deadline else { return }
                await self?.fitToPage(first: false)
            }
        }
    }

    /// As narrow as the page goes, within reason, and as tall as it is at that width. The first time
    /// the window stays centred where it is; after that its top edge stays put.
    private func fitToPage(first: Bool) async {
        let measure = """
            const root = document.documentElement, before = root.style.width;
            root.style.width = "min-content";
            const width = Math.min(Math.max(Math.ceil(root.getBoundingClientRect().width), 320), 800);
            root.style.width = width + "px";
            const height = Math.ceil(Math.max(root.getBoundingClientRect().height, document.body?.scrollHeight ?? 0));
            root.style.width = before;
            return [width, height];
            """
        guard let size = try? await tab.view.callAsyncJavaScript(measure, contentWorld: .defaultClient) as? [Double],
              size.count == 2, !userResized else { return }
        let old = panel.frame
        let content = CGRect(x: 0, y: 0, width: size[0], height: min(max(size[1], 120), 700))
        let new = panel.frameRect(forContentRect: content).size
        guard new != old.size else { return }
        let y = first ? old.midY - new.height / 2 : old.maxY - new.height
        let asked = CGRect(x: old.midX - new.width / 2, y: y, width: new.width, height: new.height)
        panel.setFrame(Self.placed(asked, size: new, over: panel), display: true)
    }

    // MARK: NSWindowDelegate

    func windowWillStartLiveResize(_ notification: Notification) { userResized = true }

    func windowDidBecomeKey(_ notification: Notification) { if !isPopup { context.didFocusWindow(self) } }

    func windowWillClose(_ notification: Notification) {
        panel.parent?.removeChildWindow(panel)
        onClose?(self)
        onClose = nil
    }

    // MARK: WKWebExtensionWindow

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { [tab] }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { tab }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .popup }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    func frame(for context: WKWebExtensionContext) -> CGRect { panel.frame }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { panel.screen?.frame ?? .null }

    func setFrame(_ frame: CGRect, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        panel.setFrame(Self.placed(frame, size: panel.frame.size, over: panel.parent), display: true)
        completionHandler(nil)
    }

    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        panel.makeKeyAndOrderFront(nil)
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        close()
        completionHandler(nil)
    }

    /// Esc and ⌘W close this window. ⌘W would otherwise reach the menu and close the browser's tab.
    private final class Panel: NSPanel {
        override func cancelOperation(_ sender: Any?) { close() }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
               event.charactersIgnoringModifiers == "w" {
                close()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }
}

/// The one page in an `ExtensionWindow`, as the extension sees it.
final class ExtensionWindowTab: NSObject, WKWebExtensionTab, WKUIDelegate {
    let view: WKWebView
    fileprivate(set) weak var owner: ExtensionWindow?

    init(configuration: WKWebViewConfiguration) {
        view = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        view.isInspectable = true
        view.uiDelegate = self
    }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { owner }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { 0 }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { view }
    func title(for context: WKWebExtensionContext) -> String? { view.title }
    func url(for context: WKWebExtensionContext) -> URL? { view.url }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !view.isLoading }
    func isSelected(for context: WKWebExtensionContext) -> Bool { true }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        owner?.close()
        completionHandler(nil)
    }

    /// window.close()
    func webViewDidClose(_ webView: WKWebView) { owner?.close() }

    /// Links out of the extension (help pages and the like) open as browser tabs.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { Browser.shared.regularWindowController?.state.newTab(url: url) }
        return nil
    }
}
