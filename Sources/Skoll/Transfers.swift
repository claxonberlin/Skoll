import AppKit
import WebKit

// MARK: - Downloads

/// Settings ▸ General ▸ Downloads: where files go, and whether to ask each time.
enum DownloadSettings {
    /// A folder's path; nothing stored means ~/Downloads.
    static let folderKey = "settings.downloadsFolder"
    static let askKey = "settings.askWhereToSave"

    static var standardFolder: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }

    /// The chosen folder, or ~/Downloads while that's gone (deleted, or on a disk that isn't connected).
    static var folder: URL { folder(at: UserDefaults.standard.string(forKey: folderKey) ?? "") }

    static func folder(at path: String) -> URL {
        var isDirectory: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return standardFolder }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    static var asks: Bool { UserDefaults.standard.bool(forKey: askKey) }
}

/// One download, driven by WebKit's `WKDownload`. Files go where `DownloadSettings` says; macOS quarantines
/// them because the app sets `LSFileQuarantineEnabled`.
@Observable
final class DownloadItem: NSObject, Identifiable {
    enum State: Equatable { case running, paused, finished, failed }

    let id = UUID()
    var name: String
    var state: State = .running
    var received: Int64 = 0
    /// -1 while unknown (no Content-Length).
    var total: Int64 = -1
    var bytesPerSecond: Double = 0
    let startedAt = Date()
    @ObservationIgnored private(set) var destination: URL?
    @ObservationIgnored private var download: WKDownload?
    @ObservationIgnored private var resumeData: Data?
    @ObservationIgnored weak var tab: Tab?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var samples: [(time: Date, bytes: Int64)] = []
    @ObservationIgnored private var lastPublished = Date.distantPast

    init(_ download: WKDownload, tab: Tab) {
        self.name = download.originalRequest?.url?.lastPathComponent ?? "Download"
        self.tab = tab
        isPrivate = tab.isPrivate
        super.init()
        attach(download)
    }

    /// Downloaded in a private window.
    @ObservationIgnored private let isPrivate: Bool

    /// Open the file in its default app once it's downloaded (PDFs).
    @ObservationIgnored var opensWhenDone = false

    var fraction: Double? { total > 0 ? min(Double(received) / Double(total), 1) : nil }
    var canResume: Bool { resumeData != nil }

    var secondsLeft: Double? {
        guard state == .running, total > 0, bytesPerSecond > 1 else { return nil }
        return Double(total - received) / bytesPerSecond
    }

    private func attach(_ download: WKDownload) {
        self.download = download
        download.delegate = self
        // Progress changes far more often than the sidebar needs; publish about 4 times a second.
        observation = download.progress.observe(\.completedUnitCount, options: [.new]) { [weak self] progress, _ in
            let done = progress.completedUnitCount, total = progress.totalUnitCount
            Task { @MainActor in self?.progressed(done, of: total) }
        }
    }

    private func progressed(_ done: Int64, of total: Int64) {
        let now = Date()
        guard now.timeIntervalSince(lastPublished) >= 0.25 || (total > 0 && done >= total) else { return }
        lastPublished = now
        samples.append((now, done))
        samples.removeAll { now.timeIntervalSince($0.time) > 3 }
        if let first = samples.first, now.timeIntervalSince(first.time) > 0.5 {
            bytesPerSecond = Double(done - first.bytes) / now.timeIntervalSince(first.time)
        }
        received = done
        self.total = total > 0 ? total : -1
    }

    func pause() {
        guard state == .running, let download else { return }
        download.cancel { [weak self] data in
            Task { @MainActor in
                guard let self else { return }
                self.resumeData = data
                self.state = data == nil ? .failed : .paused
            }
        }
    }

    func resume() {
        guard let data = resumeData, let webView = tab?.makeWebViewIfNeeded() else { return }
        resumeData = nil
        state = .running
        samples.removeAll()
        Task {
            let download = await webView.resumeDownload(fromResumeData: data)
            attach(download)
        }
    }

    func cancel() {
        download?.cancel(nil)
        if let destination, state != .finished { try? FileManager.default.removeItem(at: destination) }
        tab?.removeDownload(self)
    }

