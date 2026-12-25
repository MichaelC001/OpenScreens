#if os(macOS)
import AppKit
import OpenScreensCore
import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Attaches the session window's toolbar, using `ToolbarSpacer` on macOS 26+
    /// and a plain grouped toolbar on macOS 15.
    @ViewBuilder
    func sessionToolbar(for session: RemoteSession) -> some View {
        if #available(macOS 26.0, *) {
            toolbar {
                SessionToolbar(session: session)
            }
        } else {
            toolbar {
                LegacySessionToolbar(session: session)
            }
        }
    }
}

/// The session window's toolbar on macOS 26+, with fixed spacers separating
/// groups into distinct glass capsules.
@available(macOS 26.0, *)
private struct SessionToolbar: ToolbarContent {
    let session: RemoteSession

    var body: some ToolbarContent {
        SessionModeToolbarItem(session: session)
        if session.microphoneUse != .off {
            SessionMicrophoneToolbarItem(session: session)
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        SessionInputToolbarItems(session: session)
        ToolbarSpacer(.fixed, placement: .primaryAction)
        SessionDisplayToolbarItems(session: session)
        ToolbarSpacer(.fixed, placement: .primaryAction)
        SessionMoreToolbarItem(session: session)
    }
}

/// The session window's toolbar on macOS 15, where `ToolbarSpacer` does not
/// exist yet.
private struct LegacySessionToolbar: ToolbarContent {
    let session: RemoteSession

    var body: some ToolbarContent {
        SessionModeToolbarItem(session: session)
        if session.microphoneUse != .off {
            SessionMicrophoneToolbarItem(session: session)
        }
        SessionInputToolbarItems(session: session)
        SessionDisplayToolbarItems(session: session)
        SessionMoreToolbarItem(session: session)
    }
}

private struct SessionModeToolbarItem: ToolbarContent {
    let session: RemoteSession

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Menu {
                QualityMenuItems(session: session)
            } label: {
                ConnectionBadge(session: session)
            }
            .menuIndicator(.hidden)
            .help("Connection mode")
            .disabled(!session.isConnected)
        }
    }
}

/// There for as long as a program on the other computer records.
private struct SessionMicrophoneToolbarItem: ToolbarContent {
    let session: RemoteSession

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            MicrophoneButton(session: session)
        }
    }
}

private struct SessionInputToolbarItems: ToolbarContent {
    let session: RemoteSession

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu("Shortcuts", systemImage: "command") {
                ShortcutMenuItems(session: session)
            }
            .help("Send a keyboard shortcut")

            Menu("Clipboard", systemImage: "doc.on.clipboard") {
                ClipboardMenuItems(session: session)
            }
            .help("Clipboard")
        }
    }
}

private struct SessionDisplayToolbarItems: ToolbarContent {
    let session: RemoteSession

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu("Display", systemImage: "display") {
                DisplayMenuItems(session: session)
                ScalingMenuItems(session: session)
            }
            .help("Displays and scaling")

            Button("Screenshot", systemImage: "camera") {
                SessionActions.saveScreenshot(of: session)
            }
            .help("Save a picture of the remote screen")
        }
    }
}

private struct SessionMoreToolbarItem: ToolbarContent {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let session: RemoteSession

