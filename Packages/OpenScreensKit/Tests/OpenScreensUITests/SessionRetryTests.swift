import Foundation
import OpenScreensCore
import RFBTestServer
import Testing
@testable import rootshellVNC
@testable import OpenScreensUI

/// What Try Again does after each way a session can fail.
@Suite(.serialized)
struct SessionRetryTests {

    /// The engine only keeps what to sign in with for a session that was
    /// connected before. Asked to try again after a first attempt that had
    /// failed it did nothing, and the button and Wake did nothing with it.
    @Test func tryingAgainConnectsAComputerThatDidNotAnswerAtFirst() async throws {
        let port = try closedPort()
        let model = try SessionTesting.model()
        let session = model.sessions.open(model.library.add(SessionTesting.computer(port: port)))
        defer { model.sessions.close(session) }
        session.start()
        try #require(await SessionTesting.waitUntil { session.hasFailed })

        // The computer is on now.
        let server = try await SessionTesting.serve(at: port)
        defer { server.stop() }
        session.retry()

        #expect(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
    }

    /// An address that was wrong is put right in the library, with the
    /// failed session still open.
    @Test func tryingAgainGoesToTheAddressTheLibraryHasNow() async throws {
        let server = try SessionTesting.server()
        let right = try await server.start()
        let model = try SessionTesting.model()
        let computer = model.library.add(SessionTesting.computer(port: try closedPort()))
        let session = model.sessions.open(computer)
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        try #require(await SessionTesting.waitUntil { session.hasFailed })

        model.library.update(computer.id) { $0.port = Int(right) }
        session.retry()

        #expect(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        #expect(session.computer.port == Int(right))
    }

    /// Opening the computer again, from its card or the menu bar, is asking
    /// for a connection too. It brought up the old failure.
    @Test func openingAComputerWhoseSessionHasFailedTriesAgain() async throws {
        let server = try SessionTesting.server()
        let right = try await server.start()
        let model = try SessionTesting.model()
        let computer = model.library.add(SessionTesting.computer(port: try closedPort()))
        let session = model.sessions.open(computer)
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        try #require(await SessionTesting.waitUntil { session.hasFailed })

        model.library.update(computer.id) { $0.port = Int(right) }
        #expect(model.sessions.open(computer) === session)

        #expect(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
    }

    /// A session that had been connected is one the engine can take up again
    /// by itself, at the old address.
    @Test func aSessionThatLostItsComputerFollowsItToANewAddress() async throws {
        let first = try SessionTesting.server()
        let model = try SessionTesting.model()
        let computer = model.library.add(SessionTesting.computer(port: try await first.start()))
        let session = model.sessions.open(computer)
        defer { model.sessions.close(session) }
        session.start()
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        session.engine.configuration.reconnectionPolicy = VNCReconnectionPolicy(
            maximumAttempts: 1, initialDelay: 0)
        first.stop()
        try #require(await SessionTesting.waitUntil { session.hasFailed })

        let second = try SessionTesting.server()
        let port = try await second.start()
        defer { second.stop() }
        model.library.update(computer.id) { $0.port = Int(port) }
        session.retry()

        #expect(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        #expect(second.events.contains(.connected))
    }

    /// A mode that does not work is changed, and tried again with. The
    /// engine was left with the one that had failed.
    @Test func tryingAgainUsesTheModeThatWasChosenMeanwhile() async throws {
        let server = try SessionTesting.server()
        let port = try await server.start()
        let model = try SessionTesting.model()
        let computer = model.library.add(SessionTesting.computer(port: port))
        let session = model.sessions.open(computer)
        defer { model.sessions.close(session) }
        session.start()
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        session.engine.configuration.reconnectionPolicy = VNCReconnectionPolicy(
            maximumAttempts: 1, initialDelay: 0)
        server.stop()
        try #require(await SessionTesting.waitUntil { session.hasFailed })
        #expect(session.engine.configuration.videoQualityMode == .standard)

        let again = try await SessionTesting.serve(at: port)
        defer { again.stop() }
        // One setting is changed in the library, one in the session.
        model.library.update(computer.id) { $0.settings.quality = .fullQuality }
        session.update { $0.colorDepth = .thousands }
        session.retry()

        #expect(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        #expect(session.engine.configuration.videoQualityMode == .fullQuality)
        #expect(session.settings.quality == .fullQuality)
        #expect(session.settings.colorDepth == .thousands)
        #expect(session.requestedQuality == .fullQuality)
    }

    /// High Performance could show nothing here, so the session went on in
    /// Standard. Another setting that was changed took it back into High
    /// Performance when it was tried again.
    @Test func tryingAgainStaysInStandardWhereHighPerformanceDidNotWork() async throws {
        let server = try SessionTesting.server()
        let port = try await server.start()
        let model = try SessionTesting.model()
        var computer = SessionTesting.computer(port: port)
        computer.settings.quality = .highPerformance
        let session = model.sessions.open(model.library.add(computer))
        defer { model.sessions.close(session) }
        session.start()
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        // What the engine does once no video has come, without its own tries.
        session.engine.configuration.reconnectionPolicy = VNCReconnectionPolicy(maximumAttempts: 0)
        session.engine.forceMediaBootstrapReconnect(reason: "a test")
        #expect(session.engine.configuration.videoQualityMode == .standard)
        // It is called connected for a moment longer, as it was before.
        try #require(await SessionTesting.waitUntil {
            server.events.count { $0 == .connected } == 2 && session.phase == .connected
        })

        session.update { $0.scrollSpeed = 1.5 }
        session.engine.configuration.reconnectionPolicy = VNCReconnectionPolicy(
            maximumAttempts: 1, initialDelay: 0)
        server.stop()
        try #require(await SessionTesting.waitUntil { session.hasFailed })
        let again = try await SessionTesting.serve(at: port)
        defer { again.stop() }
        session.retry()

        #expect(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        #expect(session.engine.configuration.videoQualityMode == .standard)
        #expect(session.fallbackReason != nil)
        #expect(session.settings.quality == .highPerformance)
    }

    /// The password was changed on the computer. What the engine kept is
    /// the old one, and signing in with it again fails again.
    @Test func tryingAgainAsksForThePasswordOnceItIsNotAcceptedAnyMore() async throws {
        let server = try SessionTesting.server(password: "before")
        let port = try await server.start()
        let model = try SessionTesting.model()
        let session = model.sessions.open(model.library.add(SessionTesting.computer(port: port)))
        defer { model.sessions.close(session) }
        session.start()
        try #require(await SessionTesting.waitUntil { session.isAskingToSignIn })
        session.submitCredentials(username: "", password: "before", remember: true)
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        session.engine.configuration.reconnectionPolicy = VNCReconnectionPolicy(
            maximumAttempts: 3, initialDelay: 0.2)
        server.stop()
        let again = try await SessionTesting.serve(at: port, password: "after")
        defer { again.stop() }
        try #require(await SessionTesting.waitUntil { session.hasFailed })

        session.retry()

        try #require(await SessionTesting.waitUntil { session.isAskingToSignIn })
        session.submitCredentials(username: "", password: "after", remember: false)
        #expect(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
    }
}
