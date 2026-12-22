import XCTest
import CoreGraphics
import Darwin
import RFBProtocol
import RFBTransport
@testable import rootshellVNC

/// Minimal transport stub: dialing succeeds at the provider level and the
/// connection itself fails on connect, so session tests can observe provider
/// invocation without any network.
private struct StubTransportConnection: RFBConnection {
    func connect() async throws {
        throw VNCProtocolError.ioError("stub transport dial")
    }
    func read(exactly count: Int) async throws -> Data {
        throw VNCProtocolError.connectionClosed
    }
    func read(upTo maxCount: Int) async throws -> Data {
        throw VNCProtocolError.connectionClosed
    }
    func send(_ data: Data) async throws {}
    func close() async {}
    func setDisconnectHandler(
        _ handler: (@Sendable (VNCProtocolError) -> Void)?
    ) async {}

}

/// Records provider invocations across concurrency domains.
private final class ProviderRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(host: String, port: UInt16)] = []

    func record(host: String, port: UInt16) {
        lock.lock()
        calls.append((host, port))
        lock.unlock()
    }

    var recorded: [(host: String, port: UInt16)] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }
}

private final class LockedLoginVisionAnalysis: @unchecked Sendable {
    private let lock = NSLock()
    private var detected = false
    private var invocations = 0

    func setDetected(_ value: Bool) {
        lock.lock()
        detected = value
        lock.unlock()
    }

    func analyze() -> AppleLoginTextAnalysis {
        lock.lock()
        invocations += 1
        let detected = detected
        lock.unlock()
        return AppleLoginTextAnalysis(
            isLoginScreen: detected,
            recognizedLineCount: detected ? 1 : 0,
            evidence: detected ? "test login" : "test desktop")
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return invocations
    }
}

/// Successful in-memory RFB 3.8 connection used to exercise session-level
/// reconnects without exposing or persisting credentials in the test.
private actor SuccessfulRFBConnection: RFBConnection {
    private var serverBytes: Data
    private var readOffset = 0
    private var closed = false
    private var readWaiters: [CheckedContinuation<Void, Never>] = []
    private var sentFramebufferUpdateRequests = 0
    private var latestFramebufferUpdateRequest: Data?
    private var sentMessageCounts: [UInt8: Int] = [:]
    /// Everything the client sent, and where a test started looking.
    private var sentData = Data()
    private var sentMark = 0
    private let recordsFramebufferUpdateRequests: Bool

    init(
        name: String,
        width: UInt16 = 1024,
        height: UInt16 = 768,
        recordsFramebufferUpdateRequests: Bool = false,
        version: ProtocolVersion = .v3_8
    ) {
        var script = version.wireBytes()
        script.append(contentsOf: [1, SecurityType.none.rawValue])
        script.append(contentsOf: [0, 0, 0, 0])
        script.append(Self.serverInitMessage(
            width: width,
            height: height,
            name: name))
        self.serverBytes = script
        self.recordsFramebufferUpdateRequests =
            recordsFramebufferUpdateRequests
    }

    func connect() async throws {
        if closed { throw VNCProtocolError.connectionClosed }
    }

    func read(exactly count: Int) async throws -> Data {
        while true {
            if closed { throw VNCProtocolError.connectionClosed }
            if serverBytes.count - readOffset >= count {
                return consume(count)
            }
            await withCheckedContinuation { readWaiters.append($0) }
        }
    }

    func read(upTo maxCount: Int) async throws -> Data {
        while true {
            if closed { throw VNCProtocolError.connectionClosed }
            let available = serverBytes.count - readOffset
            if available > 0 { return consume(min(available, maxCount)) }
            await withCheckedContinuation { readWaiters.append($0) }
        }
    }

    func send(_ data: Data) async throws {
        if closed { throw VNCProtocolError.connectionClosed }
        if recordsFramebufferUpdateRequests, data.first == 3 {
            sentFramebufferUpdateRequests += 1
            latestFramebufferUpdateRequest = data
        }
        if let type = data.first {
            sentMessageCounts[type, default: 0] += 1
        }
        sentData.append(data)
    }

    /// Starts what ``sentSinceMark()`` returns from here.
    func markSent() {
        sentMark = sentData.count
    }

    /// What the client sent since ``markSent()``.
    func sentSinceMark() -> Data {
        sentData.subdata(in: sentMark..<sentData.count)
    }

    func close() {
        closed = true
        let waiters = readWaiters
        readWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    func setDisconnectHandler(
        _ handler: (@Sendable (VNCProtocolError) -> Void)?
    ) async {}

    func enqueueServerBytes(_ data: Data) {
        serverBytes.append(data)
        let waiters = readWaiters
        readWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    func framebufferUpdateRequestCount() -> Int {
        sentFramebufferUpdateRequests
    }

    func lastFramebufferUpdateRequest() -> Data? {
        latestFramebufferUpdateRequest
    }

    /// How many client messages of this type have been sent.
    func sentMessageCount(ofType type: UInt8) -> Int {
        sentMessageCounts[type, default: 0]
    }

    private func consume(_ count: Int) -> Data {
        let start = serverBytes.startIndex + readOffset
        let result = serverBytes.subdata(in: start..<(start + count))
        readOffset += count
        return result
    }

    private nonisolated static func serverInitMessage(
        width: UInt16,
        height: UInt16,
        name: String
    ) -> Data {
        var data = Data()
        data.append(contentsOf: [UInt8(width >> 8), UInt8(width & 0xff)])
        data.append(contentsOf: [UInt8(height >> 8), UInt8(height & 0xff)])
        data.append(PixelFormat.bgra8888.wireBytes())
        let nameBytes = Data(name.utf8)
        let length = UInt32(nameBytes.count)
        data.append(contentsOf: [
            UInt8((length >> 24) & 0xff),
            UInt8((length >> 16) & 0xff),
            UInt8((length >> 8) & 0xff),
            UInt8(length & 0xff),
        ])
        data.append(nameBytes)
        return data
    }
}

private final class SuccessfulProviderRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(host: String, port: UInt16)] = []
    private var connections: [SuccessfulRFBConnection] = []
    private let width: UInt16
    private let height: UInt16
    private let recordsFramebufferUpdateRequests: Bool

    init(
        width: UInt16 = 1024,
        height: UInt16 = 768,
        recordsFramebufferUpdateRequests: Bool = false
    ) {
        self.width = width
        self.height = height
        self.recordsFramebufferUpdateRequests =
            recordsFramebufferUpdateRequests
    }

    func makeConnection(host: String, port: UInt16) -> any RFBConnection {
        lock.lock()
        calls.append((host, port))
        let attempt = calls.count
        let connection = SuccessfulRFBConnection(
            name: "attempt-\(attempt)",
            width: width,
            height: height,
            recordsFramebufferUpdateRequests:
                recordsFramebufferUpdateRequests)
        connections.append(connection)
        lock.unlock()
        return connection
    }

    var recorded: [(host: String, port: UInt16)] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    var createdConnections: [SuccessfulRFBConnection] {
        lock.lock()
        defer { lock.unlock() }
        return connections
    }
}

final class VNCConfigurationTransportTests: XCTestCase {

    private static let stubProvider: VNCTransportProvider = { _, _ in
        StubTransportConnection()
    }

    func testInstallingProviderClampsAdaptiveToStandard() {
        var configuration = VNCConfiguration()
        XCTAssertEqual(configuration.videoQualityMode, .adaptive)
        XCTAssertEqual(configuration.displaySizingMode, .matchClient)

        configuration.transportProvider = Self.stubProvider

        XCTAssertEqual(configuration.videoQualityMode, .standard)
        // The quality clamp must run the existing mode couplings too.
        XCTAssertEqual(configuration.displaySizingMode, .remoteDisplay)
    }

    func testSelectingAdaptiveRevertsWhileProviderInstalled() {
        var configuration = VNCConfiguration(videoQualityMode: .standard)
        configuration.transportProvider = Self.stubProvider

        configuration.videoQualityMode = .adaptive

        XCTAssertEqual(configuration.videoQualityMode, .standard)
    }

    func testInitClampsAdaptiveWhenProviderSupplied() {
        let configuration = VNCConfiguration(
            videoQualityMode: .adaptive,
            transportProvider: Self.stubProvider)

        XCTAssertEqual(configuration.videoQualityMode, .standard)
        XCTAssertEqual(configuration.displaySizingMode, .remoteDisplay)
    }

    func testAvailableVideoQualityModesExcludeAdaptiveOverCustomTransport() {
        var configuration = VNCConfiguration()
        XCTAssertEqual(
            configuration.availableVideoQualityModes,
            VNCConfiguration.VideoQualityMode.allCases)

        configuration.transportProvider = Self.stubProvider
        XCTAssertEqual(
            configuration.availableVideoQualityModes,
            [.standard, .fullQuality])

        // Removing the provider restores the direct-transport choices.
        configuration.transportProvider = nil
        XCTAssertEqual(
            configuration.availableVideoQualityModes,
            VNCConfiguration.VideoQualityMode.allCases)
    }

