import CoreGraphics
import CoreVideo
import Foundation
import OpenScreensCore
import QuartzCore
import RFBTestServer
import Testing
import rootshellVNC
@testable import OpenScreensUI

/// What a Picture in Picture window is given, against a loopback session.
@Suite(.serialized)
struct PictureInPictureFeedTests {

    /// A connected session to a freshly started server, with a first picture
    /// on its screen, torn down by the caller.
    private func connectedSession() async throws -> (RemoteSession, RFBTestServer, AppModel) {
        let server = RFBTestServer(image: try #require(DemoDesktop.testCard()))
        let port = try await server.start()
        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        let model = AppModel(
            library: LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: AppSettings(defaults: try #require(UserDefaults(suiteName: suite))),
            credentials: CredentialStore(storage: InMemorySecretStorage()))
        let computer = Computer(
            name: "Test", host: "127.0.0.1", port: Int(port), kind: .other,
            settings: .defaults(for: .other))
        let session = model.sessions.open(model.library.add(computer))
        // With no app around the tests, iOS says that the device is locked,
        // and nothing is drawn then.
        VNCPresentationPolicy.isPresentationProhibited = { false }
        session.viewport.viewSize = CGSize(width: 640, height: 400)
        session.start()
        let shown = await waitUntil {
            session.phase == .connected && session.engine.framebufferPresenter.presentedPicture != nil
        }
        #expect(shown, "The session never showed a picture")
        return (session, server, model)
    }

    private func waitUntil(
        timeout: Duration = .seconds(10),
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func desktop(_ style: DemoDesktop.Style) throws -> CGImage {
        try #require(DemoDesktop.image(width: 320, height: 200, style: style))
    }

    @Test func theWindowIsGivenThePictureTheSessionShowsAndNotACopy() async throws {
        let (session, server, model) = try await connectedSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let presenter = session.engine.framebufferPresenter
        var given: [CVPixelBuffer] = []
        let feed = PictureInPictureFeed(session: session) { given.append($0) }

        feed.interval = 0
        // What is on the screen already, at once: a still screen shows no
        // other.
        #expect(given.count == 1)
        #expect(given.first === presenter.presentedPicture)

        server.setImage(try desktop(.sunrise))
        #expect(await waitUntil { given.count >= 2 })
        #expect(given.last === presenter.presentedPicture, "The surface on the session's layer")
        feed.interval = nil
    }

    private func hdrPicture(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_64RGBAHalf,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &buffer)
        #expect(status == kCVReturnSuccess)
        let hdr = try #require(buffer)
        CVBufferSetAttachment(hdr, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_Linear, .shouldPropagate)
        CVBufferSetAttachment(hdr, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        return hdr
    }

    @Test func cancellingDuringHDRStartupDiscardsOnlyTheOldConversion() async throws {
        let (session, server, model) = try await connectedSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        var widths: [Int] = []
        let feed = PictureInPictureFeed(session: session) { widths.append(CVPixelBufferGetWidth($0)) }
        for width in [160, 80] {
            feed.interval = 0
            widths.removeAll() // Drop the loopback server's initial SDR picture.
            let offer = try #require(session.engine.videoBandRenderer.onPicturePresented)
            offer(try hdrPicture(width: width, height: 64))
            #expect(widths.isEmpty, "HDR conversion hasn't delivered a frame when the feed starts")
            if width == 160 { feed.interval = nil }
        }
        #expect(await waitUntil { !widths.isEmpty })
        #expect(widths == [80])
        feed.interval = nil
    }

    @Test func hdrFramesAreMappedAndCannotReplaceANewerSDRFrame() async throws {
        let (session, server, model) = try await connectedSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        var given: [CVPixelBuffer] = []
        let feed = PictureInPictureFeed(session: session) { given.append($0) }
        feed.interval = 0
        let original = try #require(given.first)
        let offer = try #require(session.engine.videoBandRenderer.onPicturePresented)
        // Retain the original detail even before the PiP window opens.
        let hdr = try hdrPicture(width: 1920, height: 1080)
        offer(hdr)
        #expect(await waitUntil { given.count == 2 })
        let mapped = try #require(given.last)
        #expect(CVPixelBufferGetPixelFormatType(mapped) == kCVPixelFormatType_32BGRA)
        #expect(CVPixelBufferGetWidth(mapped) == 1920)
        #expect(CVPixelBufferGetHeight(mapped) == 1080)
        offer(try hdrPicture(width: 1800, height: 3200))
        #expect(await waitUntil { given.count == 3 })
        let portrait = try #require(given.last)
        #expect(CVPixelBufferGetWidth(portrait) == 1440)
        #expect(CVPixelBufferGetHeight(portrait) == 2560)
        offer(hdr)
        offer(hdr)
        offer(original)
        try await Task.sleep(for: .milliseconds(120))
        #expect(given.count == 4)
        #expect(given.last === original)
        feed.interval = nil
    }

    /// iOS lets an app in the background draw nothing with the GPU, and that
    /// is where the window is mostly looked at. What was made of an HDR
    /// picture there could be black.
    @Test func inTheBackgroundHDRPicturesAreGivenAsTheyAre() async throws {
        let (session, server, model) = try await connectedSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        var given: [CVPixelBuffer] = []
        let feed = PictureInPictureFeed(session: session) { given.append($0) }
        feed.interval = 0
        given.removeAll()
        let offer = try #require(session.engine.videoBandRenderer.onPicturePresented)

        // Being mapped as the app is left: it is given as it is instead.
        let first = try hdrPicture(width: 160, height: 64)
        offer(first)
        #expect(given.isEmpty)
        feed.isInBackground = true
        #expect(given.count == 1)
        #expect(given.last === first)

        let second = try hdrPicture(width: 80, height: 64)
        offer(second)
        #expect(given.count == 2)
        #expect(given.last === second)

        // Back in front, with a desktop that has been still since.
        feed.isInBackground = false
        #expect(await waitUntil { given.count >= 3 })
        let mapped = try #require(given.last)
        #expect(CVPixelBufferGetPixelFormatType(mapped) == kCVPixelFormatType_32BGRA)
        #expect(CVPixelBufferGetWidth(mapped) == 80)
        feed.interval = nil
    }

    /// The red of a picture at a place of it, from its lower left corner.
    private func isRed(_ picture: CVPixelBuffer, _ place: CGPoint) -> Bool {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(picture) else { return false }
        let row = CVPixelBufferGetHeight(picture) - 1 - Int(place.y)
        let pixel = base.advanced(by: row * CVPixelBufferGetBytesPerRow(picture) + Int(place.x) * 4)
            .assumingMemoryBound(to: UInt8.self)
        return pixel[2] > 200 && pixel[1] < 90 && pixel[0] < 90
    }

    /// While the window is looked at, the session's screen is not, and with
    /// it the sign that somebody hears this device's microphone.
    @Test func theWindowSaysThatTheMicrophoneIsHeard() async throws {
        let (session, server, model) = try await connectedSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let presenter = session.engine.framebufferPresenter
        var given: [CVPixelBuffer] = []
        let feed = PictureInPictureFeed(session: session) { given.append($0) }
        feed.interval = 0
        let plain = try #require(given.last)
        let width = CVPixelBufferGetWidth(plain), height = CVPixelBufferGetHeight(plain)
        let place = MicrophoneMark.place(width: width, height: height)
        // Beside the microphone, on what is behind it.
        let red = CGPoint(x: place.minX + place.width * 0.2, y: place.midY)
        #expect(!isRed(plain, red))

        // On a screen that is still, which shows no other picture.
        feed.isMicrophoneHeard = true
        #expect(given.count == 2)
        let marked = try #require(given.last)
        #expect(marked !== plain)
        #expect(CVPixelBufferGetWidth(marked) == width && CVPixelBufferGetHeight(marked) == height)
        #expect(isRed(marked, red))
        #expect(!isRed(plain, red), "The picture on the session's own screen was drawn on")

        // On each that comes, for as long as it is so.
        server.setImage(try desktop(.sunrise))
        #expect(await waitUntil { given.count >= 3 })
        #expect(given.dropFirst().allSatisfy { isRed($0, red) })
        feed.isMicrophoneHeard = false
        #expect(given.last === presenter.presentedPicture)
        feed.interval = nil
    }

    @Test func aWindowThatWantsNoPicturesIsGivenNone() async throws {
        let (session, server, model) = try await connectedSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let presenter = session.engine.framebufferPresenter
        var given = 0
        let feed = PictureInPictureFeed(session: session) { _ in given += 1 }
        #expect(feed.interval == nil)

        let shownBefore = presenter.presentedFrameCount
        server.setImage(try desktop(.sunrise))
        #expect(await waitUntil { presenter.presentedFrameCount > shownBefore })
        #expect(given == 0)

        // Asked for pictures, then not: what the session shows after that
        // is not given either.
        feed.interval = 0
        feed.interval = nil
        given = 0
        let shownThen = presenter.presentedFrameCount
        server.setImage(try desktop(.midnight))
        #expect(await waitUntil { presenter.presentedFrameCount > shownThen })
        #expect(given == 0)
    }

    /// The window is not given pictures closer together than it asks for,
    /// and once the remote screen goes still it has the last picture the
    /// session showed, not one before it.
    @Test func theWindowIsGivenNoMoreThanItAsksForAndEndsOnTheLastPicture() async throws {
        let (session, server, model) = try await connectedSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let presenter = session.engine.framebufferPresenter
        var given: [(time: CFTimeInterval, picture: CVPixelBuffer)] = []
        let feed = PictureInPictureFeed(session: session) { given.append((CACurrentMediaTime(), $0)) }
        feed.interval = 0.5
        #expect(given.count == 1)

        // Four changes in under a quarter of a second, then nothing.
        let shownBefore = presenter.presentedFrameCount
        for style in [DemoDesktop.Style.sunrise, .midnight, .ocean, .sunrise] {
            server.setImage(try desktop(style))
            try await Task.sleep(for: .milliseconds(60))
        }
        #expect(await waitUntil { presenter.presentedFrameCount >= shownBefore + 2 })
        try await Task.sleep(for: .seconds(1.2))

        #expect(given.last?.picture === presenter.presentedPicture)
        let gaps = zip(given.dropFirst(), given).map { $0.time - $1.time }
        #expect(gaps.allSatisfy { $0 >= 0.5 - 0.01 }, "\(gaps)")
        #expect((2...3).contains(given.count), "\(given.count) pictures given")
        feed.interval = nil
    }

    /// Nothing may be drawn while the device may be locked, a window of the
    /// system's included: the process is killed for it. A picture whose
    /// turn comes then is not given, and the window has the next one the
    /// session shows once drawing is allowed again.
    @Test func nothingIsGivenWhileTheDeviceMayBeLocked() async throws {
        let (session, server, model) = try await connectedSession()
        defer {
            VNCPresentationPolicy.isPresentationProhibited = { false }
            model.sessions.close(session)
            server.stop()
        }
        let presenter = session.engine.framebufferPresenter
        var given = 0
        let feed = PictureInPictureFeed(session: session) { _ in given += 1 }
        feed.interval = 0.5
        #expect(given == 1)

        // A change that waits for its turn, and the device locks before it.
        let shownBefore = presenter.presentedFrameCount
        server.setImage(try desktop(.sunrise))
        #expect(await waitUntil { presenter.presentedFrameCount > shownBefore })
        VNCPresentationPolicy.isPresentationProhibited = { true }
        try await Task.sleep(for: .seconds(0.8))
        #expect(given == 1)

        // Unlocked: the session shows the screen again, and the window has it.
        VNCPresentationPolicy.isPresentationProhibited = { false }
        session.deviceWasUnlocked()
        #expect(await waitUntil { given == 2 })
        feed.interval = nil
    }
}
