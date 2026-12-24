import Foundation
import Observation

/// A folder on this device that a computer may use while a session with it
/// is open.
public struct SharedFolder: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    /// What it is called, and what the drive is called there.
    public var name: String
    /// Where it was when it was chosen, to show to the user.
    public var path: String
    /// Finds it again, also after it was moved. On iPhone and iPad it is also
    /// what lets the app at it.
    public var bookmark: Data
    /// Whether the computer may look at what is in it and change nothing.
    public var isReadOnly: Bool

    /// - Parameter url: A folder the user chose.
    public init(_ url: URL, isReadOnly: Bool = false) throws {
        let isAccessing = url.startAccessingSecurityScopedResource()
        defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
        id = UUID()
        name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
        path = url.path(percentEncoded: false)
        bookmark = try url.bookmarkData()
        self.isReadOnly = isReadOnly
    }

    /// Where it is now, if it is still there. No disk is connected for it.
    func locate() -> URL? {
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #endif
        var isStale = false
        return try? URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &isStale)
    }
}

/// Which folders of this device each computer may use.
///
/// They are kept beside the library and not in it. A folder is on this device
/// and on no other, and the library goes to the others through iCloud, and
/// into files people give to each other.
@MainActor
@Observable
public final class SharedFolderStore {
    private var folders: [UUID: [SharedFolder]]
    @ObservationIgnored private let fileURL: URL?

    /// - Parameter fileURL: Where they are kept. With none they are gone with
    ///   the store, which is what a test wants.
    public init(fileURL: URL? = StorageLocation.sharedFoldersFile) {
        self.fileURL = fileURL
        folders = fileURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([UUID: [SharedFolder]].self, from: $0) } ?? [:]
    }

    public func folders(for computer: UUID) -> [SharedFolder] { folders[computer] ?? [] }

    public func setFolders(_ new: [SharedFolder], for computer: UUID) {
        guard new != folders(for: computer) else { return }
        folders[computer] = new.isEmpty ? nil : new
        save()
    }

    /// Forgets those of computers that are gone.
    public func removeAll(for computers: some Sequence<UUID>) {
        var changed = false
        for computer in computers where folders.removeValue(forKey: computer) != nil { changed = true }
        if changed { save() }
    }

    public func removeAll() {
        folders = [:]
        guard let fileURL else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(folders) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
