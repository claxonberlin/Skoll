import AppKit
import SwiftUI
import WebKit

struct SidebarView: View {
    @Environment(WindowState.self) private var state
    @State private var lift = RowLiftTracker()
    @AppStorage("settings.newTabAtTop") private var newTabAtTop = true
    /// The regular tabs' height, so the list (and New Tab under it) is no taller than they are.
    @State private var listHeight: CGFloat = 0
    /// Where the current tab sits in the list, for the sticky effect.
    @State private var currentRow: StickyRow?

    var body: some View {
        let hasPinned = state.tabs.contains(where: \.isPinned)
        let skollTabs = state.skollTabs
        // The ruler brings its own spacing; without it, the first row below keeps clear of the nav row.
        let firstRowInset: CGFloat = hasPinned ? 0 : 10
        // The list runs to the window's edge; its last tab rests as far from it as from the sides.
        let bottomInset: CGFloat = newTabAtTop ? Tokens.sidebarPadding : 0
        let tabs = state.unpinnedTabs
        let currentIndex = tabs.firstIndex { $0.id == state.activeTabID }
        let before = Set(tabs.prefix(currentIndex ?? 0).map(\.id))
        // Not the row of the tab that was current before, until the new one is measured.
        let sticky = currentRow?.id == state.activeTabID && currentIndex != nil ? currentRow : nil
        VStack(spacing: 0) {
            NavRow()
                .padding(.top, Tokens.contentInset)
                .frame(height: Tokens.contentInset + Tokens.navRowHeight)

            // Pinned tabs stay put above the ruler; only the regular tabs scroll.
            if hasPinned {
                PinnedTabs()
                    .padding(.top, 10)
                    .transition(.opacity)
                PinnedRuler()
                    .padding(.vertical, Tokens.pinnedRulerSpacing)
                    .transition(.opacity)
            }

            // Skoll's own pages: always here, in a fixed order.
            if !skollTabs.isEmpty {
                VStack(spacing: Tokens.tabSpacing) {
                    ForEach(skollTabs) { TabRow(tab: $0) }
                }
                .padding(.top, firstRowInset)
                .padding(.bottom, Tokens.tabSpacing)
                .transition(.opacity)
            }

            // The New Tab tab is sticky: it stays in view above or below the tabs, which scroll
            // on their own, so its favourites are always there when it opens.
            if newTabAtTop {
                NewTabEntry()
                    .padding(.top, skollTabs.isEmpty ? firstRowInset : 0)
                    .padding(.bottom, Tokens.tabSpacing)
            }

            ScrollView(.vertical) {
                VStack(spacing: Tokens.tabSpacing) {
                    // The system's reordering (macOS 27), as in Finder's sidebar: the dragged row
                    // lifts with a soft shadow and the others slide out of its way.
                    ForEach(tabs) { tab in
                        let isCurrent = tab.id == state.activeTabID
                        let isBefore = before.contains(tab.id)
                        TabRow(tab: tab)
                            .scrollEdgeEffects(isCurrent ? .current : sticky == nil ? .plain : isBefore ? .before : .after,
                                               currentHeight: sticky?.height ?? 0, bottomInset: bottomInset)
                            // Outside the effects, so it's the row's own place, not where it sticks.
                            .onGeometryChange(for: StickyRow?.self) { row in
                                guard isCurrent else { return nil }
                                let frame = row.frame(in: .named(StickyRow.listSpace))
                                return StickyRow(id: tab.id, minY: frame.minY, height: frame.height)
                            } action: { if let row = $0 { currentRow = row } }
                            .zIndex(isCurrent ? 1 : 0)
                    }
                    .reorderable()
                }
                .reorderContainer(for: Tab.self) { difference in
                    state.moveTabs(difference.sources, to: difference.destination.position, pinned: false)
                    lift.reset()
                }
                .padding(.top, newTabAtTop || !skollTabs.isEmpty ? 0 : firstRowInset)
                .padding(.bottom, bottomInset)
                .coordinateSpace(.named(StickyRow.listSpace))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .modifier(ScrollEdgeFade(sticky: sticky, bottomInset: bottomInset))
            // At the bottom, New Tab follows the last tab until the list fills the sidebar.
            .frame(maxHeight: newTabAtTop ? .infinity : listHeight)

            if !newTabAtTop {
                NewTabEntry()
                    .padding(.top, Tokens.tabSpacing)
                    .padding(.bottom, Tokens.sidebarPadding)
                Spacer(minLength: 0)
            }
        }
        // Every row moves on one curve when the active tab changes (New Tab opening or closing).
        .animation(TabRow.switchAnimation, value: state.activeTabID)
        .environment(lift)
        .padding(.horizontal, Tokens.sidebarPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            // Empty sidebar space drags the window (there is no titlebar).
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
        }
    }
}

/// The current tab's own place in the list. It sticks to the list's top or bottom edge instead of
/// scrolling out of view; the other tabs go under it.
private nonisolated struct StickyRow: Equatable {
    static let listSpace = "tabList"
    let id: Tab.ID
    let minY: CGFloat
    let height: CGFloat
}

/// Fades the tabs out where they scroll under what's above or below them, the current tab included
/// while it sticks there; no fade at an end of the list. The system's scroll edge effect
/// (`safeAreaBar`) isn't used: on macOS it draws a tinted box with a hard line, even in its soft
/// style, which shows on the sidebar's gradients and colours.
private struct ScrollEdgeFade: ViewModifier {
    let sticky: StickyRow?
    let bottomInset: CGFloat
    private struct Metrics: Equatable { var top: CGFloat = 0, height: CGFloat = 0, content: CGFloat = 0 }
    @State private var metrics = Metrics()

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Metrics.self) {
                Metrics(top: $0.visibleRect.minY, height: $0.visibleRect.height, content: $0.contentSize.height)
            } action: { _, new in metrics = new }
            .mask { mask }
    }

    private var mask: some View {
        // How far the list goes on past each edge, and the part there the sticking tab takes.
        var above = metrics.top, below = metrics.content - metrics.top - metrics.height
        var topCover: CGFloat = 0, bottomCover: CGFloat = 0
        if let sticky {
            let pastTop = metrics.top - sticky.minY
            let pastBottom = sticky.minY + sticky.height + bottomInset - metrics.top - metrics.height
            if pastTop > 0 {
                (above, topCover) = (pastTop, sticky.height + Tokens.tabSpacing)
            } else if pastBottom > 0 {
                (below, bottomCover) = (pastBottom, sticky.height + Tokens.tabSpacing + bottomInset)
            }
        }
        let fade = Tokens.scrollEdgeFade
        return VStack(spacing: 0) {
            Color.black.frame(height: topCover)
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: min(max(above, 0), fade))
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: min(max(below, 0), fade))
            Color.black.frame(height: bottomCover)
        }
        // The current tab itself never fades, also just before it sticks.
        .overlay(alignment: .top) {
            if let sticky {
                Color.black.frame(height: sticky.height).offset(y: sticky.minY - metrics.top)
            }
        }
    }
}

/// A tab row's place relative to the current tab; plain when that isn't in the list.
private nonisolated enum ScrollEdgePlace { case plain, current, before, after }

private extension View {
    /// The current tab sticks to the list's edges. Any other row blurs more the further it has
    /// scrolled past an edge, or under the current tab sticking there, which also cuts it off (that
    /// tab's platter is see-through in dark mode). A row taller than a plain tab (Rich Tabs) stays
    /// sharp until only a tab's height of it is left.
    func scrollEdgeEffects(_ place: ScrollEdgePlace, currentHeight: CGFloat, bottomInset: CGFloat) -> some View {
        let full = Tokens.tabHeight, radius = Tokens.scrollEdgeBlur
        // What the current tab takes up when it sticks. Rows after it only ever go under it at the
        // top, rows before it at the bottom, so this needs no check for whether it sticks now.
        let cover = currentHeight + Tokens.tabSpacing
        let topCover = place == .after ? cover : 0
        let bottomCover = place == .before ? cover + bottomInset : 0
        let shadowRoom: CGFloat = 14
        return visualEffect { content, row in
            var blur: CGFloat = 0, offset: CGFloat = 0
            if let list = row.bounds(of: .scrollView) {
                if place == .current {
                    offset = list.minY > 0 ? list.minY : min(list.maxY - bottomInset - row.size.height, 0)
                } else {
                    let visible = min(row.size.height - list.minY - topCover, list.maxY - bottomCover)
                    blur = radius * min(max(1 - visible / full, 0), 1)
                }
            }
            return content.blur(radius: blur).offset(y: offset)
        }
        .mask {
            // As large as the row and its shadow, moved along to cut off what's under the current tab.
            Color.black
                .visualEffect { content, mask in
                    var offset: CGFloat = 0
                    if let list = mask.bounds(of: .scrollView) {
                        if place == .after { offset = max(list.minY + topCover, 0) }
                        if place == .before { offset = min(list.maxY - bottomCover - mask.size.height, 0) }
                        // The sticking tab's mask goes along with it.
                        if place == .current {
                            let top = list.minY - shadowRoom, bottom = list.maxY - bottomInset - mask.size.height + shadowRoom
                            offset = top > 0 ? top : min(bottom, 0)
                        }
                    }
                    return content.offset(y: offset)
                }
                .padding(-shadowRoom)
        }
    }
}

