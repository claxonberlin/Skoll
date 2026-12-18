import AppKit

/// Every size, radius and spacing in the chrome lives here, so pixel tuning happens in one place.
enum Tokens {
    // Window
    /// Outer window corner radius on macOS 26+ for a titled window without a toolbar.
    /// Measured from screenshots in the spike; adjust if Apple changes it.
    static let windowCornerRadius: CGFloat = 16
    /// Gap between the window edge and the web content (top, right, bottom).
    static let contentInset: CGFloat = 6
    /// Concentric inner radius: outer radius minus inset.
    static var contentCornerRadius: CGFloat { max(windowCornerRadius - contentInset, 6) }
    /// Experiment: gap between the window edge and the web page (top, right, bottom).
    static let webInset: CGFloat = 2
    /// Concentric radius for all four corners of the web page.
    static var webCornerRadius: CGFloat { windowCornerRadius - webInset }

    // Sidebar
    /// Appearance ▸ Sidebar ▸ Small / Medium / Large. Tabs are the width less 2 × sidebarPadding.
    /// Small: tabs under 25 ch, so they show the site's name; pinned tabs in one column.
    /// Medium: room for two 15 ch pinned tabs side by side.
    /// Large: still two, with more room for titles (three need 412).
    static let sidebarWidthSmall: CGFloat = 200
    static let sidebarWidth: CGFloat = 280
    static let sidebarWidthLarge: CGFloat = 370
    /// How long the sidebar takes to change size.
    static let sidebarResizeDuration: CFTimeInterval = 0.3
    /// Appearance ▸ Sidebar ▸ Auto: the window width from which the sidebar is Medium, then Large.
    static let sidebarAutoMediumFrom: CGFloat = 1100
    static let sidebarAutoLargeFrom: CGFloat = 1840
    static let sidebarPadding: CGFloat = 8
    static let navRowHeight: CGFloat = 32
    static let navButtonSize: CGFloat = 28
    static let trafficLightLeading: CGFloat = 14
    /// Room reserved in the nav row for the three traffic lights.
    static let trafficLightReserve: CGFloat = 72

    // Tabs
    static let tabHeight: CGFloat = 34
    static let tabRadius: CGFloat = 10
    static let tabSpacing: CGFloat = 2
    /// Where tabs scroll under the sidebar's fixed rows: the fade's height and the most a tab blurs.
    static let scrollEdgeFade: CGFloat = 28
    static let scrollEdgeBlur: CGFloat = 6
    static let tabHorizontalPadding: CGFloat = 10
    static let faviconSize: CGFloat = 16
    static let tabTitleSize: CGFloat = 13
    static let progressHeight: CGFloat = 2
    /// The tab's reload button at the end of the title row, and the transfer rows'
    /// cancel/chevron, which sit right under it.
    static let tabTrailingButtonSize: CGFloat = 20
    static let tabTrailingInset: CGFloat = 7

    /// One ch (the width of "0") in the tab title's font.
    static let ch: CGFloat = {
        let font = NSFont.systemFont(ofSize: tabTitleSize, weight: .medium)
        return ("0" as NSString).size(withAttributes: [.font: font]).width
    }()
    /// Narrower than this, a tab shows its site's name ("Wikipedia") instead of the page title.
    static var siteNameWidth: CGFloat { (ch * 25).rounded(.up) }

    // Pinned tabs
    /// Pinned tabs sit side by side once each can be at least 15 ch wide.
    static var pinnedTabMinWidth: CGFloat { (ch * 15).rounded(.up) }
    /// Space above and below the ruler between the pinned and the regular tabs.
    static let pinnedRulerSpacing: CGFloat = 8
    static let pinnedRulerHeight: CGFloat = 1
    /// Gap between pinned tabs side by side, with the vertical divider in its middle.
    static let pinnedColumnSpacing: CGFloat = 9
    /// The vertical divider stops this far from the tab's top and bottom.
    static let pinnedDividerInset: CGFloat = 8

    // Media row (second row of a tab that plays sound; same height as the title row)
    // The media row sits tucked under its title (pulled up into the title row's bottom padding)
    // with more room below, so it reads as part of its own tab even when no tab background
    // separates it from the next tab.
    static let mediaRowHeight: CGFloat = 24
    static let mediaRowPullUp: CGFloat = 5
    static let mediaRowBottomPadding: CGFloat = 6
    /// Extra room between the New Tab tab's address field and its favourites.
    static let favoriteRowsGap: CGFloat = 5
    static let spectrumBars = 4
    static let spectrumBarWidth: CGFloat = 2
    static let spectrumBarGap: CGFloat = 2
    static let spectrumHeight: CGFloat = 12
    static let mediaButtonSize: CGFloat = 22
    static let scrubberTrackHeight: CGFloat = 3
    static let scrubberHandleSize: CGFloat = 9
    /// Any shorter and the full screen button next to it isn't shown.
    static let scrubberMinWidth: CGFloat = 60

    /// Icon sizes: every SF Symbol is drawn at one of these (points here, pixels on Skoll's pages,
    /// where `sym()` in common.js has the same scale). No other sizes.
    enum Icon {
        static let micro: CGFloat = 10   // the lock before a title, row buttons (close, chevrons)
        static let mini: CGFloat = 12    // tab row icons, media buttons
        static let small: CGFloat = 14   // navigation buttons, favicon stand-ins
        static let medium: CGFloat = 16  // favicon-sized states (download done or failed)
        static let large: CGFloat = 20
        static let hero: CGFloat = 44    // empty states
    }
}

extension NSView {
    /// One physical pixel in points for this view's screen.
    var hairline: CGFloat { 1 / (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2) }
}
