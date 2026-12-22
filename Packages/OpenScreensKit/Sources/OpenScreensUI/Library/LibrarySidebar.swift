import OpenScreensCore
import SwiftUI

/// The library's sidebar: built-in sections, the user's groups and tags.
struct LibrarySidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var filter: LibraryFilter?

    @State private var renamingGroup: ComputerGroup?
    @State private var editingGroupTags: ComputerGroup?
    @State private var groupName = ""
    @State private var showsNewGroup = false

    var body: some View {
        List(selection: $filter) {
            Section {
                row(.all, count: model.library.computers.count)
                row(.favorites, count: model.library.favorites.count)
                row(.recents, count: model.library.recents.count)
            }

            Section("Groups") {
                ForEach(model.library.groups) { group in
                    Label(group.name, systemImage: group.symbolName)
                        .badge(model.library.computers(in: group.id).count)
                        .tag(LibraryFilter.group(group.id))
                        .contextMenu {
                            Button("Rename…", systemImage: "pencil") {
                                groupName = group.name
                                renamingGroup = group
                            }
                            Button("Group Tags…", systemImage: "number") {
                                editingGroupTags = group
                            }
                            Button("Delete Group", systemImage: "trash", role: .destructive) {
                                if case .group(let id) = filter, id == group.id { filter = .all }
                                if case .groupTag(let id, _) = filter, id == group.id { filter = .all }
                                model.library.deleteGroup(group.id)
                            }
                        }
                        .dropDestination(for: String.self) { items, _ in
                            move(items, to: group.id)
                        }
                }
                .onMove { offsets, destination in
                    model.library.moveGroups(fromOffsets: offsets, toOffset: destination)
                }

                Button("New Group", systemImage: "plus") {
                    groupName = ""
                    showsNewGroup = true
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            if let selectedGroup = activeGroup,
               case let groupTags = model.library.groupTags(for: selectedGroup.id),
               !groupTags.isEmpty {
                Section("\(selectedGroup.name) Tags") {
                    ForEach(groupTags, id: \.self) { tag in
                        Label(tag, systemImage: "number")
                            .badge(groupTagCount(tag, in: selectedGroup.id))
                            .tag(LibraryFilter.groupTag(selectedGroup.id, tag))
                            .contextMenu {
                                Button("Remove Tag from Group", systemImage: "trash", role: .destructive) {
                                    if filter == .groupTag(selectedGroup.id, tag) {
                                        filter = .group(selectedGroup.id)
                                    }
                                    model.library.removeGroupTag(tag, from: selectedGroup.id)
                                }
                            }
                    }
                }
            }

            let tags = model.library.globalTags
            if !tags.isEmpty {
                Section("Tags") {
                    ForEach(tags, id: \.self) { tag in
                        Label(tag, systemImage: "number")
                            .tag(LibraryFilter.tag(tag))
                    }
                }
            }

            if model.settings.showsNearbyComputers || model.showsTailscale {
                Section("Discover") {
                    if model.settings.showsNearbyComputers {
                        row(.nearby, count: model.nearbyComputers.count)
                    }
                    if model.showsTailscale {
                        row(.tailscale, count: model.tailnetComputers.filter(\.isOnline).count)
                    }
                }
            }
        }
        .onChange(of: model.settings.showsNearbyComputers) { _, shows in
            if !shows, filter == .nearby { filter = .all }
        }
        .onChange(of: model.showsTailscale) { _, shows in
            if !shows, filter == .tailscale { filter = .all }
        }
        .navigationTitle("OpenScreens")
        .alert("New Group", isPresented: $showsNewGroup) {
            TextField("Name", text: $groupName)
            Button("Create") {
                let name = groupName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                let group = model.library.addGroup(named: name)
                filter = .group(group.id)
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            "Rename Group",
            isPresented: Binding(
                get: { renamingGroup != nil },
                set: { if !$0 { renamingGroup = nil } })
        ) {
            TextField("Name", text: $groupName)
            Button("Rename") {
                let name = groupName.trimmingCharacters(in: .whitespaces)
                if var group = renamingGroup, !name.isEmpty {
                    group.name = name
                    model.library.update(group)
                }
                renamingGroup = nil
            }
            Button("Cancel", role: .cancel) {
                renamingGroup = nil
            }
        }
        .sheet(item: $editingGroupTags) { group in
            GroupTagsSheet(groupID: group.id)
        }
    }

    private var activeGroup: ComputerGroup? {
        switch filter {
        case .group(let id), .groupTag(let id, _):
            model.library.group(id)
        default:
            nil
        }
    }

    private func groupTagCount(_ tag: String, in groupID: UUID) -> Int {
        model.library.computers(in: groupID).filter {
            $0.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
        }.count
    }

    private func row(_ item: LibraryFilter, count: Int) -> some View {
        Label(item.title(in: model.library), systemImage: item.symbolName)
            .badge(count)
            .tag(item)
    }

    /// Handles computers dropped on a group. The payload is the computer's ID.
    @discardableResult
    private func move(_ items: [String], to group: UUID) -> Bool {
        let ids = items.compactMap(UUID.init(uuidString:))
        for id in ids {
            model.library.update(id) { $0.groupID = group }
        }
        return !ids.isEmpty
    }
}

/// The menu for one computer, used as a context menu and from the "more" button.
struct ComputerMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.libraryActions) private var actions
    let computer: Computer

    var body: some View {
        Button("Connect", systemImage: "play.fill") {
            actions.connect(computer, nil)
        }

        Menu("Connect Using", systemImage: "slider.horizontal.3") {
            ForEach(QualityMode.allCases) { quality in
                if quality != .highPerformance || computer.kind.isApple {
                    Button(quality.title, systemImage: quality.symbolName) {
                        actions.connect(computer) { $0.quality = quality }
                    }
                }
            }
            Divider()
            Button("Observe Only", systemImage: "eye") {
                actions.connect(computer) { $0.observeOnly = true }
            }
        }

        #if os(macOS)
        // A broadcast on the local network, which iOS does not let an app
        // send without an entitlement Apple grants case by case.
        if let address = computer.macAddress.flatMap({ MACAddress($0) }) {
            Button("Wake", systemImage: "power") {
                Task {
                    // Best effort: a sleeping computer cannot say whether
                    // the signal reached it.
                    try? await WakeOnLAN.wake(address)
                }
            }
        }
        #endif

        Button("Browse Files…", systemImage: "folder") {
            actions.browseFiles(computer)
        }

        Divider()

        Button("Edit…", systemImage: "pencil") {
            actions.edit(computer)
        }
        Button("Duplicate", systemImage: "plus.square.on.square") {
            model.library.duplicate(computer.id)
        }
        Button(
            computer.isFavorite ? "Remove from Favorites" : "Add to Favorites",
            systemImage: computer.isFavorite ? "star.slash" : "star"
        ) {
            model.library.toggleFavorite(computer.id)
        }

        if !model.library.groups.isEmpty {
            Menu("Move to Group", systemImage: "folder") {
                // A computer can name a group that is not here; it is then
                // in none.
                let current = model.library.group(of: computer)?.id
                Button("None") {
                    model.library.update(computer.id) { $0.groupID = nil }
                }
                .disabled(current == nil)
                Divider()
                ForEach(model.library.groups) { group in
                    Button(group.name, systemImage: group.symbolName) {
                        model.library.update(computer.id) { $0.groupID = group.id }
                    }
                    .disabled(current == group.id)
                }
            }
        }

        Menu("Tags", systemImage: "number") {
            let available = model.library.availableTags(for: computer)
            if let group = model.library.group(of: computer), !available.group.isEmpty {
                Section(group.name) {
                    ForEach(available.group, id: \.self) { tag in
                        tagToggleButton(tag)
                    }
                }
            }
            if !available.global.isEmpty {
                if available.group.isEmpty {
                    ForEach(available.global, id: \.self) { tag in
                        tagToggleButton(tag)
                    }
                } else {
                    Section("Global Tags") {
                        ForEach(available.global, id: \.self) { tag in
                            tagToggleButton(tag)
                        }
                    }
                }
            }
            if !available.group.isEmpty || !available.global.isEmpty {
                Divider()
            }
            Button("New Tag…", systemImage: "plus") {
                actions.addTag(computer)
            }
        }

        Divider()

        Button("Copy Address", systemImage: "doc.on.doc") {
            Pasteboard.copy(computer.displayAddress)
        }
        if let url = ConnectionTarget.url(for: computer) {
            ShareLink("Share Link", item: url)
        }

        Divider()

        Button("Delete…", systemImage: "trash", role: .destructive) {
            actions.delete([computer.id])
        }
    }

    private func tagToggleButton(_ tag: String) -> some View {
        let isAssigned = computer.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
        return Button {
            model.library.toggleTag(tag, on: computer.id)
        } label: {
            if isAssigned {
                Label(tag, systemImage: "checkmark")
            } else {
                Text(tag)
            }
        }
    }
}