/// Which tab row is pressed or dragged, so it can look lifted (platter + soft shadow) as in Finder.
///
/// SwiftUI's reordering exposes no lifted state, and adding a drag gesture to the row stops the
/// reorder from starting, so this watches raw mouse events without consuming them. Once the system
/// drag session starts it receives no events at all (not even the mouse-up), so the row is styled
/// from the press onward, before the session snapshots it, and the next ordinary event after the
/// drop ends the lift.
@Observable
final class RowLiftTracker {
    private(set) var pressedID: Tab.ID?
    private(set) var isDragging = false
    @ObservationIgnored private var hoveredID: Tab.ID?
    /// Controls inside the row (chevron, media and close buttons, the find field) the pointer is
    /// over: pressing one isn't a lift. A set, since neighbours' enter and exit can come in any order.
    @ObservationIgnored private var hoveredControls: Set<UUID> = []
    @ObservationIgnored private var pressOrigin: NSPoint = .zero
    @ObservationIgnored private var monitor: Any?

    init() {
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved,
                                             .mouseEntered, .mouseExited, .scrollWheel, .keyDown, .rightMouseDown]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func isLifted(_ id: Tab.ID) -> Bool { pressedID == id }

    func hover(_ id: Tab.ID, _ inside: Bool) {
        if inside { hoveredID = id } else if hoveredID == id { hoveredID = nil }
    }

    func hoverControl(_ id: UUID, _ inside: Bool) {
        if inside { hoveredControls.insert(id) } else { hoveredControls.remove(id) }
    }

    /// The pointer left the row, so it's over none of its controls (one that vanished under the
    /// cursor never reports its exit).
    func leftRow() { hoveredControls.removeAll() }

    func reset() {
        if pressedID != nil { pressedID = nil }
        if isDragging { isDragging = false }
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            reset()
            pressedID = hoveredControls.isEmpty ? hoveredID : nil
            pressOrigin = event.locationInWindow
        case .leftMouseDragged:
            guard pressedID != nil, !isDragging else { return }
            if distance(from: event) > 2 { isDragging = true }
        case .mouseEntered, .mouseExited:
            // Hover changes while still pressing (before the drag starts) aren't the end of a drag.
            if pressedID != nil, distance(from: event) > 6 { reset() }
        default:
            reset()
        }
    }

    private func distance(from event: NSEvent) -> CGFloat {
        let p = event.locationInWindow
        return hypot(p.x - pressOrigin.x, p.y - pressOrigin.y)
    }
}

/// Marks a control inside a tab row: pressing it doesn't lift the row.
private struct NotLifting: ViewModifier {
    @Environment(RowLiftTracker.self) private var lift: RowLiftTracker?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onHover { lift?.hoverControl(id, $0) }
            .onDisappear { lift?.hoverControl(id, false) }
    }
}

private extension View {
    func notLifting() -> some View { modifier(NotLifting()) }
}

// MARK: - Nav row (next to the traffic lights)

private struct NavRow: View {
    @Environment(WindowState.self) private var state

    var body: some View {
        let tab = state.activeTab
        HStack(spacing: 2) {
            if state.isPrivate { PrivateBadge() }
            Spacer(minLength: 0)
            NavButton(symbol: "chevron.left", help: "Back", enabled: tab?.canGoBack == true) { tab?.goBack() }
            NavButton(symbol: "chevron.right", help: "Forward", enabled: tab?.canGoForward == true) { tab?.goForward() }
        }
        .padding(.leading, Tokens.trafficLightReserve)
        .frame(height: Tokens.navRowHeight)
    }
}

/// Marks a private window, next to its traffic lights; just the symbol in a narrow sidebar.
private struct PrivateBadge: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) { symbol; Text("Private").font(.system(size: 12, weight: .medium)).fixedSize() }
            symbol
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 6)
        .help("Private window: nothing you do here is remembered once it closes")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Private window")
    }

    private var symbol: some View {
        Image(systemName: "sunglasses.fill").font(.system(size: Tokens.Icon.small, weight: .medium))
    }
}

private struct NavButton: View {
    let symbol: String
    let help: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Tokens.Icon.small, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Tokens.navButtonSize, height: Tokens.navButtonSize)
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(hovering && enabled ? 0.08 : 0))
                }
                .contentShape(Rectangle())
        }
        // Plain style: no automatic glass/bezel from macOS 26.
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .help(help)
    }
}

// MARK: - Pinned tabs

/// Pinned tabs in balanced rows: as many side by side as fit at 15 ch each (one column in a
/// narrow sidebar), spread evenly over the rows. Reordered by dragging, like the
/// regular tabs.
private struct PinnedTabs: View {
    @Environment(WindowState.self) private var state
    @Environment(RowLiftTracker.self) private var lift
    @State private var width: CGFloat = 0

    var body: some View {
        let tabs = state.pinnedTabs
        let spacing = Tokens.pinnedColumnSpacing
        let fit = Int((width + spacing) / (Tokens.pinnedTabMinWidth + spacing))
        let rows = Self.rows(fullWidth: tabs.map(\.isUnfolded), fit: fit)
        // Where each tab sits in its row: a divider before every tab but the first.
        let firstInRow = Set(rows.indices.map { rows[..<$0].reduce(0, +) })
        PinnedRowsLayout(rows: rows, spacing: spacing, rowSpacing: Tokens.tabSpacing) {
            ForEach(tabs) { tab in
                let index = tabs.firstIndex { $0 === tab } ?? 0
                TabRow(tab: tab, leadingDivider: !firstInRow.contains(index))
            }
            .reorderable()
        }
        .reorderContainer(for: Tab.self) { difference in
            state.moveTabs(difference.sources, to: difference.destination.position, pinned: true)
            lift.reset()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// How many tabs go in each row, top to bottom. A tab showing a row under its title (media,
    /// call, find…) takes a row of its own, full width; the runs of tabs between them are
    /// balanced on their own.
    static func rows(fullWidth: [Bool], fit: Int) -> [Int] {
        var rows: [Int] = [], run = 0
        for wide in fullWidth {
            if wide {
                rows += balanced(count: run, fit: fit) + [1]
                run = 0
            } else {
                run += 1
            }
        }
        return rows + balanced(count: run, fit: fit)
    }

    /// Tabs in as few rows as hold them all at `fit` a row: rows = ⌈count / fit⌉, spread evenly,
    /// the extras in the top rows (7 at 3 a row: 3, 2, 2 — not 3, 3, 1). With two a row an odd
    /// count leaves the last tab on its own row, full width (3 → 2, 1). One a row (narrow
    /// sidebar) is a plain list.
    static func balanced(count: Int, fit: Int) -> [Int] {
        guard count > 0 else { return [] }
        let fit = max(1, fit)
        guard fit > 1 else { return Array(repeating: 1, count: count) }
        let rows = (count + fit - 1) / fit
        let base = count / rows, extra = count % rows
        return (0..<rows).map { $0 < extra ? base + 1 : base }
    }
}

/// Lays tabs out in rows of the given sizes, each row's tabs sharing its width equally and
/// top-aligned (a tab with a media row is taller).
private struct PinnedRowsLayout: Layout {
    var rows: [Int]
    var spacing: CGFloat
    var rowSpacing: CGFloat

    /// The subview indices of each row.
    private func ranges(_ count: Int) -> [Range<Int>] {
        var start = 0
        return rows.map { size in
            defer { start += size }
            return min(start, count)..<min(start + size, count)
        }.filter { !$0.isEmpty }
    }

    private func columnWidth(_ width: CGFloat, _ count: Int) -> CGFloat {
        max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let heights = ranges(subviews.count).map { range in
            let column = columnWidth(width, range.count)
            return subviews[range].map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
        }
        let height = heights.reduce(0, +) + rowSpacing * CGFloat(max(heights.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for range in ranges(subviews.count) {
            let column = columnWidth(bounds.width, range.count)
            let proposed = ProposedViewSize(width: column, height: nil)
            var x = bounds.minX
            var rowHeight: CGFloat = 0
            for index in range {
                let size = subviews[index].sizeThatFits(proposed)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: proposed)
                x += column + spacing
                rowHeight = max(rowHeight, size.height)
            }
            y += rowHeight + rowSpacing
        }
    }
}

/// The line between the pinned and the regular tabs, inset to the tabs' content; vertical, the
/// line between pinned tabs side by side, inset as far from the tab's top and bottom.
private struct PinnedRuler: View {
    var axis: Axis = .horizontal
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let line = Rectangle().fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.10))
        if axis == .horizontal {
            line.frame(height: Tokens.pinnedRulerHeight)
                .padding(.horizontal, Tokens.tabHorizontalPadding)
        } else {
            line.frame(width: Tokens.pinnedRulerHeight)
                .padding(.vertical, Tokens.pinnedDividerInset)
        }
    }
}

