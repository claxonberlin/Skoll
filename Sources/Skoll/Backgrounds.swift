import AppKit
import Foundation

/// Backgrounds for the New Tab page, as picked in Settings ▸ Appearance. "Grain Gradients" are
/// Skoll's own (see GrainGradients): twelve light and twelve dark, drawn once and kept in
/// ~/Library/Application Support/Skoll/Backgrounds; another one every hour, day or week, or
/// always the same. "Solid Colour" is a plain colour per appearance (see SolidColors). "System"
/// and "Translucent" show no picture but the window's own material, which lets a little or a lot of
/// what's behind the window through. Each of them fills the
/// whole window, under the sidebar too.
final class Backgrounds {
    static let shared = Backgrounds()

    enum Provider: String, CaseIterable {
        case grain, solid, system, translucent

        /// The window's material. System's lets so little through that it reads as flat gray;
        /// Translucent's, two to three times as much. (HUD shows more still, but costs legibility
        /// over dark windows.)
        var material: NSVisualEffectView.Material { self == .translucent ? .popover : .underWindowBackground }
    }

    /// How often a rotating gradient makes way for the next one.
    enum Frequency: String, CaseIterable {
        case hourly, daily, weekly

        var name: String {
            switch self {
            case .hourly: "Hourly"
            case .daily: "Daily"
            case .weekly: "Weekly"
            }
        }
        var period: String {
            switch self {
            case .hourly: "hour"
            case .daily: "day"
            case .weekly: "week"
            }
        }

        /// The current hour, day or week on the user's clock and calendar: a number that goes up by
        /// one each time, and when the next one starts.
        func now(_ date: Date = .now, calendar: Calendar = .current) -> (index: Int, end: Date) {
            let (unit, length): (Calendar.Component, Double) = switch self {
            case .hourly: (.hour, 3600)
            case .daily: (.day, 86_400)
            case .weekly: (.weekOfYear, 7 * 86_400)
            }
            let interval = calendar.dateInterval(of: unit, for: date) ?? DateInterval(start: date, duration: length)
            let local = interval.start.timeIntervalSince1970 + Double(calendar.timeZone.secondsFromGMT(for: interval.start))
            return (Int((local / length).rounded(.down)), interval.end)
        }
    }

    static let settingKey = "settings.newTabBackground"
    /// Settings ▸ Appearance: another Grain Gradient every so often (the default), or always the same one.
    static let rotatesKey = "settings.gradientRotates"
    static var gradientRotates: Bool { UserDefaults.standard.object(forKey: rotatesKey) as? Bool ?? true }
    static let frequencyKey = "settings.gradientFrequency"
    static var frequency: Frequency {
        UserDefaults.standard.string(forKey: frequencyKey).flatMap(Frequency.init(rawValue:)) ?? .hourly
    }
    /// The one to keep, as an index into `GrainGradients.light` or `.dark`.
    static func gradientKey(dark: Bool) -> String { dark ? "settings.gradientDark" : "settings.gradientLight" }
    /// The Solid Colour for each appearance, as an index into `SolidColors.light` or `.dark`.
    static func solidKey(dark: Bool) -> String { dark ? "settings.solidColorDark" : "settings.solidColorLight" }

    /// Everything that decides the background: when this changes, open New Tab pages redraw.
    static var settingsSignature: String {
        let keys = [settingKey, rotatesKey, frequencyKey] + [false, true].flatMap { [gradientKey(dark: $0), solidKey(dark: $0)] }
        return keys.map { UserDefaults.standard.object(forKey: $0).map { "\($0)" } ?? "" }.joined(separator: "|")
    }
    /// What decides which background controls Settings ▸ Appearance shows.
    static var controlsSignature: String { "\(shared.provider.rawValue)|\(gradientRotates)" }

    /// Whether there's another background to go to (Appearance ▸ Next Background).
    var canSkip: Bool {
        switch provider {
        case .grain: Self.gradientRotates
        case .solid, .system, .translucent: false
        }
    }

