import CoreGraphics
import Foundation
import OpenScreensCore
import RFBProtocol
import Testing
@testable import OpenScreensUI
@testable import rootshellVNC

/// Where a click on the picture goes, on a Mac whose main display is to the
/// right of its other one and is the one that is shown.
struct PointerPlacementTests {
    private let displays = [
        AppleDisplayInfo(displayIndex: 3, originX: 3024, originY: 0, width: 5120, height: 2880, flags: 0),
        AppleDisplayInfo(displayIndex: 1, originX: 0, originY: 458, width: 3024, height: 1964, flags: 0),
    ]

    /// In High Performance the Mac counts from the corner of the display it
    /// shows, in Standard from the corner of the whole desktop, which is
    /// what the framebuffer is.
    @Test(arguments: [(true, CGPoint.zero), (false, CGPoint(x: 3024, y: 0))])
    func positionsAreCountedAsTheMacCountsThem(highPerformance: Bool, origin: CGPoint) async throws {
        var computer = Computer(name: "Studio", host: "192.0.2.1", kind: .mac, settings: .defaults(for: .mac))
        computer.settings.quality = highPerformance ? .highPerformance : .standard
        computer.settings.resolution = .remote
        computer.settings.displays = .single
        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        let model = AppModel(
            library: LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: AppSettings(defaults: try #require(UserDefaults(suiteName: suite))),
            credentials: CredentialStore(storage: InMemorySecretStorage()))
        let session = model.sessions.open(computer)
        defer { model.sessions.close(session) }

        await session.engine.handleServerInit(ServerInit(
            framebufferWidth: 8144, framebufferHeight: 2880, pixelFormat: .bgra8888, name: "Studio"))
        session.engine.isHighPerformanceMode = highPerformance
        await session.engine.updateRemoteDisplayRegions(displays)
        #expect(session.remoteSize == CGSize(width: 5120, height: 2880))
        #expect(session.remoteOrigin == origin)
    }
}
