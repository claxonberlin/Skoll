import AppKit
import Foundation

/// Site icons for Skoll's own pages (favorites, bookmarks, history…), fetched from each site itself
/// with a cookieless session, never from a third-party icon service. The best icon wins: an
/// apple-touch-icon (big enough for a New Tab tile), then the largest one the homepage links to,
/// then /favicon.ico. Kept in ~/Library/Application Support/Skoll/Icons; sites without one are
/// asked again after a week.
final class IconStore {
    static let shared = IconStore()

    struct Icon {
        let data: Data
        let mime: String
    }

    private var memory: [String: Icon] = [:]
    private var missing: Set<String> = []
    private var loading: [String: Task<Icon?, Never>] = [:]
    /// At most a few sites at once, so a page full of new icons doesn't flood the network.
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private static let concurrency = 6
    private static let retryAfter: TimeInterval = 7 * 86_400

    private let directory: URL = {
        let dir = URL.applicationSupportDirectory.appending(path: "Skoll/Icons", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    func icon(for host: String) async -> Icon? {
        guard Self.isValidHost(host) else { return nil }
        if let icon = memory[host] { return icon }
        if missing.contains(host) { return historyIcon(host) }
        if let task = loading[host] { return await task.value }
        let task = Task { await self.load(host) }
        loading[host] = task
        let icon = await task.value
        loading[host] = nil
        return icon
    }

    /// A small cached image for menus (Bookmarks menu), if the icon was fetched before.
    func cachedImage(for host: String) -> NSImage? {
        if let icon = memory[host] { return NSImage(data: icon.data) }
        guard let data = try? Data(contentsOf: directory.appending(path: host)) else { return nil }
        return NSImage(data: data)
    }

    private func load(_ host: String) async -> Icon? {
        let file = directory.appending(path: host)
        let marker = directory.appending(path: host + ".none")
        if let data = try? Data(contentsOf: file), let mime = Self.mime(of: data) {
            let icon = Icon(data: data, mime: mime)
            memory[host] = icon
            return icon
        }
        if let date = (try? FileManager.default.attributesOfItem(atPath: marker.path))?[.modificationDate] as? Date,
           Date().timeIntervalSince(date) < Self.retryAfter {
            missing.insert(host)
            return historyIcon(host)
        }

        await acquire()
        let data = await Self.fetch(host)
        release()

        if let data, let mime = Self.mime(of: data) {
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.removeItem(at: marker)
            let icon = Icon(data: data, mime: mime)
            memory[host] = icon
            return icon
        }
        try? Data().write(to: marker)
        missing.insert(host)
        return historyIcon(host)
    }

    /// The small icon History saved when the site was visited, if any.
    private func historyIcon(_ host: String) -> Icon? {
        guard let png = History.shared.sites[host]?.icon else { return nil }
        return Icon(data: png, mime: "image/png")
    }

    private func acquire() async {
        if active < Self.concurrency {
            active += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { active -= 1 } else { waiting.removeFirst().resume() }
    }

    // MARK: Fetching

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            "Accept-Language": "en",
        ]
        return URLSession(configuration: config)
    }()

    @concurrent
    private nonisolated static func fetch(_ host: String) async -> Data? {
        guard let base = URL(string: "https://\(host)/") else { return nil }
        // 1. The touch icon at the usual place: big, square, made for tiles.
        if let data = await image(at: base.appending(path: "apple-touch-icon.png"), minSize: 57) { return data }
        // 2. The icons the homepage links to, biggest first.
        if let (html, pageURL) = await page(base) {
            for candidate in iconLinks(in: html, base: pageURL).prefix(3) {
                if let data = await image(at: candidate, minSize: 16) { return data }
            }
        }
        // 3. The classic favicon.
        return await image(at: base.appending(path: "favicon.ico"), minSize: 16)
    }

    private nonisolated static func page(_ url: URL) async -> (String, URL)? {
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        let head = data.prefix(400_000)
        let html = String(decoding: head, as: UTF8.self)
        return (html, http.url ?? url)
    }

    private nonisolated static func image(at url: URL, minSize: CGFloat) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              data.count > 60, data.count < 2_000_000, let mime = mime(of: data) else { return nil }
        if mime == "image/svg+xml" { return data }
        guard let image = NSImage(data: data),
              let rep = image.representations.max(by: { $0.pixelsWide < $1.pixelsWide }),
              CGFloat(rep.pixelsWide) >= minSize else { return nil }
        return data
    }

    /// `<link rel="…icon…" href sizes>` tags, best first: the largest declared size, apple-touch-icons
    /// counted as 180 when they don't say, SVG as large, plain icons as 32. Mask icons are skipped
    /// (they're one-color silhouettes).
    private nonisolated static func iconLinks(in html: String, base: URL) -> [URL] {
        let tags = html.matches(of: /<link\b[^>]*>/.ignoresCase())
        var found: [(URL, Int)] = []
        for tag in tags {
            let text = String(tag.output)
            guard let rel = attribute("rel", in: text)?.lowercased(), rel.contains("icon"), !rel.contains("mask"),
                  let href = attribute("href", in: text), let url = URL(string: href, relativeTo: base)?.absoluteURL,
                  url.scheme == "https" || url.scheme == "http" else { continue }
            var score = rel.contains("apple-touch") ? 180 : 32
            if let sizes = attribute("sizes", in: text), let size = sizes.split(separator: "x").first.flatMap({ Int($0) }) {
                score = size
            } else if url.pathExtension.lowercased() == "svg" || attribute("type", in: text)?.contains("svg") == true {
                score = 150
            }
            found.append((url, min(score, 512)))
        }
        return found.sorted { $0.1 > $1.1 }.map(\.0)
    }

    private nonisolated static func attribute(_ name: String, in tag: String) -> String? {
        guard let regex = try? Regex("\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))").ignoresCase(),
              let match = tag.firstMatch(of: regex) else { return nil }
        for index in [2, 3, 4] {
            if let value = match.output[index].substring { return String(value).replacingOccurrences(of: "&amp;", with: "&") }
        }
        return nil
    }

    /// Sniffed from the bytes: servers often send icons with the wrong type.
    nonisolated static func mime(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 4 else { return nil }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.starts(with: [0x00, 0x00, 0x01, 0x00]) { return "image/x-icon" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        if bytes.count >= 12, bytes.starts(with: [0x52, 0x49, 0x46, 0x46]), bytes[8...11].elementsEqual([0x57, 0x45, 0x42, 0x50]) { return "image/webp" }
        let text = String(decoding: data.prefix(512), as: UTF8.self).lowercased()
        if text.contains("<svg") { return "image/svg+xml" }
        return nil
    }

    private static func isValidHost(_ host: String) -> Bool {
        !host.isEmpty && host.count < 200 && host.contains(".")
            && host.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
    }
}
