#if os(macOS)
import AppKit
import Foundation
import OpenScreensCore
import RFBTestServer
import SwiftUI
import Testing
@testable import OpenScreensUI

/// The library window's layout, measured in a real window that is never put
/// on screen.
@Suite(
    .serialized,
    .enabled("A window needs a display to be laid out for.") {
        await MainActor.run { !NSScreen.screens.isEmpty }
    })
struct LibraryLayoutTests {

    private func makeModel() throws -> AppModel {
        // Named by a path in the temporary directory: a plain name would
        // become a file in ~/Library/Preferences for every run.
        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults)
        // Nothing here asks Tailscale about anyone's real tailnet.
        settings.tailscaleEnabled = false
        return AppModel(
            library: LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: settings,
            credentials: CredentialStore(storage: InMemorySecretStorage()))
    }

    @Test(arguments: [CGSize(width: 320, height: 200),
                      CGSize(width: 640, height: 200),
                      CGSize(width: 200, height: 320)])
    func aPreviewKeepsTheCardInsideItsColumn(_ screenSize: CGSize) throws {
        let model = try makeModel()
        let computer = Computer(name: "Studio", host: "studio.local", settings: .defaults(for: .mac))
        let image = try #require(DemoDesktop.testCard(
            width: Int(screenSize.width), height: Int(screenSize.height)))
        model.previews.save(image, for: computer.id)

        for width in [150.0, 220.0, 340.0] {
            let placeholder = ImageRenderer(content: ComputerCard(computer: computer)
                .environment(model))
            placeholder.proposedSize = ProposedViewSize(width: width, height: nil)
            model.settings.savesSessionPreviews = false
            let withoutPreview = try #require(placeholder.nsImage).size

            model.settings.savesSessionPreviews = true
            let preview = ImageRenderer(content: ComputerCard(computer: computer, isSelected: true)
                .environment(model))
            preview.proposedSize = ProposedViewSize(width: width, height: nil)
            let withPreview = try #require(preview.nsImage).size
            #expect(abs(withPreview.width - width) < 1,
                    "preview card exceeds its column: \(withPreview), column \(width)")
            #expect(abs(withPreview.height - withoutPreview.height) < 1,
                    "preview changes the card height: \(withPreview) vs \(withoutPreview)")
        }
    }

    @Test func compactAndTaggedCardsStayInsideTheirColumn() throws {
        let model = try makeModel()
        let computer = Computer(
            name: "Production Database Server",
            host: "db-01.internal.example.com",
            tags: ["SQL", "Backup", "Print", "Replication"],
            settings: .defaults(for: .linux))

        for (isCompact, width) in [(false, 210.0), (true, 150.0)] {
            let renderer = ImageRenderer(
                content: ComputerCard(computer: computer, isCompact: isCompact).environment(model))
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
            let size = try #require(renderer.nsImage).size
            #expect(size.width <= width + 1, "card exceeded column width \(width): \(size)")
        }
    }

    /// A card with tags is taller than one without, and the pictures of a
    /// row are to stand beside each other all the same.
    @Test(arguments: LibraryCardSize.allCases, [false, true])
    func theCardsOfARowStartAtTheSameHeight(_ size: LibraryCardSize, isNarrow: Bool) async throws {
        let model = try makeModel()
        let tagged = Computer(
            name: "Studio", host: "studio.local", tags: ["render"], settings: .defaults(for: .mac))
        let plain = Computer(name: "Air", host: "air.local", settings: .defaults(for: .mac))

        var frames: [UUID: CGRect] = [:]
        let grid = LazyVGrid(columns: LibraryGrid.columns(size, isNarrow: isNarrow)) {
            ForEach([tagged, plain]) { computer in
                ComputerCard(computer: computer, isCompact: size == .compact)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        frames[computer.id] = $0
                    }
            }
        }
        let host = NSHostingView(rootView: grid.environment(model).frame(width: 480, height: 400))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        let deadline = ContinuousClock.now + .seconds(10)
        while frames.count < 2, ContinuousClock.now < deadline {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        let first = try #require(frames[tagged.id])
        let second = try #require(frames[plain.id])
        #expect(second.minX > first.minX, "the two are not beside each other")
        #expect(first.height > second.height + 5, "tags no longer make a card taller")
        #expect(abs(first.minY - second.minY) < 0.5, "one starts at \(first.minY), the other at \(second.minY)")
    }

    /// The library in a window of the smallest size the app allows, and the
    /// split view it is made of once SwiftUI has built it.
    private func makeWindow(
        for model: AppModel, showing section: LibraryFilter
    ) async throws -> (NSWindow, NSView, NSSplitView) {
        let host = NSHostingView(
            rootView: LibraryView(showing: section)
                .environment(model)
                .frame(minWidth: 720, minHeight: 440))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 440),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host

        var split: NSSplitView?
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            window.layoutIfNeeded()
            split = host.firstDescendant(NSSplitView.self)
            if split != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        // One more pass, so that what is measured is the settled layout.
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        return (window, host, try #require(split))
    }

    /// What the library can be showing when there is little or nothing in
    /// it, which is when the detail is text rather than a list.
    enum Case: String, CaseIterable, CustomTestStringConvertible {
        case emptyLibrary
        case oneComputer
        case noFavorites
        case nobodyNearby

        var testDescription: String { rawValue }

        var section: LibraryFilter {
            switch self {
            case .emptyLibrary, .oneComputer: .all
            case .noFavorites: .favorites
            case .nobodyNearby: .nearby
            }
        }

        var hasComputer: Bool {
            self == .oneComputer || self == .noFavorites
        }
    }

    /// Whatever the library shows has to fit the window it is in. A split
    /// view that asks for more height than the window has is centred in it,
    /// and then the top of the sidebar, with its first rows, lies above the
    /// window's edge: the sidebar looks empty.
    @Test(arguments: Case.allCases)
    func theSplitViewFitsItsWindow(_ state: Case) async throws {
        let model = try makeModel()
        if state.hasComputer {
            model.library.add(Computer(
                name: "Studio", host: "studio.local", settings: .defaults(for: .mac)))
        }
        let (window, host, split) = try await makeWindow(for: model, showing: state.section)
        defer { window.close() }

        let frame = split.convert(split.bounds, to: host)
        #expect(frame.minY >= host.bounds.minY - 1, "the split view starts above the window: \(frame)")
        #expect(frame.maxY <= host.bounds.maxY + 1, "the split view ends below the window: \(frame)")
    }

    /// The app's asking for a star lies at the foot of the library, and is
    /// made of words that may not be cut short. A window finds out how small
    /// it may be made by asking its views how small they can be, and such
    /// words answer for no width at all with a letter to a line: the card
    /// once asked for more height than any window has, and the library and
    /// the sidebar were pushed out of theirs.
    @Test(arguments: [SupportModel.Showing.question, .thanks])
    func theSplitViewFitsItsWindowWithTheQuestionAtItsFoot(_ showing: SupportModel.Showing) async throws {
        let model = try makeModel()
        model.library.add(Computer(
            name: "Studio", host: "studio.local", settings: .defaults(for: .mac)))

        // How small the window may be made with nothing at its foot.
        let leastWithout: CGSize
        do {
            let (window, host, _) = try await makeWindow(for: model, showing: .all)
            defer { window.close() }
            leastWithout = host.fittingSize
        }

        // A question that is due, in a model that is allowed to ask it.
        var prompt = SupportPrompt()
        let start = Date.now - 10 * 24 * 60 * 60
        for index in 0..<SupportPrompt.Rule.sessionsBeforeAsking {
            prompt.sessionUsed(
                connectedFor: SupportPrompt.Rule.usefulSessionLength,
                at: start + Double(index) * 2 * 24 * 60 * 60)
        }
        model.settings.supportPrompt = prompt
        model.support.isQuiet = false
        if showing == .thanks {
            model.support.followedStarLink(fromQuestion: true)
        }
        #expect(model.support.showing == showing)

        let (window, host, split) = try await makeWindow(for: model, showing: .all)
        defer { window.close() }

        let frame = split.convert(split.bounds, to: host)
        #expect(frame.minY >= host.bounds.minY - 1, "the split view starts above the window: \(frame)")
        #expect(frame.maxY <= host.bounds.maxY + 1, "the split view ends below the window: \(frame)")
        // And the window may be made as small as it could be without it.
        #expect(
            host.fittingSize.height <= leastWithout.height + 1,
            "the least window grew from \(leastWithout) to \(host.fittingSize)")
        #expect(host.fittingSize.width <= leastWithout.width + 1)
    }

    /// The notice that an update is waiting lies above the library, beside
    /// the sidebar. Laid across the whole window it covered the sidebar's
    /// first rows, All Computers among them: the sidebar does not move down
    /// for it as the library does.
    @Test func theUpdateNoticeKeepsOffTheSidebar() async throws {
        let model = try makeModel()
        model.library.add(Computer(
            name: "Studio", host: "studio.local", settings: .defaults(for: .mac)))

        // Nothing in the window is shaped like the notice while there is
        // nothing to say, so what is found below is the notice.
        do {
            let (window, host, _) = try await makeWindow(for: model, showing: .all)
            defer { window.close() }
            #expect(host.viewsShapedLikeANotice().isEmpty)
        }

        // Found while a session is open, which is when the notice is all
        // there is to see of an update: the sheet waits to be asked for.
        model.updates.isBusy = { true }
        model.updates.engineMoved(
            to: .available(.init(version: "9.0.0", build: "900"), isDownloaded: false),
            userInitiated: false)
        let (window, host, split) = try await makeWindow(for: model, showing: .all)
        defer { window.close() }

        let sidebar = try #require(split.arrangedSubviews.first)
        let sidebarFrame = sidebar.convert(sidebar.bounds, to: nil)
        let notice = try #require(
            host.viewsShapedLikeANotice().first, "the notice is not in the library")
        let frame = notice.convert(notice.bounds, to: nil)
        #expect(
            frame.minX >= sidebarFrame.maxX - 1,
            "the notice \(frame) lies over the sidebar \(sidebarFrame)")
        #expect(frame.maxX <= host.bounds.maxX + 1, "the notice \(frame) runs out of the window")
    }
}

private extension NSView {
    func firstDescendant<View: NSView>(_ type: View.Type) -> View? {
        for subview in subviews {
            if let match = subview as? View { return match }
            if let match = subview.firstDescendant(type) { return match }
        }
        return nil
    }

    /// The views a notice on glass is drawn in: SwiftUI gives glass a view
    /// of its own, and the notice is a strip of it, wide and one or two
    /// lines high. A window that is not on screen tells assistive software
    /// nothing, so the notice cannot be found the way that software would.
    func viewsShapedLikeANotice() -> [NSView] {
        var found: [NSView] = []
        func look(in view: NSView) {
            let frame = view.convert(view.bounds, to: nil)
            if String(describing: type(of: view)).contains("GraphicsView"),
               (40...90).contains(frame.height), frame.width > 200 {
                found.append(view)
            }
            for subview in view.subviews { look(in: subview) }
        }
        look(in: self)
        return found
    }
}
#endif
