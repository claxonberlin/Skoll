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
        // Nothing focused at first.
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
    case general, appearance, tabs, extensions, websites, developer

    /// The panes in the toolbar. Websites (site permissions) moved to the Safety page; add it back
    /// here to restore it.
    static let shown: [SettingsPane] = [.general, .appearance, .tabs, .extensions, .developer]

    var identifier: NSToolbarItem.Identifier { NSToolbarItem.Identifier("settings.\(rawValue)") }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .tabs: "Tabs"
        case .extensions: "Extensions"
        case .websites: "Websites"
        case .developer: "Developer"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .tabs: "sidebar.left"
        case .extensions: ProviderKind.extensions.symbol
        case .websites: "globe"
        case .developer: "hammer"
        }
    }

    @ViewBuilder var view: some View {
        switch self {
        case .general: GeneralSettings()
        case .appearance: AppearanceSettings()
        case .tabs: TabsSettings()
        case .extensions: ExtensionsSettings()
        case .websites: WebsitesSettings()
        case .developer: DeveloperSettings()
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
    @AppStorage(SearchEngine.key) private var engine = SearchEngine.duckDuckGo
    @AppStorage(DownloadSettings.folderKey) private var folderPath = ""
    @AppStorage(DownloadSettings.askKey) private var askWhere = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Default browser") {
                    if isDefault {
                        Text("Skoll")
                    } else {
                        // macOS asks the user to confirm before it changes the default browser.
                        Button("Make Default") { Task { isDefault = await DefaultBrowser.make() } }
                    }
                }
                Picker("Search engine", selection: $engine) {
                    ForEach(SearchEngine.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Section("Downloads") {
                Picker("Save files to", selection: folder) {
                    ForEach(folders, id: \.self) { Text(FileManager.default.displayName(atPath: $0.path)).tag(Optional($0)) }
                    Divider()
                    Text("Other…").tag(URL?.none)
                }
                Toggle("Ask where to save each file", isOn: $askWhere)
            }
        }
        .formStyle(.grouped)
    }

    /// ~/Downloads, and the chosen folder when that's another one.
    private var folders: [URL] {
        let standard = DownloadSettings.standardFolder, chosen = DownloadSettings.folder(at: folderPath)
        return chosen.path == standard.path ? [standard] : [standard, chosen]
    }

    /// The folder in use; nil is Other…, which asks for one.
    private var folder: Binding<URL?> {
        Binding { folders.last } set: { url in
            if let url {
                folderPath = url.path
            } else {
                // After the menu has closed.
                DispatchQueue.main.async { chooseFolder() }
            }
        }
    }

    private func chooseFolder() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = DownloadSettings.folder
        panel.beginSheetModal(for: window) { answer in
            if answer == .OK, let url = panel.url { folderPath = url.path }
        }
    }
}

