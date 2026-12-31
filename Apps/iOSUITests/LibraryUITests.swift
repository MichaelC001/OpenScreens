import notify
import RFBTestServer
import UIKit
import XCTest

/// The library and what is opened from it, with a library of samples.
@MainActor
final class LibraryUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        let data = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensUITests-\(UUID().uuidString)")
        app.launchEnvironment["OPENSCREENS_DATA_DIR"] = data.path
        app.launchEnvironment["OPENSCREENS_SAMPLE_DATA"] = "1"
        self.app = app
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    /// Quick Connect looked at the clipboard by itself as it opened, for an
    /// address to offer. That has the system ask whether the app may read
    /// what was copied in another, and without leave there was no Paste.
    func testAnAddressCopiedInAnotherAppIsPastedIntoQuickConnect() throws {
        // The test is an app of its own.
        UIPasteboard.general.string = "vnc://studio.local"
        app.launch()
        let quickConnect = app.buttons["Quick Connect"].firstMatch
        XCTAssertTrue(quickConnect.waitForExistence(timeout: 20))
        quickConnect.tap()

        let address = app.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Quick Connect never opened")
        let paste = app.buttons["Paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "no way to paste")
        paste.tap()

        let pasted = expectation(
            for: NSPredicate(format: "value == %@", "vnc://studio.local"), evaluatedWith: address)
        wait(for: [pasted], timeout: 5)
        XCTAssertTrue(app.buttons["Connect"].firstMatch.isEnabled)
    }

    /// A form on iPhone and iPad shows only the example in a text field, and
    /// a new computer's said “Optional” with no word of what was.
    func testTheFieldsOfANewComputerSayWhatTheyAreFor() throws {
        app.launch()
        let add = app.buttons["Add Computer"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 10), "the editor never opened")
        for name in ["Name", "Address", "Port", "User Name", "Password"] {
            let label = app.staticTexts[name].firstMatch
            for _ in 0..<3 where !label.exists { app.swipeUp() }
            XCTAssertTrue(label.exists, "nothing says which field is for: \(name)")
        }
    }

    /// Whether to connect to the address of a link was asked over the
    /// library, for which the screen of the session went away. It ran on
    /// without one, whatever the answer was, with nowhere to end it from.
    func testALinkIsAskedAboutInFrontOfTheSessionOnScreen() async throws {
        let image = try XCTUnwrap(DemoDesktop.image(width: 800, height: 600))
        let first = RFBTestServer(image: image), second = RFBTestServer(image: image)
        defer {
            first.stop()
            second.stop()
        }
        let ports = (first: try await first.start(), second: try await second.start())
        app.launchEnvironment["OPENSCREENS_CONNECT"] = "vnc://127.0.0.1:\(ports.first)"
        app.launchEnvironment["OPENSCREENS_KIND"] = "linux"
        app.launch()
        let isConnected = await first.waitForEvents(timeout: .seconds(20)) { $0.contains(.connected) }
        XCTAssertTrue(isConnected, "the app never connected")
        let screen = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Screen of")).firstMatch
        XCTAssertTrue(screen.waitForExistence(timeout: 10), "the remote screen never appeared")

        let link = try XCTUnwrap(URL(string: "openscreens://127.0.0.1:\(ports.second)?kind=linux"))
        let question = app.alerts.firstMatch
        XCUIDevice.shared.system.open(link)
        XCTAssertTrue(question.waitForExistence(timeout: 10), "the link was not asked about")
        XCTAssertTrue(screen.exists, "the question took the session's screen away")
        question.buttons["Cancel"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(screen.exists)
        XCTAssertFalse(first.events.contains(.disconnected))
        XCTAssertFalse(second.events.contains(.connected))

        XCUIDevice.shared.system.open(link)
        XCTAssertTrue(question.waitForExistence(timeout: 10), "the link was not asked about")
        question.buttons["Connect"].tap()
        let hasMoved = await second.waitForEvents(timeout: .seconds(20)) { $0.contains(.connected) }
        XCTAssertTrue(hasMoved, "the app never connected to the link's address")
        let hasEnded = await first.waitForEvents(timeout: .seconds(5)) { $0.contains(.disconnected) }
        XCTAssertTrue(hasEnded, "the session before is still running")
        XCTAssertTrue(screen.waitForExistence(timeout: 10))
        let isDrawn = await showsAPicture()
        XCTAssertTrue(isDrawn, "the new session's screen stayed black")
    }

    /// A sheet that was open when the app was left lay in front of the lock
    /// when it was back, and could be used: the settings, say, where the lock
    /// is turned off.
    func testTheLockCoversAnOpenSheet() throws {
        let face = SimulatedFace()
        defer { face.forget() }
        app.launchArguments = ["-requiresAuthentication", "YES"]
        app.launch()
        let lock = app.staticTexts["OpenScreens Is Locked"].firstMatch
        XCTAssertTrue(lock.waitForExistence(timeout: 20), "the app did not lock")
        XCTAssertTrue(face.unlock(until: { !lock.exists }), "the lock did not open")

        app.buttons["Quick Connect"].firstMatch.tap()
        let address = app.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Quick Connect never opened")
        address.typeText("studio.local")
        // An iPhone Duo in the Simulator does not go home when it is told to.
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()

        XCTAssertTrue(lock.waitForExistence(timeout: 10), "the app did not lock again")
        XCTAssertFalse(address.isHittable, "the sheet is in front of the lock")

        // Behind the lock it is as it was left.
        XCTAssertTrue(face.unlock(until: { !lock.exists }), "the lock did not open")
        XCTAssertTrue(address.isHittable)
        XCTAssertEqual(address.value as? String, "studio.local")
    }

    /// Cancel gave the app its turn back, and it asked again at once: nobody
    /// got past that to the button on the lock.
    func testCancelAtTheLockIsAnAnswer() throws {
        let face = SimulatedFace()
        defer { face.forget() }
        app.launchArguments = ["-requiresAuthentication", "YES"]
        app.launch()
        let lock = app.staticTexts["OpenScreens Is Locked"].firstMatch
        XCTAssertTrue(lock.waitForExistence(timeout: 20), "the app did not lock")
        XCTAssertTrue(face.cancel(), "nobody was asked for")

        RunLoop.current.run(until: .now + 2)
        let unlock = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Unlock'")).firstMatch
        XCTAssertTrue(unlock.isEnabled, "the app asked again")
        unlock.tap()
        XCTAssertTrue(face.unlock(until: { !lock.exists }), "the lock did not open")
    }

    /// A library that was damaged was put aside without a word, and an empty
    /// one took its place, as if everything in it had been deleted.
    func testADamagedLibraryIsSpokenOf() throws {
        let folder = URL(filePath: try XCTUnwrap(app.launchEnvironment["OPENSCREENS_DATA_DIR"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not a library".utf8).write(to: folder.appending(path: "Library.json"))
        app.launchEnvironment["OPENSCREENS_SAMPLE_DATA"] = nil
        app.launch()

        let notice = app.staticTexts["Your library could not be read"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "nothing was said")
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.lifetime = .keepAlways
        add(picture)
        app.buttons["OK"].firstMatch.tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5), "the notice stayed")
    }

    /// Waits for something other than black in the middle of the screen.
    private func showsAPicture() async -> Bool {
        for _ in 0..<20 {
            var middle: [UInt8] = [0, 0, 0, 0]
            if let picture = XCUIScreen.main.screenshot().image.cgImage {
                let context = CGContext(
                    data: &middle, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(picture, in: CGRect(
                    x: -picture.width / 2, y: -picture.height / 2, width: picture.width, height: picture.height))
            }
            if middle[..<3].contains(where: { $0 > 40 }) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }
}

/// The face, or the finger, that a simulator takes for its owner's.
@MainActor
private struct SimulatedFace {
    private static let enrollment = "com.apple.BiometricKit.enrollmentChanged"

    init() {
        enroll(true)
    }

    func forget() {
        enroll(false)
    }

    private func enroll(_ isEnrolled: Bool) {
        var token: Int32 = 0
        notify_register_check(Self.enrollment, &token)
        notify_set_state(token, isEnrolled ? 1 : 0)
        notify_post(Self.enrollment)
        notify_cancel(token)
    }

    /// Shows somebody else until the system says that it does not know them,
    /// and presses Cancel: the last button there, in any language.
    @MainActor
    func cancel() -> Bool {
        let question = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        for _ in 0..<20 {
            notify_post("com.apple.BiometricKit_Sim.pearl.nomatch")
            notify_post("com.apple.BiometricKit_Sim.fingerTouch.nomatch")
            RunLoop.current.run(until: .now + 0.5)
            guard question.exists, let cancel = question.buttons.allElementsBoundByIndex.last,
                  cancel.isHittable else { continue }
            cancel.tap()
            return true
        }
        return false
    }

    /// Shows the owner until the app has seen them. The system takes a moment
    /// to start looking, and what it is shown before counts for nothing.
    func unlock(until isUnlocked: () -> Bool) -> Bool {
        for _ in 0..<20 {
            notify_post("com.apple.BiometricKit_Sim.pearl.match")
            notify_post("com.apple.BiometricKit_Sim.fingerTouch.match")
            RunLoop.current.run(until: .now + 0.5)
            if isUnlocked() { return true }
        }
        return false
    }
}
