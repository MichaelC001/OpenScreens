import Foundation
import Testing
@testable import RDP
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A folder on this disk, with one beside it that is not shared, and the
/// drive that the first is to a server.
private final class TestDrive: Sendable {
    let all: URL
    let folder: URL
    let outside: URL
    let drive: SharedFolder

    static let read: UInt32 = 0x0012_0089
    static let write: UInt32 = 0x0012_0116
    static let delete: UInt32 = 0x0001_0080

    init(isReadOnly: Bool = false, _ files: [String: String] = [:]) throws {
        all = FileManager.default.temporaryDirectory.appendingPathComponent("rdp-drive-\(UUID())")
        folder = all.appendingPathComponent("shared")
        outside = all.appendingPathComponent("outside")
        for directory in [folder, outside] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data("secret".utf8).write(to: outside.appendingPathComponent("secret.txt"))
        for (path, text) in files {
            let url = folder.appendingPathComponent(path), isFolder = path.hasSuffix("/")
            try FileManager.default.createDirectory(
                at: isFolder ? url : url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !isFolder { try Data(text.utf8).write(to: url) }
        }
        drive = try SharedFolder(path: folder.path, name: "Papers", isReadOnly: isReadOnly)
    }

    deinit {
        drive.close()
        try? FileManager.default.removeItem(at: all)
    }

    // What is here.

    func text(_ path: String) -> String? {
        (try? Data(contentsOf: folder.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }
    var secret: String? {
        (try? Data(contentsOf: outside.appendingPathComponent("secret.txt"))).map { String(decoding: $0, as: UTF8.self) }
    }
    func names(_ path: String = "") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(path).path)) ?? []).sorted()
    }
    func link(_ path: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(
            atPath: folder.appendingPathComponent(path).path, withDestinationPath: target)
    }

    // What a server does.

    /// Sends a request, and gives what the answer has when it is a good one.
    @discardableResult
    func ask(_ request: DriveRequest, on file: UInt32 = 0) async throws(FileStatus) -> Data {
        let answer = await drive.perform(request, on: file)
        guard answer.status == .success else { throw answer.status }
        return answer.body
    }

    func open(
        _ path: String, _ access: UInt32 = read, _ disposition: DriveRequest.Disposition = .open, options: UInt32 = 0,
        attributes: UInt32 = 0
    ) async throws(FileStatus) -> UInt32 {
        let body = try await ask(.create(.init(
            path: path, access: access, attributes: attributes, disposition: disposition, options: options)))
        return UInt32(body[0]) | UInt32(body[1]) << 8
    }

    func close(_ file: UInt32) async throws(FileStatus) { try await ask(.close, on: file) }

    func read(_ file: UInt32, _ length: Int = 1000, at offset: UInt64 = 0) async throws(FileStatus) -> String {
        String(decoding: try await ask(.read(length: length, offset: offset), on: file).dropFirst(4), as: UTF8.self)
    }

    func write(_ text: String, to file: UInt32, at offset: UInt64? = 0) async throws(FileStatus) {
        try await ask(.write(Data(text.utf8), offset: offset), on: file)
    }

    /// Opens, reads and closes.
    func contents(_ path: String) async throws(FileStatus) -> String {
        let file = try await open(path)
        let text = try await read(file)
        try await close(file)
        return text
    }

    func rename(_ path: String, to newPath: String, replaces: Bool = false) async throws(FileStatus) {
        let file = try await open(path, Self.delete)
        var w = WireWriter()
        w.u8(replaces ? 1 : 0); w.u8(0)
        let name = newPath.utf16LEBytesWithNull
        w.u32le(UInt32(name.count)); w.bytes(name)
        do {
            try await ask(.setInformation(0x0A, w.data), on: file)
        } catch {
            try await close(file)
            throw error
        }
        try await close(file)
    }

    func delete(_ path: String) async throws(FileStatus) {
        let file = try await open(path, Self.delete)
        do {
            try await ask(.setInformation(0x0D, Data()), on: file)
        } catch {
            try await close(file)
            throw error
        }
        try await close(file)
    }

    /// An entry of a listing.
    struct Entry: Equatable { var name: String; var size: UInt64; var attributes: UInt32 }

    func list(_ path: String = "\\", _ pattern: String = "*") async throws(FileStatus) -> [Entry] {
        let folder = try await open(path, options: 1)
        var entries: [Entry] = []
        var next: String? = pattern
        while true {
            let answer = await drive.perform(.queryDirectory(0x01, pattern: next), on: folder)
            next = nil
            if answer.status == .noMoreFiles || answer.status == .noSuchFile {
                try await close(folder)
                return entries
            }
            guard answer.status == .success else { throw answer.status }
            var r = WireReader(answer.body)
            entries.append(try! Self.entry(&r))
        }
    }

    private static func entry(_ r: inout WireReader) throws -> Entry {
        let count = Int(try r.u32le())
        guard count == r.remaining else { throw RDPError.malformed("an entry of \(r.remaining) bytes, not \(count)") }
        try r.skip(8 + 32)
        let size = try r.u64le()
        try r.skip(8)
        let attributes = try r.u32le()
        return Entry(name: try r.utf16le(byteCount: Int(try r.u32le())), size: size, attributes: attributes)
    }
}

