@testable import OpenScreensCore
import Testing
@testable import OpenScreensUI

/// When the app's lock is closed.
@Suite struct AppLockTests {

    @Test func theAppLocksOnceItHasLeft() throws {
        let model = try SessionTesting.model()
        #expect(!model.locksOnceLeft, "the lock is off")

        // Turned on while the app is in use, which does not lock it.
        model.settings.requiresAuthentication = true
        #expect(model.locksOnceLeft)
        #expect(!model.isLocked)
    }

    /// The app is left with a session running to look something up.
    @Test func aSessionIsComeBackToWithoutUnlocking() async throws {
        let server = try SessionTesting.server()
        defer { server.stop() }
        let port = try await server.start()
        let model = try SessionTesting.model()
        model.settings.requiresAuthentication = true

        let session = model.sessions.open(SessionTesting.computer(port: port))
        #expect(!model.locksOnceLeft)
        model.sessions.close(session)
        #expect(model.locksOnceLeft)
    }
}
