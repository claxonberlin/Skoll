import AppKit
import SwiftUI

/// Skoll ▸ Settings… (⌘,): a settings window in the system's own style. A toolbar picks the
/// pane, the window takes the pane's name as its title, and it resizes to fit each pane (keeping
/// its top edge in place) up to a maximum, past which the pane scrolls.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate, NSToolbarDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private var pane: SettingsPane = SettingsPane.shown.first { $0.rawValue == UserDefaults.standard.string(forKey: "settings.lastPane") } ?? .general
    private var defaultsObserver: NSObjectProtocol?
    private static let width: CGFloat = 560

    func show(_ pane: SettingsPane? = nil) {
        if window == nil { makeWindow() }
        guard let window else { return }
        let pane = pane.flatMap { SettingsPane.shown.contains($0) ? $0 : nil }
        select(pane ?? self.pane, animated: window.isVisible)
        window.makeKeyAndOrderFront(nil)
        // Nothing focused at first: otherwise the first text field (Homepage) is selected.
        DispatchQueue.main.async { window.makeFirstResponder(nil) }
    }

    private func makeWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let toolbar = NSToolbar(identifier: "SkollSettings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("SkollSettings")
        self.window = window
        // A site that asks while Websites is open changes what it lists, so its height. On Appearance, the
        // kind of background decides which controls show.
        var background = Backgrounds.controlsSignature
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                let newBackground = Backgrounds.controlsSignature
                let backgroundChanged = newBackground != background
                background = newBackground
                guard let self, self.pane == .websites || (self.pane == .appearance && backgroundChanged) else { return }
                self.fit(animated: true)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
        window = nil
    }

    // MARK: Panes

    private func select(_ pane: SettingsPane, animated: Bool) {
        guard let window else { return }
        let changed = pane != self.pane || window.contentView as? NSHostingView<PaneRoot> == nil
        self.pane = pane
        UserDefaults.standard.set(pane.rawValue, forKey: "settings.lastPane")
        window.toolbar?.selectedItemIdentifier = pane.identifier
        window.title = pane.title
        guard changed else { return }
        let host = NSHostingView(rootView: PaneRoot(pane: pane, measuring: false))
        host.sizingOptions = []
        // The old pane goes at once, the window takes the new pane's height, then the pane fades in.
        host.alphaValue = animated ? 0 : 1
        window.contentView = host
        fit(animated: animated) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                host.animator().alphaValue = 1
            }
        }
    }

    /// Resizes the window to the pane's height, keeping the top edge where it is.
    private func fit(animated: Bool, then completion: (() -> Void)? = nil) {
        guard let window else { return }
        let measure = NSHostingView(rootView: PaneRoot(pane: pane, measuring: true))
        let screen = window.screen ?? NSScreen.main
        let cap = min(720, (screen?.visibleFrame.height ?? 900) - 140)
        let height = min(ceil(measure.fittingSize.height), cap)
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.width, height: height))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        guard abs(frame.height - window.frame.height) > 0.5 || frame.width != window.frame.width else {
            completion?()
            return
        }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.allowsImplicitAnimation = true
                window.animator().setFrame(frame, display: true)
            } completionHandler: { completion?() }
        } else {
            window.setFrame(frame, display: true)
            completion?()
        }
    }

    @objc private func toolbarSelect(_ item: NSToolbarItem) {
        guard let pane = SettingsPane.shown.first(where: { $0.identifier == item.itemIdentifier }) else { return }
        select(pane, animated: true)
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.shown.map(\.identifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = SettingsPane.allCases.first(where: { $0.identifier == identifier }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = pane.title
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(toolbarSelect(_:))
        return item
    }
}

/// One pane at the window's width. `measuring` lays it out at its full height without scrolling,
/// so the window can size itself to it; the shown copy scrolls when the window is capped.
private struct PaneRoot: View {
    let pane: SettingsPane
    let measuring: Bool

    var body: some View {
        pane.view
            .scrollDisabled(measuring)
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: 560)
            .fixedSize(horizontal: false, vertical: measuring)
    }
}