/// What a server may do with a folder that is shared with it, and what not.
@Suite("Shared folders", .timeLimit(.minutes(1)))
struct SharedFolderTests {

    // MARK: Files

    @Test func aFileIsMadeWrittenAndRead() async throws {
        let test = try TestDrive()
        let file = try await test.open("\\new.txt", TestDrive.read | TestDrive.write, .create)
        try await test.write("Hello", to: file)
        try await test.write(", folder", to: file, at: 5)
        try await test.write("!", to: file, at: nil)            // at its end, wherever that is
        #expect(try await test.read(file) == "Hello, folder!")
        #expect(try await test.read(file, 6, at: 7) == "folder")
        // Nothing at all is not an answer Windows takes.
        await #expect(throws: FileStatus.endOfFile) { try await test.read(file, 10, at: 14) }
        try await test.close(file)
        #expect(test.text("new.txt") == "Hello, folder!")
        await #expect(throws: FileStatus.unsuccessful) { try await test.read(file) }
    }

    @Test func aFileMayBeThereOrNot() async throws {
        let test = try TestDrive(["old.txt": "old"])
        let write = TestDrive.write
        await #expect(throws: FileStatus.noSuchFile) { try await test.open("\\new.txt") }
        await #expect(throws: FileStatus.noSuchFile) { try await test.open("\\new.txt", write, .overwrite) }
        await #expect(throws: FileStatus.nameCollision) { try await test.open("\\old.txt", write, .create) }
        await #expect(throws: FileStatus.pathNotFound) { try await test.open("\\folder\\new.txt") }
        await #expect(throws: FileStatus.pathNotFound) { try await test.open("\\old.txt\\new.txt") }
        await #expect(throws: FileStatus.notADirectory) { try await test.open("\\old.txt", options: 0x01) }
        await #expect(throws: FileStatus.isADirectory) { try await test.open("\\", options: 0x40) }

        try await test.close(test.open("\\old.txt", write, .openIf))
        #expect(test.text("old.txt") == "old")
        try await test.close(test.open("\\old.txt", write, .overwriteIf))
        #expect(test.text("old.txt") == "")
        try await test.close(test.open("\\new.txt", write, .openIf))
        try await test.close(test.open("\\folder", TestDrive.read, .create, options: 0x01))
        #expect(test.names() == ["folder", "new.txt", "old.txt"])
    }

    /// Windows asks a lot about files it does not read.
    @Test func aFileThatIsOnlyAskedAboutIsNotRead() async throws {
        let test = try TestDrive(["a.txt": "12345"])
        let file = try await test.open("\\a.txt", 0x0010_0080)
        await #expect(throws: FileStatus.accessDenied) { try await test.read(file) }
        await #expect(throws: FileStatus.accessDenied) { try await test.write("x", to: file) }
        var r = WireReader(try await test.ask(.queryInformation(0x05), on: file))
        #expect(try r.u32le() == 22)
        #expect(try r.u64le() == 4096)
        #expect(try r.u64le() == 5)
        #expect(try r.u32le() == 1)
        #expect(try r.u8() == 0)                                // is to be deleted
        #expect(try r.u8() == 0)                                // is a folder
        await #expect(throws: FileStatus.notSupported) { try await test.ask(.queryInformation(0x06), on: file) }
    }

    @Test func aFileIsMadeLongerAndShorter() async throws {
        let test = try TestDrive(["a.txt": "12345"])
        let file = try await test.open("\\a.txt", TestDrive.read | TestDrive.write)
        func setSize(_ kind: UInt32, _ size: UInt64) async throws {
            var w = WireWriter()
            w.u64le(size)
            try await test.ask(.setInformation(kind, w.data), on: file)
        }
        try await setSize(0x14, 3)
        #expect(test.text("a.txt") == "123")
        try await setSize(0x13, 1 << 20)                        // room for more, which it does not need yet
        #expect(test.text("a.txt") == "123")
        try await setSize(0x14, 5)
        #expect(test.text("a.txt") == "123\0\0")
        await #expect(throws: FileStatus.invalidParameter) { try await setSize(0x14, 1 << 63) }
        await #expect(throws: FileStatus.invalidParameter) { try await test.write("x", to: file, at: 1 << 63) }
        await #expect(throws: FileStatus.invalidParameter) { try await test.read(file, at: 1 << 63) }
    }

    /// A length is a number of up to four billion that a server makes up.
    @Test func aReadIsOnlySoLong() async throws {
        let test = try TestDrive()
        try Data(count: 3 << 20).write(to: test.folder.appendingPathComponent("big"))
        let file = try await test.open("\\big")
        #expect(try await test.ask(.read(length: 0xFFFF_FFFF, offset: 0), on: file).count == 4 + SharedFolder.largestRead)
        #expect(try await test.ask(.read(length: 0xFFFF_FFFF, offset: (3 << 20) - 10), on: file).count == 4 + 10)
    }