    /// Takes a finished or failed download off the list; the file stays where it is.
    func dismiss() {
        tab?.removeDownload(self)
    }

    func showInFinder() {
        guard let destination else { return }
        NSWorkspace.shared.activateFileViewerSelecting([destination])
    }

    /// folder/name, or name (1), name (2)… if taken.
    private static func uniqueDestination(for suggested: String, in folder: URL) -> URL {
        let clean = suggested.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let base = (clean as NSString).deletingPathExtension, ext = (clean as NSString).pathExtension
        var candidate = folder.appending(path: clean.isEmpty ? "Download" : clean)
        var n = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appending(path: ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }

    /// Asks in a save panel on the tab's window. Nil when it's cancelled.
    private func askForDestination(suggested: URL) async -> URL? {
        let panel = NSSavePanel()
        panel.directoryURL = suggested.deletingLastPathComponent()
        panel.nameFieldStringValue = suggested.lastPathComponent
        panel.canCreateDirectories = true
        let window = Browser.shared.windowControllers.first { $0.state === tab?.windowState }?.window
        let answer = if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        // Its row's cancel button may have ended the download meanwhile.
        guard answer == .OK, let url = panel.url, tab?.downloads.contains(where: { $0 === self }) == true else { return nil }
        // The panel has asked about replacing; WebKit won't write over a file.
        try? FileManager.default.removeItem(at: url)
        return url
    }
}

extension DownloadItem: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        // A resumed download stays in the folder it started in, without asking again.
        let folder = destination?.deletingLastPathComponent() ?? DownloadSettings.folder
        var url = Self.uniqueDestination(for: suggestedFilename, in: folder)
        if destination == nil, DownloadSettings.asks {
            guard let chosen = await askForDestination(suggested: url) else {
                tab?.removeDownload(self)
                return nil
            }
            url = chosen
        }
        name = url.lastPathComponent
        destination = url
        if response.expectedContentLength > 0 { total = response.expectedContentLength }
        return url
    }

    func downloadDidFinish(_ download: WKDownload) {
        if total > 0 { received = total }
        state = .finished
        bytesPerSecond = 0
        // The file stays, but not the note of where it came from that Finder and Spotlight show.
        if isPrivate, let destination { removexattr(destination.path, "com.apple.metadata:kMDItemWhereFroms", 0) }
        observation = nil
        if opensWhenDone, let destination { NSWorkspace.shared.open(destination) }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        // Pausing also ends up here (as a cancel); pause() has already set the state.
        if state == .paused { return }
        self.resumeData = resumeData
        state = .failed
        bytesPerSecond = 0
    }
}

extension Tab {
    /// Takes over a download that started in this tab. A download that opened in a new, still
    /// empty tab (a link with target=_blank) goes to the tab that opened it, and the empty tab closes.
    /// `opensWhenDone`: a PDF, which opens in the Mac's PDF app once it has downloaded.
    func startDownload(_ download: WKDownload, opensWhenDone: Bool = false) {
        if webView?.backForwardList.currentItem == nil,
           let windowState, let index = windowState.tabs.firstIndex(where: { $0 === self }),
           let opener = self.opener ?? windowState.olderNeighbor(ofTabAt: index) {
            let item = DownloadItem(download, tab: opener)
            item.opensWhenDone = opensWhenDone
            opener.downloads.append(item)
            windowState.close(self)
            return
        }
        let item = DownloadItem(download, tab: self)
        item.opensWhenDone = opensWhenDone
        downloads.append(item)
    }

    func removeDownload(_ item: DownloadItem) {
        downloads.removeAll { $0 === item }
    }

    /// Every transfer of this tab, one sidebar row each, in the order they started.
    var transfers: [TransferEntry] {
        (downloads.map(TransferEntry.download) + uploads.map(TransferEntry.upload))
            .sorted { $0.startedAt < $1.startedAt }
    }

    /// From the tab's context menu: clears every transfer that's over. Active ones keep their rows.
    func clearFinishedTransfers() {
        downloads.removeAll { $0.state == .finished || $0.state == .failed }
        uploads.removeAll { $0.phase != .running }
    }
}

