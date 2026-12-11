import WebKit

/// Find in page with standard DOM APIs, from an isolated script world (the page can't see it).
/// WebKit's own `find` can't count matches and always draws its yellow highlight, so this searches
/// the text nodes itself. WebKit draws the matches through the CSS Custom Highlight API as an
/// orange marker (solid with white text for the current one, a light tint for the rest), so they
/// scroll and reflow with the text.
enum FindBridge {
    static let world = WKContentWorld.world(name: "SkollFind")

    enum Mode: String {
        /// Typing: stay on the current match while it still matches.
        case type
        case next
        case previous
        /// A new document: start again from what's on screen.
        case restart
    }

    struct Result {
        let count: Int
        let index: Int
    }

    static func run(_ query: String, mode: Mode, in webView: WKWebView) async -> Result? {
        let body = installer + "return window.__skollFind.run(q, mode);"
        guard let value = try? await webView.callAsyncJavaScript(
            body, arguments: ["q": query, "mode": mode.rawValue], in: nil, contentWorld: world),
            let dict = value as? [String: Any],
            let count = (dict["count"] as? NSNumber)?.intValue
        else { return nil }
        return Result(count: count, index: (dict["index"] as? NSNumber)?.intValue ?? -1)
    }

    static func clear(in webView: WKWebView) {
        webView.evaluateJavaScript("window.__skollFind && window.__skollFind.clear()",
                                   in: nil, in: world, completionHandler: nil)
    }

    /// Defines `window.__skollFind` in the isolated world once per document.
    private static let installer = #"""
    if (!window.__skollFind) window.__skollFind = (() => {
      const MAX_DRAWN = 1000;
      let matches = [], current = -1, style = null;
      // Names unlikely to clash with a page's own highlights.
      const ALL = 'skoll-find-all', CURRENT = 'skoll-find-current';
      const supported = !!(window.CSS && CSS.highlights && window.Highlight);
      const escape = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      const skip = /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|TEXTAREA|SELECT|OPTION)$/;

      function collect(q) {
        const list = [];
        let total = 0;
        if (!q || !document.body) return { list, total };
        const re = new RegExp(escape(q), 'gi');
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
          acceptNode(n) {
            const p = n.parentElement;
            return !p || skip.test(p.tagName) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
          }
        });
        for (let n; (n = walker.nextNode());) {
          re.lastIndex = 0;
          let m, checked = false;
          while ((m = re.exec(n.data))) {
            if (!checked) {
              checked = true;
              const p = n.parentElement;
              if (p.checkVisibility && !p.checkVisibility({ visibilityProperty: true })) break;
            }
            total++;
            if (list.length < MAX_DRAWN) {
              const r = document.createRange();
              r.setStart(n, m.index);
              r.setEnd(n, m.index + m[0].length);
              list.push(r);
            }
          }
        }
        return { list, total };
      }

      // r's start compared to p's start: -1 before, 0 same, 1 after (null if p went away).
      function compare(r, p) {
        try { return r.compareBoundaryPoints(Range.START_TO_START, p); } catch (e) { return null; }
      }

      function reveal(r) {
        let rect = r.getBoundingClientRect();
        const out = b => b.top < 0 || b.bottom > innerHeight || b.left < 0 || b.right > innerWidth;
        if (!out(rect)) return;
        const el = r.startContainer.parentElement;
        if (el) el.scrollIntoView({ block: 'nearest', inline: 'nearest' });
        rect = r.getBoundingClientRect();
        if (out(rect)) scrollBy(0, rect.top - innerHeight / 2);
      }

      // A marker: the current match solid orange with white text, the others a light orange tint.
      // Only background and text colour, which WebKit paints (and repaints) like a text selection.
      const CSS_TEXT =
        `::highlight(${ALL}) { background-color: rgba(255,149,0,0.28); }` +
        `::highlight(${CURRENT}) { background-color: rgb(240,112,0); color: white; }`;
      // One pair of highlights for the document's lifetime, updated in place.
      const all = supported ? new Highlight() : null, cur = supported ? new Highlight() : null;
      if (cur) cur.priority = 1;

      // The ::highlight styles, put back if the page removed them.
      function ensureStyle() {
        if (style && style.isConnected) return;
        style = document.createElement('style');
        style.textContent = CSS_TEXT;
        (document.head || document.documentElement).appendChild(style);
      }

      function draw() {
        if (!supported) return;
        all.clear();
        cur.clear();
        matches.forEach((r, i) => (i === current ? cur : all).add(r));
        if (!matches.length) return;
        ensureStyle();
        if (!CSS.highlights.has(ALL)) CSS.highlights.set(ALL, all);
        if (!CSS.highlights.has(CURRENT)) CSS.highlights.set(CURRENT, cur);
      }

      return {
        run(q, mode) {
          const prev = mode === 'restart' ? null : matches[current];
          const { list, total } = collect(q);
          matches = list;
          if (!list.length) { current = -1; draw(); return { count: total, index: -1 }; }
          let idx = -1;
          const fresh = !prev || compare(list[0], prev) === null;
          if (fresh) {
            // First match at or below the top of the window.
            idx = list.findIndex(r => r.getBoundingClientRect().bottom >= 0);
            if (mode === 'previous') idx = (idx <= 0 ? list.length : idx) - 1;
          } else if (mode === 'next') {
            idx = list.findIndex(r => compare(r, prev) > 0);
          } else if (mode === 'previous') {
            for (let i = list.length - 1; i >= 0; i--) if (compare(list[i], prev) < 0) { idx = i; break; }
            if (idx < 0) idx = list.length - 1;
          } else {
            idx = list.findIndex(r => compare(r, prev) >= 0);
          }
          if (idx < 0) idx = 0;
          current = idx;
          reveal(list[idx]);
          draw();
          return { count: total, index: idx };
        },
        clear() {
          matches = []; current = -1;
          if (supported) {
            all.clear(); cur.clear();
            CSS.highlights.delete(ALL); CSS.highlights.delete(CURRENT);
          }
          if (style) style.remove();
          style = null;
        }
      };
    })();

    """#
}