// MARK: - Tab row

private struct TabRow: View {
    /// How rows move when the active tab changes.
    static let switchAnimation = Animation.snappy(duration: 0.25)

    let tab: Tab
    /// The New Tab entry in the background: it is the New Tab button (plus icon, "New Tab", no
    /// favourites, outline or tab controls). Opening and leaving New Tab animate between the two
    /// looks on the tab list's curve: highlight, icon with title, and favourites together.
    var asButton = false
    /// Pinned tabs side by side: a vertical divider in the gap before this one.
    var leadingDivider = false
    @Environment(WindowState.self) private var state
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false
    @State private var chevronHovering = false
    @Environment(RowLiftTracker.self) private var lift
    /// What's typed in the URL field, and the highlighted suggestion (Return opens it).
    @State private var query = ""
    @State private var selectedSuggestion: Int?
    /// Narrower than 25 ch: the title gives way to the site's name.
    @State private var isNarrow = false

    private var isActive: Bool { state.activeTabID == tab.id }
    private var isEditing: Bool { state.editingTabID == tab.id }
    /// On the active tab the find row doesn't get a chevron (its x closes it); on a background tab
    /// it folds in and out like any other row.
    private var isFoldable: Bool { tab.isRich || (!isActive && tab.isFinding) }
    private var showsChevron: Bool { isFoldable && !isEditing && !asButton && (hovering || isFolded) }
    /// Something under the title is folded away: the chevron points down and unfolds it all.
    private var isFolded: Bool { tab.unfoldedKinds != tab.richKinds || tab.findFolded }
    /// Pressed or being dragged: shows the platter. The shadow only comes once it moves.
    /// Not Skoll's pages: they can't be dragged.
    private var isLifted: Bool { lift.isLifted(tab.id) && !tab.isSkollPage }
    private var isDragged: Bool { isLifted && lift.isDragging }
    private var suggestions: [History.Suggestion] {
        // Suggestions come from history, which private windows stay out of.
        isEditing && !state.isPrivate ? History.shared.suggestions(for: query) : []
    }

