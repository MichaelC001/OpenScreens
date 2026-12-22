import XCTest
@testable import RFBProtocol
@testable import RFBTransport

/// A server that answers every request, whether or not anything has changed.
final class RepeatedUpdatesTests: XCTestCase {
    /// Answers each request for an update at once, and notes when it came.
    private final class EagerServer: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [UInt64] = []
        private var keys: [UInt64] = []
        private var changes: Bool

        init(changes: Bool) { self.changes = changes }

        private func with<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }

        var requestTimes: [UInt64] { with { requests } }
        var keyTimes: [UInt64] { with { keys } }

        func answer(_ message: Data) -> Data? {
            with {
                let now = DispatchTime.now().uptimeNanoseconds
                if message.first == 4 { keys.append(now) }
                // The first comes behind the rest of the handshake.
                guard message.suffix(8) == Data([0, 0, 0, 0, 0, 64, 0, 48]) else { return nil }
                requests.append(now)
                let shade = UInt8(truncatingIfNeeded: changes ? requests.count : 0)
                return ServerScript.update([ServerScript.rectangle(
                    .raw, width: 2, height: 2, payload: Data(repeating: shade, count: 16))])
            }
        }
    }

    private func connect(
        to eager: EagerServer, waiting wait: Duration? = nil
    ) async throws -> (TransportSession, Task<Void, Never>) {
        let server = ScriptedRFBConnection()
        await server.enqueueServerBytes(ServerScript.signIn())
        await server.setOnSend { eager.answer($0) }
        let session = TransportSession(host: "test", port: 5900, password: "", connection: server)
        if let wait { await session.wait(wait) }
        let shown = Task { _ = await session.eventsUntilTheEnd() }
        try await session.connect()
        return (session, shown)
    }

    /// Nothing here counts on a timer being on time: on the machines that
    /// run these for the project one of ten milliseconds takes fifty.
    private func wait(
        for what: String, until isThere: () async -> Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while await !isThere() {
            guard ContinuousClock.now < deadline else {
                return XCTFail("There never was \(what)", file: file, line: line)
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    /// TurboVNC sends the part under the pointer again and again. Asked for
    /// the next at once, it kept a processor core busy with a desktop on
    /// which nothing moved.
    func testAServerThatRepeatsItselfIsGivenAMoment() async throws {
        let eager = EagerServer(changes: false)
        let (session, shown) = try await connect(to: eager)
        try await wait(for: "a fifteenth request") { eager.requestTimes.count >= 15 }
        let times = eager.requestTimes
        XCTAssertGreaterThan(times[14] - times[4], 10 * 30_000_000, "\(times)")
        await session.disconnect()
        await shown.value
    }

    func testAPictureThatChangesIsNotHeldBack() async throws {
        let eager = EagerServer(changes: true)
        let (session, shown) = try await connect(to: eager, waiting: .seconds(60))
        try await wait(for: "a hundredth request") { eager.requestTimes.count >= 100 }
        await session.disconnect()
        await shown.value
    }

    /// What a key does is in the next update, and is asked for with the key.
    func testAKeyIsNotHeldBack() async throws {
        let eager = EagerServer(changes: false)
        let (session, shown) = try await connect(to: eager, waiting: .seconds(60))
        try await wait(for: "a request held back") { await session.delayedUpdateRequest != nil }
        let before = eager.requestTimes.count
        try await session.sendInputEvents([.key(downFlag: true, key: 0x61)])
        try await wait(for: "a request with the key") { eager.requestTimes.count > before }
        await session.disconnect()
        await shown.value
    }

    func testNothingIsAskedOnceTheSessionIsClosed() async throws {
        let eager = EagerServer(changes: false)
        let (session, shown) = try await connect(to: eager)
        try await Task.sleep(for: .milliseconds(200))
        await session.disconnect()
        await shown.value
        let count = eager.requestTimes.count
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(eager.requestTimes.count, count)
    }
}

private extension TransportSession {
    func wait(_ wait: Duration) { waitAfterRepeats = wait }
}