/// Manages tags that belong to a single group and only appear inside it.
struct GroupTagsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let groupID: UUID
    @State private var newTag = ""

    private var group: ComputerGroup? {
        model.library.group(groupID)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Add a tag", text: $newTag, prompt: Text("SQL, Backup, Print"))
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .onSubmit(addEnteredTags)
                        Button("Add", action: addEnteredTags)
                            .disabled(Computer.tags(from: newTag).isEmpty)
                    }
                } footer: {
                    Text("Group tags appear only inside this group and in its computers' tag menu, without cluttering other groups.")
                }

                let tags = model.library.groupTags(for: groupID)
                if !tags.isEmpty {
                    Section("Group Tags") {
                        ForEach(tags, id: \.self) { tag in
                            HStack {
                                Label(tag, systemImage: "number")
                                Spacer()
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    model.library.removeGroupTag(tag, from: groupID)
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(group.map { String(localized: "\($0.name) Tags") } ?? String(localized: "Group Tags"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 400, height: 360)
        #endif
    }

    private func addEnteredTags() {
        for tag in Computer.tags(from: newTag) {
            model.library.addGroupTag(tag, to: groupID)
        }
        newTag = ""
    }
}

/// Puts text on the clipboard, on either platform.
enum Pasteboard {
    static func copy(_ string: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #else
        UIPasteboard.general.string = string
        #endif
    }
}
