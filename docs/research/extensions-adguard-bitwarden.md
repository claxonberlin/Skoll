# Getting AdGuard and Bitwarden truly working in Skoll

Researched 2026-12-10. Sources at the end.

## Summary

The two need different routes:

- **AdGuard:** not as an extension. AdGuard doesn't ship a WebKit web extension. AdGuard Mini (installed here) is Safari content blockers plus a legacy Safari *App* Extension (`com.apple.Safari.extension`), which no third-party browser can load. The Chrome MV3 build is what failed before: it leans on Chrome-only APIs. Instead, Skoll can do natively what AdGuard Mini does inside Safari, using AdGuard's own libraries. Skoll already does the first half.
- **Bitwarden:** as a real web extension, through WebKit's public `WKWebExtension` API (macOS 15.4+), loading Bitwarden's **Safari build**. That build is written for WebKit and ships inside the installed `/Applications/Bitwarden.app`.

## AdGuard: finish the native route

What AdGuard Mini does in Safari:
1. Its filters and user rules are converted by **SafariConverterLib** into (a) content-blocker JSON and (b) "advanced rules" that Safari can't express: scriptlets (`#%#//scriptlet`), extended CSS (`#?#`), `$jsinject`, and complex cosmetic rules.
2. A Safari extension asks the app, per page, which advanced rules apply, then applies them in the page with AdGuard's JS (`advanced-script.js` in AdGuard Mini's PopupExtension).

Skoll already does step (a) (`ContentBlocker.swift` → `WKContentRuleList`). Missing is (b), which is what makes YouTube ads, anti-adblock walls and many cosmetic leftovers go away. SafariConverterLib 3.0+ provides all of it, and Skoll is on 4.3.2 (latest 4.3.4):

- Swift: `ContentBlockerConverter().convertArray(rules:…, advancedBlocking: true)` → `ConversionResult.advancedRulesText`
- Swift: `WebExtension.shared(groupID:)` → `buildFilterEngine(rules:)` once, then `lookup(pageUrl:topUrl:)` per page/frame → `Configuration { css, extendedCss, js, scriptlets }`
- JS (npm `@adguard/safari-extension`, bundles `@adguard/scriptlets` + `@adguard/extended-css`): `ContentScript.applyConfiguration(configuration)`, plus `setupDelayedEventDispatcher` for scriptlet timing.

For Skoll: bundle `ContentScript` as a document-start `WKUserScript` in all frames, in an isolated content world (like the existing bridges). It asks a `WKScriptMessageHandlerWithReply` for its configuration, and Swift answers from `lookup`. Only the transport differs from Safari; the converter, engine and in-page code are AdGuard's own.

Caveats:
- `WebExtension.shared(groupID:)` expects an app-group container. Skoll would need a writable shared location; check whether the API takes a plain directory or needs a thin wrapper around `FilterEngine`.
- Scriptlets injected via a message round trip can run a little late (AdGuard notes Safari has the same delay). Their delayed event dispatcher exists for this.

What you don't get: AdGuard Mini's own settings (its filter choices, its user rules) don't carry over automatically. They live in AdGuard's app-group container, which macOS guards with a "Skoll wants to access data from other apps" prompt. Skoll keeps its own filter choices and user rules, and the element picker already writes those.

Estimate: about a day.

## Bitwarden: WKWebExtension with the Safari build

### The extension
The installed `/Applications/Bitwarden.app/Contents/PlugIns/safari.appex/Contents/Resources` holds Bitwarden 2026.11.0's Safari build: **Manifest V2, persistent background page** (`background.html`), popup at `popup/index.html`. Permissions: `<all_urls>`, tabs, storage, contextMenus, alarms, idle, clipboard, webNavigation, webRequest, nativeMessaging.

Skoll can load it straight from there (`WKWebExtension(resourceBaseURL:)`). It then updates whenever Bitwarden.app updates. The other option is building `apps/browser` (`npm run build:safari`) from Bitwarden's GPL-3.0 source.

### What WebKit does and what Skoll must provide
WebKit runs the extension: background page, content scripts, `storage`, `runtime`, messaging, `scripting`, `declarativeNetRequest`. Skoll supplies the browser around it:

