import AppKit
import Foundation

/// Visited sites, one entry per domain (no paths, so no record of which pages were read), used
/// for URL field suggestions and the History page. Stored in
/// ~/Library/Application Support/Skoll/history.json.
@Observable
final class History {
    static let shared = History()
    static var fileLocation: URL { fileURL }

    struct Site: Codable, Identifiable {
        var host: String          // "github.com", without "www."
        var scheme: String
        var visits: Int
        var lastVisit: Date
        var icon: Data?           // 32×32 PNG
        /// Visits per day ("2026-12-06": 4) for the last few months; nil in files from before.
        var daily: [String: Int]?
        var id: String { host }
        var url: URL? { URL(string: "\(scheme)://\(host)/") }
    }

    struct Suggestion: Identifiable {
        let site: Site
        /// Indices into `site.host` of the characters that matched, for highlighting.
        let matched: Set<Int>
        let score: Double
        var id: String { site.host }
    }

    private(set) var sites: [String: Site] = [:]
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var icons: [String: NSImage] = [:]

    private static let fileURL: URL = {
        let dir = URL.applicationSupportDirectory.appending(path: "Skoll", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "history.json")
    }()

    init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let list = try? JSONDecoder().decode([Site].self, from: data) {
            sites = Dictionary(list.map { ($0.host, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    // MARK: Recording

    func recordVisit(_ url: URL?) {
        guard let url, let host = Self.normalizedHost(url), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        var site = sites[host] ?? Site(host: host, scheme: scheme, visits: 0, lastVisit: .now)
        site.visits += 1
        site.lastVisit = .now
        site.daily?[Self.dayKey(.now), default: 0] += 1
        if site.daily == nil { site.daily = [Self.dayKey(.now): 1] }
        if scheme == "https" { site.scheme = scheme }
        sites[host] = site
        scheduleSave()
    }

    func setIcon(_ image: NSImage, for url: URL?) {
        guard let url, let host = Self.normalizedHost(url), sites[host] != nil,
              let png = Self.thumbnailPNG(image) else { return }
        sites[host]?.icon = png
        icons[host] = nil
        scheduleSave()
    }

    func icon(for site: Site) -> NSImage? {
        if let cached = icons[site.host] { return cached }
        guard let data = site.icon, let image = NSImage(data: data) else { return nil }
        icons[site.host] = image
        return image
    }

    func clear() {
        sites = [:]
        icons = [:]
        pendingSave?.cancel()
        try? FileManager.default.removeItem(at: Self.fileURL)
    }

    func remove(hosts: Set<String>) {
        for host in hosts { sites[host] = nil; icons[host] = nil }
        scheduleSave()
    }

    /// Forgets the visits of the last `days` days (1 = today).
    func clear(lastDays days: Int) {
        let cutoff = Self.dayKey(Calendar.current.date(byAdding: .day, value: -(max(days, 1) - 1), to: .now) ?? .now)
        forgetDays { $0 >= cutoff }
    }

    /// Forgets one day ("2026-12-06").
    func clear(day: String) {
        forgetDays { $0 == day }
    }

    /// Takes the matching days out of every site. Sites left without visits go; the others fall
    /// back to their latest remaining day.
    private func forgetDays(where matches: (String) -> Bool) {
        for (host, var site) in sites {
            let lastKey = Self.dayKey(site.lastVisit)
            var daily = site.daily ?? [lastKey: site.visits]
            let removed = daily.filter { matches($0.key) }
            guard !removed.isEmpty else { continue }
            for key in removed.keys { daily[key] = nil }
            site.visits -= removed.values.reduce(0, +)
            guard site.visits > 0, let latest = daily.keys.max(), let day = Self.date(fromKey: latest) else {
                sites[host] = nil
                continue
            }
            site.daily = daily
            if matches(lastKey) { site.lastVisit = day.addingTimeInterval(18 * 3600) }
            sites[host] = site
        }
        scheduleSave()
    }

    /// Adds visits (the demo data), keeping what's already recorded.
    func merge(_ incoming: [Site]) {
        for new in incoming {
            guard var site = sites[new.host] else { sites[new.host] = new; continue }
            site.visits += new.visits
            site.lastVisit = max(site.lastVisit, new.lastVisit)
            var daily = site.daily ?? [:]
            for (key, count) in new.daily ?? [:] { daily[key, default: 0] += count }
            site.daily = daily
            sites[new.host] = site
        }
        scheduleSave()
    }

    /// For the History and New Tab pages (no icons: the pages fetch those themselves).
    struct PageSite: Encodable {
        let host: String
        let url: String
        let visits: Int
        let lastVisit: Date
        let daily: [String: Int]
    }

    var pageSites: [PageSite] {
        sites.values.map {
            PageSite(host: $0.host, url: $0.url?.absoluteString ?? "https://\($0.host)/", visits: $0.visits,
                     lastVisit: $0.lastVisit, daily: $0.daily ?? [Self.dayKey($0.lastVisit): $0.visits])
        }
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            // Daily counts are kept for four months; the totals stay.
            let cutoff = Self.dayKey(Calendar.current.date(byAdding: .day, value: -120, to: .now) ?? .now)
            for (host, site) in sites where site.daily?.keys.contains(where: { $0 < cutoff }) == true {
                sites[host]?.daily = site.daily?.filter { $0.key >= cutoff }
            }
            let list = Array(sites.values)
            if let data = try? JSONEncoder().encode(list) { try? data.write(to: Self.fileURL, options: .atomic) }
        }
    }

    // MARK: Days

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// The local day as "2026-12-06".
    static func dayKey(_ date: Date) -> String {
        dayFormatter.timeZone = .current
        return dayFormatter.string(from: date)
    }

    static func date(fromKey key: String) -> Date? {
        dayFormatter.timeZone = .current
        return dayFormatter.date(from: key)
    }

    // MARK: Suggestions

    /// The best `limit` domains for what's typed: prefix matches first, then matches inside the
    /// domain, letters in order ("ytb" → youtube.com) and one-letter typos ("guthub" → github.com),
    /// with often and recently visited sites ranked up.
    func suggestions(for input: String, limit: Int = 4) -> [Suggestion] {
        let query = Self.normalizedQuery(input)
        guard !query.isEmpty, !query.contains(" ") else { return [] }
        return sites.values
            .compactMap { site -> Suggestion? in
                guard let (score, matched) = Self.match(query, in: site.host) else { return nil }
                return Suggestion(site: site, matched: matched, score: score + Self.frecency(site))
            }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.site.host < $1.site.host }
            .prefix(limit)
            .map { $0 }
    }

    /// Whether Return should open this suggestion rather than search: what's typed is the start
    /// of the domain (or of one of its labels), as with a browser's top hit.
    static func isTopHit(_ suggestion: Suggestion, for input: String) -> Bool {
        let query = normalizedQuery(input)
        guard !query.isEmpty else { return false }
        return suggestion.site.host.hasPrefix(query)
            || suggestion.site.host.split(separator: ".").dropLast().contains { $0.hasPrefix(query) }
    }

    private static func frecency(_ site: Site) -> Double {
        let days = Date.now.timeIntervalSince(site.lastVisit) / 86_400
        let recency = days < 1 ? 30.0 : days < 7 ? 18 : days < 30 ? 8 : 0
        return log2(Double(site.visits) + 1) * 12 + recency
    }

    /// Score and matched character positions, or nil when it doesn't match.
    private static func match(_ query: String, in host: String) -> (Double, Set<Int>)? {
        let h = Array(host), q = Array(query)
        // Start of the domain, or of a label in it ("hub" in "github.com" doesn't count, "git" does).
        if host.hasPrefix(query) { return (1000 + Double(q.count), Set(0..<q.count)) }
        var labelStart = 0
        for (i, c) in h.enumerated() where c == "." {
            labelStart = i + 1
            if h[labelStart...].starts(with: q) {
                return (700 + Double(q.count), Set(labelStart..<labelStart + q.count))
            }
        }
        if let range = host.range(of: query) {
            let start = host.distance(from: host.startIndex, to: range.lowerBound)
            return (500 - Double(start), Set(start..<start + q.count))
        }
        if let subsequence = subsequenceMatch(q, in: h) { return subsequence }
        // A typo in what's typed so far, against the same-length start of the domain.
        if q.count >= 4 {
            let allowed = q.count >= 8 ? 2 : 1
            let prefix = Array(h.prefix(q.count))
            if editDistance(q, prefix) <= allowed { return (250, Set(0..<prefix.count)) }
        }
        return nil
    }

    /// Letters in order, rewarding runs and letters that start a label.
    private static func subsequenceMatch(_ q: [Character], in h: [Character]) -> (Double, Set<Int>)? {
        guard q.count >= 2 else { return nil }
        var matched = Set<Int>()
        var score = 300.0
        var hi = 0, last = -1
        for c in q {
            while hi < h.count, h[hi] != c { hi += 1 }
            guard hi < h.count else { return nil }
            matched.insert(hi)
            if hi == last + 1 { score += 6 }
            if hi == 0 || h[hi - 1] == "." { score += 10 }
            score -= Double(hi - last - 1)          // gaps cost
            last = hi
            hi += 1
        }
        // Matches that wander into the TLD are poor ("cm" → ".com").
        if let dot = h.lastIndex(of: "."), matched.contains(where: { $0 > dot }) { score -= 60 }
        return score > 150 ? (score, matched) : nil
    }

    /// Optimal string alignment distance (insertions, deletions, substitutions, swaps).
    private static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        return d[a.count][b.count]
    }

    // MARK: Normalizing

    static func normalizedHost(_ url: URL) -> String? {
        guard var host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    private static func normalizedQuery(_ input: String) -> String {
        var q = input.trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["https://", "http://", "www."] where q.hasPrefix(prefix) { q.removeFirst(prefix.count) }
        if let slash = q.firstIndex(of: "/") { q = String(q[..<slash]) }
        return q
    }

    private static func thumbnailPNG(_ image: NSImage) -> Data? {
        let size = 32
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
