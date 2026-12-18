import AppKit
import Observation
import WebKit

/// The extensions the Extensions menu and Settings ▸ Extensions list: every Safari web extension inside
/// an installed app, and the unpacked ones in `Extensions.folder`, except those on the Safety page.
/// An extension stays off until the user turns it on, having seen what it gets access to.
@MainActor @Observable
final class InstalledExtensions {
    static let shared = InstalledExtensions()

    struct Entry: Identifiable {
        let id: String
        let webExtension: WKWebExtension

        var name: String { webExtension.displayName ?? id }

        func icon(_ points: CGFloat) -> NSImage? {
            let size = NSSize(width: points, height: points)
            let icon = webExtension.icon(for: size)?.copy() as? NSImage
            icon?.size = size
            return icon
        }

        /// The websites it gets, those it may ask for later included (Skoll grants them when it does).
        private var patterns: Set<WKWebExtension.MatchPattern> {
            webExtension.allRequestedMatchPatterns.union(webExtension.optionalPermissionMatchPatterns)
        }
        private var getsEveryWebsite: Bool { patterns.contains { $0.matchesAllURLs || $0.matchesAllHosts } }
        private var websites: String {
            let hosts = Set(patterns.compactMap(\.host).map { $0.hasPrefix("*.") ? String($0.dropFirst(2)) : $0 }).sorted()
            let shown = Array(hosts.prefix(8)) + (hosts.count > 8 ? ["\(hosts.count - 8) more"] : [])
            return shown.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        }

        /// One line for Settings.
        var access: String {
            if getsEveryWebsite { return "Access to every website" }
            return websites.isEmpty ? "No access to websites" : "Access to \(websites)"
        }

        /// What turning it on allows, for the question.
        var accessExplanation: String {
            let permissions = webExtension.requestedPermissions.union(webExtension.optionalPermissions)
            var lines: [String] = []
            if getsEveryWebsite {
                lines.append("It will be able to read and change every website you visit, including what you type there, such as passwords.")
            } else if websites.isEmpty {
                lines.append("It doesn’t ask for access to any website.")
            } else {
                lines.append("It will be able to read and change what’s on \(websites), including what you type there.")
            }
            if permissions.contains(.cookies) { lines.append("It can also use the cookies of those websites.") }
            if !permissions.isDisjoint(with: [.tabs, .webNavigation]) { lines.append("It can see what you open in your tabs.") }
            if permissions.contains(.nativeMessaging) {
                lines.append("It can work together with its Mac app, which Skoll doesn’t support, so some features may be missing.")
            }
            return lines.joined(separator: "\n\n")
        }
    }

    /// By name.
    private(set) var entries: [Entry] = []
    /// The ones running now.
    private(set) var running: Set<String> = []
    /// The ones turned on, kept across launches. Includes any that can't be loaded just now.
    @ObservationIgnored private var enabled: Set<String>

    private static let enabledKey = "extensions.enabled"
    /// A test copy shares the user's defaults: it leaves them alone.
    @ObservationIgnored private let saves = ProcessInfo.processInfo.environment["SKOLL_SELFTEST"] == nil

    private init() {
        // Vinegar was on before extensions could be turned on and off.
        enabled = Set(UserDefaults.standard.stringArray(forKey: Self.enabledKey) ?? ["vinegar"])
    }

    func isOn(_ id: String) -> Bool { running.contains(id) }

