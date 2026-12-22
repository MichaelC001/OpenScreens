import Foundation
import OpenScreensCore
import Testing
@testable import OpenScreensUI

/// What the app does about the library's file as it comes and goes.
struct LibraryFileTests {
    /// A folder of the test's own, removed by the caller.
    private func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensLibrary-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A model that asks nothing of the network when it becomes active.
    private func model(library: LibraryStore) throws -> AppModel {
        let model = try SessionTesting.model(library: library, tailscale: TailscaleDirectory(source: { nil }))
        model.settings.showsNearbyComputers = false
        return model
    }

    /// The disk was full, and has room again. Nothing was saved until
    /// something else was changed.
    @Test func whatCouldNotBeSavedIsSavedWhenTheAppComesBack() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = directory.appending(path: "Not There Yet", directoryHint: .isDirectory)
        let file = folder.appending(path: "Library.json")
        let model = try model(library: LibraryStore(fileURL: file, backupsDirectory: nil))
        defer { model.resignActive() }
        model.library.add(SessionTesting.computer(port: 5900))
        model.library.saveNow()
        #expect(model.library.problem != nil)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model.becomeActive()

        #expect(model.library.problem == nil)
        #expect(LibraryStore(fileURL: file, backupsDirectory: nil).computers.count == 1)
    }

    /// The app was started before its files could be opened, and is brought
    /// to the front when they can be.
    @Test func whatCouldNotBeOpenedIsThereWhenTheAppComesBack() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "Library.json")
        let earlier = LibraryStore(fileURL: file, backupsDirectory: nil)
        let computer = earlier.add(SessionTesting.computer(port: 5900))
        earlier.saveNow()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        let model = try model(library: LibraryStore(fileURL: file, backupsDirectory: nil))
        defer { model.resignActive() }
        #expect(model.library.computers.isEmpty)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        model.becomeActive()

        #expect(model.library.computer(computer.id) != nil)
        #expect(model.library.problem == nil)
    }
}
