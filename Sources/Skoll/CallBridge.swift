import Foundation
import WebKit

/// What WebKit's public API can't tell or do for a call: whether the page is sharing the screen
/// (there's no display capture state), stopping that share, and leaving the call.
/// Same split as `MediaBridge`: a page-world hook that only holds references and reacts to events,
/// and an isolated-world script that talks to Skoll.
enum CallBridge {
    static let world = WKContentWorld.world(name: "SkollCall")
    static let handlerName = "skollCall"
    private static let router = CallMessageRouter()

    static func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: pageHook, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.addUserScript(WKUserScript(
            source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        controller.add(router, contentWorld: world, name: handlerName)
    }

    /// Runs a command in the frame that last reported, and in the main frame (calls almost always
    /// live there, but a frame may hold its own connections).
    static func send(_ command: String, to tab: Tab) {
        guard let webView = tab.webView else { return }
        let js = "window.__skollCall && window.__skollCall.\(command)"
        webView.evaluateJavaScript(js, in: nil, in: world) { _ in }
        if let frame = tab.callFrame, !frame.isMainFrame {
            webView.evaluateJavaScript(js, in: frame, in: world) { _ in }
        }
    }

    /// Page world. Screen shares and peer connections are kept in this closure, out of the page's
    /// reach; the isolated script only sees "sharing on/off" events and asks for actions by event.
    /// A page faking these events can only change its own tab's row.
    private static let pageHook = #"""
    (() => {
      if (window.__skollCallHooked) return;
      Object.defineProperty(window, "__skollCallHooked", { value: true });

      const disguise = (fn, name) => {
        Object.defineProperty(fn, "name", { value: name });
        fn.toString = () => "function " + name + "() { [native code] }";
        return fn;
      };

      // Screen shares: live video tracks from getDisplayMedia.
      const shares = new Set();
      let sharing = false;
      const update = () => {
        for (const t of shares) if (t.readyState === "ended") shares.delete(t);
        const now = shares.size > 0;
        if (now !== sharing) {
          sharing = now;
          document.dispatchEvent(new Event(now ? "skoll-call-screen-on" : "skoll-call-screen-off"));
        }
      };
      const devices = window.MediaDevices && MediaDevices.prototype;
      if (devices && devices.getDisplayMedia) {
        const getDisplayMedia = devices.getDisplayMedia;
        devices.getDisplayMedia = disguise(function () {
          return getDisplayMedia.apply(this, arguments).then((stream) => {
            for (const t of stream.getTracks()) {
              shares.add(t);
              t.addEventListener("ended", update);
            }
            update();
            return stream;
          });
        }, "getDisplayMedia");
      }
      // A page stopping its own track fires no "ended" event.
      const trackProto = window.MediaStreamTrack && MediaStreamTrack.prototype;
      if (trackProto) {
        const stop = trackProto.stop;
        trackProto.stop = disguise(function () {
          const result = stop.apply(this, arguments);
          if (shares.has(this)) update();
          return result;
        }, "stop");
      }
      document.addEventListener("skoll-call-stop-screen", () => {
        // Like the browser's own "Stop sharing": the track ends and the site hears "ended", so
        // its UI updates as if you'd stopped from the system picker.
        for (const t of shares) {
          try { t.stop(); t.dispatchEvent(new Event("ended")); } catch (e) {}
        }
        update();
      });

      // Peer connections that negotiated, so leaving can close them: the other side then sees
      // you leave at once instead of after a connection timeout.
      const peers = new Set();
      const pcProto = window.RTCPeerConnection && RTCPeerConnection.prototype;
      if (pcProto) {
        const setLocalDescription = pcProto.setLocalDescription;
        pcProto.setLocalDescription = disguise(function () {
          peers.add(new WeakRef(this));
          return setLocalDescription.apply(this, arguments);
        }, "setLocalDescription");
      }
      document.addEventListener("skoll-call-hang-up", () => {
        for (const t of shares) { try { t.stop(); } catch (e) {} }
        for (const ref of peers) {
          const pc = ref.deref();
          if (pc) { try { pc.close(); } catch (e) {} }
        }
        peers.clear();
        update();
      });
    })();
    """#

    private static let script = #"""
    (() => {
      if (window.__skollCall) return;
      const post = (screen) => {
        try { webkit.messageHandlers.skollCall.postMessage({ screen }); } catch (e) {}
      };
      document.addEventListener("skoll-call-screen-on", () => post(true));
      document.addEventListener("skoll-call-screen-off", () => post(false));
      // When you last clicked or typed in this page (real input only), so Skoll can tell a call
      // you rejoined yourself from one the site rejoined on its own after Leave.
      let lastInput = null;
      const noteInput = (e) => { if (e.isTrusted) lastInput = Date.now(); };
      for (const type of ["pointerdown", "keydown"]) window.addEventListener(type, noteInput, true);
      window.__skollCall = {
        stopScreen() { document.dispatchEvent(new Event("skoll-call-stop-screen")); },
        hangUp() { document.dispatchEvent(new Event("skoll-call-hang-up")); },
        inputSince(time) { return lastInput !== null && lastInput >= time; },
      };
    })();
    """#
}

/// Routes messages to the tab that owns the sending web view (see `MediaMessageRouter`).
private final class CallMessageRouter: NSObject, WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let webView = message.webView,
              let tab = Browser.shared.windowControllers.lazy
                .flatMap({ $0.state.tabs }).first(where: { $0.webView === webView })
        else { return }
        tab.callFrame = message.frameInfo
        tab.isSharingScreen = body["screen"] as? Bool ?? false
    }
}