    var body: some View {
        VStack(spacing: 0) {
            titleRow
            let suggestions = self.suggestions
            if !suggestions.isEmpty {
                SuggestionList(suggestions: suggestions, selection: $selectedSuggestion) { open($0) }
                    .transition(.opacity)
            }
            // Find in page (Cmd-F): right under the title, on top of any other rows. The chevron
            // doesn't fold it (its x closes it); it folds away when the tab goes to the background.
            if tab.showsFindRow {
                FindRow(tab: tab, isActive: isActive)
                    .frame(height: Tokens.mediaRowHeight)
                    .padding(.top, -Tokens.mediaRowPullUp)
                    .padding(.bottom, Tokens.mediaRowBottomPadding)
                    .transition(.opacity)
            }
            let rows = tab.unfoldedKinds
            // A call also plays sound; its row replaces the media row.
            if rows.contains(.call) {
                CallRow(tab: tab, isActive: isActive)
                    .frame(height: Tokens.mediaRowHeight)
                    .padding(.top, -Tokens.mediaRowPullUp)
                    .padding(.bottom, Tokens.mediaRowBottomPadding)
                    .transition(.opacity)
            } else if rows.contains(.media) {
                MediaRow(tab: tab, isActive: isActive)
                    .frame(height: Tokens.mediaRowHeight)
                    .padding(.top, -Tokens.mediaRowPullUp)
                    .padding(.bottom, Tokens.mediaRowBottomPadding)
                    .transition(.opacity)
            }
            // The count of unread notifications and the latest one.
            let rowAbove = rows.contains(.media) || rows.contains(.call) || tab.showsFindRow
            if rows.contains(.notifications) {
                NotificationRow(tab: tab, isActive: isActive)
                    .frame(height: Tokens.mediaRowHeight)
                    .padding(.top, rowAbove ? -Tokens.mediaRowBottomPadding : -Tokens.mediaRowPullUp)
                    .padding(.bottom, Tokens.mediaRowBottomPadding)
                    .transition(.opacity)
            }
            // One row per download or upload, under the other rows.
            let transfers = tab.transfers
            if rows.contains(.transfers) {
                VStack(spacing: 0) {
                    ForEach(transfers) { entry in
                        TransferRow(entry: entry, isActive: isActive)
                            .frame(height: Tokens.mediaRowHeight)
                    }
                }
                .padding(.top, rowAbove || rows.contains(.notifications) ? -Tokens.mediaRowBottomPadding : -Tokens.mediaRowPullUp)
                .padding(.bottom, Tokens.mediaRowBottomPadding)
                .transition(.opacity)
            }
            // The New Tab tab: one row per favourite bookmark (edited on the Bookmarks page).
            let favorites = tab.favoriteRows
            if rows.contains(.favorites) && suggestions.isEmpty && !asButton {
                FavoriteRows(items: favorites) { url, title in state.openFromNewTab(url, title: title) }
                .padding(.top, Tokens.favoriteRowsGap - Tokens.mediaRowPullUp)
                .padding(.bottom, Tokens.mediaRowBottomPadding)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) { progressBar }
        .clipShape(.rect(cornerRadius: Tokens.tabRadius, style: .continuous))
        // Outside the clip, which would cut off the glass's shadow.
        .background { background }
        .contentShape(.rect(cornerRadius: Tokens.tabRadius, style: .continuous))
        // Outside the clip, centered in the column gap; gone while lifted so the drag doesn't carry it.
        .overlay(alignment: .leading) {
            if leadingDivider && !isLifted {
                PinnedRuler(axis: .vertical)
                    .offset(x: -(Tokens.pinnedColumnSpacing + Tokens.pinnedRulerHeight) / 2)
                    .allowsHitTesting(false)
            }
        }
        // The lifted row (while reordering) takes the tab's rounded shape.
        .contentShape(.dragPreview, .rect(cornerRadius: Tokens.tabRadius, style: .continuous))
        // Lifted: a soft shadow under the platter, as Finder's sidebar does.
        .shadow(color: .black.opacity(isDragged ? (colorScheme == .dark ? 0.4 : 0.16) : 0),
                radius: isDragged ? 9 : 0, y: isDragged ? 3 : 0)
        .onHover { hovering = $0; lift.hover(tab.id, $0); if !$0 { lift.leftRow() } }
        .onGeometryChange(for: Bool.self) { $0.size.width < Tokens.siteNameWidth } action: { isNarrow = $0 }
        .onTapGesture {
            if asButton { state.showNewTab(editing: true) }
            else if isActive { state.beginEditing(tab) } else { state.activate(tab) }
        }
        .contextMenu { if !tab.isNewTabEntry { contextMenu } }
        // The same curve the tab list moves on when the active tab changes (see SidebarView), so
        // this row and its neighbours move together instead of crossing.
        .animation(Self.switchAnimation, value: isActive)
        .animation(.snappy(duration: 0.12), value: hovering)
        .animation(.snappy(duration: 0.18), value: isDragged)
        .animation(.snappy(duration: 0.25), value: tab.media != nil)
        .animation(.snappy(duration: 0.25), value: tab.isInCall)
        .animation(.snappy(duration: 0.25), value: tab.transfers.map(\.id))
        .animation(.snappy(duration: 0.25), value: tab.favoriteRows.map(\.id))
        .animation(.snappy(duration: 0.25), value: tab.unfoldedKinds)
        .animation(.snappy(duration: 0.25), value: tab.findFolded)
        .animation(.snappy(duration: 0.25), value: tab.isFinding)
        .animation(.snappy(duration: 0.25), value: tab.showsNotificationRow)
        .animation(.snappy(duration: 0.2), value: suggestions.map(\.id))
        .onChange(of: isEditing) { query = ""; selectedSuggestion = nil }
        // A row that went away starts as Settings says when it comes back.
        .onChange(of: tab.richKinds) { old, new in
            for kind in old.subtracting(new) { tab.foldOverrides[kind] = nil }
        }
        // The find row folds away when the tab goes to the background and comes back with it.
        .onChange(of: isActive) { _, active in
            guard tab.isFinding else { return }
            withAnimation(.snappy(duration: 0.25)) { tab.findFolded = !active }
        }
    }

    private func open(_ suggestion: History.Suggestion) {
        guard let url = suggestion.site.url else { return }
        state.commitEditing(url.absoluteString)
    }

    private func queryChanged(_ text: String) {
        query = text
        // Like a browser's top hit: typing the start of a known domain preselects it.
        if !state.isPrivate, let first = History.shared.suggestions(for: text).first, History.isTopHit(first, for: text) {
            selectedSuggestion = 0
        } else {
            selectedSuggestion = nil
        }
    }

    private func moveSelection(_ step: Int) {
        let count = suggestions.count
        guard count > 0 else { return }
        if let current = selectedSuggestion {
            let next = current + step
            selectedSuggestion = next < 0 ? nil : min(next, count - 1)
        } else if step > 0 {
            selectedSuggestion = 0
        }
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            Favicon(tab: tab, showsPlus: asButton) { state.close(tab) }

            if isEditing {
                URLField(initialText: tab.showsNewTabPage ? "" : tab.url?.absoluteString ?? "",
                         keepOpenBelow: SuggestionList.height(for: suggestions.count),
                         onChange: { queryChanged($0) },
                         onMove: { moveSelection($0) },
                         onCommit: { text in
                             if let index = selectedSuggestion, suggestions.indices.contains(index) {
                                 open(suggestions[index])
                             } else {
                                 state.commitEditing(text)
                             }
                         },
                         onCancel: { state.cancelEditing(closeIfBlank: $0) },
                         keepsFocus: tab.isNewTabEntry)
            } else {
                HStack(spacing: 4) {
                    // The active tab's connection: a lock, or a red crossed-out one when not all of
                    // the page came over HTTPS. The site's address and certificate are in the context menu.
                    if isActive, let address = tab.address, !address.isFile {
                        ConnectionLock(isSecure: address.isSecure)
                    }
                    Text(isNarrow ? state.siteLabel(for: tab) ?? tab.displayTitle : tab.displayTitle)
                        .font(.system(size: Tokens.tabTitleSize, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(isActive ? .primary : .secondary)
                        // Restyled in place: a crossfade would leave the old title behind while the row moves.
                        .contentTransition(.identity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Folds a Rich Tab's rows in and out; the favicon closes the tab. Folded, it
            // stays visible so the hidden rows aren't forgotten.
            if showsChevron {
                Button {
                    if isFolded {
                        tab.setFolded(false)
                        tab.findFolded = false
                    } else {
                        tab.setFolded(true)
                        if !isActive && tab.isFinding { tab.findFolded = true }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: Tokens.Icon.micro, weight: .semibold))
                        .rotationEffect(.degrees(isFolded ? 0 : 180))
                        .frame(width: Tokens.tabTrailingButtonSize, height: Tokens.tabTrailingButtonSize)
                        .background {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(chevronHovering ? 0.1 : 0))
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .onHover { chevronHovering = $0 }
                .notLifting()
                .help(isFolded ? "Unfold Rich Tab" : "Fold Rich Tab")
            }
        }
        .padding(.leading, Tokens.tabHorizontalPadding)
        .padding(.trailing, showsChevron ? Tokens.tabTrailingInset : Tokens.tabHorizontalPadding)
        .frame(height: Tokens.tabHeight)
    }

    /// The same menu as right-clicking the page's background (see `TabMenu`).
    private var contextMenu: some View {
        TabMenuContent(entries: TabMenu.entries(for: tab, in: state))
    }

    /// One set of shapes whose colours change, never swapped for others: swapped views crossfade
    /// where they were, so a platter would be left behind while the row moves.
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.tabRadius, style: .continuous)
        let raised = isActive || isLifted
        let dark = colorScheme == .dark
        // Experiment: a very faint outline groups an unfolded background tab with its rows.
        let outlined = !raised && !asButton && tab.isUnfolded
        return shape
            // Raised: the system's Liquid Glass, which brings its own edge and shadow. A lifted row
            // has a flat platter under it too, since the drag's picture may leave the glass out.
            .fill(isLifted ? (dark ? Color.white.opacity(0.13) : Color.white.opacity(0.92))
                           : Color.primary.opacity(hovering && !raised ? 0.06 : 0))
            .overlay {
                shape.strokeBorder(Color.primary.opacity(dark ? 0.13 : 0.10), lineWidth: 1)
                    .opacity(outlined ? 1 : 0)
            }
            .glassEffect(raised ? .regular : .identity, in: shape)
    }

    @ViewBuilder private var progressBar: some View {
        if tab.isLoading && isActive {
            GeometryReader { proxy in
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: proxy.size.width * max(tab.progress, 0.05), height: Tokens.progressHeight)
                    .animation(.easeOut(duration: 0.2), value: tab.progress)
            }
            .frame(height: Tokens.progressHeight)
            .transition(.opacity)
        }
    }
}

// MARK: - Suggestions

/// Up to four sites from history under the URL field, inside the editing tab.
private struct SuggestionList: View {
    let suggestions: [History.Suggestion]
    @Binding var selection: Int?
    let onOpen: (History.Suggestion) -> Void

    static let rowHeight: CGFloat = 28
    static let bottomPadding: CGFloat = 5
    static func height(for count: Int) -> CGFloat { count == 0 ? 0 : CGFloat(count) * rowHeight + bottomPadding }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                SuggestionRow(suggestion: suggestion, isSelected: selection == index)
                    .onHover { if $0 { selection = index } }
                    .onTapGesture { onOpen(suggestion) }
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, Self.bottomPadding)
    }
}

private struct SuggestionRow: View {
    let suggestion: History.Suggestion
    let isSelected: Bool
    /// The site icon the New Tab and History pages use, for sites History has no visit icon for.
    @State private var storeIcon: NSImage?

    private var icon: NSImage? {
        History.shared.icon(for: suggestion.site) ?? storeIcon
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .clipShape(.rect(cornerRadius: 3, style: .continuous))
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: Tokens.Icon.small))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: Tokens.faviconSize, height: Tokens.faviconSize)
            .task(id: suggestion.site.host) {
                let host = suggestion.site.host
                guard History.shared.icon(for: suggestion.site) == nil else { return }
                if let cached = IconStore.shared.cachedImage(for: host) {
                    storeIcon = cached
                } else if let fetched = await IconStore.shared.icon(for: host) {
                    storeIcon = NSImage(data: fetched.data)
                } else {
                    storeIcon = nil
                }
            }

            Text(highlighted)
                .font(.system(size: Tokens.tabTitleSize, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Lines the favicon and text up with the title row above (its padding minus the list's inset).
        .padding(.horizontal, Tokens.tabHorizontalPadding - 4)
        .frame(height: SuggestionList.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(isSelected ? 0.07 : 0))
        }
        .contentShape(.rect)
    }

    /// The domain with the typed letters in full strength and the rest dimmed.
    private var highlighted: AttributedString {
        var text = AttributedString()
        for (index, character) in suggestion.site.host.enumerated() {
            var part = AttributedString(String(character))
            part.foregroundColor = suggestion.matched.contains(index) ? .primary : .secondary
            text += part
        }
        return text
    }
}

