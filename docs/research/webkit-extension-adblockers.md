# Ad blockers as WebKit extensions

December 2026. Goal: content blockers that load in Skoll the way Bitwarden does — as a real
`WKWebExtension`, through public API — and a route that works for any extension later.

## The general route (any extension, not just blockers)

`WKWebExtension` has two public loaders, and both are valid:

| Loader | Source | Notes |
|---|---|---|
| `WKWebExtension(appExtensionBundle:)` | An installed Mac app's `*.appex` with extension point `com.apple.Safari.web-extension` | Updates come with the app (App Store). This is how Safari finds them. |
| `WKWebExtension(resourceBaseURL:)` | An unpacked folder (or one unzipped from a `.zip`) | Chrome/Firefox-style downloads, sideloading, dev builds. Skoll loads Bitwarden this way today, from inside its appex. |

So "Install extension" in Skoll can mean: (1) scan installed apps for Safari *web* extension
appexes and offer them, and (2) accept a folder or zip. Both are what Apple ships the API for.

What does **not** load, in any browser but Safari:

- **Safari content blockers** (`com.apple.Safari.content-blocker`): Safari asks the appex for a JSON
  rule list through a private host contract. No public API lets another app run them.
- **Legacy Safari App Extensions** (`com.apple.Safari.extension`): AppKit plugins tied to Safari.

## Ad blockers, checked

Installed on this Mac (scanned `/Applications`):

| Blocker | What it ships | Loads in Skoll? |
|---|---|---|
| AdGuard Mini | 6 content blockers + a legacy app extension | **No.** Native route instead (SafariConverterLib, already in Skoll; advanced rules still to do). |
| Wipr | 4 content blockers + "Wipr Extra" (MV2 web extension, DNR + content scripts) | **Partly.** Extra loads, but it's the cosmetic add-on; the main blocking lives in the content blockers. |

Not installed, researched:

| Blocker | What it ships | Loads in Skoll? |
|---|---|---|
| **uBlock Origin Lite** | MV3 web extension, declarativeNetRequest (DNR) rulesets + cosmetic/scriptlet content scripts. Free, open source (GPL). Safari app on the Mac App Store since Aug 2025. | **Yes, in principle.** Standard MV3, no native helper. Best candidate. |
| **Ghostery** | Safari web extension, DNR for requests + its own engine in content scripts for cosmetics. Open source. | **Yes, in principle.** Second candidate. |
| 1Blocker, Magic Lasso, AdBlock Pro | Content blockers | No. |
| AdGuard's MV3 extension (Chrome) | Chrome build | Same problems as before: Chrome-only APIs. |

## The open question: does WebKit enforce DNR outside Safari?

The whole blocker plan hinges on this, and it's unproven:

- **cmux** (a WebKit-based app hosting `WKWebExtensionController` on macOS 26) reports DNR rulesets
  load and report as enabled, yet matching requests still load — tested with a minimal rule and
  with uBlock Origin Lite's Safari build, no errors logged, no root cause found
  ([cmux #7340](https://github.com/manaflow-ai/cmux/issues/7340)). Their suspects: rules applied
  only to web views sharing the controller's data store; the background must run once first;
  compiled rules not persisted.
- WebKit bug 303800: in Safari, turning off content blockers also turns off DNR, so DNR runs on the
  content-blocker machinery ([bug 303800](https://bugs.webkit.org/show_bug.cgi?id=303800)).

Skoll is set up differently from what cmux describes: the extension controller uses the same data
store as the tabs, the controller is on every tab's configuration before the web view exists, and
the background page is started at load. So it may simply work here — but only a test can say.

## Result (tested 2026-12-10)

**DNR works in Skoll.** A minimal MV3 extension (`TestPages/dnr-extension`, one static ruleset),
loaded unpacked from `~/Library/Application Support/Skoll/Extensions`, blocked both rule matches on
`TestPages/dnr.html` (a local URL and `securepubads.g.doubleclick.net`), let `allowed.txt` and an
unlisted ad host through, and did the same after a relaunch. Skoll's internal blocking engine was
removed first, so the blocking came from the extension alone. The cmux failure doesn't apply here.

## Recommendation (as written before the test)

1. **DNR test (an hour).** Load a tiny MV3 test extension in Skoll with one DNR rule
   (e.g. block `||doubleclick.net^`) and a test page under `TestPages/` that requests that host.
   This answers the question for every DNR blocker at once.
2. **If DNR works:** load uBlock Origin Lite — from its App Store app's appex, exactly like
   Bitwarden — and make it a choice on the Content Blocking page. Then add the "installed Safari web
   extensions" scan so Ghostery, Wipr Extra and future extensions show up the same way.
3. **If DNR doesn't work:** extensions still run their cosmetic content scripts, and request
   blocking stays native: Skoll's own `WKContentRuleList` engine with AdGuard's filters (plus the
   advanced-rules work from `extensions-adguard-bitwarden.md`). Report the bug to WebKit.
4. AdGuard as an extension isn't on the table on the Mac; AdGuard's filters through Skoll's
   native engine is the AdGuard route either way.

## Sources

- [uBlock Origin Lite on the Mac App Store](https://apps.apple.com/app/ublock-origin-lite/id6745342698)
- [Michael Tsai: uBlock Origin Lite for Safari](https://mjtsai.com/blog/2025/08/06/ublock-origin-lite-for-safari/)
- [uBOL-home #52: Safari port discussion](https://github.com/uBlockOrigin/uBOL-home/issues/52)
- [Ghostery for Safari](https://www.ghostery.com/ghostery-ad-blocker-safari)
- [Ghostery: Manifest V3 perspective](https://www.ghostery.com/blog/manifest-v3-the-ghostery-perspective)
- [cmux #7340: DNR static rulesets not applied](https://github.com/manaflow-ai/cmux/issues/7340)
- [WebKit bug 303800](https://bugs.webkit.org/show_bug.cgi?id=303800)
