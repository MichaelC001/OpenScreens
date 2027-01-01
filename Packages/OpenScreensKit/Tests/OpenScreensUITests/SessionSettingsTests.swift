import Foundation
import OpenScreensCore
import RFBTestServer
import Testing
@testable import OpenScreensUI

/// Where a change made in an open session goes, and what it leaves alone.
@Suite(.serialized)
struct SessionSettingsTests {

    private func openSession() throws -> (RemoteSession, AppModel, Computer.ID) {
        let model = try SessionTesting.model()
        let computer = model.library.add(SessionTesting.computer(port: 5900))
        return (model.sessions.open(computer), model, computer.id)
    }

    /// The session wrote back every setting as it had been when it was
    /// opened, and with that undid what had been changed in the library
    /// since.
    @Test func aChangeMadeInASessionLeavesOtherSettingsAsTheLibraryHasThem() throws {
        let (session, model, id) = try openSession()
        defer { model.sessions.close(session) }
        // In the library's editor, with the session open.
        model.library.update(id) {
            $0.settings.sharedClipboard = false
            $0.settings.curtainMessage = "Back at nine"
        }

        // With a control of the session, and in its settings sheet.
        session.update { $0.scaling = .fill }
        var draft = session.computer.settings
        draft.frameRate = 30
        session.apply(draft)

        let saved = try #require(model.library.computer(id)).settings
        #expect(saved.scaling == .fill)
        #expect(saved.frameRate == 30)
        #expect(!saved.sharedClipboard)
        #expect(saved.curtainMessage == "Back at nine")
        // The session goes on as it was in everything else.
        #expect(session.settings.scaling == .fill)
        #expect(session.settings.frameRate == 30)
        #expect(session.settings.sharedClipboard)
    }

    /// Connect Using… is for one session. With a session already open it was
    /// saved as the computer's own setting.
    @Test func connectingWithOneOffSettingsIsNotSavedForAnOpenSessionEither() throws {
        let (session, model, id) = try openSession()
        defer { model.sessions.close(session) }
        let computer = try #require(model.library.computer(id))

        #expect(model.sessions.open(computer) { $0.observeOnly = true } === session)
        #expect(session.settings.observeOnly)
        #expect(try #require(model.library.computer(id)).settings.observeOnly == false)

        // Nor along with the next thing that is changed in the session.
        session.update { $0.scaling = .fill }
        let saved = try #require(model.library.computer(id)).settings
        #expect(saved.scaling == .fill)
        #expect(!saved.observeOnly)
        #expect(session.settings.observeOnly)
    }

    /// A picture of the screen is saved as a session closes. Deleting a
    /// computer removed its picture and then closed its session, which left
    /// one behind that nothing would remove again.
    @Test func deletingAComputerWithAnOpenSessionLeavesNoPictureOfItsScreen() async throws {
        let server = try SessionTesting.server()
        let model = try SessionTesting.model()
        let computer = model.library.add(SessionTesting.computer(port: try await server.start()))
        let session = model.sessions.open(computer)
        defer { server.stop() }
        session.start()
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        try #require(await SessionTesting.waitUntil { SessionTesting.hasPicture(session) })

        model.delete([computer.id])

        #expect(model.sessions.sessions.isEmpty)
        #expect(model.library.computers.isEmpty)
        #expect(model.previews.image(for: computer.id) == nil)
    }

    /// The library as another device has it after deleting a computer.
    private func library(of model: AppModel, without id: Computer.ID) -> LibraryDocument {
        var document = model.library.document
        document.computers.removeAll { $0.id == id }
        document.tombstones[id.uuidString] = Date.now.addingTimeInterval(1)
        return document
    }

    /// A deletion that came through iCloud took the computer from the
    /// library, and left the picture of its screen on this device for good.
    @Test func aComputerDeletedOnAnotherDeviceTakesItsPictureAlong() throws {
        let model = try SessionTesting.model()
        let deleted = model.library.add(SessionTesting.computer(port: 5900))
        let kept = model.library.add(SessionTesting.computer(port: 5901))
        let image = try #require(DemoDesktop.testCard())
        model.previews.save(image, for: deleted.id)
        model.previews.save(image, for: kept.id)

        #expect(model.library.merge(library(of: model, without: deleted.id)))

        #expect(model.library.computers.map(\.id) == [kept.id])
        #expect(model.previews.image(for: deleted.id) == nil)
        #expect(model.previews.image(for: kept.id) != nil)
    }

    /// The session is left alone, and saves no picture when it is closed.
    @Test func aSessionWithAComputerDeletedOnAnotherDeviceLeavesNoPicture() async throws {
        let server = try SessionTesting.server()
        let model = try SessionTesting.model()
        let computer = model.library.add(SessionTesting.computer(port: try await server.start()))
        let session = model.sessions.open(computer)
        defer { server.stop() }
        session.start()
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        try #require(await SessionTesting.waitUntil { SessionTesting.hasPicture(session) })

        #expect(model.library.merge(library(of: model, without: computer.id)))
        #expect(session.phase == .connected)
        model.sessions.close(session)

        #expect(model.previews.image(for: computer.id) == nil)
    }

    // MARK: Folders

    /// Any folder does: nobody connects, so nobody looks at what is in it.
    private func folder(isReadOnly: Bool = false) throws -> SharedFolder {
        try SharedFolder(FileManager.default.temporaryDirectory, isReadOnly: isReadOnly)
    }

    @Test func foldersChosenInASessionAreThereInTheNext() throws {
        let model = try SessionTesting.model()
        let computer = model.library.add(SessionTesting.computer(port: 3389, kind: .windows))
        let folders = [try folder(), try folder(isReadOnly: true)]
        let session = model.sessions.open(computer)
        #expect(session.folders.isEmpty)
        session.share(folders)
        model.sessions.close(session)

        let next = model.sessions.open(computer)
        #expect(next.folders == folders)
        next.share([])
        model.sessions.close(next)
        #expect(model.sharedFolders.folders(for: computer.id).isEmpty)
    }

    /// Nothing of a computer that is not in the library stays on this device.
    @Test func foldersOfAQuickConnectionAreKeptOnceItIsSaved() throws {
        let model = try SessionTesting.model()
        let session = model.sessions.open(ConnectionTarget(host: "windows-pc", kind: .windows))
        defer { model.sessions.close(session) }
        let folders = [try folder()]
        session.share(folders)
        #expect(session.folders == folders)
        #expect(model.sharedFolders.folders(for: session.computer.id).isEmpty)

        session.saveToLibrary()
        #expect(model.sharedFolders.folders(for: session.computer.id) == folders)
    }

    enum Removal: CaseIterable { case here, onAnotherDevice, everything }

    @Test(arguments: Removal.allCases)
    func foldersAreForgottenWithTheirComputer(removed: Removal) throws {
        let model = try SessionTesting.model()
        let gone = model.library.add(SessionTesting.computer(port: 3389, kind: .windows))
        let kept = model.library.add(SessionTesting.computer(port: 3390, kind: .windows))
        let folders = [try folder()]
        model.sharedFolders.setFolders(folders, for: gone.id)
        model.sharedFolders.setFolders(folders, for: kept.id)
        switch removed {
        case .here: model.delete([gone.id])
        case .onAnotherDevice: #expect(model.library.merge(library(of: model, without: gone.id)))
        case .everything: model.eraseAllContent(everywhere: false)
        }
        #expect(model.sharedFolders.folders(for: gone.id).isEmpty)
        #expect(model.sharedFolders.folders(for: kept.id) == (removed == .everything ? [] : folders))
    }
}
