import Foundation
import RDP
import Testing
@testable import OpenScreensCore

/// The folders of this device that a computer may use: how they are kept, and
/// what a session is told of them.
@MainActor
@Suite struct SharedFolderTests {
    /// Removed with all that is in it when the test is over.
    private final class Scratch {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensFolders-\(UUID().uuidString)", directoryHint: .isDirectory)
        init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }

        var file: URL { url.appending(path: "SharedFolders.json") }

        func folder(_ name: String, isReadOnly: Bool = false) throws -> SharedFolder {
            let folder = url.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try SharedFolder(folder, isReadOnly: isReadOnly)
        }
    }

    private static func sameFile(_ one: URL?, _ other: URL) -> Bool {
        one?.resolvingSymlinksInPath().path == other.resolvingSymlinksInPath().path
    }

    // MARK: Keeping them

    @Test func theFoldersOfAComputerAreKept() throws {
        let scratch = try Scratch()
        let store = SharedFolderStore(fileURL: scratch.file)
        let (studio, server) = (UUID(), UUID())
        #expect(store.folders(for: studio).isEmpty)
        let papers = try scratch.folder("Papers"), photos = try scratch.folder("Photos", isReadOnly: true)
        store.setFolders([papers, photos], for: studio)
        store.setFolders([photos], for: server)

        let again = SharedFolderStore(fileURL: scratch.file)
        #expect(again.folders(for: studio) == [papers, photos])
        #expect(again.folders(for: server).map(\.isReadOnly) == [true])
        #expect(again.folders(for: studio).map(\.name) == ["Papers", "Photos"])

        again.setFolders([], for: server)
        #expect(SharedFolderStore(fileURL: scratch.file).folders(for: server).isEmpty)
        #expect(SharedFolderStore(fileURL: scratch.file).folders(for: studio).count == 2)
    }

    @Test func thoseOfAComputerThatIsGoneAreForgotten() throws {
        let scratch = try Scratch()
        let store = SharedFolderStore(fileURL: scratch.file)
        let (gone, kept) = (UUID(), UUID())
        let papers = try scratch.folder("Papers")
        store.setFolders([papers], for: gone)
        store.setFolders([papers], for: kept)
        store.removeAll(for: [gone, UUID()])
        for store in [store, SharedFolderStore(fileURL: scratch.file)] {
            #expect(store.folders(for: gone).isEmpty)
            #expect(store.folders(for: kept) == [papers])
        }
        store.removeAll()
        #expect(store.folders(for: kept).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: scratch.file.path))
    }

    @Test func aFileThatIsNoneSharesNothing() throws {
        let scratch = try Scratch()
        try Data("{".utf8).write(to: scratch.file)
        let store = SharedFolderStore(fileURL: scratch.file)
        let computer = UUID()
        #expect(store.folders(for: computer).isEmpty)
        let papers = try scratch.folder("Papers")
        store.setFolders([papers], for: computer)
        #expect(SharedFolderStore(fileURL: scratch.file).folders(for: computer) == [papers])
    }

    @Test func aFolderIsFoundWhereItWasMovedTo() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("Papers")
        let before = scratch.url.appending(path: "Papers"), after = scratch.url.appending(path: "Old Papers")
        #expect(Self.sameFile(folder.locate(), before))
        try FileManager.default.moveItem(at: before, to: after)
        #expect(Self.sameFile(folder.locate(), after))
        try FileManager.default.removeItem(at: after)
        #expect(folder.locate() == nil)
    }

    // MARK: A session

    /// What is wrong with the folders of a session, as the interface is told.
    private actor Problems {
        private var latest: [SharedFolder.ID: SharedFolderProblem] = [:]
        private var task: Task<Void, Never>?

        func follow(_ devices: RDPSessionDevices) {
            let problems = devices.folderProblems
            task = Task { [weak self] in
                for await problems in problems { await self?.take(problems) }
            }
        }
        private func take(_ problems: [SharedFolder.ID: SharedFolderProblem]) { latest = problems }

        func become(_ wanted: [SharedFolder.ID: SharedFolderProblem]) async -> Bool {
            for _ in 0..<500 where latest != wanted { try? await Task.sleep(for: .milliseconds(10)) }
            return latest == wanted
        }
    }

    private func client() -> RDPClient {
        RDPClient(
            configuration: RDPConfiguration(host: "windows-pc", username: "someone", password: "secret"),
            dial: { throw CancellationError() }, trust: { _ in false })
    }

    /// A disk that is not connected, say. The next connection looks again.
    @Test func aFolderThatIsNotThereIsLookedForAgainAtTheNextConnection() async throws {
        let scratch = try Scratch()
        let papers = try scratch.folder("Papers"), photos = try scratch.folder("Photos")
        let here = scratch.url.appending(path: "Photos")
        try FileManager.default.removeItem(at: here)

        let devices = RDPSessionDevices(), problems = Problems()
        await problems.follow(devices)
        devices.share([papers, photos])
        #expect(await problems.become([photos.id: .notFound]))

        // Made again with the same name, it is found by where it was.
        try FileManager.default.createDirectory(at: here, withIntermediateDirectories: true)
        let connection = client()
        await devices.use(connection)
        #expect(await problems.become([:]))
        await devices.notShared(
            RDPFolder(name: "Photos", path: photos.locate()!.path(percentEncoded: false)), .refused)
        #expect(await problems.become([photos.id: .refused]))

        // One that is not shared any more is no problem either.
        devices.share([papers])
        #expect(await problems.become([:]))
    }

    /// Whatever is asked for last is what counts, however quickly.
    @Test func theLastFoldersAskedForAreTheOnesShared() async throws {
        let scratch = try Scratch()
        let folders = try (0..<8).map { try scratch.folder("Folder \($0)") }
        for folder in folders { try FileManager.default.removeItem(at: #require(folder.locate())) }
        let devices = RDPSessionDevices(), problems = Problems()
        await problems.follow(devices)
        for folder in folders { devices.share([folder]) }
        #expect(await problems.become([folders[7].id: .notFound]))
    }
}