    private static let stubDatagramProvider: VNCDatagramProvider = { _, _, _ in -1 }

    func testInitKeepsAdaptiveWithDatagramProvider() {
        let configuration = VNCConfiguration(
            videoQualityMode: .adaptive,
            transportProvider: Self.stubProvider,
            datagramProvider: Self.stubDatagramProvider)

        XCTAssertEqual(configuration.videoQualityMode, .adaptive)
        XCTAssertEqual(configuration.displaySizingMode, .matchClient)
        XCTAssertEqual(
            configuration.availableVideoQualityModes,
            VNCConfiguration.VideoQualityMode.allCases)
    }

    func testDatagramProviderSetFirstKeepsAdaptive() {
        var configuration = VNCConfiguration()
        configuration.datagramProvider = Self.stubDatagramProvider
        configuration.transportProvider = Self.stubProvider

        XCTAssertEqual(configuration.videoQualityMode, .adaptive)
    }

    func testRemovingDatagramProviderClampsAdaptive() {
        var configuration = VNCConfiguration(
            transportProvider: Self.stubProvider,
            datagramProvider: Self.stubDatagramProvider)

        configuration.datagramProvider = nil

        XCTAssertEqual(configuration.videoQualityMode, .standard)
        XCTAssertEqual(
            configuration.availableVideoQualityModes,
            [.standard, .fullQuality])
    }

    @MainActor
    func testSessionInvokesProviderWithCredentialsHostAndPort() async {
        let recorder = ProviderRecorder()
        var configuration = VNCConfiguration()
        configuration.transportProvider = { host, port in
            recorder.record(host: host, port: port)
            return StubTransportConnection()
        }

        let session = VNCSession(configuration: configuration)
        do {
            try await session.connect(credentials: VNCCredentials(
                host: "vnc.internal",
                port: 5901,
                password: "secret"))
            XCTFail("Expected connect to surface the stub transport failure")
        } catch let error as VNCError {
            guard case .connectionFailed = error else {
                XCTFail("Expected connectionFailed, got \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }

        let calls = recorder.recorded
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.host, "vnc.internal")
        XCTAssertEqual(calls.first?.port, 5901)
    }

    @MainActor
    func testSessionPublishesAndClearsNegotiatedContentEncryption() async throws {
        let connection = SuccessfulRFBConnection(name: "encryption-state")
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { _, _ in connection }
        let session = VNCSession(configuration: configuration)
        var encryptionAtConnected: VNCContentEncryption?
        let observerID = session.addConnectionStateObserver { state in
            if state.isConnected {
                encryptionAtConnected = session.negotiatedContentEncryption
            }
        }

        XCTAssertNil(session.negotiatedContentEncryption)
        try await session.connect(credentials: VNCCredentials(
            host: "plain.test",
            port: 5900,
            password: ""))

        let published = await waitUntil {
            session.negotiatedContentEncryption == VNCContentEncryption.none
        }
        XCTAssertTrue(published)
        XCTAssertEqual(encryptionAtConnected, VNCContentEncryption.none)

        session.removeConnectionStateObserver(observerID)
        session.disconnect()
        XCTAssertNil(session.negotiatedContentEncryption)
    }

    @MainActor
    func testSessionRecoversAllDeferredServerInitDimensionVariants() async throws {
        let recoveredWidth: UInt16 = 16
        let recoveredHeight: UInt16 = 8

        for (initialWidth, initialHeight) in [
            (UInt16(0), UInt16(0)),
            (recoveredWidth, UInt16(0)),
            (UInt16(0), recoveredHeight),
        ] {
            let connection = SuccessfulRFBConnection(
                name: "deferred-\(initialWidth)x\(initialHeight)",
                width: initialWidth,
                height: initialHeight,
                recordsFramebufferUpdateRequests: true)
            var configuration = VNCConfiguration(
                videoQualityMode: .standard,
                reconnectionPolicy: VNCReconnectionPolicy(
                    isEnabled: false,
                    maximumAttempts: 0))
            configuration.transportProvider = { _, _ in connection }
            let session = VNCSession(configuration: configuration)

            try await session.connect(credentials: VNCCredentials(
                host: "deferred.test",
                port: 5900,
                password: ""))
            var completed = await waitUntil {
                session.connectionState.isConnected
            }
            XCTAssertTrue(completed)
            XCTAssertNil(session.currentImage)

            var requestCount = await connection
                .framebufferUpdateRequestCount()
            await connection.enqueueServerBytes(Self.desktopSizeFramebufferUpdate(
                width: recoveredWidth,
                height: recoveredHeight))
            completed = await waitForFramebufferRequest(
                after: requestCount,
                on: connection)
            XCTAssertTrue(completed)
            XCTAssertEqual(session.framebufferWidth, Int(recoveredWidth))
            XCTAssertEqual(session.framebufferHeight, Int(recoveredHeight))
            XCTAssertNil(session.currentImage)

            requestCount = await connection.framebufferUpdateRequestCount()
            await connection.enqueueServerBytes(Self.rawFramebufferUpdate(
                x: 0, y: 0,
                width: recoveredWidth, height: recoveredHeight,
                byte: 0x5a))
            completed = await waitForFramebufferRequest(
                after: requestCount,
                on: connection)
            XCTAssertTrue(completed)
            completed = await waitUntil { session.currentImage != nil }
            XCTAssertTrue(completed)
            session.disconnect()
        }
    }

    @MainActor
    func testAppleServerDisplayInfoRecoversZeroServerInit() async throws {
        let connection = SuccessfulRFBConnection(
            name: "deferred-apple",
            width: 0,
            height: 0,
            recordsFramebufferUpdateRequests: true)
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { _, _ in connection }
        let session = VNCSession(configuration: configuration)

        try await session.connect(credentials: VNCCredentials(
            host: "mac.test",
            port: 5900,
            password: ""))
        var completed = await waitUntil {
            session.connectionState.isConnected
        }
        XCTAssertTrue(completed)
        XCTAssertNil(session.currentImage)

        let requestCount = await connection.framebufferUpdateRequestCount()
        await connection.enqueueServerBytes(Self.appleDisplayInfoFramebufferUpdate([
            AppleDisplayInfo(
                displayIndex: 0,
                originX: 0,
                originY: 0,
                width: 16,
                height: 8,
                flags: 0),
            AppleDisplayInfo(
                displayIndex: 1,
                originX: 16,
                originY: 0,
                width: 16,
                height: 8,
                flags: 0),
        ]))
        completed = await waitForFramebufferRequest(
            after: requestCount,
            on: connection)
        XCTAssertTrue(completed, "DisplayInfo must restart the RFB request loop")
        completed = await waitUntil {
            session.framebufferWidth == 32 && session.framebufferHeight == 8
        }
        XCTAssertTrue(completed)
        XCTAssertNil(session.currentImage)

        await connection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0, width: 32, height: 8, byte: 0x6b))
        completed = await waitUntil { session.currentImage != nil }
        XCTAssertTrue(completed)

        let resizeRequestCount = await connection.framebufferUpdateRequestCount()
        await connection.enqueueServerBytes(Self.appleDisplayInfoFramebufferUpdate([
            AppleDisplayInfo(
                displayIndex: 0,
                originX: 0,
                originY: 0,
                width: 16,
                height: 8,
                flags: 0),
        ]))
        completed = await waitForFramebufferRequest(
            after: resizeRequestCount,
            on: connection)
        XCTAssertTrue(completed)
        completed = await waitUntil {
            session.framebufferWidth == 16 && session.framebufferHeight == 8
        }
        XCTAssertTrue(completed, "A complete classic layout must evict unplugged displays")
        let latestRequest = await connection.lastFramebufferUpdateRequest()
        XCTAssertEqual(
            latestRequest,
            ClientMessage.framebufferUpdateRequest(
                incremental: true,
                x: 0, y: 0,
                width: 16, height: 8).serialize(),
            "Transport and state-machine geometry must shrink with the layout")
        session.disconnect()
    }

    @MainActor
    func testPreGeometryCursorIsReplayedAfterDesktopSize() async throws {
        let connection = SuccessfulRFBConnection(
            name: "deferred-cursor",
            width: 0,
            height: 0)
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { _, _ in connection }
        let session = VNCSession(configuration: configuration)

        try await session.connect(credentials: VNCCredentials(
            host: "cursor.test",
            port: 5900,
            password: ""))
        var completed = await waitUntil { session.connectionState.isConnected }
        XCTAssertTrue(completed)

        var updates = Self.cursorFramebufferUpdate()
        updates.append(Self.desktopSizeFramebufferUpdate(width: 16, height: 8))
        await connection.enqueueServerBytes(updates)

        completed = await waitUntil {
            session.framebufferWidth == 16
                && session.framebufferHeight == 8
                && session.remoteCursor != nil
        }
        XCTAssertTrue(completed)
        session.disconnect()
    }