// MARK: - Media row

/// Spectrum bars under the favicon, then play/pause, mute and a scrubber filling the rest.
/// Before the active tab's title: whether the page came entirely over HTTPS.
private struct ConnectionLock: View {
    let isSecure: Bool

    var body: some View {
        Image(systemName: isSecure ? "lock.fill" : "lock.slash.fill")
            .font(.system(size: Tokens.Icon.micro, weight: .semibold))
            .foregroundStyle(isSecure ? Color.secondary : Color.red)
            .accessibilityLabel(isSecure ? "Secure connection" : "Not secure")
    }
}

private struct MediaRow: View {
    let tab: Tab
    let isActive: Bool
    @State private var width: CGFloat = 0

    /// The full screen button gives way when it would leave the scrubber too short to use.
    private func hasRoomForFullScreen(_ media: MediaState) -> Bool {
        let buttons = 3 + (media.canGoPrevious ? 1 : 0) + (media.canGoNext ? 1 : 0)
        let rest = Tokens.tabHorizontalPadding * 2 + Tokens.faviconSize + 3 + 6 + 4
        return width - rest - CGFloat(buttons) * Tokens.mediaButtonSize >= Tokens.scrubberMinWidth
    }

    var body: some View {
        if let media = tab.media {
            HStack(spacing: 0) {
                SpectrumBars(isPlaying: media.isPlaying && !media.isMuted)
                    .frame(width: Tokens.faviconSize, height: Tokens.spectrumHeight)
                    .padding(.trailing, 3)
                MediaButton(symbol: media.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                            help: media.isMuted ? "Unmute" : "Mute") { tab.toggleMute() }
                // Previous/next only where the site handles them itself (playlists, queues).
                if media.canGoPrevious {
                    MediaButton(symbol: "backward.fill", help: "Previous") { tab.previousTrack() }
                        .transition(.opacity)
                }
                MediaButton(symbol: media.isPlaying ? "pause.fill" : "play.fill",
                            help: media.isPlaying ? "Pause" : "Play") { tab.togglePlayback() }
                if media.canGoNext {
                    MediaButton(symbol: "forward.fill", help: "Next") { tab.nextTrack() }
                        .transition(.opacity)
                }
                Spacer().frame(width: 6)
                Scrubber(tab: tab, media: media)
                if media.canFullScreen && hasRoomForFullScreen(media) {
                    MediaButton(symbol: media.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                help: media.isFullScreen ? "Exit Full Screen" : "Full Screen") { tab.toggleFullScreen() }
                        .padding(.leading, 4)
                        .transition(.opacity)
                }
            }
            .foregroundStyle(isActive ? .primary : .secondary)
            .padding(.horizontal, Tokens.tabHorizontalPadding)
            .animation(.snappy(duration: 0.2), value: media.canGoPrevious)
            .animation(.snappy(duration: 0.2), value: media.canGoNext)
            .animation(.snappy(duration: 0.2), value: media.canFullScreen)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
}

// MARK: - Find row

/// An x under the favicon that closes the row, the search field (magnifying glass inside), previous
/// and next, then the match count. Return finds the next match, Shift-Return the previous one, Esc closes.
private struct FindRow: View {
    let tab: Tab
    let isActive: Bool

    var body: some View {
        HStack(spacing: 0) {
            // Under the favicon (centered on it), where a call or media row has its indicator.
            CloseStyleButton(help: "Close Find") { tab.endFind() }
                .frame(width: Tokens.faviconSize)
                .padding(.trailing, 6)
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: Tokens.Icon.micro, weight: .medium))
                    .foregroundStyle(.secondary)
                FindField(tab: tab, focusRequest: tab.findFocusRequest)
            }
            .padding(.horizontal, 6)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .notLifting()
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(tab.findFound == false ? Color.red.opacity(0.14) : Color.primary.opacity(0.06))
            }
            .padding(.vertical, 2)
            .padding(.trailing, 4)
            MediaButton(symbol: "chevron.up", help: "Previous Match") { tab.find(tab.findQuery, mode: .previous) }
            MediaButton(symbol: "chevron.down", help: "Next Match") { tab.find(tab.findQuery) }
            Text(countLabel)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(tab.findFound == false ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .frame(minWidth: 24, alignment: .trailing)
                .help(tab.findCount.map { "\($0) matches" } ?? "")
        }
        .foregroundStyle(isActive ? .primary : .secondary)
        .padding(.horizontal, Tokens.tabHorizontalPadding)
        // Clicks between the controls shouldn't fall through to the tab (which opens the URL field).
        .contentShape(.rect)
        .onTapGesture {}
        .animation(.snappy(duration: 0.15), value: tab.findFound)
    }

    /// Number of matches, capped at 99+; blank before searching.
    private var countLabel: String {
        guard let count = tab.findCount else { return "" }
        return count > 99 ? "99+" : "\(count)"
    }
}

/// AppKit field for the find row: takes focus when opened (and on every Cmd-F), searches as you type.
private struct FindField: NSViewRepresentable {
    let tab: Tab
    let focusRequest: Int

    func makeNSView(context: Context) -> FindTextField {
        let field = FindTextField()
        field.stringValue = tab.findQuery
        field.placeholderString = "Find in Page"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: FindTextField, context: Context) {
        context.coordinator.tab = tab
        guard context.coordinator.focusedRequest != focusRequest else { return }
        context.coordinator.focusedRequest = focusRequest
        // The query may have been set from outside (the page's selection): typing replaces it.
        if field.stringValue != tab.findQuery {
            field.stringValue = tab.findQuery
            field.currentEditor()?.selectAll(nil)
        }
        field.requestFocus()
    }

    func makeCoordinator() -> Coordinator { Coordinator(tab: tab) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var tab: Tab
        var focusedRequest: Int?
        init(tab: Tab) { self.tab = tab }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            tab.find(field.stringValue, mode: .type)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                let backwards = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                tab.find(textView.string, mode: backwards ? .previous : .next)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                tab.endFind()
                return true
            default:
                return false
            }
        }
    }
}

// MARK: - Call row

