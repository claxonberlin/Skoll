import Vision
import AppKit
import Foundation

/// Backgrounds for the New Tab page, from a provider picked in Settings ▸ Tabs: Bing's wallpapers of
/// the day (from several countries), Wikimedia's picture of the day, a soft gradient drawn by the
/// page itself, or none. Photos are downloaded once with a cookieless session, measured for
/// brightness, and kept in ~/Library/Application Support/Skoll/Backgrounds. Every hour the page gets
/// another one: only light photos in light mode, only dark ones in dark mode. "Grain Gradients" are
/// Skoll's own (see GrainGradients): twelve light and twelve dark, drawn once and kept there too.
/// "Translucent" shows no picture: the window's own material (as behind the sidebar) shows through.
final class Backgrounds {
    static let shared = Backgrounds()

    enum Provider: String, CaseIterable {
        case all, bing, wikimedia, picsum, grain, gradient, translucent, none

        var name: String {
            switch self {
            case .all: "All Sources"
            case .bing: "Bing"
            case .wikimedia: "Wikimedia Commons"
            case .picsum: "Unsplash (Lorem Picsum)"
            case .grain: "Grain Gradients"
            case .gradient: "Gradient"
            case .translucent: "Translucent"
            case .none: "None"
            }
        }
        var hasPhotos: Bool { ![.grain, .gradient, .translucent, .none].contains(self) }
        /// The providers that actually fetch photos ("All Sources" draws from each of them).
        var sources: [Provider] { self == .all ? [.bing, .wikimedia, .picsum] : hasPhotos ? [self] : [] }
    }

    struct Picture: Codable, Sendable {
        let id: String
        let file: String
        let title: String
        let credit: String
        let link: String
        /// Weighted median relative luminance (WCAG), 0 (black) to 1 (white); the middle counts most.
        let brightness: Double
    }

    static let settingKey = "settings.newTabBackground"
    /// Settings ▸ Tabs: a Grain Gradient fills the whole window, under the sidebar too, and the
    /// New Tab panel is set apart only by its outline.
    static let underSidebarKey = "settings.gradientUnderSidebar"
    static var gradientUnderSidebar: Bool { UserDefaults.standard.bool(forKey: underSidebarKey) }
    var provider: Provider {
        UserDefaults.standard.string(forKey: Self.settingKey).flatMap(Provider.init(rawValue:)) ?? .all
    }

    private var catalogs: [Provider: [Picture]] = [:]
    /// View ▸ Next Background: how far past the hour's picture to go.
    private var skipped = 0

    func skip() { skipped += 1 }
    private var refreshing: [Provider: Task<Void, Never>] = [:]
    private static let refreshInterval: TimeInterval = 12 * 3600
    private static let keep = 120

