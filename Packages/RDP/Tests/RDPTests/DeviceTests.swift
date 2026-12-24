import Foundation
import Testing
@testable import RDP

/// What a server says on the channel for devices.
private enum DeviceServer {
    static func pdu(_ packet: UInt16, _ body: (inout WireWriter) -> Void = { _ in }) -> [UInt8] {
        var w = WireWriter()
        w.u16le(0x4472)
        w.u16le(packet)
        body(&w)
        return Array(w.data)
    }

    static let announce = pdu(0x496E) { w in w.u16le(1); w.u16le(13); w.u32le(7) }
    static let confirm = pdu(0x4343) { w in w.u16le(1); w.u16le(13); w.u32le(7) }
    static let signedIn = pdu(0x554C)

    /// What it can do: whether it tells of a sign-in, and takes folders.
    static func capabilities(tellsOfSignIn: Bool = true, takesFolders: Bool = true) -> [UInt8] {
        pdu(0x5350) { w in
            w.u16le(takesFolders ? 3 : 2); w.u16le(0)
            w.u16le(1); w.u16le(44); w.u32le(2)
            w.zeros(8); w.u16le(1); w.u16le(13); w.u32le(0xFFFF); w.u32le(0)
            w.u32le(tellsOfSignIn ? 7 : 3); w.u32le(0); w.u32le(0); w.u32le(0)
            w.u16le(2); w.u16le(8); w.u32le(1)                  // printers
            if takesFolders { w.u16le(4); w.u16le(8); w.u32le(2) }
        }
    }

    static func answer(about device: UInt32, _ status: UInt32 = 0) -> [UInt8] {
        pdu(0x6472) { w in w.u32le(device); w.u32le(status) }
    }

    static func request(
        device: UInt32 = 1, file: UInt32 = 0, completion: UInt32, _ major: UInt32, minor: UInt32 = 0,
        _ body: (inout WireWriter) -> Void = { _ in }
    ) -> [UInt8] {
        pdu(0x4952) { w in
            w.u32le(device); w.u32le(file); w.u32le(completion); w.u32le(major); w.u32le(minor)
            body(&w)
        }
    }

    static func create(
        _ path: String, device: UInt32 = 1, completion: UInt32 = 1, access: UInt32 = 0x0012_0089, disposition: UInt32 = 1,
        options: UInt32 = 0
    ) -> [UInt8] {
        request(device: device, completion: completion, 0) { w in
            w.u32le(access); w.u64le(0); w.u32le(0); w.u32le(7); w.u32le(disposition); w.u32le(options)
            let path = path.utf16LEBytesWithNull
            w.u32le(UInt32(path.count)); w.bytes(path)
        }
    }

    static func read(_ file: UInt32, _ length: UInt32, completion: UInt32 = 2, device: UInt32 = 1) -> [UInt8] {
        request(device: device, file: file, completion: completion, 3) { w in w.u32le(length); w.u64le(0); w.zeros(20) }
    }
}

/// The drives a client tells a server of.
private struct AnnouncedDrive: Equatable {
    var device: UInt32
    var shortName: String
    var name: String

    static func read(_ message: [UInt8]) throws -> [AnnouncedDrive] {
        var r = WireReader(Data(message))
        guard try r.u16le() == 0x4472, try r.u16le() == 0x4441 else { throw RDPError.malformed("this is no list of drives") }
        return try (0..<Int(try r.u32le())).map { _ in
            guard try r.u32le() == 8 else { throw RDPError.malformed("this is no drive") }
            let device = try r.u32le()
            let short = String(decoding: try r.bytes(8).prefix { $0 != 0 }, as: UTF8.self)
            let name = try r.bytes(Int(try r.u32le()))
            #expect(name.last == 0)
            return AnnouncedDrive(device: device, shortName: short, name: String(decoding: name.dropLast(), as: UTF8.self))
        }
    }
}

/// The answer to a request.
private struct Completion: Equatable {
    var device: UInt32
    var completion: UInt32
    var status: UInt32
    var body: [UInt8]

    init(_ message: [UInt8]) throws {
        var r = WireReader(Data(message))
        guard try r.u16le() == 0x4472, try r.u16le() == 0x4943 else { throw RDPError.malformed("this is no answer") }
        device = try r.u32le()
        completion = try r.u32le()
        status = try r.u32le()
        body = Array(r.rest())
    }
}

@Suite("The channel for devices")
struct DeviceChannelTests {