    /// System when nothing was picked, or something Skoll no longer offers (photos, None).
    var provider: Provider {
        UserDefaults.standard.string(forKey: Self.settingKey).flatMap(Provider.init(rawValue:)) ?? .system
    }

    private init() {
        // Soft Gradients are gone: whoever had them gets the grainy ones.
        if UserDefaults.standard.string(forKey: Self.settingKey) == "gradient" {
            UserDefaults.standard.set(Provider.grain.rawValue, forKey: Self.settingKey)
        }
    }

    /// Appearance ▸ Next Background: how far past the period's gradient to go. Kept, so a weekly gradient
    /// doesn't go back to the skipped one when Skoll restarts.
    private var skipped: Int {
        get { UserDefaults.standard.integer(forKey: "background.skipped") }
        set { UserDefaults.standard.set(newValue, forKey: "background.skipped") }
    }

    func skip() { skipped = (skipped + 1) % GrainGradients.count }

    /// Where the Grain Gradients are kept.
    private static let directory: URL = {
        let dir = URL.applicationSupportDirectory.appending(path: "Skoll/Backgrounds/grain", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// What the New Tab page should show now. `pending`: it's still being drawn, so ask again
    /// shortly. `next`: seconds until the gradient changes.
    func current(dark: Bool) -> [String: Any] {
        switch provider {
        case .grain: return grain(dark: dark)
        case .solid: return ["kind": "solid", "color": solid(dark: dark)]
        case .system, .translucent: return ["kind": "material"]
        }
    }

    /// The picked Solid Colour, as sRGB 0…1.
    private func solid(dark: Bool) -> [Double] {
        let options = dark ? SolidColors.dark : SolidColors.light
        let index = min(max(UserDefaults.standard.integer(forKey: Self.solidKey(dark: dark)), 0), options.count - 1)
        return [16, 8, 0].map { Double((options[index].color >> $0) & 0xFF) / 255 }
    }

    // MARK: Grain gradients

    private var rendering: Task<Void, Never>?

    /// The grain gradient for the appearance: the period's, or the one picked in Settings. Until it's
    /// drawn (a moment, once), the page shows the window's material and asks again.
    private func grain(dark: Bool) -> [String: Any] {
        let period = Self.frequency.now()
        let index = grainIndex(dark: dark, period: period.index)
        let file = GrainGradients.fileName(dark: dark, index: index)
        let palette = (dark ? GrainGradients.dark : GrainGradients.light)[index]
        guard FileManager.default.fileExists(atPath: Self.directory.appending(path: file).path) else {
            renderGrainGradients()
            return ["kind": "material", "pending": true]
        }
        return ["kind": "picture", "url": "/_background/grain/\(file)", "title": palette.name, "grain": true,
                "next": max(period.end.timeIntervalSinceNow, 0)]
    }

    private func grainIndex(dark: Bool, period: Int) -> Int {
        let seed = period + skipped
        return Self.gradientRotates
            ? ((seed &* 7) % GrainGradients.count + GrainGradients.count) % GrainGradients.count
            : min(max(UserDefaults.standard.integer(forKey: Self.gradientKey(dark: dark)), 0), GrainGradients.count - 1)
    }

    /// What site icons are drawn in over the current Grain Gradient.
    func iconInk(dark: Bool) -> NSColor {
        let index = grainIndex(dark: dark, period: Self.frequency.now().index)
        return FaviconTint.ink(for: (dark ? GrainGradients.dark : GrainGradients.light)[index], dark: dark)
    }

    /// Draws all 24 (the ones not drawn yet) off the main thread, and clears out older versions.
    private func renderGrainGradients() {
        guard rendering == nil else { return }
        let dir = Self.directory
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

    /// A Grain Gradient's bytes, for the `/_background/grain/<file>` route.
    func image(_ path: String) -> Data? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == Provider.grain.rawValue,
              !parts[1].contains(".."), !parts[1].hasPrefix(".") else { return nil }
        return try? Data(contentsOf: Self.directory.appending(path: parts[1]))
    }
}
