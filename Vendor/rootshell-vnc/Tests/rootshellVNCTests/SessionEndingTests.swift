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

    // MARK: Connections

    func testASignInThatFailedLeavesNoConnectionOpen() async throws {
        let server = ScriptedServer(ScriptedServer.refusal())
        let (session, _) = makeSession(server)
        do {
            try await session.connect(credentials: credentials)
            XCTFail("It was turned away")
        } catch let error as VNCError {
            guard case .authenticationFailed = error else { return XCTFail("\(error)") }
        }
        guard case .failed = session.connectionState else { return XCTFail("\(session.connectionState)") }
        await assertEventually { await server.isClosed }
    }

    /// Building an SSH tunnel takes a while, and can be given up meanwhile.
    func testATunnelThatIsReadyTooLateIsClosed() async throws {
        let server = ScriptedServer()
        let (isBuilding, building) = AsyncStream<Void>.makeStream()
        let (isBuilt, built) = AsyncStream<Void>.makeStream()
        let session = VNCSession(configuration: VNCConfiguration(
            videoQualityMode: .standard,
            transportProvider: { _, _ in
                building.finish()
                for await _ in isBuilt {}
                return server
            }))
        let credentials = credentials
        let connecting = Task { try await session.connect(credentials: credentials) }
        for await _ in isBuilding {}
        session.disconnect()
        built.finish()

        let result = await connecting.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(session.connectionState, .disconnected)
        await assertEventually { await server.isClosed }
        let sent = await server.sent
        XCTAssertEqual(sent, Data(), "nothing was said to it")
    }

    /// One that failed late has nothing to say about the one made since.
    func testAnAttemptGivenUpDoesNotEndTheOneAfterIt() async throws {
        let (late, server) = (ScriptedServer(), ScriptedServer())
        let (isBuilding, building) = AsyncStream<Void>.makeStream()
        let (isBuilt, built) = AsyncStream<Void>.makeStream()
        let dialled = Dialled([late, server])
        let session = VNCSession(configuration: VNCConfiguration(
            videoQualityMode: .standard,
            transportProvider: { _, _ in
                let next = dialled.next()
                guard next === late else { return next }
                building.finish()
                for await _ in isBuilt {}
                throw VNCProtocolError.timeout
            }))
        let credentials = credentials
        let first = Task { try await session.connect(credentials: credentials) }
        for await _ in isBuilding {}
        session.disconnect()
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }

        built.finish()
        _ = await first.result
        XCTAssertEqual(session.connectionState, .connected)
        let isClosed = await server.isClosed
        XCTAssertFalse(isClosed)
        session.disconnect()
    }

    func testASessionClosedWhileItWasStartingStaysClosed() async throws {
        let (session, _) = makeSession()
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        // Making room for a large picture is what takes the time.
        let large = ServerInit(
            framebufferWidth: 8000, framebufferHeight: 8000, pixelFormat: .bgra8888, name: "large")
        let starting = Task { await session.handleServerInit(large) }
        await Task.yield()
        session.disconnect()
        await starting.value
        XCTAssertEqual(session.connectionState, .disconnected)
    }

    // MARK: Reconnecting

    func testAServerThatKeepsHangingUpIsGivenUpOn() async throws {
        let (session, dialled) = makeSession(
            policy: VNCReconnectionPolicy(maximumAttempts: 3, initialDelay: 0.001, jitter: 0))
        var seen = 0
        let observer = session.addConnectionStateObserver { state in
            guard state.isConnected else { return }
            seen += 1
            let server = dialled.servers.last
            Task { await server?.leave() }
        }
        try await session.connect(credentials: credentials)
        await assertEventually {
            if case .failed = session.connectionState { true } else { false }
        }
        XCTAssertEqual(seen, 4, "the connection, and the three attempts allowed")

        // Asked to, it tries as often again.
        session.retryConnection()
        await assertEventually { seen == 5 }
        session.removeConnectionStateObserver(observer)
        session.disconnect()
    }

    /// What to sign in with is kept once a connection was made. A first
    /// attempt that failed leaves nothing to try again with, and whoever
    /// asks for it is told, to go about it another way.
    func testARetrySaysWhetherThereIsAnythingToTryAgainWith() async throws {
        let (session, dialled) = makeSession(ScriptedServer(ScriptedServer.refusal()))
        do {
            try await session.connect(credentials: credentials)
            XCTFail("the server turned the viewer away")
        } catch {}
        XCTAssertFalse(session.retryConnection())
        XCTAssertEqual(dialled.servers.count, 1)

        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        XCTAssertFalse(session.retryConnection(), "there is a connection")
        await dialled.servers.last?.leave()
        await assertEventually { session.connectionState == .disconnected }
        XCTAssertTrue(session.retryConnection())
        await assertEventually { dialled.servers.count == 3 && session.connectionState.isConnected }
        session.disconnect()
    }

    func testAConnectionThatLastedStartsTheCountAgain() async throws {
        let (session, dialled) = makeSession(
            policy: VNCReconnectionPolicy(maximumAttempts: 3, initialDelay: 0.001, jitter: 0))
        session.settledConnectionNanos = 0
        var seen = 0
        let observer = session.addConnectionStateObserver { state in
            guard state.isConnected else { return }
            seen += 1
            let server = dialled.servers.last
            Task { await server?.leave() }
        }
        try await session.connect(credentials: credentials)
        await assertEventually { seen >= 10 }
        session.removeConnectionStateObserver(observer)
        session.disconnect()
    }

    // MARK: Leaving High Performance

    /// With automatic reconnection off, a session whose video never came was
    /// called connected for as long as it was open, and stayed blank.
    func testVideoThatCannotStartLeavesForStandardWithoutAutomaticReconnection() async throws {
        let (session, dialled) = makeSession(mode: .adaptive)
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        XCTAssertEqual(session.configuration.videoQualityMode, .adaptive)

        session.forceMediaBootstrapReconnect(reason: "a test")
        XCTAssertEqual(session.configuration.videoQualityMode, .standard)
        XCTAssertNotNil(session.highPerformanceFallbackReason)
        await assertEventually { dialled.servers.count == 2 && session.connectionState.isConnected }

        // High Performance chosen again is a new try, which can end the same
        // way: it used to be left for Standard once and never again.
        var again = session.configuration
        again.videoQualityMode = .adaptive
        XCTAssertTrue(session.reconnect(with: again))
        XCTAssertNil(session.highPerformanceFallbackReason)
        await assertEventually { dialled.servers.count == 3 && session.connectionState.isConnected }
        session.forceMediaBootstrapReconnect(reason: "a test")
        XCTAssertEqual(session.configuration.videoQualityMode, .standard)
        XCTAssertNotNil(session.highPerformanceFallbackReason)
        session.disconnect()
    }

    /// The same for one chosen while there was no connection. It was held to
    /// be left already, so it failed, and failed again with every retry.
    func testHighPerformanceChosenForARetryCanBeLeftAgain() async throws {
        let (session, dialled) = makeSession(mode: .adaptive)
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        session.forceMediaBootstrapReconnect(reason: "a test")
        await assertEventually { dialled.servers.count == 2 && session.connectionState.isConnected }
        await dialled.servers.last?.leave()
        await assertEventually { session.connectionState == .disconnected }

        // Tried again as it is, it stays in Standard and still says why.
        XCTAssertTrue(session.retryConnection())
        XCTAssertNotNil(session.highPerformanceFallbackReason)
        await assertEventually { dialled.servers.count == 3 && session.connectionState.isConnected }
        await dialled.servers.last?.leave()
        await assertEventually { session.connectionState == .disconnected }

        session.configuration.videoQualityMode = .adaptive
        XCTAssertTrue(session.retryConnection())
        XCTAssertNil(session.highPerformanceFallbackReason)
        await assertEventually { dialled.servers.count == 4 && session.connectionState.isConnected }
        session.forceMediaBootstrapReconnect(reason: "a test")
        XCTAssertEqual(session.configuration.videoQualityMode, .standard)
        XCTAssertNotNil(session.highPerformanceFallbackReason)
        session.disconnect()
    }

    func testVideoThatCannotStartInStandardEndsWithAWayToTryAgain() async throws {
        let (session, dialled) = makeSession(mode: .fullQuality)
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        session.forceMediaBootstrapReconnect(reason: "a test")
        guard case .failed = session.connectionState else { return XCTFail("\(session.connectionState)") }
        await assertEventually { await dialled.servers[0].isClosed }
    }

    /// The first stream was replaced before it showed anything. What waits
    /// for its pictures would never see those of the second, and acted on
    /// that when the second had only begun.
    func testAStreamThatWasReplacedIsNoLongerWaitedFor() async throws {
        let (session, _) = makeSession(mode: .adaptive)
        session.videoStartCheckInterval = .milliseconds(100)
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        func offer(_ id: UInt32) -> AppleMediaStreamOffer {
            AppleMediaStreamOffer(streamID: id, codecType: 0, width: 64, height: 48, frameRate: 60)
        }
        await session.startVideoStream(offer: offer(1))
        try await Task.sleep(for: .milliseconds(200))
        await session.startVideoStream(offer: offer(2))
        let replaced = ContinuousClock.now

        // No video comes at all, so in the end Standard is left for. The
        // second stream is looked at three times before that, like any other.
        await assertEventually { session.highPerformanceFallbackReason != nil }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - replaced, .milliseconds(300))
        session.disconnect()
    }

    // MARK: Files

    func testWhatWasBeingCopiedIsNotLeftUnfinished() async throws {
        let (session, _) = makeSession()
        try await session.connect(credentials: credentials)
        await assertEventually { session.connectionState.isConnected }
        let files = session.fileTransfers
        files.updateSupport(upload: true, download: true)
        files.dragOutTarget = CGRect(x: 0, y: 0, width: 200, height: 50)
        files.observePointer(buttonMask: 1, x: 300, y: 300)
        files.observePointer(buttonMask: 1, x: 100, y: 20)
        let dragged = AppleFileTransferProtocol.DragOutReply(
            handle: 1, paths: ["/Users/x/a.txt"], dragImagePNG: nil)
        files.handle(dragged)
        files.observePointer(buttonMask: 1, x: 100, y: 21)
        files.observePointer(buttonMask: 0, x: 100, y: 21)
        files.handle(dragged)
        XCTAssertEqual(files.transfers.map(\.isActive), [true])

        session.disconnect()
        guard case .failed = files.transfers.first?.state else {
            return XCTFail("\(String(describing: files.transfers.first?.state))")
        }
    }

    private func assertEventually(
        within limit: Duration = .seconds(5), line: UInt = #line, _ condition: @MainActor () async -> Bool
    ) async {
        let cameTrue = await eventually(within: limit, condition)
        XCTAssertTrue(cameTrue, "it did not come true in time", line: line)
    }
}