    /// Finds the installed extensions and starts the ones that are on.
    func start() async {
        var found: [Entry] = []
        for (bundleID, url) in await Task.detached(operation: { Self.safariExtensions() }).value {
            guard let bundle = Bundle(url: url) else { continue }
            await add(Self.id(for: bundleID), to: &found) { try await WKWebExtension(appExtensionBundle: bundle) }
        }
        try? FileManager.default.createDirectory(at: Extensions.folder, withIntermediateDirectories: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: Extensions.folder, includingPropertiesForKeys: nil)) ?? []
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let resolved = folder.resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: resolved.appending(path: "manifest.json").path) else { continue }
            let id = folder.lastPathComponent.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
            await add(id, to: &found) { try await WKWebExtension(resourceBaseURL: resolved) }
        }
        entries = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for entry in entries where enabled.contains(entry.id) {
            if await Extensions.shared.load(entry) { running.insert(entry.id) }
        }
    }

    private func add(_ id: String, to found: inout [Entry], _ make: () async throws -> WKWebExtension) async {
        guard !id.isEmpty, !found.contains(where: { $0.id == id }), !Extensions.safetyIDs.contains(id) else { return }
        do { found.append(Entry(id: id, webExtension: try await make())) }
        catch { Extensions.log("Reading \(id) failed: \(error.localizedDescription)") }
    }

    /// The extension's id in Skoll, also the host of its pages, so its storage hangs on it.
    private static func id(for bundleID: String) -> String {
        // Vinegar had this id before Skoll found extensions by itself.
        if bundleID == "com.andadinosaur.Vinegar.MacExtract" { return "vinegar" }
        return bundleID.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
    }

    /// The Safari web extensions in the apps of the Applications folders and their subfolders, except
    /// those on the Safety page. (Safari's older kinds, app extensions and content blockers, only run in Safari.)
    nonisolated private static func safariExtensions() -> [(String, URL)] {
        let files = FileManager.default
        func contents(_ folder: URL) -> [URL] {
            ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
                .sorted { $0.path < $1.path }
        }
        let top = [URL(filePath: "/Applications"), files.homeDirectoryForCurrentUser.appending(path: "Applications")].flatMap(contents)
        let nested = top.filter { $0.pathExtension.isEmpty && $0.hasDirectoryPath }.flatMap(contents)
        let safety: Set<String> = ["net.raymondhill.uBlock-Origin-Lite.Extension", "com.bitwarden.desktop.safari"]
        return (top + nested).filter { $0.pathExtension == "app" }
            .flatMap { contents($0.appending(path: "Contents/PlugIns")) }
            .filter { $0.pathExtension == "appex" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url.appending(path: "Contents/Info.plist")),
                      let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String == "com.apple.Safari.web-extension",
                      let id = info["CFBundleIdentifier"] as? String, !safety.contains(id) else { return nil }
                return (id, url)
            }
    }

    // MARK: On and off

    /// Asks, then turns the extension on. `window` gets the question as a sheet; without one it stands alone.
    func askToTurnOn(_ id: String, in window: NSWindow? = nil, then done: @escaping () -> Void = {}) {
        guard let entry = entries.first(where: { $0.id == id }), !isOn(id) else { return done() }
        let alert = NSAlert()
        alert.messageText = "Turn on “\(entry.name)”?"
        alert.informativeText = entry.accessExplanation
        if let icon = entry.icon(64) { alert.icon = icon }
        alert.addButton(withTitle: "Turn On")
        alert.addButton(withTitle: "Cancel")
        func answered(_ response: NSApplication.ModalResponse) {
            guard response == .alertFirstButtonReturn else { return done() }
            Task {
                if await !turnOn(id) {
                    let failure = NSAlert()
                    failure.messageText = "“\(entry.name)” couldn’t be turned on."
                    failure.informativeText = "Skoll couldn’t load this extension."
                    failure.runModal()
                }
                done()
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: answered) } else { answered(alert.runModal()) }
    }

    func turnOn(_ id: String) async -> Bool {
        if isOn(id) { return true }
        guard let entry = entries.first(where: { $0.id == id }), await Extensions.shared.load(entry) else { return false }
        running.insert(id)
        enabled.insert(id)
        save()
        return true
    }

    func turnOff(_ id: String) {
        Extensions.shared.unload(id)
        running.remove(id)
        enabled.remove(id)
        save()
    }

    private func save() {
        if saves { UserDefaults.standard.set(enabled.sorted(), forKey: Self.enabledKey) }
    }
}
