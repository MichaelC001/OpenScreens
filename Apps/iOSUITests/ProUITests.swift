import RFBTestServer
import XCTest

/// Buying OpenScreens Pro, and what somebody without it sees, with a
/// stand-in for the App Store: no money changes hands.
@MainActor
final class ProUITests: XCTestCase {
    private var app: XCUIApplication!
    private var server: RFBTestServer?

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
        server?.stop()
    }

    /// Whatever has this for its label, whatever kind of element it is.
    private func element(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func element(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Keeps a picture of the screen with the test, to look at afterwards.
    private func keepPicture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Scrolls a page down a little at a time until an element can be tapped.
    /// Not from low down, where the price is and nothing scrolls.
    private func scroll(to element: XCUIElement) {
        for _ in 0..<8 where !element.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
        }
    }

    private func openSettings() {
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "no way to Settings")
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    private func openProPage() {
        openSettings()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "OpenScreens Pro")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Settings does not lead to Pro")
        row.tap()
        XCTAssertTrue(app.navigationBars["OpenScreens Pro"].waitForExistence(timeout: 5))
    }

    /// Buys the plan that is chosen: the year, until another is.
    private var buyButton: XCUIElement { app.buttons["BuyPro"] }

    private func card(_ plan: String) -> XCUIElement { app.buttons["ProPlan.\(plan)"] }

    /// The page's own way back, where it is over something else.
    private var closeButton: XCUIElement { app.navigationBars["OpenScreens Pro"].buttons.firstMatch }

    func testBuyingProFromSettings() throws {
        app.launchEnvironment["OPENSCREENS_PRO"] = "free"
        app.launch()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 5), "no price to buy it for")
        // Each plan says what is charged and how often, and so does the page
        // about the one that is chosen.
        for (plan, says, button, terms) in [
            ("monthly", "Monthly, $2.99 a month", "Get Pro for $2.99 a Month", "$2.99 every month until you cancel."),
            ("lifetime", "Lifetime, $29.99 once", "Buy Once for $29.99", "No subscription."),
            ("yearly", "Yearly, $14.99 a year, 14 days free first, $1.25 a month", "Try OpenScreens Pro",
             "$14.99 a year after 14 free days, until you cancel."),
        ] {
            XCTAssertEqual(card(plan).label, says)
            card(plan).tap()
            XCTAssertTrue(card(plan).isSelected, "\(plan) cannot be chosen")
            XCTAssertEqual(buyButton.label, button)
            XCTAssertTrue(element(containing: terms).isHittable, "it does not say: \(terms)")
        }
        // What App Review looks for besides: a way to have it back, and who
        // hears of it and under what terms.
        keepPicture("Pro page")
        for label in ["Restore Purchases", "Privacy Policy", "Terms of Use"] {
            scroll(to: element(label))
            XCTAssertTrue(element(label).isHittable, "no \(label)")
        }

        // From down here, where the price still is.
        XCTAssertTrue(buyButton.isHittable, "the price went out of view")
        buyButton.tap()
        let thanks = element(containing: "You have OpenScreens Pro")
        XCTAssertTrue(thanks.waitForExistence(timeout: 5), "nothing was bought")
        let isSeen = expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: thanks)
        wait(for: [isSeen], timeout: 5)
        XCTAssertFalse(buyButton.exists, "it can be bought twice")
        XCTAssertFalse(app.buttons["Restore Purchases"].exists)
        keepPicture("Pro bought")

        // What they have, until when, and where to change that.
        XCTAssertTrue(element(containing: "Then $14.99 a year.").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["ManageSubscription"].isHittable, "it cannot be cancelled here")

        // Whoever would rather pay once can, and is told of what still runs.
        let once = app.buttons["BuyLifetime"]
        XCTAssertTrue(once.isHittable, "there is no way to pay once")
        once.tap()
        XCTAssertTrue(element(containing: "Your subscription still renews by itself").waitForExistence(timeout: 5))
        XCTAssertFalse(once.exists)
        keepPicture("Pro bought for good, with a subscription")

        app.navigationBars["OpenScreens Pro"].buttons.firstMatch.tap()
        XCTAssertTrue(element(containing: "You have it").waitForExistence(timeout: 5))
    }

    /// Whoever subscribes sees in Settings what becomes of it.
    func testSettingsSayWhatBecomesOfASubscription() throws {
        for (behaviour, says) in [
            ("yearly", "Renews on"), ("cancelled", "Cancelled. You have Pro until"),
            ("unpaid", "The App Store could not take the payment"),
        ] {
            app.launchEnvironment["OPENSCREENS_PRO"] = behaviour
            app.launch()
            openProPage()
            XCTAssertTrue(element(containing: says).waitForExistence(timeout: 5), "\(behaviour): not on the page")
            XCTAssertTrue(app.buttons["ManageSubscription"].isHittable, "\(behaviour): nowhere to change it")
            // Whoever has lost it can also buy it anew.
            XCTAssertEqual(buyButton.exists, behaviour == "unpaid", behaviour)
            keepPicture("Pro, \(behaviour)")
            app.navigationBars["OpenScreens Pro"].buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
            XCTAssertTrue(element(containing: says).waitForExistence(timeout: 5), "\(behaviour): not in Settings")
            app.terminate()
        }
    }

    /// Every way a purchase can end but one, and what the person is told.
    func testAPurchaseThatDoesNotGoThroughSaysSo() throws {
        app.launchEnvironment["OPENSCREENS_PRO"] = "failing"
        app.launch()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 5))
        buyButton.tap()
        let failure = element("The stand-in store was told to fail.")
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertTrue(buyButton.isEnabled, "it cannot be tried again")
        // It was about then, and not about the next time.
        app.navigationBars["OpenScreens Pro"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "OpenScreens Pro")).firstMatch.tap()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 5))
        XCTAssertFalse(failure.exists, "an old failure is still there")
        app.terminate()

        app.launchEnvironment["OPENSCREENS_PRO"] = "waiting"
        app.launch()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 5))
        buyButton.tap()
        XCTAssertTrue(element(containing: "Waiting for approval").waitForExistence(timeout: 5))
        keepPicture("Pro waiting for approval")
        // Whoever asks for something else meanwhile gets an answer too.
        app.buttons["Restore Purchases"].tap()
        XCTAssertTrue(element(containing: "The App Store has no OpenScreens Pro").waitForExistence(timeout: 5))
        XCTAssertTrue(element(containing: "Waiting for approval").exists)
        app.terminate()

        app.launchEnvironment["OPENSCREENS_PRO"] = "offline"
        app.launch()
        openProPage()
        XCTAssertTrue(element("The App Store cannot be reached right now.").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Try Again"].exists)
    }

    func testAPurchaseMadeBeforeIsRestored() throws {
        app.launchEnvironment["OPENSCREENS_PRO"] = "lost"
        app.launch()
        openProPage()
        // Not looked for further down: whoever taps it has to see what
        // comes of it, which is said at the top.
        let restore = app.buttons["Restore Purchases"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        XCTAssertTrue(restore.isHittable)
        restore.tap()
        XCTAssertTrue(element(containing: "You have OpenScreens Pro").waitForExistence(timeout: 5))
    }

    func testRestoringWithNothingBoughtSaysSo() throws {
        app.launchEnvironment["OPENSCREENS_PRO"] = "free"
        app.launch()
        openProPage()
        let restore = app.buttons["Restore Purchases"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        let answer = element(containing: "The App Store has no OpenScreens Pro")
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        XCTAssertTrue(answer.isHittable, "the answer is off the screen")
        keepPicture("Nothing to restore")
    }

    /// An app built from the source sells nothing and says nothing of it.
    func testAnAppThatSellsNothingSaysNothingOfPro() throws {
        app.launch()
        openSettings()
        XCTAssertTrue(app.buttons["General"].waitForExistence(timeout: 5))
        XCTAssertFalse(element(containing: "OpenScreens Pro").exists)
    }

    // MARK: - In the library

    /// What is left is said before a session is opened, above computers that
    /// have High Performance, and leads to the page.
    func testTheLibrarySaysWhatIsLeftToday() throws {
        app.launchEnvironment["OPENSCREENS_PRO"] = "free"
        app.launchEnvironment["OPENSCREENS_PRO_LEFT"] = "700"
        app.launch()
        let status = app.buttons["HighPerformanceStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 20), "the library says nothing of the limit")
        XCTAssertTrue(status.label.contains("12 min of High Performance left today"), status.label)
        keepPicture("Library with the day's minutes")
        status.tap()

        XCTAssertTrue(buyButton.waitForExistence(timeout: 5), "it does not lead to the page")
        XCTAssertTrue(element(containing: "20 minutes a day, and no limit with Pro").exists)
        XCTAssertEqual(
            element(containing: "20 minutes a day, and no limit with Pro").value as? String, "12 min left today")
        XCTAssertFalse(app.buttons["Not Now"].exists, "whoever came of their own accord is not asked")
        keepPicture("Pro page from the library")
        buyButton.tap()
        XCTAssertTrue(element(containing: "You have OpenScreens Pro").waitForExistence(timeout: 5))
        closeButton.tap()
        XCTAssertTrue(status.waitForNonExistence(timeout: 5), "there is still a limit after paying")
    }

    // MARK: - In a session

    /// What a session says that goes on without. The library behind it says
    /// that today's is used up as well.
    private static let goesOn = "This session goes on in Standard"

    /// The way to the page from a session.
    private var wayToPro: XCUIElement { app.buttons["No Limit with Pro…"].firstMatch }

    /// Has the app open a session on a Mac, which this server is as far as
    /// the library knows, for somebody who has not seen what Pro is.
    private func prepareSession(left: Int, pretends: Bool = false) async throws {
        let image = try XCTUnwrap(DemoDesktop.image(width: 800, height: 600))
        let server = RFBTestServer(image: image)
        self.server = server
        let port = try await server.start()
        app.launchEnvironment["OPENSCREENS_SAMPLE_DATA"] = nil
        // A Mac asks who is there, whatever the server behind it needs.
        app.launchEnvironment["OPENSCREENS_CONNECT"] = "vnc://me:secret@127.0.0.1:\(port)"
        app.launchEnvironment["OPENSCREENS_KIND"] = "mac"
        // The library is believed when it says that this is a Mac. A link
        // to what turns out to be none has nothing to do with the limit.
        app.launchEnvironment["OPENSCREENS_SAVE"] = "1"
        app.launchEnvironment["OPENSCREENS_QUALITY"] = "highPerformance"
        app.launchEnvironment["OPENSCREENS_PRO"] = "free"
        app.launchEnvironment["OPENSCREENS_PRO_LEFT"] = String(left)
        app.launchEnvironment["OPENSCREENS_PRO_PRETENDS"] = pretends ? "1" : nil
    }

    private func disconnect() {
        let disconnect = app.buttons["Disconnect"].firstMatch
        let handle = app.buttons["Show Controls"].firstMatch
        XCTAssertTrue(disconnect.waitForExistence(timeout: 30) || handle.exists, "there is no session")
        if !disconnect.isHittable, handle.exists { handle.tap() }
        disconnect.tap()
        // Asked for once more, as the settings have it unless they are changed.
        let sure = app.sheets.buttons["Disconnect"].firstMatch
        if sure.waitForExistence(timeout: 2) { sure.tap() }
    }

    /// The page opens by itself after a session in High Performance on a day
    /// that is half used, over the library, and is easily put away. Then it
    /// stays away.
    func testThePageOpensByItselfAfterASessionAndNotAfterTheNext() async throws {
        try await prepareSession(left: 600, pretends: true)
        app.launch()
        let canvas = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Screen of")).firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), "there is no session")
        XCTAssertFalse(buyButton.exists, "it opens over a session")
        disconnect()

        XCTAssertTrue(
            element(containing: "That was High Performance").waitForExistence(timeout: 10), "the page did not open")
        XCTAssertTrue(buyButton.isHittable)
        XCTAssertTrue(closeButton.isHittable, "it cannot be closed at once")
        keepPicture("Pro page after a session")
        app.buttons["Not Now"].tap()
        XCTAssertTrue(buyButton.waitForNonExistence(timeout: 5))

        let computer = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "127.0.0.1")).firstMatch
        XCTAssertTrue(computer.waitForExistence(timeout: 5))
        computer.tap()
        disconnect()
        XCTAssertTrue(computer.waitForExistence(timeout: 10))
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(buyButton.exists, "the page opened again")
    }

    /// The day's minutes run out in the middle of a session. It goes on, says
    /// so, and has High Performance back as soon as Pro is bought there.
    func testHighPerformanceRunsOutAndIsKept() async throws {
        try await prepareSession(left: 62, pretends: true)
        app.launch()
        let last = element(containing: "1 min of High Performance left today")
        XCTAssertTrue(last.waitForExistence(timeout: 40), "the last minute is not said")
        keepPicture("The last minute")
        let notice = element(containing: Self.goesOn)
        XCTAssertTrue(notice.waitForExistence(timeout: 90), "it ran out without a word")
        keepPicture("It has run out")
        wayToPro.tap()
        XCTAssertTrue(element("Today's 20 minutes are used up").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Continue in Standard"].exists)
        XCTAssertTrue(buyButton.waitForExistence(timeout: 5))
        keepPicture("Pro page when it has run out")
        buyButton.tap()
        XCTAssertTrue(element(containing: "You have OpenScreens Pro").waitForExistence(timeout: 5))
        // It goes by itself, and nothing is left to be told.
        XCTAssertTrue(
            app.navigationBars["OpenScreens Pro"].waitForNonExistence(timeout: 8), "it stays over the session")
        XCTAssertFalse(notice.exists)
        XCTAssertFalse(last.exists)
    }

    /// Opens a session on a day whose High Performance is used up, and gives
    /// the notice that says so.
    private func openSessionWithNoneLeft() async throws -> XCUIElement {
        try await prepareSession(left: 0)
        app.launch()

        let notice = element(containing: Self.goesOn)
        XCTAssertTrue(notice.waitForExistence(timeout: 30), "nobody is told why it is Standard")
        return notice
    }

    /// A session on a day whose High Performance is used up goes on in
    /// Standard, says so once, and leads to Pro.
    func testASessionWithoutHighPerformanceSaysWhy() async throws {
        let notice = try await openSessionWithNoneLeft()
        keepPicture("High Performance used up")
        XCTAssertTrue(wayToPro.exists)
        wayToPro.tap()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 5), "the notice does not lead to Pro")
        keepPicture("Pro over a session")
        app.buttons["Continue in Standard"].tap()
        XCTAssertTrue(buyButton.waitForNonExistence(timeout: 5))
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5), "it is said again")
    }

    /// Whoever puts the notice away has said no to what it offers. No page
    /// asks them once more on their way out.
    func testWhoeverPutsTheOfferAwayIsNotAskedOnLeaving() async throws {
        let notice = try await openSessionWithNoneLeft()
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5), "it cannot be put away")
        disconnect()
        XCTAssertTrue(app.buttons["HighPerformanceStatus"].waitForExistence(timeout: 10))
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(buyButton.exists, "the page opened after a no")
    }

    /// Held sideways, an iPhone gives the whole screen to what is opened over
    /// a session. The session is back on it afterwards, and its minutes are
    /// counted as before.
    func testTheMinutesGoOnAfterSomethingWasOpenSideways() async throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        try await prepareSession(left: 350, pretends: true)
        app.launch()
        let canvas = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Screen of")).firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), "there is no session")
        let handle = app.buttons["Show Controls"].firstMatch
        if handle.waitForExistence(timeout: 1), handle.isHittable { handle.tap() }
        app.buttons["More"].firstMatch.tap()
        let typeText = app.buttons["Type Text…"].firstMatch
        XCTAssertTrue(typeText.waitForExistence(timeout: 5))
        typeText.tap()
        let cancel = app.navigationBars["Type Text"].buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        keepPicture("Something open sideways")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        let low = element(containing: "5 min of High Performance left today")
        XCTAssertFalse(low.exists, "it took too long to say anything about what comes after")
        XCTAssertTrue(low.waitForExistence(timeout: 70), "nothing is counted any more")
    }

    /// The notice goes by itself after half a minute. It went behind what was
    /// open over the session as well, where nobody could read it.
    func testTheNoticeWaitsBehindWhatIsOpenOverIt() async throws {
        let notice = try await openSessionWithNoneLeft()
        let handle = app.buttons["Show Controls"].firstMatch
        if handle.waitForExistence(timeout: 1), handle.isHittable { handle.tap() }
        app.buttons["More"].firstMatch.tap()
        let typeText = app.buttons["Type Text…"].firstMatch
        XCTAssertTrue(typeText.waitForExistence(timeout: 5))
        typeText.tap()
        let cancel = app.navigationBars["Type Text"].buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        try await Task.sleep(for: .seconds(32))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(notice.waitForExistence(timeout: 3), "it was put away unseen")
        XCTAssertTrue(notice.waitForNonExistence(timeout: 40), "it stays for good")

        // Nobody has said no to anything here: it went by itself. This is who
        // the page is for, once they are done.
        disconnect()
        XCTAssertTrue(app.buttons["Not Now"].waitForExistence(timeout: 10), "the page did not open")
        XCTAssertTrue(element(containing: "High Performance is used up.").exists)
        XCTAssertTrue(buyButton.isHittable)
        keepPicture("Pro page after a session that ran out")
    }
}
