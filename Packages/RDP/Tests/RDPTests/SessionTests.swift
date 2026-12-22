import Foundation
import Testing
@testable import RDP

/// Whole sessions, against a server kept in memory.
@Suite("Sessions", .timeLimit(.minutes(1)))
struct SessionTests {

    @Test func aSessionStartsAndEnds() async throws {
        let session = try await TestSession.start(width: 800, height: 600)
        #expect(await session.client.desktopSize.map { [$0.width, $0.height] } == [800, 600])
        await session.client.disconnect()
        #expect(await comesTrue { await session.stream.outgoing.isClosed })
    }

    @Test func whatHasBeenReadIsNotKept() async throws {
        let session = try await TestSession.start()
        // Where the pointer is, which the client leaves alone, in updates
        // padded to 10 KB: 2 MB in all.
        let update = [0x10, 0, 0x20, 0] + [UInt8](repeating: 0, count: 10_000)
        for _ in 0..<200 { try await session.server.sendUpdates([(0x8, update)]) }
        #expect(await comesTrue { await session.client.statistics.bytesReceived > 2_000_000 })
        // `Data` counts from where it began, and what was before its start
        // is still in memory.
        #expect(await session.client.inbound.startIndex < 100_000)
    }

    // MARK: Sizes

    @Test func aDesktopTooLargeToKeepIsRefused() async throws {
        await #expect(throws: RDPError.malformed("a desktop of 40000 by 40000 pixels")) {
            _ = try await TestSession.start(width: 40_000, height: 40_000)
        }
    }

    @Test func severalScreensSideBySideAreNotTooLarge() {
        #expect(Framebuffer.canHold(width: 3 * 5120, height: 2880))
        #expect(Framebuffer.canHold(width: 8192, height: 8192))
        #expect(!Framebuffer.canHold(width: 65_535, height: 65_535))
    }
}
