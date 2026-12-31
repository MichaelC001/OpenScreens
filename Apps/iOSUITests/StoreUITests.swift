import StoreKit
import StoreKitTest
import XCTest

/// Buying OpenScreens Pro through StoreKit itself, with the App Store Xcode
/// has for tests: prices from a file, purchases without money, and
/// subscriptions that renew and end when a test says so.
///
/// ``ProUITests`` goes through what the page makes of a store's answers.
/// This is about the answers. The purchases are written down in books that
/// never answer, as a network that blocks them would have it, and nobody may
/// notice.
@MainActor
final class StoreUITests: XCTestCase {
    private nonisolated static let monthly = "com.burakgon.openscreens.pro.monthly"
    private nonisolated static let yearly = "com.burakgon.openscreens.pro.yearly"
    private nonisolated static let lifetime = "com.burakgon.openscreens.pro.lifetime"
    private var app: XCUIApplication!
    private var store: SKTestSession!

    override func setUp() async throws {
        continueAfterFailure = false
        store = try SKTestSession(configurationFileNamed: "OpenScreensPro")
        store.resetToDefaultState()
        store.disableDialogs = true
        app = XCUIApplication()
        // Of a run that was stopped halfway.
        try await giveBackWhatWasBought()
    }

    override func tearDown() async throws {
        try await store.setSimulatedError(nil, forAPI: .loadProducts)
        try await store.setSimulatedError(nil, forAPI: .purchase)
        try await giveBackWhatWasBought()
        app.terminate()
        store.clearTransactions()
    }

    /// Given back and not only cleared: what the device has on record of a
    /// purchase outlives the store that forgets it, and the next test would
    /// begin with Pro.
    private func giveBackWhatWasBought() async throws {
        let bought = store.allTransactions().filter { !$0.pendingAskToBuyConfirmation }
        guard !bought.isEmpty else { return }
        for purchase in bought { try? store.refundTransaction(identifier: purchase.identifier) }
        try await Task.sleep(for: .seconds(1))
    }

    /// Opens the app with nothing on record from before, so that whatever it
    /// knows of a purchase it has from the App Store.
    private func launchAnew() {
        app.terminate()
        let data = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensUITests-\(UUID().uuidString)")
        app.launchEnvironment["OPENSCREENS_DATA_DIR"] = data.path
        app.launchEnvironment["OPENSCREENS_SAMPLE_DATA"] = "1"
        app.launchEnvironment["OPENSCREENS_PRO"] = "appstore"
        app.launch()
    }