enum SettingsPane: String, CaseIterable {
    case general, appearance, tabs, search, websites, advanced

    /// The panes in the toolbar. Websites (site permissions) moved to the Safety page; add it back
    /// here to restore it.
    static let shown: [SettingsPane] = [.general, .appearance, .tabs, .search, .advanced]

    var identifier: NSToolbarItem.Identifier { NSToolbarItem.Identifier("settings.\(rawValue)") }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .tabs: "Tabs"
        case .search: "Search"
        case .websites: "Websites"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .tabs: "sidebar.left"
        case .search: "magnifyingglass"
        case .websites: "globe"
        case .advanced: "gearshape.2"
        }
    }

    @ViewBuilder var view: some View {
        switch self {
        case .general: GeneralSettings()
        case .appearance: AppearanceSettings()
        case .tabs: TabsSettings()
        case .search: SearchSettings()
        case .websites: WebsitesSettings()
        case .advanced: AdvancedSettings()
        }
    }
}

// MARK: - Panes

/// Whether Skoll opens web links from other apps, and making it do so.
@MainActor
enum DefaultBrowser {
    static var isSkoll: Bool {
        guard let url = URL(string: "https://example.com"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        return app.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    static func make() async -> Bool {
        let app = Bundle.main.bundleURL
        for scheme in ["http", "https"] {
            try? await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme)
        }
        return isSkoll
    }
}

private struct GeneralSettings: View {
    @State private var isDefault = DefaultBrowser.isSkoll
    @AppStorage("settings.startup") private var startup = "restore"
    @AppStorage("settings.newWindow") private var newWindow = "newTab"
    @AppStorage("settings.homepage") private var homepage = "https://www.apple.com/"
    @AppStorage("settings.downloadsFolder") private var downloads = "Downloads"
    @AppStorage("settings.askWhereToSave") private var askWhere = false
    @AppStorage("settings.removeDownloads") private var removeDownloads = "oneDay"
    @AppStorage("settings.openSafeFiles") private var openSafe = true