/// The same groups, in the same order, as the Appearance menu.
private struct AppearanceSettings: View {
    @AppStorage(Appearance.key) private var mode = "auto"
    @AppStorage(SidebarSize.key) private var sidebarSize = SidebarSize.auto
    @AppStorage(Backgrounds.settingKey) private var newTabBackground = Backgrounds.Provider.system.rawValue
    @AppStorage(Backgrounds.rotatesKey) private var gradientRotates = true
    @AppStorage(Backgrounds.frequencyKey) private var frequency = Backgrounds.Frequency.hourly
    @AppStorage(Backgrounds.gradientKey(dark: false)) private var gradientLight = 0
    @AppStorage(Backgrounds.gradientKey(dark: true)) private var gradientDark = 0
    @AppStorage(FaviconTint.Level.key) private var faviconTint = FaviconTint.Level.slightly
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
                Picker("Mode", selection: Binding { mode } set: { Appearance.set($0) }) {
                    ForEach(Appearance.modes, id: \.1) { Text($0.0).tag($0.1) }
                }
                Picker("Sidebar", selection: Binding { sidebarSize } set: { SidebarSize.set($0) }) {
                    ForEach(SidebarSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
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
                if provider == .grain {
                    Picker("Favicon Tint", selection: $faviconTint) {
                        ForEach(FaviconTint.Level.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .help("How much of the gradient’s colour the sidebar’s favicons take on")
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
    @AppStorage("settings.newTabAtTop") private var newTabAtTop = true
    @Bindable private var folding = RichTabs.shared

    var body: some View {
        Form {
            Section {
                Picker("New Tab Button", selection: $newTabAtTop) {
                    Text("At the top of the tabs").tag(true)
                    Text("At the end of the tabs").tag(false)
                }
            }
            Section {
                ForEach(RichTabKind.allCases, id: \.rawValue) { kind in
                    Toggle(kind.name, isOn: $folding[unfolds: kind])
                }
            } header: {
                Text("Automatically unfold Rich Tabs")
            } footer: {
                Text("Rich Tabs show extra controls under their title. Those turned on here unfold automatically; the others stay folded until you click the tab’s chevron.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// One of an appearance's Grain Gradients or Solid Colours, picked from a row of round swatches with
/// the chosen one's name below, like the accent colour in System Settings.
private struct SwatchPicker: View {
    struct Option {
        let name: String
        /// One for a plain colour, several for a gradient.
        let colors: [UInt32]
    }

    let title: String
    let options: [Option]
    @Binding var selection: Int

    private static let size: CGFloat = 20
    /// Between a swatch and its selection ring, and the ring's own width.
    private static let ringGap: CGFloat = 2, ringWidth: CGFloat = 2

    var body: some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 2) {
                    ForEach(options.indices, id: \.self) { swatch($0) }
                }
                // The last swatch, not its ring, lines up with the other rows' controls.
                .padding(.trailing, -(Self.ringGap + Self.ringWidth))
                Text(options.indices.contains(selection) ? options[selection].name : "")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            // The form puts the title at the top of the row: this brings the swatches level with it.
            .padding(.top, -5.5)
        }
    }

    private func swatch(_ index: Int) -> some View {
        Button { selection = index } label: {
            Circle()
                .fill(LinearGradient(colors: options[index].colors.map(Self.color),
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5)
                .frame(width: Self.size, height: Self.size)
                .padding(Self.ringGap + Self.ringWidth)
                .overlay {
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: Self.ringWidth)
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

/// The installed extensions (`InstalledExtensions`), each with its switch.
private struct ExtensionsSettings: View {
    private let installed = InstalledExtensions.shared
    /// The one being asked about: its switch shows on until the answer.
    @State private var asking: String?

    var body: some View {
        Form {
            Section {
                ForEach(installed.entries) { entry in
                    Toggle(isOn: Binding(
                        get: { installed.isOn(entry.id) || asking == entry.id },
                        set: { set($0, entry.id) })) {
                        HStack(alignment: .top, spacing: 10) {
                            Group {
                                if let icon = entry.icon(Tokens.Icon.large) {
                                    Image(nsImage: icon)
                                } else {
                                    Image(systemName: ProviderKind.extensions.symbol).font(.system(size: Tokens.Icon.large))
                                }
                            }
                            .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(entry.name)
                                    if let version = entry.webExtension.displayVersion {
                                        Text(version).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                Group {
                                    if let about = entry.webExtension.displayDescription, !about.isEmpty { Text(about) }
                                    Text(entry.access)
                                }
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                if installed.entries.isEmpty {
                    Text("No extensions installed").foregroundStyle(.secondary)
                }
            } footer: {
                Text("""
                    Skoll looks for the Safari web extensions in your apps each time it opens. Pages that are already \
                    open follow a change once you reload them. Blockers and password managers are on the Safety page.
                    """)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func set(_ on: Bool, _ id: String) {
        guard on else { return installed.turnOff(id) }
        guard asking == nil else { return }
        asking = id
        installed.askToTurnOn(id, in: NSApp.keyWindow) { asking = nil }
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

private struct DeveloperSettings: View {
    @AppStorage("settings.developer") private var showsMenu = false

    var body: some View {
        Form {
            Section {
                Toggle("Show Develop menu", isOn: $showsMenu)
            } footer: {
                Text("Adds a Develop menu with demo windows and test pages.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
