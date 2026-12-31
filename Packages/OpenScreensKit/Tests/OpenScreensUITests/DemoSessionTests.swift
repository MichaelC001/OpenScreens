import CoreGraphics
import Foundation
import OpenScreensCore
import Testing
import rootshellVNC
@testable import OpenScreensUI

/// A session on the computer that is in the app: the same session as any
/// other, with nothing at the end of a connection.
@Suite(.serialized)
struct DemoSessionTests {

    private func open(_ model: AppModel, _ size: CGSize = CGSize(width: 402, height: 780)) async -> RemoteSession {
        let session = model.sessions.openDemo()
        // The clipboard of whoever runs the tests is left alone.
        session.update { $0.sharedClipboard = false }
        session.viewport.viewSize = size
        session.viewDidResize(to: size, displayScale: 3)
        session.start()
        _ = await SessionTesting.waitUntil { session.isConnected && session.remoteSize.width > 1 }
        return session
    }

    /// The blue, green and red at a place of the picture, in points of it.
    private func pixel(_ image: CGImage, _ point: CGPoint, scale: CGFloat) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(image, in: CGRect(
            x: -point.x * scale, y: point.y * scale - CGFloat(image.height) + 1,
            width: CGFloat(image.width), height: CGFloat(image.height)))
        return Array(bytes.prefix(3))
    }

    @Test func itOpensAtOnceAsLargeAsTheScreen() async throws {
        let model = try SessionTesting.model()
        let session = await open(model)
        defer { model.sessions.close(session) }
        #expect(session.phase == .connected)
        #expect(session.isDemo)
        #expect(session.remoteSize == CGSize(width: 1206, height: 2340))
        #expect(session.remotePixelsPerPoint == 3)
        #expect(session.settings.touchInput == .touch)
        // It is no computer of the user's.
        #expect(!session.isSaved)
        #expect(model.library.computers.isEmpty)
        #expect(!session.hasModes)
        #expect(model.sessions.openDemo() === session)

        // A window that is turned, and one that wants more room.
        let turned = CGSize(width: 750, height: 372)
        session.viewport.viewSize = turned
        session.viewDidResize(to: turned, displayScale: 3)
        #expect(await SessionTesting.waitUntil { session.remoteSize == CGSize(width: 2250, height: 1116) })
        session.update { $0.moreSpace = true }
        #expect(await SessionTesting.waitUntil { session.remoteSize.width > 2250 })
        session.update { $0.resolution = .remote }
        #expect(await SessionTesting.waitUntil { session.remoteSize == DemoComputer.ownDesktop.size })
    }

    @Test func itIsControlledAndCopiedFrom() async throws {
        let model = try SessionTesting.model()
        let session = await open(model)
        defer { model.sessions.close(session) }
        var copied: [String] = []
        session.engine.onServerClipboardText = { copied.append($0) }
        // What was typed is in the window for notes, and comes back from it.
        session.type("Hello")
        session.tap(.character("a"), modifiers: .control)
        session.tap(.character("c"), modifiers: .control)
        #expect(await SessionTesting.waitUntil { copied == ["Hello"] })

        // Its desktop is dark, and its windows are light.
        #expect(await SessionTesting.waitUntil { SessionTesting.hasPicture(session) })
        let picture = try #require(session.screenshot())
        #expect(picture.width == 1206 && picture.height == 2340)
        #expect(pixel(picture, CGPoint(x: 3, y: 3), scale: 3).allSatisfy { $0 < 120 })
        #expect(pixel(picture, CGPoint(x: 201, y: 660), scale: 3).allSatisfy { $0 > 240 })
    }

    /// What was written is there still, and is the same computer.
    @Test func itGoesOnWhenItIsConnectedToAgain() async throws {
        let model = try SessionTesting.model()
        let session = await open(model)
        var copied: [String] = []
        session.engine.onServerClipboardText = { copied.append($0) }
        session.type("still here")
        session.tap(.character("a"), modifiers: .control)
        session.tap(.character("c"), modifiers: .control)
        // Keys that are still on their way are not sent any more.
        #expect(await SessionTesting.waitUntil { copied == ["still here"] })
        session.reconnect()
        // It takes a few milliseconds, too few to look every now and then.
        let soon = ContinuousClock.now + .seconds(5)
        while session.isConnected, ContinuousClock.now < soon { await Task.yield() }
        #expect(!session.isConnected)
        #expect(await SessionTesting.waitUntil { session.isConnected && session.remoteSize.width > 1 })
        session.tap(.character("a"), modifiers: .control)
        session.tap(.character("c"), modifiers: .control)
        #expect(await SessionTesting.waitUntil { copied == ["still here", "still here"] })
        model.sessions.close(session)
        #expect(session.phase == .ended)
        #expect(model.sessions.openDemo() !== session)
        model.sessions.closeAll()
    }

    /// Trying the demo is not a use of the app, which a question about a
    /// star goes by, and there is nothing to say about its security.
    @Test func itIsNotCountedAsAComputer() async throws {
        let model = try SessionTesting.model()
        let session = await open(model)
        #expect(session.countsAsUse == nil)
        await session.sampleStatistics()
        #expect(session.statistics != nil)
        #expect(session.statistics?.encryption == nil)
        #expect(session.route == .direct)
        model.sessions.close(session)
        #expect(model.library.computers.isEmpty)
    }
}
