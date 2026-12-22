import XCTest
@testable import RFBProtocol
@testable import RFBTransport

/// A server that can send what changes without being asked for each update,
/// and says so with a message.
final class ContinuousUpdatesTests: XCTestCase {
    private static let knowsHowTo = Data([150])
    /// The same message.
    private static let hasStopped = knowsHowTo
    private static let sendThem = Data([150, 1, 0, 0, 0, 0, 0, 64, 0, 48])
    private static let request = Data([3, 1, 0, 0, 0, 0, 0, 64, 0, 48])

    private static func fence(_ flags: Int, _ payload: Data) -> Data {
        Data([248, 0, 0, 0]) + ServerScript.uint32(flags) + Data([UInt8(payload.count)]) + payload
    }

    private static func picture(_ shade: UInt8) -> Data {
        ServerScript.update([ServerScript.rectangle(
            .raw, width: 2, height: 2, payload: Data(repeating: shade, count: 16))])
    }

    private var server = ScriptedRFBConnection()

    private func connect() async throws -> TransportSession {
        server = ScriptedRFBConnection()
        await server.enqueueServerBytes(ServerScript.signIn())
        let session = TransportSession(host: "test", port: 5900, password: "", connection: server)
        try await session.connect()
        return session
    }

    /// What the client sends once the server has said `message`: all of it
    /// that comes within a moment of what is expected, and of its having
    /// read all but the last `unread` bytes.
    private func answer(
        to message: Data, expecting expected: Data, leaving unread: Int = 0
    ) async throws -> [UInt8] {
        let before = await server.sentBytes().count
        await server.enqueueServerBytes(message)
        return try await sent(after: before, expecting: expected, leaving: unread)
    }

    private func sent(
        after before: Int, expecting expected: Data, leaving unread: Int = 0
    ) async throws -> [UInt8] {
        for _ in 0..<500 {
            if await server.sentBytes().count >= before + expected.count,
               await server.unreadByteCount() <= unread { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(40))
        return [UInt8](await server.sentBytes().dropFirst(before))
    }

    /// Asked for one at a time, updates came no faster than a request got to
    /// the server and its answer back.
    func testUpdatesAreNotAskedForOnceTheyComeByThemselves() async throws {
        let session = try await connect()
        let shown = Task { await session.eventsUntilTheEnd() }
        let told = try await answer(to: Self.knowsHowTo, expecting: Self.sendThem)
        XCTAssertEqual(told, [UInt8](Self.sendThem))
        for shade in UInt8(1)...3 {
            let sent = try await answer(to: Self.picture(shade), expecting: Data())
            XCTAssertEqual(sent, [])
        }
        await session.disconnect()
        let updates = await shown.value.filter { if case .framebufferUpdate = $0 { true } else { false } }
        XCTAssertEqual(updates.count, 3)
    }

    func testAServerThatStoppedIsAskedAgain() async throws {
        let session = try await connect()
        let shown = Task { await session.eventsUntilTheEnd() }
        _ = try await answer(to: Self.knowsHowTo, expecting: Self.sendThem)
        let stopped = try await answer(to: Self.hasStopped, expecting: Self.request)
        XCTAssertEqual(stopped, [UInt8](Self.request))
        let drawn = try await answer(to: Self.picture(1), expecting: Self.request)
        XCTAssertEqual(drawn, [UInt8](Self.request))
        // Once is enough: it is not told to go without again.
        let repeated = try await answer(to: Self.hasStopped, expecting: Data())
        XCTAssertEqual(repeated, [])
        await session.disconnect()
        _ = await shown.value
    }

    /// The part of the screen they are wanted for is named by its size, so a
    /// desktop that grew would only be sent as far as it reached before.
    func testAllOfADesktopWithANewSizeIsSent() async throws {
        let session = try await connect()
        let shown = Task { await session.eventsUntilTheEnd() }
        _ = try await answer(to: Self.knowsHowTo, expecting: Self.sendThem)
        let larger = Data([150, 1, 0, 0, 0, 0, 0, 80, 0, 60])
        let sent = try await answer(
            to: ServerScript.update([ServerScript.rectangle(.desktopSize, width: 80, height: 60)]),
            expecting: larger)
        XCTAssertEqual(sent, [UInt8](larger))
        await session.disconnect()
        _ = await shown.value
    }

    /// The server sends no more than the fences come back for. One that was
    /// answered before the picture in front of it was drawn would tell a
    /// server that a slow client can take more.
    func testAFenceIsAnsweredOnceWhatCameBeforeItIsDrawn() async throws {
        let session = try await connect()
        _ = try await answer(to: Self.knowsHowTo, expecting: Self.sendThem)
        let fence = Self.fence(0x8000_0017, Data([7, 8, 9]))
        let early = try await answer(
            to: Self.picture(1) + fence, expecting: Data(), leaving: fence.count)
        XCTAssertEqual(early, [], "Not drawn yet")

        let before = await server.sentBytes().count
        try await session.finishFramebufferUpdate()
        // Of what was asked, the answer has what is known here: the order.
        let expected = Data([248, 0, 0, 0, 0, 0, 0, 3, 3, 7, 8, 9])
        let late = try await sent(after: before, expecting: expected)
        XCTAssertEqual(late, [UInt8](expected))
        await session.disconnect()
    }

    func testAFenceThatWantsNoAnswerGetsNone() async throws {
        let session = try await connect()
        let shown = Task { await session.eventsUntilTheEnd() }
        let sent = try await answer(
            to: Self.fence(3, Data([1])) + Self.fence(0x8000_0003, Data(count: 65)) + ServerScript.bell,
            expecting: Data())
        XCTAssertEqual(sent, [])
        await session.disconnect()
        let bells = await shown.value.filter { if case .bell = $0 { true } else { false } }
        XCTAssertEqual(bells.count, 1, "What comes after them is still read")
    }
}
