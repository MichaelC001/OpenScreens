import Foundation
import OpenScreensCore

/// A section of the library, as chosen in the sidebar.
public enum LibraryFilter: Hashable, Sendable {
    case all
    case favorites
    case recents
    case group(UUID)
    case groupTag(UUID, String)
    case tag(String)
    /// Computers found on the local network. Not part of the library.
    case nearby
    /// Devices in the user's tailnet. Not part of the library.
    case tailscale

    func title(in library: LibraryStore) -> String {
        switch self {
        case .all: String(localized: "All Computers")
        case .favorites: String(localized: "Favorites")
        case .recents: String(localized: "Recents")
        case .group(let id): library.group(id)?.name ?? String(localized: "Group")
        case .groupTag(let id, let tag):
            if let name = library.group(id)?.name {
                "\(name) — #\(tag)"
            } else {
                "#\(tag)"
            }
        case .tag(let tag): "#\(tag)"
        case .nearby: String(localized: "Nearby")
        case .tailscale: "Tailscale"
        }
    }

    var symbolName: String {
        switch self {
        case .all: "square.grid.2x2"
        case .favorites: "star"
        case .recents: "clock"
        case .group: "folder"
        case .groupTag, .tag: "number"
        case .nearby: "dot.radiowaves.left.and.right"
        case .tailscale: "point.3.connected.trianglepath.dotted"
        }
    }

    /// Whether this section lists what was found rather than what is saved.
    var isDiscovery: Bool {
        self == .nearby || self == .tailscale
    }

    /// Computers in this section, before search and sorting.
    func computers(in library: LibraryStore) -> [Computer] {
        switch self {
        case .all: library.computers
        case .favorites: library.favorites
        case .recents: library.recents
        case .group(let id): library.computers(in: id)
        case .groupTag(let id, let tag):
            library.computers(in: id).filter {
                $0.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
            }
        case .tag(let tag):
            library.computers.filter {
                $0.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
            }
        case .nearby, .tailscale: []
        }
    }

    /// Recents have a natural order of their own; everything else follows
    /// the user's chosen sort.
    var hasIntrinsicOrder: Bool {
        self == .recents
    }
}

extension Computer {
    /// Whether the computer matches a search string.
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(needle)
            || host.localizedCaseInsensitiveContains(needle)
            || (username?.localizedCaseInsensitiveContains(needle) ?? false)
            || notes.localizedCaseInsensitiveContains(needle)
            || tags.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

extension Set<Computer.ID> {
    /// What is selected of the computers that can be seen: of `computers`,
    /// those that are not only under tags that are folded up.
    ///
    /// The selection outlives a change of section, a search and the folding
    /// up of a tag. A computer that is out of sight is not to be opened, or
    /// deleted along with others, because it was selected before.
    func visible(among computers: [Computer], folded: Set<LibraryTagSection.ID> = []) -> Self {
        let shown = folded.isEmpty
            ? computers
            : LibraryTagSection.group(computers).filter { !folded.contains($0.id) }.flatMap(\.computers)
        return intersection(shown.map(\.id))
    }
}
