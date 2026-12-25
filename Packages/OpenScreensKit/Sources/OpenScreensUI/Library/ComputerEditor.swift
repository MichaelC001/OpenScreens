import OpenScreensCore
import SwiftUI

/// Add or edit a computer.
struct ComputerEditor: View {
    /// What the editor was opened for.
    struct Request: Identifiable {
        let id = UUID()
        var computer: Computer
        var isNew: Bool

        static func new(_ computer: Computer) -> Request {
            Request(computer: computer, isNew: true)
        }

        static func edit(_ computer: Computer) -> Request {
            Request(computer: computer, isNew: false)
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private let isNew: Bool
    @State private var draft: Computer
    @State private var portText: String
    @State private var password = ""
    @State private var passwordEdited = false
    @State private var sshPassword = ""
    @State private var sshPasswordEdited = false
    @State private var tagsText: String
    /// The folders of this device it may use, once they have been looked up.
    @State private var folders: [SharedFolder] = []

    init(request: Request) {
        isNew = request.isNew
        _draft = State(initialValue: request.computer)
        _portText = State(initialValue: String(request.computer.port))
        _tagsText = State(initialValue: request.computer.tags.joined(separator: ", "))
    }

    private var parsedPort: Int? {
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)),
              (1...65535).contains(port) else { return nil }
        return port
    }