    var body: some View {
        Form {
            Section {
                LabeledContent("Default browser") {
                    if isDefault {
                        Label("Skoll is your default browser", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        // macOS asks the user to confirm before it changes the default browser.
                        Button("Make Default") { Task { isDefault = await DefaultBrowser.make() } }
                    }
                }
            }
            Section("Startup") {
                Picker("Skoll opens with", selection: $startup) {
                    Text("A new window").tag("window")
                    Text("All windows from last session").tag("restore")
                    Text("Homepage").tag("homepage")
                }
                Picker("New windows open with", selection: $newWindow) {
                    Text("New Tab page").tag("newTab")
                    Text("Homepage").tag("homepage")
                    Text("Empty page").tag("empty")
                }
                TextField("Homepage", text: $homepage)
            }
            Section("Downloads") {
                Picker("Save files to", selection: $downloads) {
                    Text("Downloads").tag("Downloads")
                    Text("Desktop").tag("Desktop")
                    Text("Documents").tag("Documents")
                }
                Toggle("Ask where to save each file", isOn: $askWhere)
                Picker("Remove download list items", selection: $removeDownloads) {
                    Text("After one day").tag("oneDay")
                    Text("When Skoll quits").tag("quit")
                    Text("Upon successful download").tag("success")
                    Text("Manually").tag("manual")
                }
                Toggle("Open “safe” files after downloading", isOn: $openSafe)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AppearanceSettings: View {
    @AppStorage(Backgrounds.settingKey) private var newTabBackground = Backgrounds.Provider.system.rawValue
    @AppStorage(Backgrounds.rotatesKey) private var gradientRotates = true
    @AppStorage(Backgrounds.frequencyKey) private var frequency = Backgrounds.Frequency.hourly
    @AppStorage(Backgrounds.gradientKey(dark: false)) private var gradientLight = 0
    @AppStorage(Backgrounds.gradientKey(dark: true)) private var gradientDark = 0
    @AppStorage(Backgrounds.solidKey(dark: false)) private var solidLight = 0
    @AppStorage(Backgrounds.solidKey(dark: true)) private var solidDark = 0

    /// How the stored provider and "rotates" setting read as one choice.
    private enum Style: String {
        case specific, rotating, solid, system, translucent
    }

    private var provider: Backgrounds.Provider { Backgrounds.Provider(rawValue: newTabBackground) ?? .system }

    private var style: Binding<Style> {
        Binding {
            switch provider {
            case .grain: gradientRotates ? .rotating : .specific
            case .solid: .solid
            case .system: .system
            case .translucent: .translucent
            }
        } set: { style in
            switch style {
            case .specific: gradientRotates = false; set(.grain)
            case .rotating: gradientRotates = true; set(.grain)
            case .solid: set(.solid)
            case .system: set(.system)
            case .translucent: set(.translucent)
            }
        }
    }

    private func set(_ provider: Backgrounds.Provider) { newTabBackground = provider.rawValue }

    var body: some View {
        Form {
            Section {
                Picker("Style", selection: style) {
                    Text("Specific Gradient").tag(Style.specific)
                    Text("Rotating Gradient").tag(Style.rotating)
                    Text("Solid Colour").tag(Style.solid)
                    Text("System").tag(Style.system)
                    Text("Translucent").tag(Style.translucent)
                }
                switch style.wrappedValue {
                case .specific:
                    SwatchPicker(title: "In light mode", options: GrainGradients.light.map { .init(name: $0.name, colors: Array($0.colors.prefix(4))) }, selection: $gradientLight)
                    SwatchPicker(title: "In dark mode", options: GrainGradients.dark.map { .init(name: $0.name, colors: Array($0.colors.prefix(4))) }, selection: $gradientDark)
                case .rotating:
                    Picker("Change", selection: $frequency) {
                        ForEach(Backgrounds.Frequency.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                case .solid:
                    SwatchPicker(title: "In light mode", options: SolidColors.light.map { .init(name: $0.name, colors: [$0.color]) }, selection: $solidLight)
                    SwatchPicker(title: "In dark mode", options: SolidColors.dark.map { .init(name: $0.name, colors: [$0.color]) }, selection: $solidDark)
                case .system, .translucent:
                    EmptyView()
                }
            } header: {
                Text("Background")
            } footer: {
                if style.wrappedValue == .rotating {
                    Text("A new gradient every \(frequency.period): light ones in light mode, dark ones in dark mode.\n\nTip: to skip to the next one, right-click an empty space on the New Tab page and choose Next Background. It’s also in the Appearance menu.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct TabsSettings: View {
    @AppStorage("settings.sidebarSide") private var side = "left"
    @AppStorage("settings.compactTabs") private var compact = false
    @AppStorage("settings.newTabAtTop") private var newTabAtTop = true
    @Bindable private var folding = RichTabs.shared
    @AppStorage("settings.mediaRows") private var mediaRows = true
    @AppStorage("settings.openLinksInBackground") private var background = true
    @AppStorage("settings.cmdClickNewTab") private var cmdClick = true
    @AppStorage("settings.archiveAfter") private var archiveAfter = "12h"
    @AppStorage("settings.confirmCloseMany") private var confirmClose = true
    @AppStorage("settings.closeTabsAfterSleep") private var closeAfterSleep = false

    var body: some View {
        Form {
            Section("Sidebar") {
                Picker("Show sidebar on", selection: $side) {
                    Text("Left").tag("left")
                    Text("Right").tag("right")
                }
                .pickerStyle(.segmented)
                Picker("New Tab", selection: $newTabAtTop) {
                    Text("At the top of the tabs").tag(true)
                    Text("At the end of the tabs").tag(false)
                }
                Toggle("Compact tabs", isOn: $compact)
                Toggle("Show media controls under playing tabs", isOn: $mediaRows)
            }
            Section {
                ForEach(RichTabKind.allCases, id: \.rawValue) { kind in
                    Toggle(kind.name, isOn: $folding[unfolds: kind])
                }
            } header: {
                Text("Rich Tabs")
            } footer: {
                Text("Rich Tabs show extra controls under their title. Those turned on here unfold automatically; the others stay folded until you click the tab’s chevron.")
                    .foregroundStyle(.secondary)
            }
            Section("Opening") {
                Toggle("Open links from other apps in the background", isOn: $background)
                Toggle("⌘-click opens a link in a new tab", isOn: $cmdClick)
            }
            Section {
                Picker("Archive unpinned tabs after", selection: $archiveAfter) {
                    Text("12 hours").tag("12h")
                    Text("1 day").tag("1d")
                    Text("1 week").tag("1w")
                    Text("Never").tag("never")
                }
                Toggle("Confirm before closing multiple tabs", isOn: $confirmClose)
                Toggle("Unload background tabs when the Mac sleeps", isOn: $closeAfterSleep)
            } header: {
                Text("Cleanup")
            } footer: {
                Text("Archived tabs stay in History and can be reopened from there.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// One of an appearance's Grain Gradients or Solid Colours, picked from swatches.
private struct SwatchPicker: View {
    struct Option {
        let name: String
        /// One for a plain colour, several for a gradient.
        let colors: [UInt32]
    }

    let title: String
    let options: [Option]
    @Binding var selection: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(title, value: options.indices.contains(selection) ? options[selection].name : "")
            HStack(spacing: 0) {
                ForEach(options.indices, id: \.self) { index in
                    if index > 0 { Spacer(minLength: 0).frame(maxWidth: 6) }
                    swatch(index)
                }
            }
        }
    }

    private func swatch(_ index: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button { selection = index } label: {
            shape
                .fill(LinearGradient(colors: options[index].colors.map(Self.color),
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
                .frame(width: 30, height: 30)
                .padding(3)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .opacity(index == selection ? 1 : 0)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(options[index].name)
        .accessibilityLabel(options[index].name)
        .accessibilityAddTraits(index == selection ? .isSelected : [])
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

private struct SearchSettings: View {
    @AppStorage("settings.searchEngine") private var engine = "DuckDuckGo"
    @AppStorage("settings.suggestions") private var suggestions = true
    @AppStorage("settings.suggestBookmarks") private var bookmarks = true
    @AppStorage("settings.suggestHistory") private var history = true
    @AppStorage("settings.suggestTabs") private var tabs = true
    @AppStorage("settings.preload") private var preload = false
    @AppStorage("settings.quickSearch") private var quickSearch = true

    private let engines = ["DuckDuckGo", "Google", "Bing", "Ecosia", "Kagi", "Startpage"]

    var body: some View {
        Form {
            Section {
                Picker("Search engine", selection: $engine) {
                    ForEach(engines, id: \.self) { Text($0).tag($0) }
                }
                Toggle("Include search engine suggestions", isOn: $suggestions)
            }
            Section("Address bar suggestions") {
                Toggle("Bookmarks", isOn: $bookmarks)
                Toggle("History", isOn: $history)
                Toggle("Open tabs", isOn: $tabs)
                Toggle("Preload top hit in the background", isOn: $preload)
            }
            Section {
                Toggle("Enable Quick Website Search", isOn: $quickSearch)
                LabeledContent("Sites") {
                    Text("wikipedia.org, github.com, youtube.com")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Type a site's name before your search, like “wiki aurora”, to search that site directly.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Per-site permissions (`SitePermissions`): one section per kind, with the sites that have a
/// choice of their own (allowed, denied, or forgotten so they ask again) and what other sites get.
private struct WebsitesSettings: View {
    @State private var sites = Self.load()

    var body: some View {
        Form {
            ForEach(SitePermissions.Kind.allCases) { kind in
                Section {
                    ForEach(sites[kind] ?? [], id: \.origin) { site in
                        LabeledContent {
                            HStack(spacing: 6) {
                                Picker(site.origin, selection: Binding(
                                    get: { site.decision },
                                    set: { SitePermissions.set($0, for: site.origin, kind) })) {
                                    Text("Allow").tag(SitePermissions.Decision.allow)
                                    Text("Deny").tag(SitePermissions.Decision.deny)
                                }
                                .labelsHidden()
                                .fixedSize()
                                Button {
                                    SitePermissions.set(.ask, for: site.origin, kind)
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help("Forget this choice, so the website asks again")
                                .accessibilityLabel("Forget \(Self.label(site.origin))")
                            }
                        } label: {
                            Text(Self.label(site.origin))
                                .lineLimit(1).truncationMode(.middle)
                                .help(site.origin)
                        }
                    }
                    Picker((sites[kind] ?? []).isEmpty ? "All websites" : "Other websites", selection: Binding(
                        get: { SitePermissions.defaultDecision(kind) },
                        set: { SitePermissions.setDefault($0, kind) })) {
                        ForEach(kind.defaults, id: \.self) { Text($0.title).tag($0) }
                    }
                } header: {
                    Label(kind.title, systemImage: kind.symbol)
                }
            }
            Section {} footer: {
                Text("Websites are listed after they ask. Forget one to have it ask again.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // Choices saved elsewhere (a site asking, a notification prompt) show up here at once.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let fresh = Self.load()
            if fresh != sites { sites = fresh }
        }
    }

    private struct Site: Equatable {
        let origin: String
        let decision: SitePermissions.Decision
    }

    private static func load() -> [SitePermissions.Kind: [Site]] {
        Dictionary(uniqueKeysWithValues: SitePermissions.Kind.allCases.map { kind in
            (kind, SitePermissions.sites(kind)
                .map { Site(origin: $0.key, decision: $0.value) }
                .sorted { label($0.origin).localizedStandardCompare(label($1.origin)) == .orderedAscending })
        })
    }

    /// "meet.jit.si", or the full origin when it isn't plain https.
    private static func label(_ origin: String) -> String {
        origin.hasPrefix("https://") ? String(origin.dropFirst(8)) : origin
    }
}

private struct AdvancedSettings: View {
    @AppStorage("settings.fullAddress") private var fullAddress = false
    @AppStorage("settings.minFontSize") private var minFontSize = false
    @AppStorage("settings.fontSize") private var fontSize = 9
    @AppStorage("settings.pressTab") private var pressTab = false
    @AppStorage("settings.developer") private var developer = false
    @AppStorage("settings.hardwareAcceleration") private var hardware = true
    @AppStorage("settings.encoding") private var encoding = "utf-8"

    var body: some View {
        Form {
            Section("Address bar") {
                Toggle("Show full website address", isOn: $fullAddress)
            }
            Section("Accessibility") {
                Toggle("Never use font sizes smaller than", isOn: $minFontSize)
                Stepper("Minimum font size: \(fontSize) pt", value: $fontSize, in: 9...24)
                    .disabled(!minFontSize)
                Toggle("Press Tab to highlight each item on a webpage", isOn: $pressTab)
            }
            Section("Web content") {
                Picker("Default encoding", selection: $encoding) {
                    Text("Unicode (UTF-8)").tag("utf-8")
                    Text("Western (ISO Latin 1)").tag("latin1")
                    Text("Japanese (Shift JIS)").tag("sjis")
                }
                Toggle("Use hardware acceleration", isOn: $hardware)
            }
            Section {
                Toggle("Show features for web developers", isOn: $developer)
            } footer: {
                Text("Adds a Develop menu with demo windows and test pages.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