    @MainActor
    func testPreGeometryCompressedOverflowTerminatesStream() async throws {
        let connection = SuccessfulRFBConnection(
            name: "deferred-zlib-overflow",
            width: 0,
            height: 0)
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { _, _ in connection }
        let session = VNCSession(configuration: configuration)

        try await session.connect(credentials: VNCCredentials(
            host: "compressed-overflow.test",
            port: 5900,
            password: ""))
        var completed = await waitUntil { session.connectionState.isConnected }
        XCTAssertTrue(completed)

        // The session's pre-geometry limit is 512 rectangles. Zlib uses a
        // persistent inflater, so dropping rectangle 513 and continuing would
        // permanently desynchronize every later compressed update.
        await connection.enqueueServerBytes(
            Self.emptyZlibFramebufferUpdate(rectangleCount: 513))

        completed = await waitUntil {
            guard case .protocolViolation(let detail) = session.lastError else {
                return false
            }
            return detail.contains("persistent compression state")
        }
        XCTAssertTrue(completed)
        completed = await waitUntil { session.connectionState == .disconnected }
        XCTAssertTrue(completed, "Overflow must terminate instead of returning RFB credit")
    }

    @MainActor
    func testSessionPublishesAppleLoginPromptFromDisplayInfo2() async throws {
        let connection = SuccessfulRFBConnection(name: "apple-login")
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            promptForLoginPasswordAtLoginWindow: true,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { _, _ in connection }
        let session = VNCSession(configuration: configuration)

        try await session.connect(credentials: VNCCredentials(
            host: "apple.test",
            port: 5900,
            password: "secret"))
        let connected = await waitUntil {
            session.connectionState.isConnected
        }
        XCTAssertTrue(connected)

        await connection.enqueueServerBytes(
            Self.appleLoginFramebufferUpdate(screenFlags: 0x10))
        let prompted = await waitUntil {
            session.loginPasswordPromptPending
        }
        XCTAssertTrue(prompted)
        XCTAssertTrue(session.consumeLoginPasswordPromptRequest())
        XCTAssertFalse(session.consumeLoginPasswordPromptRequest())
        session.disconnect()
    }

    @MainActor
    func testVisionReplaysFrameThatPrecedesAppleMetadata() async throws {
        let connection = SuccessfulRFBConnection(name: "apple-vision-race")
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            promptForLoginPasswordAtLoginWindow: true,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { _, _ in connection }
        let session = VNCSession(configuration: configuration)
        session.appleLoginVisionAnalysisOverrideForTesting = {
            AppleLoginTextAnalysis(
                isLoginScreen: true,
                recognizedLineCount: 1,
                evidence: "test login")
        }

        try await session.connect(credentials: VNCCredentials(
            host: "apple.test",
            port: 5900,
            password: "secret"))
        let connected = await waitUntil {
            session.connectionState.isConnected
        }
        XCTAssertTrue(connected)

        session.considerAppleLoginVisionImageForTesting(Self.visionTestImage())
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(session.loginPasswordPromptPending)

        await connection.enqueueServerBytes(
            Self.appleDisplayInfoFramebufferUpdate([
                AppleDisplayInfo(
                    displayIndex: 1,
                    originX: 0,
                    originY: 0,
                    width: 1024,
                    height: 768,
                    flags: 0),
            ]))

        let prompted = await waitUntil {
            session.loginPasswordPromptPending
        }
        XCTAssertTrue(prompted)
        session.disconnect()
    }

    @MainActor
    func testVisionStopsAfterInitialAttemptsAreExhausted() async throws {
        let connection = SuccessfulRFBConnection(name: "apple-vision-bounded")
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            promptForLoginPasswordAtLoginWindow: true,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { _, _ in connection }
        let session = VNCSession(configuration: configuration)
        let analysis = LockedLoginVisionAnalysis()
        session.appleLoginVisionAnalysisOverrideForTesting = {
            analysis.analyze()
        }

        try await session.connect(credentials: VNCCredentials(
            host: "apple.test",
            port: 5900,
            password: "secret"))
        let connected = await waitUntil {
            session.connectionState.isConnected
        }
        XCTAssertTrue(connected)
        await connection.enqueueServerBytes(
            Self.appleDisplayInfoFramebufferUpdate([
                AppleDisplayInfo(
                    displayIndex: 1,
                    originX: 0,
                    originY: 0,
                    width: 1024,
                    height: 768,
                    flags: 0),
            ]))

        let image = Self.visionTestImage()
        session.considerAppleLoginVisionImageForTesting(image)
        let exhausted = await waitUntil(timeout: .seconds(3)) {
            analysis.count == 3
        }
        XCTAssertTrue(exhausted)
        XCTAssertFalse(session.loginPasswordPromptPending)

        analysis.setDetected(true)
        session.considerAppleLoginVisionImageForTesting(
            image,
            source: "frame after bounded scan")
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(session.loginPasswordPromptPending)
        XCTAssertEqual(
            analysis.count,
            3,
            "Vision must not continue scanning newer frames indefinitely")
        session.disconnect()
    }

    /// Connects to a scripted Mac whose screen the visual check has looked
    /// at three times without finding a lock screen.
    @MainActor
    private func sessionPastTheFirstLook(
        name: String,
        analysis: LockedLoginVisionAnalysis
    ) async throws -> (VNCSession, SuccessfulRFBConnection) {
        let connection = SuccessfulRFBConnection(name: name)
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            promptForLoginPasswordAtLoginWindow: true,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { _, _ in connection }
        let session = VNCSession(configuration: configuration)
        session.appleLoginVisionAnalysisOverrideForTesting = {
            analysis.analyze()
        }
        try await session.connect(credentials: VNCCredentials(
            host: "apple.test",
            port: 5900,
            password: "secret"))
        let connected = await waitUntil {
            session.connectionState.isConnected
        }
        XCTAssertTrue(connected)
        await connection.enqueueServerBytes(
            Self.appleDisplayInfoFramebufferUpdate([
                AppleDisplayInfo(
                    displayIndex: 1,
                    originX: 0,
                    originY: 0,
                    width: 1024,
                    height: 768,
                    flags: 0),
            ]))
        session.considerAppleLoginVisionImageForTesting(Self.visionTestImage())
        let exhausted = await waitUntil(timeout: .seconds(3)) {
            analysis.count == 3
        }
        XCTAssertTrue(exhausted)
        XCTAssertFalse(session.loginPasswordPromptPending)
        return (session, connection)
    }

    /// A screen saver shows no lock screen until something wakes it, and the
    /// first look may be over by then: the click that wakes it earns one
    /// more.
    @MainActor
    func testAClickAfterTheFirstLookLooksForTheLockScreenAgain() async throws {
        let analysis = LockedLoginVisionAnalysis()
        let (session, _) = try await sessionPastTheFirstLook(
            name: "apple-vision-wake", analysis: analysis)

        analysis.setDetected(true)
        session.sendPointerEvent(buttonMask: 1, x: 512, y: 384)
        session.sendPointerEvent(buttonMask: 0, x: 512, y: 384)
        let prompted = await waitUntil(timeout: .seconds(3)) {
            session.loginPasswordPromptPending
        }
        XCTAssertTrue(prompted)
        XCTAssertEqual(analysis.count, 4)
        session.disconnect()
    }

    /// The look that input earns comes once a connection.
    @MainActor
    func testOnlyTheFirstInputLooksAgain() async throws {
        let analysis = LockedLoginVisionAnalysis()
        let (session, _) = try await sessionPastTheFirstLook(
            name: "apple-vision-wake-once", analysis: analysis)

        session.sendPointerEvent(buttonMask: 1, x: 512, y: 384)
        session.sendPointerEvent(buttonMask: 0, x: 512, y: 384)
        let lookedAgain = await waitUntil(timeout: .seconds(4)) {
            analysis.count == 6
        }
        XCTAssertTrue(lookedAgain)

        analysis.setDetected(true)
        session.sendPointerEvent(buttonMask: 1, x: 512, y: 384)
        session.sendPointerEvent(buttonMask: 0, x: 512, y: 384)
        try? await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(analysis.count, 6)
        XCTAssertFalse(session.loginPasswordPromptPending)
        session.disconnect()
    }

    /// Moving the pointer doesn't wake a Mac from a viewer, so it doesn't
    /// spend the look a click or a key press would earn.
    @MainActor
    func testMovingThePointerDoesNotLookAgain() async throws {
        let analysis = LockedLoginVisionAnalysis()
        let (session, _) = try await sessionPastTheFirstLook(
            name: "apple-vision-move", analysis: analysis)

        session.sendPointerEvent(buttonMask: 0, x: 500, y: 380)
        session.sendPointerEvent(buttonMask: 0, x: 520, y: 390)
        try? await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(analysis.count, 3)

        analysis.setDetected(true)
        session.sendKeyEvent(downFlag: true, key: 0xFFE1)
        session.sendKeyEvent(downFlag: false, key: 0xFFE1)
        let prompted = await waitUntil(timeout: .seconds(3)) {
            session.loginPasswordPromptPending
        }
        XCTAssertTrue(prompted)
        session.disconnect()
    }

