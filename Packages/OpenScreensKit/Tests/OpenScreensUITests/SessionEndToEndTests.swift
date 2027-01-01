import CoreGraphics
import Foundation
import OpenScreensCore
import RFBTestServer
import Testing
import rootshellVNC
@testable import OpenScreensUI

/// Drives a real `RemoteSession` against the loopback test server: the same
/// handshake, decoding and input paths the apps use, with no stubs between.
@Suite(.serialized)
struct SessionEndToEndTests {

    /// A session to a freshly started server, torn down by the caller.
    private func makeSession(
        password: String? = nil,
        image: CGImage? = DemoDesktop.testCard(),
        storage: any SecretStorage = InMemorySecretStorage(),
        quickConnect: Bool = false,
        addressPassword: String? = nil,
        configure: (inout Computer) -> Void = { _ in }
    ) async throws -> (RemoteSession, RFBTestServer, AppModel) {
        let image = try #require(image)
        let server = RFBTestServer(image: image, configuration: .init(password: password))
        let port = try await server.start()

        // Named by a path in the temporary directory: a plain name would
        // become a file in ~/Library/Preferences for every run.
        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = AppModel(
            library: LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: AppSettings(defaults: defaults),
            credentials: CredentialStore(storage: storage))
        var computer = Computer(
            name: "Test", host: "127.0.0.1", port: Int(port), kind: .other,
            settings: .defaults(for: .other))
        configure(&computer)
        let session: RemoteSession
        if quickConnect {
            session = model.sessions.open(ConnectionTarget(
                host: computer.host, port: computer.port, password: addressPassword, kind: computer.kind))
        } else {
            session = model.sessions.open(model.library.add(computer))
        }
        // Stand in for the canvas, which normally reports its size.
        session.viewport.viewSize = CGSize(width: 640, height: 400)
        return (session, server, model)
    }

    private func waitUntil(
        timeout: Duration = .seconds(10),
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    @Test func fittedMacWaitsForTheFirstCanvasMeasurement() async throws {
        let (session, server, model) = try await makeSession {
            $0.kind = .mac
            $0.settings.quality = .highPerformance
            $0.settings.resolution = .matchWindow
            $0.settings.displays = .single
        }
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let start = Task { await session.startWhenCanvasIsReady() }
        // Let the task reach its first suspension on the main actor.
        await Task.yield()
        #expect(session.phase == .idle)
        let first = CGSize(width: 951, height: 669)
        session.viewDidResize(to: first, displayScale: 3)
        await start.value
        guard case .awaitingCredentials = session.phase else {
            Issue.record("Expected sign-in after the first canvas measurement, got \(session.phase)")
            return
        }
        #expect(session.lastRequestedViewSize == first)
    }

    /// The app opened straight into a session has more to do first than one
    /// that was open already, and Windows made its desktop of any size then.
    @Test func aDesktopThatIsMadeToFitIsWaitedForLongerThanALayoutTakes() async throws {
        let (session, server, model) = try await makeSession {
            $0.kind = .windows
            $0.remoteProtocol = .rdp
        }
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let start = ContinuousClock.now
        await session.startWhenCanvasIsReady()
        #expect(ContinuousClock.now - start >= .milliseconds(600))
        guard case .awaitingCredentials = session.phase else {
            Issue.record("Expected sign-in without a canvas, got \(session.phase)")
            return
        }
    }

    @Test func cancelledCanvasWaitLeavesStartupToTheNextViewEvenWithoutASize() async throws {
        let (session, server, model) = try await makeSession {
            $0.kind = .mac
            $0.settings.quality = .highPerformance
            $0.settings.resolution = .matchWindow
        }
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let previousView = Task { await session.startWhenCanvasIsReady() }
        previousView.cancel()
        await previousView.value
        #expect(session.phase == .idle)

        // A missing external display must not block sign-in indefinitely.
        await session.startWhenCanvasIsReady()
        guard case .awaitingCredentials = session.phase else {
            Issue.record("Expected sign-in without a canvas, got \(session.phase)")
            return
        }
        #expect(session.lastRequestedViewSize == nil)
    }

    @Test func activeQualityStaysHighPerformanceWhileAppleMediaNegotiates() {
        #expect(RemoteSession.resolvedActiveQuality(
            isHighPerformanceMode: false,
            videoQualityMode: .adaptive,
            isConnected: true,
            isAppleServer: true,
            hasFallbackReason: false,
            hasStandardPicture: false
        ) == .highPerformance)

