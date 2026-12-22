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
}
