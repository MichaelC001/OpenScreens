import CoreGraphics
import Foundation
import RFBProtocol
import RFBTransport
import Synchronization
import Testing
import rootshellVNC

/// The size of a desktop when the view gets one, or another one, while the
/// connection is being made: the app was opened straight into a session, or
/// the iPad was turned while the question about the certificate was open.
@Suite struct DesktopSizeWhileConnectingTests {

    /// Stands in for a session over another protocol. It is up once it is
    /// let, and keeps the sizes it was asked for.
    private nonisolated final class StandInDriver: ForeignSessionDriver {
        private let asked = Mutex<[CGSize]>([])
        private let begun = AsyncStream.makeStream(of: Void.self)
        private let up = AsyncStream.makeStream(of: Void.self)

        var sizes: [CGSize] { asked.withLock { $0 } }

        func hasBegun() async { for await _ in begun.stream { break } }
        func comeUp() { up.continuation.yield() }

        func start(emit: @escaping @Sendable (SessionEvent) -> Void) async throws {
            begun.continuation.yield()
            for await _ in up.stream { break }
            emit(.stateChanged(.operational))
            emit(.serverInit(ServerInit(
                framebufferWidth: 1600, framebufferHeight: 1000, pixelFormat: .bgra8888, name: "PC")))
        }

        func requestDesktopSize(width: UInt16, height: UInt16, scalePercent: Int?) async throws {
            asked.withLock { $0.append(CGSize(width: Int(width), height: Int(height))) }
        }

        func send(_ events: [ClientInputEvent]) async throws {}
        func scroll(_ event: AppleScrollEvent) async throws {}
        func sendClipboard(_ content: ClipboardContent) async throws {}
        func updateApplied() async throws {}
        func stop() async {}
        var handshake: TransportHandshakeInfo? { nil }
        var statistics: TransportStatistics? { nil }
    }

    private let upright = CGSize(width: 800, height: 1200)
    private let onItsSide = CGSize(width: 1200, height: 800)

    /// Connects, with `whileConnecting` as the size of the view from when the
    /// connection is on its way.
    private func connect(
        with size: CGSize?, whileConnecting: CGSize
    ) async throws -> (session: VNCSession, driver: StandInDriver) {
        let driver = StandInDriver()
        var configuration = VNCConfiguration()
        configuration.foreignSession = { _ in driver }
        let session = VNCSession(configuration: configuration)
        if let size { session.requestStandardDesktopSize(size) }
        let connecting = Task {
            try await session.connect(credentials: VNCCredentials(host: "pc", port: 3389, password: ""))
        }
        await driver.hasBegun()
        session.requestStandardDesktopSize(whileConnecting)
        driver.comeUp()
        try await connecting.value
        for _ in 0..<400 where !session.connectionState.isConnected {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(session.connectionState.isConnected)
        return (session, driver)
    }

    @Test(arguments: [true, false])
    func aSizeFromWhileItConnectedIsAskedForOnceItIsUp(hadOneBefore: Bool) async throws {
        let (session, driver) = try await connect(
            with: hadOneBefore ? upright : nil, whileConnecting: onItsSide)
        defer { session.disconnect() }
        for _ in 0..<400 where driver.sizes.last != onItsSide {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(driver.sizes == (hadOneBefore ? [upright, onItsSide] : [onItsSide]))
    }

    @Test func aSizeItConnectedWithIsNotAskedForAgain() async throws {
        let (session, driver) = try await connect(with: upright, whileConnecting: upright)
        defer { session.disconnect() }
        try await Task.sleep(for: .milliseconds(400))
        #expect(driver.sizes == [upright])
    }
}
