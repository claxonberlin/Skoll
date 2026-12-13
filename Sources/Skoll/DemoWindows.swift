import AppKit
import WebKit

/// Windows for showing Skoll off (Develop menu): real, well-known sites in an everyday mix of pinned
/// and regular tabs. Each window brings out two of the rows a tab can grow, so no sidebar gets busy:
///
/// - Workday: a video call (Jitsi Meet's pre-join screen takes the camera and microphone) and
///   notifications on GitHub.
/// - Evening: a film playing on YouTube and a large download in progress (an Ubuntu image).
/// - Research: find in page on Wikipedia and a finished download (a paper from arXiv).
/// - Many Tabs: a long, scrolling tab list of plain pages and nothing else going on.
///
/// Everything happens as it would by hand, except the notifications: no site sends them without
/// an account, so they're put in the tab's row directly (not in Notification Center).
enum DemoWindow: String, CaseIterable {
    case workday, evening, research, manyTabs

    var title: String {
        switch self {
        case .workday: "Workday"
        case .evening: "Evening"
        case .research: "Research"
        case .manyTabs: "Many Tabs"
        }
    }

    private struct Plan {
        var pinned: [String]
        /// Regular tabs, top to bottom.
        var tabs: [String]
        /// The regular tab in front.
        var front: Int
    }

    private var plan: Plan {
        switch self {
        case .workday:
            Plan(pinned: ["https://mail.google.com/", "https://calendar.google.com/", "https://linear.app/",
                          "https://www.figma.com/", "https://app.slack.com/"],
                 tabs: ["https://news.ycombinator.com/",
                        "https://github.com/swiftlang/swift/pulls",
                        Self.meeting,
                        "https://developer.apple.com/documentation/webkit/wkwebview",
                        "https://developer.mozilla.org/en-US/docs/Web/API/Notifications_API",
                        "https://forums.swift.org/",
                        "https://webkit.org/blog/"],
                 front: 2)
        case .evening:
            Plan(pinned: ["https://open.spotify.com/", "https://www.reddit.com/", "https://letterboxd.com/",
                          "https://www.netflix.com/"],
                 tabs: ["https://www.theverge.com/",
                        Self.film,
                        "https://en.wikipedia.org/wiki/Spring_(2019_film)",
                        "https://www.reddit.com/r/blender/",
                        "https://ubuntu.com/download/desktop",
                        "https://store.steampowered.com/"],
                 front: 1)
        case .research:
            Plan(pinned: ["https://claude.ai/", "https://www.notion.so/", "https://scholar.google.com/",
                          "https://www.deepl.com/translator"],
                 tabs: [Self.article,
                        "https://en.wikipedia.org/wiki/Solar_wind",
                        "https://www.swpc.noaa.gov/products/aurora-30-minute-forecast",
                        Self.paper,
                        "https://huggingface.co/papers",
                        "https://www.nature.com/"],
                 front: 0)
        case .manyTabs:
            Plan(pinned: ["https://mail.google.com/", "https://calendar.google.com/", "https://github.com/",
                          "https://www.figma.com/"],
                 tabs: ["https://news.ycombinator.com/", "https://www.theverge.com/", "https://arstechnica.com/",
                        "https://www.bbc.com/news", "https://www.nytimes.com/", "https://www.theguardian.com/international",
                        "https://en.wikipedia.org/wiki/Norse_mythology", "https://en.wikipedia.org/wiki/Sk%C3%B6ll",
                        "https://en.wikipedia.org/wiki/Fenrir", "https://en.wikipedia.org/wiki/Hati_Hr%C3%B3%C3%B0vitnisson",
                        "https://developer.apple.com/documentation/swiftui", "https://developer.apple.com/documentation/appkit",
                        "https://developer.mozilla.org/en-US/docs/Web/CSS", "https://webkit.org/blog/",
                        "https://www.swift.org/blog/", "https://forums.swift.org/",
                        "https://stackoverflow.com/questions/tagged/swiftui", "https://www.reddit.com/r/macapps/",
                        "https://www.youtube.com/", "https://vimeo.com/", "https://open.spotify.com/",
                        "https://www.imdb.com/", "https://letterboxd.com/", "https://www.goodreads.com/",
                        "https://www.amazon.com/", "https://www.ikea.com/", "https://www.apple.com/macbook-pro/",
                        "https://maps.apple.com/", "https://www.openstreetmap.org/", "https://www.booking.com/",
                        "https://www.airbnb.com/", "https://www.weather.gov/", "https://www.nasa.gov/",
                        "https://www.nature.com/", "https://arxiv.org/", "https://huggingface.co/",
                        "https://www.producthunt.com/", "https://dribbble.com/", "https://www.behance.net/",
                        "https://unsplash.com/"],
                 front: 0)
        }
    }

