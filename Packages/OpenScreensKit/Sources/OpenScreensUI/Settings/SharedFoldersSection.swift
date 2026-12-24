import OpenScreensCore
import SwiftUI

/// The folders of this device that a computer reached by Remote Desktop may
/// use, as a section of a form.
struct SharedFoldersSection: View {
    @Binding var folders: [SharedFolder]
    /// Those an open session does without, and why.
    var problems: [SharedFolder.ID: SharedFolderProblem] = [:]

    @State private var isAdding = false
    @State private var couldNotAdd: String?

    var body: some View {
        Section {
            ForEach($folders) { $folder in
                row($folder)
            }
            .onDelete { folders.remove(atOffsets: $0) }
            Button("Add Folder…", systemImage: "plus") { isAdding = true }
                .fileImporter(
                    isPresented: $isAdding, allowedContentTypes: [.folder], allowsMultipleSelection: true,
                    onCompletion: add)
        } header: {
            Text("Folders")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let couldNotAdd {
                    Text(couldNotAdd).foregroundStyle(.orange)
                }
                Text("While you are connected, the computer has these folders as drives. Windows shows them under This PC. The list stays on this device.")
            }
        }
    }

    private func row(_ folder: Binding<SharedFolder>) -> some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.wrappedValue.name)
                    if let note = note(folder.wrappedValue) {
                        note.font(.caption).lineLimit(2)
                    }
                }
            } icon: {
                Image(systemName: "folder")
            }
            Spacer()
            Picker("Access to \(folder.wrappedValue.name)", selection: folder.isReadOnly) {
                Text("Read & Write").tag(false)
                Text("Read Only").tag(true)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            #if os(macOS)
            Button("Stop Sharing \(folder.wrappedValue.name)", systemImage: "minus.circle") {
                folders.removeAll { $0.id == folder.wrappedValue.id }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            #endif
        }
    }

    /// What is wrong with a folder, or else where it is. On an iPhone where
    /// it is means nothing to anybody.
    private func note(_ folder: SharedFolder) -> Text? {
        switch problems[folder.id] {
        case .notFound:
            return Text("This folder could not be opened. It may have been moved or deleted.").foregroundStyle(.orange)
        case .refused:
            return Text("The computer did not accept this folder. Its settings may not allow any.").foregroundStyle(.orange)
        case nil:
            #if os(macOS)
            return Text((folder.path as NSString).abbreviatingWithTildeInPath).foregroundStyle(.secondary)
            #else
            return nil
            #endif
        }
    }

    private func add(_ result: Result<[URL], any Error>) {
        couldNotAdd = nil
        guard case .success(let urls) = result else { return }
        for url in urls {
            do {
                let folder = try SharedFolder(url)
                // Not twice, however often it is chosen.
                guard !folders.contains(where: { $0.path == folder.path }) else { continue }
                folders.append(folder)
            } catch {
                couldNotAdd = String(localized: "“\(url.lastPathComponent)” could not be added: \(error.localizedDescription)")
            }
        }
    }
}
