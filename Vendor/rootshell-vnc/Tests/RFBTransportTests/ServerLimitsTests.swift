import XCTest
@testable import RFBProtocol
@testable import RFBTransport

/// What a server sends at the wrong moment, too much of, or too large.
final class ServerLimitsTests: XCTestCase {
    private func connect(
        to server: ScriptedRFBConnection, width: Int = 64, height: Int = 48
    ) async throws -> TransportSession {
        await server.enqueueServerBytes(ServerScript.signIn(width: width, height: height))
        let session = TransportSession(host: "test", port: 5900, password: "", connection: server)
        try await session.connect()
        return session
    }

    /// The first error reported, or nil when none is in time.
    private func firstError(of session: TransportSession) async -> VNCProtocolError? {
        await atMost(.seconds(5)) {
            for await event in session.events {
                if case .framebufferUpdate = event { try? await session.finishFramebufferUpdate() }
                if case .error(let error) = event { return error }
            }
            return nil
        } ?? nil
    }

    private func assertRefused(
        _ update: Data, _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let server = ScriptedRFBConnection()
        let session = try await connect(to: server)
        await server.enqueueServerBytes(update)
        let error = await firstError(of: session)
        guard case .protocolViolation = error else {
            XCTFail("\(what): \(String(describing: error))", file: file, line: line)
            return await session.disconnect()
        }
        await session.disconnect()
    }

    // MARK: The last thing it says

    /// A Mac says that the session was ended there and hangs up. Both can
    /// arrive at once, and then the first is not to be lost to the second:
    /// the app would sign in again to a Mac that sent it away.
    func testWhatAServerSaysBeforeItHangsUpIsHeard() async throws {
        let update = ServerScript.update([
            ServerScript.rectangle(.raw, width: 1, height: 1, payload: Data(count: 4)),
        ])
        for round in 0..<30 {
            let server = ScriptedRFBConnection()
            let session = try await connect(to: server)
            async let everything = session.eventsUntilTheEnd()
            await server.enqueueServerBytes(update + update + update + update + ServerScript.endedAtTheMac)
            await server.finishServerStream()
            await server.reportTransportFailure(.connectionClosed)
            let events = await everything
            let heard = events.contains {
                if case .appleStateChange(let change) = $0 {
                    return change.code == AppleStateChange.localUserClosedConnection
                }
                return false
            }
            XCTAssertTrue(heard, "round \(round)")
            guard heard else { return }
        }
    }

    /// Nobody takes the update, as when the app is asleep, and the connection
    /// is reported lost all the same.
    func testAConnectionThatIsLostIsReportedWithNobodyTakingUpdates() async throws {
        let server = ScriptedRFBConnection()
        let session = try await connect(to: server)
        await server.enqueueServerBytes(ServerScript.update([
            ServerScript.rectangle(.raw, width: 1, height: 1, payload: Data(count: 4)),
        ]))
        await server.reportTransportFailure(.connectionClosed)
        let error = await atMost(.seconds(5)) {
            for await event in session.events {
                if case .error(let error) = event { return error as VNCProtocolError? }
            }
            return nil
        }
        XCTAssertEqual(error, .connectionClosed)
        await session.disconnect()
    }

    // MARK: Updates

    /// What is sent faster than it can be shown waits with the server, and
    /// does not pile up here.
    func testUpdatesNobodyAskedForWaitWithTheServer() async throws {
        let server = ScriptedRFBConnection()
        let session = try await connect(to: server)
        let update = ServerScript.update([
            ServerScript.rectangle(.raw, width: 64, height: 48, payload: Data(count: 64 * 48 * 4)),
        ])
        for _ in 0..<20 { await server.enqueueServerBytes(update) }
        await server.enqueueServerBytes(ServerScript.bell)
        for _ in 0..<500 where await server.unreadByteCount() > 19 * update.count + 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(100))
        let waiting = await server.unreadByteCount()
        XCTAssertEqual(waiting, 19 * update.count + 1)