    @State private var showsCurtainPrompt = false
    @State private var showsInspector = false
    @State private var showsTypeText = false
    @State private var showsFilePicker = false

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu("More", systemImage: "ellipsis") {
                RemoteActionMenuItems(session: session) {
                    if session.isCurtained {
                        session.setCurtain(false)
                    } else {
                        showsCurtainPrompt = true
                    }
                }
                Button("Type Text…", systemImage: "text.cursor") {
                    showsTypeText = true
                }
                .disabled(!session.canSendInput)
                if !session.isDemo {
                    Button("Browse Files…", systemImage: "folder") {
                        openWindow(id: WindowID.files, value: session.computer)
                    }
                }
                if session.fileTransfers.canUpload {
                    Button("Send Files…", systemImage: "arrow.up.doc") {
                        showsFilePicker = true
                    }
                    .disabled(!session.canDropFiles)
                }
                Divider()
                @Bindable var settings = model.settings
                Toggle(isOn: $settings.showsStatisticsOverlay) {
                    Label("Show Statistics", systemImage: "chart.bar")
                }
                Button("Connection Settings…", systemImage: "slider.horizontal.3") {
                    showsInspector = true
                }
                ReconnectButton(session: session)
                if !session.isSaved, !session.isDemo {
                    Divider()
                    Button("Save to Library", systemImage: "plus.square.on.square") {
                        session.saveToLibrary()
                    }
                }
            }
            .help("More")
            .curtainPrompt(for: session, isPresented: $showsCurtainPrompt)
            .sheet(isPresented: $showsInspector) {
                SessionSettingsSheet(session: session)
            }
            .sheet(isPresented: $showsTypeText) {
                TypeTextSheet(session: session)
            }
            .fileImporter(
                isPresented: $showsFilePicker, allowedContentTypes: [.item, .folder],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    session.sendFiles(urls)
                }
            }
        }
    }
}

/// Edits the connection settings of a live session.
struct SessionSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let session: RemoteSession
    @State private var draft = ConnectionSettings()
    @State private var folders: [SharedFolder] = []

    var body: some View {
        NavigationStack {
            Form {
                ConnectionSettingsForm(
                    settings: $draft, kind: session.computer.kind, remoteProtocol: session.computer.remoteProtocol,
                    isDemo: session.isDemo, folders: $folders, folderProblems: session.folderProblems)
            }
            .formStyle(.grouped)
            .navigationTitle(session.computer.displayName)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        session.share(folders)
                        session.apply(draft)
                        dismiss()
                    }
                    .disabled(draft == session.computer.settings && folders == session.folders)
                }
            }
        }
        .frame(minWidth: 500, idealWidth: 540, minHeight: 480, idealHeight: 620)
        // The computer's own settings, as on iPhone and iPad: applying the
        // ones in force would save what a way of holding a phone had laid
        // over them as an edit.
        .onAppear {
            draft = session.computer.settings
            folders = session.folders
        }
    }
}

/// Session actions that need AppKit.
enum SessionActions {
    /// Asks where to save a screenshot of the remote screen, then writes it.
    static func saveScreenshot(of session: RemoteSession) {
        guard let image = session.screenshot(),
              let file = ScreenshotEncoder.file(image, for: session.computer.displayName) else {
            NSSound.beep()
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [file.type]
        panel.nameFieldStringValue = file.name
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try file.data.write(to: url, options: .atomic)
            } catch {
                NSApp.presentError(error)
            }
        }
    }

    /// Puts a screenshot of the remote screen on the clipboard.
    static func copyScreenshot(of session: RemoteSession) {
        guard let image = session.screenshot() else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([NSImage(cgImage: image, size: .zero)])
    }

    /// Resizes the session window so the remote screen fits it exactly.
    static func fitWindow(to session: RemoteSession, window: NSWindow?) {
        guard let window, let screen = window.screen else { return }
        let remote = session.remoteSize
        guard remote.width > 0, remote.height > 0 else { return }
        let scale = window.backingScaleFactor
        var content = CGSize(width: remote.width / scale, height: remote.height / scale)
        let chrome = window.frame.height - window.contentLayoutRect.height
        let available = CGSize(
            width: screen.visibleFrame.width,
            height: screen.visibleFrame.height - chrome)
        let shrink = min(1, available.width / content.width, available.height / content.height)
        content = CGSize(width: content.width * shrink, height: content.height * shrink)
        var frame = window.frame
        let newSize = CGSize(width: content.width, height: content.height + chrome)
        frame.origin.y += frame.height - newSize.height
        frame.size = newSize
        frame.origin.x = min(max(frame.origin.x, screen.visibleFrame.minX), screen.visibleFrame.maxX - newSize.width)
        frame.origin.y = max(frame.origin.y, screen.visibleFrame.minY)
        window.setFrame(frame, display: true, animate: true)
    }
}
#endif