    /// Someone who wakes the lock screen and starts typing their password
    /// isn't interrupted with an offer to type it.
    @MainActor
    func testKeysTypedAfterTheWakingInputAreLeftAlone() async throws {
        let analysis = LockedLoginVisionAnalysis()
        let (session, _) = try await sessionPastTheFirstLook(
            name: "apple-vision-wake-typing", analysis: analysis)

        analysis.setDetected(true)
        session.sendKeyEvent(downFlag: true, key: 0x20)
        session.sendKeyEvent(downFlag: false, key: 0x20)
        session.sendKeyEvent(downFlag: true, key: 0x61)
        session.sendKeyEvent(downFlag: false, key: 0x61)
        let lookedAgain = await waitUntil(timeout: .seconds(3)) {
            analysis.count == 4
        }
        XCTAssertTrue(lookedAgain)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(session.loginPasswordPromptPending)
        session.disconnect()
    }

    @MainActor
    func testVisionPromptsAgainAfterExplicitDisconnectAndReconnect() async throws {
        let recorder = SuccessfulProviderRecorder()
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            promptForLoginPasswordAtLoginWindow: true,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { host, port in
            recorder.makeConnection(host: host, port: port)
        }
        let session = VNCSession(configuration: configuration)
        session.appleLoginVisionAnalysisOverrideForTesting = {
            AppleLoginTextAnalysis(
                isLoginScreen: true,
                recognizedLineCount: 1,
                evidence: "test login")
        }
        let credentials = VNCCredentials(
            host: "apple.test",
            port: 5900,
            password: "secret")

        try await session.connect(credentials: credentials)
        var connected = await waitUntil {
            recorder.createdConnections.count == 1
                && session.connectionState.isConnected
        }
        XCTAssertTrue(connected)
        let firstConnection = try XCTUnwrap(
            recorder.createdConnections.first)
        await firstConnection.enqueueServerBytes(
            Self.appleDisplayInfoFramebufferUpdate([
                AppleDisplayInfo(
                    displayIndex: 1,
                    originX: 0,
                    originY: 0,
                    width: 1024,
                    height: 768,
                    flags: 0),
            ]))
        session.considerAppleLoginVisionImageForTesting(Self.visionTestImage())
        var prompted = await waitUntil {
            session.loginPasswordPromptPending
        }
        XCTAssertTrue(prompted)
        XCTAssertTrue(session.consumeLoginPasswordPromptRequest())
        session.sendLoginPassword()

        session.disconnect()
        XCTAssertEqual(session.connectionState, .disconnected)

        try await session.connect(credentials: credentials)
        connected = await waitUntil {
            recorder.createdConnections.count == 2
                && session.connectionState.isConnected
        }
        XCTAssertTrue(connected)
        let secondConnection = try XCTUnwrap(
            recorder.createdConnections.last)
        await secondConnection.enqueueServerBytes(
            Self.appleDisplayInfoFramebufferUpdate([
                AppleDisplayInfo(
                    displayIndex: 1,
                    originX: 0,
                    originY: 0,
                    width: 1024,
                    height: 768,
                    flags: 0),
            ]))
        session.considerAppleLoginVisionImageForTesting(
            Self.visionTestImage(),
            source: "second connection")

        prompted = await waitUntil(timeout: .seconds(2)) {
            session.loginPasswordPromptPending
        }
        XCTAssertTrue(
            prompted,
            "A previous connection's delivery debounce must not suppress "
                + "the next connection's login prompt")
        session.disconnect()
    }

    /// Type Password types the saved password where the focus is, and
    /// nothing else: no click, nothing selected or deleted, no Return.
    @MainActor
    func testTypingTheSavedPasswordSendsItsKeysAndNothingElse() async throws {
        let recorder = SuccessfulProviderRecorder()
        var configuration = VNCConfiguration()
        configuration.transportProvider = { host, port in
            recorder.makeConnection(host: host, port: port)
        }
        let session = VNCSession(configuration: configuration)
        try await session.connect(credentials: VNCCredentials(
            host: "typing.test", port: 5900, password: "Pw1é"))
        let connected = await waitUntil {
            recorder.createdConnections.count == 1 && session.connectionState.isConnected
        }
        XCTAssertTrue(connected)
        let connection = try XCTUnwrap(recorder.createdConnections.first)
        // Whatever the session sends on its own once connected goes first.
        try? await Task.sleep(for: .milliseconds(300))
        await connection.markSent()

        session.typeSavedPassword()

        var keys: [(down: Bool, keysym: UInt32)] = []
        var others: [UInt8] = []
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            (keys, others) = Self.inputMessages(in: await connection.sentSinceMark())
            if keys.filter({ $0.down }).count >= 4 { break }
            try? await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        // A little longer, for anything that would come after the password.
        try? await Task.sleep(for: .milliseconds(200))
        (keys, others) = Self.inputMessages(in: await connection.sentSinceMark())

        XCTAssertEqual(keys.filter { $0.down }.map { $0.keysym }, [0x50, 0x77, 0x31, 0xE9])
        XCTAssertFalse(keys.contains { $0.keysym == KeyboardInputHandler.keysymReturn })
        XCTAssertFalse(keys.contains { $0.keysym == KeyboardInputHandler.keysymBackspace })
        // Every modifier is let go and none is pressed.
        XCTAssertFalse(keys.contains { $0.down && $0.keysym >= 0xFFE1 && $0.keysym <= 0xFFEE })
        XCTAssertEqual(others.filter { $0 == 5 }, [], "a click was sent")
        session.disconnect()
    }