    private var canSave: Bool {
        !draft.host.trimmingCharacters(in: .whitespaces).isEmpty && parsedPort != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                computerSection
                signInSection
                ConnectionSettingsForm(
                    settings: $draft.settings, kind: draft.kind, remoteProtocol: draft.remoteProtocol, folders: $folders)
                tunnelSection
                organizeSection
            }
            .formStyle(.grouped)
            .onAppear { folders = model.sharedFolders.folders(for: draft.id) }
            .navigationTitle(isNew ? "New Computer" : "Edit Computer")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save", action: save)
                        .disabled(!canSave)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520, idealHeight: 680)
        #endif
    }

    // MARK: - Sections

    private var computerSection: some View {
        Section {
            TextField("Name", text: $draft.name, prompt: Text("Optional"))
                .named("Name")
            TextField("Address", text: $draft.host, prompt: Text("Host name or IP address"))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .named("Address")
            TextField("Port", text: $portText, prompt: Text(verbatim: String(draft.remoteProtocol.defaultPort)))
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .named("Port")
            Picker("Kind", selection: $draft.kind) {
                ForEach(ComputerKind.allCases) { kind in
                    Label(kind.title, systemImage: kind.symbolName).tag(kind)
                }
            }
            .onChange(of: draft.kind) { old, new in
                // Switching between Mac and non-Mac changes what is possible,
                // so move to that kind's sensible defaults.
                if old.isApple != new.isApple, isNew {
                    draft.settings = new.isApple
                        ? model.settings.defaultConnection
                        : ConnectionSettings.defaults(for: new)
                }
                // A Mac shares its screen one way. A new computer starts with
                // what its kind usually offers: Remote Desktop on Windows.
                if new.isApple {
                    draft.remoteProtocol = .vnc
                } else if isNew {
                    draft.remoteProtocol = .suggested(for: new)
                }
            }
            if !draft.kind.isApple {
                Picker("Connect With", selection: $draft.remoteProtocol) {
                    ForEach(ScreenSharingProtocol.allCases) { remoteProtocol in
                        Text(remoteProtocol.title).tag(remoteProtocol)
                    }
                }
                .onChange(of: draft.remoteProtocol) { old, new in
                    // The port follows unless it was set to something else.
                    if parsedPort == old.defaultPort {
                        portText = String(new.defaultPort)
                    }
                }
            }
        } header: {
            Text("Computer")
        } footer: {
            if parsedPort == nil {
                Text("The port must be a number between 1 and 65535.")
                    .foregroundStyle(.orange)
            }
        }
    }

    private var signInSection: some View {
        Section {
            TextField(
                "User Name",
                text: Binding(
                    get: { draft.username ?? "" },
                    set: { draft.username = $0.isEmpty ? nil : $0 }),
                prompt: Text(draft.kind.isApple
                    ? "macOS account name"
                    : draft.remoteProtocol == .rdp ? "Windows account name or email" : "Optional"))
                .textContentType(.username)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .named("User Name")
            SecureField(
                "Password",
                text: Binding(
                    get: { password },
                    set: {
                        password = $0
                        passwordEdited = true
                    }),
                prompt: Text(storedPasswordPrompt(kind: .screenSharing)))
                .textContentType(.password)
                .named("Password")
        } header: {
            Text("Sign In")
        } footer: {
            Text("Passwords are stored in your keychain, never in the library file. Leave the password empty to be asked each time.")
        }
    }

    private var tunnelSection: some View {
        Section {
            Toggle("Connect Through SSH", isOn: $draft.ssh.isEnabled)
            if draft.ssh.isEnabled {
                TextField("SSH Server", text: $draft.ssh.host, prompt: Text("Same as the computer"))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .named("SSH Server")
                TextField(
                    "SSH Port",
                    text: Binding(
                        get: { String(draft.ssh.port) },
                        set: { draft.ssh.port = Int($0) ?? 22 }))
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .named("SSH Port")
                TextField("SSH User Name", text: $draft.ssh.username, prompt: Text("Same as above"))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .named("SSH User Name")
                Picker("Authentication", selection: $draft.ssh.authentication) {
                    ForEach(SSHAuthentication.allCases) { method in
                        Text(method.title).tag(method)
                    }
                }
                if draft.ssh.authentication == .password {
                    SecureField(
                        "SSH Password",
                        text: Binding(
                            get: { sshPassword },
                            set: {
                                sshPassword = $0
                                sshPasswordEdited = true
                            }),
                        prompt: Text(storedPasswordPrompt(kind: .ssh)))
                        .named("SSH Password")
                } else {
                    SSHKeyPicker(selection: $draft.ssh.keyID)
                }
            }
        } header: {
            Text("Secure Tunnel")
        } footer: {
            Text("Carries the whole connection inside SSH. The computer needs Remote Login turned on. High Performance mode is not available through a tunnel, so the connection uses Standard.")
        }
    }

    /// The computer's group, shown as "None" when it names a group that is
    /// not in the library. The reference itself is only changed by choosing.
    private var groupSelection: Binding<UUID?> {
        Binding {
            model.library.group(of: draft)?.id
        } set: {
            draft.groupID = $0
        }
    }

    private var organizeSection: some View {
        Section("Organize") {
            Toggle("Favorite", isOn: $draft.isFavorite)
            Picker("Group", selection: groupSelection) {
                Text("None").tag(UUID?.none)
                ForEach(model.library.groups) { group in
                    Text(group.name).tag(UUID?.some(group.id))
                }
            }
            Picker("Colour", selection: $draft.tint) {
                ForEach(ComputerTint.allCases) { tint in
                    Label {
                        Text(tint.title)
                    } icon: {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(tint.color ?? draft.kind.defaultColor)
                    }
                    .tag(tint)
                }
            }
            TextField("Tags", text: $tagsText, prompt: Text("work, studio"))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .named("Tags")
            let suggestions = suggestedTags
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(suggestions, id: \.self) { tag in
                            let current = Computer.tags(from: tagsText)
                            let isSelected = current.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                            Button {
                                toggleSuggestedTag(tag)
                            } label: {
                                Label(tag, systemImage: isSelected ? "checkmark" : "plus")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(.quaternary),
                                        in: .capsule)
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            #if os(macOS)
            // Waking is the Mac app's: an iPhone or iPad app may not send
            // to everyone on a network. What a Mac has written here stays.
            TextField("Wake-on-LAN Address", text: Binding(
                get: { draft.macAddress ?? "" },
                set: { draft.macAddress = $0.isEmpty ? nil : $0 }),
                prompt: Text("aa:bb:cc:dd:ee:ff"))
                .autocorrectionDisabled()
            #endif
            TextField("Notes", text: $draft.notes, axis: .vertical)
                .lineLimit(2...5)
        }
    }

    private var suggestedTags: [String] {
        let available = model.library.availableTags(for: draft)
        return available.group + available.global
    }

    private func toggleSuggestedTag(_ tag: String) {
        var current = Computer.tags(from: tagsText)
        if current.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            current.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
        } else {
            current.append(tag)
        }
        tagsText = current.joined(separator: ", ")
    }

    private func storedPasswordPrompt(kind: CredentialStore.Kind) -> LocalizedStringKey {
        !isNew && model.credentials.hasPassword(for: draft.id, kind: kind) ? "Saved" : "Optional"
    }

    // MARK: - Saving

    private func save() {
        guard let port = parsedPort else { return }
        draft.host = draft.host.trimmingCharacters(in: .whitespaces)
        draft.name = draft.name.trimmingCharacters(in: .whitespaces)
        draft.port = port
        draft.tags = Computer.tags(from: tagsText)

        let saved: Computer
        if isNew {
            saved = model.library.add(draft)
        } else {
            model.library.update(draft)
            saved = draft
        }
        model.sharedFolders.setFolders(folders, for: saved.id)
        model.sessions.session(for: saved.id)?.share(folders)
        if passwordEdited {
            try? model.credentials.setPassword(password, for: saved.id, kind: .screenSharing)
        }
        if sshPasswordEdited {
            try? model.credentials.setPassword(sshPassword, for: saved.id, kind: .ssh)
        }
        dismiss()
    }
}
