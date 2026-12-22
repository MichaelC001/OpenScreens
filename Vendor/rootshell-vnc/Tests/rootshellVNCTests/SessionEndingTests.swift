import XCTest
@testable import RFBProtocol
@testable import RFBTransport
@testable import rootshellVNC

/// What a session leaves behind when it ends: on the other computer, and
/// among this device's connections.
@MainActor
final class SessionEndingTests: XCTestCase {
    private let credentials = VNCCredentials(host: "test", port: 5900, password: "secret")
    private let command: UInt32 = 0xffeb

    /// A session whose connections go to `servers`, one after another, and to
    /// new ones after those.
    private func makeSession(
        _ servers: ScriptedServer...,
        mode: VNCConfiguration.VideoQualityMode = .standard,
        policy: VNCReconnectionPolicy = VNCReconnectionPolicy(isEnabled: false)
    ) -> (session: VNCSession, dialled: Dialled) {
        let dialled = Dialled(servers)
        var configuration = VNCConfiguration(
            videoQualityMode: mode, reconnectionPolicy: policy,
            transportProvider: { _, _ in dialled.next() },
            datagramProvider: { _, _, _ in throw VNCProtocolError.connectionClosed })
        configuration.videoQualityMode = mode
        return (VNCSession(configuration: configuration), dialled)
    }

    private final class Dialled: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [ScriptedServer]
        private var used: [ScriptedServer] = []

        init(_ servers: [ScriptedServer]) { waiting = servers }

        var servers: [ScriptedServer] { lock.withLock { used } }

        func next() -> ScriptedServer {
            lock.withLock {
                let server = waiting.isEmpty ? ScriptedServer() : waiting.removeFirst()
                used.append(server)
                return server
            }
        }
    }

    // MARK: What was held down

    func testWhatIsHeldDownIsLetGoOfWhenTheSessionIsClosed() async throws {
        let server = ScriptedServer()
        let (session, _) = makeSession(server)
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }

        session.sendKeyEvent(downFlag: true, key: command)
        session.sendKeyEvent(downFlag: true, key: 0x61)
        session.sendPointerEvent(buttonMask: 1, x: 10, y: 10)
        await assertEventually { await server.input() == ["+ffeb", "+61", "*1"] }
        // The app lets go of what it holds and closes in the same breath.
        // The releases were still waiting to be sent, and were thrown away.
        session.sendKeyEvent(downFlag: false, key: 0x61)
        session.sendKeyEvent(downFlag: false, key: command)
        session.disconnect()

        await assertEventually { await server.isClosed }
        let input = await server.input()
        XCTAssertEqual(input, ["+ffeb", "+61", "*1", "-61", "-ffeb", "*0"])
    }

    func testWhatWasTypedLastIsNotTypedOutWhileClosing() async throws {
        let server = ScriptedServer()
        let (session, _) = makeSession(server)
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        for _ in 0..<200 {
            session.sendKeyEvent(downFlag: true, key: 0x61)
            session.sendKeyEvent(downFlag: false, key: 0x61)
        }
        session.disconnect()
        await assertEventually { await server.isClosed }
        let input = await server.input()
        XCTAssertEqual(input.filter { $0 == "+61" }.count, input.filter { $0 == "-61" }.count)
        XCTAssertLessThan(input.count, 400)
    }

    func testAConnectionThatTakesNothingIsClosedAllTheSame() async throws {
        let server = ScriptedServer()
        let (session, _) = makeSession(server)
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        session.sendKeyEvent(downFlag: true, key: 0x61)
        await assertEventually { await server.input() == ["+61"] }

        await server.stopTaking()
        session.disconnect()
        XCTAssertEqual(session.connectionState, .disconnected)
        await assertEventually(within: .seconds(2)) { await server.isClosed }
    }

    func testWhatIsHeldDownIsLetGoOfWhenTheSettingsChange() async throws {
        let (first, second) = (ScriptedServer(), ScriptedServer())
        let (session, _) = makeSession(first, second)
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        session.sendKeyEvent(downFlag: true, key: command)
        await assertEventually { await first.input() == ["+ffeb"] }

        XCTAssertTrue(session.reconnect(with: session.configuration))
        await assertEventually { await first.isClosed }
        let input = await first.input()
        XCTAssertEqual(input, ["+ffeb", "-ffeb"])
        session.disconnect()
    }

    /// Let go of while there was no connection to say so on.
    func testWhatWasHeldWhenTheConnectionWasLostIsLetGoOfWhenItIsBack() async throws {
        let (first, second) = (ScriptedServer(), ScriptedServer())
        let (session, _) = makeSession(
            first, second, policy: VNCReconnectionPolicy(maximumAttempts: 3, initialDelay: 0.05, jitter: 0))
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        session.sendKeyEvent(downFlag: true, key: command)
        await assertEventually { await first.input() == ["+ffeb"] }

        await first.leave()
        await assertEventually { session.connectionState.isReconnecting }
        session.sendKeyEvent(downFlag: false, key: command)
        await assertEventually { session.connectionState.isConnected }
        await assertEventually { await second.input() == ["-ffeb"] }
        session.disconnect()
    }

    func testAFingerIsLiftedToo() throws {
        let contact = try XCTUnwrap(AppleDirectTouch.Contact(id: 2, x: 0.5, y: 0.5))
        var lifted = contact
        lifted.phase = .lifted
        var held = HeldInput()
        held.note(.directTouch(try XCTUnwrap(AppleDirectTouch(displayID: 7, contacts: [contact]))))
        XCTAssertFalse(held.isEmpty)
        held.note(.directTouch(try XCTUnwrap(AppleDirectTouch(displayID: 7, contacts: [lifted]))))
        XCTAssertTrue(held.isEmpty)
    }

    func testAKeyIsKnownByItsPlaceWhateverItTypes() {
        // Shift was let go of in between, so the same key types another letter.
        var held = HeldInput()
        held.note(.physicalKey(downFlag: true, keysym: 0x41, keyCode: 0))
        held.note(.physicalKey(downFlag: true, keysym: 0x41, keyCode: 0))
        held.note(.physicalKey(downFlag: false, keysym: 0x61, keyCode: 0))
        XCTAssertTrue(held.isEmpty)
        held.note(.pointer(buttonMask: 4, x: 1, y: 1))
        held.note(.pointer(buttonMask: 0, x: 2, y: 1))
        XCTAssertTrue(held.isEmpty)
    }

    private func assertEventually(
        within limit: Duration = .seconds(5), line: UInt = #line, _ condition: @MainActor () async -> Bool
    ) async {
        let cameTrue = await eventually(within: limit, condition)
        XCTAssertTrue(cameTrue, "it did not come true in time", line: line)
    }
}
