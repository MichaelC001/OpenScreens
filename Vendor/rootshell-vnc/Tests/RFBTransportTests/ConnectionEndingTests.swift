import Darwin
import XCTest
@testable import RFBProtocol
@testable import RFBTransport

/// Connections that come to nothing: with a server that never speaks, with
/// one that says what cannot be, and given up before they were made.
final class ConnectionEndingTests: XCTestCase {
    private func makeSession(_ connection: any RFBConnection, greetingTimeout: Duration = .seconds(20)) -> TransportSession {
        TransportSession(
            host: "test", port: 5900, password: "", connection: connection, greetingTimeout: greetingTimeout)
    }

    private static func handshake(width: UInt16 = 64, height: UInt16 = 48) -> Data {
        var data = ProtocolVersion.v3_8.wireBytes()
        data.append(contentsOf: [1, SecurityType.none.rawValue])
        data.append(contentsOf: [0, 0, 0, 0])
        for value in [width, height] {
            data.append(contentsOf: [UInt8(value >> 8), UInt8(value & 0xff)])
        }
        data.append(PixelFormat.bgra8888.wireBytes())
        data.append(contentsOf: [0, 0, 0, 0])
        return data
    }

    // MARK: A server that says nothing

    /// A forwarded port with nothing behind it takes the connection, and that
    /// is all it ever does.
    func testAServerThatSaysNothingIsNotWaitedForForEver() async throws {
        let server = ScriptedRFBConnection()
        let session = makeSession(server, greetingTimeout: .milliseconds(50))
        let gaveUp = expectation(description: "gave up")
        let connecting = Task {
            defer { gaveUp.fulfill() }
            try await session.connect()
        }
        await fulfillment(of: [gaveUp], timeout: 5)
        connecting.cancel()
        await server.close()
        let result = await connecting.result
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as? VNCProtocolError, .timeout) }
    }

    /// Whoever is at the computer may be being asked, which takes as long as
    /// they do.
    func testAServerThatHasSpokenIsGivenTheTimeItTakes() async throws {
        let server = ScriptedRFBConnection()
        let handshake = Self.handshake()
        await server.enqueueServerBytes(handshake.prefix(ProtocolVersion.wireSize))
        let session = makeSession(server, greetingTimeout: .milliseconds(300))
        let connecting = Task { try await session.connect() }
        try await Task.sleep(for: .milliseconds(600))
        await server.enqueueServerBytes(handshake.dropFirst(ProtocolVersion.wireSize))
        try await connecting.value
        await session.disconnect()
    }

    /// What goes wrong before the time is up is reported as what it is.
    func testAServerThatHangsUpAtOnceIsNotCalledSlow() async throws {
        let server = ScriptedRFBConnection()
        await server.finishServerStream()
        do {
            try await makeSession(server).connect()
            XCTFail("There was nobody there")
        } catch {
            XCTAssertEqual(error as? VNCProtocolError, .connectionClosed)
        }
    }

    // MARK: A desktop there cannot be

    func testADesktopTooLargeToBeOneIsRefusedAtTheStart() async throws {
        let server = ScriptedRFBConnection()
        await server.enqueueServerBytes(Self.handshake(width: .max, height: .max))
        do {
            try await makeSession(server).connect()
            XCTFail("That would be 17 GB")
        } catch {
            guard case VNCProtocolError.protocolViolation = error else { return XCTFail("\(error)") }
        }
    }

    func testADesktopThatGrowsTooLargeEndsTheSession() async throws {
        let server = ScriptedRFBConnection()
        await server.enqueueServerBytes(Self.handshake())
        let session = makeSession(server)
        try await session.connect()
        // One rectangle: 65535 by 65535, encoding -223, DesktopSize.
        await server.enqueueServerBytes(Data(
            [0, 0, 0, 1, 0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x21]))
        var errors: [VNCProtocolError] = []
        for await event in session.events {
            switch event {
            case .error(let error): errors.append(error)
            case .framebufferUpdate(let rects):
                XCTFail("It was passed on: \(rects.map(\.0))")
                await session.disconnect()
            default: break
            }
        }
        guard case .protocolViolation = errors.first else { return XCTFail("\(errors)") }
    }

    /// Four 8K displays side by side.
    func testTheLargestDesktopThatIsLikelyIsTaken() async throws {
        let server = ScriptedRFBConnection()
        await server.enqueueServerBytes(Self.handshake(width: 30720, height: 4320))
        let session = makeSession(server)
        try await session.connect()
        await session.disconnect()
    }

    // MARK: Given up before it was made

    /// A connection of which the test says when it has been made.
    private actor SlowConnection: RFBConnection {
        private var isMade = false
        private var making: CheckedContinuation<Void, Never>?
        private(set) var isDialling = false
        private(set) var isClosed = false
        private(set) var wasReadOrSentTo = false

        func finishDialling() {
            isMade = true
            making?.resume()
            making = nil
        }

        func connect() async throws {
            isDialling = true
            if !isMade { await withCheckedContinuation { making = $0 } }
            // Like a socket that was closed before there was one.
            isClosed = false
        }
        func read(exactly count: Int) async throws -> Data {
            wasReadOrSentTo = true
            throw VNCProtocolError.connectionClosed
        }
        func read(upTo maxCount: Int) async throws -> Data { try await read(exactly: 1) }
        func send(_ data: Data) async throws { wasReadOrSentTo = true }
        func close() { isClosed = true }
        func setDisconnectHandler(_ handler: (@Sendable (VNCProtocolError) -> Void)?) {}
    }

    func testAConnectionMadeAfterItWasGivenUpIsClosedUnused() async throws {
        let connection = SlowConnection()
        let session = makeSession(connection)
        let connecting = Task { try await session.connect() }
        while await !connection.isDialling { try await Task.sleep(for: .milliseconds(1)) }
        await session.disconnect()
        await connection.finishDialling()

        let result = await connecting.result
        XCTAssertThrowsError(try result.get())
        let (isClosed, wasUsed) = await (connection.isClosed, connection.wasReadOrSentTo)
        XCTAssertTrue(isClosed)
        XCTAssertFalse(wasUsed)
    }

    func testASessionClosedBeforeItStartedDoesNotStart() async throws {
        let connection = SlowConnection()
        await connection.finishDialling()
        let session = makeSession(connection)
        await session.disconnect()
        do {
            try await session.connect()
            XCTFail("It was closed")
        } catch {}
        let isDialling = await connection.isDialling
        XCTAssertFalse(isDialling)
    }

    /// The socket itself, which is there only once it has been given up.
    func testASocketThatConnectsAfterItWasClosedIsClosedAgain() async throws {
        let listener = try Listener()
        let connection = TCPConnection(host: "127.0.0.1", port: listener.port)

        let result = await connection.connectAndClose().result
        XCTAssertThrowsError(try result.get())
        let isConnected = await connection.isConnected
        XCTAssertFalse(isConnected)
        XCTAssertTrue(listener.sawItsCallerHangUp())
    }

    /// Has room for a caller, and can tell whether that has hung up.
    private final class Listener {
        private let listener: Int32
        let port: UInt16

        init() throws {
            listener = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let listener = listener
            let isListening = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(listener, $0, length) == 0 && Darwin.listen(listener, 1) == 0
                        && getsockname(listener, $0, &length) == 0
                }
            }
            port = UInt16(bigEndian: address.sin_port)
            guard isListening else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }

        deinit { Darwin.close(listener) }

        /// The call and its end have ten seconds each to get here.
        func sawItsCallerHangUp() -> Bool {
            guard hasNews(listener) else { return false }
            let caller = accept(listener, nil, nil)
            defer { Darwin.close(caller) }
            var byte: UInt8 = 0
            return hasNews(caller) && recv(caller, &byte, 1, 0) <= 0
        }

        private func hasNews(_ socket: Int32) -> Bool {
            var waiting = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
            return poll(&waiting, 1, 10_000) == 1
        }
    }
}

private extension TCPConnection {
    /// Closes this while it is being dialled. An actor does what it is asked
    /// in the order it was asked, and is asked for both here before it can
    /// begin with the first: however fast the other end answers, the dial
    /// has been given up by then.
    func connectAndClose() -> Task<Void, any Error> {
        let connecting = Task { try await connect() }
        Task { await close() }
        return connecting
    }
}
