import Foundation

/// Bookmarks in folders, stored in ~/Library/Application Support/Skoll/bookmarks.json. Two folders
/// are always there: Favorites (the tiles on the New Tab page) and Unsorted (where ⌘D puts things).
/// Managed on the Bookmarks page (skoll://bookmarks).
@Observable
final class Bookmarks {
    static let shared = Bookmarks()
    static let favoritesID = "favorites"
    static let unsortedID = "unsorted"

    struct Folder: Codable, Identifiable {
        var id: String
        var parent: String?
        var title: String
        /// "favorites" or "unsorted" for the two built-in folders.
        var special: String?
    }

    struct Item: Codable, Identifiable {
        var id: String
        var folder: String
        var title: String
        var url: String
        var added: Date
    }

    struct Snapshot: Codable {
        var folders: [Folder]
        var items: [Item]
    }

    private(set) var folders: [Folder] = []
    /// In display order within each folder.
    private(set) var items: [Item] = []
    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    static let fileURL: URL = {
        let dir = URL.applicationSupportDirectory.appending(path: "Skoll", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "bookmarks.json")
    }()

    var isEmpty: Bool { items.isEmpty && folders.allSatisfy { $0.special != nil } }
    var snapshot: Snapshot { Snapshot(folders: folders, items: items) }

    init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode(Snapshot.self, from: data) {
            folders = saved.folders
            items = saved.items
        }
        ensureBuiltInFolders()
    }

    private func ensureBuiltInFolders() {
        if let index = folders.firstIndex(where: { $0.id == Self.favoritesID }) {
            folders[index].title = "Favourites"  // its name in Skoll, whatever was saved before
        } else {
            folders.insert(Folder(id: Self.favoritesID, parent: nil, title: "Favourites", special: "favorites"), at: 0)
        }
        if !folders.contains(where: { $0.id == Self.unsortedID }) {
            folders.append(Folder(id: Self.unsortedID, parent: nil, title: "Unsorted", special: "unsorted"))
        }
    }

    /// Replaces everything (the demo data).
    func replaceAll(_ snapshot: Snapshot) {
        folders = snapshot.folders
        items = snapshot.items
        ensureBuiltInFolders()
        scheduleSave()
    }

    // MARK: Items

    func item(for url: URL?) -> Item? {
        guard let url else { return nil }
        let key = Self.key(url.absoluteString)
        return items.first { Self.key($0.url) == key }
    }

    @discardableResult
    func add(title: String, url: String, folder: String = unsortedID) -> Item {
        let folder = folders.contains { $0.id == folder } ? folder : Self.unsortedID
        let item = Item(id: Self.newID(), folder: folder, title: title.isEmpty ? url : title, url: url, added: .now)
        items.append(item)
        scheduleSave()
        return item
    }

    /// `before`: nil leaves the item where it is, .some(nil) moves it to the end, .some(id) in front of that item.
    func update(_ id: String, title: String? = nil, url: String? = nil, folder: String? = nil, before: String?? = nil) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        if let title, !title.isEmpty { item.title = title }
        if let url, !url.isEmpty { item.url = url }
        if let folder, folders.contains(where: { $0.id == folder }) { item.folder = folder }
        if let before {
            items.remove(at: index)
            if let before, let target = items.firstIndex(where: { $0.id == before }) {
                items.insert(item, at: target)
            } else {
                items.append(item)
            }
        } else {
            items[index] = item
        }
        scheduleSave()
    }

    func remove(_ ids: Set<String>) {
        items.removeAll { ids.contains($0.id) }
        scheduleSave()
    }

    // MARK: Folders

    func addFolder(title: String, parent: String?) -> Folder {
        let parent = parent.flatMap { id in folders.first { $0.id == id && $0.special == nil }?.id }
        let folder = Folder(id: Self.newID(), parent: parent, title: title, special: nil)
        folders.append(folder)
        scheduleSave()
        return folder
    }

    func updateFolder(_ id: String, title: String?) {
        guard let index = folders.firstIndex(where: { $0.id == id && $0.special == nil }), let title, !title.isEmpty else { return }
        folders[index].title = title
        scheduleSave()
    }

    /// Deletes the folder with its subfolders and their bookmarks. The built-in folders stay.
    func removeFolder(_ id: String) {
        guard folders.contains(where: { $0.id == id && $0.special == nil }) else { return }
        var doomed: Set<String> = [id]
        var grew = true
        while grew {
            grew = false
            for folder in folders where folder.parent.map(doomed.contains) == true && !doomed.contains(folder.id) {
                doomed.insert(folder.id)
                grew = true
            }
        }
        folders.removeAll { doomed.contains($0.id) }
        items.removeAll { doomed.contains($0.folder) }
        scheduleSave()
    }

    /// Top-level folders other than Favorites and Unsorted, in order, then their children.
    func children(of parent: String?) -> [Folder] {
        folders.filter { $0.parent == parent && $0.special == nil }
    }

    func items(in folder: String) -> [Item] { items.filter { $0.folder == folder } }

    // MARK: Saving

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: Self.fileURL, options: .atomic) }
        }
    }

    private static func newID() -> String { "b" + UUID().uuidString.prefix(8).lowercased() }

    /// URLs compare without the scheme, "www." and a trailing slash.
    private static func key(_ url: String) -> String {
        var s = url.lowercased()
        for prefix in ["https://", "http://"] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}