    private func openProPage() {
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "no way to Settings")
        settings.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "OpenScreens Pro")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Settings does not lead to Pro")
        row.tap()
        XCTAssertTrue(app.navigationBars["OpenScreens Pro"].waitForExistence(timeout: 5))
    }

    private func element(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Buys the plan that is chosen.
    private var buyButton: XCUIElement { app.buttons["BuyPro"] }
    private var thanks: XCUIElement { element(containing: "You have OpenScreens Pro") }
    /// What becomes of what the person has.
    private var standing: XCUIElement { app.descendants(matching: .any)["ProStanding"].firstMatch }

    private func waitForStanding(_ text: String, timeout: TimeInterval = 15) {
        let says = expectation(
            for: NSPredicate(format: "exists == true AND label CONTAINS %@", text), evaluatedWith: standing)
        guard XCTWaiter().wait(for: [says], timeout: timeout) != .completed else { return }
        XCTFail("it says “\(standing.exists ? standing.label : "nothing")” and not “\(text)”")
    }

    /// Waits for the prices of the App Store, takes a plan, and looks at what
    /// the button then says.
    private func choose(_ plan: String, button: String) {
        let card = app.buttons["ProPlan.\(plan)"]
        XCTAssertTrue(card.waitForExistence(timeout: 10), "the App Store's price is not shown")
        card.tap()
        XCTAssertEqual(buyButton.label, button)
    }

    /// The first purchase of a product the store has on record.
    private func purchase(of product: String) throws -> SKTestTransaction {
        for _ in 0..<40 {
            if let found = store.allTransactions().last(where: { $0.productIdentifier == product }) { return found }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return try XCTUnwrap(nil, "it was not bought")
    }

    // MARK: - Subscribing

    /// The year is what is chosen for whoever chooses nothing.
    func testAYearBeginsWithItsFreeDaysAndIsHadFromThenOn() throws {
        launchAnew()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 10), "the App Store's price is not shown")
        XCTAssertEqual(buyButton.label, "Try OpenScreens Pro")
        XCTAssertTrue(element(containing: "$14.99 a year after 14 free days").exists, "nobody says what it costs then")
        buyButton.tap()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "subscribed, and not had")
        XCTAssertEqual(store.allTransactions().map(\.productIdentifier), [Self.yearly])
        waitForStanding("Free until")
        waitForStanding("$14.99 a year")

        // Deleted and installed again, or on another of the person's
        // devices: nobody has to ask for it back.
        launchAnew()
        openProPage()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "a subscription made before is not found")
        XCTAssertFalse(buyButton.exists, "it can be subscribed to twice")
        waitForStanding("Free until")
    }

    /// A month goes by in half a minute here. It is renewed, and once it is
    /// not any more it ends by the clock: nobody tells the app.
    func testAMonthRenewsAndEnds() throws {
        store.timeRate = .monthlyRenewalEveryThirtySeconds
        launchAnew()
        openProPage()
        choose("monthly", button: "Get Pro for $2.99 a Month")
        buyButton.tap()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "subscribed, and not had")
        waitForStanding("for $2.99")

        for _ in 0..<50 where store.allTransactions().count < 2 {
            Thread.sleep(forTimeInterval: 1)
            XCTAssertTrue(thanks.exists, "it was lost on the way")
        }
        let renewal = try XCTUnwrap(store.allTransactions().max { $0.purchaseDate < $1.purchaseDate })
        XCTAssertGreaterThan(store.allTransactions().count, 1, "it was not renewed")

        try store.disableAutoRenewForTransaction(identifier: renewal.identifier)
        waitForStanding("Cancelled. You have Pro until")
        XCTAssertTrue(buyButton.waitForExistence(timeout: 45), "it has ended, and is still had")
        XCTAssertFalse(thanks.exists)
    }

    /// Whoever has had the free days pays from the first day, and is told so.
    func testNobodyIsPromisedFreeDaysTwice() async throws {
        try await store.buyProduct(identifier: Self.yearly)
        try store.expireSubscription(productIdentifier: Self.yearly)
        launchAnew()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 10))
        XCTAssertEqual(buyButton.label, "Get Pro for $14.99 a Year")
        XCTAssertFalse(element(containing: "free days").exists)
        XCTAssertTrue(element(containing: "$14.99 every year until you cancel").exists)
    }

    /// It was cancelled in Settings, or with the App Store. What is paid for
    /// is kept, and the page says until when.
    func testWhatIsCancelledIsHadUntilItsEnd() async throws {
        try await store.buyProduct(identifier: Self.monthly)
        launchAnew()
        openProPage()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "a subscription made elsewhere is not found")
        waitForStanding("Renews on")

        try store.disableAutoRenewForTransaction(identifier: try purchase(of: Self.monthly).identifier)
        waitForStanding("Cancelled. You have Pro until")
        XCTAssertTrue(thanks.exists, "cancelled, and gone at once")

        try store.enableAutoRenewForTransaction(identifier: try purchase(of: Self.monthly).identifier)
        waitForStanding("Renews on")
    }

    /// The card has expired. The person is told that, and not only shown what
    /// there is to buy.
    func testAPaymentThatFailsIsSaid() async throws {
        try await store.buyProduct(identifier: Self.monthly)
        launchAnew()
        openProPage()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10))

        store.shouldEnterBillingRetryOnRenewal = true
        try store.forceRenewalOfSubscription(productIdentifier: Self.monthly)
        waitForStanding("could not take the payment", timeout: 25)
        XCTAssertTrue(app.buttons["ManageSubscription"].exists, "nowhere to see to it")
    }

    // MARK: - Buying once

    func testWhatIsBoughtOnceIsHadAtOnceAndFromThenOn() throws {
        launchAnew()
        openProPage()
        choose("lifetime", button: "Buy Once for $29.99")
        buyButton.tap()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "paid for, and not had")
        XCTAssertEqual(store.allTransactions().map(\.productIdentifier), [Self.lifetime])
        waitForStanding("Paid once")

        launchAnew()
        openProPage()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "a purchase made before is not found")
        XCTAssertFalse(buyButton.exists, "it can be bought twice")
        XCTAssertFalse(app.buttons["ManageSubscription"].exists, "there is nothing to cancel")
    }

    /// Buying it for good does not cancel the subscription, which only the
    /// person can. They are told, and are not left without Pro when it ends.
    func testWhoeverSubscribesCanBuyItForGood() async throws {
        try await store.buyProduct(identifier: Self.monthly)
        launchAnew()
        openProPage()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10))
        let once = app.buttons["BuyLifetime"]
        XCTAssertTrue(once.waitForExistence(timeout: 10), "there is no way to pay once")
        once.tap()
        waitForStanding("Your subscription still renews by itself")
        XCTAssertFalse(once.exists, "it can be bought twice")
        XCTAssertTrue(app.buttons["ManageSubscription"].exists, "nowhere to cancel it")

        try store.expireSubscription(productIdentifier: Self.monthly)
        XCTAssertFalse(thanks.waitForNonExistence(timeout: 5), "it went with the subscription")
    }

    func testWhatIsGivenBackIsNotHadAnyMore() async throws {
        try await store.buyProduct(identifier: Self.lifetime)
        launchAnew()
        openProPage()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "a purchase made elsewhere is not found")

        try store.refundTransaction(identifier: try purchase(of: Self.lifetime).identifier)
        XCTAssertTrue(buyButton.waitForExistence(timeout: 15), "given back, and still had")

        // And whoever has thought better of that has it again at once.
        choose("lifetime", button: "Buy Once for $29.99")
        buyButton.tap()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "bought again, and not had")
    }

    // MARK: - What can come between

    func testAPurchaseAParentApprovesComesByItself() throws {
        store.askToBuyEnabled = true
        launchAnew()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 10))
        buyButton.tap()
        XCTAssertTrue(element(containing: "Waiting for approval").waitForExistence(timeout: 10))
        XCTAssertFalse(thanks.exists, "had before it was approved")

        try store.approveAskToBuyTransaction(identifier: try purchaseThatWaits())
        XCTAssertTrue(thanks.waitForExistence(timeout: 15), "approved, and not had")
    }

    /// Nobody tells the app that a purchase was turned down. As far as it
    /// knows it waits on, so while it waits it can be asked for again.
    ///
    /// None is turned down here: the store that Xcode has for tests then
    /// hands the app a signed purchase, which the App Store does not.
    func testAPurchaseThatWaitsCanBeAskedForAgain() throws {
        store.askToBuyEnabled = true
        launchAnew()
        openProPage()
        choose("lifetime", button: "Buy Once for $29.99")
        buyButton.tap()
        XCTAssertTrue(element(containing: "Waiting for approval").waitForExistence(timeout: 10))
        _ = try purchaseThatWaits()

        XCTAssertTrue(buyButton.isEnabled, "it cannot be asked for again")
        buyButton.tap()
        XCTAssertTrue(element(containing: "Waiting for approval").waitForExistence(timeout: 10))
        try store.approveAskToBuyTransaction(identifier: try purchaseThatWaits())
        XCTAssertTrue(thanks.waitForExistence(timeout: 15), "approved, and not had")
    }

    /// The purchase a parent is asked about, once the store has it.
    private func purchaseThatWaits() throws -> UInt {
        for _ in 0..<40 {
            if let found = store.allTransactions().first(where: \.pendingAskToBuyConfirmation) { return found.identifier }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return try XCTUnwrap(nil, "nobody was asked")
    }

    func testChangingOnesMindSaysNothing() async throws {
        try await store.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
        launchAnew()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 10))
        buyButton.tap()
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(buyButton.isEnabled, "it cannot be tried again")
        XCTAssertFalse(thanks.exists)
    }

    func testAStoreThatCannotBeReachedCanBeAskedAgain() async throws {
        try await store.setSimulatedError(
            .generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .loadProducts)
        launchAnew()
        openProPage()
        let again = app.buttons["Try Again"]
        XCTAssertTrue(again.waitForExistence(timeout: 10), "nothing says that the price is not to be had")
        try await store.setSimulatedError(nil, forAPI: .loadProducts)
        again.tap()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 10))
    }

    func testRestoringAsksTheAppStore() throws {
        launchAnew()
        openProPage()
        let restore = app.buttons["Restore Purchases"]
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        restore.tap()
        XCTAssertTrue(
            element(containing: "The App Store has no OpenScreens Pro for this Apple Account")
                .waitForExistence(timeout: 15))
    }
}