/// A dot under the favicon in macOS's own colors (purple: sharing the screen, green: camera live,
/// orange: microphone live, gray: everything muted), the microphone, camera and screen-share
/// buttons, then the call's duration and a leave button.
private struct CallRow: View {
    let tab: Tab
    let isActive: Bool

    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .frame(width: Tokens.faviconSize)
                .padding(.trailing, 3)
                .help(dotHelp)
            if tab.microphone != .none {
                MediaButton(symbol: tab.microphone == .active ? "mic.fill" : "mic.slash.fill",
                            help: tab.microphone == .active ? "Mute Microphone" : "Unmute Microphone") {
                    tab.toggleMicrophone()
                }
                .foregroundStyle(tab.microphone == .muted ? AnyShapeStyle(.red) : AnyShapeStyle(.foreground))
            }
            if tab.camera != .none {
                MediaButton(symbol: tab.camera == .active ? "video.fill" : "video.slash.fill",
                            help: tab.camera == .active ? "Turn Camera Off" : "Turn Camera On") {
                    tab.toggleCamera()
                }
                .foregroundStyle(tab.camera == .muted ? AnyShapeStyle(.red) : AnyShapeStyle(.foreground))
            }
            if tab.isSharingScreen {
                MediaButton(symbol: "rectangle.on.rectangle.slash", help: "Stop Sharing Screen") {
                    tab.stopSharingScreen()
                }
                .foregroundStyle(.purple)
                .transition(.opacity)
            }
            Spacer(minLength: 6)
            if let start = tab.callStartedAt {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    Text(Self.duration(from: start, to: context.date))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                }
                .padding(.trailing, 2)
            }
            if tab.canLeave {
                MediaButton(symbol: "phone.down.fill", help: "Leave Call") { tab.leaveCall() }
                    .foregroundStyle(.red)
            }
        }
        .foregroundStyle(isActive ? .primary : .secondary)
        .padding(.horizontal, Tokens.tabHorizontalPadding)
        .animation(.snappy(duration: 0.2), value: tab.camera)
        .animation(.snappy(duration: 0.2), value: tab.microphone)
        .animation(.snappy(duration: 0.2), value: tab.isSharingScreen)
    }

    private var dotColor: Color {
        if tab.isSharingScreen { return .purple }
        if tab.camera == .active { return .green }
        if tab.microphone == .active { return .orange }
        return .secondary.opacity(0.5)
    }

    private var dotHelp: String {
        if tab.isSharingScreen { return "Sharing your screen" }
        if tab.camera == .active { return "Camera is on" }
        if tab.microphone == .active { return "Microphone is on" }
        return "Camera and microphone are muted"
    }

    static func duration(from start: Date, to now: Date) -> String {
        let s = max(Int(now.timeIntervalSince(start)), 0)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Notification row

/// An x under the favicon that dismisses the notifications (as the find row's x closes it), the
/// unread count (the site's own, else the notifications waiting), the latest notification cut to
/// fit, or "3 unread" when the site only gives a count, then a bell under the chevron that mutes the
/// site in Notification Center. Clicking the text opens the notification on the page, as clicking a
/// system notification would; only the x dismisses.
private struct NotificationRow: View {
    let tab: Tab
    let isActive: Bool
    @Environment(WindowState.self) private var state

    var body: some View {
        HStack(spacing: 0) {
            CloseStyleButton(help: "Dismiss Notifications") { tab.dismissNotifications() }
                .frame(width: Tokens.faviconSize)
                .padding(.trailing, 6)
            UnreadBadge(count: tab.unreadBadge)
                .padding(.trailing, 5)
            Text(label)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 4)
            if tab.notificationOrigin != nil {
                let muted = SystemNotifications.shared.isMuted(tab.notificationOrigin)
                let host = tab.url?.host() ?? "This Site"
                CloseStyleButton(symbol: muted ? "bell.slash.fill" : "bell.fill",
                                 help: muted ? "Unmute Notifications from \(host)" : "Mute Notifications from \(host)",
                                 tint: muted ? .red : nil) {
                    SystemNotifications.shared.toggleMute(for: tab)
                }
                .contentTransition(.symbolEffect(.replace, options: .speed(2)))
            }
        }
        .foregroundStyle(isActive ? .primary : .secondary)
        // Same insets as the title row with its chevron showing, so the bell sits under it.
        .padding(.leading, Tokens.tabHorizontalPadding)
        .padding(.trailing, Tokens.tabTrailingInset)
        .contentShape(.rect)
        .onTapGesture {
            state.activate(tab)
            if let latest = tab.notifications.last { tab.open(latest) }
        }
        .help(helpText)
        .animation(.snappy(duration: 0.15), value: tab.unreadBadge)
    }

    /// The latest notification's title in full strength, its text dimmed after it.
    private var label: AttributedString {
        guard let latest = tab.notifications.last else {
            let count = tab.unreadBadge
            return AttributedString(count.map { "\($0) unread" } ?? "Unread")
        }
        var title = AttributedString(latest.title)
        title.font = .system(size: 11, weight: .semibold)
        guard !latest.body.isEmpty else { return title }
        var body = AttributedString("  " + latest.body)
        body.foregroundColor = .secondary
        return title + body
    }

    private var helpText: String {
        guard let latest = tab.notifications.last else { return "" }
        let when = latest.date.formatted(.relative(presentation: .named))
        return [latest.title, latest.body, when].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// A red capsule with the count (99+ above 99), or a red dot when there's no number.
private struct UnreadBadge: View {
    let count: Int?

    var body: some View {
        if let count {
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: 9, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 15, minHeight: 15)
                .background(Capsule().fill(Color.red))
                .fixedSize()
                .contentTransition(.numericText())
        } else {
            Circle().fill(Color.red).frame(width: 8, height: 8)
        }
    }
}

// MARK: - Favourite rows

/// The New Tab tab's favourites, side by side like the pinned tabs: as many to a row as fit at
/// 15 ch each, balanced over the rows, with the same thin divider between neighbours.
private struct FavoriteRows: View {
    let items: [Bookmarks.Item]
    let open: (URL, String) -> Void

    var body: some View {
        // The layout works out the columns from the width it's given, in the same pass, so the
        // favourites appear in place rather than in one column and then sliding into two.
        FavoritesLayout(spacing: Tokens.pinnedColumnSpacing, minWidth: Tokens.pinnedTabMinWidth,
                        rowHeight: Tokens.mediaRowHeight, dividerWidth: Tokens.pinnedRulerHeight) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { FavoriteDivider().layoutValue(key: IsFavoriteDivider.self, value: true) }
                FavoriteRow(item: item, open: open)
                    .frame(height: Tokens.mediaRowHeight)
            }
        }
    }
}

nonisolated private struct IsFavoriteDivider: LayoutValueKey {
    static let defaultValue = false
}

/// Favourites in balanced rows, as many to a row as fit at the pinned tabs' minimum width, with a
/// divider centred in the gap between neighbours (a divider before a row's first item collapses).
private struct FavoritesLayout: Layout {
    var spacing: CGFloat
    var minWidth: CGFloat
    var rowHeight: CGFloat
    var dividerWidth: CGFloat

    /// As `PinnedTabs.balanced`: the fewest rows, filled evenly.
    private func rows(_ width: CGFloat, _ count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let fit = max(1, Int((width + spacing) / (minWidth + spacing)))
        let rows = (count + fit - 1) / fit
        let base = count / rows, extra = count % rows
        return (0..<rows).map { $0 < extra ? base + 1 : base }
    }

    private func split(_ subviews: Subviews) -> (items: [LayoutSubview], dividers: [LayoutSubview]) {
        (subviews.filter { !$0[IsFavoriteDivider.self] }, subviews.filter { $0[IsFavoriteDivider.self] })
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let items = split(subviews).items
        return CGSize(width: width, height: CGFloat(rows(width, items.count).count) * rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (items, dividers) = split(subviews)
        let height = rowHeight
        var index = 0
        var y = bounds.minY
        for count in rows(bounds.width, items.count) {
            let column = max(0, (bounds.width - spacing * CGFloat(count - 1)) / CGFloat(count))
            var x = bounds.minX
            for position in 0..<count {
                items[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                   proposal: ProposedViewSize(width: column, height: height))
                if index > 0 {
                    let divider = dividers[index - 1]
                    if position > 0 {
                        divider.place(at: CGPoint(x: x - spacing / 2, y: y), anchor: .top,
                                      proposal: ProposedViewSize(width: dividerWidth, height: height))
                    } else {
                        divider.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: .zero)
                    }
                }
                x += column + spacing
                index += 1
            }
            y += height
        }
    }
}

/// The pinned tabs' vertical divider, inset to suit the shorter row.
private struct FavoriteDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.10))
            .padding(.vertical, 5)
            .allowsHitTesting(false)
    }
}

/// A favourite bookmark under the New Tab tab: its site icon under the favicon, then its name.
/// Clicking it opens the site in a new tab, as the New Tab page's tiles did.
private struct FavoriteRow: View {
    let item: Bookmarks.Item
    let open: (URL, String) -> Void
    @State private var icon: NSImage?
    @State private var hovering = false

    init(item: Bookmarks.Item, open: @escaping (URL, String) -> Void) {
        self.item = item
        self.open = open
        // A cached icon from the first frame, so the row doesn't appear with a globe first.
        let host = URL(string: item.url)?.host() ?? ""
        _icon = State(initialValue: host.isEmpty ? nil : IconStore.shared.cachedImage(for: host))
    }

    private var host: String { URL(string: item.url)?.host() ?? "" }

    var body: some View {
        Button {
            if let url = URL(string: item.url) { open(url, item.title) }
        } label: {
            HStack(spacing: 0) {
                Group {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .clipShape(.rect(cornerRadius: 3, style: .continuous))
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: Tokens.Icon.mini))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: Tokens.faviconSize - 2, height: Tokens.faviconSize - 2)
                .frame(width: Tokens.faviconSize)
                .padding(.trailing, 8)
                Text(item.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(hovering ? .primary : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Tokens.tabHorizontalPadding - 4)
            .frame(maxHeight: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.07 : 0))
            }
            .padding(.horizontal, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .notLifting()
        .help(item.url)
        .task(id: host) {
            guard !host.isEmpty, icon == nil else { return }
            if let cached = IconStore.shared.cachedImage(for: host) {
                icon = cached
            } else if let fetched = await IconStore.shared.icon(for: host) {
                icon = NSImage(data: fetched.data)
            }
        }
    }
}

// MARK: - Transfer row