| Piece | API | Work in Skoll |
|---|---|---|
| Controller | `WKWebExtensionController`, set on every tab's `WKWebViewConfiguration.webExtensionController` | Small |
| Tabs | `Tab` conforms to `WKWebExtensionTab` (34 methods, most optional: url, title, webView, activate, close, load…) | Medium |
| Windows | `WindowState` conforms to `WKWebExtensionWindow` (11 methods) | Small |
| Delegate | `openWindowsFor`, `focusedWindowFor`, `openNewTabUsing`, `openOptionsPageFor` | Small |
| Toolbar popup | `didUpdate action`, `presentActionPopup` → show `WKWebExtensionAction.popupWebView` in a popover. Ties in with the existing Passwords provider menu | Medium |
| Permissions | `promptForPermissions…`, `…ToAccess URLs`, `…MatchPatterns` | Small (one sheet) |
| Native messaging | `sendMessage:toApplicationWithIdentifier:` arrives in **Skoll**, not in Bitwarden's appex | Small, see below |
| Context menus | Extension menu items (`WKWebExtensionContext` menu items) added to the page's right-click menus | Small; must also go into the page-background menu (`TabWebView`) |
| Commands | `WKWebExtensionCommand` (e.g. ⌘⇧L autofill) | Small |

### Native messaging
In Safari, Bitwarden's `sendNativeMessage` reaches its own `SafariWebExtensionHandler.swift`. That handler covers clipboard read/write, file downloads (save panel), showing the popover, and **biometric unlock**. It isn't a link to the desktop app. In Skoll those messages arrive at Skoll's delegate, so Skoll would handle the same commands:
- Clipboard, download, popover: easy to do in Skoll.
- **Biometrics: not possible.** The keys sit in Bitwarden's keychain access group, which Skoll can't read. Unlock works with the master password or a PIN instead.

Login, master-password unlock, vault sync, autofill and the password generator are all extension JS and don't depend on native messaging.

### Passkeys
Bitwarden implements passkeys inside the extension by intercepting `navigator.credentials` in the page. So passkeys stored *in Bitwarden* should work without the Apple entitlement Skoll lacks. iCloud Keychain passkeys still won't.

### Risks
- Bitwarden says only Safari is supported among WebKit browsers. Orion is a WebKit browser built the same way, and Bitwarden works there. Past Orion bugs came from using Bitwarden's *Chrome* build (missing `Symbol.dispose`) or a stale bundled copy; the Safari build from the installed app avoids both.
- Persistent background pages: WebKit can reject them where the platform doesn't allow them (`InvalidBackgroundPersistence`). macOS Safari still runs Bitwarden's, so this should pass on macOS. That's the first thing a spike would check.
- Earlier, the AdGuard MV3 popup rendered blank. That was the Chrome build calling Chrome-only APIs, not WebKit failing to render popups.

Estimate: a spike to load Bitwarden and open its popup takes a few hours. A full integration (tabs, windows, popups, permissions, native messaging, menus, commands) takes several days.

## Recommended order
1. **Bitwarden spike:** controller + load from Bitwarden.app + popup + minimal tab/window conformance. Tells us within hours whether the background page loads and you can log in.
2. **AdGuard advanced rules** in parallel or right after (independent code).
3. Finish Bitwarden: native messaging, permissions, context menu items, commands, the Passwords menu showing Bitwarden's real popup.

## Sources
- WebKit, Safari 18.4 features (WKWebExtension for WebKit browsers): https://webkit.org/blog/16574/webkit-features-in-safari-18-4/
- macOS 27.2 SDK headers: `WebKit.framework/Headers/WKWebExtension*.h`
- SafariConverterLib README, Extension/README, changelog: https://github.com/AdguardTeam/SafariConverterLib
- AdGuard Mini Safari extensions: https://adguard.com/kb/adguard-mini-for-mac/extensions/
- Bitwarden clients repo (`apps/browser`, `src/safari/safari/SafariWebExtensionHandler.swift`, GPL-3.0): https://github.com/bitwarden/clients
- Bitwarden browser build docs: https://contributing.bitwarden.com/getting-started/clients/browser/
- Orion issues: https://github.com/bitwarden/clients/issues/15903, https://github.com/bitwarden/clients/issues/24953
- Orion extension support (review): https://supasidebar.com/blog/orion-browser-mac-review-2026