enum TransferEntry: Identifiable {
    case download(DownloadItem)
    case upload(UploadItem)

    var id: UUID {
        switch self {
        case .download(let item): item.id
        case .upload(let item): item.id
        }
    }

    var startedAt: Date {
        switch self {
        case .download(let item): item.startedAt
        case .upload(let item): item.startedAt
        }
    }

    /// Still going (or paused): its row offers cancel instead of the chevron.
    var isActive: Bool {
        switch self {
        case .download(let item): item.state == .running || item.state == .paused
        case .upload(let item): item.phase == .running
        }
    }
}

// MARK: - Uploads

/// One upload the page is making, as reported by `TransferBridge`.
@Observable
final class UploadItem: Identifiable {
    enum Phase: Equatable { case running, done, failed }

    let id = UUID()
    /// The page's own number for it (per document).
    let pageID: Int
    let startedAt = Date()
    var name: String?
    var sent: Int64 = 0
    var total: Int64 = 0
    var phase: Phase = .running
    @ObservationIgnored weak var tab: Tab?
    @ObservationIgnored var frame: WKFrameInfo?

    init(pageID: Int, tab: Tab) {
        self.pageID = pageID
        self.tab = tab
    }

    var fraction: Double { phase == .done ? 1 : total > 0 ? min(Double(sent) / Double(total), 1) : 0 }

    /// Aborts the request in the page, as the site's own cancel would; the site sees it fail.
    func cancel() {
        if let webView = tab?.webView {
            webView.evaluateJavaScript("window.__skollTransfer && window.__skollTransfer.cancel(\(pageID))",
                                       in: frame, in: TransferBridge.world) { _ in }
        }
        tab?.uploads.removeAll { $0 === self }
    }
}

/// Upload progress has no WebKit API. The web's standard source is `XMLHttpRequest.upload`'s
/// progress events (fetch() reports none), so a page-world hook watches those and the isolated
/// script reports them. Requests sending under 1 MB get no listener at all: they're API calls, not
/// uploads, and an upload listener would turn a cross-origin one into a CORS-preflighted request.
enum TransferBridge {
    static let world = WKContentWorld.world(name: "SkollTransfer")
    static let handlerName = "skollTransfer"
    private static let router = TransferMessageRouter()