        // All of them arrive once they are taken.
        let arrived = await atMost(.seconds(5)) {
            var count = 0
            for await event in session.events {
                if case .framebufferUpdate = event {
                    count += 1
                    try? await session.finishFramebufferUpdate()
                }
                if case .bell = event { break }
            }
            return count
        }
        XCTAssertEqual(arrived, 20)
        await session.disconnect()
    }

    /// Each rectangle is small enough, and there is no end to them.
    func testAnUpdateThatHoldsMoreThanADesktopIsRefused() async throws {
        let rectangle = ServerScript.rectangle(
            .raw, width: 2048, height: 2048, payload: Data(count: 2048 * 2048 * 4))
        try await assertRefused(
            ServerScript.update([Data](repeating: rectangle, count: 5), announcing: 0xffff),
            "80 MB for a desktop of 64 by 48")
    }

    /// The session is closed when the rest of an update has just arrived.
    /// Reading that begins to wait for someone to take it then would wait
    /// for ever, and keep the session and its connection with it.
    func testASessionClosedInTheMiddleOfAnUpdateIsLetGoOf() async throws {
        let picture = Data(count: 64 * 48 * 4)
        weak var kept: TransportSession?
        do {
            let server = LateConnection(
                ServerScript.signIn() + ServerScript.update([
                    ServerScript.rectangle(.raw, width: 64, height: 48, payload: picture),
                ]),
                holdingBack: picture.count)
            let session = TransportSession(host: "test", port: 5900, password: "", connection: server)
            kept = session
            try await session.connect()
            await server.isAskedForWhatIsHeldBack()
            await session.disconnect()
        }
        for _ in 0..<400 where kept != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(kept)
    }

    /// Hands over the end of what it has when it is closed, as if that had
    /// arrived just before.
    private actor LateConnection: RFBConnection {
        private var bytes: Data
        private let heldBack: Int
        private var reader: CheckedContinuation<Void, Never>?
        private var onAsked: CheckedContinuation<Void, Never>?
        private var isClosed = false

        init(_ bytes: Data, holdingBack heldBack: Int) {
            self.bytes = bytes
            self.heldBack = heldBack
        }

        func isAskedForWhatIsHeldBack() async {
            if reader == nil { await withCheckedContinuation { onAsked = $0 } }
        }

        func connect() async throws {}

        func read(exactly count: Int) async throws -> Data {
            guard count <= bytes.count else { throw VNCProtocolError.connectionClosed }
            if bytes.count - count < heldBack, !isClosed {
                await withCheckedContinuation {
                    reader = $0
                    onAsked?.resume()
                    onAsked = nil
                }
            }
            defer { bytes.removeFirst(count) }
            return Data(bytes.prefix(count))
        }

        func read(upTo maxCount: Int) async throws -> Data {
            try await read(exactly: min(maxCount, max(bytes.count, 1)))
        }

        func send(_ data: Data) async throws {}

        func close() async {
            isClosed = true
            reader?.resume()
            reader = nil
        }

        func setDisconnectHandler(_ handler: (@Sendable (VNCProtocolError) -> Void)?) {}
    }

    // MARK: Sizes

    /// A few hundred bytes can stand for gigabytes of pixels.
    func testARectangleThatUnpacksToMoreThanADesktopIsRefused() async throws {
        let few = Data(count: 16)
        let packed = ServerScript.uint32(few.count) + few
        for (encoding, payload) in [
            (Encoding.zlib, packed), (.zrle, packed),
            (.tight, Data([0x90, UInt8(few.count)]) + few), (.tight, Data([0x80, 1, 2, 3])),
        ] {
            try await assertRefused(
                ServerScript.update([
                    ServerScript.rectangle(encoding, width: 0xffff, height: 0xffff, payload: payload),
                ]),
                encoding.displayName)
        }
    }

    /// What a Mac names first is the size of all its displays together, with
    /// the room between them: six of 6K, and seven of 8K, four in one row.
    func testADesktopOfManyLargeDisplaysIsTaken() async throws {
        for (width, height) in [(4 * 6_016, 2 * 3_384), (4 * 7_680, 2 * 4_320)] {
            let session = try await connect(to: ScriptedRFBConnection(), width: width, height: height)
            await session.disconnect()
        }
    }

    func testADesktopOfASizeThatNoneHasIsRefused() async throws {
        let server = ScriptedRFBConnection()
        do {
            let session = try await connect(to: server, width: 0xffff, height: 0xffff)
            await session.disconnect()
            XCTFail("17 GB of picture")
        } catch {
            guard case .protocolViolation = error as? VNCProtocolError else { return XCTFail("\(error)") }
        }
    }

    /// The desktop has just grown, and the first picture of all of it is in
    /// the same update.
    func testARectangleOfTheSizeAnnouncedWithItIsTaken() async throws {
        let server = ScriptedRFBConnection()
        let session = try await connect(to: server)
        await server.enqueueServerBytes(ServerScript.update([
            ServerScript.rectangle(.desktopSize, width: 7680, height: 4320),
            ServerScript.rectangle(.tight, width: 7680, height: 4320, payload: Data([0x80, 1, 2, 3])),
        ]))
        let rectangles = await atMost(.seconds(5)) {
            for await event in session.events {
                if case .framebufferUpdate(let rects) = event { return rects.map(\.0.encoding) }
                if case .error(let error) = event { XCTFail("\(error)"); break }
            }
            return []
        }
        XCTAssertEqual(rectangles, [.desktopSize, .tight])
        await session.disconnect()
    }

    /// The third byte of the length has eight bits of it, unlike the first
    /// two. With seven, 2 MB were read as nothing and the picture as messages.
    func testTheLengthOfALargeTightRectangleIsReadInFull() async throws {
        let server = ScriptedRFBConnection()
        let session = try await connect(to: server, width: 1920, height: 1080)
        let picture = Data(repeating: 0x41, count: 0x20_0000)
        await server.enqueueServerBytes(ServerScript.update([
            ServerScript.rectangle(
                .tight, width: 1920, height: 1080, payload: Data([0x90, 0x80, 0x80, 0x80]) + picture),
        ]) + ServerScript.bell)
        let rang = await atMost(.seconds(5)) {
            for await event in session.events {
                if case .framebufferUpdate = event { try? await session.finishFramebufferUpdate() }
                if case .bell = event { return true }
                if case .error = event { return false }
            }
            return false
        }
        XCTAssertEqual(rang, true)
        await session.disconnect()
    }

    /// Someone copied a picture on the Mac that is larger than what is taken
    /// here. That is no reason to end the session.
    func testAClipboardThatIsTooLargeIsPassedOver() async throws {
        let server = ScriptedRFBConnection()
        let session = try await connect(to: server)
        let compressed = Data(repeating: 0x5a, count: 600_000)
        await server.enqueueServerBytes(
            Data([31, 0, 0, 0]) + ServerScript.uint32(0)
                + ServerScript.uint32(195_000_000) + ServerScript.uint32(compressed.count)
                + compressed + ServerScript.cutText("after"))
        let text = await atMost(.seconds(5)) {
            for await event in session.events {
                if case .clipboardContent(let content) = event { return content.plainText }
                if case .error(let error) = event { return "\(error)" }
            }
            return nil
        }
        XCTAssertEqual(text, "after")
        await session.disconnect()
    }

    // MARK: Encryption

    /// What was sent before the encryption began was sent in the open, by the
    /// server or by anyone on the way to it. It is not to be read as part of
    /// what is protected.
    func testWhatWasSentAheadOfTheEncryptionIsRefused() async throws {
        let server = try LoopbackRFBFixture(serverBytes: Data([1, 0, 0, 0, 0]))
        defer { server.close() }
        let connection = TCPConnection(host: "127.0.0.1", port: server.port)
        try await connection.connect()
        let accepted = try await connection.read(exactly: 1)
        XCTAssertEqual(accepted, Data([1]))
        // The server says no more than that, so an encryption that is begun
        // is never agreed on.
        let hangUp = Task {
            try await Task.sleep(for: .seconds(3))
            await connection.close()
        }
        defer { hangUp.cancel() }
        do {
            try await connection.startTLS(configuration: RFBTLSConfiguration(
                serverHostname: "127.0.0.1", serverPort: server.port))
            XCTFail("The encryption was begun")
        } catch {
            guard case .protocolViolation = error as? VNCProtocolError else {
                return XCTFail("\(error)")
            }
        }
        await connection.close()
    }
}