/// One download or upload: a progress ring under the favicon, the file name, what's left, then
/// pause/resume, Show in Finder or retry. While it's active, a red x cancels it; it sits exactly
/// under the tab's fold chevron. Once it's over, that spot stays empty (finished transfers are
/// cleared from the tab's context menu).
private struct TransferRow: View {
    let entry: TransferEntry
    let isActive: Bool

    var body: some View {
        HStack(spacing: 0) {
            switch entry {
            case .download(let item): downloadContent(item)
            case .upload(let item): uploadContent(item)
            }
            trailingButton
        }
        .foregroundStyle(isActive ? .primary : .secondary)
        // Same insets as the title row with its chevron showing.
        .padding(.leading, Tokens.tabHorizontalPadding)
        .padding(.trailing, Tokens.tabTrailingInset)
    }

    @ViewBuilder private func downloadContent(_ item: DownloadItem) -> some View {
        // Finished or failed: hovering the icon turns it into a close button, as a tab's favicon.
        let dismissable = item.state == .finished || item.state == .failed
        TransferIndicator(state: item.state, fraction: item.fraction,
                          onClose: dismissable ? { item.dismiss() } : nil)
            .frame(width: Tokens.faviconSize, height: Tokens.faviconSize)
            .padding(.trailing, 6)
        label(item.name)
        detailText(Self.detail(item))
        switch item.state {
        case .running:
            MediaButton(symbol: "pause.fill", help: "Pause Download") { item.pause() }
        case .paused:
            MediaButton(symbol: "play.fill", help: "Resume Download") { item.resume() }
        case .finished:
            MediaButton(symbol: "folder", help: "Show in Finder") { item.showInFinder() }
        case .failed:
            if item.canResume {
                MediaButton(symbol: "arrow.clockwise", help: "Retry Download") { item.resume() }
            }
        }
    }

    @ViewBuilder private func uploadContent(_ item: UploadItem) -> some View {
        let state: DownloadItem.State = switch item.phase {
        case .running: .running
        case .done: .finished
        case .failed: .failed
        }
        TransferIndicator(state: state, fraction: item.fraction, upward: true,
                          onClose: item.phase == .running ? nil : { item.cancel() })
            .frame(width: Tokens.faviconSize, height: Tokens.faviconSize)
            .padding(.trailing, 6)
        let name = item.name ?? "file"
        label(item.phase == .running ? "Uploading \(name)" : name)
        detailText(item.phase == .done ? "Done" : item.phase == .failed ? "Failed" : "\(Int(item.fraction * 100))%")
    }

    /// Running or paused: cancel. Finished and failed rows have none (their icon closes them), and no
    /// space kept for one either.
    @ViewBuilder private var trailingButton: some View {
        if entry.isActive {
            CloseStyleButton(help: "Cancel", tint: .red) {
                switch entry {
                case .download(let item): item.cancel()
                case .upload(let item): item.cancel()
                }
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(text)
    }

    private func detailText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .fixedSize()
    }

    /// "12 s", "45%", "3.1 MB", "Paused", "Done", "Failed".
    private static func detail(_ item: DownloadItem) -> String {
        switch item.state {
        case .running:
            if let left = item.secondsLeft, left >= 1 { return duration(left) }
            if let f = item.fraction { return "\(Int(f * 100))%" }
            return ByteCountFormatter.string(fromByteCount: item.received, countStyle: .file)
        case .paused: return "Paused"
        case .finished: return "Done"
        case .failed: return "Failed"
        }
    }

    private static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.up))
        return s < 60 ? "\(s) s" : s < 3600 ? "\(s / 60) min" : "\(s / 3600) h"
    }
}

/// Same size, inset and hover as the tab's fold chevron at the end of the title row, so the
/// transfer row's cancel button lines up under it.
private struct CloseStyleButton: View {
    var symbol = "xmark"
    let help: String
    var tint: Color?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Tokens.Icon.micro, weight: .semibold))
                .frame(width: Tokens.tabTrailingButtonSize, height: Tokens.tabTrailingButtonSize)
                .background {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(hovering ? 0.1 : 0))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
        .onHover { hovering = $0 }
        .notLifting()
        .help(help)
    }
}

/// A ring that fills with progress; an arrow inside while running, a check when done.
/// With `onClose` (a finished or failed transfer), hovering it shows a close button instead.
private struct TransferIndicator: View {
    let state: DownloadItem.State
    let fraction: Double?
    var upward = false
    var onClose: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        ZStack {
            if let onClose, hovering {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: Tokens.Icon.micro, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: Tokens.faviconSize + 6, height: Tokens.faviconSize + 6)
                        .background {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove from List")
                .notLifting()
                .transition(.opacity)
            } else {
                icon.transition(.opacity)
            }
        }
        .frame(width: Tokens.faviconSize + 6, height: Tokens.faviconSize + 6)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .padding(-3)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    @ViewBuilder private var icon: some View {
        ZStack {
            switch state {
            case .finished:
                Image(systemName: "checkmark.circle.fill").font(.system(size: Tokens.Icon.medium)).foregroundStyle(.green)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: Tokens.Icon.medium)).foregroundStyle(.orange)
            case .running, .paused:
                Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2)
                if let fraction {
                    Circle()
                        .trim(from: 0, to: max(fraction, 0.02))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.25), value: fraction)
                }
                Image(systemName: upward ? "arrow.up" : state == .paused ? "pause" : "arrow.down")
                    .font(.system(size: Tokens.Icon.micro, weight: .bold))
            }
        }
        .frame(width: Tokens.faviconSize, height: Tokens.faviconSize)
    }
}

private struct MediaButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: Tokens.Icon.mini, weight: .medium))
                // Twice the default speed: the swap should feel instant, not like an animation.
                .contentTransition(.symbolEffect(.replace, options: .speed(2)))
                .frame(width: Tokens.mediaButtonSize, height: Tokens.mediaButtonSize)
                .background {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(hovering ? 0.08 : 0))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .notLifting()
        .help(help)
    }
}

/// Decorative spectrum-analyzer bars. Not real frequency data: reading the audio would mean
/// rerouting the page's sound through Web Audio, which breaks on cross-origin media.
private struct SpectrumBars: View {
    let isPlaying: Bool
    private static let speeds: [Double] = [7.1, 9.7, 6.3, 8.9]
    private static let phases: [Double] = [0, 1.7, 3.1, 4.6]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: Tokens.spectrumBarGap) {
                ForEach(0..<Tokens.spectrumBars, id: \.self) { i in
                    RoundedRectangle(cornerRadius: Tokens.spectrumBarWidth / 2, style: .continuous)
                        .frame(width: Tokens.spectrumBarWidth, height: height(bar: i, time: t))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .animation(.easeOut(duration: 0.25), value: isPlaying)
        }
        .opacity(0.75)
    }

    private func height(bar i: Int, time t: Double) -> CGFloat {
        let rest: CGFloat = 2
        guard isPlaying else { return rest }
        let a = sin(t * Self.speeds[i] + Self.phases[i])
        let b = sin(t * Self.speeds[(i + 1) % 4] * 0.53 + Self.phases[(i + 2) % 4])
        let level = (a * 0.6 + b * 0.4 + 1) / 2   // 0…1
        return rest + CGFloat(level) * (Tokens.spectrumHeight - rest)
    }
}

/// Track, filled part and a small handle. Drag or click to seek.
private struct Scrubber: View {
    let tab: Tab
    let media: MediaState
    @State private var dragFraction: Double?
    @State private var hovering = false

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation(paused: !media.isPlaying || dragFraction != nil)) { context in
                let fraction = dragFraction ?? progress(at: context.date)
                track(width: proxy.size.width, fraction: fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(media.canSeek ? seekGesture(width: proxy.size.width) : nil)
        }
        .frame(height: Tokens.mediaButtonSize)
        .onHover { hovering = $0 }
        .notLifting()
    }

    private func progress(at date: Date) -> Double {
        guard media.canSeek else { return 0 }
        return min(max(media.time(at: date) / media.duration, 0), 1)
    }

    private func track(width: CGFloat, fraction: Double) -> some View {
        let handle = Tokens.scrubberHandleSize
        let usable = max(width - handle, 0)
        let x = handle / 2 + usable * fraction
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.14))
                .frame(height: Tokens.scrubberTrackHeight)
            Capsule()
                .fill(Color.primary.opacity(0.55))
                .frame(width: max(x, Tokens.scrubberTrackHeight), height: Tokens.scrubberTrackHeight)
            if media.canSeek {
                Circle()
                    .fill(.white)
                    .overlay { Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5) }
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                    .frame(width: handle, height: handle)
                    .scaleEffect(hovering || dragFraction != nil ? 1.2 : 1)
                    .offset(x: x - handle / 2)
                    .animation(.snappy(duration: 0.15), value: hovering)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func seekGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let usable = max(width - Tokens.scrubberHandleSize, 1)
                dragFraction = min(max((value.location.x - Tokens.scrubberHandleSize / 2) / usable, 0), 1)
            }
            .onEnded { _ in
                if let dragFraction { tab.seek(to: dragFraction) }
                dragFraction = nil
            }
    }
}

