import OpenScreensCore
import RFBTestServer
import Testing
@testable import OpenScreensUI

/// The Mac's own screen kept blank while it is used from here. The test
/// server is no Mac, so what the session asks for is written down in place
/// of being sent.
@Suite(.serialized)
struct SessionCurtainTests {

    private final class Asked {
        var log: [String] = []
    }

    private func connect(
        to server: RFBTestServer, in model: AppModel, asked: Asked, onConnect: Bool
    ) async throws -> RemoteSession {
        var computer = SessionTesting.computer(port: try await server.start())
        computer.settings.sharedClipboard = false
        computer.settings.curtainOnConnect = onConnect
        computer.settings.curtainMessage = "Back at nine"
        let session = model.sessions.open(model.library.add(computer))
        session.curtain = RemoteSession.Curtain(
            isSupported: { true },
            set: { asked.log.append($0 ? "drawn: \($1)" : "opened") })
        session.start()
        // Not before the session has seen to it that it is connected, which
        // on a busy computer takes a moment more: a curtain drawn by hand in
        // between is drawn a second time.
        try #require(await SessionTesting.waitUntil { session.phase == .connected && session.connectedAt != nil })
        return session
    }

    /// Loses the connection and waits for the next.
    private func reconnect(_ session: RemoteSession, to server: RFBTestServer) async throws {
        server.endSessions(announced: false)
        try #require(await SessionTesting.waitUntil {
            if case .reconnecting = session.phase { return true }
            return false
        })
        try #require(await SessionTesting.waitUntil(timeout: .seconds(15)) { session.phase == .connected })
    }

    /// It was asked for on the first connection only. After a moment without
    /// a network, everyone near the Mac could have been watching.
    @Test func theCurtainIsDrawnAgainAfterAReconnect() async throws {
        let server = try SessionTesting.server()
        defer { server.stop() }
        let model = try SessionTesting.model()
        let asked = Asked()
        let session = try await connect(to: server, in: model, asked: asked, onConnect: true)
        defer { model.sessions.close(session) }
        #expect(await SessionTesting.waitUntil { asked.log == ["drawn: Back at nine"] })

        try await reconnect(session, to: server)

        #expect(await SessionTesting.waitUntil { asked.log.count == 2 })
        #expect(asked.log == ["drawn: Back at nine", "drawn: Back at nine"])
    }

    @Test func aCurtainDrawnByHandIsKeptTooUntilItIsOpened() async throws {
        let server = try SessionTesting.server()
        defer { server.stop() }
        let model = try SessionTesting.model()
        let asked = Asked()
        let session = try await connect(to: server, in: model, asked: asked, onConnect: false)
        defer { model.sessions.close(session) }

        session.setCurtain(true, message: "In a meeting")
        try await reconnect(session, to: server)
        #expect(await SessionTesting.waitUntil { asked.log.count == 2 })
        #expect(asked.log == ["drawn: In a meeting", "drawn: In a meeting"])

        session.setCurtain(false)
        try await reconnect(session, to: server)
        // Where it would be drawn again, it is by the time this has been.
        server.clearEvents()
        session.click(.left, at: .zero)
        #expect(await server.waitForEvents { $0.contains(.pointer(x: 0, y: 0, buttons: 0)) })
        #expect(asked.log == ["drawn: In a meeting", "drawn: In a meeting", "opened"])
    }
}