    @Test func theTwoSidesIntroduceThemselves() throws {
        var channel = DeviceChannel(channel: 1007, clientName: "iPhone")
        let greeting = try channel.receive(Data(DeviceServer.announce))
        #expect(greeting == [
            .restarted,
            .reply([0x72, 0x44, 0x43, 0x43, 1, 0, 13, 0, 7, 0, 0, 0]),
            .reply([0x72, 0x44, 0x4E, 0x43, 1, 0, 0, 0, 0, 0, 0, 0, 14, 0, 0, 0] + "iPhone".utf16LEBytesWithNull),
        ])

        let reply = try channel.receive(Data(DeviceServer.capabilities()))
        guard case .reply(let capabilities)? = reply.first else { Issue.record("no capabilities"); return }
        #expect(reply.count == 1)
        #expect(capabilities.count == 4 + 4 + 44 + 8)
        #expect(Array(capabilities[0..<16]) == [0x72, 0x44, 0x50, 0x43, 2, 0, 0, 0, 1, 0, 44, 0, 2, 0, 0, 0])
        #expect(capabilities.suffix(8) == [4, 0, 8, 0, 2, 0, 0, 0])

        #expect(try channel.receive(Data(DeviceServer.confirm)).isEmpty, "not before somebody has signed in")
        #expect(try channel.receive(Data(DeviceServer.signedIn)) == [.ready])
        #expect(channel.takesFolders && channel.takesDevices)
        #expect(try channel.receive(Data(DeviceServer.signedIn)).isEmpty)

        // A server that starts again knows of nothing.
        #expect(try channel.receive(Data(DeviceServer.announce)).first == .restarted)
        #expect(!channel.takesDevices)
    }

    /// xrdp and older ones say nothing of who signs in.
    @Test func aServerThatDoesNotTellOfASignInIsNotWaitedFor() throws {
        var channel = DeviceChannel(channel: 1007, clientName: "Mac")
        _ = try channel.receive(Data(DeviceServer.announce))
        _ = try channel.receive(Data(DeviceServer.capabilities(tellsOfSignIn: false)))
        #expect(try channel.receive(Data(DeviceServer.confirm)) == [.ready])
    }

    @Test func aDriveGoesByItsNameInFull() throws {
        let message = DeviceChannel.announce([
            (3, "Müşteri belgeleri 日本", DeviceChannel.shortName(of: "Müşteri belgeleri 日本", besides: [])),
            (4, "a b", DeviceChannel.shortName(of: "a b", besides: [])),
        ])
        #expect(try AnnouncedDrive.read(message) == [
            .init(device: 3, shortName: "Musteri", name: "Müşteri belgeleri 日本"),
            .init(device: 4, shortName: "a_b", name: "a b"),
        ])
        // xrdp knows a drive by its short name alone.
        #expect(DeviceChannel.shortName(of: "Projects", besides: ["Project"]) == "Projec2")
        #expect(DeviceChannel.shortName(of: "日本", besides: ["__", "__2"]) == "__3")
        #expect(DeviceChannel.driveName("A/B: <c>|\"d\"\\e?*") == "A_B_ _c___d__e__")
        #expect(DeviceChannel.driveName(" \n ") == "_")
        #expect(DeviceChannel.driveName("") == "Folder")
        #expect(DeviceChannel.driveName(String(repeating: "x", count: 300)).count == 64)
    }

    @Test func requestsAreRead() throws {
        var channel = DeviceChannel(channel: 1007, clientName: "Mac")
        func request(
            _ major: UInt32, minor: UInt32 = 0, _ body: (inout WireWriter) -> Void = { _ in }
        ) throws -> DriveRequest? {
            guard case .request(let request, 5, 6, 7)? = try channel.receive(
                Data(DeviceServer.request(device: 5, file: 6, completion: 7, major, minor: minor, body))).first else { return nil }
            return request
        }
        let path = "\\in\\a.txt".utf16LEBytesWithNull
        #expect(try request(0) { w in
            w.u32le(0x12_0089); w.u64le(9); w.u32le(0x80); w.u32le(7); w.u32le(3); w.u32le(0x21)
            w.u32le(UInt32(path.count)); w.bytes(path)
        } == .create(.init(path: "\\in\\a.txt", access: 0x12_0089, attributes: 0x80, disposition: .openIf, options: 0x21)))
        #expect(try request(0) { w in w.zeros(20); w.u32le(6); w.u32le(0); w.u32le(0) } == .unknown)
        #expect(try request(2) { $0.zeros(32) } == .close)
        #expect(try request(3) { w in w.u32le(4096); w.u64le(1 << 33); w.zeros(20) } == .read(length: 4096, offset: 1 << 33))
        #expect(try request(4) { w in w.u32le(3); w.u64le(8); w.zeros(20); w.bytes([1, 2, 3]) } == .write(Data([1, 2, 3]), offset: 8))
        #expect(try request(4) { w in w.u32le(1); w.u64le(.max); w.zeros(20); w.bytes([1]) } == .write(Data([1]), offset: nil))
        #expect(try request(5) { w in w.u32le(4); w.zeros(28) } == .queryInformation(4))
        #expect(try request(6) { w in w.u32le(0x14); w.u32le(2); w.zeros(24); w.bytes([1, 2]) } == .setInformation(0x14, Data([1, 2])))
        #expect(try request(10) { w in w.u32le(7); w.zeros(28) } == .queryVolume(7))
        #expect(try request(12, minor: 1) { w in
            w.u32le(3); w.u8(1); w.u32le(UInt32(path.count)); w.zeros(23); w.bytes(path)
        } == .queryDirectory(3, pattern: "a.txt"))
        #expect(try request(12, minor: 1) { w in w.u32le(3); w.u8(0); w.u32le(0); w.zeros(23) } == .queryDirectory(3, pattern: nil))
        #expect(try request(12, minor: 2) { w in w.u8(0); w.u32le(1); w.zeros(27) } == .notifyChange)
        #expect(try request(14) { w in w.u32le(0); w.u32le(0); w.u32le(0x9_00C0); w.zeros(20) } == .control(code: 0x9_00C0))
        #expect(try request(17) { w in
            w.u32le(3); w.u32le(1); w.u32le(1); w.zeros(20); w.u64le(10); w.u64le(20)
        } == .lock(.init(operation: .exclusive, waits: true, ranges: [.init(offset: 20, length: 10)])))
        #expect(try request(27) == .unknown)

        // Counts of what does not come with them.
        #expect(throws: RDPError.self) { try request(4) { w in w.u32le(.max); w.u64le(0); w.zeros(20) } }
        #expect(try request(17) { w in w.u32le(3); w.u32le(1); w.u32le(.max); w.zeros(20) } == .unknown)
    }

    /// Windows drops the drives over an answer that ends where the document
    /// says one may.
    @Test func everyAnswerHasTheByteWindowsCountsOn() {
        let requests: [DriveRequest] = [
            .create(.init()), .close, .read(length: 1, offset: 0), .write(Data([1, 2]), offset: 0), .control(code: 0),
            .queryVolume(1), .queryInformation(4), .queryDirectory(3, pattern: nil), .notifyChange, .unknown,
        ]
        for request in requests { #expect(request.failure(.noMoreFiles).body == Data(count: 5), "\(request)") }
        #expect(DriveRequest.setInformation(4, Data(count: 9)).failure(.accessDenied).body == Data([9, 0, 0, 0, 0]))
        #expect(DriveRequest.setVolume(2, length: 6).failure(.accessDenied).body == Data([6, 0, 0, 0, 0]))
    }
}