        #expect(RemoteSession.resolvedActiveQuality(
            isHighPerformanceMode: false,
            videoQualityMode: .adaptive,
            isConnected: true,
            isAppleServer: true,
            hasFallbackReason: true,
            hasStandardPicture: false
        ) == .standard)

        #expect(RemoteSession.resolvedActiveQuality(
            isHighPerformanceMode: false,
            videoQualityMode: .adaptive,
            isConnected: true,
            isAppleServer: true,
            hasFallbackReason: false,
            hasStandardPicture: true
        ) == .standard)

        #expect(RemoteSession.resolvedActiveQuality(
            isHighPerformanceMode: false,
            videoQualityMode: .adaptive,
            isConnected: true,
            isAppleServer: false,
            hasFallbackReason: false,
            hasStandardPicture: false
        ) == .standard)

        #expect(RemoteSession.resolvedActiveQuality(
            isHighPerformanceMode: true,
            videoQualityMode: .adaptive,
            isConnected: true,
            isAppleServer: true,
            hasFallbackReason: false,
            hasStandardPicture: false
        ) == .highPerformance)
    }

    @Test func connectsAndReceivesThePicture() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()

        #expect(await waitUntil { SessionTesting.isUp(session) })
        #expect(session.remoteSize == CGSize(width: 320, height: 200))
        #expect(session.engine.serverName == "OpenScreens Demo")
        #expect(session.activeQuality == .standard)

        #expect(await waitUntil { SessionTesting.hasPicture(session) })
        let image = try #require(session.screenshot())
        #expect(image.width == 320)
        #expect(image.height == 200)

        // The four quadrants arrive the right way up with channels in order.
        let pixels = try #require(Pixels(image))
        #expect(pixels.isClose(to: (255, 0, 0), atX: 40, y: 30))        // top left: red
        #expect(pixels.isClose(to: (0, 255, 0), atX: 280, y: 30))       // top right: green
        #expect(pixels.isClose(to: (0, 0, 255), atX: 40, y: 170))       // bottom left: blue
        #expect(pixels.isClose(to: (255, 255, 255), atX: 280, y: 170))  // bottom right: white
    }

    /// The app counts the sessions that were of use before it asks for a
    /// star. A session is asked about when it is closed while it is
    /// connected: once, however often it is closed, and never if it did not
    /// connect.
    @Test func aSessionClosedWhileConnectedIsAskedAboutOnce() async throws {
        let (session, server, model) = try await makeSession()
        defer { server.stop() }
        var asked: [TimeInterval] = []
        model.sessions.sessionCountsAsUse = { asked.append($0); return false }

        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        #expect(asked.isEmpty)
        try await Task.sleep(for: .milliseconds(300))

        // The Mac closes a session twice: when its window is asked to close
        // and when the window goes.
        model.sessions.close(session)
        model.sessions.close(session)
        session.end()
        session.noteUse()
        model.resignActive()
        #expect(asked.count == 1)
        let duration = try #require(asked.first)
        #expect(duration >= 0.25)
        #expect(duration < 30)

        // One that never got as far as connecting is not a use of the app.
        let (other, otherServer, otherModel) = try await makeSession(password: "right")
        defer { otherServer.stop() }
        var askedOfOther = 0
        otherModel.sessions.sessionCountsAsUse = { _ in askedOfOther += 1; return true }
        other.start()
        #expect(await waitUntil {
            if case .awaitingCredentials = other.phase { return true }
            return false
        })
        otherModel.resignActive()
        otherModel.sessions.close(other)
        #expect(askedOfOther == 0)
    }

    /// Most sessions on a phone are never closed: the app is left with them
    /// open, as a Mac's is quit. Leaving the app asks about every session
    /// that is connected, until one has counted, and a session that has
    /// counted is not counted again when it is closed.
    @Test func aSessionTheAppIsLeftWithCountsOnce() async throws {
        let (session, server, model) = try await makeSession()
        defer { server.stop() }
        var asked = 0
        var counts = false
        model.sessions.sessionCountsAsUse = { _ in
            asked += 1
            return counts
        }

        // Leaving before anything is connected asks nothing.
        model.resignActive()
        #expect(asked == 0)

        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        // Left too soon for it to count: it is asked about the next time.
        model.resignActive()
        #expect(asked == 1)
        counts = true
        model.resignActive()
        #expect(asked == 2)

        // Having counted, it is left alone: when the app is left again and
        // when it is closed.
        model.resignActive()
        session.noteUse()
        model.sessions.close(session)
        #expect(asked == 2)
    }

    /// The picture is drawn on a layer of the engine's own, which the canvas
    /// hosts, and only what changed on the remote screen is copied to it.
    /// Publishing a copy of the whole screen for every change is what made a
    /// Standard session slow, so the session must not go back to it.
    @Test func thePictureIsDrawnOnTheEnginesLayerAndFollowsTheScreen() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let canvas = RemoteCanvasView(session: session)
        let presenter = session.engine.framebufferPresenter
        #expect(presenter.layer.superlayer != nil)
        #expect(canvas.layer != nil)
        #expect(!presenter.hasContents)

        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        #expect(await waitUntil { presenter.hasContents })
        #expect(presenter.layer.contents != nil)
        #expect(presenter.presentedPixelSize == CGSize(width: 320, height: 200))
        #expect(session.engine.currentImage == nil)

        // The remote screen changes, and the layer shows the change.
        let shownBefore = presenter.presentedFrameCount
        server.setImage(try #require(DemoDesktop.image(width: 320, height: 200, style: .sunrise)))
        #expect(await waitUntil { presenter.presentedFrameCount > shownBefore })
        let followed = await waitUntil {
            guard let image = session.screenshot(), let pixels = Pixels(image) else { return false }
            return [(10, 10), (160, 100), (300, 190)].allSatisfy { x, y in
                let colour = server.color(atX: x, y: y)
                return pixels.isClose(
                    to: (Int(colour.red), Int(colour.green), Int(colour.blue)), atX: x, y: y)
            }
        }
        #expect(followed)
        #expect(session.engine.currentImage == nil)

        // A session that has ended leaves nothing on the layer.
        session.end()
        #expect(await waitUntil { !presenter.hasContents })
    }

    /// "Frames" in the statistics is how many pictures a second were put on
    /// the screen. It used to count the updates a server sent, which are not
    /// pictures: a Mac sends one change of its screen as a dozen of them,
    /// and a desktop doing fifty frames a second read as five hundred and
    /// fifty.
    @Test func framesInTheStatisticsArePicturesShownNotUpdatesReceived() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        let presenter = session.engine.framebufferPresenter
        #expect(await waitUntil { presenter.hasContents })

        // An update that arrives while the picture may not change is taken
        // in and not shown: an update, and no picture.
        session.engine.suspendsDisplayPresentation = true
        await session.sampleStatistics()
        let updatesBefore = try #require(await session.engine.currentStatistics())
            .transport.framebufferUpdateCount
        let shownBefore = presenter.presentedFrameCount
        server.setImage(try #require(DemoDesktop.image(width: 320, height: 200, style: .sunrise)))
        var arrived = false
        for _ in 0..<400 where !arrived {
            let updates = await session.engine.currentStatistics()?.transport.framebufferUpdateCount
            arrived = (updates ?? 0) > updatesBefore
            if !arrived {
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        #expect(arrived, "the server's change never arrived")
        // A rate is counted over a fifth of a second or more.
        try await Task.sleep(for: .milliseconds(300))
        await session.sampleStatistics()
        #expect(presenter.presentedFrameCount == shownBefore)
        #expect(session.statistics?.framesPerSecond == 0)

        // Shown, it counts.
        session.engine.suspendsDisplayPresentation = false
        #expect(await waitUntil { presenter.presentedFrameCount > shownBefore })
        try await Task.sleep(for: .milliseconds(300))
        await session.sampleStatistics()
        let shownSince = presenter.presentedFrameCount - shownBefore
        let reading = try #require(session.statistics?.framesPerSecond)
        #expect(reading > 0)
        // No more than what was shown, over no less than the wait.
        #expect(reading <= Double(shownSince) / 0.3)
    }

    /// A session keeps a picture of the screen it showed for the computer's
    /// card. The model these tests use touches no disk, and that has to go
    /// for the picture too: these tests are run on machines whose owner uses
    /// the app, and every session of every run used to leave a file among
    /// their own previews.
    @Test func aSessionLeavesItsPreviewWithTheModelAndNotOnDisk() async throws {
        let (session, server, model) = try await makeSession()
        defer { server.stop() }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        #expect(await waitUntil { SessionTesting.hasPicture(session) })
        let id = session.computer.id
        #expect(model.previews.image(for: id) == nil)

        model.sessions.close(session)

        let preview = try #require(model.previews.image(for: id))
        #expect(preview.width == 320)
        #expect(preview.height == 200)
        // Looked for by its path, since asking the app for its folder would
        // make one.
        let support = try #require(FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first)
        let onDisk = support.appending(path: "OpenScreens/Previews/\(id.uuidString).jpg")
        #expect(!FileManager.default.fileExists(atPath: onDisk.path))
    }

    @Test func aButtonReleasedAfterTheDesktopShrinksStaysInsideIt() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        try #require(await waitUntil { SessionTesting.isUp(session) })

        // Losing focus releases the button at the last point the canvas saw.
        let point = CGPoint(x: 300, y: 180)
        session.pointer(buttons: .left, at: point)
        try #require(await server.waitForEvents { $0.contains(.pointer(x: 300, y: 180, buttons: 1)) })
        session.engine.framebufferWidth = 160
        session.engine.framebufferHeight = 100
        session.pointer(buttons: [], at: point)

        try #require(await server.waitForEvents { events in
            events.contains { if case .pointer(_, _, 0) = $0 { true } else { false } }
        })
        #expect(server.events.contains(.pointer(x: 159, y: 99, buttons: 0)))
    }

    @Test func pointerEventsArriveAtTheSamePixel() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        session.click(.left, at: CGPoint(x: 123, y: 45))
        session.click(.right, at: CGPoint(x: 300, y: 199))

        let arrived = await server.waitForEvents { events in
            events.contains(.pointer(x: 300, y: 199, buttons: 0x04))
        }
        #expect(arrived)
        let pointer = server.events.filter {
            if case .pointer = $0 { return true }
            return false
        }
        #expect(pointer.contains(.pointer(x: 123, y: 45, buttons: 0x01)))
        #expect(pointer.contains(.pointer(x: 123, y: 45, buttons: 0x00)))
        #expect(pointer.contains(.pointer(x: 300, y: 199, buttons: 0x04)))
    }

    /// A server that is not a Mac is sent a wheel click for every line and,
    /// as it always was, no more than eight for one event.
    @Test func aWheelReachesAServerThatIsNotAMacAsClicks() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        // Three lines down: three clicks.
        session.scrollWheel(
            lines: (0, -3), fixed: (0, -3 << 16), points: (0, -30),
            at: CGPoint(x: 50, y: 60))
        // A fast spin of twenty-five lines up: eight.
        session.scrollWheel(
            lines: (0, 25), fixed: (0, 25 << 16), points: (0, 250),
            at: CGPoint(x: 70, y: 80))
        // And something after them, to know when all of it has arrived.
        session.click(.left, at: CGPoint(x: 5, y: 5))

        #expect(await server.waitForEvents { events in
            events.contains(.pointer(x: 5, y: 5, buttons: 0x01))
        })
        let events = server.events
        #expect(events.filter { $0 == .pointer(x: 50, y: 60, buttons: 0x10) }.count == 3)
        #expect(events.filter { $0 == .pointer(x: 70, y: 80, buttons: 0x08) }.count == 8)
    }

    /// A button that is held stays down while the wheel turns. Each click of
    /// the wheel used to be followed by a pointer event with no button in
    /// it, which let go of whatever was being dragged.
    @Test func aHeldButtonStaysDownWhileTheWheelTurns() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        let place = CGPoint(x: 40, y: 30)
        session.pointer(buttons: .left, at: place)
        session.scrollWheel(
            lines: (0, -2), fixed: (0, -2 << 16), points: (0, -20), at: place)
        session.pointer(buttons: [], at: place)

        #expect(await server.waitForEvents { events in
            events.last == .pointer(x: 40, y: 30, buttons: 0x00)
                && events.contains(.pointer(x: 40, y: 30, buttons: 0x11))
        })
        let pointer = server.events.filter {
            if case .pointer = $0 { return true }
            return false
        }
        #expect(pointer.filter { $0 == .pointer(x: 40, y: 30, buttons: 0x11) }.count == 2)
        // Let go once, at the end, and never in between.
        #expect(pointer.filter { $0 == .pointer(x: 40, y: 30, buttons: 0x00) }.count == 1)
        #expect(!pointer.contains(.pointer(x: 40, y: 30, buttons: 0x10)))
    }

    /// A Mac is sent the wheel's own numbers, however fast it turned. The
    /// eight clicks an event used to be cut down to were eight points there.
    @Test func aMacIsSentTheWheelsOwnNumbers() throws {
        let fast = try #require(RemoteSession.wheelEvent(
            lines: (0, 25), fixed: (0, 25 << 16 | 0x8000), points: (0, 262),
            natural: true, replayedAsAWheel: true, at: (10, 20)))
        #expect(fast.deltaY == 25)
        #expect(fast.fixedDeltaY == Int32(25 << 16 | 0x8000))
        #expect(fast.pointDeltaY == 262)
        #expect(fast.deltaX == 0 && fast.fixedDeltaX == 0 && fast.pointDeltaX == 0)
        #expect(fast.x == 10 && fast.y == 20)
        #expect(!fast.flags.contains(.continuous))

        // A slow notch is one line and a single point, and stays so.
        let slow = try #require(RemoteSession.wheelEvent(
            lines: (0, -1), fixed: (0, -6554), points: (0, -1),
            natural: true, replayedAsAWheel: true, at: (0, 0)))
        #expect(slow.deltaY == -1 && slow.fixedDeltaY == -6554 && slow.pointDeltaY == -1)

        // A wheel that tilts, or a second one, goes sideways.
        let sideways = try #require(RemoteSession.wheelEvent(
            lines: (3, 0), fixed: (3 << 16, 0), points: (31, 0),
            natural: true, replayedAsAWheel: true, at: (0, 0)))
        #expect(sideways.deltaX == 3 && sideways.pointDeltaX == 31 && sideways.deltaY == 0)

        // With natural scrolling off every number changes its sign.
        let turned = try #require(RemoteSession.wheelEvent(
            lines: (3, 25), fixed: (3 << 16, 25 << 16), points: (31, 262),
            natural: false, replayedAsAWheel: true, at: (0, 0)))
        #expect(turned.deltaX == -3 && turned.deltaY == -25)
        #expect(turned.fixedDeltaX == Int32(-(3 << 16)) && turned.fixedDeltaY == Int32(-(25 << 16)))
        #expect(turned.pointDeltaX == -31 && turned.pointDeltaY == -262)
    }

    @Test func aServerThatIsNotAMacIsSentNoMoreThanEightClicksAndNoneSideways() throws {
        let up = try #require(RemoteSession.wheelEvent(
            lines: (0, 25), fixed: (0, 25 << 16), points: (0, 250),
            natural: true, replayedAsAWheel: false, at: (1, 2)))
        #expect(up.deltaY == 8 && up.deltaX == 0)
        let down = try #require(RemoteSession.wheelEvent(
            lines: (4, -40), fixed: (4 << 16, -40 << 16), points: (40, -400),
            natural: true, replayedAsAWheel: false, at: (1, 2)))
        #expect(down.deltaY == -8 && down.deltaX == 0 && down.pointDeltaX == 0)
        // Sideways alone is nothing to such a server, as it always was.
        #expect(RemoteSession.wheelEvent(
            lines: (3, 0), fixed: (3 << 16, 0), points: (31, 0),
            natural: true, replayedAsAWheel: false, at: (1, 2)) == nil)
    }

    @Test func aWheelThatDidNotTurnSendsNothing() {
        for replayed in [true, false] {
            #expect(RemoteSession.wheelEvent(
                lines: (0, 0), fixed: (0, 0), points: (0, 0),
                natural: true, replayedAsAWheel: replayed, at: (1, 2)) == nil)
        }
    }

    @Test func viewportMapsViewPointsToRemotePixels() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        // A 640×400 view showing a 320×200 screen: exactly 2 points per pixel.
        session.viewport.contentSize = session.remoteSize
        let remote = try #require(session.viewport.remotePoint(for: CGPoint(x: 320, y: 200)))
        #expect(remote == CGPoint(x: 160, y: 100))
        session.click(.left, at: remote)
        #expect(await server.waitForEvents { $0.contains(.pointer(x: 160, y: 100, buttons: 0x01)) })
    }

    @Test func typingAndShortcutsSendTheRightKeys() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        session.type("Hi!")
        session.tap(.special(.returnKey))
        // A shortcut names the remote computer's own modifiers: on a PC,
        // Control-Alt-Delete is exactly those keys.
        session.send(RemoteShortcut(
            name: "Task Manager", modifiers: [.control, .option], key: .special(.forwardDelete)))

        let finished = await server.waitForEvents { events in
            events.contains(.key(keysym: Keysym.controlLeft, isDown: false))
        }
        #expect(finished)
        #expect(keys(from: server) == [
            "+48", "-48", "+69", "-69", "+21", "-21",   // H i !
            "+ff0d", "-ff0d",                           // Return
            "+ffe3", "+ffe9", "+ffff", "-ffff", "-ffe9", "-ffe3",
        ])
    }

    @Test func aMacKeyboardDrivesAPC() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        // ⌘C is Control-C on a PC, unless the user turns the swap off.
        session.hardwareModifier(.leftCommand, down: true)
        session.hardwareKeyDown(KeyStroke(key: 8, text: "c", textWithoutOption: "c", shortcutText: "c"))
        session.hardwareKeyUp(key: 8)
        session.hardwareModifier(.leftCommand, down: false)

        // Option-Q types @ on a Turkish keyboard. Alt stays out of it.
        session.hardwareModifier(.leftOption, down: true)
        session.hardwareKeyDown(KeyStroke(key: 12, text: "@", textWithoutOption: "q", shortcutText: "q"))
        session.hardwareKeyUp(key: 12)
        session.hardwareModifier(.leftOption, down: false)

        // Option held for a click is Alt.
        session.hardwareModifier(.leftOption, down: true)
        session.click(.left, at: CGPoint(x: 10, y: 10))
        session.hardwareModifier(.leftOption, down: false)

        #expect(await server.waitForEvents { $0.contains(.key(keysym: Keysym.altLeft, isDown: false)) })
        #expect(keys(from: server) == [
            "+ffe3", "+63", "-63", "-ffe3",
            "+40", "-40",
            "+ffe9", "-ffe9",
        ])
        let altDown = try #require(server.events.firstIndex(of: .key(keysym: Keysym.altLeft, isDown: true)))
        let press = try #require(server.events.firstIndex(of: .pointer(x: 10, y: 10, buttons: 0x01)))
        #expect(altDown < press)
    }

    @Test func keysHeldWhenTheKeyboardIsLostAreReleased() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        session.hardwareModifier(.leftShift, down: true)
        session.hardwareKeyDown(KeyStroke(key: 0, text: "A", textWithoutOption: "A", shortcutText: "a"))
        session.releaseHardwareKeys()

        #expect(await server.waitForEvents { $0.contains(.key(keysym: Keysym.shiftLeft, isDown: false)) })
        #expect(keys(from: server) == ["+ffe1", "+41", "-41", "-ffe1"])
    }

    /// The key events a server received, as `+keysym` and `-keysym`.
    private func keys(from server: RFBTestServer) -> [String] {
        server.events.compactMap { event -> String? in
            guard case .key(let keysym, let isDown) = event else { return nil }
            return "\(isDown ? "+" : "-")\(String(keysym, radix: 16))"
        }
    }

    @Test func latchedModifiersWrapTheNextKeyOnly() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        session.toggleLatched(.shift)
        session.tap(keysym: Keysym.character("a"))
        session.tap(keysym: Keysym.character("b"))

        #expect(await server.waitForEvents { $0.contains(.key(keysym: 0x62, isDown: false)) })
        // Shift with a letter is the capital letter.
        #expect(keys(from: server) == ["+ffe1", "+41", "-41", "-ffe1", "+62", "-62"])
        #expect(session.latchedModifiers.isEmpty)
    }

    @Test func observeOnlySendsNoInput() async throws {
        let (session, server, model) = try await makeSession { $0.settings.observeOnly = true }
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        session.click(.left, at: CGPoint(x: 10, y: 10))
        session.type("secret")
        session.send(RemoteShortcut(name: "Quit", modifiers: [.command], key: .character("q")))
        try await Task.sleep(for: .milliseconds(400))

        let input = server.events.filter {
            switch $0 {
            case .key, .pointer, .cutText: true
            default: false
            }
        }
        #expect(input.isEmpty)
    }

    @Test func passwordIsRequestedThenAccepted() async throws {
        let (session, server, model) = try await makeSession(password: "s3cret")
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()

        // Nothing saved: the first attempt is rejected and the session asks.
        #expect(await waitUntil {
            if case .awaitingCredentials = session.phase { return true }
            return false
        })

        session.submitCredentials(username: "", password: "wrong", remember: false)
        #expect(await server.waitForEvents { $0.filter { $0 == .authenticationFailed }.count >= 2 })
        #expect(await waitUntil {
            if case .awaitingCredentials(let prompt) = session.phase { return prompt.message != nil }
            return false
        })

        session.submitCredentials(username: "", password: "s3cret", remember: true)
        #expect(await waitUntil { SessionTesting.isUp(session) })
        #expect(model.credentials.password(for: session.computer.id) == "s3cret")
        #expect(model.library.computer(session.computer.id)?.lastConnectedAt != nil)
    }

    @Test func anUnreadableSavedPasswordReportsTheKeychainFailure() async throws {
        let (session, server, model) = try await makeSession(storage: UnreadableCredentials()) {
            $0.kind = .mac
        }
        defer {
            model.sessions.close(session)
            server.stop()
        }

        session.start()

        guard case .awaitingCredentials(let prompt) = session.phase else {
            Issue.record("Expected a sign-in prompt")
            return
        }
        #expect(prompt.message?.localizedCaseInsensitiveContains("keychain") == true)
    }

    @Test func anUnreadableSSHPasswordAllowsManualSignIn() async throws {
        let (session, server, model) = try await makeSession(
            storage: UnreadableCredentials(failingKind: .ssh)) {
            $0.ssh.isEnabled = true
            $0.ssh.host = $0.host
            $0.ssh.port = $0.port
            $0.ssh.username = "tunnel-user"
            $0.ssh.authentication = .password
        }
        defer {
            model.sessions.close(session)
            server.stop()
        }

        session.start()

        guard case .awaitingCredentials(let prompt) = session.phase else {
            Issue.record("Expected an SSH sign-in prompt")
            return
        }
        #expect(prompt.purpose == .secureTunnel)
        #expect(prompt.username == "tunnel-user")
        #expect(prompt.message?.contains("saved SSH password could not be read") == true)

        // A manually entered password must bypass the failing Keychain read.
        session.submitCredentials(username: "", password: "pilot", remember: false)
        #expect(session.phase == .connecting)
    }

    @Test func aPasswordOnlyPromptPreservesTheSavedUsername() async throws {
        let (session, server, model) = try await makeSession(
            password: "pilot", storage: UnreadableCredentials()) {
            $0.username = "existing-user"
        }
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let computerID = session.computer.id
        session.start()

        guard case .awaitingCredentials(let prompt) = session.phase else {
            Issue.record("Expected a sign-in prompt")
            return
        }
        #expect(!prompt.asksForUsername)
        #expect(prompt.username == "existing-user")

        // The overlay sends an empty username when it has no username field.
        session.submitCredentials(username: "", password: "pilot", remember: false)
        try #require(await waitUntil { model.library.computer(computerID)?.lastConnectedAt != nil })
        #expect(session.computer.username == "existing-user")
        #expect(model.library.computer(computerID)?.username == "existing-user")
    }

    @Test func anAddressPasswordForQuickConnectNeverEntersTheKeychain() async throws {
        let storage = InMemorySecretStorage()
        let (session, server, model) = try await makeSession(
            password: "pilot", storage: storage, quickConnect: true, addressPassword: "pilot")
        defer {
            model.sessions.close(session)
            server.stop()
        }

        #expect(storage.accounts().isEmpty)
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        #expect(storage.accounts().isEmpty)
    }

    /// Saving a quick connection to the library keeps its password, as it
    /// did when the password went to the keychain as soon as it was opened.
    @Test func savingAQuickConnectionToTheLibraryKeepsItsPassword() async throws {
        let storage = InMemorySecretStorage()
        let (session, server, model) = try await makeSession(
            password: "pilot", storage: storage, quickConnect: true, addressPassword: "pilot")
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        #expect(storage.accounts().isEmpty)

        session.saveToLibrary()

        #expect(model.library.computer(session.computer.id) != nil)
        #expect(CredentialStore(storage: storage).password(for: session.computer.id) == "pilot")
    }

    @Test func quickConnectRetriesWithTheEnteredPasswordWithoutStoringIt() async throws {
        let storage = InMemorySecretStorage()
        let (session, server, model) = try await makeSession(
            password: "pilot", storage: storage, quickConnect: true)
        defer {
            model.sessions.close(session)
            server.stop()
        }

        session.start()
        try #require(await waitUntil {
            if case .awaitingCredentials = session.phase { return true }
            return false
        })
        session.submitCredentials(username: "", password: "pilot", remember: true)
        try #require(await waitUntil { SessionTesting.isUp(session) })
        #expect(storage.accounts().isEmpty)

        server.endSessions(announced: true)
        try #require(await waitUntil {
            if case .failed = session.phase { return true }
            return false
        })
        session.retry()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        #expect(storage.accounts().isEmpty)
    }

    @Test func aRefusedConnectionReportsFailure() async throws {
        let (session, server, model) = try await makeSession()
        // Nothing is listening once the server has stopped.
        server.stop()
        try await Task.sleep(for: .milliseconds(200))
        defer { model.sessions.close(session) }
        session.start()

        // The engine dials a few times, for networks that only come up when
        // asked. A refusal ends each attempt at once, so that takes seconds
        // rather than a connect timeout per attempt.
        #expect(await waitUntil(timeout: .seconds(8)) {
            if case .failed = session.phase { return true }
            return false
        })
        guard case .failed(let message) = session.phase else { return }
        #expect(message.contains("refused"))
    }

    /// Someone at the other computer who ends the session has sent the
    /// viewer away. Coming straight back, as after a network fault, would
    /// undo what they just did.
    @Test func aSessionEndedAtTheOtherComputerStaysEnded() async throws {
        let (session, server, _) = try await makeSession()
        defer { server.stop() }
        #expect(session.settings.reconnectAutomatically)
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        server.clearEvents()

        server.endSessions(announced: true)
        #expect(await waitUntil {
            if case .failed = session.phase { return true }
            return false
        })
        guard case .failed(let message) = session.phase else { return }
        #expect(message.contains("ended from the other computer"))

        // Long enough for a reconnect, had one been coming.
        try await Task.sleep(for: .seconds(3))
        #expect(!server.events.contains(.connected))
        #expect(session.phase == .failed(message))

        // Asking for it is another matter.
        session.retry()
        #expect(await waitUntil { SessionTesting.isUp(session) })
    }

    /// The counterpart: a connection that just drops is a fault, and the
    /// session comes back by itself.
    @Test func aDroppedConnectionIsReopened() async throws {
        let (session, server, _) = try await makeSession()
        defer { server.stop() }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        server.clearEvents()

        server.endSessions(announced: false)
        #expect(await server.waitForEvents(timeout: .seconds(15)) { $0.contains(.connected) })
        #expect(await waitUntil { SessionTesting.isUp(session) })
    }

    /// What went wrong with a picture that has not changed since is only set
    /// right by the whole of it, which a Mac sends as a session begins.
    @Test func reconnectingStartsAnewInTheSameSession() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.reconnect()
        #expect(session.phase == .idle)
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        #expect(await waitUntil { SessionTesting.hasPicture(session) })
        server.clearEvents()

        session.reconnect()
        #expect(await server.waitForEvents(timeout: .seconds(15)) { $0.contains(.connected) })
        #expect(await waitUntil { SessionTesting.isUp(session) })
        #expect(await waitUntil { SessionTesting.hasPicture(session) })
        #expect(model.sessions.sessions.map(\.id) == [session.id])
    }

    /// Folding a phone is not an edit to how the computer connects.
    @Test func aChangeOfPostureIsNotSavedAsASetting() async throws {
        let (session, server, model) = try await makeSession { computer in
            computer.settings.postures.folded = PosturePresets.Preset(
                touchInput: .touch, moreSpace: true)
        }
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        // Nothing has been said about how the device is held: a phone that
        // does not fold, or one whose hinge the system does not report.
        #expect(session.devicePosture == nil)
        #expect(session.settings.touchInput == .trackpad)

        session.devicePostureChanged(to: .folded)
        #expect(session.devicePosture == .folded)
        #expect(session.settings.touchInput == .touch)
        #expect(session.settings.minimumDesktopSize == CGSize(width: 1024, height: 600))

        // What is saved, and what a settings sheet would edit, is still the
        // answer for the phone open. Unfolding would otherwise leave the
        // folded posture behind as though someone had typed it in.
        #expect(session.computer.settings.touchInput == .trackpad)
        #expect(session.computer.settings.minimumDesktopSize == CGSize(width: 720, height: 600))
        let saved = try #require(model.library.computer(session.computer.id))
        #expect(saved.settings.touchInput == .trackpad)

        // And only what the posture had an opinion about comes apart again.
        session.devicePostureChanged(to: .open)
        #expect(session.settings.touchInput == .trackpad)
        #expect(session.settings.postures.folded.touchInput == .touch)
    }

    /// A computer's settings go to every device it is synced to. What they
    /// say for a folding phone held open is not for a Mac, an iPad or a phone
    /// that does not fold, which were all taken for open and given it.
    @Test func aDeviceWhoseHingeHasSaidNothingUsesTheComputersOwnSettings() async throws {
        let (session, server, model) = try await makeSession { computer in
            computer.settings.postures = .foldableDefaults
        }
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        #expect(session.devicePosture == nil)
        #expect(session.settings == session.computer.settings)
        // Open, the suggested answers ask for more space.
        #expect(!session.settings.moreSpace)

        // Once a hinge says the phone is open, they are used,
        session.devicePostureChanged(to: .open)
        #expect(session.settings.moreSpace)
        // and when there is no hinge to say any more, they are not.
        session.devicePostureChanged(to: nil)
        #expect(session.settings == session.computer.settings)
    }

    /// The session's own controls change what is in force. With a folded
    /// phone's answer in force, Touch Mode and More Space used to change the
    /// computer's own settings, which the answer then overruled: the button
    /// did nothing.
    @Test func aSessionsControlsChangeWhatIsInForce() async throws {
        let (session, server, model) = try await makeSession { computer in
            computer.settings.postures.folded = PosturePresets.Preset(
                touchInput: .touch, moreSpace: true)
        }
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        session.devicePostureChanged(to: .folded)
        #expect(session.settings.touchInput == .touch)

        // What the Touch Mode button and the More Space switch do.
        session.update { $0.touchInput = $0.touchInput == .trackpad ? .touch : .trackpad }
        session.update { $0.moreSpace = false }
        #expect(session.settings.touchInput == .trackpad)
        #expect(!session.settings.moreSpace)

        // Kept as the folded phone's answers, and saved as them.
        let saved = try #require(model.library.computer(session.computer.id))
        #expect(saved.settings.postures.folded.touchInput == .trackpad)
        #expect(saved.settings.postures.folded.moreSpace == false)
        #expect(saved.settings.touchInput == .trackpad)

        // A setting folded has no answer for is the computer's own.
        session.update { $0.scaling = .fill }
        #expect(session.computer.settings.scaling == .fill)
        session.devicePostureChanged(to: .open)
        #expect(session.settings.scaling == .fill)
    }

    /// A Mac that answered a small desktop with one of its own choosing is
    /// asked for the size every Mac gives for as long as the app runs, when
    /// it is connected to again as well.
    @Test func aMacThatTurnedASmallDesktopDownIsAskedForMoreRoomWhenConnectedToAgain() {
        let computer = Computer(
            name: "Mac", host: "127.0.0.1", port: 5900, kind: .mac, settings: .defaults(for: .mac))
        let small = RemoteSession.configuration(for: computer).matchClientMinimumPointSize
        #expect(small == CGSize(width: 720, height: 600))

        RemoteSession.refusesSmallDesktops.insert(computer.id)
        defer { RemoteSession.refusesSmallDesktops.remove(computer.id) }
        let again = RemoteSession.configuration(for: computer).matchClientMinimumPointSize
        #expect(again == CGSize(width: 1024, height: 600))
    }

    /// Only a fold is waited out. A window resized, a phone turned or a
    /// keyboard brought up is asked for at once, as it always was; every
    /// change of size used to wait 300 ms.
    @Test func aChangeOfSizeThatIsNotAFoldIsAskedForAtOnce() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        session.viewDidResize(to: CGSize(width: 640, height: 400), displayScale: 2)
        session.viewDidResize(to: CGSize(width: 400, height: 640), displayScale: 2)
        #expect(session.lastRequestedViewSize == CGSize(width: 400, height: 640))
        // And on a phone whose hinge has spoken, too, while it is not folded.
        session.devicePostureChanged(to: .open)
        session.viewDidResize(to: CGSize(width: 640, height: 400), displayScale: 2)
        #expect(session.lastRequestedViewSize == CGSize(width: 640, height: 400))
    }

    /// A fold passes the window through a run of sizes. Only the one it comes
    /// to rest at is asked for.
    @Test func aFoldIsAskedForOnceItsSizeHasComeToRest() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        session.devicePostureChanged(to: .open)
        session.viewDidResize(to: CGSize(width: 669, height: 935), displayScale: 3)
        let before = session.displaySizeRequestCount

        // Sizes the Simulator's Duo went through as it was folded shut.
        session.devicePostureChanged(to: .folded)
        for size in [CGSize(width: 669, height: 475), CGSize(width: 669, height: 935),
                     CGSize(width: 669, height: 933), CGSize(width: 594, height: 463)] {
            session.viewDidResize(to: size, displayScale: 3)
        }
        #expect(session.displaySizeRequestCount == before)
        #expect(await waitUntil { session.displaySizeRequestCount > before })
        try await Task.sleep(for: .milliseconds(500))
        #expect(session.displaySizeRequestCount == before + 1)
        #expect(session.lastRequestedViewSize == CGSize(width: 594, height: 463))
    }

    /// A hinge going back and forth between two postures that want desktops
    /// of different sizes used to start the wait afresh each time, and the
    /// desktop was never asked for while it went on. The deadline holds.
    @Test func aPhoneFoldedBackAndForthIsStillAskedForADesktop() async throws {
        let (session, server, model) = try await makeSession { computer in
            computer.settings.postures.open = PosturePresets.Preset(moreSpace: true)
            computer.settings.postures.folded = PosturePresets.Preset(moreSpace: false)
        }
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        session.devicePostureChanged(to: .open)
        session.viewDidResize(to: CGSize(width: 669, height: 935), displayScale: 3)
        let before = session.displaySizeRequestCount

        // Every quarter of a second for three and a half: shorter than the
        // wait for the size to come to rest.
        let start = ContinuousClock.now
        var askedAfter: Duration?
        for step in 0..<14 {
            session.devicePostureChanged(to: step.isMultiple(of: 2) ? .folded : .open)
            session.viewDidResize(
                to: CGSize(width: 594 + step % 2 * 75, height: 463 + step % 2 * 472), displayScale: 3)
            try await Task.sleep(for: .milliseconds(250))
            if askedAfter == nil, session.displaySizeRequestCount > before {
                askedAfter = ContinuousClock.now - start
            }
        }
        let asked = try #require(askedAfter)
        #expect(asked < .seconds(3))
    }

    /// The views that show a session start it as they appear, and with a
    /// display they appear again each time it is plugged in or taken out.
    /// A session that is waiting for a password is not started over by
    /// that: it used to dial again and forget why it had asked.
    @Test func aSessionsViewsStartItOnlyOnce() async throws {
        let (session, server, model) = try await makeSession(password: "s3cret")
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.startIfNeverStarted()
        #expect(await waitUntil {
            if case .awaitingCredentials = session.phase { return true }
            return false
        })
        session.submitCredentials(username: "", password: "wrong", remember: false)
        #expect(await waitUntil {
            if case .awaitingCredentials(let prompt) = session.phase { return prompt.message != nil }
            return false
        })
        let attempts = server.events.filter { $0 == .connected }.count

        session.startIfNeverStarted()
        try await Task.sleep(for: .milliseconds(500))
        #expect(server.events.filter { $0 == .connected }.count == attempts)
        if case .awaitingCredentials(let prompt) = session.phase {
            #expect(prompt.message != nil)
        } else {
            Issue.record("no longer asking for the password: \(session.phase)")
        }
    }

    @Test func endingASessionDisconnects() async throws {
        let (session, server, model) = try await makeSession()
        defer { server.stop() }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })

        model.sessions.close(session)
        #expect(session.phase == .ended)
        #expect(await server.waitForEvents { $0.contains(.disconnected) })
        #expect(model.sessions.sessions.isEmpty)
    }

    // MARK: Out of sight

    /// Whether the session shows what the server shows now, at a few places.
    private func showsTheServersPicture(_ session: RemoteSession, _ server: RFBTestServer) -> Bool {
        guard let image = session.screenshot(), let pixels = Pixels(image) else { return false }
        return [(10, 10), (160, 100), (300, 190)].allSatisfy { x, y in
            let colour = server.color(atX: x, y: y)
            return pixels.isClose(
                to: (Int(colour.red), Int(colour.green), Int(colour.blue)), atX: x, y: y)
        }
    }

    /// The app declares the background mode for audio, which Picture in
    /// Picture needs and which keeps an app running for as long as it plays.
    /// Put away without the window, a session plays nothing and shows
    /// nothing, as when the app was simply suspended, and goes on where it
    /// is once the app is back, with what changed meanwhile.
    @Test func aSessionPutAwayWithoutItsWindowStopsUntilTheAppIsBack() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let presenter = session.engine.framebufferPresenter
        session.start()
        #expect(await waitUntil { session.phase == .connected && presenter.hasContents })

        session.appMovedToBackground(true)
        #expect(session.engine.suspendsRemoteAudio)
        #expect(session.engine.suspendsDisplayPresentation)
        let shown = presenter.presentedFrameCount
        server.setImage(try #require(DemoDesktop.image(width: 320, height: 200, style: .sunrise)))
        try await Task.sleep(for: .milliseconds(600))
        #expect(presenter.presentedFrameCount == shown, "Nothing is shown in the background")

        session.appMovedToBackground(false)
        #expect(!session.engine.suspendsRemoteAudio)
        #expect(!session.engine.suspendsDisplayPresentation)
        // The remote screen is still by now, and still what changed is shown.
        #expect(await waitUntil { showsTheServersPicture(session, server) })
        #expect(session.phase == .connected)
    }

    @Test func aSessionWithItsWindowUpGoesOnInTheBackground() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        let presenter = session.engine.framebufferPresenter
        session.start()
        #expect(await waitUntil { session.phase == .connected && presenter.hasContents })

        session.pictureInPictureChanged(isUp: true)
        session.appMovedToBackground(true)
        #expect(!session.engine.suspendsRemoteAudio)
        #expect(!session.engine.suspendsDisplayPresentation)
        server.setImage(try #require(DemoDesktop.image(width: 320, height: 200, style: .sunrise)))
        #expect(await waitUntil { showsTheServersPicture(session, server) })
    }

    @Test func closingTheWindowInTheBackgroundStopsTheSessionAsLeavingWithoutItWould() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        session.pictureInPictureChanged(isUp: true)
        session.appMovedToBackground(true)

        session.pictureInPictureChanged(isUp: false)

        #expect(session.engine.suspendsRemoteAudio)
        #expect(session.engine.suspendsDisplayPresentation)
    }

    /// A Picture in Picture window that is up stays up while the session
    /// reconnects, through every phase it passes on the way back.
    @Test func aWindowStaysUpWhileTheSessionReconnects() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            model.sessions.close(session)
            server.stop()
        }
        session.start()
        #expect(await waitUntil { SessionTesting.isUp(session) })
        server.clearEvents()

        var phases: [RemoteSession.Phase] = []
        server.endSessions(announced: false)
        let reconnected = await waitUntil(timeout: .seconds(15)) {
            if phases.last != session.phase {
                phases.append(session.phase)
            }
            return server.events.contains(.connected) && session.phase == .connected
        }
        #expect(reconnected)
        let windowStays = phases.allSatisfy { $0.keepsPictureInPicture }
        #expect(windowStays, "\(phases)")
    }

    /// It closes once the session needs the person, or has ended: they have
    /// to come back to the app for it.
    /// A Mac someone else is using puts its question again on every
    /// reconnection. The user is asked once for each connection they make;
    /// trying again is a new one.
    @Test func aMacSomeoneElseIsUsingIsAskedAboutOncePerConnection() async throws {
        let (session, server, _) = try await makeSession()
        defer { server.stop() }
        let request = VNCConfiguration.SessionChoiceRequest(
            host: "127.0.0.1", port: 5900, consoleUserName: "Agent")
        let isAsking = {
            if case .awaitingSessionChoice = session.phase { return true }
            return false
        }

        let first = Task { await session.chooseSession(request) }
        #expect(await waitUntil { isAsking() })
        #expect(session.phase == .awaitingSessionChoice(.init(consoleUserName: "Agent")))
        session.answerSessionChoice(.ownSession)
        #expect(await first.value == .ownSession)

        #expect(await session.chooseSession(request) == .ownSession)
        #expect(!isAsking())

        session.retry()
        let again = Task { await session.chooseSession(request) }
        #expect(await waitUntil { isAsking() })
        session.end()
        #expect(await again.value == nil)
    }

    @Test func aWindowClosesOnceTheSessionNeedsSomeoneOrHasEnded() {
        let signIn = RemoteSession.CredentialPrompt(message: nil, username: "", asksForUsername: true)
        let key = RemoteSession.HostKeyPrompt(
            host: "example", port: 22, keyType: "ssh-ed25519", fingerprint: "SHA256:x")
        #expect(!RemoteSession.Phase.awaitingCredentials(signIn).keepsPictureInPicture)
        #expect(!RemoteSession.Phase.awaitingHostKey(key).keepsPictureInPicture)
        #expect(!RemoteSession.Phase.awaitingSessionChoice(.init(consoleUserName: "Agent")).keepsPictureInPicture)
        #expect(!RemoteSession.Phase.failed("The computer did not answer.").keepsPictureInPicture)
        #expect(!RemoteSession.Phase.ended.keepsPictureInPicture)
        #expect(!RemoteSession.Phase.idle.keepsPictureInPicture)
        #expect(RemoteSession.Phase.connected.keepsPictureInPicture)
        #expect(RemoteSession.Phase.connecting.keepsPictureInPicture)
        #expect(RemoteSession.Phase.reconnecting(attempt: 2).keepsPictureInPicture)
    }

    /// While the device may be locked the engine draws nothing, which is
    /// what keeps the app from being killed for drawing then. A change made
    /// in that time is shown once the device is unlocked, though the screen
    /// sends nothing more after it.
    @Test func whatChangedWhileTheDeviceWasLockedIsShownOnceItIsUnlocked() async throws {
        let (session, server, model) = try await makeSession()
        defer {
            VNCPresentationPolicy.isPresentationProhibited = { false }
            model.sessions.close(session)
            server.stop()
        }
        let presenter = session.engine.framebufferPresenter
        session.start()
        #expect(await waitUntil { session.phase == .connected && presenter.hasContents })

        VNCPresentationPolicy.isPresentationProhibited = { true }
        let shown = presenter.presentedFrameCount
        server.setImage(try #require(DemoDesktop.image(width: 320, height: 200, style: .sunrise)))
        try await Task.sleep(for: .milliseconds(600))
        #expect(presenter.presentedFrameCount == shown, "Nothing is drawn while locked")

        VNCPresentationPolicy.isPresentationProhibited = { false }
        session.deviceWasUnlocked()
        #expect(await waitUntil { showsTheServersPicture(session, server) })
    }
}

/// Read access to an image's pixels, for assertions.
private struct Pixels {
    private let data: [UInt8]
    private let width: Int

    init?(_ image: CGImage) {
        width = image.width
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        data = bytes
    }

    /// Whether the pixel at (x, y), counted from the top left, is within a
    /// small tolerance of `color`. Colour management may nudge values.
    func isClose(to color: (Int, Int, Int), atX x: Int, y: Int, tolerance: Int = 12) -> Bool {
        let offset = (y * width + x) * 4
        return abs(Int(data[offset]) - color.0) <= tolerance
            && abs(Int(data[offset + 1]) - color.1) <= tolerance
            && abs(Int(data[offset + 2]) - color.2) <= tolerance
    }
}

private struct UnreadableCredentials: SecretStorage {
    struct ReadFailure: LocalizedError {
        var errorDescription: String? { "The keychain could not be read." }
    }

    var failingKind: CredentialStore.Kind?

    func data(account: String) throws -> Data? {
        if let failingKind, !account.hasSuffix(".\(failingKind.rawValue)") { return nil }
        throw ReadFailure()
    }
    func set(_ data: Data?, account: String) throws {}
    func accounts() -> [String] { [] }
}