    @Test func severalPartsOfAFileAreReadAndWrittenAtOnce() async throws {
        let test = try TestDrive()
        let file = try await test.open("\\big", TestDrive.read | TestDrive.write, .create)
        let part = 60_000
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<40 {
                group.addTask {
                    try await test.ask(.write(Data(repeating: UInt8(index), count: part), offset: UInt64(index * part)), on: file)
                }
            }
            try await group.waitForAll()
        }
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for index in 0..<40 {
                group.addTask {
                    try await test.ask(.read(length: part, offset: UInt64(index * part)), on: file).dropFirst(4)
                        .allSatisfy { $0 == UInt8(index) }
                }
            }
            for try await isRight in group { #expect(isRight) }
        }
    }

    // MARK: Out of the folder

    /// Windows itself never sends such a path. Whoever took over the PC might.
    @Test(arguments: [
        "\\..\\outside\\secret.txt", "..\\outside\\secret.txt", "\\in\\..\\..\\outside\\secret.txt", "\\..", "\\in\\..",
        "\\../outside/secret.txt", "/../outside/secret.txt", "\\in/../../outside/secret.txt", "\\.\\a.txt",
        // Two of what stands for a period at the end of a name here.
        "\\\u{F029}\u{F029}\\outside\\secret.txt", "\\\u{F029}.\\outside\\secret.txt", "\\.\u{F029}",
        "\\a.txt:hidden", "\\a.txt::$DATA", "\\*",
    ])
    func aPathOutOfTheFolderIsNone(path: String) async throws {
        let test = try TestDrive(["a.txt": "a", "in/b.txt": "b"])
        for disposition in [DriveRequest.Disposition.open, .openIf, .overwriteIf, .create] {
            await #expect(throws: FileStatus.nameInvalid) { try await test.open(path, TestDrive.write, disposition) }
        }
        await #expect(throws: FileStatus.nameInvalid) { try await test.rename("\\a.txt", to: path) }
        #expect(test.names() == ["a.txt", "in"])
        #expect(test.names("in") == ["b.txt"])
        #expect(test.secret == "secret")
    }

    /// xrdp writes the path of a file it makes with the other slash.
    @Test func aPathMayHaveEitherSlash() async throws {
        let test = try TestDrive(["a.txt": "a", "in/b.txt": "b"])
        _ = try await test.open("/in/b.txt")
        _ = try await test.open("/in/new.txt", TestDrive.write, .create)
        #expect(test.names("in") == ["b.txt", "new.txt"])
        // From the folder down, as ever, and not from where the disk begins.
        await #expect(throws: FileStatus.pathNotFound) { try await test.open("/etc/hosts") }
    }

    /// What reads a path here ends at a null, where what checked it went on.
    @Test func aNameWithANullIsNone() async throws {
        let test = try TestDrive(["a.txt": "a"])
        for path in ["\\a.txt\0", "\\a.txt\0.png", "\\\0"] {
            await #expect(throws: FileStatus.nameInvalid) { try await test.open(path) }
        }
    }

    @Test func aLinkIsNeitherShownNorFollowed() async throws {
        let test = try TestDrive(["a.txt": "a", "in/b.txt": "b"])
        try test.link("to a file", to: "../outside/secret.txt")
        try test.link("to a folder", to: "../outside")
        try test.link("to nothing", to: "../outside/new.txt")
        try test.link("to one in here", to: "a.txt")
        #expect(try await test.list().map(\.name) == ["a.txt", "in"])
        #expect(try await test.list("\\", "to a file").isEmpty)

        for link in ["to a file", "to a folder", "to nothing", "to one in here"] {
            for disposition in [DriveRequest.Disposition.open, .openIf, .overwriteIf, .supersede] {
                await #expect(throws: FileStatus.accessDenied) { try await test.open("\\\(link)", TestDrive.write, disposition) }
            }
            await #expect(throws: FileStatus.accessDenied) { try await test.open("\\\(link)", 0x0010_0080) }
            await #expect(throws: FileStatus.accessDenied) { try await test.delete("\\\(link)") }
            await #expect(throws: FileStatus.accessDenied) { try await test.rename("\\a.txt", to: "\\\(link)", replaces: true) }
        }
        await #expect(throws: FileStatus.accessDenied) { try await test.open("\\to a folder\\secret.txt") }
        await #expect(throws: FileStatus.accessDenied) { try await test.open("\\to a folder\\new.txt", TestDrive.write, .create) }
        await #expect(throws: FileStatus.accessDenied) { try await test.rename("\\a.txt", to: "\\to a folder\\a.txt") }
        #expect(test.secret == "secret")
        #expect(try FileManager.default.contentsOfDirectory(atPath: test.outside.path) == ["secret.txt"])
        #expect(test.text("a.txt") == "a")
    }

    /// The folder is opened, and then something else comes in its place.
    @Test func aLinkThatComesInAFoldersPlaceIsNotFollowed() async throws {
        let test = try TestDrive(["in/b.txt": "b"])
        let folder = try await test.open("\\in", options: 1)
        let file = try await test.open("\\in\\b.txt", TestDrive.delete)
        try FileManager.default.moveItem(
            at: test.folder.appendingPathComponent("in"), to: test.folder.appendingPathComponent("moved"))
        try test.link("in", to: "../outside")
        try Data("not b".utf8).write(to: test.outside.appendingPathComponent("b.txt"))

        await #expect(throws: FileStatus.accessDenied) { try await test.ask(.queryDirectory(0x01, pattern: "*"), on: folder) }
        await #expect(throws: FileStatus.accessDenied) { try await test.ask(.queryInformation(0x04), on: file) }
        await #expect(throws: FileStatus.accessDenied) { try await test.ask(.setInformation(0x0D, Data()), on: file) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: test.outside.path).sorted() == ["b.txt", "secret.txt"])
        #expect(test.names("moved") == ["b.txt"])
    }

    /// Nobody writes to it, and to wait for one who does would be for good.
    @Test func aPipeIsNoFile() async throws {
        let test = try TestDrive(["a.txt": "a"])
        #expect(mkfifo(test.folder.appendingPathComponent("pipe").path, 0o600) == 0)
        #expect(try await test.list().map(\.name) == ["a.txt"])
        await #expect(throws: FileStatus.accessDenied) { try await test.open("\\pipe") }
    }

    /// The folder that is shared is the user's choice, and may be a link.
    @Test func theFolderItselfMayBeALink() async throws {
        let test = try TestDrive(["a.txt": "a"])
        try test.link("../link", to: "shared")
        let drive = try SharedFolder(path: test.all.appendingPathComponent("link").path, name: "Link", isReadOnly: false)
        #expect(await drive.perform(.create(.init(path: "\\a.txt", access: TestDrive.read)), on: 0).status == .success)
        drive.close()
        #expect(throws: FileStatus.noSuchFile) {
            try SharedFolder(path: test.all.appendingPathComponent("gone").path, name: "Gone", isReadOnly: false)
        }
        #expect(throws: FileStatus.self) {
            try SharedFolder(path: test.folder.appendingPathComponent("a.txt").path, name: "File", isReadOnly: false)
        }
    }

    @Test func theFolderItselfStays() async throws {
        let test = try TestDrive(["a.txt": "a"])
        await #expect(throws: FileStatus.accessDenied) { try await test.delete("\\") }
        await #expect(throws: FileStatus.accessDenied) { try await test.open("\\", TestDrive.delete, options: 0x1001) }
        await #expect(throws: FileStatus.accessDenied) { try await test.rename("\\", to: "\\b") }
        await #expect(throws: FileStatus.accessDenied) { try await test.rename("\\a.txt", to: "\\") }
        await #expect(throws: FileStatus.nameCollision) { try await test.open("\\", TestDrive.write, .create) }
        #expect(test.names() == ["a.txt"])
    }

    // MARK: Only to be read

    @Test func aReadOnlyFolderStaysAsItIs() async throws {
        let files = ["a.txt": "a", "b.txt": "b", "in/c.txt": "c"]
        let test = try TestDrive(isReadOnly: true, files)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: test.folder.appendingPathComponent("a.txt").path)
        let before = try FileManager.default.attributesOfItem(atPath: test.folder.appendingPathComponent("a.txt").path)

        // Every right that is not to read, one by one.
        for bit in [1, 2, 4, 6, 8, 16, 18, 19, 28, 30] {
            await #expect(throws: FileStatus.writeProtected, "right \(bit)") {
                try await test.open("\\a.txt", 0x0010_0080 | 1 << bit)
            }
        }
        for disposition in [DriveRequest.Disposition.supersede, .overwrite, .overwriteIf] {
            await #expect(throws: FileStatus.writeProtected) { try await test.open("\\a.txt", TestDrive.read, disposition) }
        }
        for disposition in [DriveRequest.Disposition.create, .openIf, .supersede, .overwriteIf] {
            await #expect(throws: FileStatus.writeProtected) { try await test.open("\\new", TestDrive.read, disposition) }
            await #expect(throws: FileStatus.writeProtected) { try await test.open("\\new", TestDrive.read, disposition, options: 1) }
        }
        await #expect(throws: FileStatus.writeProtected) { try await test.open("\\a.txt", TestDrive.read, options: 0x1000) }

        // And with a file that is open, for as much as can be had.
        let file = try await test.open("\\a.txt", 0x0200_0000)
        #expect(try await test.read(file) == "a")
        await #expect(throws: FileStatus.writeProtected) { try await test.write("x", to: file) }
        var basics = WireWriter()
        basics.zeros(16); basics.u64le(130_000_000_000_000_000); basics.zeros(8); basics.u32le(0x01); basics.u32le(0)
        var name = WireWriter()
        name.u16le(1); name.u32le(6); name.bytes("\\z".utf16LEBytesWithNull)
        for (kind, data) in [(0x04, basics.data), (0x0A, name.data), (0x0D, Data()), (0x13, Data(count: 8)), (0x14, Data(count: 8))] {
            await #expect(throws: FileStatus.writeProtected, "\(kind)") {
                try await test.ask(.setInformation(UInt32(kind), data), on: file)
            }
        }
        try await test.close(file)

        #expect(try await test.list().map(\.name) == ["a.txt", "b.txt", "in"])
        #expect(try await test.contents("\\in\\c.txt") == "c")
        for (path, text) in files { #expect(test.text(path) == text) }
        #expect(test.names() == ["a.txt", "b.txt", "in"])
        let after = try FileManager.default.attributesOfItem(atPath: test.folder.appendingPathComponent("a.txt").path)
        #expect(after[.modificationDate] as? Date == before[.modificationDate] as? Date)
        #expect(after[.posixPermissions] as? Int == before[.posixPermissions] as? Int)

        // It says so of itself, which is what Explorer goes by.
        var r = WireReader(try await test.ask(.queryVolume(0x05)))
        _ = try r.u32le()
        #expect(try r.u32le() & 0x0008_0000 != 0)
    }

    // MARK: Listing

    @Test func aFolderIsListed() async throws {
        let test = try TestDrive(["b.txt": "12345", "a.txt": "", ".hidden": "h", "in/c.txt": "c"])
        #expect(try await test.list() == [
            .init(name: ".hidden", size: 1, attributes: 0x22),
            .init(name: "a.txt", size: 0, attributes: 0x20),
            .init(name: "b.txt", size: 5, attributes: 0x20),
            .init(name: "in", size: 0, attributes: 0x10),
        ])
        #expect(try await test.list("\\in").map(\.name) == [".", "..", "c.txt"])
        #expect(try await test.list("\\", "*.TXT").map(\.name) == ["a.txt", "b.txt"])
        #expect(try await test.list("\\", "B.TXT").map(\.name) == ["b.txt"])
        #expect(try await test.list("\\", "c*").isEmpty)

        // With nothing found, the first answer differs from the later ones.
        let folder = try await test.open("\\", options: 1)
        await #expect(throws: FileStatus.noSuchFile) { try await test.ask(.queryDirectory(0x01, pattern: "z*"), on: folder) }
        await #expect(throws: FileStatus.noMoreFiles) { try await test.ask(.queryDirectory(0x01, pattern: nil), on: folder) }
        let file = try await test.open("\\a.txt")
        await #expect(throws: FileStatus.invalidParameter) { try await test.ask(.queryDirectory(0x01, pattern: "*"), on: file) }
    }

    /// The name comes last in each, behind more or less about the file.
    @Test(arguments: [(0x01, 64), (0x02, 68), (0x03, 93), (0x0C, 12)] as [(UInt32, Int)])
    func aListingComesInTheShapeAskedFor(kind: UInt32, start: Int) async throws {
        let test = try TestDrive(["a.txt": "12345"])
        let folder = try await test.open("\\", options: 1)
        var r = WireReader(try await test.ask(.queryDirectory(kind, pattern: "*"), on: folder))
        let count = Int(try r.u32le())
        #expect(count == r.remaining)
        try r.skip(start)
        #expect(try r.utf16le(byteCount: r.remaining) == "a.txt")
    }

    @Test func aFolderMayChangeWhileItIsListed() async throws {
        let test = try TestDrive(["a": "", "b": "", "c": ""])
        let folder = try await test.open("\\", options: 1)
        try await test.ask(.queryDirectory(0x01, pattern: "*"), on: folder)
        try FileManager.default.removeItem(at: test.folder.appendingPathComponent("b"))
        let next = try await test.ask(.queryDirectory(0x01, pattern: nil), on: folder)
        #expect(next.suffix(2) == Data("c".utf16LEBytes))
        await #expect(throws: FileStatus.noMoreFiles) { try await test.ask(.queryDirectory(0x01, pattern: nil), on: folder) }
    }

    // MARK: Names

    @Test func capitalsDoNotMatter() async throws {
        let test = try TestDrive(["Letters/Café.txt": "café"])
        #expect(try await test.contents("\\LETTERS\\CAFÉ.TXT") == "café")
        await #expect(throws: FileStatus.nameCollision) { try await test.open("\\letters\\café.TXT", TestDrive.write, .create) }
        #expect(try await test.list("\\letters", "cafÉ.txt").map(\.name) == ["Café.txt"])
        try await test.rename("\\letters\\CAFÉ.txt", to: "\\letters\\CAFÉ.txt")
        #expect(test.names("Letters").map(\.precomposedStringWithCanonicalMapping) == ["CAFÉ.txt"])
    }

    /// Names that Windows could not have are shown there with a character
    /// that stands in, and found by it.
    @Test func aNameWindowsCouldNotHaveIsFoundAgain() async throws {
        let names = ["what? 3:15", "ends with a period.", "ends with a space ", "a\\b", "<\"|*>", "line\nbreak"]
        let test = try TestDrive()
        for name in names { try Data(name.utf8).write(to: test.folder.appendingPathComponent(name)) }
        let listed = try await test.list().map(\.name)
        #expect(listed.count == names.count)
        for name in listed {
            #expect(!name.contains { "<>:\"/\\|?*\n".contains($0) } && name.last != " " && name.last != ".")
            let text = try await test.contents("\\" + name)
            #expect(names.contains(text) && DriveName.there(text) == name)
        }
        try await test.rename("\\" + DriveName.there("a\\b"), to: "\\" + DriveName.there("c\\d"))
        #expect(test.names().contains("c\\d"))
    }

    @Test func namesOfDevicesAreRefused() async throws {
        let test = try TestDrive()
        for name in ["CON", "nul", "Aux", "prn", "CLOCK$", "COM1", "lpt9"] {
            await #expect(throws: FileStatus.accessDenied) { try await test.open("\\\(name)", TestDrive.write, .openIf) }
        }
        for name in ["COM0", "CONSOLE", "nul.txt", "COM10"] {
            try await test.close(test.open("\\\(name)", TestDrive.write, .openIf))
        }
    }

    /// The left ones Windows makes of the right ones for a program that asks
    /// as in DOS: `*.` , `*.?` and `a.*`.
    @Test(arguments: [
        ("*", "a.txt", true), ("*.txt", "a.txt", true), ("*.txt", "a.txt.bak", false), ("a*", "A.TXT", true),
        ("?.txt", "a.txt", true), ("??.txt", "a.txt", false), ("*a*b*", "xaxxbx", true), ("*a*b*", "xbxxax", false),
        ("*.*", "no extension", true), ("", "a", false), ("a", "", false),
        ("<.txt", "a.b.txt", true), ("<.txt", "a.txt.c", false), ("<", "no extension", true), ("<", "a.txt", false),
        ("<\"*", "no extension", true), ("a\"b", "a.b", true), ("a\"", "a", true), ("a\"b", "axb", false),
        (">>>.txt", "a.txt", true), (">>>.txt", "abcd.txt", false), ("a>>", "a", true), ("a>>", "a.b", false),
        ("STRASSE", "straße", false), ("ÉTÉ", "été", true), ("日*", "日本語", true),
    ])
    func aPatternMatches(pattern: String, name: String, isMatch: Bool) {
        #expect(DriveName.matches(name, pattern) == isMatch)
    }

    /// Each star doubled the ways through a name where they were tried one
    /// after the other.
    @Test func aPatternOfManyStarsIsNoWork() {
        let start = ContinuousClock.now
        #expect(!DriveName.matches(String(repeating: "a", count: 255), String(repeating: "*a", count: 100) + "*b"))
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    // MARK: Moving and deleting

    @Test func aFileIsMoved() async throws {
        let test = try TestDrive(["a.txt": "a", "b.txt": "b", "in/c.txt": "c"])
        await #expect(throws: FileStatus.nameCollision) { try await test.rename("\\a.txt", to: "\\b.txt") }
        #expect(test.text("b.txt") == "b")
        try await test.rename("\\a.txt", to: "\\B.txt", replaces: true)
        #expect(test.names() == ["b.txt", "in"])
        #expect(test.text("b.txt") == "a")
        try await test.rename("\\b.txt", to: "\\in\\d.txt")
        #expect(test.names("in") == ["c.txt", "d.txt"])
        await #expect(throws: FileStatus.pathNotFound) { try await test.rename("\\in\\d.txt", to: "\\nowhere\\d.txt") }
        // No file or folder gives way to a folder, nor a folder to a file.
        await #expect(throws: FileStatus.accessDenied) { try await test.rename("\\in\\c.txt", to: "\\in", replaces: true) }
        await #expect(throws: FileStatus.accessDenied) { try await test.rename("\\in", to: "\\in\\c.txt", replaces: true) }
    }

    @Test func whatIsOpenInAFolderMovesWithIt() async throws {
        let test = try TestDrive(["in/deep/c.txt": "c"])
        let file = try await test.open("\\in\\deep\\c.txt", TestDrive.delete)
        try await test.rename("\\in", to: "\\out")
        try await test.ask(.queryInformation(0x04), on: file)
        try await test.ask(.setInformation(0x0D, Data()), on: file)
        try await test.close(file)
        #expect(test.names("out/deep").isEmpty)
    }

    @Test func aFileIsDeletedWhenItIsClosed() async throws {
        let test = try TestDrive(["a.txt": "a", "b.txt": "b", "c.txt": "c", "in/d.txt": "d"])
        let file = try await test.open("\\a.txt", TestDrive.delete)
        try await test.ask(.setInformation(0x0D, Data()), on: file)
        #expect(test.names().contains("a.txt"))
        try await test.close(file)
        #expect(!test.names().contains("a.txt"))

        let changedMind = try await test.open("\\b.txt", TestDrive.delete)
        try await test.ask(.setInformation(0x0D, Data([1])), on: changedMind)
        try await test.ask(.setInformation(0x0D, Data([0])), on: changedMind)
        try await test.close(changedMind)
        try await test.close(test.open("\\c.txt", TestDrive.delete, options: 0x1000))
        #expect(test.names() == ["b.txt", "in"])

        await #expect(throws: FileStatus.directoryNotEmpty) { try await test.delete("\\in") }
        try await test.delete("\\in\\d.txt")
        try await test.delete("\\in")
        #expect(test.names() == ["b.txt"])
    }

    /// Links are not shown, so to the server the folder is empty. What they
    /// lead to is not its to delete.
    @Test func aFolderWithNothingButLinksIsDeletedWithoutWhatTheyLeadTo() async throws {
        let test = try TestDrive(["in/": ""])
        try test.link("in/file", to: "../../outside/secret.txt")
        try test.link("in/folder", to: "../../outside")
        try await test.delete("\\in")
        #expect(test.names().isEmpty)
        #expect(test.secret == "secret")
    }

    @Test(.enabled(if: geteuid() != 0, "Root may write to any file."))
    func aFileThatMayOnlyBeReadIsNotDeleted() async throws {
        let test = try TestDrive(["a.txt": "a"])
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: test.folder.appendingPathComponent("a.txt").path)
        #expect(try await test.list().map(\.attributes) == [0x21])
        await #expect(throws: FileStatus.cannotDelete) { try await test.delete("\\a.txt") }
        await #expect(throws: FileStatus.accessDenied) { try await test.open("\\a.txt", TestDrive.write) }
        #expect(test.names() == ["a.txt"])
    }

    /// Someone here saved the file anew meanwhile, as most programs do: under
    /// another name first, and then in place of the old one.
    @Test func aFileThatHasTakenTheNameIsNotDeleted() async throws {
        let test = try TestDrive(["a.txt": "old"])
        let file = try await test.open("\\a.txt", TestDrive.delete)
        try await test.ask(.setInformation(0x0D, Data()), on: file)
        try Data("new".utf8).write(to: test.folder.appendingPathComponent("b.txt"))
        #expect(rename(test.folder.appendingPathComponent("b.txt").path, test.folder.appendingPathComponent("a.txt").path) == 0)
        await #expect(throws: FileStatus.noSuchFile) { try await test.close(file) }
        #expect(test.text("a.txt") == "new")
    }

    // MARK: Dates and attributes

    /// 1601-01-01 is where Windows begins to count, in tenths of a
    /// microsecond.
    @Test func datesSurviveACopy() async throws {
        let test = try TestDrive()
        let file = try await test.open("\\a.txt", TestDrive.write, .create)
        let written = FileTime(timespec(tv_sec: 981_173_106, tv_nsec: 700))        // 3 February 2001
        #expect(written.ticks == 126_256_467_060_000_007)
        var w = WireWriter()
        w.u64le(FileTime(timespec(tv_sec: 949_550_706, tv_nsec: 0)).ticks)          // 3 February 2000
        w.u64le(0); w.u64le(written.ticks); w.u64le(0); w.u32le(0x20); w.u32le(0)
        try await test.ask(.setInformation(0x04, w.data), on: file)
        try await test.close(file)

        let attributes = try FileManager.default.attributesOfItem(atPath: test.folder.appendingPathComponent("a.txt").path)
        #expect((attributes[.modificationDate] as? Date)?.timeIntervalSince1970.rounded() == 981_173_106)
        #if canImport(Darwin)
        #expect((attributes[.creationDate] as? Date)?.timeIntervalSince1970.rounded() == 949_550_706)
        #endif

        let again = try await test.open("\\a.txt", 0x0010_0080)
        var r = WireReader(try await test.ask(.queryInformation(0x04), on: again))
        #expect(try r.u32le() == 36)
        try r.skip(16)
        #expect(try r.u64le() == written.ticks)
        try r.skip(8)
        #expect(try r.u32le() == 0x20)
    }

    @Test func aFileIsHiddenAndMadeReadOnly() async throws {
        let test = try TestDrive(["a.txt": "a"])
        func set(_ attributes: UInt32) async throws {
            let file = try await test.open("\\a.txt", 0x0010_0180)
            var w = WireWriter()
            w.zeros(32); w.u32le(attributes); w.u32le(0)
            try await test.ask(.setInformation(0x04, w.data), on: file)
            try await test.close(file)
        }
        try await set(0x21)
        #expect(try await test.list().map(\.attributes) == [0x21])
        try await set(0x80)
        #expect(try await test.list().map(\.attributes) == [0x20])
        #if canImport(Darwin)
        try await set(0x22)
        #expect(try await test.list().map(\.attributes) == [0x22])
        #endif
        let file = try await test.open("\\b.txt", TestDrive.write, .create, attributes: 0x01)
        try await test.write("b", to: file)                     // whoever makes it may still write
        try await test.close(file)
        #expect(try await test.list("\\", "b.txt") == [.init(name: "b.txt", size: 1, attributes: 0x21)])
    }

    /// PowerShell does this with all it deletes, and Explorer with the
    /// folders it has copied.
    @Test(arguments: ["\\in", "\\in\\a.txt", "\\in\\deep", "\\in\\deep\\b.txt"])
    func whatIsInAFolderIsChanged(path: String) async throws {
        let test = try TestDrive(["in/a.txt": "a", "in/deep/b.txt": "b"])
        let file = try await test.open(path, 0x0010_0180, options: 0x20_0020)
        let written = FileTime(timespec(tv_sec: 981_173_106, tv_nsec: 0))
        var w = WireWriter()
        w.zeros(16); w.u64le(written.ticks); w.zeros(8); w.u32le(0x80); w.u32le(0)
        try await test.ask(.setInformation(0x04, w.data), on: file)
        var r = WireReader(try await test.ask(.queryInformation(0x04), on: file))
        try r.skip(4 + 16)
        #expect(try r.u64le() == written.ticks)
    }

    // MARK: The drive

    @Test func theDriveSaysWhatItIs() async throws {
        let test = try TestDrive()
        var volume = WireReader(try await test.ask(.queryVolume(0x01)))
        #expect(Int(try volume.u32le()) == volume.remaining)
        try volume.skip(12)
        let count = Int(try volume.u32le())
        try volume.skip(1)
        #expect(try volume.utf16le(byteCount: count) == "Papers")
        #expect(volume.isAtEnd)

        var size = WireReader(try await test.ask(.queryVolume(0x07)))
        #expect(try size.u32le() == 32)
        let all = try size.u64le(), free = try size.u64le()
        #expect(free > 0 && free <= all)
        try size.skip(8)
        let sectors = UInt64(try size.u32le()), sector = UInt64(try size.u32le())
        #expect(sector == 512)
        #if os(iOS)
        // How full an iPhone is stays there.
        #expect(all * sectors * sector == 1 << 40 && free == all)
        #else
        let here = try FileManager.default.attributesOfFileSystem(forPath: test.folder.path)
        #expect(all * sectors * sector == (here[.systemSize] as? NSNumber)?.uint64Value)
        #endif

        var system = WireReader(try await test.ask(.queryVolume(0x05)))
        #expect(Int(try system.u32le()) == system.remaining)
        #expect(try system.u32le() == 0x06)
        #expect(try system.u32le() == 255)
        #expect(try system.utf16le(byteCount: Int(try system.u32le())) == "NTFS")
        await #expect(throws: FileStatus.notSupported) { try await test.ask(.queryVolume(0x08)) }
        await #expect(throws: FileStatus.notSupported) { try await test.ask(.setVolume(0x02, length: 4)) }
        await #expect(throws: FileStatus.notSupported) { try await test.ask(.control(code: 0x0009_00C0)) }
        #expect(await test.drive.perform(.unknown, on: 0).status == .unsuccessful)
    }

    @Test func onlySoManyFilesAreOpenAtOnce() async throws {
        let test = try TestDrive(["a.txt": "a"])
        var files: [UInt32] = []
        for _ in 0..<SharedFolder.mostOpenContents { files.append(try await test.open("\\a.txt")) }
        #expect(Set(files).count == files.count)
        await #expect(throws: FileStatus.tooManyOpenFiles) { try await test.open("\\a.txt") }
        try await test.close(files.removeLast())
        files.append(try await test.open("\\a.txt"))
        while files.count < SharedFolder.mostOpenFiles { files.append(try await test.open("\\a.txt", 0x0010_0080)) }
        await #expect(throws: FileStatus.tooManyOpenFiles) { try await test.open("\\a.txt", 0x0010_0080) }
    }

    // MARK: Watching

    @Test func aWatchedFolderTellsOfAChange() async throws {
        let test = try TestDrive(["in/a.txt": "a"])
        let folder = try await test.open("\\in", options: 1)
        // What has changed since it was listed counts as well.
        try await test.ask(.queryDirectory(0x01, pattern: "*"), on: folder)
        try Data("b".utf8).write(to: test.folder.appendingPathComponent("in/b.txt"))
        #expect(await test.drive.perform(.notifyChange, on: folder).status == .notifyEnumerate)

        let watching = Task { await test.drive.perform(.notifyChange, on: folder) }
        try await Task.sleep(for: .milliseconds(1200))
        try FileManager.default.removeItem(at: test.folder.appendingPathComponent("in/b.txt"))
        #expect(await watching.value.status == .notifyEnumerate)
    }

    @Test func aWatchEndsWithTheFolderItIsOf() async throws {
        let test = try TestDrive(["a.txt": "a", "in/b.txt": "b"])
        let folder = try await test.open("\\in", options: 1), other = try await test.open("\\", options: 1)
        async let closed = test.drive.perform(.notifyChange, on: folder)
        async let cancelled = test.drive.perform(.notifyChange, on: other)
        try await Task.sleep(for: .milliseconds(50))
        try await test.close(folder)
        #expect(await closed.status == .notifyCleanup)
        test.drive.close()
        #expect(await cancelled.status == .cancelled)
        #expect(await test.drive.perform(.notifyChange, on: other).status == .cancelled)
        await #expect(throws: FileStatus.cancelled) { try await test.open("\\a.txt") }
    }

    // MARK: Locks

    @Test func programsAreKeptFromOneAnother() async throws {
        let test = try TestDrive(["a.txt": "0123456789", "b.txt": "b"])
        let one = try await test.open("\\a.txt"), other = try await test.open("\\a.txt"), third = try await test.open("\\b.txt")
        func lock(
            _ operation: DriveRequest.Lock.Operation, _ offset: UInt64, _ length: UInt64, waits: Bool = false
        ) -> DriveRequest {
            .lock(.init(operation: operation, waits: waits, ranges: [.init(offset: offset, length: length)]))
        }
        try await test.ask(lock(.exclusive, 0, 5), on: one)
        await #expect(throws: FileStatus.lockNotGranted) { try await test.ask(lock(.shared, 4, 1), on: other) }
        try await test.ask(lock(.exclusive, 5, .max), on: other)
        try await test.ask(lock(.exclusive, 0, 5), on: third)
        await #expect(throws: FileStatus.lockNotGranted) { try await test.ask(lock(.shared, .max, 1), on: one) }

        // One that waits has its turn once the other lets go.
        let waiting = Task { await test.drive.perform(lock(.shared, 0, 5, waits: true), on: other) }
        try await Task.sleep(for: .milliseconds(50))
        try await test.ask(lock(.unlock, 0, 5), on: one)
        #expect(await waiting.value.status == .success)
        try await test.ask(lock(.shared, 0, 5), on: one)
        await #expect(throws: FileStatus.lockNotGranted) { try await test.ask(lock(.exclusive, 0, 1), on: one) }

        // What is closed holds nothing.
        try await test.close(other)
        try await test.ask(lock(.exclusive, 5, 10), on: one)
    }
}