/// Folders in whole sessions, against a server kept in memory.
@Suite("Folders in a session", .timeLimit(.minutes(1)))
struct FolderSessionTests {

    /// Folders on this disk, gone when nobody has them any more.
    private final class Folders: Sendable {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rdp-session-\(UUID())")
        init(_ files: [String: String]) throws {
            for (path, text) in files {
                let file = url.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: file)
            }
        }
        deinit { try? FileManager.default.removeItem(at: url) }
        func folder(_ path: String, name: String, isReadOnly: Bool = false) -> RDPFolder {
            RDPFolder(name: name, path: url.appendingPathComponent(path).path, isReadOnly: isReadOnly)
        }
    }

    private let channel = TestServer.deviceChannel

    /// Goes through the greeting, up to where the server takes devices.
    private func greet(
        _ session: TestSession, tellsOfSignIn: Bool = false, takesFolders: Bool = true
    ) async throws {
        try await session.server.sendMessage(on: channel, DeviceServer.announce)
        for _ in 0..<2 { _ = try await session.server.nextMessage(on: channel) }
        try await session.server.sendMessage(
            on: channel, DeviceServer.capabilities(tellsOfSignIn: tellsOfSignIn, takesFolders: takesFolders))
        try await session.server.sendMessage(on: channel, DeviceServer.confirm)
        _ = try await session.server.nextMessage(on: channel)
    }

    @Test func aSharedFolderIsADriveThere() async throws {
        let folders = try Folders(["papers/a.txt": "Hello", "photos/b.txt": "Photo"])
        let session = try await TestSession.start(devices: RDPDevices(folders: [
            folders.folder("papers", name: "Papers"), folders.folder("photos", name: "papers", isReadOnly: true),
        ]))
        try await greet(session)
        #expect(try AnnouncedDrive.read(try await session.server.nextMessage(on: channel)) == [
            .init(device: 1, shortName: "Papers", name: "Papers"), .init(device: 2, shortName: "papers_", name: "papers 2"),
        ])
        for device in 1...2 { try await session.server.sendMessage(on: channel, DeviceServer.answer(about: UInt32(device))) }

        for (device, name, text) in [(1, "a.txt", "Hello"), (2, "b.txt", "Photo")] as [(UInt32, String, String)] {
            try await session.server.sendMessage(on: channel, DeviceServer.create("\\\(name)", device: device, completion: 11))
            let created = try Completion(try await session.server.nextMessage(on: channel))
            #expect(created.device == device && created.completion == 11 && created.status == 0 && created.body.count == 5)
            try await session.server.sendMessage(on: channel, DeviceServer.read(UInt32(created.body[0]), 100, completion: 12, device: device))
            let read = try Completion(try await session.server.nextMessage(on: channel))
            #expect(read.completion == 12 && read.status == 0)
            #expect(read.body == [5, 0, 0, 0] + Array(text.utf8))
        }
        // The second is only to be read.
        try await session.server.sendMessage(on: channel, DeviceServer.create("\\c", device: 2, access: 2, disposition: 2))
        #expect(try Completion(try await session.server.nextMessage(on: channel)).status == 0xC000_00A2)
        #expect(await session.client.statistics.fileRequests == 5)
        await session.client.disconnect()
    }

    /// Windows shows what comes in several parts, and sends it so.
    @Test func aLongRequestComesInPartsAndSoDoesALongAnswer() async throws {
        let folders = try Folders(["papers/a.txt": ""])
        let session = try await TestSession.start(devices: RDPDevices(folders: [folders.folder("papers", name: "Papers")]))
        try await greet(session)
        _ = try await session.server.nextMessage(on: channel)
        try await session.server.sendMessage(on: channel, DeviceServer.create("\\a.txt", access: 3))
        let file = UInt32(try Completion(try await session.server.nextMessage(on: channel)).body[0])

        let content = (0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        let write = DeviceServer.request(file: file, completion: 5, 4) { w in
            w.u32le(UInt32(content.count)); w.u64le(0); w.zeros(20); w.bytes(content)
        }
        for start in stride(from: 0, to: write.count, by: 1600) {
            let part = Array(write[start..<min(write.count, start + 1600)])
            let flags: UInt32 = (start == 0 ? 1 : 0) | (start + 1600 >= write.count ? 2 : 0)
            try await session.server.sendChunk(on: channel, total: write.count, flags: flags, part)
        }
        #expect(try Completion(try await session.server.nextMessage(on: channel)).body == [0xA0, 0x86, 1, 0, 0])
        try await session.server.sendMessage(on: channel, DeviceServer.read(file, 200_000, completion: 6))
        let read = try Completion(try await session.server.nextMessage(on: channel))
        #expect(read.completion == 6 && read.body.dropFirst(4) == content[...])
        await session.client.disconnect()
    }

    @Test func foldersComeAndGoWhileTheSessionLasts() async throws {
        let folders = try Folders(["papers/a.txt": "a", "photos/b.txt": "b"])
        let papers = folders.folder("papers", name: "Papers"), photos = folders.folder("photos", name: "Photos")
        let session = try await TestSession.start(devices: RDPDevices(folders: [papers]))
        await session.client.share([papers, photos])            // before the server takes any
        try await greet(session, tellsOfSignIn: true)
        try await session.server.sendMessage(on: channel, DeviceServer.signedIn)
        #expect(try AnnouncedDrive.read(try await session.server.nextMessage(on: channel)).map(\.name) == ["Papers", "Photos"])

        await session.client.share([photos])
        #expect(try await session.server.nextMessage(on: channel) == [0x72, 0x44, 0x4D, 0x44, 1, 0, 0, 0, 1, 0, 0, 0])
        // Nobody answers for the one that is gone.
        try await session.server.sendMessage(on: channel, DeviceServer.create("\\a.txt", device: 1, completion: 1))
        try await session.server.sendMessage(on: channel, DeviceServer.create("\\b.txt", device: 2, completion: 2))
        #expect(try Completion(try await session.server.nextMessage(on: channel)).completion == 2)

        // The same folder with other rights is another drive.
        await session.client.share([photos, RDPFolder(name: "Papers", path: papers.path, isReadOnly: true)])
        #expect(try AnnouncedDrive.read(try await session.server.nextMessage(on: channel)) == [
            .init(device: 3, shortName: "Papers", name: "Papers"),
        ])
        await session.client.disconnect()
        await session.client.share([papers])
    }

    @Test func theUserIsToldOfAFolderThatIsNotShared() async throws {
        let folders = try Folders(["papers/a.txt": "a"])
        let papers = folders.folder("papers", name: "Papers"), gone = folders.folder("gone", name: "Gone")
        let session = try await TestSession.start(devices: RDPDevices(folders: [papers, gone]))
        try await greet(session)
        #expect(try AnnouncedDrive.read(try await session.server.nextMessage(on: channel)).map(\.name) == ["Papers"])
        #expect(await session.events.include { if case .folderNotShared(gone, .cannotBeOpened) = $0 { true } else { false } })
        try await session.server.sendMessage(on: channel, DeviceServer.answer(about: 1, 0xC000_0022))
        #expect(await session.events.include { if case .folderNotShared(papers, .refused) = $0 { true } else { false } })
        await session.client.disconnect()
    }

    /// An administrator can turn drives off. The server then leaves them out
    /// of what it can do.
    @Test func aServerThatTakesNoFoldersIsNotSentAny() async throws {
        let folders = try Folders(["papers/a.txt": "a"])
        let papers = folders.folder("papers", name: "Papers")
        let session = try await TestSession.start(devices: RDPDevices(folders: [papers]))
        try await greet(session, takesFolders: false)
        #expect(await session.events.include { if case .folderNotShared(papers, .refused) = $0 { true } else { false } })
        await session.client.disconnect()
    }

    /// One slow disk does not stop the picture, and neither does a server
    /// that asks without end and reads no answer.
    @Test func aServerThatAsksWithoutEndIsHeldBack() async throws {
        let folders = try Folders(["papers/a.txt": String(repeating: "x", count: 1 << 20)])
        let session = try await TestSession.start(devices: RDPDevices(folders: [folders.folder("papers", name: "Papers")]))
        try await greet(session)
        _ = try await session.server.nextMessage(on: channel)
        try await session.server.sendMessage(on: channel, DeviceServer.create("\\a.txt"))
        let file = UInt32(try Completion(try await session.server.nextMessage(on: channel)).body[0])
        await session.stream.outgoing.holdUp()
        for index in 0..<100 {
            try await session.server.sendMessage(on: channel, DeviceServer.read(file, 1 << 20, completion: UInt32(index)))
        }
        #expect(await comesTrue { await session.client.statistics.fileRequests >= 33 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(await session.client.statistics.fileRequests < 40)
        await session.stream.outgoing.letThrough()
        var answered: Set<UInt32> = []
        for _ in 0..<100 { answered.insert(try Completion(try await session.server.nextMessage(on: channel)).completion) }
        #expect(answered == Set(0..<100))
        await session.client.disconnect()
    }

    @Test func aSessionWithFoldersIsLetGoOf() async throws {
        let client = Weakly<RDPClient>()
        try await {
            let folders = try Folders(["papers/in/a.txt": "a"])
            let session = try await TestSession.start(devices: RDPDevices(folders: [folders.folder("papers", name: "Papers")]))
            client.value = session.client
            try await greet(session)
            _ = try await session.server.nextMessage(on: channel)
            try await session.server.sendMessage(on: channel, DeviceServer.create("\\in", options: 1))
            let folder = UInt32(try Completion(try await session.server.nextMessage(on: channel)).body[0])
            try await session.server.sendMessage(on: channel, DeviceServer.request(file: folder, completion: 9, 12, minor: 2) { w in
                w.u8(0); w.u32le(1); w.zeros(27)
            })
            #expect(await comesTrue { await session.client.statistics.fileRequests == 2 })
            await session.client.disconnect()
        }()
        #expect(await comesTrue { client.value == nil })
    }

    /// Without a folder the channel is there all the same, for one that is
    /// shared later.
    @Test func aSessionWithoutFoldersAnnouncesNone() async throws {
        let folders = try Folders(["papers/a.txt": "a"])
        let session = try await TestSession.start()
        try await greet(session)
        await session.client.share([folders.folder("papers", name: "Papers")])
        #expect(try AnnouncedDrive.read(try await session.server.nextMessage(on: channel)).map(\.name) == ["Papers"])
        await session.client.disconnect()
    }
}
