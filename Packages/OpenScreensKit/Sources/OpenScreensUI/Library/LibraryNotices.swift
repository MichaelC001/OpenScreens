import OpenScreensCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

extension View {
    /// Puts what the user has to know about the library's own file above this
    /// view: that it was damaged, or that changes are not being saved.
    func libraryNotices() -> some View {
        modifier(LibraryNotices())
    }
}

private struct LibraryNotices: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let library = model.library
        content.safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if let file = library.damagedFile {
                    LibraryNotice(title: "Your library could not be read", detail: whereabouts(of: file)) {
                        #if os(macOS)
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([file])
                        }
                        .glassButtonStyle()
                        #endif
                        Button("OK") {
                            library.dismissDamagedFile()
                        }
                        .glassProminentButtonStyle()
                    }
                }
                if let problem = library.problem {
                    LibraryNotice(title: title(for: problem), detail: detail(for: problem)) {
                        Button("Try Again") {
                            library.saveNow()
                        }
                        .glassProminentButtonStyle()
                    }
                }
            }
            .animation(.snappy, value: library.damagedFile)
            .animation(.snappy, value: library.problem)
        }
    }

    private func title(for problem: LibraryStore.Problem) -> LocalizedStringKey {
        switch problem {
        case .cannotBeOpened: "Your library could not be opened"
        case .cannotBeSaved: "Changes to your library are not being saved"
        }
    }

    private func detail(for problem: LibraryStore.Problem) -> Text {
        switch problem {
        case .cannotBeOpened(let reason): Text("\(reason) Nothing is saved until it can be opened.")
        case .cannotBeSaved(let reason): Text(verbatim: reason)
        }
    }

    /// What became of a damaged library. Its file is named on the Mac only:
    /// on iPhone and iPad there is no getting at it.
    private func whereabouts(of file: URL) -> Text {
        #if os(macOS)
        Text("It was kept as “\(file.lastPathComponent)”, and a new one was started. An automatic backup can be restored in Settings, under Privacy & Backup.")
        #else
        Text("It was kept, and a new one was started. An automatic backup can be restored in Settings, under Privacy & Backup.")
        #endif
    }
}

/// Something that is wrong, and what can be done about it, on glass.
private struct LibraryNotice<Actions: View>: View {
    let title: LocalizedStringKey
    let detail: Text
    @ViewBuilder let actions: Actions

    var body: some View {
        // The buttons beside the words where there is room for both, and
        // below them on a phone held upright.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                message
                    .frame(idealWidth: 360, maxWidth: .infinity, alignment: .leading)
                HStack { actions }
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                message
                HStack { actions }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // Never narrower than this, or the window would take it that the
        // words need no width at all, and a card taller than the screen.
        .frame(minWidth: 300)
        .glassPanel(cornerRadius: 16, tint: .orange.opacity(0.12))
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .transition(.move(edge: .top).combined(with: .opacity))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .contain)
    }

    private var message: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.semibold))
                detail
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
