#if os(macOS)
import AppKit
import OpenScreensCore
import RFBTestServer
import Testing
@testable import OpenScreensUI

/// What an app that is about to be gone still has to tell the computers it is
/// connected to, against the loopback test server.
@Suite(.serialized)
struct SessionQuitTests {

    private func connect(
        to server: RFBTestServer, in model: AppModel, kind: ComputerKind = .other,
        change: (inout ConnectionSettings) -> Void = { _ in }
    ) async throws -> RemoteSession {
        var computer = SessionTesting.computer(port: try await server.start(), kind: kind)
        computer.username = "tester"
        // Whoever runs the tests keeps their clipboard to themselves.
        computer.settings.sharedClipboard = false
        change(&computer.settings)
        try model.credentials.setPassword("anything", for: computer.id, kind: .screenSharing)
        let session = model.sessions.open(model.library.add(computer))
        session.start()
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        return session
    }

    /// Closes the sessions and returns when the app would be gone.
    private func quit(_ model: AppModel) async {
        await withCheckedContinuation { gone in
            OpenScreensAppDelegate.wait(for: model.sessions.closeAll(), atMost: 2) { gone.resume() }
        }
    }

    /// The keys that lock it were still to be sent when the app was gone.
    @Test func aMacThatIsToBeLockedIsLockedBeforeTheAppIsGone() async throws {
        let server = try SessionTesting.server()
        defer { server.stop() }
        let model = try SessionTesting.model()
        _ = try await connect(to: server, in: model, kind: .mac) { $0.lockOnDisconnect = true }

        await quit(model)

        // The app is gone from here on, so nothing is waited for.
        let keys = SessionTesting.keys(from: server)
        #expect(keys.contains("+71"))
        #expect(keys.contains("-71"))
        #expect(keys.count == 6, "\(keys)")
        #expect(Set(keys.prefix(3).map { $0.dropFirst() }) == Set(keys.suffix(3).map { $0.dropFirst() }))
        #expect(model.sessions.sessions.isEmpty)
    }

    /// ⌘Q on this Mac is typed with a Command that the other computer has
    /// been told is down.
    @Test func aKeyThatIsHeldIsLetGoOfBeforeTheAppIsGone() async throws {
        let server = try SessionTesting.server()
        defer { server.stop() }
        let model = try SessionTesting.model()
        let session = try await connect(to: server, in: model)
        session.hardwareModifier(.leftCommand, down: true)
        try #require(await server.waitForEvents {
            $0.contains(.key(keysym: Keysym.controlLeft, isDown: true))
        })

        await quit(model)

        #expect(SessionTesting.keys(from: server) == ["+ffe3", "-ffe3"])
    }

    @Test func anAppWithNothingToSayIsGoneAtOnce() async throws {
        let server = try SessionTesting.server()
        defer { server.stop() }
        let model = try SessionTesting.model()
        _ = try await connect(to: server, in: model)

        #expect(model.sessions.closeAll().isEmpty)
        #expect(model.sessions.sessions.isEmpty)
        #expect(model.sessions.closeAll().isEmpty)
    }

    /// AppKit waits for the answer in a run loop of its own. This test runs on
    /// the main actor, and as long as it does no task there gets its turn,
    /// which is how it is when the app is told to quit from one.
    @Test func quittingWaitsForNoOneForLong() {
        let never = Task<Void, Never> { try? await Task.sleep(for: .seconds(600)) }
        defer { never.cancel() }
        var answers = 0
        OpenScreensAppDelegate.wait(for: [never], atMost: 0.02) { answers += 1 }

        let deadline = Date.now.addingTimeInterval(5)
        while answers == 0, Date.now < deadline {
            RunLoop.main.run(mode: .modalPanel, before: Date.now.addingTimeInterval(0.02))
        }

        #expect(answers == 1)
    }
}
#endif