/// The tab's favicon, or the spectrum bars while media plays with its row folded away; hovering it turns
/// it into that tab's close button.
private struct Favicon: View {
    let tab: Tab
    /// The New Tab entry as the New Tab button: its icon, which doesn't turn into a close button.
    var showsPlus = false
    let onClose: () -> Void
    @State private var hovering = false

    /// Media playing with its row folded away: its bars stand in for the favicon, until it's paused.
    private var foldedMedia: MediaState? {
        guard let media = tab.media, media.isPlaying,
              tab.richKinds.contains(.media), !tab.unfoldedKinds.contains(.media) else { return nil }
        return media
    }

    /// The hover target and button reach a little past the 16pt icon without changing the layout.
    private static let hitOutset: CGFloat = 3

    var body: some View {
        ZStack {
            if hovering && !showsPlus {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: Tokens.Icon.micro, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: Tokens.faviconSize + Self.hitOutset * 2,
                               height: Tokens.faviconSize + Self.hitOutset * 2)
                        .background {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close Tab")
                .transition(.opacity)
            } else {
                icon
                    .frame(width: Tokens.faviconSize, height: Tokens.faviconSize)
                    .transition(.opacity)
            }
        }
        .frame(width: Tokens.faviconSize + Self.hitOutset * 2, height: Tokens.faviconSize + Self.hitOutset * 2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // Hovered, the favicon is the close button.
        .notLifting()
        .padding(-Self.hitOutset)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.25), value: foldedMedia != nil)
    }

    @ViewBuilder private var icon: some View {
        if showsPlus {
            Image(systemName: "plus")
                .font(.system(size: Tokens.Icon.mini, weight: .medium))
                .foregroundStyle(.secondary)
        } else if let media = foldedMedia {
            SpectrumBars(isPlaying: !media.isMuted)
                .frame(width: Tokens.faviconSize, height: Tokens.spectrumHeight)
                .transition(.opacity)
        } else if let page = tab.internalPage, page != .newTab {
            Image(systemName: page.symbol)
                .font(.system(size: Tokens.Icon.mini, weight: .medium))
                .foregroundStyle(.secondary)
        } else if let image = tab.favicon {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .clipShape(.rect(cornerRadius: 3, style: .continuous))
        } else if tab.showsNewTabPage {
            // A new tab is a place to search from, also when Back brought it there.
            Image(systemName: "magnifyingglass")
                .font(.system(size: Tokens.Icon.mini, weight: .medium))
                .foregroundStyle(.secondary)
        } else {
            Image(systemName: "globe")
                .font(.system(size: Tokens.Icon.small, weight: .regular))
                .foregroundStyle(.secondary)
        }
    }
}

/// The window's New Tab page in the tab list: one row that is the New Tab button while in the
/// background and a tab (with the address field, or its title once that loses focus) while shown.
private struct NewTabEntry: View {
    @Environment(WindowState.self) private var state

    var body: some View {
        TabRow(tab: state.newTabEntry, asButton: state.activeTabID != state.newTabEntry.id)
    }
}

// MARK: - URL field

/// AppKit text field so we control focus, select-all on open, Return, Esc and arrow keys precisely.
private struct URLField: NSViewRepresentable {
    let initialText: String
    /// Height below the field (the suggestion list) where a click doesn't count as clicking away.
    let keepOpenBelow: CGFloat
    let onChange: (String) -> Void
    let onMove: (Int) -> Void
    let onCommit: (String) -> Void
    /// Whether a blank tab should close with the field: not when the click went into its page.
    let onCancel: (_ closeIfBlank: Bool) -> Void
    /// The New Tab page's field: clicking away or focus moving elsewhere never closes it; it takes
    /// the focus back. Only Esc, Return or switching tabs end it.
    var keepsFocus = false

    func makeNSView(context: Context) -> AutoFocusTextField {
        let field = AutoFocusTextField()
        field.stringValue = initialText
        field.placeholderString = "Search or enter address"
        // A web address: without this, AutoFill reads "address" in the placeholder as a postal
        // address and opens its (empty-looking) contacts panel over the sidebar on every new tab.
        field.contentType = .URL
        field.isAutomaticTextCompletionEnabled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: Tokens.tabTitleSize, weight: .medium)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.watchClicks(on: field)
        return field
    }

    func updateNSView(_ field: AutoFocusTextField, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleNSView(_ field: AutoFocusTextField, coordinator: Coordinator) {
        coordinator.stopWatchingClicks()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: URLField
        private var finished = false
        private var clickMonitor: Any?

        init(parent: URLField) { self.parent = parent }

        /// Clicking anywhere outside the field and its suggestions with nothing typed closes the
        /// field, and a blank new tab with it, unless the click went into the page (a blank tab's
        /// New Tab page): then the tab stays.
        func watchClicks(on field: NSTextField) {
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak field] event in
                MainActor.assumeIsolated {
                    guard let self, let field, !self.finished, event.window === field.window else { return }
                    if self.parent.keepsFocus { return }
                    let frame = field.convert(field.bounds, to: nil)
                    // The field's row from the sidebar edge, plus the suggestions under it.
                    let keep = NSRect(x: 0, y: frame.minY - self.parent.keepOpenBelow - 8,
                                      width: frame.maxX + 40, height: frame.height + self.parent.keepOpenBelow + 16)
                    guard !keep.contains(event.locationInWindow) else { return }
                    let text = field.currentEditor()?.string ?? field.stringValue
                    let typed = !text.isEmpty && text != self.parent.initialText
                    let inPage = Self.isWebView(field.window?.contentView?.hitTest(event.locationInWindow))
                    guard !typed || inPage else { return }
                    self.finished = true
                    self.parent.onCancel(!inPage)
                }
                return event
            }
        }

        private static func isWebView(_ view: NSView?) -> Bool {
            var view = view
            while let current = view {
                if current is WKWebView { return true }
                view = current.superview
            }
            return false
        }

        func stopWatchingClicks() {
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
            clickMonitor = nil
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.onChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                finished = true
                parent.onCommit(textView.string)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                finished = true
                parent.onCancel(true)
                return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMove(1)
                return true
            case #selector(NSResponder.moveUp(_:)):
                parent.onMove(-1)
                return true
            default:
                return false
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard !finished else { return }
            // The New Tab page's field takes the focus straight back (a click in the page still
            // does what it does); if the field went away with the click (another tab), it's moot.
            if parent.keepsFocus, let field = notification.object as? NSTextField {
                DispatchQueue.main.async { [weak self, weak field] in
                    guard let self, let field, !self.finished, let window = field.window else { return }
                    window.makeFirstResponder(field)
                    field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
                }
                return
            }
            // Focus moving elsewhere (e.g. into the page) closes the field without navigating.
            finished = true
            parent.onCancel(false)
        }
    }
}

/// Takes focus when asked, as soon as it's in a window, and holds on to it for a moment: opening
/// the row from another tab's context menu switches tabs, which moves focus into that page.
final class FindTextField: NSTextField {
    private var wantsFocus = false

    func requestFocus() {
        wantsFocus = true
        focusIfWanted()
        for delay in [0.0, 0.1, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.focusIfWanted() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.wantsFocus = false }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusIfWanted()
    }

    private func focusIfWanted() {
        guard wantsFocus, let window else { return }
        // Already being edited: leave the caret and any typing alone.
        if currentEditor() != nil, window.firstResponder === currentEditor() { return }
        window.makeFirstResponder(self)
        currentEditor()?.selectAll(nil)
    }
}

final class AutoFocusTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
            self.currentEditor()?.selectAll(nil)
        }
    }
}