    static func install(in controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: pageHook, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.addUserScript(WKUserScript(
            source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        controller.add(router, contentWorld: world, name: handlerName)
    }

    /// Page world: keeps the uploads (out of the page's reach) and passes their progress on as
    /// JSON in an attribute the isolated script reads (DOM events carry no data across worlds).
    /// Cancelling comes back the same way. A page faking these can only change its own rows.
    private static let pageHook = #"""
    (() => {
      if (window.__skollTransferHooked || !window.XMLHttpRequest) return;
      Object.defineProperty(window, "__skollTransferHooked", { value: true });
      const MIN_BYTES = 1024 * 1024;
      const active = new Map();   // xhr -> { id, name, loaded, total }
      let ended = [], nextId = 1, last = 0, timer = null;
      const root = () => document.documentElement;
      const report = () => {
        timer = null;
        last = Date.now();
        const uploads = [...active.values()].filter((u) => u.total >= MIN_BYTES);
        if (!root()) return;
        root().setAttribute("data-skoll-upload", JSON.stringify({ uploads, ended }));
        ended = [];
        document.dispatchEvent(new Event("skoll-transfer-upload"));
        root().removeAttribute("data-skoll-upload");
      };
      const schedule = () => {
        if (timer) return;
        timer = setTimeout(report, Math.max(0, 250 - (Date.now() - last)));
      };
      const fileName = (body) => {
        try {
          if (body instanceof File) return body.name;
          if (body instanceof FormData) {
            for (const value of body.values()) if (value instanceof File) return value.name;
          }
        } catch (e) {}
        return null;
      };
      document.addEventListener("skoll-transfer-cancel", () => {
        const id = Number(root() && root().getAttribute("data-skoll-cancel"));
        for (const [xhr, u] of active) if (u.id === id) { try { xhr.abort(); } catch (e) {} }
      });
      // Bytes the body will send, without reading it. Small or unknown bodies get no listener:
      // an upload listener makes a cross-origin request CORS-preflighted, which servers that
      // don't answer preflights (consent managers, analytics, APIs) then refuse.
      const bodySize = (body) => {
        try {
          if (body == null) return 0;
          if (body instanceof Blob) return body.size;
          if (body instanceof ArrayBuffer || ArrayBuffer.isView(body)) return body.byteLength;
          if (typeof body === "string") return body.length;
          if (body instanceof FormData) {
            let total = 0;
            for (const value of body.values()) total += value instanceof Blob ? value.size : String(value).length;
            return total;
          }
        } catch (e) {}
        return 0;
      };
      const proto = XMLHttpRequest.prototype;
      const send = proto.send;
      const patched = function (body) {
        if (bodySize(body) < MIN_BYTES) return send.apply(this, arguments);
        const xhr = this, name = fileName(body);
        const onProgress = (e) => {
          if (!e.lengthComputable) return;
          const u = active.get(xhr);
          if (u) { u.loaded = e.loaded; u.total = e.total; }
          else active.set(xhr, { id: nextId++, name, loaded: e.loaded, total: e.total });
          schedule();
        };
        // Over when the server has answered (the whole request, not just the sending).
        const onEnd = () => {
          xhr.upload.removeEventListener("progress", onProgress);
          const u = active.get(xhr);
          if (!u) return;
          active.delete(xhr);
          if (u.total >= MIN_BYTES) ended.push({ id: u.id, ok: xhr.status >= 200 && xhr.status < 300 });
          schedule();
        };
        try {
          xhr.upload.addEventListener("progress", onProgress);
          xhr.addEventListener("loadend", onEnd);
        } catch (e) {}
        return send.apply(this, arguments);
      };
      Object.defineProperty(patched, "name", { value: "send" });
      patched.toString = () => "function send() { [native code] }";
      proto.send = patched;
    })();
    """#

    private static let script = #"""
    (() => {
      if (window.__skollTransfer) return;
      const root = () => document.documentElement;
      document.addEventListener("skoll-transfer-upload", () => {
        const raw = root() && root().getAttribute("data-skoll-upload");
        if (!raw) return;
        try { webkit.messageHandlers.skollTransfer.postMessage(JSON.parse(raw)); } catch (e) {}
      });
      window.__skollTransfer = {
        cancel(id) {
          if (!root()) return;
          root().setAttribute("data-skoll-cancel", String(id));
          document.dispatchEvent(new Event("skoll-transfer-cancel"));
          root().removeAttribute("data-skoll-cancel");
        },
      };
    })();
    """#
}

private final class TransferMessageRouter: NSObject, WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let webView = message.webView,
              let tab = Browser.shared.windowControllers.lazy
                .flatMap({ $0.state.tabs }).first(where: { $0.webView === webView })
        else { return }
        let running = { (id: Int) in tab.uploads.first { $0.pageID == id && $0.phase == .running } }
        for entry in body["uploads"] as? [[String: Any]] ?? [] {
            guard let id = (entry["id"] as? NSNumber)?.intValue else { continue }
            let item: UploadItem
            if let existing = running(id) {
                item = existing
            } else {
                item = UploadItem(pageID: id, tab: tab)
                item.frame = message.frameInfo
                item.name = entry["name"] as? String
                tab.uploads.append(item)
            }
            item.sent = (entry["loaded"] as? NSNumber)?.int64Value ?? 0
            item.total = (entry["total"] as? NSNumber)?.int64Value ?? 0
        }
        // Finished uploads keep their row (Done or Failed) until the chevron clears them.
        // Ones cancelled from the row were removed already.
        for entry in body["ended"] as? [[String: Any]] ?? [] {
            guard let id = (entry["id"] as? NSNumber)?.intValue, let item = running(id) else { continue }
            item.phase = entry["ok"] as? Bool == true ? .done : .failed
        }
    }
}