    static let directory: URL = {
        let dir = URL.applicationSupportDirectory.appending(path: "Skoll/Backgrounds", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private func folder(_ provider: Provider) -> URL {
        let dir = Self.directory.appending(path: provider.rawValue, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private func indexFile(_ provider: Provider) -> URL { folder(provider).appending(path: "index.json") }
    /// Photos already turned down (wrong shape, not nature or a city), so they aren't fetched again.
    private func rejectedFile(_ provider: Provider) -> URL { folder(provider).appending(path: "rejected.json") }

    /// What the New Tab page should show now. For photo providers that have nothing yet, the answer
    /// says so (`pending`) and the photos are fetched; the page asks again shortly.
    func current(dark: Bool) -> [String: Any] {
        let provider = provider
        // The gradient's colours come from this seed: a new one each hour, or on Next Background.
        let seed = Int(Date().timeIntervalSince1970 / 3600) + skipped
        if provider == .grain { return grain(dark: dark, seed: seed) }
        guard provider.hasPhotos else { return ["kind": provider.rawValue, "seed": seed] }
        var catalog: [(Provider, Picture)] = []
        for source in provider.sources {
            let pictures = self.catalog(source)
            if pictures.isEmpty || isStale(source) { refresh(source) }
            catalog += pictures.map { (source, $0) }
        }
        guard let (source, picture) = pick(from: catalog, dark: dark) else {
            return ["kind": "gradient", "seed": seed, "pending": provider.sources.contains { refreshing[$0] != nil }]
        }
        return ["kind": "photo", "url": "/_background/\(source.rawValue)/\(picture.file)", "title": picture.title,
                "credit": picture.credit, "link": picture.link, "provider": source.name, "id": picture.id]
    }

    /// Light mode: photos black text passes WCAG AA (4.5:1) on, (L + 0.05) / 0.05 ≥ 4.5.
    static let lightMinimum = 0.175
    /// Dark mode: photos white text passes WCAG AA on, 1.05 / (L + 0.05) ≥ 4.5.
    static let darkMaximum = 1.05 / 4.5 - 0.05

    /// The hour's photo among those that suit the appearance (see the two limits above).
    /// None that qualify: nil, and the page draws its gradient instead.
    private func pick(from catalog: [(Provider, Picture)], dark: Bool) -> (Provider, Picture)? {
        let pool = catalog.filter { dark ? $0.1.brightness <= Self.darkMaximum : $0.1.brightness >= Self.lightMinimum }
            .sorted { $0.1.id < $1.1.id }
        guard !pool.isEmpty else { return nil }
        let hour = Int(Date().timeIntervalSince1970 / 3600)
        // Spread neighbouring hours over the pool rather than walking it in order.
        return pool[((hour &* 7919) + skipped) % pool.count]
    }

    // MARK: Grain gradients

    private var rendering: Task<Void, Never>?

    /// The hour's grain gradient for the appearance. Until it's drawn (a moment, once), the page
    /// shows its own gradient and asks again.
    private func grain(dark: Bool, seed: Int) -> [String: Any] {
        let index = ((seed &* 7) % GrainGradients.count + GrainGradients.count) % GrainGradients.count
        let file = GrainGradients.fileName(dark: dark, index: index)
        let palette = (dark ? GrainGradients.dark : GrainGradients.light)[index]
        guard FileManager.default.fileExists(atPath: folder(.grain).appending(path: file).path) else {
            renderGrainGradients()
            return ["kind": "gradient", "seed": seed, "pending": true]
        }
        return ["kind": "photo", "url": "/_background/grain/\(file)", "title": palette.name, "credit": "Skoll",
                "provider": Provider.grain.name, "id": "grain-\(file)", "grain": true]
    }

    /// Draws all 24 (the ones not drawn yet) off the main thread, and clears out older versions.
    private func renderGrainGradients() {
        guard rendering == nil else { return }
        let dir = folder(.grain)
        rendering = Task {
            var wanted: Set<String> = []
            for dark in [false, true] {
                for index in 0..<GrainGradients.count {
                    let file = GrainGradients.fileName(dark: dark, index: index)
                    wanted.insert(file)
                    let url = dir.appending(path: file)
                    if FileManager.default.fileExists(atPath: url.path) { continue }
                    if let data = await GrainGradients.render(dark: dark, index: index) { try? data.write(to: url) }
                }
            }
            for file in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where !wanted.contains(file) {
                try? FileManager.default.removeItem(at: dir.appending(path: file))
            }
            self.rendering = nil
        }
    }

    /// A photo's bytes, for the `/_background/<provider>/<file>` route.
    func image(_ path: String) -> Data? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2, let provider = Provider(rawValue: parts[0]), provider.hasPhotos || provider == .grain,
              !parts[1].contains(".."), !parts[1].hasPrefix(".") else { return nil }
        return try? Data(contentsOf: folder(provider).appending(path: parts[1]))
    }

    private func catalog(_ provider: Provider) -> [Picture] {
        if let catalog = catalogs[provider] { return catalog }
        let catalog = (try? JSONDecoder().decode([Picture].self, from: Data(contentsOf: indexFile(provider)))) ?? []
        catalogs[provider] = catalog
        return catalog
    }

    private func isStale(_ provider: Provider) -> Bool {
        let date = (try? FileManager.default.attributesOfItem(atPath: indexFile(provider).path))?[.modificationDate] as? Date
        return date.map { Date().timeIntervalSince($0) > Self.refreshInterval } ?? true
    }

    /// Fetches the provider's latest photos (new ones only), measures them and saves the list.
    private func refresh(_ provider: Provider) {
        guard refreshing[provider] == nil else { return }
        let existing = catalog(provider)
        let dir = folder(provider)
        let rejectedFile = rejectedFile(provider)
        refreshing[provider] = Task {
            let candidates = await Self.candidates(provider)
            var fresh: [Picture] = []
            var rejected = (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: rejectedFile))) ?? []
            let known = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for candidate in candidates where !rejected.contains(candidate.id) {
                if let picture = known[candidate.id] { fresh.append(picture); continue }
                switch await Self.download(candidate, into: dir) {
                case .kept(let picture): fresh.append(picture)
                case .turnedDown: rejected.insert(candidate.id)
                case .failed: break // try again next time
                }
                if fresh.count >= Self.keep { break }
            }
            if let data = try? JSONEncoder().encode(rejected) { try? data.write(to: rejectedFile) }
            // Keep older photos too, up to a limit, so the pool stays varied.
            let ids = Set(fresh.map(\.id))
            var catalog = fresh + existing.filter { !ids.contains($0.id) }
            if catalog.count > Self.keep {
                for old in catalog[Self.keep...] { try? FileManager.default.removeItem(at: dir.appending(path: old.file)) }
                catalog = Array(catalog.prefix(Self.keep))
            }
            if let data = try? JSONEncoder().encode(catalog) { try? data.write(to: self.indexFile(provider)) }
            // Photos no longer in the list (turned down, or from an older format) go.
            let files = Set(catalog.map(\.file))
            for file in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            where file.hasSuffix(".jpg") && !files.contains(file) {
                try? FileManager.default.removeItem(at: dir.appending(path: file))
            }
            self.catalogs[provider] = catalog
            self.refreshing[provider] = nil
            NSLog("Skoll: \(provider.name) backgrounds: \(catalog.count) photos")
        }
    }

    // MARK: Fetching (off the main actor)

    struct Candidate: Sendable {
        let id: String
        let url: URL
        let title: String
        let credit: String
        let link: String
    }

    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": "Skoll/1.0 (demo web browser)"]
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    @concurrent
    private nonisolated static func candidates(_ provider: Provider) async -> [Candidate] {
        switch provider {
        case .bing: await bing()
        case .wikimedia: await wikimedia()
        case .picsum: await picsum()
        default: []
        }
    }

    /// The last eight wallpapers in several countries (each country has its own selection).
    private nonisolated static func bing() async -> [Candidate] {
        var out: [Candidate] = []
        var seen: Set<String> = []
        let markets = ["en-GB", "en-US", "de-DE", "fr-FR", "ja-JP", "en-AU", "en-CA", "it-IT", "es-ES", "pt-BR", "en-IN", "zh-CN"]
        // Today's and the week's before (idx 7 reaches about two weeks back), per country.
        for (market, start) in markets.flatMap({ m in [(m, 0), (m, 7)] }) {
            guard let url = URL(string: "https://www.bing.com/HPImageArchive.aspx?format=js&idx=\(start)&n=8&mkt=\(market)"),
                  let (data, _) = try? await session.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let images = json["images"] as? [[String: Any]] else { continue }
            for image in images {
                guard let base = image["urlbase"] as? String,
                      let name = base.components(separatedBy: "OHR.").last?.components(separatedBy: "_").first,
                      !seen.contains(name),
                      let url = URL(string: "https://www.bing.com\(base)_1920x1080.jpg") else { continue }
                seen.insert(name)
                let copyright = image["copyright"] as? String ?? ""
                out.append(Candidate(id: "bing-\(name)", url: url, title: image["title"] as? String ?? copyright,
                                     credit: copyright, link: image["copyrightlink"] as? String ?? "https://www.bing.com/"))
            }
        }
        return out
    }

    /// Wikimedia Commons' featured photos of landscapes and cityscapes, newest first (all freely licensed).
    private nonisolated static func wikimedia() async -> [Candidate] {
        var pages: [String: [String: Any]] = [:]
        for category in ["Featured_pictures_of_landscapes", "Featured_pictures_of_cityscapes"] {
            let query = "action=query&format=json&generator=categorymembers&gcmtitle=Category:\(category)"
                + "&gcmtype=file&gcmlimit=80&gcmsort=timestamp&gcmdir=desc&prop=imageinfo&iiprop=url|size|extmetadata"
                + "&iiurlwidth=1920&iiextmetadatafilter=Artist|ObjectName"
            guard let url = URL(string: "https://commons.wikimedia.org/w/api.php?\(query)"),
                  let (data, _) = try? await session.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let found = (json["query"] as? [String: Any])?["pages"] as? [String: [String: Any]] else { continue }
            pages.merge(found) { first, _ in first }
        }
        let plain = { (html: String?) in
            html?.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return pages.values.compactMap { page in
            guard let title = page["title"] as? String,
                  let info = (page["imageinfo"] as? [[String: Any]])?.first,
                  let width = info["width"] as? Double, let height = info["height"] as? Double, Self.fits(width / height),
                  let source = (info["thumburl"] as? String) ?? (info["url"] as? String), let imageURL = URL(string: source)
            else { return nil }
            let meta = info["extmetadata"] as? [String: [String: Any]]
            let name = plain(meta?["ObjectName"]?["value"] as? String)
                ?? title.replacingOccurrences(of: "File:", with: "").replacingOccurrences(of: #"\.[A-Za-z]+$"#, with: "", options: .regularExpression)
            let artist = plain(meta?["Artist"]?["value"] as? String) ?? "Wikimedia Commons"
            return Candidate(id: "wm-\(page["pageid"] as? Int ?? title.hashValue)", url: imageURL, title: String(name.prefix(90)),
                             credit: "\(artist.prefix(60)) · Wikimedia Commons",
                             link: info["descriptionurl"] as? String ?? "https://commons.wikimedia.org/")
        }
    }

    /// Unsplash photos through Lorem Picsum (no key needed): a few pages of its catalogue, landscape ones.
    private nonisolated static func picsum() async -> [Candidate] {
        var out: [Candidate] = []
        for page in [1, 4, 7, 10] {
            guard let url = URL(string: "https://picsum.photos/v2/list?page=\(page)&limit=50"),
                  let (data, _) = try? await session.data(from: url),
                  let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            for photo in list {
                guard let id = photo["id"] as? String, let width = photo["width"] as? Double, let height = photo["height"] as? Double,
                      Self.fits(width / height), let imageURL = URL(string: "https://picsum.photos/id/\(id)/1920/1080") else { continue }
                let author = photo["author"] as? String ?? "Unsplash"
                out.append(Candidate(id: "picsum-\(id)", url: imageURL, title: "Photo by \(author)",
                                     credit: "\(author) · Unsplash", link: photo["url"] as? String ?? "https://unsplash.com/"))
            }
        }
        return out
    }

    /// Landscape, but never wider than 2:1 (a banner or panorama crops to a sliver).
    private nonisolated static func fits(_ ratio: Double) -> Bool { ratio >= 1.3 && ratio <= 2 }

    enum Outcome: Sendable { case kept(Picture), turnedDown, failed }

    /// Downloads a photo and keeps it only if it's the right shape and shows nature or a city.
    @concurrent
    private nonisolated static func download(_ candidate: Candidate, into dir: URL) async -> Outcome {
        guard let (data, response) = try? await session.data(from: candidate.url),
              (response as? HTTPURLResponse)?.statusCode == 200, let image = thumbnail(of: data) else { return .failed }
        guard fits(Double(image.width) / Double(image.height)), isScenery(data) else { return .turnedDown }
        let file = candidate.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression) + ".jpg"
        guard (try? data.write(to: dir.appending(path: file))) != nil else { return .failed }
        return .kept(Picture(id: candidate.id, file: file, title: candidate.title, credit: candidate.credit,
                             link: candidate.link, brightness: brightness(of: image)))
    }

    /// Scene labels that make a photo nature or a city. (Vision's broad "structure" is left out:
    /// it also covers desks, tools and gadgets.)
    private nonisolated static let scenery: Set<String> = [
        "land", "mountain", "hill", "cliff", "canyon", "desert", "sand_dune", "sand", "beach", "shore", "ocean", "water_body",
        "lake", "river", "creek", "waterfall", "waterways", "wetland", "forest", "jungle", "tree", "foliage", "vegetation",
        "grass", "moss", "wood_natural", "sky", "blue_sky", "cloudy", "sunset_sunrise", "night_sky", "aurora", "snow",
        "glacier", "iceberg", "volcano", "island", "rocks", "cave", "geyser", "haze", "storm", "lightning", "rainbow",
        "garden", "park", "farm", "vineyard", "orchard", "rice_field", "trail", "path", "evergreen", "plant", "flower",
        "blossom", "frozen", "ice", "cityscape", "skyscraper", "building", "street", "bridge", "tower", "castle", "monument",
        "ruins", "arch", "dome", "harbour", "pier", "dock", "lighthouse", "alley", "belltower", "clock_tower", "sidewalk",
        "road", "railroad", "windmill", "house_single", "domicile", "dam",
    ]
    /// Subjects that make it a picture of something else: people, animals, food, objects, rooms, art.
    private nonisolated static let subjects: Set<String> = [
        "people", "adult", "child", "baby", "teen", "crowd", "animal", "mammal", "bird", "insect", "reptile", "food",
        "dessert", "drink", "document", "screenshot", "illustrations", "painting", "art", "interior_room", "furniture",
        "consumer_electronics", "computer", "laptop", "printed_page", "handwriting", "clothing", "vehicle", "toy", "machine",
        "tool", "musical_instrument", "sport", "housewares", "tableware", "car", "automobile",
    ]

    /// On-device scene classification: nature or a city must be clearly there, and more so than
    /// any person, animal or object in it.
    private nonisolated static func isScenery(_ data: Data) -> Bool {
        let request = VNClassifyImageRequest()
        guard (try? VNImageRequestHandler(data: data).perform([request])) != nil, let labels = request.results else { return false }
        let scene = labels.filter { scenery.contains($0.identifier) }.map(\.confidence).max() ?? 0
        let subject = labels.filter { subjects.contains($0.identifier) }.map(\.confidence).max() ?? 0
        return scene >= 0.3 && scene > subject
    }

    /// A small rendition of the photo, for measuring.
    private nonisolated static func thumbnail(of data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
        ] as CFDictionary)
    }

    /// The weighted median of the pixels' relative luminance (as WCAG defines it): the brightness
    /// half the picture is darker than, with the middle, where the page's text sits, counting most.
    private nonisolated static func brightness(of image: CGImage) -> Double {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return 0 }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let linear = { (v: UInt8) -> Double in
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        var samples: [(luminance: Double, weight: Double)] = []
        samples.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let luminance = 0.2126 * linear(pixels[i]) + 0.7152 * linear(pixels[i + 1]) + 0.0722 * linear(pixels[i + 2])
                let dx = (Double(x) + 0.5) / Double(width) * 2 - 1, dy = (Double(y) + 0.5) / Double(height) * 2 - 1
                samples.append((luminance, max(0.15, 1 - 0.85 * (dx * dx + dy * dy) / 2)))
            }
        }
        samples.sort { $0.luminance < $1.luminance }
        let half = samples.reduce(0) { $0 + $1.weight } / 2
        var total = 0.0
        for sample in samples {
            total += sample.weight
            if total >= half { return sample.luminance }
        }
        return samples.last?.luminance ?? 0
    }
}