    /// Key events and the types of other messages in what a client sent,
    /// for a stream of input and framebuffer requests.
    private static func inputMessages(
        in data: Data
    ) -> (keys: [(down: Bool, keysym: UInt32)], others: [UInt8]) {
        var keys: [(down: Bool, keysym: UInt32)] = []
        var others: [UInt8] = []
        var index = data.startIndex
        while index < data.endIndex {
            let type = data[index]
            let length: Int
            switch type {
            case 3: length = 10 // FramebufferUpdateRequest
            case 4: length = 8  // KeyEvent
            case 5: length = 6  // PointerEvent
            default:
                others.append(type)
                return (keys, others)
            }
            guard index + length <= data.endIndex else { break }
            if type == 4 {
                let keysym = data[(index + 4)..<(index + 8)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                keys.append((data[index + 1] != 0, keysym))
            } else {
                others.append(type)
            }
            index += length
        }
        return (keys, others)
    }

    @MainActor
    func testSessionTracksCurtainStateFromDisplayInfo2() async throws {
        let connection = SuccessfulRFBConnection(name: "apple-curtain")
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { _, _ in connection }
        let session = VNCSession(configuration: configuration)

        try await session.connect(credentials: VNCCredentials(
            host: "apple.test",
            port: 5900,
            password: "secret"))
        let connected = await waitUntil {
            session.connectionState.isConnected
        }
        XCTAssertTrue(connected)

        // Curtain is never offered until the server says so.
        XCTAssertFalse(session.supportsCurtainMode)
        session.setCurtainMode(true, message: "ignored")

        // Offered, and the session is still drawn on the remote console.
        await connection.enqueueServerBytes(
            Self.appleLoginFramebufferUpdate(screenFlags: 0x02 | 0x04))
        let offered = await waitUntil { session.supportsCurtainMode }
        XCTAssertTrue(offered)
        XCTAssertFalse(session.isCurtained)

        // The server reports the session has left the console.
        await connection.enqueueServerBytes(
            Self.appleLoginFramebufferUpdate(screenFlags: 0x02))
        let curtained = await waitUntil { session.isCurtained }
        XCTAssertTrue(curtained)
        XCTAssertFalse(session.curtainChangeFailed)

        session.disconnect()
        XCTAssertFalse(session.supportsCurtainMode)
        XCTAssertFalse(session.isCurtained)
    }

    @MainActor
    func testReconnectAppliesConfigurationAndRetainsActiveCredentials() async throws {
        let recorder = SuccessfulProviderRecorder()
        var configuration = VNCConfiguration(
            videoQualityMode: .fullQuality,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { host, port in
            recorder.makeConnection(host: host, port: port)
        }

        let session = VNCSession(configuration: configuration)
        try await session.connect(credentials: VNCCredentials(
            host: "vnc.internal",
            port: 5901,
            password: "secret"))
        let initiallyConnected = await waitUntil {
            session.connectionState.isConnected
        }
        XCTAssertTrue(initiallyConnected)

        // Model the negotiated state left by the High Performance transport
        // that the HUD is replacing with Standard mode.
        session.isHighPerformanceMode = true

        var replacement = session.configuration
        replacement.videoQualityMode = .standard
        XCTAssertTrue(session.reconnect(with: replacement))
        XCTAssertFalse(session.reconnect(with: replacement))

        let reconnected = await waitUntil {
            recorder.recorded.count == 2 && session.connectionState.isConnected
        }
        XCTAssertTrue(reconnected)
        XCTAssertEqual(session.configuration.videoQualityMode, .standard)
        XCTAssertFalse(session.isHighPerformanceMode)
        XCTAssertEqual(recorder.recorded.map(\.host), ["vnc.internal", "vnc.internal"])
        XCTAssertEqual(recorder.recorded.map(\.port), [5901, 5901])

        session.disconnect()
    }

    @MainActor
    func testHighPerformanceCanFallBackAgainAfterAnAcceptedReconnect() async throws {
        let recorder = SuccessfulProviderRecorder()
        let configuration = VNCConfiguration(
            videoQualityMode: .adaptive,
            reconnectionPolicy: VNCReconnectionPolicy(isEnabled: false),
            transportProvider: { recorder.makeConnection(host: $0, port: $1) },
            datagramProvider: { _, _, _ in throw VNCProtocolError.ioError("UDP unavailable") })
        let session = VNCSession(configuration: configuration)
        defer { session.disconnect() }
        try await session.connect(credentials: VNCCredentials(
            host: "video.test", port: 5900, password: ""))

        // AVC message 1 offers a UDP port. Opening it fails on both attempts.
        var message = Data(repeating: 0, count: 36)
        message[1] = 1 // version
        message[3] = 1 // message type
        message[14] = 0x17 // video port 5900
        message[15] = 0x0c
        var offer = Data([0, 0, 0, 1])
        offer.append(Self.rectangleHeader(
            x: 0, y: 0, width: 0, height: 0, encoding: Encoding.appleH264.rawValue))
        offer.append(contentsOf: Self.bigEndianBytes(UInt16(message.count)))
        offer.append(message)

        func expectFallback(onConnection number: Int) async throws {
            let connected = await waitUntil {
                recorder.recorded.count == number && session.connectionState.isConnected
            }
            XCTAssertTrue(connected)
            XCTAssertEqual(session.configuration.videoQualityMode, .adaptive)
            XCTAssertNil(session.highPerformanceFallbackReason)
            let connection = try XCTUnwrap(recorder.createdConnections.last)
            await connection.enqueueServerBytes(offer)
            let recovered = await waitUntil {
                recorder.recorded.count == number + 1 && session.connectionState.isConnected
            }
            XCTAssertTrue(recovered)
            XCTAssertEqual(session.configuration.videoQualityMode, .standard)
            XCTAssertNotNil(session.highPerformanceFallbackReason)
        }

        try await expectFallback(onConnection: 1)
        XCTAssertTrue(session.reconnect(with: configuration))
        try await expectFallback(onConnection: 3)
    }

    @MainActor
    func testReconnectWaitsForReplacementInitialFramebufferCoverage() async throws {
        let width: UInt16 = 16
        let height: UInt16 = 8
        let recorder = SuccessfulProviderRecorder(
            width: width,
            height: height,
            recordsFramebufferUpdateRequests: true)
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            targetFrameRate: 1,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { host, port in
            recorder.makeConnection(host: host, port: port)
        }

        let session = VNCSession(configuration: configuration)
        try await session.connect(credentials: VNCCredentials(
            host: "frame-generation.test",
            port: 5900,
            password: ""))
        var completed = await waitUntil {
            session.connectionState.isConnected
        }
        XCTAssertTrue(completed)
        let firstConnection = try XCTUnwrap(
            recorder.createdConnections.first)

        var requestCount = await firstConnection
            .framebufferUpdateRequestCount()
        await firstConnection.enqueueServerBytes(
            Self.dctQuantizationFramebufferUpdate())
        completed = await waitForFramebufferRequest(
            after: requestCount,
            on: firstConnection)
        XCTAssertTrue(completed)
        XCTAssertNil(session.currentImage)

        requestCount = await firstConnection.framebufferUpdateRequestCount()
        await firstConnection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0,
            width: width, height: height,
            byte: 0x33))
        completed = await waitForFramebufferRequest(
            after: requestCount,
            on: firstConnection)
        XCTAssertTrue(completed)
        completed = await waitUntil { session.currentImage != nil }
        XCTAssertTrue(completed)
        let firstImage = try XCTUnwrap(session.currentImage)

        // Leave a cadence-delayed snapshot owned by the first connection.
        // It must be cancelled or generation-rejected after the reconnect.
        requestCount = await firstConnection.framebufferUpdateRequestCount()
        await firstConnection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0,
            width: width, height: height,
            byte: 0x44))
        completed = await waitForFramebufferRequest(
            after: requestCount,
            on: firstConnection)
        XCTAssertTrue(completed)

        XCTAssertTrue(session.reconnect(with: session.configuration))
        completed = await waitUntil {
            recorder.createdConnections.count == 2
                && session.connectionState.isConnected
        }
        XCTAssertTrue(completed)
        let secondConnection = try XCTUnwrap(
            recorder.createdConnections.last)
        XCTAssertTrue(session.currentImage === firstImage)

        // A replacement renderer exists after ServerInit, but no pixels from
        // its generation do. Neither explicit reconciliation nor the
        // suspension edge may snapshot its zero-filled framebuffer.
        session.reconcileDisplayPresentation()
        session.suspendsDisplayPresentation = true
        session.suspendsDisplayPresentation = false
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(session.currentImage === firstImage)

        requestCount = await secondConnection.framebufferUpdateRequestCount()
        await secondConnection.enqueueServerBytes(
            Self.dctQuantizationFramebufferUpdate())
        completed = await waitForFramebufferRequest(
            after: requestCount,
            on: secondConnection)
        XCTAssertTrue(completed)

        // Half of the replacement base must neither satisfy the fresh gate nor
        // let the old connection's delayed snapshot publish the new buffer.
        requestCount = await secondConnection.framebufferUpdateRequestCount()
        await secondConnection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0,
            width: width / 2, height: height,
            byte: 0x66))
        completed = await waitForFramebufferRequest(
            after: requestCount,
            on: secondConnection)
        XCTAssertTrue(completed)
        session.reconcileDisplayPresentation()
        session.suspendsDisplayPresentation = true
        session.suspendsDisplayPresentation = false
        try? await Task.sleep(for: .milliseconds(1_100))
        XCTAssertTrue(session.currentImage === firstImage)

        requestCount = await secondConnection.framebufferUpdateRequestCount()
        await secondConnection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: width / 2, y: 0,
            width: width / 2, height: height,
            byte: 0x77))
        completed = await waitForFramebufferRequest(
            after: requestCount,
            on: secondConnection)
        XCTAssertTrue(completed)
        completed = await waitUntil {
            guard let image = session.currentImage else { return false }
            return image !== firstImage
        }
        XCTAssertTrue(completed)

        session.disconnect()
    }

    private static func appleLoginFramebufferUpdate(
        screenFlags: UInt32
    ) -> Data {
        var payload = Data(repeating: 0, count: 20)
        payload[0] = 0
        payload[1] = 18
        payload[2] = 0
        payload[3] = 5
        payload[16] = UInt8((screenFlags >> 24) & 0xff)
        payload[17] = UInt8((screenFlags >> 16) & 0xff)
        payload[18] = UInt8((screenFlags >> 8) & 0xff)
        payload[19] = UInt8(screenFlags & 0xff)

        var update = Data([0, 0, 0, 1])
        update.append(contentsOf: [
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 4, 81,
        ])
        update.append(payload)
        return update
    }

    private static func appleDisplayInfoFramebufferUpdate(
        _ displays: [AppleDisplayInfo]
    ) -> Data {
        var update = Data([
            0, 0,
            UInt8((displays.count >> 8) & 0xff),
            UInt8(displays.count & 0xff),
        ])
        for display in displays {
            update.append(rectangleHeader(
                x: 0, y: 0, width: 0, height: 0,
                encoding: Encoding.serverDisplayInfo.rawValue))
            for value in [
                display.displayIndex,
                UInt32(bitPattern: display.originX),
                UInt32(bitPattern: display.originY),
                display.width,
                display.height,
                display.flags,
            ] {
                update.append(contentsOf: bigEndianBytes(value))
            }
        }
        return update
    }

    private static func cursorFramebufferUpdate() -> Data {
        var update = Data([0, 0, 0, 1])
        update.append(rectangleHeader(
            x: 0, y: 0, width: 1, height: 1,
            encoding: Encoding.cursor.rawValue))
        update.append(contentsOf: [0x00, 0x00, 0xff, 0xff, 0x80])
        return update
    }

    private static func dctQuantizationFramebufferUpdate() -> Data {
        var update = Data([0, 0, 0, 1])
        update.append(rectangleHeader(
            x: 0, y: 0, width: 0, height: 0,
            encoding: Encoding.appleMultiVariantScreenshare.rawValue))
        update.append(contentsOf: [0, 0, 0, 129, 2])
        update.append(Data(repeating: 0, count: 128))
        return update
    }

    private static func desktopSizeFramebufferUpdate(
        width: UInt16,
        height: UInt16
    ) -> Data {
        var update = Data([0, 0, 0, 1])
        update.append(rectangleHeader(
            x: 0, y: 0, width: width, height: height,
            encoding: Encoding.desktopSize.rawValue))
        return update
    }

    private static func rawFramebufferUpdate(
        x: UInt16,
        y: UInt16,
        width: UInt16,
        height: UInt16,
        byte: UInt8
    ) -> Data {
        var update = Data([0, 0, 0, 1])
        update.append(rectangleHeader(
            x: x, y: y, width: width, height: height,
            encoding: Encoding.raw.rawValue))
        update.append(Data(
            repeating: byte,
            count: Int(width) * Int(height) * 4))
        return update
    }

    private static func emptyZlibFramebufferUpdate(
        rectangleCount: UInt16
    ) -> Data {
        var update = Data([0, 0])
        update.append(contentsOf: bigEndianBytes(rectangleCount))
        for _ in 0..<rectangleCount {
            update.append(rectangleHeader(
                x: 0, y: 0, width: 1, height: 1,
                encoding: Encoding.zlib.rawValue))
            // A zero compressed-length is sufficient for transport framing;
            // no inflater sees it because geometry is deliberately absent.
            update.append(contentsOf: [0, 0, 0, 0])
        }
        return update
    }

    private static func rectangleHeader(
        x: UInt16,
        y: UInt16,
        width: UInt16,
        height: UInt16,
        encoding: Int32
    ) -> Data {
        let rawEncoding = UInt32(bitPattern: encoding)
        return Data([
            UInt8(x >> 8), UInt8(x & 0xff),
            UInt8(y >> 8), UInt8(y & 0xff),
            UInt8(width >> 8), UInt8(width & 0xff),
            UInt8(height >> 8), UInt8(height & 0xff),
            UInt8((rawEncoding >> 24) & 0xff),
            UInt8((rawEncoding >> 16) & 0xff),
            UInt8((rawEncoding >> 8) & 0xff),
            UInt8(rawEncoding & 0xff),
        ])
    }

    private static func bigEndianBytes<T: FixedWidthInteger>(
        _ value: T
    ) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }

    private static func visionTestImage() -> CGImage {
        let bytes = Data([0, 0, 0, 0])
        let provider = CGDataProvider(data: bytes as CFData)!
        return CGImage(
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent)!
    }

    @MainActor
    func testReconnectRejectsIdleSessionWithoutChangingConfiguration() {
        let session = VNCSession(configuration: VNCConfiguration(
            videoQualityMode: .standard))
        var replacement = session.configuration
        replacement.videoQualityMode = .fullQuality

        XCTAssertFalse(session.reconnect(with: replacement))
        XCTAssertEqual(session.configuration.videoQualityMode, .standard)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @MainActor
    private func waitForFramebufferRequest(
        after previousCount: Int,
        on connection: SuccessfulRFBConnection,
        timeout: Duration = .seconds(2)
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await connection.framebufferUpdateRequestCount()
                > previousCount {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await connection.framebufferUpdateRequestCount()
            > previousCount
    }
}

// MARK: - Showing the framebuffer on the session's own layer

extension VNCConfigurationTransportTests {

    /// Red, green and blue of every pixel of a picture, row by row.
    private func colours(of image: CGImage) -> [[UInt8]] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(
            data: &bytes, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return stride(from: 0, to: bytes.count, by: 4).map {
            [bytes[$0], bytes[$0 + 1], bytes[$0 + 2]]
        }
    }

    /// The grey every pixel of the picture on screen has, or nil when there
    /// is no picture or its pixels differ.
    @MainActor
    private func greyOnScreen(_ session: VNCSession) -> UInt8? {
        guard let image = session.snapshotImage() else { return nil }
        let all = colours(of: image)
        guard let first = all.first, first[0] == first[1], first[1] == first[2],
              all.allSatisfy({ $0 == first }) else { return nil }
        return first[0]
    }

    @MainActor
    private func makeLayerSession(
        _ connection: SuccessfulRFBConnection
    ) -> VNCSession {
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            framebufferPresentation: .layer,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { _, _ in connection }
        return VNCSession(configuration: configuration)
    }

    @MainActor
    func testALayerSessionShowsTheFramebufferOnItsOwnLayerAndPublishesNoImage() async throws {
        let connection = SuccessfulRFBConnection(
            name: "layer", width: 16, height: 8,
            recordsFramebufferUpdateRequests: true)
        let session = makeLayerSession(connection)
        let presenter = session.framebufferPresenter
        XCTAssertFalse(presenter.hasContents)
        XCTAssertNil(session.snapshotImage())

        try await session.connect(credentials: VNCCredentials(
            host: "layer.test", port: 5900, password: ""))
        var completed = await waitUntil { session.connectionState.isConnected }
        XCTAssertTrue(completed)
        XCTAssertFalse(presenter.hasContents, "nothing is shown before pixels arrive")

        await connection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0, width: 16, height: 8, byte: 0x5a))
        completed = await waitUntil { presenter.hasContents }
        XCTAssertTrue(completed)

        XCTAssertNotNil(presenter.layer.contents)
        XCTAssertEqual(presenter.presentedPixelSize, CGSize(width: 16, height: 8))
        XCTAssertEqual(presenter.presentedFrameCount, 1)
        XCTAssertEqual(greyOnScreen(session), 0x5a)
        // The whole point: no copy of the framebuffer is published per frame.
        XCTAssertNil(session.currentImage)

        // One changed pixel arrives where it changed, and nothing else moves.
        await connection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 3, y: 2, width: 1, height: 1, byte: 0xc8))
        completed = await waitUntil { presenter.presentedFrameCount == 2 }
        XCTAssertTrue(completed)
        let image = try XCTUnwrap(session.snapshotImage())
        XCTAssertEqual(image.width, 16)
        XCTAssertEqual(image.height, 8)
        let all = colours(of: image)
        for (index, colour) in all.enumerated() {
            let expected: UInt8 = index == 2 * 16 + 3 ? 0xc8 : 0x5a
            XCTAssertEqual(colour, [expected, expected, expected], "pixel \(index)")
        }

        session.disconnect()
        XCTAssertFalse(presenter.hasContents, "a closed connection leaves no picture behind")
        XCTAssertNil(presenter.layer.contents)
        XCTAssertNil(session.snapshotImage())
    }

    @MainActor
    func testALayerSessionHoldsItsPictureWhileSuspendedAndCatchesUpAfter() async throws {
        let connection = SuccessfulRFBConnection(
            name: "suspended", width: 16, height: 8,
            recordsFramebufferUpdateRequests: true)
        let session = makeLayerSession(connection)
        let presenter = session.framebufferPresenter
        try await session.connect(credentials: VNCCredentials(
            host: "suspended.test", port: 5900, password: ""))
        var completed = await waitUntil { session.connectionState.isConnected }
        XCTAssertTrue(completed)
        await connection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0, width: 16, height: 8, byte: 0x11))
        completed = await waitUntil { presenter.presentedFrameCount == 1 }
        XCTAssertTrue(completed)

        // As when the device locks: the screen may not change.
        session.suspendsDisplayPresentation = true
        var requestCount = await connection.framebufferUpdateRequestCount()
        await connection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0, width: 16, height: 8, byte: 0x22))
        completed = await waitForFramebufferRequest(after: requestCount, on: connection)
        XCTAssertTrue(completed)
        requestCount = await connection.framebufferUpdateRequestCount()
        await connection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0, width: 16, height: 8, byte: 0x33))
        completed = await waitForFramebufferRequest(after: requestCount, on: connection)
        XCTAssertTrue(completed)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(presenter.presentedFrameCount, 1)
        XCTAssertEqual(greyOnScreen(session), 0x11)

        // Lifting it shows the framebuffer as it is by then, once.
        session.suspendsDisplayPresentation = false
        completed = await waitUntil { presenter.presentedFrameCount == 2 }
        XCTAssertTrue(completed)
        XCTAssertEqual(greyOnScreen(session), 0x33)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(presenter.presentedFrameCount, 2)

        // And asking again when nothing is held back shows it again, which
        // is what a session started behind a locked screen relies on.
        session.reconcileDisplayPresentation()
        completed = await waitUntil { presenter.presentedFrameCount == 3 }
        XCTAssertTrue(completed)
        XCTAssertEqual(greyOnScreen(session), 0x33)

        session.disconnect()
    }

    @MainActor
    func testALayerSessionKeepsItsPictureUntilAReconnectHasAWholeNewOne() async throws {
        let recorder = SuccessfulProviderRecorder(
            width: 16, height: 8, recordsFramebufferUpdateRequests: true)
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            framebufferPresentation: .layer,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { host, port in
            recorder.makeConnection(host: host, port: port)
        }
        let session = VNCSession(configuration: configuration)
        let presenter = session.framebufferPresenter
        try await session.connect(credentials: VNCCredentials(
            host: "again.test", port: 5900, password: ""))
        var completed = await waitUntil { session.connectionState.isConnected }
        XCTAssertTrue(completed)
        let first = try XCTUnwrap(recorder.createdConnections.first)
        await first.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0, width: 16, height: 8, byte: 0x44))
        completed = await waitUntil { presenter.presentedFrameCount == 1 }
        XCTAssertTrue(completed)

        XCTAssertTrue(session.reconnect(with: session.configuration))
        completed = await waitUntil {
            recorder.createdConnections.count == 2
                && session.connectionState.isConnected
        }
        XCTAssertTrue(completed)
        let second = try XCTUnwrap(recorder.createdConnections.last)
        // The new connection's framebuffer is empty. The old picture stays.
        session.reconcileDisplayPresentation()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(presenter.presentedFrameCount, 1)
        XCTAssertEqual(greyOnScreen(session), 0x44)

        await second.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0, width: 16, height: 8, byte: 0x55))
        completed = await waitUntil { presenter.presentedFrameCount == 2 }
        XCTAssertTrue(completed)
        XCTAssertEqual(greyOnScreen(session), 0x55)

        session.disconnect()
    }

    /// The layer holds the selected display only. When the server says where
    /// its displays are, a screen that is not changing still has to come
    /// down to the one that was chosen.
    @MainActor
    func testALayerSessionShowsTheChosenDisplayAsSoonAsItLearnsWhereItIs() async throws {
        let connection = SuccessfulRFBConnection(
            name: "displays", width: 32, height: 8,
            recordsFramebufferUpdateRequests: true)
        let session = makeLayerSession(connection)
        let presenter = session.framebufferPresenter
        try await session.connect(credentials: VNCCredentials(
            host: "displays.test", port: 5900, password: ""))
        var completed = await waitUntil { session.connectionState.isConnected }
        XCTAssertTrue(completed)

        // Two displays side by side, one framebuffer, and no layout yet.
        await connection.enqueueServerBytes(
            Self.rawFramebufferUpdate(x: 0, y: 0, width: 16, height: 8, byte: 0x30)
                + Self.rawFramebufferUpdate(x: 16, y: 0, width: 16, height: 8, byte: 0x90))
        completed = await waitUntil {
            guard let image = session.snapshotImage() else { return false }
            let all = self.colours(of: image)
            return image.width == 32 && all.first == [0x30, 0x30, 0x30]
                && all.last == [0x90, 0x90, 0x90]
        }
        XCTAssertTrue(completed)
        XCTAssertEqual(presenter.presentedPixelSize, CGSize(width: 32, height: 8))

        // The layout arrives, and no pixel with it.
        await connection.enqueueServerBytes(Self.appleDisplayInfoFramebufferUpdate([
            AppleDisplayInfo(
                displayIndex: 0, originX: 0, originY: 0,
                width: 16, height: 8, flags: 0),
            AppleDisplayInfo(
                displayIndex: 1, originX: 16, originY: 0,
                width: 16, height: 8, flags: 0),
        ]))
        completed = await waitUntil {
            presenter.presentedPixelSize == CGSize(width: 16, height: 8)
        }
        XCTAssertTrue(completed, "the screen kept both displays")
        XCTAssertEqual(greyOnScreen(session), 0x30)

        session.disconnect()
    }

    @MainActor
    func testVideoUsesTheNewDesktopSizeWhileTheStandardLayerHoldsTheOldPicture() async throws {
        let first = SuccessfulRFBConnection(name: "Standard", width: 32, height: 8)
        let second = SuccessfulRFBConnection(name: "Video", width: 16, height: 8)
        let session = makeLayerSession(first)
        defer { session.disconnect() }
        try await session.connect(credentials: VNCCredentials(
            host: "shape.test", port: 5900, password: ""))
        await first.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0, width: 32, height: 8, byte: 0x40))
        let oldSize = CGSize(width: 32, height: 8)
        let shown = await waitUntil { session.framebufferPresenter.presentedPixelSize == oldSize }
        XCTAssertTrue(shown)

        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0 else { return XCTFail("socketpair") }
        defer {
            close(fds[0])
            close(fds[1])
        }
        let media = fds[0]
        var video = session.configuration
        video.transportProvider = { _, _ in second }
        video.datagramProvider = { _, _, _ in dup(media) }
        video.videoQualityMode = .adaptive
        XCTAssertTrue(session.reconnect(with: video))
        let connected = await waitUntil {
            session.serverName == "Video" && session.connectionState.isConnected
        }
        XCTAssertTrue(connected)
        XCTAssertEqual(session.presentedFramebufferSize, oldSize)

        var offer = Data([0, 0, 0, 1])
        offer.append(Self.rectangleHeader(
            x: 0, y: 0, width: 0, height: 0, encoding: Encoding.mediaStreamOffer.rawValue))
        var payload = Data(repeating: 0, count: AppleMediaStreamOffer.wirePayloadSize)
        payload[3] = 1
        payload[14] = 0x17
        payload[15] = 0x0d
        offer.append(payload)
        await second.enqueueServerBytes(offer)
        let started = await waitUntil { session.isHighPerformanceMode }
        XCTAssertTrue(started)
        XCTAssertEqual(session.framebufferPresenter.presentedPixelSize, oldSize)
        XCTAssertEqual(session.presentedFramebufferSize, CGSize(width: 16, height: 8))
    }

    /// With a connection goes what was known of the displays. The picture
    /// of the one display that was chosen stays on the layer while the
    /// session reconnects, and has to stay in its own shape: laid out in
    /// the shape of all the displays it would be stretched for as long as
    /// the reconnect takes.
    @MainActor
    func testAPictureLeftByAConnectionKeepsItsShapeUntilAnotherReplacesIt() async throws {
        let recorder = SuccessfulProviderRecorder(
            width: 32, height: 8, recordsFramebufferUpdateRequests: true)
        var configuration = VNCConfiguration(
            videoQualityMode: .standard,
            framebufferPresentation: .layer,
            reconnectionPolicy: VNCReconnectionPolicy(
                isEnabled: false,
                maximumAttempts: 0))
        configuration.transportProvider = { host, port in
            recorder.makeConnection(host: host, port: port)
        }
        let session = VNCSession(configuration: configuration)
        let presenter = session.framebufferPresenter
        try await session.connect(credentials: VNCCredentials(
            host: "shape.test", port: 5900, password: ""))
        var completed = await waitUntil { session.connectionState.isConnected }
        XCTAssertTrue(completed)
        let first = try XCTUnwrap(recorder.createdConnections.first)

        // Two displays side by side, and the first of them chosen.
        await first.enqueueServerBytes(
            Self.rawFramebufferUpdate(x: 0, y: 0, width: 16, height: 8, byte: 0x30)
                + Self.rawFramebufferUpdate(x: 16, y: 0, width: 16, height: 8, byte: 0x90)
                + Self.appleDisplayInfoFramebufferUpdate([
                    AppleDisplayInfo(
                        displayIndex: 0, originX: 0, originY: 0,
                        width: 16, height: 8, flags: 0),
                    AppleDisplayInfo(
                        displayIndex: 1, originX: 16, originY: 0,
                        width: 16, height: 8, flags: 0),
                ]))
        completed = await waitUntil {
            presenter.presentedPixelSize == CGSize(width: 16, height: 8)
        }
        XCTAssertTrue(completed)
        XCTAssertEqual(session.presentedFramebufferSize, CGSize(width: 16, height: 8))

        XCTAssertTrue(session.reconnect(with: session.configuration))
        completed = await waitUntil {
            recorder.createdConnections.count == 2
                && session.connectionState.isConnected
        }
        XCTAssertTrue(completed)
        // The new connection has said nothing of its displays yet, and the
        // old picture is still what is shown.
        XCTAssertEqual(presenter.presentedPixelSize, CGSize(width: 16, height: 8))
        XCTAssertEqual(
            session.presentedFramebufferSize, CGSize(width: 16, height: 8),
            "The picture of one display was laid out in the shape of both")

        // Its first picture is of all it has, and is laid out as that.
        let second = try XCTUnwrap(recorder.createdConnections.last)
        await second.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0, width: 32, height: 8, byte: 0x55))
        completed = await waitUntil {
            presenter.presentedPixelSize == CGSize(width: 32, height: 8)
        }
        XCTAssertTrue(completed)
        XCTAssertEqual(session.presentedFramebufferSize, CGSize(width: 32, height: 8))

        session.disconnect()
    }

    /// Display information and an adaptive-codec base that covers the
    /// screen: what a Mac sends first, and what makes the session ask it to
    /// send updates as they happen.
    private static func appleBootstrapFramebufferUpdate(
        width: UInt16, height: UInt16
    ) -> Data {
        var displayInfo = Data(repeating: 0, count: 78)
        displayInfo[1] = 76
        displayInfo[21] = 1
        displayInfo[41] = 7
        displayInfo[54] = UInt8(height >> 8)
        displayInfo[55] = UInt8(height & 0xff)
        displayInfo[56] = UInt8(width >> 8)
        displayInfo[57] = UInt8(width & 0xff)
        var update = Data([0, 0, 0, 2])
        update.append(rectangleHeader(x: 0, y: 0, width: 0, height: 0, encoding: 1105))
        update.append(displayInfo)
        update.append(rectangleHeader(
            x: 0, y: 0, width: width, height: height,
            encoding: Encoding.appleMultiVariantScreenshare.rawValue))
        update.append(contentsOf: [0, 0, 0, 1, 0])
        return update
    }

    /// A Mac sends one change to the screen as a run of small updates. The
    /// framebuffer between two of them is a picture the Mac never showed:
    /// half one frame and half the next. The run is shown when it is over.
    @MainActor
    func testARunOfPushedUpdatesIsShownAsOnePicture() async throws {
        let width: UInt16 = 16
        let height: UInt16 = 8
        let connection = SuccessfulRFBConnection(
            name: "pushed", width: width, height: height,
            recordsFramebufferUpdateRequests: true,
            version: .apple)
        let session = makeLayerSession(connection)
        // A pause long enough that a busy machine cannot split the run, and
        // no other reason to show anything.
        session.framebufferPublishTimingForTesting = .init(
            minimumInterval: 1_000_000,
            quietGap: 200_000_000,
            maximumWait: 5_000_000_000)
        let presenter = session.framebufferPresenter
        try await session.connect(credentials: VNCCredentials(
            host: "pushed.test", port: 5900, password: ""))
        var completed = await waitUntil { session.connectionState.isConnected }
        XCTAssertTrue(completed)

        await connection.enqueueServerBytes(
            Self.appleBootstrapFramebufferUpdate(width: width, height: height))
        // Message 9 asks the Mac to send updates without being asked again.
        var subscribed = false
        for _ in 0..<300 where !subscribed {
            subscribed = await connection.sentMessageCount(ofType: 9) >= 1
            if !subscribed { try? await Task.sleep(for: .milliseconds(10)) }
        }
        XCTAssertTrue(subscribed, "the session never asked for pushed updates")

        // A whole first picture, pushed.
        await connection.enqueueServerBytes(Self.rawFramebufferUpdate(
            x: 0, y: 0, width: width, height: height, byte: 0x20))
        completed = await waitUntil(timeout: .seconds(5)) { self.greyOnScreen(session) == 0x20 }
        XCTAssertTrue(completed)
        let shownBefore = presenter.presentedFrameCount

        // The next frame, in eight pieces, one column pair at a time.
        var run = Data()
        for column in stride(from: UInt16(0), to: width, by: 2) {
            run.append(Self.rawFramebufferUpdate(
                x: column, y: 0, width: 2, height: height, byte: 0xe0))
        }
        await connection.enqueueServerBytes(run)

        // Until it is whole, the screen keeps the frame before it.
        var sawAMixedPicture = false
        completed = await waitUntil(timeout: .seconds(5)) {
            let grey = self.greyOnScreen(session)
            if grey == nil { sawAMixedPicture = true }
            return grey == 0xe0
        }
        XCTAssertTrue(completed)
        XCTAssertFalse(sawAMixedPicture, "part of one frame was shown over the frame before")
        XCTAssertEqual(
            presenter.presentedFrameCount, shownBefore + 1,
            "eight pieces of one frame are one picture")

        session.disconnect()
    }

    /// A busy Mac sends one frame straight after another, and no pause ever
    /// says that a frame is over. The order does: the pieces of a frame come
    /// from the top of the screen down, so the frame before is whole when a
    /// piece starts above the last.
    @MainActor
    func testARunIsShownWhenTheNextOneBeginsThoughNothingPauses() async throws {
        let width: UInt16 = 16
        let height: UInt16 = 8
        let connection = SuccessfulRFBConnection(
            name: "runs", width: width, height: height,
            recordsFramebufferUpdateRequests: true,
            version: .apple)
        let session = makeLayerSession(connection)
        // No pause is ever long enough, and nothing waits too long: only
        // the order of the pieces can show a picture.
        session.framebufferPublishTimingForTesting = .init(
            minimumInterval: 0,
            quietGap: 60_000_000_000,
            maximumWait: 60_000_000_000)
        let presenter = session.framebufferPresenter
        try await session.connect(credentials: VNCCredentials(
            host: "runs.test", port: 5900, password: ""))
        var completed = await waitUntil { session.connectionState.isConnected }
        XCTAssertTrue(completed)
        await connection.enqueueServerBytes(
            Self.appleBootstrapFramebufferUpdate(width: width, height: height))
        var subscribed = false
        for _ in 0..<300 where !subscribed {
            subscribed = await connection.sentMessageCount(ofType: 9) >= 1
            if !subscribed { try? await Task.sleep(for: .milliseconds(10)) }
        }
        XCTAssertTrue(subscribed, "the session never asked for pushed updates")

        /// One frame in two pieces, the upper half and then the lower.
        func frame(_ grey: UInt8) -> (upper: Data, lower: Data) {
            (Self.rawFramebufferUpdate(x: 0, y: 0, width: width, height: 4, byte: grey),
             Self.rawFramebufferUpdate(x: 0, y: 4, width: width, height: 4, byte: grey))
        }
        var sawAMixedPicture = false
        func shows(_ grey: UInt8) async -> Bool {
            await waitUntil(timeout: .seconds(5)) {
                guard presenter.hasContents else { return false }
                let shown = self.greyOnScreen(session)
                if shown == nil { sawAMixedPicture = true }
                return shown == grey
            }
        }

        // What the Mac sent before it began pushing is shown as it came.
        try? await Task.sleep(for: .milliseconds(150))
        let shownBefore = presenter.presentedFrameCount

        // The first frame is whole, and stays unseen: nothing has said so.
        let first = frame(0x20)
        await connection.enqueueServerBytes(first.upper + first.lower)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(presenter.presentedFrameCount, shownBefore)

        // The upper half of the second says so. It is not itself shown.
        let second = frame(0x60)
        await connection.enqueueServerBytes(second.upper)
        completed = await shows(0x20)
        XCTAssertTrue(completed)
        XCTAssertEqual(presenter.presentedFrameCount, shownBefore + 1)
        await connection.enqueueServerBytes(second.lower)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(presenter.presentedFrameCount, shownBefore + 1)
        XCTAssertEqual(greyOnScreen(session), 0x20)

        // And so on, a frame behind what has arrived and never between two.
        sawAMixedPicture = false
        let third = frame(0xa0)
        await connection.enqueueServerBytes(third.upper + third.lower)
        completed = await shows(0x60)
        XCTAssertTrue(completed)
        XCTAssertEqual(presenter.presentedFrameCount, shownBefore + 2)
        await connection.enqueueServerBytes(frame(0xe0).upper)
        completed = await shows(0xa0)
        XCTAssertTrue(completed)
        XCTAssertEqual(presenter.presentedFrameCount, shownBefore + 3)
        XCTAssertFalse(sawAMixedPicture, "part of one frame was shown over another")

        session.disconnect()
    }

    /// An ordinary server's update is a whole change, and waiting to see
    /// whether more follows would only make it late.
    @MainActor
    func testEachRequestedUpdateIsShownWithoutWaitingForAPause() async throws {
        let connection = SuccessfulRFBConnection(
            name: "requested", width: 16, height: 8,
            recordsFramebufferUpdateRequests: true)
        let session = makeLayerSession(connection)
        // A pause that would take ten seconds to wait out, and no limit on
        // how often a picture is shown, so that each update gets its own.
        session.framebufferPublishTimingForTesting = .init(
            minimumInterval: 0,
            quietGap: 10_000_000_000,
            maximumWait: 10_000_000_000)
        let presenter = session.framebufferPresenter
        try await session.connect(credentials: VNCCredentials(
            host: "requested.test", port: 5900, password: ""))
        var completed = await waitUntil { session.connectionState.isConnected }
        XCTAssertTrue(completed)

        var updates = Data()
        for grey in [UInt8(0x10), 0x60, 0xb0] {
            updates.append(Self.rawFramebufferUpdate(
                x: 0, y: 0, width: 16, height: 8, byte: grey))
        }
        await connection.enqueueServerBytes(updates)

        completed = await waitUntil { presenter.presentedFrameCount == 3 }
        XCTAssertTrue(completed, "shown \(presenter.presentedFrameCount) of 3")
        XCTAssertEqual(greyOnScreen(session), 0xb0)

        session.disconnect()
    }
}
