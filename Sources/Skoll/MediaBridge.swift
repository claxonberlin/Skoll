import Foundation
import WebKit

/// Playback state of the media element a tab is playing sound from.
struct MediaState: Equatable {
    var isPlaying: Bool
    var isMuted: Bool
    var time: Double
    var duration: Double       // 0 when unknown or a live stream
    var rate: Double
    var receivedAt: Date
    /// The site handles previous/next track itself (Media Session handlers).
    var canGoPrevious = false
    var canGoNext = false

    var canSeek: Bool { duration > 0 }

    /// Extrapolates between the page's ~4 Hz updates so the scrubber moves smoothly.
    func time(at date: Date) -> Double {
        guard isPlaying else { return time }
        let t = time + date.timeIntervalSince(receivedAt) * rate
        return canSeek ? min(t, duration) : t
    }
}

/// Watches `<audio>`/`<video>` in every frame from an isolated script world (pages can't see or
/// interfere with it) and controls them. WebKit's public API has no mute, position or change events.
enum MediaBridge {
    static let world = WKContentWorld.world(name: "SkollMedia")
    static let handlerName = "skollMedia"
    private static let router = MediaMessageRouter()

    static func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: pageHook, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.addUserScript(WKUserScript(
            source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        controller.add(router, contentWorld: world, name: handlerName)
    }

    /// Runs a control command in the frame that reported the media.
    static func send(_ command: String, to tab: Tab) {
        guard let webView = tab.webView else { return }
        webView.evaluateJavaScript("window.__skollMedia && window.__skollMedia.\(command)",
                                   in: tab.mediaFrame, in: world) { _ in }
    }

    /// Runs in the page's own world. Players like SoundCloud play through `new Audio()` elements
    /// that are never added to the document, so their events never reach a document listener.
    /// This hook announces every element that starts playing via an event whose `relatedTarget`
    /// is the element (DOM nodes cross script worlds), so the isolated script can listen on it.
    /// It carries no data and grants nothing: a page faking it can only show its own media row.
    private static let pageHook = #"""
    (() => {
      const proto = HTMLMediaElement.prototype;
      if (proto.play.__skoll) return;
      const play = proto.play;
      const announce = (el) => {
        try { document.dispatchEvent(new MouseEvent("skoll-media-element", { relatedTarget: el })); } catch (e) {}
      };
      const patched = function () { announce(this); return play.apply(this, arguments); };
      Object.defineProperty(patched, "__skoll", { value: true });
      Object.defineProperty(patched, "name", { value: "play" });
      patched.toString = () => "function play() { [native code] }";
      proto.play = patched;

      // Media Session: sites (YouTube, Spotify, SoundCloud…) register what their own previous/next
      // track do. Note which ones are registered and announce changes; run a handler when the
      // isolated script asks. The handlers stay in this closure, out of the page's reach.
      const session = window.MediaSession && MediaSession.prototype;
      if (session && session.setActionHandler && !session.setActionHandler.__skoll) {
        const setActionHandler = session.setActionHandler;
        const handlers = {};
        const skippable = ["previoustrack", "nexttrack"];
        const patchedSet = function (action, handler) {
          const result = setActionHandler.apply(this, arguments);
          if (skippable.includes(action)) {
            handlers[action] = typeof handler === "function" ? handler : null;
            document.dispatchEvent(new Event("skoll-ms-" + action + (handlers[action] ? "-on" : "-off")));
          }
          return result;
        };
        Object.defineProperty(patchedSet, "__skoll", { value: true });
        Object.defineProperty(patchedSet, "name", { value: "setActionHandler" });
        patchedSet.toString = () => "function setActionHandler() { [native code] }";
        session.setActionHandler = patchedSet;
        for (const action of skippable) {
          document.addEventListener("skoll-ms-invoke-" + action, () => {
            const handler = handlers[action];
            if (handler) { try { handler.call(navigator.mediaSession, { action }); } catch (e) {} }
          });
        }
      }
    })();
    """#

    /// Only media that actually played with sound counts, so muted autoplay hero videos
    /// don't turn tabs into media tabs.
    private static let script = #"""
    (() => {
      if (window.__skollMedia) return;
      let current = null;
      let lastSent = 0;
      // Which Media Session skip actions the page has registered (announced by the page hook).
      const skip = { previoustrack: false, nexttrack: false };
      for (const action of Object.keys(skip)) {
        for (const state of ["on", "off"]) {
          document.addEventListener("skoll-ms-" + action + "-" + state, () => {
            if (skip[action] === (state === "on")) return;
            skip[action] = state === "on";
            post(true, "session");
          });
        }
      }
      const audible = (m) => !m.paused && !m.ended && !m.muted && m.volume > 0;

      // Which media earns a media row. Sites play short UI sounds (Discord, Slack, games) that
      // shouldn't flash controls, so: media with a known length of 30 s or more qualifies at once;
      // anything else (short sounds, live streams, unknown length) after 3 s of continuous audible
      // playback. Never call audio (a MediaStream from WebRTC): the call row covers calls.
      const LONG_MEDIA = 30, MIN_PLAYED_MS = 3000;
      const qualified = new WeakSet();
      const audibleSince = new WeakMap();
      const track = (m) => {
        if (!audible(m)) { audibleSince.delete(m); return; }
        if (!audibleSince.has(m)) audibleSince.set(m, performance.now());
      };
      const qualifies = (m) => {
        if (qualified.has(m)) return true;
        if (m.srcObject instanceof MediaStream) return false;
        const long = Number.isFinite(m.duration) && m.duration >= LONG_MEDIA;
        const since = audibleSince.get(m);
        const played = since !== undefined && performance.now() - since >= MIN_PLAYED_MS;
        if (!long && !played) return false;
        qualified.add(m);
        return true;
      };

      const post = (force, type) => {
        if (!current) return;
        const now = performance.now();
        if (!force && now - lastSent < 250) return;
        lastSent = now;
        const m = current;
        try {
          webkit.messageHandlers.skollMedia.postMessage({
            playing: !m.paused && !m.ended,
            muted: m.muted || m.volume === 0,
            time: m.currentTime || 0,
            duration: Number.isFinite(m.duration) ? m.duration : 0,
            rate: m.playbackRate || 1,
            event: type,
            previous: skip.previoustrack,
            next: skip.nexttrack,
          });
        } catch (e) {}
      };

      const onEvent = (e) => {
        const m = e.target;
        if (!(m instanceof HTMLMediaElement)) return;
        track(m);
        // The qualifying element making sound becomes current (timeupdate, ~4 Hz while playing,
        // re-checks short and live media until it has played long enough).
        if (m !== current && audible(m) && qualifies(m)) current = m;
        if (m === current) post(e.type !== "timeupdate", e.type);
      };

      const types = ["play", "playing", "pause", "ended", "volumechange", "durationchange",
                     "seeked", "loadedmetadata", "ratechange", "timeupdate"];
      for (const type of types) {
        document.addEventListener(type, onEvent, true);   // media events don't bubble; capture them
      }

      // Elements whose events don't reach the document (e.g. `new Audio()`), announced by the
      // page-world hook: listen on the element itself.
      const watched = new WeakSet();
      document.addEventListener("skoll-media-element", (e) => {
        const m = e.relatedTarget;
        // Skip elements in the document itself (the document listeners see those); keep detached
        // ones and ones inside shadow roots, whose events never reach the document.
        if (!(m instanceof HTMLMediaElement) || watched.has(m) || m.getRootNode() === document) return;
        watched.add(m);
        for (const type of types) m.addEventListener(type, onEvent);
      }, true);

      window.__skollMedia = {
        toggle() { if (current) current.paused ? current.play() : current.pause(); },
        mute() { if (current) current.muted = !current.muted; },
        previous() { document.dispatchEvent(new Event("skoll-ms-invoke-previoustrack")); },
        next() { document.dispatchEvent(new Event("skoll-ms-invoke-nexttrack")); },
        seek(fraction) {
          if (current && Number.isFinite(current.duration)) current.currentTime = fraction * current.duration;
        },
      };
    })();
    """#
}

/// One handler for all web views (popups share their opener's content controller); routes
/// messages to the tab that owns the sending web view.
private final class MediaMessageRouter: NSObject, WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let webView = message.webView,
              let tab = Browser.shared.windowControllers.lazy
                .flatMap({ $0.state.tabs }).first(where: { $0.webView === webView })
        else { return }
        let playing = body["playing"] as? Bool ?? false
        // Playback starting again means the media belongs to the page that's showing now.
        if let event = body["event"] as? String, event == "play" || event == "playing" {
            tab.mediaIsLeftOver = false
        }
        if tab.mediaIsLeftOver, !playing {
            tab.media = nil
            return
        }
        tab.mediaFrame = message.frameInfo
        tab.media = MediaState(
            isPlaying: playing,
            isMuted: body["muted"] as? Bool ?? false,
            time: body["time"] as? Double ?? 0,
            duration: body["duration"] as? Double ?? 0,
            rate: body["rate"] as? Double ?? 1,
            receivedAt: Date(),
            canGoPrevious: body["previous"] as? Bool ?? false,
            canGoNext: body["next"] as? Bool ?? false
        )
    }
}