    private static let meeting = "https://meet.jit.si/SkollDesignReview"
    private static let film = "https://www.youtube.com/watch?v=WhWc3b3KhnY"   // Spring, Blender Studio
    private static let article = "https://en.wikipedia.org/wiki/Aurora"
    private static let paper = "https://arxiv.org/abs/1706.03762"
    private static let paperPDF = "https://arxiv.org/pdf/1706.03762"
    private static let bigDownload = "https://releases.ubuntu.com/26.04/ubuntu-26.04.1-desktop-amd64.iso"

    func open() {
        let plan = plan
        let urls = (plan.pinned + plan.tabs).compactMap(URL.init(string:))
        let controller = Browser.shared.openWindow(urls: urls)
        let state = controller.state
        for tab in state.tabs.prefix(plan.pinned.count) { state.setPinned(true, tab) }
        let regular = state.unpinnedTabs
        if regular.indices.contains(plan.front) { state.activate(regular[plan.front]) }
        // The call asks for the camera in a sheet on this window, so it has to be up first.
        controller.window?.makeKeyAndOrderFront(nil)

        func tab(_ url: String) -> Tab? { state.tabs.first { $0.url?.absoluteString == url } }
        switch self {
        case .workday:
            if let github = tab("https://github.com/swiftlang/swift/pulls") { Self.stageNotifications(in: github) }
        case .evening:
            if let ubuntu = tab("https://ubuntu.com/download/desktop") { Self.download(Self.bigDownload, in: ubuntu) }
        case .research:
            if let article = tab(Self.article) {
                Self.whenLoaded(article) {
                    article.beginFind()
                    article.find("solar wind", mode: .type)
                }
            }
            if let paper = tab(Self.paper) { Self.download(Self.paperPDF, in: paper) }
        case .manyTabs:
            break
        }
    }

    /// Notifications as GitHub would send them, with the badge it would set.
    private static func stageNotifications(in tab: Tab) {
        let items = [
            ("Review requested", "swiftlang/swift · Improve diagnostics for unavailable conformances"),
            ("New comment", "swiftlang/swift · “Looks good to me, one question about the test.”"),
        ]
        for (index, item) in items.enumerated() {
            tab.notifications.append(WebNotification(document: nil, pageID: index, title: item.0, body: item.1,
                                                     tag: "demo-\(index)", silent: true))
        }
        tab.setAppBadge(3)
    }

    /// Starts a download from the tab once its page is up, as a click on a download link would.
    private static func download(_ address: String, in tab: Tab) {
        guard let url = URL(string: address) else { return }
        whenLoaded(tab) {
            guard let webView = tab.webView else { return }
            webView.startDownload(using: URLRequest(url: url)) { download in
                tab.startDownload(download)
            }
        }
    }

    /// Runs `body` once the tab has finished loading its page (or after a while regardless), if
    /// it's still open by then.
    private static func whenLoaded(_ tab: Tab, timeout: TimeInterval = 20, _ body: @escaping () -> Void) {
        Task {
            let start = Date()
            try? await Task.sleep(for: .seconds(1))
            while tab.isLoading || tab.webView?.url == nil, Date().timeIntervalSince(start) < timeout {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard tab.windowState?.tabs.contains(where: { $0 === tab }) == true else { return }
            body()
        }
    }
}
